# hakoniwa pyrite（mc-forge）Phase 0〜1 マニフェスト

Minecraft 1.20.1 / Forge 47.4.32 / Java 17。設計は hakoniwa-pyrite-mod リポジトリの
`docs/design.md` / `docs/implementation-plan.md` が正本。

このディレクトリは旧 PR #989（CLOSED）を設計確定版の **Phase 0〜1 分**に絞って出し直したもの。
Refs #988, #989, #990。探索サーバー（Phase 6）・公開設定（Phase 7）は別 PR。

## 構成

| ファイル | 内容 |
|---|---|
| `sts.yml` | メインサーバー StatefulSet（itzg/minecraft-server:java17 digest 固定、heap 6G、PVC 50Gi rook-ceph-rbd） |
| `svc.yml` | ClusterIP + mc-router annotation（`hakoniwa-pyrite.kigawa.net` と `hakoniwa.kigawa.net` の両方、auto-scale 無効） |
| `configmap.yml` | MODS_FILE: **OPAC を除いた 23jar**（公式配布 URL でバージョン固定）＋オリジナル mod（Release の `-all.jar`） |
| `mariadb.yml` | MariaDB Operator: `mariadb-hakoniwa`（正本）、Database `hakoniwa_pyrite`、User `hakoniwa`、Grant |
| `valkey.yml` | Valkey 8.0 単一ノード（512MB、noeviction、AOF everysec）、ClusterIP `mc-forge-valkey:6379` |

### 旧 PR #989 からの差分（設計確定版）

| 項目 | 旧 PR #989 | この PR（Phase 0〜1 分） |
|---|---|---|
| 土地保護 | OPAC 入り（initContainer で claim 設定パッチ） | **OPAC 除去**。オリジナル mod の 3D 区画保護に一本化（OPAC パッチ削除） |
| DB / キャッシュ | なし | **MariaDB 専用インスタンス（Operator）＋ Valkey 専用インスタンス**を追加 |
| mod 一覧 | 24jar（OPAC 含む） | **23jar ＋ オリジナル mod jar**（`hakoniwa-pyrite-mod` Release の `-all.jar`） |
| 接続先 | `hakoniwa-pyrite.kigawa.net` のみ | `hakoniwa-pyrite.kigawa.net` と **`hakoniwa.kigawa.net`** の両方 |
| mod 接続設定 | なし | `HAKO_DB_URL` / `HAKO_DB_USER` / `HAKO_DB_PASSWORD` / `HAKO_VALKEY_HOST` / `HAKO_VALKEY_PORT` / `HAKO_VALKEY_PASSWORD` を **Secret 参照のみ**で注入 |
| Lightman's Currency | コイン鋳造・溶解・Coin Mint 無効化 | 同じ（維持） |
| ホワイトリスト | 有効 | 有効のまま（公開は Phase 7） |

## マージ前に必要な手作業（この PR では実施しない）

> マージ＝Argo CD 自動同期で即デプロイ。順序を守る。

1. **Secret 作成**（値は Bitwarden 正本。Git・チャット・ログに出さない）:

   ```bash
   kubectl -n kigawa-net-mc-forge create secret generic mc-forge-mariadb \
     --from-literal=root-password="<redacted>" \
     --from-literal=app-password="<redacted>"
   kubectl -n kigawa-net-mc-forge create secret generic mc-forge-valkey \
     --from-literal=password="<redacted>"
   kubectl -n kigawa-net-mc-forge create secret generic mc-forge-rcon \
     --from-literal=password="<redacted>"
   ```

2. **オリジナル mod の Release `v0.1.0` を公開**しておく（`configmap.yml` の
   `https://github.com/kigawa-net/hakoniwa-pyrite-mod/releases/download/v0.1.0/hakoniwa_pyrite-0.1.0-all.jar`）。
   hakoniwa-pyrite-mod の main に Phase 0 をマージし、`v0.1.0` タグを push すると CI が `-all.jar` を添付する。

3. （Phase 7）DNS: `hakoniwa-pyrite.kigawa.net` / `hakoniwa.kigawa.net` を DNS-only で IONOS ゲートウェイへ。

## 起動時の確認

- `kubectl -n kigawa-net-mc-forge logs mc-forge-0 | grep hakoniwa_pyrite`
  - `MariaDB connected; migrations applied=... currentVersion=6`
  - `hakoniwa_pyrite runtime started: db=true migrations=6 valkey=VALKEY`
- Valkey 障害時は同ログに `switching to MariaDB fallback` が出て、ゲームは継続する

## 未実施（別 PR / 後続フェーズ）

- 探索サーバー（`kigawa-net-mc-forge-explore`、Phase 6）
- 公開設定・DNS 変更・ホワイトリスト解除（Phase 7）
- MariaDB バックアップ CronJob（日次フル＋PITR、SeaweedFS 二次コピー）
- 監視（spark / Valkey メモリ / dirty 滞留）
