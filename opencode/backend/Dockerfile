# opencode-backend image. Built by CI (.github/workflows/opencode-backend-build.yml),
# never locally (binary is 240MB and must not be committed).
# Version pin lives here (ARG), the registry tag (main-<sha>) is managed by release.yml.
#
# Base is node:22 to match main (node v22.19.0, no bun on main).

# 2026-12-17: 2.3.0(2026-11-13) から 2.5.1(2026-12-09) へ更新。
# 固まった run(上流の応答停止で完了も中断も書かれない)が /active に残り続け、
# baton が「数時間実行中」表示になり pod も止められない事例の対策として、
# 2.4.x〜2.5.x の修正を取り込む。2.6.x は当日リリースのため見送り( soaked 待ち)。
ARG OPENCODE_VERSION=2.5.1
ARG OPENCODE_SHA256=44fb9fb3de611c98ea42a1f5b5fc016952044f69afafd392b86f867b64291def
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

COPY opencode/backend/entrypoint.sh /usr/local/bin/entrypoint.sh
# shellwrap（opencode.json の shell）とポッド再構築用スクリプト。seed に失敗した
# ときの保険として、baton は config/bin が無ければ /opt/oc/bin を symlink する。
COPY opencode/backend/tools/ /opt/oc/bin/
RUN chmod +x /usr/local/bin/entrypoint.sh /opt/oc/bin/*

USER 1000
ENV HOME=/home/kigawa
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
