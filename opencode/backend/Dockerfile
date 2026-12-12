# opencode-backend image. Built by CI (.github/workflows/opencode-backend-build.yml),
# never locally (binary is 240MB and must not be committed).
# Version pin lives here (ARG), the registry tag (main-<sha>) is managed by release.yml.
#
# Base is node:22 to match main (node v22.19.0, no bun on main).

ARG OPENCODE_VERSION=2.3.0
ARG OPENCODE_SHA256=fc0f81522aceeabac47693d88389efa2bc517ce74c2c38fd6967819fcc6e4d3b

FROM node:22-bookworm-slim

ARG OPENCODE_VERSION
ARG OPENCODE_SHA256
ADD https://github.com/sst/opencode/releases/download/v${OPENCODE_VERSION}/opencode-linux-x64.tar.gz /tmp/opencode.tgz

# node:22-bookworm-slim には uid 1000 (node ユーザー) が既にいるため、
# useradd は既存チェック付き。NFS 上の所有権は uid 基準なので名前は問わない。
RUN apt-get update -qq && apt-get install -y --no-install-recommends python3 git ca-certificates \
  && rm -rf /var/lib/apt/lists/* \
  && echo "${OPENCODE_SHA256}  /tmp/opencode.tgz" | sha256sum -c - \
  && mkdir -p /tmp/oc && tar -xzf /tmp/opencode.tgz -C /tmp/oc && rm /tmp/opencode.tgz \
  && install -m 755 "$(find /tmp/oc -name opencode -type f | head -1)" /usr/local/bin/opencode \
  && rm -rf /tmp/oc \
  && if ! id 1000 >/dev/null 2>&1; then useradd -u 1000 -m -d /home/kigawa kigawa; fi \
  && mkdir -p /home/kigawa/.local/share/opencode \
             /home/kigawa/.local/state/opencode \
             /home/kigawa/.config/opencode \
             /home/kigawa/dev \
             /scratch \
  && chown -R 1000:1000 /home/kigawa /scratch

COPY opencode/backend/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

USER 1000
ENV HOME=/home/kigawa
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
