# baton（Baton 本体）を k8s で冗長化する

`baton.kigawa.net` の Baton を、main ホスト(192.168.1.242)の systemd から k8s の
Deployment(`replicas: 2`)へ移す。ノード障害・ローリング更新・pod のクラッシュで
UI と OIDC ログインが落ちないようにする。

```
ブラウザ → Cloudflare → ionos → HAProxy Ingress → Service baton
  → pod (baton) ×2 → http://192.168.1.242:4096 (OpenCode main) / pod の OpenCode
```

- 設定・状態は main の NFS export を**同じパス**にマウントして共有する:
  `~/.config/baton`、`~/.local/state/baton`、`~/.local/state/opencode`（`service.json`・
  pod のパスワード・secrets）、`~/.config/opencode`（gh の認証）、`~/dev`
- 定期送信・自動更新・credential 同期・warm は、`~/.local/state/baton/leader.lock` を
  flock で取った 1 pod だけが行う。定期送信は送信前に `lastRun` を確定するので、
  送信中にリーダーが落ちても二重に送らない
- 自動更新は `BATON_AUTO_UPDATE=0` で止める。更新はイメージのタグ更新で行う
- ブラウザは HAProxy の `session-cookie-name` で同じ pod に寄せる。API クライアントは
  ラウンドロビン
- `/exec`・`/terminal` は **pod の中**で動く（NFS の `~/dev` と gh は使えるが、
  main ホストの `systemctl --user` などは使えない）。クリップボード添付は pod では使えない

## 前提

1. NFS export（`infra` の `hardware/main`）に `~/.config/baton` と `~/.local/state/baton` を追加して apply する
2. イメージ `harbor.kigawa.net/private/baton` をビルドして push する
   （baton リポジトリの `.github/workflows/image.yml`。初回は workflow_dispatch）
3. namespace に `harbor-registry` の imagePullSecret がある（既存の backend と同じ）

## 有効化

```bash
# 1. Deployment/Service/RBAC/PDB を作る（このディレクトリ）
#    ArgoCD(kigawa-net-opencode)が main マージで同期する
kubectl --context prod -n kigawa-net-opencode get deploy,pod -l app=baton

# 2. 2 pod が Ready になり、/health が返ることを確認する
kubectl --context prod -n kigawa-net-opencode port-forward deploy/baton 8788:8788
curl -s http://127.0.0.1:8788/health | python3 -m json.tool

# 3. Ingress を Service baton に切り替える（baton-ingress.yaml。マージ済みなら不要）

# 4. main ホストの systemd 版を止める（移行直後の二重実行を防ぐ）
systemctl --user disable --now baton baton-health.timer
```

`/health` の `leader` は pod ごとに 1 つだけ `true` になる。再起動しても
`leader.lock` を取った側が引き継ぐ。

## 戻し方

```bash
# Ingress を baton-proxy(socat → main:8788) に戻す（baton-proxy-*.yaml は残してある）
# その後、main ホストで
systemctl --user enable --now baton baton-health.timer
```

ホスト版と pod 版は同時に動かさない。新しい版どうしなら `leader.lock` で
定期送信は片方だけになるが、移行直後はホスト版が古いことがある。

## 注意

- **node `main` には置かない**（`nodeAffinity` で除外済み）。main は NFS サーバ自身で、
  main 上の pod が自分の NFS export をマウントすると空になる/固まる（2026-12-15）
- `/exec` と `/terminal` の実行環境が main ホストから pod に変わる。apt などの
  ホスト操作はできない。pod の寿命で消えるものは Dockerfile に入れる
- 利用上限の学習（どのモデルが 429 か）と自動再送の見張りは pod ごとのメモリにある。
  ブラウザは Cookie で同じ pod に寄るが、別端末・API クライアントは分かれうる
- `history.json` / `usage.json` / `backends.json` は共有ファイルなので、2 pod が
  同時に書くと後勝ちになる（頻度は低い）
- OpenCode main が落ちている間も UI と OIDC は動くが、`main` バックエンドへの
  送信は 503 になる
