# sm-operator (Bitwarden Secrets Manager operator) 廃止

日付: 2026-12-17

> **実施済み (2026-12-17)**: 下記の手順は完了している。今回の削除対象 Secret 102 件の
> バックアップ実体は `/data/opencode/state/smop-backup/{47,extra}/` (恒久領域) にある。
> BWS 由来 Secret の更新は手動 (`kubectl patch secret`) で行う。

## 背景

- `sm-operator` は Bitwarden API のレート制限 (429) や machine token 失効 (401 invalid_client) で
  安定動作しなかった (2026-12 の運用記録参照)。
- Secret の実値の正本は BWS / OpenBao 側に置かれる方向のため、クラスタ内 operator による
  自動同期をやめて手動 + 配布 CronJob の構成に移行する。

## このリポジトリの変更

- `apps/bitwarden-sm-operator-app.yml` を削除 (chart `sm-operator` v1.1.0, ns `sm-operator-system`)
- `apps/apps-app.yml` の AppProject destinations から `sm-operator-system` を削除
- `argocd-config/kigawa-net-k8s-ci-{dryrun,wireguard}-rbac.yml` の `sm-operator-system` RoleBinding を削除
- `kind: BitwardenSecret` のマニフェスト 47 ファイルを削除
- README / CLAUDE.md のシークレット管理セクションを更新

## マージ前にやること (クラスタ側)

operator 管理下の Secret は CRD 削除時に ownerReference 経由で一緒に消える。
**マージ前に必ずバックアップを取る。**

```bash
# バックアップ (下の一覧の全 Secret)
mkdir -p /tmp/smop-backup
while read -r ns name; do
  kubectl get secret "$name" -n "$ns" -o yaml > "/tmp/smop-backup/${ns}__${name}.yaml" || echo "MISSING $ns/$name"
done <<'LIST'
arc-runners arc-github-secret
arc-runners arc-github-secret-jiku
arc-runners arc-github-secret-kigawa-net
arc-runners arc-github-secret-kigawa01
karmada-etcd karmada-etcd-server
karmada-system karmada-etcd-cert
kigawa-net-ai-scheduler-dev ai-scheduler
kigawa-net-ai-scheduler-dev ai-scheduler-db
kigawa-net-ai-scheduler-stg ai-scheduler
kigawa-net-ai-scheduler-stg ai-scheduler-db
kigawa-net-fortis fortis-s3
kigawa-net-keruta-dev kicl-web
kigawa-net-keruta-dev ktcl-front
kigawa-net-keruta-dev ktcl-k8s
kigawa-net-keruta-dev ktse
kigawa-net-keruta-dev mariadb-k8s
kigawa-net-keruta-dev mariadb-ktse
kigawa-net-keruta-main ktcl-front
kigawa-net-keruta-main ktcl-k8s
kigawa-net-keruta-main ktse
kigawa-net-keruta-main mariadb-k8s
kigawa-net-keruta-main mariadb-ktse
kigawa-net-keruta-stg kicl-web
kigawa-net-keruta-stg ktcl-front
kigawa-net-keruta-stg ktcl-k8s
kigawa-net-keruta-stg ktse
kigawa-net-keruta-stg mariadb-k8s
kigawa-net-keruta-stg mariadb-ktse
kigawa-net-kivra-dev kivra-agent-client
kigawa-net-kivra-dev kivra-github-app
kigawa-net-kivra-dev-agent kivra-agent-proxy-keycloak
kigawa-net-llm-proxy litellm
kigawa-net-llm-proxy litellm-opencode-dev-key
kigawa-net-llm-ui open-webui
kigawa-net-lp-main lp
kigawa-net-maas maas-postgres
kigawa-net-maas maas-secret
kigawa-net-mc-ftb-mc ftb-mc-secret
kigawa-net-nextcloud nextcloud-db
kigawa-net-nextcloud nextcloud-mariadb-sec
kigawa-net-nextcloud nextcloud-oidc-sec
kigawa-net-nextcloud nextcloud-sec
kigawa-net-openbao cloudflare-token
kigawa-net-opencode opencode-oauth2-proxy-secret
kigawa-net-secret-provider cloudflare-token-issuer
kigawa-net-secret-provider harbor-sec
kigawa-net-vorelis vorelis-db
LIST
```

## マージ後の流れ

1. ArgoCD が自動同期:
   - `bitwarden-sm-operator` Application が prune で削除 → Helm リリース削除 →
     CRD `bitwardensecrets.k8s.bitwarden.com` 削除 → 全 BitwardenSecret CR が GC →
     ownerReference 経由で管理下 Secret も削除される
   - 各 app 配下の `*-bws*` ファイル削除分も同時に prune される
