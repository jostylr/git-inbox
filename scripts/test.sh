#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/module-cache
swiftc -DINBOX_TEST -swift-version 5 -module-cache-path .build/module-cache Sources/Settings.swift Sources/Git.swift Sources/GitActivity.swift Sources/Reconcile.swift Tests/Runner.swift -o .build/runner
python3 -B Tests/check.py
python3 -B Tests/sync.py
python3 -B Tests/reconcile.py
python3 -B Tests/queue.py
python3 -B Tests/group.py
python3 -B Tests/onboarding.py
python3 -B Tests/withdraw.py
