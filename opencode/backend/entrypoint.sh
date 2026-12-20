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

# kubectl / gh / ssh / step を復元する。pod の rootfs は ephemeral で、
# ~/.local/bin と ~/.config/gh（gh のログイン）・~/.ssh（鍵）は消える。
# 状態は config(PVC/NFS)と /nfs/state にあるので、起動時にそこから拾う。
# restore は best effort: 失敗しても opencode は起動させる。
# config 側（seed 元・修正がすぐ効く）と /opt/oc/bin（イメージ焼き込み・git の最新）
# の両方を実行する。片方だけだと「config の seed が古い」「image の焼き込みが古い」
# のどちらかで欠けた修正になる（2026-12-19 実測: config が古い版のままの pod が
# gh 未ログインになった）。restore は冪等なので2回やっても問題ない。
for _rt in "$HOME/.config/opencode/bin/restore-tools.sh" /opt/oc/bin/restore-tools.sh; do
  [ -f "$_rt" ] || continue
  if ! _out=$(timeout 60 bash "$_rt" 2>&1); then
    echo "restore-tools.sh ($_rt): failed: $_out" >&2
  fi
done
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