2. **すぐに** Secret を再作成する (ownerReference を外して apply):

```bash
while read -r ns name; do
  f="/tmp/smop-backup/${ns}__${name}.yaml"
  [ -f "$f" ] || continue
  python3 -c "import sys,yaml; d=yaml.safe_load(open('$f')); d['metadata'].pop('ownerReferences',None); a=d['metadata'].get('annotations') or {}; a.pop('kubectl.kubernetes.io/last-applied-configuration',None); d['metadata']['annotations']=a; yaml.safe_dump(d,open('$f','w'))"
  kubectl apply -f "$f"
done <<'LIST'
arc-runners arc-github-secret
arc-runners arc-github-secret-jiku
arc-runners arc-github-secret-kigawa-net
arc-runners arc-github-secret-kigawa01
karmada-etcd karmada-etcd-server
karmada-system karmada-etcd-cert
kigawa-net-ai-scheduler-dev ai-scheduler
kigawa-net-ai-scheduler-dev ai-scheduler-db
kigawa-net-ai-scheduler-stg ai-scheduler
kigawa-net-ai-scheduler-stg ai-scheduler-db
kigawa-net-fortis fortis-s3
kigawa-net-keruta-dev kicl-web
kigawa-net-keruta-dev ktcl-front
kigawa-net-keruta-dev ktcl-k8s
kigawa-net-keruta-dev ktse
kigawa-net-keruta-dev mariadb-k8s
kigawa-net-keruta-dev mariadb-ktse
kigawa-net-keruta-main ktcl-front
kigawa-net-keruta-main ktcl-k8s
kigawa-net-keruta-main ktse
kigawa-net-keruta-main mariadb-k8s
kigawa-net-keruta-main mariadb-ktse
kigawa-net-keruta-stg kicl-web
kigawa-net-keruta-stg ktcl-front
kigawa-net-keruta-stg ktcl-k8s
kigawa-net-keruta-stg ktse
kigawa-net-keruta-stg mariadb-k8s
kigawa-net-keruta-stg mariadb-ktse
kigawa-net-kivra-dev kivra-agent-client
kigawa-net-kivra-dev kivra-github-app
kigawa-net-kivra-dev-agent kivra-agent-proxy-keycloak
kigawa-net-llm-proxy litellm
kigawa-net-llm-proxy litellm-opencode-dev-key
kigawa-net-llm-ui open-webui
kigawa-net-lp-main lp
kigawa-net-maas maas-postgres
kigawa-net-maas maas-secret
kigawa-net-mc-ftb-mc ftb-mc-secret
kigawa-net-nextcloud nextcloud-db
kigawa-net-nextcloud nextcloud-mariadb-sec
kigawa-net-nextcloud nextcloud-oidc-sec
kigawa-net-nextcloud nextcloud-sec
kigawa-net-openbao cloudflare-token
kigawa-net-opencode opencode-oauth2-proxy-secret
kigawa-net-secret-provider cloudflare-token-issuer
kigawa-net-secret-provider harbor-sec
kigawa-net-vorelis vorelis-db
LIST
```

3. 検証:
   - `kubectl get crd | grep bitwarden` が空になる
   - 影響アプリの Pod が Secret を参照できている (keruta / nextcloud / maas / litellm / vorelis /
     open-webui / kivra / ai-scheduler / ftb-mc / lp / fortis / arc runners)
   - `arc-runners` の runner Pod が GitHub App 認証で起動する
   - `kigawa-net-fortis` の backup CronJob が成功する
4. 後片付け:
   - `kubectl delete ns sm-operator-system` (CreateNamespace で作られた namespace は ArgoCD が消さない)
   - `argocd app list` に残骸がないこと

## 継続するもの

- `bitwarden-sync-crn`: BWS machine account トークンを各 ns の `bitwarden-sec` に配布 (継続)
- `harbor-sync-crn` / `cloudflare-sync-crn`: `harbor-registry` / `cloudflare-token` を配布 (継続)
- ただし供給元の `kigawa-net-secret-provider/harbor-sec` と
  `kigawa-net-secret-provider/cloudflare-token-issuer` は operator 同期元だったため、
  BWS の項目から手動再作成が必要 (バックアップからでも可)

## ロールバック

本変更の revert コミットをマージすれば operator が再展開され、
BWS の項目から各 Secret が自動再作成される。BWS 側の項目は削除しないこと。

## 影響 Secret 一覧 (バックアップ対象)

