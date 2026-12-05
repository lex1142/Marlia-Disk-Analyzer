#!/bin/bash
# Сборка «Marlia Disk Analyzer.app» без Xcode — только Command Line Tools.
#
#   bash scripts/build-app.sh            # release-сборка → build/Marlia Disk Analyzer.app
#   CONFIG=debug bash scripts/build-app.sh
#   USE_CLT=1 bash scripts/build-app.sh  # принудительно Command Line Tools, даже если установлен Xcode
#   OPEN=1 bash scripts/build-app.sh     # открыть приложение после сборки
#
# Требуется: macOS 14+, Command Line Tools со Swift 6 (`xcode-select --install`).

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/MarliaDiskAnalyzerKit"
CONFIG="${CONFIG:-release}"
APP_NAME="Marlia Disk Analyzer"
EXECUTABLE="MarliaDiskAnalyzer"
BUNDLE_ID="${BUNDLE_ID:-com.marlia.diskanalyzer}"
OUT="$ROOT/build"
APP="$OUT/$APP_NAME.app"

if [[ "${USE_CLT:-0}" == "1" ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
# Сторонний toolchain (swift.org) не содержит плагина SwiftUIMacros — отключаем его.
unset TOOLCHAINS || true

DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
if [[ -z "$DEV_DIR" || ! -d "$DEV_DIR" ]]; then
    echo "✗ Не найдены инструменты разработчика. Установите: xcode-select --install" >&2
    exit 1
fi

echo "▸ Developer dir: $DEV_DIR"
echo "▸ Swift: $(xcrun --find swift)"
xcrun swift --version 2>&1 | head -1

# Проверяем плагин макросов SwiftUI (@State, @Entry …) — без него сборка UI невозможна.
MACROS_PLUGIN="$(find "$DEV_DIR" -name 'libSwiftUIMacros.dylib' -print -quit 2>/dev/null || true)"
if [[ -z "$MACROS_PLUGIN" ]]; then
    echo "⚠ В $DEV_DIR не найден libSwiftUIMacros.dylib — возможна ошибка «plugin for module SwiftUIMacros not found»."
    echo "  Попробуйте другой набор инструментов: USE_CLT=1 bash scripts/build-app.sh"
    echo "  или переустановите Command Line Tools: sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install"
else
    echo "▸ SwiftUI macros plugin: $MACROS_PLUGIN"
fi

# Кэш сборки SwiftPM хранит абсолютные пути: после переименования или переноса папки
# проекта он становится недействительным — очищаем его один раз.
MARKER="$PKG/.build/.package-path"
if [[ -d "$PKG/.build" && "$(cat "$MARKER" 2>/dev/null || true)" != "$PKG" ]]; then
    echo "▸ Папка проекта переименована или перемещена — очищаю кэш сборки…"
    rm -rf "$PKG/.build"
fi

echo "▸ Сборка ($CONFIG)…"
xcrun swift build --package-path "$PKG" -c "$CONFIG" --product MarliaDiskAnalyzer
BIN_DIR="$(xcrun swift build --package-path "$PKG" -c "$CONFIG" --show-bin-path)"
echo "$PKG" > "$MARKER"

echo "▸ Сборка бандла…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MarliaDiskAnalyzer" "$APP/Contents/MacOS/$EXECUTABLE"

# Иконка приложения (CFBundleIconFile = AppIcon).
cp "$ROOT/App/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# Ресурсы SwiftPM, если появятся.
find "$BIN_DIR" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;

sed -e "s/\$(EXECUTABLE_NAME)/$EXECUTABLE/g" \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$BUNDLE_ID/g" \
    -e "s/\$(PRODUCT_NAME)/$APP_NAME/g" \
    -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/14.0/g" \
    "$ROOT/App/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▸ Подпись (ad-hoc, Hardened Runtime)…"
codesign --force --sign - \
    --options runtime \
    --entitlements "$ROOT/App/MarliaDiskAnalyzer.entitlements" \
    "$APP"
codesign --verify --strict "$APP"
# Finder и Dock кэшируют иконки — сообщаем, что бандл обновился.
touch "$APP"

echo "✓ Готово: $APP"
echo "  Full Disk Access: Системные настройки → Конфиденциальность и безопасность → Полный доступ к диску → +"
echo "  (после каждой пересборки ad-hoc подпись меняется — доступ может понадобиться выдать заново)"

if [[ "${OPEN:-0}" == "1" ]]; then
    open "$APP"
fi
