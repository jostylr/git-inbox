# Releasing Git Inbox

Push reviewed changes to [GitHub](https://github.com/jostylr/git-inbox) and tag the tested commit. GitHub provides source downloads for each tag. Apple signing is only needed here for distributing the built app.

## Distribute a macOS app

Set up Xcode and a Developer ID Application certificate in Keychain. Run `xcrun notarytool store-credentials GitInbox-notary` once. Check the bundle identifier and version in `Resources/Info.plist` and run the [tests](README.md) before building.

Replace the example signing identity below. These commands sign a separate copy of the universal app and submit it to Apple.

```sh
set -eu
UNIVERSAL=1 scripts/build.sh
stage=$(mktemp -d build/release.XXXXXX)
app="$stage/GitInbox.app"
ditto build/GitInbox.app "$app"
identity='Developer ID Application: Your Name (TEAMID)'
codesign --force --options runtime --timestamp --sign "$identity" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$stage/submission.zip"
xcrun notarytool submit "$stage/submission.zip" --keychain-profile GitInbox-notary --wait
```

Wait for **Accepted**. In the same shell, attach the notarization ticket and package the app.

```sh
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=4 "$app"
ditto -c -k --keepParent "$app" "$stage/GitInbox-macOS.zip"
shasum -a 256 "$stage/GitInbox-macOS.zip"
```

Attach `GitInbox-macOS.zip` and its SHA-256 checksum to the GitHub release. Test the download on a clean Mac before announcing it. Keep `submission.zip` private.