| namespace | secret |
|---|---|
| `arc-runners` | `arc-github-secret` |
| `arc-runners` | `arc-github-secret-jiku` |
| `arc-runners` | `arc-github-secret-kigawa-net` |
| `arc-runners` | `arc-github-secret-kigawa01` |
| `karmada-etcd` | `karmada-etcd-server` |
| `karmada-system` | `karmada-etcd-cert` |
| `kigawa-net-ai-scheduler-dev` | `ai-scheduler` |
| `kigawa-net-ai-scheduler-dev` | `ai-scheduler-db` |
| `kigawa-net-ai-scheduler-stg` | `ai-scheduler` |
| `kigawa-net-ai-scheduler-stg` | `ai-scheduler-db` |
| `kigawa-net-fortis` | `fortis-s3` |
| `kigawa-net-keruta-dev` | `kicl-web` |
| `kigawa-net-keruta-dev` | `ktcl-front` |
| `kigawa-net-keruta-dev` | `ktcl-k8s` |
| `kigawa-net-keruta-dev` | `ktse` |
| `kigawa-net-keruta-dev` | `mariadb-k8s` |
| `kigawa-net-keruta-dev` | `mariadb-ktse` |
| `kigawa-net-keruta-main` | `ktcl-front` |
| `kigawa-net-keruta-main` | `ktcl-k8s` |
| `kigawa-net-keruta-main` | `ktse` |
| `kigawa-net-keruta-main` | `mariadb-k8s` |
| `kigawa-net-keruta-main` | `mariadb-ktse` |
| `kigawa-net-keruta-stg` | `kicl-web` |
| `kigawa-net-keruta-stg` | `ktcl-front` |
| `kigawa-net-keruta-stg` | `ktcl-k8s` |
| `kigawa-net-keruta-stg` | `ktse` |
| `kigawa-net-keruta-stg` | `mariadb-k8s` |
| `kigawa-net-keruta-stg` | `mariadb-ktse` |
| `kigawa-net-kivra-dev` | `kivra-agent-client` |
| `kigawa-net-kivra-dev` | `kivra-github-app` |
| `kigawa-net-kivra-dev-agent` | `kivra-agent-proxy-keycloak` |
| `kigawa-net-llm-proxy` | `litellm` |
| `kigawa-net-llm-proxy` | `litellm-opencode-dev-key` |
| `kigawa-net-llm-ui` | `open-webui` |
| `kigawa-net-lp-main` | `lp` |
| `kigawa-net-maas` | `maas-postgres` |
| `kigawa-net-maas` | `maas-secret` |
| `kigawa-net-mc-ftb-mc` | `ftb-mc-secret` |
| `kigawa-net-nextcloud` | `nextcloud-db` |
| `kigawa-net-nextcloud` | `nextcloud-mariadb-sec` |
| `kigawa-net-nextcloud` | `nextcloud-oidc-sec` |
| `kigawa-net-nextcloud` | `nextcloud-sec` |
| `kigawa-net-openbao` | `cloudflare-token` |
| `kigawa-net-opencode` | `opencode-oauth2-proxy-secret` |
| `kigawa-net-secret-provider` | `cloudflare-token-issuer` |
| `kigawa-net-secret-provider` | `harbor-sec` |
| `kigawa-net-vorelis` | `vorelis-db` |

## フォローアップ (別 PR)

- infra リポジトリ `docs/manual-secrets.md` の解消条件列
  (「BWS 復旧後、BitwardenSecret 管理に移行」は廃止により無効)
- infra リポジトリ `platform/*/outputs.tf` の description
  (「set as bwSecretId in a BitwardenSecret CRD」という説明の修正)
  Terraform の BWS 項目自体はロールバック用に維持する

## 遭遇した障害と復旧 (2026-12-19)

- `kigawa-net-vorelis` の `vorelis-app` が `bot-token` キー欠けのまま再作成され、
  `vorelis-bot` が 12/18 から 12/19 まで CreateContainerConfigError で停止した。
- BWS のデータ自体は削除されておらず、機械アカウントのアクセストークンで復元できた:
  `bws secret get <id>` → `kubectl -n kigawa-net-vorelis patch secret vorelis-app
  -p '{"stringData":{"bot-token":"…"}}'` → bot pod を削除して 1/1 Running。
- vorelis の Secret は全て BWS に残っている（`vorelis-bot-token` /
  `vorelis-app-session-secret` / `vorelis-app-metrics-token` / `vorelis-db-pass` 等、
  `bws secret list` で確認できる）。手動再作成時は BWS との突き合わせを推奨。
- 教訓: Secret を手動再作成するときは BWS の鍵一覧と diff を取る。欠落キーは
  Pod が起動しない形で即露見するが、参照されるまで気付けない場合もある。
