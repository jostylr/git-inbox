#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/module-cache
swiftc -DUI_TEST -swift-version 5 -module-cache-path .build/module-cache Sources/*.swift Tests/TrayCheck.swift -o .build/tray-check
.build/tray-check
swiftc -DUI_TEST -DBATCH_FIXTURE -swift-version 5 -module-cache-path .build/module-cache Sources/*.swift Tests/BatchCheck.swift -o .build/batch-check
python3 -B Tests/batch.py
