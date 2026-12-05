#!/bin/bash
# Упаковка собранного «Marlia Disk Analyzer.app» для релиза: DMG и zip.
#
#   bash scripts/build-app.sh && bash scripts/package-release.sh
#   VERSION=1.1.0 bash scripts/package-release.sh   # версия в имени zip (по умолчанию — из Info.plist)
#
# Результат в build/release/:
#   Marlia-Disk-Analyzer.dmg            образ с приложением и ярлыком «Программы»;
#                                        имя без версии, чтобы работала постоянная ссылка
#                                        releases/latest/download/Marlia-Disk-Analyzer.dmg
#   Marlia-Disk-Analyzer-<версия>.zip   то же приложение в архиве
#   SHA256SUMS.txt                      контрольные суммы

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Marlia Disk Analyzer"
APP="$ROOT/build/$APP_NAME.app"
DIST="$ROOT/build/release"

if [[ ! -d "$APP" ]]; then
    echo "✗ Не найдено $APP — сначала соберите приложение: bash scripts/build-app.sh" >&2
    exit 1
fi

VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")}"
DMG="$DIST/Marlia-Disk-Analyzer.dmg"
ZIP="$DIST/Marlia-Disk-Analyzer-$VERSION.zip"

echo "▸ Проверка подписи…"
codesign --verify --strict "$APP"
echo "  Архитектуры: $(lipo -archs "$APP/Contents/MacOS/MarliaDiskAnalyzer")"

mkdir -p "$DIST"
rm -f "$DIST"/Marlia-Disk-Analyzer*.dmg "$DIST"/Marlia-Disk-Analyzer*.zip "$DIST/SHA256SUMS.txt"

echo "▸ zip…"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# hdiutil на CI иногда падает с «Resource busy» — повторяем несколько раз.
retry() {
    local n=0
    until "$@"; do
        n=$((n + 1))
        if (( n >= 5 )); then return 1; fi
        echo "  повтор ($n)…"
        sleep 3
    done
}

echo "▸ DMG…"
WORK="$(mktemp -d)"
trap 'hdiutil detach "$WORK/mnt" -quiet 2>/dev/null || true; rm -rf "$WORK"' EXIT
STAGE="$WORK/stage"
mkdir -p "$STAGE" "$WORK/mnt"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/App/AppIcon.icns" "$STAGE/.VolumeIcon.icns"
chmod 644 "$STAGE/.VolumeIcon.icns"

retry hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg" -quiet
# Иконка тома: флаг «custom icon» на корне образа (SetFile есть в Xcode и Command Line Tools).
retry hdiutil attach "$WORK/rw.dmg" -mountpoint "$WORK/mnt" -nobrowse -noverify -noautoopen -quiet
if xcrun --find SetFile >/dev/null 2>&1; then
    xcrun SetFile -a C "$WORK/mnt"
else
    echo "  SetFile не найден — образ будет без своей иконки"
fi
retry hdiutil detach "$WORK/mnt" -quiet
retry hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG" -quiet
hdiutil verify "$DMG" -quiet

(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" > SHA256SUMS.txt)

echo "✓ Готово: $DIST"
ls -lh "$DIST" | tail -n +2 | awk '{print "  " $5 "\t" $9}'
