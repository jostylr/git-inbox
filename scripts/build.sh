#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
bundle=build/GitInbox.app
mkdir -p build
stage=$(mktemp -d build/inbox.XXXXXX)
working="$stage/GitInbox.app"
mkdir -p "$working/Contents/MacOS" "$working/Contents/Resources" .build/module-cache
compile_app() {
    swiftc -O -swift-version 5 -module-cache-path .build/module-cache -target "$1-apple-macosx13.0" Sources/*.swift -o "$2"
}
binary="$working/Contents/MacOS/GitInbox"
if [[ ${UNIVERSAL:-0} == 1 ]]; then
    compile_app arm64 "$stage/arm64"
    compile_app x86_64 "$stage/x86_64"
    lipo -create "$stage/arm64" "$stage/x86_64" -output "$binary"
    rm "$stage/arm64" "$stage/x86_64"
else
    compile_app "$(uname -m)" "$binary"
fi
helpers="$working/Contents/Resources/Helpers"
mkdir -p "$helpers/codex/git-inbox/agents"
cp request.py request-batch.py inbox.py Install-Git-Inbox.command THREADS.md README.md RELEASE.md LICENSE "$helpers/"
cp codex/global-instructions.md "$helpers/codex/"
cp codex/git-inbox/SKILL.md "$helpers/codex/git-inbox/"
cp codex/git-inbox/agents/openai.yaml "$helpers/codex/git-inbox/agents/"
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
