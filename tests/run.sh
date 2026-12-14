#!/bin/bash
# Compiles the Foundation-level logic plus tests/main.swift into a scratch binary and runs it.
# Does not touch build.sh or the installed app. Exit code 0 = all checks passed.
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)/onyx-tests"
swiftc -target arm64-apple-macos14.0 -sdk "$(xcrun --show-sdk-path)" \
    "$DIR/Sources/Core/URLClassifier.swift" \
    "$DIR/Sources/Core/DownloadPolicy.swift" \
    "$DIR/Sources/Core/ExternalAppPolicy.swift" \
    "$DIR/Sources/Core/StartLayout.swift" \
    "$DIR/Sources/Core/TabReorder.swift" \
    "$DIR/Sources/Core/DownloadSpeed.swift" \
    "$DIR/Sources/Core/SiteZoom.swift" \
    "$DIR/Sources/Core/FilterList.swift" \
    "$DIR/Sources/Core/SearchBangs.swift" \
    "$DIR/Sources/Core/KeyShortcut.swift" \
    "$DIR/Sources/Core/OnyxTheme.swift" \
    "$DIR/Sources/Support/ErrorPage.swift" \
    "$DIR/Sources/Passwords/PasswordVault.swift" \
    "$DIR/Sources/Support/JavaScript.swift" \
    "$DIR/Sources/Support/Persistence.swift" \
    "$DIR/Sources/Models/BookmarkItem.swift" \
    "$DIR/Sources/Models/BrowserProfile.swift" \
    "$DIR/Sources/Support/Extensions.swift" \
    "$DIR/tests/main.swift" -o "$OUT"
"$OUT"
