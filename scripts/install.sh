#!/bin/zsh
# Збирає Release і встановлює PhotoSwipe.app у /Applications.
# Використання: ./scripts/install.sh [--no-open]
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="PhotoSwipe"
BUNDLE_ID="local.photoswipe.PhotoSwipe"
BUILD_DIR="build.noindex"
DEST="/Applications/$APP_NAME.app"
OPEN_AFTER=1
[[ "${1:-}" == "--no-open" ]] && OPEN_AFTER=0

if ! command -v xcodegen >/dev/null; then
    echo "Немає xcodegen. Встанови: brew install xcodegen" >&2
    exit 1
fi

echo "→ Генерую проєкт"
xcodegen generate --quiet

echo "→ Збираю Release"
LOG="$BUILD_DIR/install-build.log"
mkdir -p "$BUILD_DIR"
if ! xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
        -derivedDataPath "$BUILD_DIR" build >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" >&2 || tail -20 "$LOG" >&2
    echo "Збірка не вдалася. Повний лог: $LOG" >&2
    exit 1
fi

if pgrep -f "$DEST/Contents/MacOS/" >/dev/null; then
    echo "→ Закриваю запущений $APP_NAME"
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in {1..10}; do
        pgrep -f "$DEST/Contents/MacOS/" >/dev/null || break
        sleep 0.5
    done
fi

echo "→ Встановлюю в $DEST"
rm -rf "$DEST"
cp -R "$BUILD_DIR/Build/Products/Release/$APP_NAME.app" "$DEST"

echo "✓ Готово"
(( OPEN_AFTER )) && open "$DEST"
exit 0
