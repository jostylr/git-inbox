#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
tree=$(git rev-parse 'HEAD^{tree}')
files=(.gitignore README.md THREADS.md RELEASE.md Install-Git-Inbox.command
       Resources/Info.plist Sources Tests codex scripts inbox.py request.py request-batch.py)
if git cat-file -e "${tree}:LICENSE" 2>/dev/null; then
    files+=(LICENSE)
fi
git archive --format=zip --prefix=GitInbox/ --output=build/GitInbox-Source.zip "$tree" -- "${files[@]}"
print -r -- "Exported committed source from $(git rev-parse --short HEAD) to build/GitInbox-Source.zip"
