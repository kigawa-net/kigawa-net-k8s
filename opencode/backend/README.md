# opencode-backend: プロジェクト別 OpenCode pod

2026-12-20 に main pod（default の `opencode-backend` Deployment / Service NodePort 30080 /
PVC 3 本）は **main pod 段階的廃止（Phase 1〜5）** で削除した。現在はプロジェクト別 pod
（`opencode-backend-<名前>`、baton が作る pod と ArgoCD 管理の `-baton` / `-infra`）だけを
運用する。履歴の正本は main ホストの `~/.local/share/opencode/opencode.db`（opencode 2.5.1）。

## main pod 廃止の記録（2026-12-18〜20、Phase 1〜5）

- baton 側: pod の image 追従先を `pod_base_image()` に分離し main pod 非依存に
  （v0.10.405 → v0.10.475。解決順は `BATON_POD_IMAGE` / baton.json `pod.image` >
  複製元既定 pod（`POD_REF_DEFAULT`、CI がタグ更新））。
- k8s 側: `replicas: 0`（f904f70）→ Deployment / Service(30080) 削除（b038d81）→
  PVC 3 本（data / scratch / workspace、計 80Gi）削除（b1ebe61）。
  ただし `opencode-backend-baton` / `-infra` と各 PVC、ServiceAccount `opencode-backend`
  （rbac.yaml、全 pod が使用）は不変。
- 履歴移行: pod DB がホスト DB の完全な上位集合（session_v2 429/429 件包含・行数劣位ゼロ、
  ホスト側は 2026-12-12 20:45 で凍結）と判明したため、**置き換えで統合**（union マージ不要）。
  opencode バイナリは 2.3.0 → 2.5.1（pod イメージと同版。旧版は
  `~/.opencode/bin/opencode.bak-v2.3.0-20261218`）。`snapshot/`（2.1G）と `shell/` も
  ホスト `~/.local/share/opencode/` へ移行し件数照合で検証。
  移行前バックアップ: `opencode.db.bak-20261218` / `snapshot.bak-20261220` /
  `backends.json.bak-20261218` / `opencode-pod.conf.bak-20261218`。
- ホスト側の接続構成: baton の `backends.json` の `main` は url なし（`read_service()` で
  `service.json` → opencode-main.service:49374）。`opencode.kigawa.net` は
  oauth2-proxy → ホスト 4096（auth-proxy.mjs）→ orchestrator:4097。両インスタンスは同一の
  `opencode.db` を共有（同ホスト SQLite 共有は安全。旧 NFS 越しの共有が破損原因だった）。
- 戻し方: git 履歴の f904f70 前から該当ファイルを復元して apply。PVC の中身は戻らない
  （正本はホスト側。履歴はホストの `opencode.db.bak-20261218` にもある）。
- 削除済みの付随リソース: `novnc.yaml`（Service `opencode-novnc` + Ingress
  `novnc.kigawa.net`。main pod 専用で endpoint 無し・現イメージは novnc 系を含まないため
  12-16 の NFS-free 化以降機能不全だった）。

## ビルド & push (CI が行う。手作業不要)

`opencode/backend/**` を main にマージすると `.github/workflows/opencode-backend-build.yml`
がイメージをビルドし Harbor (`private/opencode-backend:main-<sha>`) に push、
`deployment.yaml` のタグを更新して main に bot コミットする (ArgoCD が sync)。
opencode 本体の版固定は `opencode/backend/Dockerfile` の `ARG OPENCODE_VERSION` で行う。

## デプロイ

```bash
# forgejo が source of truth (github は片方向 mirror。github への push 禁止)
git -C /home/kigawa/dev/kigawa-net/kigawa-net-k8s push forgejo <branch>:main
# ArgoCD 同期 (kigawa-net-opencode アプリが opencode/ を recurse 同期)
```

`hardware/main` の apply は infra リポジトリの CI が行う (手作業の sudo 不要)。

## プロジェクト別 pod

`deployment.yaml` / `service.yaml` に、プロジェクトごとの pod(例: `opencode-backend-baton`、NodePort 30081)を追加する。

- 履歴(SQLite)は pod ごとの専用の Ceph RBD(`pvc-data-pods.yaml` の `opencode-backend-<name>-data`、RWO)に置く。`XDG_DATA_HOME=/data/opencode` に向ける。`XDG_STATE_HOME` は pod ごとのサブディレクトリ。
- 新しい pod を足すときは、`pvc-data-pods.yaml` に PVC を足す。既存の履歴を引き継ぐときは、pod を 0 にして、元の `opencode.db` を PVC にコピーする。
- `auth.json` は起動時に seed 済みのものを使う。設定(`~/.config/opencode`)と `dev` は pod ごと。
- イメージタグは、CI が `deployment.yaml` の全 Deployment を同時に更新する(`yamlPath` が `select(.kind == "Deployment")`)。
- 接続: baton の `backends.json` に、`url: http://192.168.1.242:<NodePort>`、`password_file: /home/kigawa/.local/state/opencode/pods/<name>/opencode/pod.password`、`directories` を書く(baton の README 参照)。
- 追加するときは、Deployment と Service をコピーして、名前・`pods/<name>`・NodePort を変える。baton の GUI（設定 → ポッド）から作成するとこの一式と backends.json 登録が自動で済む。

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
