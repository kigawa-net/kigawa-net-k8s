# opencode-backend: pod版 OpenCode backend (切替運用)
#
# 構成: main の opencode-main.service (`opencode serve --service`) と同じものを
# pod で動かす。state は main と共有 (NFS)、作業場は main の /home/kigawa/dev
# をマウント + 専用 PVC (/scratch) の両方。SQLite 共有のため同時起動は禁止。
# service.json は書き換えない (opencode は自分のファイルの変更を検知して exit 0 する)。
# service.json の url は http://0.0.0.0:8080 になるので、baton 側で
# OPENCODE_URL=http://192.168.1.105:30080 を設定して url だけ上書きする
# (パスワードは service.json から毎リクエスト読む。要 baton 19493fe 以降)。

## 前提 (初回のみ。IaC で適用)

```bash
# kigawa-net/infra リポジトリの hardware/main が NFS サーバを管理する。
# 手作業の sudo は不要。
cd /home/kigawa/dev/kigawa-net/infra
./hardware/run.sh main plan    # BWS_ACCESS_TOKEN が必要
./hardware/run.sh main apply
```

適用内容: nfs-kernel-server 導入、/etc/exports に管理ブロック (4 行、
prod LAN 192.168.1.0/24 に rw)、ufw で 2049/tcp 許可 (有効なときのみ)、
nfs-server + docker 有効化。詳細は `hardware/modules/nfs-server/`。
kubectl --context prod -n develop get secret harbor-registry -o yaml \
  | sed 's/namespace: develop/namespace: kigawa-net-opencode/' \
  | kubectl --context prod apply -f -
