#!/usr/bin/env bash
# root 無しで apt パッケージを展開し、この pod の shell ツールから使えるようにする。
# 永続先: /home/kigawa/.config/opencode/opt (NFS のため pod 再作成をまたぐ)
# 呼び出し: bash /home/kigawa/.config/opencode/bin/install-common-tools.sh [--force] [追加パッケージ...]
#
# 仕組み:
#   1. apt の State/Cache を /tmp に向けた非 root の update / --download-only install
#   2. dpkg -x で prefix へ展開（maintainer script は走らないので後で symlink を補う）
#   3. shellwrap (opencode.json の "shell") が PATH / LD_LIBRARY_PATH を通す
set -euo pipefail

PERSIST="/home/kigawa/.config/opencode"
PREFIX="$PERSIST/opt"
APT=/tmp/opencode/apt
PKGS="curl wget jq yq ripgrep fd-find fzf less nano unzip zip xz-utils bzip2 zstd dnsutils iproute2 netcat-openbsd iputils-ping traceroute rsync openssh-client file tree lsof htop tmux procps shellcheck make"

FORCE=0
if [ "${1:-}" = "--force" ]; then FORCE=1; shift; fi
EXTRA=("$@")

mkdir -p "$PREFIX" "$APT/state/lists/partial" "$APT/cache/archives/partial"

need=0
if [ "$FORCE" = 1 ] || [ ! -x "$PREFIX/usr/bin/curl" ]; then need=1; fi
if [ ${#EXTRA[@]} -gt 0 ]; then need=1; fi

if [ "$need" = 1 ]; then
  apt-get \
    -o Dir::State="$APT/state" \
    -o Dir::State::status=/var/lib/dpkg/status \
    -o Dir::Cache="$APT/cache" \
    -o Debug::NoLocking=1 \
    -o APT::Get::List-Cleanup=0 \
    update
  apt-get \
    -o Dir::State="$APT/state" \
    -o Dir::State::status=/var/lib/dpkg/status \
    -o Dir::Cache="$APT/cache" \
    -o Debug::NoLocking=1 \
    --download-only --no-install-recommends -y install $PKGS ${EXTRA[@]+"${EXTRA[@]}"}
  for deb in "$APT"/cache/archives/*.deb; do
    dpkg -x "$deb" "$PREFIX"
  done
  echo "extracted $(ls "$APT"/cache/archives/*.deb | wc -l) debs -> $PREFIX"
else
  echo "prefix already populated: $PREFIX (skip download. --force で再取得)"
fi

# maintainer script が走らないので alternatives / 名前変更をここで補う
ln -sfn ../usr/bin/fdfind          "$PREFIX/bin/fd"      # Debian は fd-find → fdfind
ln -sfn nc.openbsd                 "$PREFIX/bin/nc"      # netcat-openbsd の alternatives
ln -sfn ../usr/bin/traceroute-nanog "$PREFIX/bin/traceroute"
# yq は python パッケージなので PYTHONPATH を付けて起動する
cat > "$PREFIX/bin/yq" <<'EOF'
#!/bin/sh
export PYTHONPATH="/home/kigawa/.config/opencode/opt/usr/lib/python3/dist-packages${PYTHONPATH:+:$PYTHONPATH}"
exec /usr/bin/python3 /home/kigawa/.config/opencode/opt/usr/bin/yq "$@"
EOF
chmod +x "$PREFIX/bin/yq" "$PREFIX/bin/fd" "$PREFIX/bin/nc" "$PREFIX/bin/traceroute"

# shellwrap が無ければ作る（opencode.json の "shell" が指す）
if [ ! -x "$PERSIST/bin/shellwrap" ]; then
  mkdir -p "$PERSIST/bin"
  cat > "$PERSIST/bin/shellwrap" <<'EOF'
#!/usr/bin/env bash
PERSIST="/home/kigawa/.config/opencode"
PREFIX="$PERSIST/opt"
export PATH="$PREFIX/bin:$PREFIX/usr/bin:$PERSIST/bin:$HOME/.local/bin:$PATH"
export LD_LIBRARY_PATH="$PREFIX/usr/lib/x86_64-linux-gnu:$PREFIX/lib/x86_64-linux-gnu:$PREFIX/usr/lib:$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec /bin/bash "$@"
EOF
  chmod +x "$PERSIST/bin/shellwrap"
  echo "created $PERSIST/bin/shellwrap"
fi

# 既存の永続バイナリ（kubectl / gh / ssh / step）を ~/.local/bin にも複製
if [ -x "$PERSIST/bin/restore-tools.sh" ]; then
  bash "$PERSIST/bin/restore-tools.sh" || true
fi

echo "--- verification ---"
for c in "curl --version" "wget --version" "jq --version" "rg --version" "fd --version" \
         "dig -v" "nc -h" "ss -V" "ip -V" "rsync --version" "ssh -V" "tmux -V" \
         "gh --version" "kubectl version --client" "yq --version"; do
  out=$("$PERSIST/bin/shellwrap" -c "timeout 10 $c" 2>&1 | head -1 || true)
  printf '%-22s %s\n' "$(echo "$c" | cut -d' ' -f1)" "${out:-FAILED}"
done
