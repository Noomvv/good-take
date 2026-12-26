#!/bin/bash
# Собирает Good Take и упаковывает в DMG: приложение и ярлык на «Программы».
# Запуск: scripts/make-dmg.sh [папка для DMG], по умолчанию build в корне репозитория.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "${1:-$root/build}"
out="$(cd "${1:-$root/build}" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/goodtake-dmg.XXXXXX")"
trap 'rm -rf "$work"' EXIT

echo "Собираю Release…"
# Отладочные записи вырезаются до подписи: в них пути к исходникам с именем пользователя.
if ! xcodebuild -project "$root/Otbor.xcodeproj" -scheme Otbor -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath "$work/dd" \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=debugging build > "$work/build.log" 2>&1; then
    grep -E "error:|BUILD FAILED" "$work/build.log" >&2 || tail -20 "$work/build.log" >&2
    exit 1
fi

app="$work/dd/Build/Products/Release/Good Take.app"
codesign --verify --deep --strict "$app"
if grep -rqaF "$HOME/" "$app"; then
    echo "В приложении остался путь к домашней папке, DMG не собран." >&2
    exit 1
fi
version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")"

mkdir "$work/dmg"
ditto "$app" "$work/dmg/Good Take.app"
ln -s /Applications "$work/dmg/Applications"

# Сначала во временную папку: сорванная упаковка не испортит прежний DMG.
echo "Упаковываю…"
hdiutil create -quiet -volname "Good Take" -srcfolder "$work/dmg" -fs HFS+ -format UDZO "$work/GoodTake.dmg"
hdiutil verify -quiet "$work/GoodTake.dmg"
mv -f "$work/GoodTake.dmg" "$out/GoodTake-$version.dmg"

echo "Готово: $out/GoodTake-$version.dmg ($(du -h "$out/GoodTake-$version.dmg" | cut -f1 | tr -d ' '))"
