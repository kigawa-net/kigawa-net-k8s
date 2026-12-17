# opencode-backend image. Built by CI (.github/workflows/opencode-backend-build.yml),
# never locally (binary is 240MB and must not be committed).
# Version pin lives here (ARG), the registry tag (main-<sha>) is managed by release.yml.
#
# Base is node:22 to match main (node v22.19.0, no bun on main).

ARG OPENCODE_VERSION=2.3.0
ARG OPENCODE_SHA256=fc0f81522aceeabac47693d88389efa2bc517ce74c2c38fd6967819fcc6e4d3b
# エージェント用ツールのピン留め。kubectl はクラスタの server(v1.30.14) に合わせる。
ARG KUBECTL_VERSION=v1.30.14
ARG STEP_VERSION=0.31.0

FROM node:22-bookworm-slim

ARG OPENCODE_VERSION
ARG OPENCODE_SHA256
ARG KUBECTL_VERSION
ARG STEP_VERSION
ADD https://github.com/sst/opencode/releases/download/v${OPENCODE_VERSION}/opencode-linux-x64.tar.gz /tmp/opencode.tgz

# node:22-bookworm-slim には uid 1000 (node ユーザー) が既にいるため、
# useradd は既存チェック付き。NFS 上の所有権は uid 基準なので名前は問わない。
#
# pod は NFS を見ない（baton が config を seed する）ため、以前 config/bin と
# config/opt（NFS）に置いていたツールをここに焼き込む:
#   - shell ツールまわり: jq / ripgrep / fd / fzf / less / zip 系 / dig / ip /
#     ping / rsync / ssh 系など（opencode.json の shellwrap は PATH を通すだけ）
#   - kubectl（クラスタ操作）・gh（GitHub）・step（Forgejo の SSH 証明書更新）
#   - ビルドツール一式: gcc / JDK / Go / Rust / uv / terraform / tofu / helm /
#     docker CLI / bun / pnpm / pytest / mypy / ruff（下段の RUN 群。shellwrap の
#     opt 自動復元は「image にも prefix にも無い」場合だけ発火する）
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
      ca-certificates curl gnupg git python3 openssh-client \
      jq yq ripgrep fd-find fzf less nano unzip zip xz-utils bzip2 zstd \
      dnsutils iproute2 netcat-openbsd iputils-ping traceroute rsync \
      file tree lsof htop tmux procps shellcheck make wget \
  && rm -rf /var/lib/apt/lists/* \
  && ln -sfn /usr/bin/fdfind /usr/local/bin/fd \
  && echo "${OPENCODE_SHA256}  /tmp/opencode.tgz" | sha256sum -c - \
  && mkdir -p /tmp/oc && tar -xzf /tmp/opencode.tgz -C /tmp/oc && rm /tmp/opencode.tgz \
  && install -m 755 "$(find /tmp/oc -name opencode -type f | head -1)" /usr/local/bin/opencode \
  && rm -rf /tmp/oc \
  && curl -fsSLo /usr/local/bin/kubectl \
      "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
  && chmod 0755 /usr/local/bin/kubectl \
  && curl -fsSL -o /tmp/step.tgz \
      "https://github.com/smallstep/cli/releases/download/v${STEP_VERSION}/step_linux_${STEP_VERSION}_amd64.tar.gz" \
  && tar -xzf /tmp/step.tgz -C /tmp \
  && install -m 755 "$(find /tmp -name step -type f -perm -u+x | head -1)" /usr/local/bin/step \
  && rm -rf /tmp/step.tgz /tmp/step_* \
  && mkdir -p /etc/apt/keyrings \
  && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
  && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
  && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
  && apt-get update -qq && apt-get install -y --no-install-recommends gh \
  && rm -rf /var/lib/apt/lists/* \
  && if ! id 1000 >/dev/null 2>&1; then useradd -u 1000 -m -d /home/kigawa kigawa; fi \
  && mkdir -p /home/kigawa/.local/share/opencode \
             /home/kigawa/.local/state/opencode \
             /home/kigawa/.config/opencode \
             /home/kigawa/dev \
             /scratch \
             /opt/oc/bin \
  && chown -R 1000:1000 /home/kigawa /scratch /opt/oc

# ---------------------------------------------------------------------------
# ビルドツール一式。以前は pod 内で root 無し apt（config/opt の prefix + sysroot
# wrapper）で入れていたが、root で焼み込めば /usr/include が正しく揃い gcc は
# 何も細工せず動く。バージョンは ARG でピン留め（kubectl / step と同じ方式）。
# 容量は +1.5GB 程度。更新はこの ARG を手動で bump する。
ARG GO_VERSION=1.27.5
ARG UV_VERSION=0.13.17
ARG TERRAFORM_VERSION=1.17.3
ARG TOFU_VERSION=1.13.11
ARG HELM_VERSION=v4.3.3
ARG DOCKER_CLI_VERSION=29.10.2

# apt 系: gcc / g++ / JDK17 / pip ＋ Python ツール（pytest / mypy / ruff は
# bookworm は externally-managed なので PIP_BREAK_SYSTEM_PACKAGES=1 で /usr/local へ）
# bun / pnpm は image の npm でグローバルに入れる（/usr/local/bin）。
RUN apt-get update -qq && apt-get install -y --no-install-recommends \
      build-essential pkg-config libssl-dev zlib1g-dev libffi-dev \
      default-jdk-headless python3-pip \
    && rm -rf /var/lib/apt/lists/* \
    && PIP_BREAK_SYSTEM_PACKAGES=1 pip3 install --no-cache-dir pytest mypy ruff \
    && npm install -g --no-audit --no-fund bun pnpm \
    && npm cache clean --force

# Go（公式 tarball。Debian の golang-1.19 は古すぎる）
RUN curl -fsSL -o /tmp/go.tgz "https://go.dev/dl/go${GO_VERSION}.linux-amd64.tar.gz" \
    && tar -C /usr/local -xzf /tmp/go.tgz \
    && rm /tmp/go.tgz

# Rust（rustup minimal。HOME ではなく /usr/local 配下に置き uid 1000 に引き渡す。
# cargo の registry / target 書き込みがあるので所有権ごと渡す）
RUN curl -fsSL https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && env RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo \
       sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal --default-toolchain stable \
    && rm /tmp/rustup-init.sh \
    && chown -R 1000:1000 /usr/local/rustup /usr/local/cargo

# uv / terraform / tofu / helm / docker CLI（単一バイナリ。kubectl / step と同じ方式）
RUN curl -fsSL -o /tmp/uv.tgz \
      "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-gnu.tar.gz" \
    && tar -C /tmp -xzf /tmp/uv.tgz \
    && install -m 755 "$(find /tmp -path '*uv-x86_64-unknown-linux-gnu/uv' -type f | head -1)" /usr/local/bin/uv \
    && curl -fsSL -o /tmp/tf.zip \
      "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip" \
    && python3 -c "import zipfile; zipfile.ZipFile('/tmp/tf.zip').extractall('/tmp/tf')" \
    && install -m 755 /tmp/tf/terraform /usr/local/bin/terraform \
    && curl -fsSL -o /tmp/tofu.zip \
      "https://github.com/opentofu/opentofu/releases/download/v${TOFU_VERSION}/tofu_${TOFU_VERSION}_linux_amd64.zip" \
    && python3 -c "import zipfile; zipfile.ZipFile('/tmp/tofu.zip').extractall('/tmp/tofu')" \
    && install -m 755 /tmp/tofu/tofu /usr/local/bin/tofu \
    && curl -fsSL -o /tmp/helm.tgz "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" \
    && tar -C /tmp -xzf /tmp/helm.tgz \
    && install -m 755 /tmp/linux-amd64/helm /usr/local/bin/helm \
    && curl -fsSL -o /tmp/docker.tgz \
      "https://download.docker.com/linux/static/stable/x86_64/docker-${DOCKER_CLI_VERSION}.tgz" \
    && tar -C /tmp -xzf /tmp/docker.tgz \
    && install -m 755 /tmp/docker/docker /usr/local/bin/docker \
    && rm -rf /tmp/uv* /tmp/tf /tmp/tofu /tmp/helm.tgz /tmp/linux-amd64 /tmp/docker

# pod 内 shellwrap / エージェントが参照する環境変数。JAVA_HOME / RUSTUP_HOME /
# CARGO_HOME は shellwrap が unset のときのフォールバックで prefix を見るため、
# image 側で正しい場所を先に set しておく。
ENV JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 \
    RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH="/usr/local/go/bin:/usr/local/cargo/bin:${PATH}"

COPY opencode/backend/entrypoint.sh /usr/local/bin/entrypoint.sh
# shellwrap（opencode.json の shell）とポッド再構築用スクリプト。seed に失敗した
# ときの保険として、baton は config/bin が無ければ /opt/oc/bin を symlink する。
COPY opencode/backend/tools/ /opt/oc/bin/
RUN chmod +x /usr/local/bin/entrypoint.sh /opt/oc/bin/*

USER 1000
ENV HOME=/home/kigawa
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