```

## ビルド & push (CI が行う。手作業不要)

`opencode/backend/**` を main にマージすると `.github/workflows/opencode-backend-build.yml`
がイメージをビルドし Harbor (`private/opencode-backend:main-<sha>`) に push、
`deployment.yaml` のタグを更新して main に bot コミットする (ArgoCD が sync)。
opencode 本体の版固定は `opencode/backend/Dockerfile` の `ARG OPENCODE_VERSION` で行う。

## デプロイ

```bash
# forgejo が source of truth (github は片方向 mirror。github への push 禁止)
```

`hardware/main` の apply は infra リポジトリの CI が行う (手作業の sudo 不要)。
git -C /home/kigawa/dev/kigawa-net/kigawa-net-k8s-wt-opencode-backend push forgejo wt/opencode-backend-pod:main
# ArgoCD 同期 or 手動適用:
kubectl --context prod apply -f opencode/backend/pvc-scratch.yaml
kubectl --context prod apply -f opencode/backend/service.yaml
kubectl --context prod apply -f opencode/backend/deployment.yaml
```

## 切替手順 (pod backend を使うとき)

```bash
# 1. main の backend を止める (同時起動禁止: SQLite 破損防止)
systemctl --user stop opencode-main

# 2. pod を起動
kubectl --context prod -n kigawa-net-opencode scale deploy/opencode-backend --replicas=1

# 3. NodePort 経由で応答することを確認 (service.json の url は 0.0.0.0:8080 のままで正常)
curl -s -m 5 http://192.168.1.105:30080/api/info -u opencode:$(python3 -c "import json;print(json.load(open('/home/kigawa/.local/state/opencode/service.json'))['password'])") | head -c 200; echo

# 4. baton.service に Environment=OPENCODE_URL=http://192.168.1.105:30080 を設定して再起動。動作確認:
curl -s -m 5 http://192.168.1.242:8788/api/sessions -H "Authorization: Bearer <baton-token>" | head -c 200; echo
```

## 戻し方 (main backend に戻すとき)

```bash
kubectl --context prod -n kigawa-net-opencode scale deploy/opencode-backend --replicas=0
systemctl --user start opencode-main
# baton.service の OPENCODE_URL を外して再起動する (main 版の service.json url は 127.0.0.1:49374)
```

## 注意

- 切替運用のみ。同時起動は opencode.db (SQLite, 1.1G) 破損の恐れあり。
- pod の pid は service.json に書かれるが main 上に存在しないため、
  baton の `opencode_server_pid()` は None を返す。セッション一覧の
  実行中ヒューリスティクス表示のみ劣化し、リクエスト中継に影響なし。
- `server.password` (opencode.json) は無視される (実測)。認証は毎起動
  ランダム生成される service.json の password のみ。

## 履歴(SQLite)の置き場所: Ceph RBD

default pod(`opencode-backend`)の履歴(`opencode.db`)は、専用の Ceph RBD(`pvc-data.yaml` の `opencode-backend-data`、RWO)に置く。

- 理由: SQLite を NFS 越しに main と共有すると破損した(2026-12-12 と 12-13 に `database disk image is malformed`)。WAL の共有メモリは、複数のホストから、NFS 越しには安全に使えない。
- `XDG_DATA_HOME=/data/opencode` で、データ(`opencode.db` と `auth.json`)をそこに向ける。NFS の share は `/nfs/share` に読み取り専用でマウントし、`auth.json` を、無いときだけコピーする。
- RWO なので `strategy: Recreate` のまま。
- **初回の切替**: PVC は空で始まる。履歴を引き継ぐときは、pod を 0 にして、main 側の opencode を全部止めてから、`opencode.db` を PVC にコピーする(`PRAGMA wal_checkpoint(TRUNCATE)` 後、または `-wal` / `-shm` も一緒に)。
- main の opencode(`opencode-main.service`)と pod の同時起動は、引き続き禁止(別の DB になるので、履歴が分かれる)。

## プロジェクト別 pod

`deployment.yaml` / `service.yaml` に、プロジェクトごとの pod(例: `opencode-backend-baton`、NodePort 30081)を追加する。

- 履歴(SQLite)は default と分け、pod ごとの専用の Ceph RBD(`pvc-data-pods.yaml` の `opencode-backend-<name>-data`、RWO)に置く。`XDG_DATA_HOME=/data/opencode` に向ける。`XDG_STATE_HOME` は、既存の NFS export の中の `pods/<name>` のまま。
- 新しい pod を足すときは、`pvc-data-pods.yaml` に PVC を足す(NFS に SQLite を置かない)。既存の履歴を引き継ぐときは、pod を 0 にして、`/nfs/share/pods/<name>/` の中身を、PVC にコピーする。
- `auth.json` は起動時に default のものを、無いときだけコピーする。設定(`~/.config/opencode`)と `dev` は共有。
- イメージタグは、CI が `deployment.yaml` の全 Deployment を同時に更新する(`yamlPath` が `select(.kind == "Deployment")`)。
- 接続: baton の `~/.config/baton/backends.json` に、`url: http://192.168.1.105:30081`、`password_file: /home/kigawa/.local/state/opencode/pods/<name>/opencode/service.json`、`directories` を書く(baton の README 参照)。
- 追加するときは、Deployment と Service をコピーして、名前・`pods/<name>`・NodePort を変える。

## イメージへ焼き込むツール（pod の NFS 廃止に伴う）

baton（v0.10.324 以降）が作る pod は NFS をマウントしない（config/state/share は
baton が data PVC へ seed、`~/dev` は pod ごとの空の RBD）。以前は NFS の
`~/.config/opencode/bin`（kubectl / gh / step / ssh / shellwrap）と
`~/.config/opencode/opt`（root 無し apt 展開先）から取っていたツールを、この
イメージに焼き込む。

- apt: `openssh-client jq yq ripgrep fd-find fzf less zip系 dig ip ping rsync
  traceroute tree lsof htop tmux procps shellcheck make wget` など
  （`install-common-tools.sh` の PKGS と同じ範囲。`fd` は `/usr/local/bin/fd` へ symlink）
- ダウンロード: `kubectl`（ARG `KUBECTL_VERSION`、クラスタ server に合わせる）、
  `step`（ARG `STEP_VERSION`、Forgejo の SSH 証明書更新）、`gh`（apt）
- `opencode/backend/tools/` のスクリプトを `/opt/oc/bin/` へ置く
  （`shellwrap` は `opencode.json` の `"shell"` が指すパスに必要）。
  baton は seed で小さいスクリプト（15MB 未満）を `~/.config/opencode/bin` に
  入れるが、seed に失敗したときは起動コマンドが `/opt/oc/bin` を symlink する

注意: **このイメージのビルド完了を待ってから baton v0.10.324 以降で pod を作る**
こと（古いイメージの pod は `shellwrap` が無く shell ツールが動かない）。
