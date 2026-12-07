# Vorelis の Kubernetes マニフェスト

Discord VC の録音・保存・検索を行うセルフホスト型システム。
アプリのリポジトリは [kigawa-net/vorelis](https://github.com/kigawa-net/vorelis)。

## 構成

| リソース | 内容 |
|---|---|
| `ns.yaml` | Namespace `kigawa-net-vorelis` |
| `vorelis-db-repl.yaml` | MariaDB 非同期レプリケーション（primary + replica 2、operator） |
| `vorelis-db-repl-user.yaml` | アプリ用 DB ユーザー（接続上限 200） |
| `vorelis-db-repl-backup-tpl.yaml` | レプリカ bootstrap/restore 用 PhysicalBackup テンプレート |
| `vorelis-spool-pvc.yaml` | bot と worker が共有するスプール（RWX, rook-cephfs 20Gi） |
| `vorelis-config-cm.yaml` | 非秘密の環境変数 |
| `vorelis-secrets-bws.yaml` | Bitwarden SM から Secret へ同期（DB / アプリ / S3） |
| `vorelis-api.yaml` + `-svc` | 管理 API（2 レプリカ） |
| `vorelis-worker.yaml` | ジョブ実行（1 レプリカ、ffmpeg 同梱） |
| `vorelis-bot.yaml` | 録音 bot 1（Bot アカウント 1） |
| `vorelis-bot-2.yaml` | 2 つ目の録音 bot（複数 VC 用、1 レプリカ） |
| `vorelis-web.yaml` + `-svc` | Web UI（nginx、`/api` を api へプロキシ） |
| `vorelis-ingress.yaml` | `vorelis.kigawa.net` → web |
| `vorelis-pdb.yaml` | API/Web の PodDisruptionBudget（minAvailable 1） |
| `vorelis-backup-cronjob.yaml` | 日次の DB ダンプを S3（`vorelis-backups`）へ |
| `vorelis-db-metrics.yaml` | mysqld-exporter（各 DB Pod の遅延・接続数）。Secret は Git 管理外 |
| `grafana-vorelis-deploy.yaml` + `-svc` | vorelis 専用 Grafana（`/grafana/`、Guild 管理者のみ閲覧可。DB は emptyDir） |
| `grafana-vorelis-cfg-cm.yaml` | Grafana の datasource / ダッシュボードの provisioning |
| `grafana-vorelis-netpol.yaml` | Grafana への到達を vorelis web Pod のみに限定 |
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

## 複数 VC（Bot アカウントを増やす）

**1 Bot アカウント = 1 VC**（Discord の制約、[ADR 0035](https://github.com/kigawa-net/vorelis/blob/main/docs/adr/0035-multi-vc-leases.md)）。
同じ Guild の複数 VC を同時に録音するには、Bot アカウントごとに Deployment を分ける。

2 つ目用に `vorelis-bot-2.yaml` を用意してある（`replicas: 1`）。有効化する手順:

1. Discord Developer Portal で 2 つ目の Bot トークンを発行する。
2. Secret `vorelis-bot-2` の `VORELIS_TOKEN` にトークンを入れる:

   ```sh
   kubectl -n kigawa-net-vorelis create secret generic vorelis-bot-2 \
     --from-literal=VORELIS_TOKEN='<2つ目のBotトークン>' \
     --dry-run=client -o yaml | kubectl apply -f -
   ```

3. 2 つ目の Discord アプリの Bot を対象 Guild に招待し、対象 VC の閲覧と接続を許可する。
4. 既定 VC を固定するなら `vorelis-bot-2.yaml` の `VORELIS_CHANNEL_ID` を実値にする。
   空のままなら `/record start` を実行した人の VC、または自動録音ポリシーに従う。
5. `replicas` が 1 であることを確認して main にマージする（ArgoCD が同期する）。

Bitwarden で管理する場合は、`vorelis-secrets-bws.yaml` の `vorelis-app` に `bot-token-2` を追加し、
`VORELIS_TOKEN` の参照先を `vorelis-app` / `bot-token-2` に変える。

3 つ目以降は `vorelis-bot-2.yaml` をコピーし、次を変える:

- `metadata.name` / `spec.selector.matchLabels.app` / Pod の `app` ラベル（例: `vorelis-bot-3`）
- `VORELIS_TOKEN` の secretKeyRef（例: Secret `vorelis-bot-3` / キー `VORELIS_TOKEN`）
- `VORELIS_INSTANCE_ID`（例: `vorelis-bot-3`）
- `VORELIS_CHANNEL_ID`

`vorelis.kigawa.net/role: bot` ラベルを付けた Pod は、Service `vorelis-bot` と ServiceMonitor
`vorelis-bot` がまとめてスクレイプする。DB の `recording_leases` がチャンネル単位で二重録音を防ぐが、
同じトークンを複数 Deployment に設定しないこと。

## Grafana（ダッシュボード）

`https://vorelis.kigawa.net/grafana/` に vorelis 専用の Grafana を配信する
（既存の prometheus.kigawa.net の Grafana は無改変。設計は vorelis の ADR 0050）。

- 認可は vorelis web の nginx が `auth_request` で `GET /api/v1/grafana/auth` に問い合わせる。
  セッションが無いと 401 → Discord ログインへ、Guild の管理権限が無いと 403、
  許可されると 204 + `X-WEBAUTH-USER` が Grafana の auth proxy へ渡る（追加ログイン不要）。
- ロールは Viewer（閲覧のみ）。NetworkPolicy `grafana-vorelis` で vorelis web の Pod からのみ到達可能。
- ダッシュボードは ConfigMap `grafana-vorelis-provisioning` が
  `grafana-dashboard-vorelis` を file provisioning で読み込む。datasource は uid `prometheus`。
- `grafana.db` は **emptyDir**（RBD に載せない）。ユーザーは auth proxy が毎回自動作成し、
  ダッシュボードは ConfigMap 由来で、管理者パスワードも env なので失っても即座に復元できる。
  RBD に置いた場合、Ceph の遅延で初回マイグレーションが完了せず liveness に殺されていた
  （実測 50 MiB fsync で 45 秒）。

### 管理者パスワード（Git 管理外）

Secret `grafana-vorelis-admin`（キー `admin-password`）はマニフェストに無い。初回に作る:

```sh
kubectl --context prod -n kigawa-net-vorelis create secret generic grafana-vorelis-admin \
  --from-literal=admin-password="$(openssl rand -base64 24)"
```

無くした/作り直すときは Grafana を一度停止してリセットする:

```sh
kubectl --context prod -n kigawa-net-vorelis exec deploy/grafana-vorelis -- \
  grafana-cli admin reset-admin '<新しいパスワード>'
```

### 確認

```sh
# 外部経路（Cloudflare を通る）。未ログインなら 302 が返れば認可が効いている
curl --resolve vorelis.kigawa.net:443:<Cloudflare の IP> -sI https://vorelis.kigawa.net/grafana/
kubectl --context prod -n kigawa-net-vorelis get pods -l app=grafana-vorelis
```

## 注意

- **1 Bot = 1 VC**（Discord の制約）。複数 VC は上の「複数 VC」の手順で Deployment とトークンを分ける。
- bot と worker は**同じスプール**を見る必要がある（RWX PVC）。RWO しか使えない場合は同一ノードに固定する。
- `/metrics` は Ingress に載せない（クラスタ内スクレイプ専用、トークン必須）。
- 保持期間（`VORELIS_RETENTION_DAYS`）は既定 0（無効）。有効化すると録音が自動削除される。
- DB のユーザーは Flyway 実行のため DDL 権限を持つ。分離するなら migrator ユーザーを追加する。

## 障害時の見方（2026-12-02 の 502 から）

- **502 が出たら、まず `kubectl -n kigawa-net-vorelis get endpoints vorelis-api`。**
  空なら Pod が Ready でないか、配置が偏ってノードごと落ちている。
- api / web は `topologySpreadConstraints`（`ScheduleAnyway`）でノードに分散させている。
  **`DoNotSchedule` に変えないこと**。maxSurge の追加 Pod が置けずローリングが止まる。
- レプリカ DB のアプリユーザーは `vorelis-db-repl-user`（`maxUserConnections: 200`）。
  ad-hoc に `User` を作ると既定 20 になり、api のローリング更新で新 Pod が
  `PoolInitializationException` で CrashLoop する（api×2 + worker + bot で 20 を使い切るため）。
  確認は `kubectl -n kigawa-net-vorelis get user.k8s.mariadb.com` の MAXCONNS。
- `k8s-worker5` はメモリ空きが 15% 前後で kubelet が数時間おきに NotReady になる。
- **DB の書き込みが遅い・レプリカ遅延が大きいときは Ceph を疑う。**
  `kubectl -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph status` と
  `ceph osd perf` を見る。2026-12-03 は全体リカバリ（28 時間、153 PG が backfill_wait）で
  `vorelis-db-repl-2` の SQL スレッドが D 状態のまま 25 分止まり、遅延が 260 秒になった。
  RBD の write latency が秒単位になっている間は DB Pod の再起動や重い DDL をしない。
- DB メトリクスは `vorelis-db-metrics`（mysqld-exporter）が各 Pod を直接見る。
  ユーザー `vorelis_metrics` と Secret `vorelis-db-metrics`（`username` / `password`）は
  **Git 管理外**なので、クラスタ再構築時は作り直す（手順はマニフェスト冒頭のコメント）。
- `CreateContainerConfigError` で Pod が起動しないときは Secret のキー不足を疑う。
  `BitwardenSecret` は `onlyMappedSecrets: true` なので **`spec.map` に無いキーは同期のたびに消える**。
  Deployment に `secretKeyRef` を足すときは、先に `vorelis-secrets-bws.yaml` の map へ追加する。
  map にあるのに Secret に無い場合は operator の同期失敗（429 等）を確認する:
  `kubectl -n kigawa-net-vorelis get bitwardensecret vorelis-app -o jsonpath='{.status}'`。
  bot は 1 レプリカで録音を持つため nodeAffinity で worker5 を避けている。
- 監視: 外形 `/healthz`（Probe `vorelis-health`、30 秒）と STT `/health`
  （Probe `vorelis-stt-health`）、Grafana ダッシュボード `vorelis-overview`。
  アラートは `vorelis-prometheusrule.yaml`（外形・エンドポイント・STT・コンテナ再起動・
  worker/STT メモリ・DB 遅延/スレッド停止/接続数・バックアップ鮮度）。一覧と一次対応は
  vorelis リポジトリの `docs/operations/monitoring.md`。
