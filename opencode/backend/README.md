# opencode-backend: pod版 OpenCode backend (切替運用)
#
# 構成: main の opencode-main.service (`opencode serve --service`) と同じものを
# pod で動かす。state は main と共有 (NFS)、作業場は main の /home/kigawa/dev
# をマウント + 専用 PVC (/scratch) の両方。SQLite 共有のため同時起動は禁止。
# baton 改修は不要 (service.json を毎リクエスト読み直す既存動作 + entrypoint が
# url を NodePort 到達可能アドレスに書き換えるため)。

## 前提 (初回のみ, main 上で sudo 実行)

```bash
# 1. NFS サーバ導入 + exports (prod ノードは 192.168.1.0/24)
sudo apt install -y nfs-kernel-server
sudo tee -a /etc/exports <<'EOF'
/home/kigawa/.local/share/opencode 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)
/home/kigawa/.local/state/opencode 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)
/home/kigawa/.config/opencode 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)
/home/kigawa/dev 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)
EOF
sudo exportfs -ra
sudo ufw allow from 192.168.1.0/24 to any port nfs

# 2. docker daemon 起動 (停止している場合)
sudo systemctl start docker

# 3. harbor pull secret を ns に複写 (初回のみ, sudo 不要)
kubectl --context prod -n develop get secret harbor-registry -o yaml \
  | sed 's/namespace: develop/namespace: kigawa-net-opencode/' \
  | kubectl --context prod apply -f -
```

## ビルド & push (main 上, バイナリはコミットしない)

```bash
cd opencode/backend
cp ~/.opencode/bin/opencode ./opencode   # v2.3.0 固定
docker build -t harbor.kigawa.net/private/opencode-backend:v2.3.0 .
docker push harbor.kigawa.net/private/opencode-backend:v2.3.0
shred -u ./opencode
```

## デプロイ

```bash
# forgejo が source of truth (github は片方向 mirror。github への push 禁止)
git -C /home/kigawa/dev/kigawa-net/kigawa-net-k8s-wt-opencode-backend push forgejo wt/opencode-backend-pod:main
# ArgoCD 同期 or 手動適用:
kubectl --context prod apply -f opencode/backend/pvc-scratch.yaml
kubectl --context prod apply -f opencode/backend/service.yaml
kubectl --context prod apply -f opencode/backend/deployment.yaml
```

## 切替手順 (pod backend を使うとき)

```bash
# 1. main の backend を止める (同時起動禁止: SQLite 破損防止)
systemctl --user stop opencode-main

# 2. pod を起動
kubectl --context prod -n kigawa-net-opencode scale deploy/opencode-backend --replicas=1

# 3. service.json が NodePort URL に書き換わったことを確認
python3 -c "import json;print(json.load(open('/home/kigawa/.local/state/opencode/service.json'))['url'])"
# -> http://192.168.1.242:30080 のはず
curl -s -m 5 http://192.168.1.242:30080/api/info -u opencode:$(python3 -c "import json;print(json.load(open('/home/kigawa/.local/state/opencode/service.json'))['password'])") | head -c 200; echo

# 4. baton はそのまま (service.json 経由で新 backend に繋がる)。動作確認:
curl -s -m 5 http://192.168.1.242:8788/api/sessions -H "Authorization: Bearer <baton-token>" | head -c 200; echo
```

## 戻し方 (main backend に戻すとき)

```bash
kubectl --context prod -n kigawa-net-opencode scale deploy/opencode-backend --replicas=0
systemctl --user start opencode-main
python3 -c "import json;print(json.load(open('/home/kigawa/.local/state/opencode/service.json'))['url'])"
# -> http://127.0.0.1:49374 に戻るはず
```

## 注意

- 切替運用のみ。同時起動は opencode.db (SQLite, 1.1G) 破損の恐れあり。
- pod の pid は service.json に書かれるが main 上に存在しないため、
  baton の `opencode_server_pid()` は None を返す。セッション一覧の
  実行中ヒューリスティクス表示のみ劣化し、リクエスト中継に影響なし。
- `server.password` (opencode.json) は無視される (実測)。認証は毎起動
  ランダム生成される service.json の password のみ。
