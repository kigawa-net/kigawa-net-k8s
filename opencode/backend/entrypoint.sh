#!/bin/bash
# opencode serve --service を起動するだけ。
# service.json は書き換えない（opencode が自分のファイルの変更を検知して exit 0 するため）。
# service.json の url は http://0.0.0.0:PORT になるので、baton 側で
# OPENCODE_URL=<NodePort の URL> を設定して url だけ上書きする（パスワードは service.json から読む）。
set -e
PORT="${OPENCODE_PORT:-8080}"
exec /usr/local/bin/opencode serve --service --hostname 0.0.0.0 --port "$PORT"
