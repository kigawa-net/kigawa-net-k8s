#!/usr/bin/env bash
# root 無しでこの pod に開発ツール一式を入れる（冪等・再実行可）。
#
#   bash ~/.config/opencode/bin/install-common-tools.sh [--force] [追加aptパッケージ...]
#
# 永続先 = ~/.config/opencode（NFS のため pod 再作成をまたぐ）
#   opt/            apt 展開 prefix（gcc の --sysroot 兼用）
#   opt/opt/lib     実行時に足りない共有 lib のみを寄せた LD_LIBRARY_PATH 用
#   opt/go, opt/cargo, opt/rustup … Go / Rust
#   bin/            shellwrap・terraform/tofu/helm/uv/docker 等のスタンドアロンツール
# shellwrap は opencode.json の "shell" から呼ばれ、PATH / LD_LIBRARY_PATH / JAVA_HOME /
# RUSTUP_HOME / CARGO_HOME を設定してから bash を exec する。
set -uo pipefail

PERSIST="/home/kigawa/.config/opencode"
PREFIX="$PERSIST/opt"
APT=/tmp/opencode/apt
DL=/tmp/opencode/dl
JVM="$PREFIX/usr/lib/jvm/java-17-openjdk-amd64"

PKGS="curl wget jq yq ripgrep fd-find fzf less nano unzip zip xz-utils bzip2 zstd dnsutils \
iproute2 netcat-openbsd iputils-ping traceroute rsync openssh-client file tree lsof htop tmux \
procps shellcheck make build-essential pkg-config libssl-dev zlib1g-dev libffi-dev \
default-jdk-headless python3-pip"
# apt は「未インストール」しか落とさないため、既存の実行時 lib は download で必ず取る
RUNTIME="libc6 libgcc-s1 libstdc++6 zlib1g libssl3 libffi8 libbsd0 libatm1"

FORCE=0
if [ "${1:-}" = "--force" ]; then FORCE=1; shift; fi
EXTRA=("$@")

mkdir -p "$PREFIX/bin" "$PREFIX/opt" "$APT/state/lists/partial" "$APT/cache/archives/partial" "$DL"

