#!/usr/bin/env bash
# pod 再作成後に kubectl / gh / ssh を復元する（永続領域 = ~/.config/opencode と /nfs/state）。
# 使い方: bash ~/.config/opencode/bin/restore-tools.sh [status]
#
# 入力の置き場所（どちらでもよい）:
#   A. 直接マウント: ~/.kube/config, ~/.config/gh/hosts.yml, ~/.ssh/key/id_ed25519, GH_TOKEN
#   B. 永続 NFS に置く（pod 再作成後も自動で拾う）:
#        /nfs/state/pods/baton/kube/config
#        /nfs/state/pods/baton/gh/hosts.yml  または token
#        /nfs/state/pods/baton/ssh/id_ed25519
set -euo pipefail

PERSIST="/home/kigawa/.config/opencode/bin"
LOCAL="$HOME/.local/bin"
STATE="${XDG_STATE_HOME:-$HOME/.local/state/opencode}"
mkdir -p "$LOCAL" "$HOME/.kube" "$HOME/.config/gh" "$HOME/.ssh/key"

restore() {
  for f in "$@"; do
    [ -x "$PERSIST/$f" ] || continue
    if [ ! -x "$LOCAL/$f" ] || ! cmp -s "$PERSIST/$f" "$LOCAL/$f"; then
      cp "$PERSIST/$f" "$LOCAL/$f"; chmod +x "$LOCAL/$f"; echo "restored $f"
    fi
  done
}
restore kubectl gh ssh scp sftp ssh-keygen ssh-keyscan ssh-add ssh-agent step forgejo-ssh forgejo-renew forgejo-offline-setup

if ! grep -qs '\.local/bin' "$HOME/.bashrc" 2>/dev/null; then
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
fi
export PATH="$LOCAL:$PATH"

# kubeconfig（外部の kubeconfig があればそれを優先）
if [ ! -s "$HOME/.kube/config" ] && [ -s "$STATE/kube/config" ]; then
  cp "$STATE/kube/config" "$HOME/.kube/config"; chmod 600 "$HOME/.kube/config"
  echo "kubeconfig <- $STATE/kube/config"
fi

# SA（in-cluster）: トークンはローテートするので context を作り直す。
# 既存の context は消さず、in-cluster を足すだけ。現在の context が無い/ in-cluster のときだけ切り替える。
SA=/var/run/secrets/kubernetes.io/serviceaccount
if [ -s "$SA/token" ] && [ -s "$SA/ca.crt" ]; then
  export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
  cur=$(kubectl config current-context 2>/dev/null || true)
  kubectl config set-cluster in-cluster --server=https://10.96.0.1:443 \
    --certificate-authority="$SA/ca.crt" --embed-certs=true >/dev/null
  kubectl config set-credentials sa-user --token="$(cat "$SA/token")" >/dev/null
  kubectl config set-context in-cluster --cluster=in-cluster --user=sa-user \
    --namespace="$(cat "$SA/namespace")" >/dev/null
  if [ -z "$cur" ] || [ "$cur" = "in-cluster" ]; then
    kubectl config use-context in-cluster >/dev/null
  fi
  echo "in-cluster context: ready (ns $(cat "$SA/namespace"))"
fi

# gh（hosts.yml 優先、無ければ token から生成）
if [ ! -s "$HOME/.config/gh/hosts.yml" ]; then
  if [ -s "$STATE/gh/hosts.yml" ]; then
    cp "$STATE/gh/hosts.yml" "$HOME/.config/gh/hosts.yml"; chmod 600 "$HOME/.config/gh/hosts.yml"
    echo "gh hosts.yml <- $STATE/gh/hosts.yml"
  elif [ -s "$STATE/gh/token" ]; then
    tok=$(tr -d '\r\n' < "$STATE/gh/token")
    cat > "$HOME/.config/gh/hosts.yml" <<EOF
github.com:
    oauth_token: $tok
    git_protocol: https
    user: kigawa
EOF
    chmod 600 "$HOME/.config/gh/hosts.yml"
    echo "gh hosts.yml <- token"
  fi
fi

# step（Forgejo の OIDC SSH 証明書用の CA 設定）
if [ -d "$STATE/step" ] && [ ! -d "$HOME/.step/certs" ]; then
  mkdir -p "$HOME/.step" && cp -r "$STATE/step/." "$HOME/.step/" && chmod -R go-rwx "$HOME/.step"
  echo "step config <- $STATE/step"
fi

