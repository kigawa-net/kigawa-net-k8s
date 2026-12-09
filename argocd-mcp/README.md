# argocd-mcp 手動トークン運用

`mcp-for-argocd` が使う ArgoCD API トークン (`argocd-mcp-token` Secret) は
**手動管理**である。Bitwarden 連携はしない。

## 背景

以前は placeholder の BitwardenSecret (`argocd-token-bws.yml`,
`bwSecretId: REPLACE_WITH_BITWARDEN_SECRET_ID`) が Git 管理されており、
ArgoCD sync のたびに Secret を空に巻き戻していた。2026-12-09 に Git から削除済み。

## 発行・更新手順

1. `argocd-cm` の `accounts.mcp` を `apiKey, login` にする
2. `argocd-secret` に `accounts.mcp.password` (bcrypt ハッシュ) を入れる
3. `argocd login argocd.kigawa.net --username mcp ...` でログイン
4. `argocd account generate-token --account mcp` で発行
5. `argocd-mcp-token` Secret の `token` に格納
6. `accounts.mcp` を `apiKey` に戻し、`accounts.mcp.password` を削除
7. `deploy/mcp-for-argocd` を rollout restart

一時パスワード等の平文はチャット・Git に残さない。
