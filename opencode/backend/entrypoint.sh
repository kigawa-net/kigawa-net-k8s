#!/bin/bash
# Rewrite service.json url to a baton-reachable address after opencode starts.
# opencode serve --service writes $HOME/.local/state/opencode/service.json
# with {"url": "http://0.0.0.0:8080", "password": "<random>", "pid": N}.
# Baton on main reads that file per request, so rewriting url here is enough
# (no baton code change). Password stays as opencode generated it.
set -e

PORT="${OPENCODE_PORT:-8080}"
PUBLIC_URL="${OPENCODE_PUBLIC_URL:-http://192.168.1.242:30080}"
SERVICE_FILE="$HOME/.local/state/opencode/service.json"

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

# Rewrite url to the NodePort address baton can reach from main.
python3 - "$SERVICE_FILE" "$PUBLIC_URL" <<'EOF'
import json, sys
path, url = sys.argv[1], sys.argv[2]
with open(path) as f:
    info = json.load(f)
info["url"] = url
with open(path, "w") as f:
    json.dump(info, f)
print(f"entrypoint: service.json url -> {url}")
EOF

# Keep container alive as long as opencode runs.
wait "$OC_PID"
