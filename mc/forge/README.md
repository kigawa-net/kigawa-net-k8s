# mc-forge（工業＋経済）

Minecraft 1.20.1 / Forge 47.4.32 / Java 17。Create・Mekanism・Thermal・AE2・
Immersive Engineering・Lightman's Currency・FTB Chunks/Teams/Quests 中心の
カスタム構成。mod一覧とバージョンは `configmap.yml` の `mods.txt`
（公式配布URLでバージョン固定）。クライアント側も同版のmodが必要。

接続先: `forge.kigawa.net:25565`（mc-router のホスト名振り分け。
外部到達には DNS の DNS-only A レコード → IONOS ゲートウェイ転送が必要）

## マージ前に必要な手作業

1. RCONパスワードのSecret作成（値は表示しない）:

   ```bash
   kubectl -n kigawa-net-mc-forge create secret generic mc-forge-rcon \
     --from-literal=password="$(openssl rand -hex 24)"
   ```

   namespaceはArgo CDが作るため、Application同期後に作成するか、
   先にnamespaceを作っておく。Bitwardenへの控えも推奨。

2. DNS: `forge.kigawa.net` を Cloudflare のワイルドカード（プロキシ）ではなく
   DNS-only で IONOS ゲートウェイ（ftb.kigawa.net と同じ 74.208.55.86）へ向ける。

## 経済・claim設定

initContainer `patch-config` が起動のたびに生成済みconfigへ冪等に反映する。

- Lightman's Currency: `canMint` / `canMelt` / `canCraftCoinMint` を false
  （コインは運営発行のみ。Mekanism鉱石倍化での無限発行防止）
- FTB Chunks: `max_claimed_chunks: 100` / `max_force_loaded_chunks: 10`

初回起動時はconfig未生成のため素通りする。ホワイトリスト有効・未登録の間は
一般プレイヤーが入れないので、初回起動後に一度再起動して設定を効かせ、
ログで `canMint` 等が false になっていることを確認してから
ホワイトリストへ追加すること。

## 未実施

- バックアップ（restic → SeaweedFS S3、sidecar方式を想定）
- クライアントpack配布（CurseForge/Modrinth形式）
- 管理ショップ・初期配布額などの経済運用