# ---------------------------------------------------------------- 1. apt
TOOLSET="$PKGS $RUNTIME ${EXTRA[*]:-}"
# 判定は .toolset マーカーのみ。$PREFIX/usr/bin/curl などは「image に同梱済み」だと
# apt が download せず prefix に現れないため、存在チェックには使えない
if [ "$FORCE" = 1 ] || [ ! -f "$PREFIX/.toolset" ] || [ "$(cat "$PREFIX/.toolset" 2>/dev/null)" != "$TOOLSET" ]; then
  echo "[apt] update + download"
  apt-get -o Dir::State="$APT/state" -o Dir::State::status=/var/lib/dpkg/status \
          -o Dir::Cache="$APT/cache" -o Debug::NoLocking=1 -o APT::Get::List-Cleanup=0 update
  apt-get -o Dir::State="$APT/state" -o Dir::State::status=/var/lib/dpkg/status \
          -o Dir::Cache="$APT/cache" -o Debug::NoLocking=1 \
          --download-only --no-install-recommends -y install $PKGS ${EXTRA[@]+"${EXTRA[@]}"}
  ( cd "$APT/cache/archives" && apt-get -o Dir::State="$APT/state" \
      -o Dir::State::status=/var/lib/dpkg/status -o Dir::Cache="$APT/cache" \
      -o Debug::NoLocking=1 download $RUNTIME )
  echo "[apt] extract $(ls "$APT"/cache/archives/*.deb | wc -l) debs -> $PREFIX"
  for d in "$APT"/cache/archives/*.deb; do dpkg -x "$d" "$PREFIX"; done
  echo "$TOOLSET" > "$PREFIX/.toolset"
fi

# ------------------------------------------------- 2. dpkg -x は maintainer script を
# 走らせないので、alternatives / 絶対 symlink / 名前変更をここで補う
echo "[fix] symlinks"
env -u LD_LIBRARY_PATH python3 - "$PREFIX" <<'PYEOF'
import os, sys
P = sys.argv[1]
fixed = 0
for root, dirs, files in os.walk(P):
    for name in dirs + files:
        p = os.path.join(root, name)
        if not os.path.islink(p) or os.path.exists(p):
            continue
        t = os.readlink(p)
        # prefix 内に実体があれば prefix へ（自己完結）
        cand = (P + t) if t.startswith("/") else os.path.normpath(os.path.join(os.path.dirname(p), t))
        if os.path.exists(cand):
            os.symlink(cand, p + ".new"); os.replace(p + ".new", p); fixed += 1; continue
        # system 側に実体があれば system へ（libssl.so 等の linker symlink）
        if not t.startswith("/"):
            sysp = os.path.normpath(os.path.join("/", os.path.relpath(os.path.dirname(p), P), t))
            if os.path.exists(sysp):
                os.symlink(sysp, p + ".new"); os.replace(p + ".new", p); fixed += 1; continue
print("  repaired:", fixed)
PYEOF

# JDK の alternatives（java/javac/... を JVM bin へ）
if [ -d "$JVM/bin" ]; then
  for f in "$JVM"/bin/*; do
    [ -e "$f" ] || continue
    ln -sfn "../usr/lib/jvm/java-17-openjdk-amd64/bin/$(basename "$f")" "$PREFIX/bin/$(basename "$f")"
  done
fi

# Debian の alternatives / 名前変更。image 側に既にある場合は shadow しない
# （apt は「入れ済み」パッケージを download しないため prefix に実体が無いことがある）
link_if() { # link_if <実体> <リンク先(相対)> <リンク>
  if [ -e "$1" ]; then ln -sfn "$2" "$3"; else rm -f "$3"; fi
}
link_if "$PREFIX/usr/bin/fdfind"           "../usr/bin/fdfind"           "$PREFIX/bin/fd"
link_if "$PREFIX/bin/nc.openbsd"           "nc.openbsd"                  "$PREFIX/bin/nc"
link_if "$PREFIX/usr/bin/traceroute-nanog" "../usr/bin/traceroute-nanog" "$PREFIX/bin/traceroute"

# yq / pip は python 製。yq は prefix の dist-packages、pip は user site を使う
if [ -e "$PREFIX/usr/bin/yq" ]; then
  cat > "$PREFIX/bin/yq" <<'EOF'
#!/bin/sh
export PYTHONPATH="/home/kigawa/.config/opencode/opt/usr/lib/python3/dist-packages${PYTHONPATH:+:$PYTHONPATH}"
exec /usr/bin/python3 /home/kigawa/.config/opencode/opt/usr/bin/yq "$@"
EOF
  chmod +x "$PREFIX/bin/yq"
else
  rm -f "$PREFIX/bin/yq"   # prefix に無い = image 側の yq を使わせる
fi
cat > "$PREFIX/bin/pip" <<'EOF'
#!/bin/sh
exec /usr/bin/python3 -m pip "$@"
EOF
cp "$PREFIX/bin/pip" "$PREFIX/bin/pip3"
chmod +x "$PREFIX/bin/pip" "$PREFIX/bin/pip3"

# コンパイラ wrapper: /usr/include は root 所有で空なので sysroot を自動付与する
# （ヘッダ探索・リンカの絶対パス解決の両方を prefix に向けられる）
for t in gcc gcc-12 g++ g++-12 cc c++ cpp cpp-12; do
  case "$t" in
    cc)   real="$PREFIX/usr/bin/gcc" ;;
    c++)  real="$PREFIX/usr/bin/g++" ;;
    *)    real="$PREFIX/usr/bin/$t" ;;
  esac
  [ -e "$real" ] || continue
  printf '#!/bin/sh\nexec "%s" --sysroot="%s" "$@"\n' "$real" "$PREFIX" > "$PREFIX/bin/$t"
  chmod +x "$PREFIX/bin/$t"
done

# ------------------------------------------------- 3. Java の cacerts
# ca-certificates-java の postinst が /etc/ssl/certs/java/cacerts を作るが走らないので自前で生成
if [ ! -s "$PREFIX/etc/ssl/certs/java/cacerts" ] && [ -s /etc/ssl/certs/ca-certificates.crt ]; then
  echo "[java] generate cacerts"
  mkdir -p "$PREFIX/etc/ssl/certs/java"
  T="$DL/mkcacerts"; mkdir -p "$T"
  cat > "$T/Mk.java" <<'EOF'
import java.io.*;
import java.security.*;
import java.security.cert.*;
public class Mk {
  public static void main(String[] a) throws Exception {
    KeyStore ks = KeyStore.getInstance("JKS");
    ks.load(null, null);
    CertificateFactory cf = CertificateFactory.getInstance("X.509");
    int i = 0;
    try (InputStream in = new FileInputStream(a[1])) {
      for (java.security.cert.Certificate c : cf.generateCertificates(in)) ks.setCertificateEntry("cert" + (i++), c);
    }
    try (OutputStream out = new FileOutputStream(a[0])) { ks.store(out, "changeit".toCharArray()); }
    System.out.println("cacerts entries=" + ks.size());
  }
}
EOF
  PATH="$PREFIX/bin:$PREFIX/usr/bin:$PATH" LD_LIBRARY_PATH="$PREFIX/opt/lib" \
    javac -d "$T" "$T/Mk.java" && \
  PATH="$PREFIX/bin:$PREFIX/usr/bin:$PATH" LD_LIBRARY_PATH="$PREFIX/opt/lib" \
    java -cp "$T" Mk "$PREFIX/etc/ssl/certs/java/cacerts" /etc/ssl/certs/ca-certificates.crt || true
fi

# ------------------------------------------------- 4. 実行時 lib を opt/lib に寄せる
# prefix の全 ELF が system + opt/lib で ldd 通るまで補充。libc は system のままにする
# （LD_LIBRARY_PATH で libc を上書きするとローダとバージョンが食い違うため）
echo "[libs] collect missing shared objects -> opt/lib"
env -u LD_LIBRARY_PATH python3 - "$PREFIX" <<'PYEOF'
import os, re, shutil, subprocess, sys
P = sys.argv[1]
LIB = os.path.join(P, "opt", "lib")
os.makedirs(LIB, exist_ok=True)

bins = []
for d in ("usr/bin", "bin", "usr/sbin", "sbin", "usr/libexec"):
    dd = os.path.join(P, d)
    if not os.path.isdir(dd): continue
    for f in os.listdir(dd):
        p = os.path.join(dd, f)
        if os.path.isfile(p) and os.access(p, os.X_OK): bins.append(p)
# opt/（go・cargo・rustup・opt/lib）はツール本体なので対象外（go 同梱のテスト用假 ELF が混ざる）
SKIP = (LIB, os.path.join(P, "opt"))
objs = []
for root, dirs, files in os.walk(P):
    if root.startswith(SKIP): continue
    for f in files:
        if ".so" in f: objs.append(os.path.join(root, f))

index = {}
for root, dirs, files in os.walk(P):
    if root.startswith(SKIP): continue
    for f in files: index.setdefault(f, os.path.join(root, f))

def missing(path, with_lib=True):
    env = {"PATH": "/usr/bin:/bin"}
    if with_lib: env["LD_LIBRARY_PATH"] = LIB
    try:
        out = subprocess.run(["ldd", path], capture_output=True, text=True,
                             timeout=30, env=env).stdout
    except Exception:
        return []
    return [m.group(1) for m in (re.match(r"\s*(\S+)\s+=>\s+not found", l) for l in out.splitlines()) if m]

targets = bins + objs
added = set()
for _ in range(8):
    todo = {}
    for t in targets:
        for n in missing(t):
            if n not in added and not os.path.exists(os.path.join(LIB, n)):
                todo.setdefault(n, t)
    if not todo: break
    for n in sorted(todo):
        src = index.get(n)
        if not src:
            print("  UNRESOLVED", n, "<-", os.path.relpath(todo[n], P)); continue
        shutil.copyfile(os.path.realpath(src), os.path.join(LIB, n)); added.add(n)
print("  added:", len(added))

bad = []
for b in bins:
    m = missing(b, with_lib=True)   # shellwrap と同じ LD_LIBRARY_PATH で判定する
    if m: bad.append((os.path.relpath(b, P), m))
print("  unresolved:", bad if bad else "none")
PYEOF

# ------------------------------------------------- 5. スタンドアロンツール
fetch() { # fetch <url> <dest> <kind: tgz|zip|bin>
  local url="$1" dest="$2" kind="$3"
  [ -x "$dest" ] && return 0
  local tmp="$DL/dl.$$"
  echo "  get $url"
  timeout 600 curl -sSL -o "$tmp" "$url" || { echo "  FAILED $url"; rm -f "$tmp"; return 1; }
  case "$kind" in
    tgz) tar -C "$DL" -xzf "$tmp" ;;
    zip) rm -rf "$DL/zx"; mkdir -p "$DL/zx"; python3 -c "import zipfile,sys;zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$tmp" "$DL/zx" ;;
    bin) cp "$tmp" "$dest" ;;
  esac
  rm -f "$tmp"
}

echo "[tools] standalone"
if [ ! -x "$PREFIX/opt/go/bin/go" ]; then
  GOVER=$(timeout 60 curl -sS "https://go.dev/VERSION?m=text" | head -1 | tr -d '\r')
  fetch "https://go.dev/dl/${GOVER}.linux-amd64.tar.gz" x tgz && {
    rm -rf "$PREFIX/opt/go"; mv "$DL/go" "$PREFIX/opt/go"; }
fi
if [ ! -x "$PREFIX/bin/uv" ]; then
  fetch "https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-unknown-linux-gnu.tar.gz" x tgz
  find "$DL" -maxdepth 2 -name uv -type f -newer "$PREFIX/.toolset" -exec cp {} "$PREFIX/bin/uv" \; 2>/dev/null
  [ -x "$PREFIX/bin/uv" ] || find "$DL" -maxdepth 2 -name uv -type f -exec cp {} "$PREFIX/bin/uv" \; 2>/dev/null
  chmod +x "$PREFIX/bin/uv" 2>/dev/null || true
fi
if [ ! -x "$PREFIX/bin/terraform" ]; then
  TFV=$(python3 -c "
import json,re,urllib.request
d=json.load(urllib.request.urlopen('https://releases.hashicorp.com/terraform/index.json',timeout=30))
vs=[v for v in d['versions'] if re.fullmatch(r'\d+\.\d+\.\d+',v)]
vs.sort(key=lambda s:[int(x) for x in s.split('.')]); print(vs[-1])")
  fetch "https://releases.hashicorp.com/terraform/${TFV}/terraform_${TFV}_linux_amd64.zip" x zip
  cp "$DL/zx/terraform" "$PREFIX/bin/terraform" && chmod +x "$PREFIX/bin/terraform"
fi
if [ ! -x "$PREFIX/bin/tofu" ]; then
  TOFUV=$(python3 -c "
import json,urllib.request
r=urllib.request.Request('https://api.github.com/repos/opentofu/opentofu/releases/latest',headers={'User-Agent':'setup'})
print(json.load(urllib.request.urlopen(r,timeout=30))['tag_name'].lstrip('v'))")
  fetch "https://github.com/opentofu/opentofu/releases/download/v${TOFUV}/tofu_${TOFUV}_linux_amd64.zip" x zip
  cp "$DL/zx/tofu" "$PREFIX/bin/tofu" && chmod +x "$PREFIX/bin/tofu"
fi
if [ ! -x "$PREFIX/bin/helm" ]; then
  HELMV=$(python3 -c "
import json,urllib.request
r=urllib.request.Request('https://api.github.com/repos/helm/helm/releases/latest',headers={'User-Agent':'setup'})
print(json.load(urllib.request.urlopen(r,timeout=30))['tag_name'])")
  fetch "https://get.helm.sh/helm-${HELMV}-linux-amd64.tar.gz" x tgz
  cp "$DL/linux-amd64/helm" "$PREFIX/bin/helm" && chmod +x "$PREFIX/bin/helm"
fi
if [ ! -x "$PREFIX/bin/docker" ]; then
  DOCKV=$(timeout 60 curl -sS https://download.docker.com/linux/static/stable/x86_64/ | grep -o 'docker-[0-9.]*\.tgz' | sort -V | tail -1)
  fetch "https://download.docker.com/linux/static/stable/x86_64/$DOCKV" x tgz
  cp "$DL/docker/docker" "$PREFIX/bin/docker" && chmod +x "$PREFIX/bin/docker"
fi
for p in bun pnpm; do
  [ -x "$PREFIX/usr/bin/$p" ] && continue
  timeout 900 npm install -g --prefix "$PREFIX/usr" --no-audit --no-fund "$p" 2>&1 | tail -1
done

# ------------------------------------------------- 6. Rust（rustup）
if [ ! -x "$PREFIX/opt/cargo/bin/cargo" ]; then
  echo "[rust] rustup"
  export RUSTUP_HOME="$PREFIX/opt/rustup" CARGO_HOME="$PREFIX/opt/cargo"
  mkdir -p "$CARGO_HOME"
  timeout 300 curl -sSL https://sh.rustup.rs -o "$DL/rustup-init.sh" && \
    sh "$DL/rustup-init.sh" -y --no-modify-path --profile minimal --default-toolchain stable 2>&1 | tail -2
fi

# ------------------------------------------------- 7. Python
# pip は user site に入れると system python3 がそのまま拾う（venv 内では従来どおり venv 側が優先）
US=$(python3 -m site --user-site 2>/dev/null)
if [ -d "$PREFIX/usr/lib/python3/dist-packages/pip" ] && [ -n "$US" ] && [ ! -d "$US/pip" ]; then
  echo "[python] pip -> $US"
  mkdir -p "$US"
  cp -r "$PREFIX/usr/lib/python3/dist-packages/pip" "$US/"
  cp -r "$PREFIX/usr/lib/python3/dist-packages"/pip-*.dist-info "$US/" 2>/dev/null || true
fi
for t in pytest mypy ruff; do
  command -v "$t" >/dev/null 2>&1 && continue
  mkdir -p "$HOME/.local/bin"
  # XDG_DATA_HOME があると uv の bin dir が /data/../bin（root 所有）を指すため明示指定。
  # 「already installed」で実行リンクだけ張られないケースに備え --force で張り直す
  UV_TOOL_BIN_DIR="$HOME/.local/bin" timeout 900 uv tool install --force "$t" 2>&1 | tail -1
done

# ------------------------------------------------- 8. 既存の永続バイナリ復元
if [ -x "$PERSIST/bin/restore-tools.sh" ]; then
  bash "$PERSIST/bin/restore-tools.sh" >/dev/null 2>&1 || true
fi

# ------------------------------------------------- 9. 検証
echo "--- verification ---"
W="$PERSIST/bin/shellwrap"
[ -x "$W" ] || W="$PREFIX/bin"
for c in "curl --version" "wget --version" "jq --version" "rg --version" "fd --version" \
         "dig -v" "nc -h" "ss -V" "ip -V" "rsync --version" "ssh -V" "tmux -V" "htop --version" \
         "gcc --version" "g++ --version" "make --version" "java -version" "javac -version" \
         "go version" "cargo --version" "rustc --version" "uv --version" "pip --version" \
         "pytest --version" "mypy --version" "ruff --version" "yq --version" \
         "terraform version" "tofu version" "helm version --short" "docker --version" \
         "bun --version" "pnpm --version" "gh --version" "kubectl version --client" \
         "shellcheck --version" "tree --version" "file --version"; do
  out=$("$W" -c "timeout 30 $c" 2>&1 | head -1 || true)
  printf '  %-20s %s\n' "$(echo "$c" | cut -d' ' -f1)" "${out:-FAILED}"
done
echo "--- compile smoke test ---"
T="$DL/smoke"; mkdir -p "$T"
printf '#include <stdio.h>\nint main(){puts("C ok");return 0;}\n' > "$T/a.c"
printf '#include <iostream>\nint main(){std::cout<<"C++ ok\\n";}\n' > "$T/a.cpp"
if "$W" -c "gcc -O2 -o $T/a $T/a.c && $T/a && g++ -O2 -o $T/cpp $T/a.cpp && $T/cpp"; then :; else echo "  compile FAILED"; fi
