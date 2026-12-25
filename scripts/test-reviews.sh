#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/module-cache
swiftc -swift-version 5 -module-cache-path .build/module-cache Sources/{Settings,Git,GitActivity,Reconcile,BranchMerge,ThreadItem,BundlePreview,MatchingEdits}.swift Tests/ReviewRunner.swift -o .build/review-runner
python3 -B Tests/reviews.py
