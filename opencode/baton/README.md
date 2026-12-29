# baton（Baton 本体）を k8s で冗長化する

`baton.kigawa.net` の Baton を、main ホストの systemd 1 プロセスから k8s の
Deployment(`replicas: 2`) へ移す。ノード障害・ローリング更新・pod のクラッシュで
UI と OIDC ログインが落ちないようにする。

```
ブラウザ → Cloudflare → ionos → HAProxy Ingress → Service baton
  → pod (baton) ×2 → MariaDB (baton-cache) / opencode-backend (main)
```

- **設定・状態は MariaDB**（`baton-cache` の `opencode_assets` の `baton/` プレフィックス。
  baton.json / backends / schedules / shortcuts / models / order / history / usage / routing）。
  初回にホストの `~/.config/baton` から `baton --import-opencode-assets` で取り込む
- 定期送信・送信キュー・停止中 pod の起床・credential 同期は、MariaDB の
  `GET_LOCK('baton-leader')` を取った 1 pod だけが行う。定期送信は送信前に `lastRun` を
  確定するので、送信中にリーダーが落ちても二重に送らない
- `/exec`・`/terminal`・ファイル編集は **この pod の workspace PVC**（`baton-workspace`、
  `/home/kigawa/dev`）上で動く。main ホストの FS ではない
- 自動更新は `BATON_AUTO_UPDATE=0` で止め、イメージのタグ更新（CI）で反映する

## 前提

1. **main バックエンドのパスワードの Secret を作る**（一度だけ）:

   ```bash
   PW=$(kubectl -n kigawa-net-opencode exec deploy/opencode-backend -- \
        cat /data/opencode/state/pod-default.password)
   kubectl -n kigawa-net-opencode create secret generic baton-main-opencode \
     --from-literal=password="$PW"
   ```

   default pod を作り直したら同じ手順で作り直す（パスワードが変わる）。

2. **ホストの baton で設定・状態を DB へ取り込む**（baton の main に
   ロック/確定のコミットが入った後。`BATON_DB_HOST` が設定された状態で実行）:

   ```bash
   # main ホストで
   baton --import-opencode-assets
   ```

   取り込み後は DB が正。ホスト側の JSON を編集しても反映されない。

3. イメージ `harbor.kigawa.net/private/baton` をビルドして push する
   （baton リポジトリの `.github/workflows/image.yml`。初回は workflow_dispatch）。

## 有効化

```bash
# 1. このディレクトリ（Deployment/Service/RBAC/PDB）を main へマージ
kubectl -n kigawa-net-opencode get deploy,pod -l app=baton

# 2. 2 pod が Ready になり /health が返ることを確認する
kubectl -n kigawa-net-opencode port-forward deploy/baton 8788:8788
curl -s http://127.0.0.1:8788/health | python3 -m json.tool

# 3. Ingress を Service baton に切り替える（baton-ingress.yaml の別コミット）

# 4. main ホストの systemd 版を止める（定期送信の二重実行を防ぐ）
systemctl --user disable --now baton baton-health.timer
```

`/health` の `leader` は pod ごとに 1 つだけ `true` になる。pod を再起動しても、
MariaDB のロックを取った側が引き継ぐ。

## 戻し方

```bash
# Ingress を baton-proxy（socat → main:8788）に戻す（baton-proxy-*.yaml は残してある）
systemctl --user enable --now baton baton-health.timer
```

ホスト版はファイルモード（DB を使わない）で動く。**同時に動かさず、どちらか一方だけ**にする。

## 注意

- **main バックエンドは `OPENCODE_URL` で default pod を指している**
  （`opencode-backend.kigawa-net-opencode.svc`）。main pod の段階的廃止
  （`wt/mainpod-phase*`）がマージされたら、ホストの OpenCode へ向け直す
  （Service/NodePort のURL と Secret のパスワードを更新）。
- `/exec`・`/terminal` は main ホストのシェルではなく pod 内の workspace で動く
  （`systemctl --user` などホスト操作は不可）。クリップボード添付は pod では使えない。
- 利用上限の学習と自動再送の見張りは pod ごとのメモリ。ブラウザは Cookie で
  同じ pod に寄るが、別端末・API クライアントは分かれうる。
- MariaDB（`baton-cache`）は単一 replica。DB 障害 = 設定・状態も読めなくなる。
  冗長化は `baton-cache-repl`（下の「MariaDB の冗長化」）。

## MariaDB の冗長化

`baton-cache-repl.yaml` は primary 1 + replica 2（非同期レプリケーション、別ノード、primary 障害時は
60 秒後に自動で昇格）。旧 `baton-cache`（単一）と並べて作る。マージしただけでは baton は旧 DB のまま。

切り替え（数分の停止が出る。旧 DB は残す＝戻せる）:

1. `kubectl -n kigawa-net-opencode get mariadb baton-cache-repl` が Ready、`-primary` の Service がある。
2. baton を止める: `kubectl -n kigawa-net-opencode scale deploy/baton --replicas=0`
3. 旧 DB を dump して、新 primary へ流し込む（baton の DB のみ）。
4. 件数（`opencode_assets` など）が一致するのを確かめる。
5. Secret `baton-cache` の `host` を `baton-cache-repl-primary` に替える。
6. `kubectl -n kigawa-net-opencode scale deploy/baton --replicas=2`、`/health` と leader を確認する。
7. 戻すとき: Secret の `host` を `baton-cache` に戻して baton を再起動する（旧 DB は残してある）。

注意: `GET_LOCK('baton-leader')` は DB ノードごとのロック。接続は必ず `-primary` へ向ける
（`-secondary` や、replica 直結では、リーダーが複数になる）。

binlog は `binlog_expire_logs_seconds=259200`（3 日）で自動削除し、ストレージは 10Gi
（2026-12-29 に 4Gi PVC が binlog で満杯になり primary が autoFailover したため）。