# Forgejo の git 認証（Keycloak OIDC -> step-ca の SSH ユーザー証明書）
# infra の docs/forgejo-oidc-ssh.md 方式。offline refresh token で証明書を自動更新する。
if [ -d "$STATE/forgejo/step" ]; then
  mkdir -p "$HOME/.step"
  for f in forgejo-offline-token forgejo-oidc-client-secret; do
    if [ ! -s "$HOME/.step/$f" ] && [ -s "$STATE/forgejo/step/$f" ]; then
      cp "$STATE/forgejo/step/$f" "$HOME/.step/$f"; chmod 600 "$HOME/.step/$f"
      echo "forgejo $f <- $STATE/forgejo/step/$f"
    fi
  done
fi
if [ -d "$STATE/forgejo/ssh" ]; then
  for k in forgejo_step forgejo_step.pub forgejo_step-cert.pub; do
    if [ -s "$STATE/forgejo/ssh/$k" ]; then cp "$STATE/forgejo/ssh/$k" "$HOME/.ssh/$k"; fi
  done
  chmod 600 "$HOME/.ssh/forgejo_step" 2>/dev/null || true
  if ! grep -qs 'git-ssh.kigawa.net' "$HOME/.ssh/config" 2>/dev/null; then
    mkdir -p "$HOME/.ssh"
    cat >> "$HOME/.ssh/config" <<'EOF'

Host git-ssh.kigawa.net
  User git
  IdentityFile ~/.ssh/forgejo_step
  CertificateFile ~/.ssh/forgejo_step-cert.pub
  IdentitiesOnly yes
EOF
    chmod 600 "$HOME/.ssh/config"
    echo "ssh config <- forgejo"
  fi
  if [ -s "$STATE/forgejo/ssh/known_hosts" ] && [ ! -s "$HOME/.ssh/known_hosts" ]; then
    cp "$STATE/forgejo/ssh/known_hosts" "$HOME/.ssh/known_hosts"; chmod 600 "$HOME/.ssh/known_hosts"
  fi
  # ssh は passwd のホーム（例: /home/node）で ~/.ssh を探すため、$HOME に繋ぐ。
  pw_home=$(getent passwd "$(id -u)" | cut -d: -f6)
  if [ -n "$pw_home" ] && [ "$pw_home" != "$HOME" ] && [ ! -e "$pw_home/.ssh" ]; then
    ln -s "$HOME/.ssh" "$pw_home/.ssh" 2>/dev/null && echo "ssh dir symlink <- $pw_home/.ssh" || true
  fi
  if [ -x "$HOME/.local/bin/forgejo-ssh" ]; then
    git config --global core.sshCommand "$HOME/.local/bin/forgejo-ssh" || true
    git config --global url."ssh://git@git-ssh.kigawa.net/".insteadOf "https://git.kigawa.net/" || true
    echo "git config <- forgejo ssh"
  fi
fi

# ssh 鍵
for k in id_ed25519 id_rsa; do
  if [ ! -s "$HOME/.ssh/key/$k" ] && [ -s "$STATE/ssh/$k" ]; then
    cp "$STATE/ssh/$k" "$HOME/.ssh/key/$k"; chmod 600 "$HOME/.ssh/key/$k"
    [ -s "$STATE/ssh/$k.pub" ] && cp "$STATE/ssh/$k.pub" "$HOME/.ssh/key/$k.pub"
    echo "ssh key <- $STATE/ssh/$k"
  fi
done
if [ -d "$HOME/.ssh/key" ] && ls "$HOME/.ssh/key"/id_* >/dev/null 2>&1; then
  if ! grep -qs 'ssh/key' "$HOME/.ssh/config" 2>/dev/null; then
    cat >> "$HOME/.ssh/config" <<'EOF'
Host *
    IdentityFile ~/.ssh/key/id_ed25519
    IdentityFile ~/.ssh/key/id_rsa
    StrictHostKeyChecking accept-new
EOF
    chmod 600 "$HOME/.ssh/config"
  fi
fi

if [ "${1:-}" = "status" ]; then
  echo "--- status ---"
  kubectl version --client 2>/dev/null | head -n 1 || echo "kubectl: NG"
  gh --version 2>/dev/null | head -n 1 || echo "gh: NG"
  ssh -V 2>&1 | head -n 1 || echo "ssh: NG"
  if [ -s "$HOME/.kube/config" ] || [ -n "${KUBECONFIG:-}" ]; then
    echo "kubeconfig: present (context: $(kubectl config current-context 2>/dev/null), KUBECONFIG=${KUBECONFIG:-unset})"
  else
    echo "kubeconfig: MISSING（マウント or $STATE/kube/config 待ち）"
  fi
  if [ -n "${GH_TOKEN:-}" ] || [ -s "$HOME/.config/gh/hosts.yml" ]; then echo "gh auth: 設定あり"; else echo "gh auth: MISSING"; fi
  ls "$HOME/.ssh/key"/id_* >/dev/null 2>&1 && echo "ssh key: present" || echo "ssh key: MISSING（任意）"
fi
