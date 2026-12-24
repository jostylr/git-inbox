# Publishing Git Inbox

## Source on GitHub

Run the tests in README.md. Commit the version you intend to share, then run `scripts/export-source.sh`. It archives selected paths from the committed tree into `build/GitInbox-Source.zip`. Uncommitted changes, local settings, request queues, app builds, HISTORY.md and the Git database are excluded. Inspect the ZIP and build from a freshly unpacked copy.

For a clean first publication, initialize a new repository from the **unpacked contents**. Review author name and email, choose the destination and visibility, and decide on a license before sharing. Pushing the development branch directly would also publish its ancestors. The initial creation of a remote branch is outside Git Inbox's existing-branch sync workflow. Source distribution does not require Apple signing.

## Downloadable app outside the Mac App Store

1. Use an Apple Developer Program account, current Xcode and a **Developer ID Application** certificate with its private key in Keychain. Confirm the bundle identifier in Resources/Info.plist belongs to the publisher. Review the version and build number. Use `security find-identity -v -p codesigning` to identify the signing identity.
2. Run `xcrun notarytool store-credentials GitInbox-notary` interactively once. Keep credentials in Keychain. Never commit a certificate, API key or password.
3. Build from a reviewed checkout. The default build targets this Mac. Use the universal option below for Apple silicon and Intel. Perform distribution signing on a separate copy.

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

4. Confirm **Accepted**. Review the log with `xcrun notarytool log SUBMISSION_ID --keychain-profile GitInbox-notary`. Only after acceptance, attach the ticket and create the final ZIP from the stapled app in the same shell.

```sh
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=4 "$app"
ditto -c -k --keepParent "$app" "$stage/GitInbox-macOS.zip"
shasum -a 256 "$stage/GitInbox-macOS.zip"
```

5. Test an actual browser download on a clean Mac. Verify Gatekeeper, setup, bundled helpers, optional Codex installation and a disposable Git workflow. Users need Git, plus Python 3 for agent integration and a working SSH setup for GitHub. Attach the final ZIP and checksum to a versioned GitHub Release. Keep the submission ZIP private.

Apple references: [Notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and [Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
