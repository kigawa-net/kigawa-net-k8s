#!/bin/bash
# Rewrite service.json url to a baton-reachable address after opencode starts.
# opencode serve --service writes $HOME/.local/state/opencode/service.json
# with {"url": "http://0.0.0.0:8080", "password": "<stable>", "pid": N}.
# Baton on main reads that file per request, so rewriting url here is enough
# (no baton code change). Password stays as opencode generated it (observed
# stable across restarts, but treat service.json as the channel, not a fixed value).
set -e

PORT="${OPENCODE_PORT:-8080}"
PUBLIC_URL="${OPENCODE_PUBLIC_URL:-http://192.168.1.242:30080}"
SERVICE_FILE="$HOME/.local/state/opencode/service.json"

rewrite_url() {
  python3 - "$SERVICE_FILE" "$PUBLIC_URL" <<'EOF'
import json, sys
path, url = sys.argv[1], sys.argv[2]
with open(path) as f:
    info = json.load(f)
if info.get("url") != url:
    info["url"] = url
    with open(path, "w") as f:
        json.dump(info, f)
    print(f"entrypoint: service.json url -> {url}", flush=True)
EOF
}

# A stale service.json from a previous run (or the other backend) exists on
# the shared NFS volume. The old script only waited for existence, so it
# rewrote the stale file and the server then overwrote it with its own fresh
# 0.0.0.0:8080 url. Remove it so the wait below observes THIS server's file.
rm -f "$SERVICE_FILE"

# Start opencode in background. --service + fixed --port so Service is stable.
/usr/local/bin/opencode serve --service --hostname 0.0.0.0 --port "$PORT" &
OC_PID=$!

# Wait for service.json (up to 60s).
for i in $(seq 1 60); do
  if [ -f "$SERVICE_FILE" ]; then
    break
  fi
  sleep 1
done

if [ ! -f "$SERVICE_FILE" ]; then
  echo "entrypoint: service.json not created after 60s" >&2
  kill "$OC_PID" 2>/dev/null || true
  exit 1
fi

rewrite_url

# The server rewrites service.json itself (observed: url flips back to
# http://0.0.0.0:8080 within a minute), which breaks baton's routing.
# Keep the url pinned while the server lives.
(
  while kill -0 "$OC_PID" 2>/dev/null; do
    sleep 5
    rewrite_url 2>/dev/null || true
  done
) &
LOOP_PID=$!

# Keep container alive as long as opencode runs.
wait "$OC_PID"
RC=$?
kill "$LOOP_PID" 2>/dev/null || true
exit "$RC"
