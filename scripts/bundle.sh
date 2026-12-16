#!/bin/bash
# Builds "Proxy Switch.app" (arm64 + x86_64, ad-hoc signed) inside this
# repository, in dist/ (ignored by git). It never installs anywhere.
#
#   scripts/bundle.sh
#
# Run from anywhere; it builds the package this script belongs to.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
name="Proxy Switch"
version="${VERSION:-0.1.0}"
out="$root/dist"
# The most the whole universal .app may take, in MiB (1 MiB = 1,048,576
# bytes), counted as disk usage (du -sk). docs/design.md points here instead
# of restating the value.
bundle_limit_mib=26
cd "$root"

# Made by scripts/make-icon.swift and kept in git; without it Finder and
# notifications show the generic app icon, so a missing file stops the build.
icon="Resources/AppIcon.icns"
if [ ! -f "$icon" ]; then
    echo "error: $icon not found; run: swift scripts/make-icon.swift $icon" >&2
    exit 1
fi

# The bundle ID has one source, ControlConstants.appBundleID, which pxs opens
# the app by. Exactly one such line must be there.
id_lines="$(grep -E '^[[:space:]]*public static let appBundleID = "[^"]+"$' Sources/ProxySwitchApplication/Paths.swift || true)"
if [ "$(printf '%s\n' "$id_lines" | grep -c .)" != "1" ]; then
    echo "error: expected one appBundleID line in Sources/ProxySwitchApplication/Paths.swift" >&2
    exit 1
fi
bundle_id="$(printf '%s\n' "$id_lines" | sed -E 's/.*"([^"]+)"$/\1/')"

arches=(--arch arm64 --arch x86_64)
# Nothing loads pxs or the app as a library, so neither needs an export
# trie; an empty export list leaves it out, and strip below can then drop the
# global symbols too, the largest part of what is left after the code itself.
# Not -no_exported_symbols: Swift Build warns on it in linker flags. Given
# here rather than in Package.swift so the package carries no unsafeFlags.
# It applies to every link these commands run: keep the products built here
# executables.
link=(-Xlinker -exported_symbols_list -Xlinker /dev/null)
swift build -c release "${arches[@]}" "${link[@]}" --product ProxySwitchApp
swift build -c release "${arches[@]}" "${link[@]}" --product pxs
bin="$(swift build -c release "${arches[@]}" "${link[@]}" --show-bin-path)"

app="$out/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/bin"
cp "$bin/ProxySwitchApp" "$app/Contents/MacOS/ProxySwitchApp"
# pxs is both the CLI and the engine the app starts. pxs-smoke-host is a
# test tool and never goes in.
cp "$bin/pxs" "$app/Contents/MacOS/pxs"
# For people with no writable PATH folder: the app shows a PATH line to here.
ln -s ../../MacOS/pxs "$app/Contents/Resources/bin/pxs"
ln -s ../../MacOS/pxs "$app/Contents/Resources/bin/proxy-switch"
cp "$icon" "$app/Contents/Resources/AppIcon.icns"

# The app words itself in code (Language in ProxySwitchCore), not in .lproj
# folders: CFBundleLocalizations tells AppKit which languages it handles, so
# windows the system draws for it (notification permission, file panels)
# follow the same choice. English is the fallback, as in the app.
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
    <key>CFBundleExecutable</key><string>ProxySwitchApp</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"

# The app reads its own ID at launch; the built binary must carry the same string.
if ! grep -qF "$bundle_id" "$app/Contents/MacOS/ProxySwitchApp"; then
    echo "error: $bundle_id not found in the app binary" >&2
    exit 1
fi

# Debug and local symbols out: the bundle must stay under bundle_limit_mib.
strip -S -x "$app/Contents/MacOS/ProxySwitchApp" "$app/Contents/MacOS/pxs"

# Ad-hoc: there is no Developer ID. The nested pxs is signed before the app,
# whose signature seals it.
codesign --force --sign - --timestamp=none "$app/Contents/MacOS/pxs"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"

echo "bundle: $app"
echo "bundle id: $bundle_id"
size_bytes=$(( $(du -sk "$app" | awk '{print $1}') * 1024 ))
limit_bytes=$(( bundle_limit_mib * 1024 * 1024 ))
echo "bundle size (bytes, du): $size_bytes of $limit_bytes allowed"
for exe in ProxySwitchApp pxs; do
    echo "$exe: $(stat -f %z "$app/Contents/MacOS/$exe") bytes, archs: $(lipo -archs "$app/Contents/MacOS/$exe")"
done
if [ "$size_bytes" -gt "$limit_bytes" ]; then
    echo "error: bundle takes $size_bytes bytes (du -sk), over the $limit_bytes-byte limit (bundle_limit_mib=$bundle_limit_mib in scripts/bundle.sh)" >&2
    exit 1
fi
