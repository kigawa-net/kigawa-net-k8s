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

# 状態ファイルの候補ディレクトリ。
# $HOME/.local/state/opencode は NFS を外した pod では pod ローカルで空。
# 実体は NFS の /nfs/state（古い baton は /nfs/state/pods/baton）にある。
# 先に見つかった方を使う。
STATE_DIRS=("$STATE" "$STATE/pods/baton")
for _d in /nfs/state /nfs/state/pods/baton; do
  [ -d "$_d" ] && STATE_DIRS+=("$_d")
done

# pick <相対パス...> : 最初に存在した候補の絶対パスを吐く（無ければ rc=1）。
# 絶対パス（/ で始まる）を渡したときは候補ディレクトリを経由せず直接見る。
pick() {
  local rel c
  for rel in "$@"; do
    case "$rel" in
      /*) if [ -e "$rel" ]; then printf '%s\n' "$rel"; return 0; fi ; continue ;;
    esac
    for c in "${STATE_DIRS[@]}"; do
      if [ -e "$c/$rel" ]; then printf '%s\n' "$c/$rel"; return 0; fi
    done
  done
  return 1
}

# バイナリの取り出し元。config(PVC/NFS)を優先し、無ければイメージ内(/opt/oc/bin)。
# NFS を使わない pod では config の seed が 15MB 超を除外するため、
# kubectl(62MB)/gh(41MB)/step(43MB) は config に無くイメージ側にしか無い。
restore() {
  local f src d
  for f in "$@"; do
    src=""
    for d in "$PERSIST" /opt/oc/bin; do
      if [ -x "$d/$f" ]; then src="$d/$f"; break; fi
    done
    [ -n "$src" ] || continue
    if [ ! -x "$LOCAL/$f" ] || ! cmp -s "$src" "$LOCAL/$f"; then
      cp "$src" "$LOCAL/$f"; chmod +x "$LOCAL/$f"; echo "restored $f"
    fi
  done
}
restore kubectl gh ssh scp sftp ssh-keygen ssh-keyscan ssh-add ssh-agent step forgejo-ssh forgejo-renew forgejo-offline-setup

if ! grep -qs '\.local/bin' "$HOME/.bashrc" 2>/dev/null; then
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
fi
export PATH="$LOCAL:$PATH"

# kubeconfig（外部の kubeconfig があればそれを優先）
# `kubeconfig` は候補にしない: /nfs/state/kubeconfig は
# 別の pod の SA に bound されたトークン入りで、この pod では401になる
# (2026-12-16 実測)。外部クラスタ用のものは kube/config に置く。
_kc=$(pick kube/config || true)
if [ ! -s "$HOME/.kube/config" ] && [ -n "$_kc" ]; then
  cp "$_kc" "$HOME/.kube/config"; chmod 600 "$HOME/.kube/config"
  echo "kubeconfig <- $_kc"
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
  # 現在の context が動くならそのまま(外部クラスタ用を保つ)。
  # 動かなければ in-cluster へ切り替える: 空、in-cluster 自身、
  # トークン無し、別 pod に bound された `pod` context など。
  if ! kubectl version --request-timeout=5s >/dev/null 2>&1; then
    kubectl config use-context in-cluster >/dev/null
    echo "context: $cur -> in-cluster (現在の context は API に届かなかった)"
  fi
  echo "in-cluster context: ready (ns $(cat "$SA/namespace"))"
fi

# gh（hosts.yml 優先、無ければ token から生成）
# NFS-free pod では gh の実体が config seed 側（~/.config/opencode/gh）に
# ある（~/.config/gh は空の共有 PVC マウントのことがある）。state になければ
# そちらから復元する（2026-12-17 実測: project pod が gh 未ログインになった）。
_ghsrc=$(pick gh/hosts.yml "$HOME/.config/opencode/gh/hosts.yml" || true)
_ghtok=$(pick gh/token "$HOME/.config/opencode/gh/token" || true)
if [ ! -s "$HOME/.config/gh/hosts.yml" ]; then
  if [ -n "$_ghsrc" ]; then
    cp "$_ghsrc" "$HOME/.config/gh/hosts.yml"; chmod 600 "$HOME/.config/gh/hosts.yml"
    echo "gh hosts.yml <- $_ghsrc"
  elif [ -n "$_ghtok" ]; then
    tok=$(tr -d '\r\n' < "$_ghtok")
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

# git の署名と gh credential helper。~/.gitconfig は rootfs（ephemeral）なので
# 起動のたびに書き直す。gh の認証は seed された ~/.config/opencode/gh を使う
# （pod 内の既定 ~/.config/gh は実体が無い）。gh の置き場所は pod により違う
# （~/.local/bin は復元、NFS を使わない pod はイメージの /usr/bin）。
_ghbin=""
for _g in "$LOCAL/gh" /usr/bin/gh /usr/local/bin/gh; do
  if [ -x "$_g" ]; then _ghbin="$_g"; break; fi
done
if [ -n "$_ghbin" ]; then
  if [ -L "$HOME/.gitconfig" ]; then
    # baton が seed する symlink。user の識別情報は baton.json 管理なので
    # 上書きしない。credential helper が無ければ symlink の先へ足す。
    # （2026-12-18: pod の起動のたびに [user] を書くと、baton の設定画面で
    # 変えたコミット識別情報が次の起動で元に戻ってしまうため。）
    _gt=$(readlink -f "$HOME/.gitconfig" 2>/dev/null || true)
    if [ -n "$_gt" ] && ! grep -qs "auth git-credential" "$_gt"; then
      cat >> "$_gt" <<EOF
[credential "https://github.com"]
	helper =
	helper = !GH_CONFIG_DIR=$HOME/.config/opencode/gh $_ghbin auth git-credential
[credential "https://gist.github.com"]
	helper =
	helper = !GH_CONFIG_DIR=$HOME/.config/opencode/gh $_ghbin auth git-credential
EOF
      echo "gitconfig credential <- $_ghbin (symlink)"
    fi
  else
  cat > "$HOME/.gitconfig" <<EOF
[user]
	name = kigawa
	email = mail@kigawa.net
[credential "https://github.com"]
	helper =
	helper = !GH_CONFIG_DIR=$HOME/.config/opencode/gh $_ghbin auth git-credential
[credential "https://gist.github.com"]
	helper =
	helper = !GH_CONFIG_DIR=$HOME/.config/opencode/gh $_ghbin auth git-credential
EOF
  echo "gitconfig <- $_ghbin"
  fi
fi

# step（Forgejo の OIDC SSH 証明書用の CA 設定）
_step=$(pick step /data/opencode/state/forgejo/step || true)
if [ -n "$_step" ] && [ -d "$_step" ] && [ ! -d "$HOME/.step/certs" ]; then
  mkdir -p "$HOME/.step" && cp -r "$_step/." "$HOME/.step/" && chmod -R go-rwx "$HOME/.step"
  echo "step config <- $_step"
fi

# Forgejo の git 認証（Keycloak OIDC -> step-ca の SSH ユーザー証明書）
# infra の docs/forgejo-oidc-ssh.md 方式。offline refresh token で証明書を自動更新する。
_fstep=$(pick forgejo/step || true)
if [ -n "$_fstep" ] && [ -d "$_fstep" ]; then
  mkdir -p "$HOME/.step"
  for f in forgejo-offline-token forgejo-oidc-client-secret; do
    if [ ! -s "$HOME/.step/$f" ] && [ -s "$_fstep/$f" ]; then
      cp "$_fstep/$f" "$HOME/.step/$f"; chmod 600 "$HOME/.step/$f"
      echo "forgejo $f <- $_fstep/$f"
    fi
  done
fi
_fssh=$(pick forgejo/ssh /data/opencode/state/forgejo/ssh || true)
if [ -n "$_fssh" ] && [ -d "$_fssh" ]; then
  for k in forgejo_step forgejo_step.pub forgejo_step-cert.pub; do
    if [ -s "$_fssh/$k" ]; then cp "$_fssh/$k" "$HOME/.ssh/$k"; fi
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
  if [ -s "$_fssh/known_hosts" ] && [ ! -s "$HOME/.ssh/known_hosts" ]; then
    cp "$_fssh/known_hosts" "$HOME/.ssh/known_hosts"; chmod 600 "$HOME/.ssh/known_hosts"
  fi
  # ssh は passwd のホーム（例: /home/node）で ~/.ssh を探すため、$HOME に繋ぐ。
  pw_home=$(getent passwd "$(id -u)" | cut -d: -f6)
  if [ -n "$pw_home" ] && [ "$pw_home" != "$HOME" ] && [ ! -e "$pw_home/.ssh" ]; then
    ln -s "$HOME/.ssh" "$pw_home/.ssh" 2>/dev/null && echo "ssh dir symlink <- $pw_home/.ssh" || true
  fi
  # 証明書は 1 日で切れる。offline token がある限り起動時に無言更新し、
  # 更新結果を state へ書き戻す（次回起動・他 pod の seed 元として有効に保つ）。
  _ren=""
  for _r in "$HOME/.local/bin/forgejo-renew" /opt/oc/bin/forgejo-renew; do
    [ -x "$_r" ] && _ren="$_r" && break
  done
  if [ -n "$_ren" ] && [ -s "$HOME/.step/forgejo-offline-token" ]; then
    STEP_BIN=$(command -v step || echo "$HOME/.local/bin/step") "$_ren" >/dev/null 2>&1 \
      || echo "forgejo-renew 失敗（証明書の更新は手動で: forgejo-renew）"
    cp -f "$HOME/.ssh/forgejo_step" "$HOME/.ssh/forgejo_step-cert.pub" "$_fssh/" 2>/dev/null || true
  fi
  if [ -x "$HOME/.local/bin/forgejo-ssh" ]; then
    git config --global core.sshCommand "$HOME/.local/bin/forgejo-ssh" || true
    git config --global url."ssh://git@git-ssh.kigawa.net/".insteadOf "https://git.kigawa.net/" || true
    echo "git config <- forgejo ssh"
  fi
fi

# ssh 鍵
for k in id_ed25519 id_rsa; do
  _sk=$(pick "ssh/$k" || true)
  if [ ! -s "$HOME/.ssh/key/$k" ] && [ -n "$_sk" ]; then
    cp "$_sk" "$HOME/.ssh/key/$k"; chmod 600 "$HOME/.ssh/key/$k"
    [ -s "$_sk.pub" ] && cp "$_sk.pub" "$HOME/.ssh/key/$k.pub"
    echo "ssh key <- $_sk"
  fi
done
if [ -d "$HOME/.ssh/key" ] && ls "$HOME/.ssh/key"/id_* >/dev/null 2>&1; then
  if ! grep -qs 'ssh/key' "$HOME/.ssh/config" 2>/dev/null; then
    {
      echo 'Host *'
      for _k in id_ed25519 id_rsa; do
        [ -s "$HOME/.ssh/key/$_k" ] && echo "    IdentityFile ~/.ssh/key/$_k"
      done
      echo '    StrictHostKeyChecking accept-new'
    } >> "$HOME/.ssh/config"
    chmod 600 "$HOME/.ssh/config"
  fi
fi

# tailnet の PC（main 経由の ProxyJump）。設定の正本は config/ssh/config。
_pcssh="$HOME/.config/opencode/ssh/config"
if [ -s "$_pcssh" ] && ! grep -qs '^# baton-tailnet-pcs$' "$HOME/.ssh/config" 2>/dev/null; then
  mkdir -p "$HOME/.ssh"
  { printf '\n# baton-tailnet-pcs\n'; cat "$_pcssh"; } >> "$HOME/.ssh/config"
  chmod 600 "$HOME/.ssh/config"
  echo "ssh config <- tailnet-pcs"
fi

if [ "${1:-}" = "status" ]; then
  echo "--- status ---"
  kubectl version --client 2>/dev/null | head -n 1 || echo "kubectl: NG"
  gh --version 2>/dev/null | head -n 1 || echo "gh: NG"
  ssh -V 2>&1 | head -n 1 || echo "ssh: NG"
  if [ -s "$HOME/.kube/config" ] || [ -n "${KUBECONFIG:-}" ]; then
    echo "kubeconfig: present (context: $(kubectl config current-context 2>/dev/null), KUBECONFIG=${KUBECONFIG:-unset})"
  else
    echo "kubeconfig: MISSING（マウント or kube/config 待ち）"
  fi
  if [ -n "${GH_TOKEN:-}" ] || [ -s "$HOME/.config/gh/hosts.yml" ]; then echo "gh auth: 設定あり"; else echo "gh auth: MISSING"; fi
  ls "$HOME/.ssh/key"/id_* >/dev/null 2>&1 && echo "ssh key: present" || echo "ssh key: MISSING（任意）"
fi
