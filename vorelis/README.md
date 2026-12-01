# Vorelis の Kubernetes マニフェスト

Discord VC の録音・保存・検索を行うセルフホスト型システム。
アプリのリポジトリは [kigawa-net/vorelis](https://github.com/kigawa-net/vorelis)。

## 構成

| リソース | 内容 |
|---|---|
| `ns.yaml` | Namespace `kigawa-net-vorelis` |
| `vorelis-db.yaml` | MariaDB（operator）+ Database / User / Grant |
| `vorelis-spool-pvc.yaml` | bot と worker が共有するスプール（RWX, rook-cephfs 20Gi） |
| `vorelis-config-cm.yaml` | 非秘密の環境変数 |
| `vorelis-secrets-bws.yaml` | Bitwarden SM から Secret へ同期（DB / アプリ / S3） |
| `vorelis-api.yaml` + `-svc` | 管理 API（2 レプリカ） |
| `vorelis-worker.yaml` | ジョブ実行（1 レプリカ、ffmpeg 同梱） |
| `vorelis-bot.yaml` | 録音 bot（**初期 0 レプリカ**） |
| `vorelis-web.yaml` + `-svc` | Web UI（nginx、`/api` を api へプロキシ） |
| `vorelis-ingress.yaml` | `vorelis.kigawa.net` → web |
| `vorelis-pdb.yaml` | API/Web の PodDisruptionBudget（minAvailable 1） |
| `vorelis-backup-cronjob.yaml` | 日次の DB ダンプを S3（`vorelis-backups`）へ |
| `../apps/vorelis-app.yml` | ArgoCD Application |

## デプロイ前の準備

1. **イメージを Harbor へ push**  
   アプリ側の `.github/workflows/release.yml` が main への push で
   `harbor.kigawa.net/library/vorelis-{api,worker,bot,web}:main` を作る。
   Harbor の認証情報（`HARBOR_USERNAME` / `HARBOR_PASSWORD`）を GitHub の Secrets に登録しておくこと。

2. **Ceph RGW のバケットとユーザー**  
   現在 `cephobjectstore/prometheus-store` が `Failure` で、RGW の再調整が通っていない。
   **HEALTH_OK に戻ってから**次を作る:

   **2026-12-01 に実施済み**（RGW 復旧後）:

1. `CephObjectStoreUser vorelis`（namespace `kigawa-system-rook-ceph`, store `prometheus-store`）を作成。
   資格情報は Secret `rook-ceph-object-user-prometheus-store-vorelis`（`AccessKey` / `SecretKey`）に入る。
2. 一時 Job（`amazon/aws-cli`）でバケット `vorelis-recordings` と `vorelis-backups` を作成。

再作成する場合:

```sh
kubectl --context prod -n kigawa-system-rook-ceph apply -f - <<'EOF'
apiVersion: ceph.rook.io/v1
kind: CephObjectStoreUser
metadata:
  name: vorelis
  namespace: kigawa-system-rook-ceph
spec:
  displayName: Vorelis
  store: prometheus-store
EOF

# 資格情報を取り出して aws-cli でバケットを作る（エンドポイントは RGW の Service）
kubectl --context prod -n kigawa-system-rook-ceph get secret rook-ceph-object-user-prometheus-store-vorelis
```

   エンドポイントは `vorelis-config-cm.yaml` の `VORELIS_S3_ENDPOINT`
   （`http://rook-ceph-rgw-prometheus-store.kigawa-system-rook-ceph.svc.cluster.local:80`）。
   認証情報は Bitwarden の `vorelis-s3`（access-key / secret-key）に入れる。

3. **Bitwarden SM のキー（2026-12-01 に作成済み）**  
   プロジェクト `infra` に `vorelis-db-root-pass` / `vorelis-db-pass` / `vorelis-app-session-secret` /
   `vorelis-app-metrics-token` / `vorelis-discord-client-id` / `vorelis-discord-client-secret` /
   `vorelis-bot-token` / `vorelis-s3-access-key` / `vorelis-s3-secret-key` を作成し、
   `bwSecretId` を実値に更新済み。**Discord の 3 つは `PENDING`** なので、Discord アプリ作成後に値を差し替える。
   各 namespace の BitwardenSecret は `bitwarden-sec`（トークン）を参照するため、この namespace にも
   同じ Secret が必要（external-secrets-system の `bitwarden-secrets-manager-token` をコピーした）。

4. **Discord アプリ**  
   - OAuth2 リダイレクト: `https://vorelis.kigawa.net/api/v1/auth/discord/callback`
   - Bot 権限: View Channels / Connect / Send Messages / Embed Links / Attach Files
   - Gateway Intent: `GUILD_VOICE_STATES`（ロール変更を即時反映するなら `GUILD_MEMBERS` も）

5. **DNS**  
   `vorelis.kigawa.net` を Cloudflare でクラスタへ向ける（他の `*.kigawa.net` と同じ経路）。

## デプロイ状況（2026-12-01）

**監視・バックアップも稼働確認済み**:
- ServiceMonitor 3 本（api×2 / worker）が Prometheus（release=prometheus-helm）に scrape され、すべて up
- PrometheusRule `vorelis`（11 ルール）が読み込まれている
- `vorelis-backup-test` Job で `mariadb-dump` → `s3://vorelis-backups/db/test/...` の書き込みを確認


- `main` にマージ済み。ArgoCD アプリ `kigawa-net-vorelis-app` は **Synced / Healthy**
- api 2 / worker 1 / web 2 / db 1 が Running、`https://vorelis.kigawa.net/healthz` は `{"status":"ok"}`
- ログインは Discord の認可画面まで遷移する（クライアント ID は `PENDING` のため実ログインは不可）
- bot は 0 レプリカ（Discord のトークンと Guild/VC 設定待ち）
- 初回の Flyway は 1 レプリカで実行した（同時起動で失敗したため）。`startupProbe` で最大 10 分待つ設定にしてある
- 検証用の Job（`vorelis-dbcheck` / `vorelis-dbreset2`）が namespace に残っている。TTL で消えるか、手動で削除する

## 起動の順序

1. 上の準備ができたら `kigawa-net-k8s` の `main` にマージ（ArgoCD が同期）
2. `kubectl -n kigawa-net-vorelis get pods` で api / worker / web が Running になることを確認
3. `curl https://vorelis.kigawa.net/healthz` が `{"status":"ok"}`
4. Bot を有効化する:
   - `vorelis-config-cm.yaml` の `VORELIS_GUILD_ID` / `VORELIS_CHANNEL_ID` を実値に
   - `kubectl -n kigawa-net-vorelis scale deploy/vorelis-bot --replicas=1`
   - 実際の確認はアプリ側の `docs/operations/first-connection.md` と
     `scripts/first-connection.sh` の手順に沿って行う

## 手動で適用したリソース

`kigawa-system-rook-ceph` は kigawa-net AppProject の対象外なので、次の 2 つは ArgoCD 管理外:

- `docs/manual/vorelis-s3-ingress.yaml` — `vorelis-s3.kigawa.net` → Ceph RGW（署名付き URL 用の公開経路）
- api Deployment の `VORELIS_S3_ENDPOINT=https://vorelis-s3.kigawa.net`

恒久化するには AppProject に `kigawa-system-rook-ceph` を足すか、rook-ceph を管理しているアプリへ移す。

## 注意

- **1 Bot = 1 VC**（Discord の制約）。複数 VC は Bot アカウントごとに別 Deployment と別トークンが必要。
- bot と worker は**同じスプール**を見る必要がある（RWX PVC）。RWO しか使えない場合は同一ノードに固定する。
- `/metrics` は Ingress に載せない（クラスタ内スクレイプ専用、トークン必須）。
- 保持期間（`VORELIS_RETENTION_DAYS`）は既定 0（無効）。有効化すると録音が自動削除される。
- DB のユーザーは Flyway 実行のため DDL 権限を持つ。分離するなら migrator ユーザーを追加する。
