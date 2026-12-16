#!/usr/bin/env bash
# kubectl をこの pod で使えるようにする（再起動後に再実行すること）。
# 永続化場所: /home/kigawa/.config/opencode/bin/ (NFS のため pod 再作成をまたぐ)
# 使い方: bash /home/kigawa/.config/opencode/bin/setup-kubectl.sh
set -euo pipefail

PERSIST_BIN="/home/kigawa/.config/opencode/bin/kubectl"
LOCAL_BIN="$HOME/.local/bin/kubectl"
KUBECONFIG_FILE="$HOME/.kube/config"
SA_DIR="/var/run/secrets/kubernetes.io/serviceaccount"

# 1. kubectl 本体 (永続コピーがなければダウンロード)
mkdir -p "$HOME/.local/bin" "$HOME/.kube"
if [ ! -x "$PERSIST_BIN" ]; then
  echo "downloading kubectl (stable) to $PERSIST_BIN ..."
  mkdir -p "$(dirname "$PERSIST_BIN")"
  python3 - "$PERSIST_BIN" <<'EOF'
import sys, os, urllib.request
dest = sys.argv[1]
ver = urllib.request.urlopen("https://dl.k8s.io/release/stable.txt", timeout=30).read().decode().strip()
url = f"https://dl.k8s.io/release/{ver}/bin/linux/amd64/kubectl"
print("version:", ver)
with urllib.request.urlopen(url, timeout=300) as r, open(dest, "wb") as f:
    while True:
        c = r.read(1024 * 256)
        if not c:
            break
        f.write(c)
os.chmod(dest, 0o755)
print("saved", dest)
EOF
fi
if [ ! -x "$LOCAL_BIN" ]; then
  cp "$PERSIST_BIN" "$LOCAL_BIN"
  chmod +x "$LOCAL_BIN"
fi

# 2. PATH (対話シェル用に ~/.bashrc へ追記。 ephemeral なので再実行で復元)
if ! grep -q '.local/bin' "$HOME/.bashrc" 2>/dev/null; then
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
fi
export PATH="$HOME/.local/bin:$PATH"

# 3. in-cluster kubeconfig (SA トークンはローテートするため毎回作り直す)
NS=$(cat "$SA_DIR/namespace")
K="$LOCAL_BIN"
export KUBECONFIG="$KUBECONFIG_FILE"
"$K" config set-cluster in-cluster --server=https://10.96.0.1:443 \
  --certificate-authority="$SA_DIR/ca.crt" --embed-certs=true >/dev/null
"$K" config set-credentials sa-user --token="$(cat "$SA_DIR/token")" >/dev/null
"$K" config set-context in-cluster --cluster=in-cluster --user=sa-user --namespace="$NS" >/dev/null
"$K" config use-context in-cluster >/dev/null

echo "kubectl: $("$K" version --client=true 2>/dev/null | head -n 1)"
echo "context: $("$K" config current-context)"
echo "namespace: $NS"
echo "注意: この pod の SA(default) にはほぼ権限がありません。"
echo "  kubectl auth can-i --list -n $NS で確認できます。"
echo "  prod 操作には別途 prod 用 kubeconfig が必要です。"
