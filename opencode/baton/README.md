# baton（Baton 本体）を k8s で冗長化する

`baton.kigawa.net` の Baton を、main ホスト(192.168.1.242)の systemd から k8s の
Deployment(`replicas: 2`)へ移す。ノード障害・ローリング更新・pod のクラッシュで
UI と OIDC ログインが落ちないようにする。

```
ブラウザ → Cloudflare → ionos → HAProxy Ingress → Service baton
  → pod (baton) ×2 → MariaDB (baton-db) / http://192.168.1.242:4096 (OpenCode main)
```

- **設定・状態は MariaDB**（`baton-db`、`baton_state` テーブル）。backends / schedules /
  shortcuts / models / projects-order / history / usage / routing、停止中 pod の索引
  （session-cache / session-backends）は DB が正。
  初回起動時、`~/.config/baton` にある既存の JSON を1回だけ取り込む
- 定期送信・自動更新・credential 同期・warm は MariaDB の名前付きロック
  （`GET_LOCK('baton-leader')`）を取った 1 pod だけが行う。定期送信は送信前に
  `lastRun` を確定するので、送信中にリーダーが落ちても二重に送らない
- 自動更新は `BATON_AUTO_UPDATE=0` で止める。更新はイメージのタグ更新で行う
- ブラウザは HAProxy の `session-cookie-name` で同じ pod に寄せる。API クライアントは
  ラウンドロビン
- OpenCode の `service.json`・pod のパスワード・secrets・gh 認証・`~/dev` は、
  従来どおり main の NFS export を同じパスにマウントして共有する
- アップロードは `XDG_CACHE_HOME` を NFS（`~/.local/state/opencode/baton-cache`）に置く
- `/exec`・`/terminal` は **pod の中**で動く（NFS の `~/dev` と gh は使えるが、
  main ホストの `systemctl --user` などは使えない）。クリップボード添付は pod では使えない

## 前提

1. NFS export（`infra` の `hardware/main`）に `~/.config/baton` を追加して apply する
   （`baton.json` と、初回の DB 取り込み用）
2. MariaDB の認証 Secret を一度だけ作る（ArgoCD 管理外）:

   ```bash
   kubectl --context prod -n kigawa-net-opencode create secret generic baton-db-auth \
     --from-literal=root-password="$(openssl rand -hex 24)" \
     --from-literal=password="$(openssl rand -hex 24)"
   ```

   既存の DB を作り直すとき以外は、Secret を作り直さない（root パスワードが変わる）。
3. イメージ `harbor.kigawa.net/private/baton` をビルドして push する
   （baton リポジトリの `.github/workflows/image.yml`。初回は workflow_dispatch）
4. namespace に `harbor-registry` の imagePullSecret がある（既存の backend と同じ）

## 有効化

```bash
# 1. MariaDB と Deployment/Service/RBAC/PDB を作る（このディレクトリ）
#    ArgoCD(kigawa-net-opencode)が main マージで同期する
kubectl --context prod -n kigawa-net-opencode get mariadb,database,user,grant
kubectl --context prod -n kigawa-net-opencode get deploy,pod -l app=baton

# 2. 2 pod が Ready になり、/health が返ることを確認する
kubectl --context prod -n kigawa-net-opencode port-forward deploy/baton 8788:8788
curl -s http://127.0.0.1:8788/health | python3 -m json.tool

# 3. Ingress を Service baton に切り替える（baton-ingress.yaml。マージ済みなら不要）

# 4. main ホストの systemd 版を止める（移行直後の二重実行を防ぐ）
systemctl --user disable --now baton baton-health.timer
```

`/health` の `leader` は pod ごとに 1 つだけ `true` になる。pod を再起動しても、
MariaDB のロックを取った側が引き継ぐ。

## データの移行

- 初回起動時に、共有 NFS の `~/.config/baton/*.json`（backends / schedules / shortcuts /
  models / projects-order / history / usage）を DB に取り込む。空でも DB に保存するので、
  2 回目以降は取り込まない
- 取り込み後にホスト側のファイルを編集しても反映されない（DB が正）。戻すときは
  DB の内容をファイルに書き出してから Ingress を戻す
- `routing.json`（モデルの上限学習など）は pod が `~/.local/state/baton` を
  マウントしないため引き継がない（空から始まる）

## 戻し方

```bash
# 1. DB の内容を ~/.config/baton に書き出す（pod の NFS マウント経由）
kubectl --context prod -n kigawa-net-opencode exec deploy/baton -- \
  baton --export-db /home/kigawa/.config/baton

# 2. Ingress を baton-proxy(socat → main:8788) に戻す（baton-proxy-*.yaml は残してある）

# 3. main ホストで
systemctl --user enable --now baton baton-health.timer
```

ホスト版はファイルモード（DB を使わない）。同時に動かすと定期送信が二重になるので、
どちらか一方だけにする。

## 注意

- **node `main` には置かない**（`nodeAffinity` で除外済み）。main は NFS サーバ自身で、
  main 上の pod が自分の NFS export をマウントすると空になる/固まる（2026-12-15）
- MariaDB は単一 replica（`rook-ceph-rbd`）。DB が落ちると baton の設定・状態も
  読めなくなる（UI/API はエラー）。mariadb-operator でレプリカ構成にするのは別途
- `/exec` と `/terminal` の実行環境が main ホストから pod に変わる。apt などの
  ホスト操作はできない。pod の寿命で消えるものは Dockerfile に入れる
- 利用上限の学習と自動再送の見張りは pod ごとのメモリ。ブラウザは Cookie で
  同じ pod に寄るが、別端末・API クライアントは分かれうる
