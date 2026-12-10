#!/usr/bin/env bash
set -euo pipefail

mode="${1:---dmg}"
case "$mode" in
    --app-only|--dmg) ;;
    *) printf 'Usage: %s [--app-only|--dmg]\n' "$0" >&2; exit 2 ;;
esac

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

"$root/scripts/build-core.sh"
swift build --configuration release --product KeyCorrect
bin="$(swift build --configuration release --show-bin-path)/KeyCorrect"

mkdir -p "$root/dist"
staging="$(mktemp -d "$root/dist/.staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

app="$staging/KeyCorrect.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin" "$app/Contents/MacOS/KeyCorrect"
install -m 644 "$root/Resources/Info.plist" "$app/Contents/Info.plist"
install -m 644 "$root/LICENSE" "$app/Contents/Resources/License.txt"
install -m 644 "$root/Resources/WordFrequencyNotice.md" "$app/Contents/Resources/WordFrequencyNotice.md"
install -m 644 "$root/Resources/Third-Party-Notices.txt" "$app/Contents/Resources/Third-Party-Notices.txt"

"$root/scripts/bundle-grammar.sh" "$app/Contents/Resources/LanguageTool"

plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --options runtime --timestamp=none "$app"
codesign --verify --strict "$app"

if [[ "$mode" == "--app-only" ]]; then
    destination="$root/dist/KeyCorrect.app"
    if [[ -e "$destination" ]]; then
        mv "$destination" "$staging/previous.app"
    fi
    mv "$app" "$destination"
    printf '%s\n' "$destination"
    exit 0
fi

image_contents="$staging/image"
mkdir "$image_contents"
mv "$app" "$image_contents/"
ln -s /Applications "$image_contents/Applications"
install -m 644 "$root/Resources/Install.txt" "$image_contents/Install.txt"

hdiutil create -srcfolder "$image_contents" -volname KeyCorrect -format UDZO "$staging/KeyCorrect.dmg"
hdiutil verify "$staging/KeyCorrect.dmg"
mv -f "$staging/KeyCorrect.dmg" "$root/dist/KeyCorrect.dmg"
(cd "$root/dist" && shasum -a 256 KeyCorrect.dmg > KeyCorrect.dmg.sha256)
printf '%s\n' "$root/dist/KeyCorrect.dmg"
