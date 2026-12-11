# opencode-backend image (production, version pinned)
#
# Build on main (docker daemon + opencode binary exist there):
#   cp ~/.opencode/bin/opencode ./opencode
#   docker build -t harbor.kigawa.net/private/opencode-backend:v2.3.0 .
#   docker push harbor.kigawa.net/private/opencode-backend:v2.3.0
#   shred -u ./opencode
#
# The binary is intentionally NOT committed (240MB, exact version pin).
# Base is node:22 to match main (node v22.19.0, no bun on main).

FROM node:22-bookworm-slim

RUN useradd -u 1000 -m -d /home/kigawa kigawa \
  && mkdir -p /home/kigawa/.local/share/opencode \
             /home/kigawa/.local/state/opencode \
             /home/kigawa/.config/opencode \
             /home/kigawa/dev \
             /scratch \
  && chown -R 1000:1000 /home/kigawa /scratch

COPY opencode /usr/local/bin/opencode
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/opencode /usr/local/bin/entrypoint.sh

USER 1000
ENV HOME=/home/kigawa
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
