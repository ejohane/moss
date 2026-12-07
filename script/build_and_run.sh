#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="Moss"
BUNDLE_ID="com.erikjohansson.Moss"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_BINARY="$APP_CONTENTS/MacOS/$APP_NAME"

pkill -x "$APP_NAME" >/dev/null 2>&1 || true

# Ad-hoc signed release bundle with updates disabled.
"$ROOT_DIR/script/package_app.sh"

open_app() {
  if [[ -n "${MOSS_VAULT:-}" ]]; then
    /usr/bin/open -n --env "MOSS_VAULT=$MOSS_VAULT" "$APP_BUNDLE"
  else
    /usr/bin/open -n "$APP_BUNDLE"
  fi
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app
    sleep 3
    pgrep -x "$APP_NAME" >/dev/null
    "$APP_CONTENTS/Helpers/moss" --help >/dev/null
    echo "$APP_NAME is running from $APP_BUNDLE"
    ;;
  --install|install)
    INSTALL_PATH="/Applications/$APP_NAME.app"
    rm -rf "$INSTALL_PATH"
    /usr/bin/ditto "$APP_BUNDLE" "$INSTALL_PATH"
    /usr/bin/xattr -cr "$INSTALL_PATH"
    /usr/bin/codesign --verify --deep --strict "$INSTALL_PATH"
    /usr/bin/open "$INSTALL_PATH"
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify|--install]" >&2
    exit 2
    ;;
esac
