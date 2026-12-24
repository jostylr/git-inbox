#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
bundle=build/GitInbox.app
mkdir -p build
stage=$(mktemp -d build/inbox.XXXXXX)
working="$stage/GitInbox.app"
mkdir -p "$working/Contents/MacOS" "$working/Contents/Resources" .build/module-cache
swiftc -O -swift-version 5 -module-cache-path .build/module-cache -target "$(uname -m)-apple-macosx13.0" Sources/*.swift -o "$working/Contents/MacOS/GitInbox"
cp Resources/Info.plist "$working/Contents/Info.plist"
plutil -lint "$working/Contents/Info.plist"
codesign --force --sign - "$working"
codesign --verify --strict "$working"
if [[ -e "$bundle" ]]; then
    mv "$bundle" "$stage/previous"
    if ! mv "$working" "$bundle"; then
        mv "$stage/previous" "$bundle"
        exit 1
    fi
    mv "$stage/previous" ".build/previous-${stage:t}"
else
    mv "$working" "$bundle"
fi
# Finder can add view metadata while the new bundle is being built.
rm -f "$stage/.DS_Store"
rmdir "$stage"
print -r -- "${bundle:A}"
