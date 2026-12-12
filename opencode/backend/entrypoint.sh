#!/bin/bash
# opencode serve を起動するだけ。
# OPENCODE_PASSWORD_FILE があるときは、--service を使わず、固定のパスワードで起動する。
#   - --service の登録(service.json)は、外から書き換わると opencode が exit 0 で自滅する
#     (pod が再起動を繰り返した)。pod では登録が要らないので使わない。
#   - パスワードは、そのファイルに無ければ乱数で作り(0600)、以後は同じ値を使う。baton は同じファイルを
#     password_file として読む(~/.config/baton/backends.json)。
# OPENCODE_PASSWORD_FILE が無いときは、従来どおり --service で起動する。
set -e
PORT="${OPENCODE_PORT:-8080}"
if [ -n "${OPENCODE_PASSWORD_FILE:-}" ]; then
  if [ ! -s "$OPENCODE_PASSWORD_FILE" ]; then
    mkdir -p "$(dirname "$OPENCODE_PASSWORD_FILE")"
    ( umask 077; head -c 32 /dev/urandom | base64 | tr -d '/+=\n' > "$OPENCODE_PASSWORD_FILE" )
  fi
  OPENCODE_SERVER_PASSWORD="$(cat "$OPENCODE_PASSWORD_FILE")"
  export OPENCODE_SERVER_PASSWORD
  exec /usr/local/bin/opencode serve --hostname 0.0.0.0 --port "$PORT"
fi
exec /usr/local/bin/opencode serve --service --hostname 0.0.0.0 --port "$PORT"
