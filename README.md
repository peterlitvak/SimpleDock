# SimpleDock

SimpleDock brings Windows-style taskbar previews to the macOS Dock. Hover over an app’s Dock icon to see its windows.

## Download

The installer requires an Apple silicon Mac running macOS 14 or later. [Download the latest installer](https://github.com/peterlitvak/SimpleDock/releases/latest)

The app is self-signed. The unsigned installer may require **Open Anyway** in **System Settings → Privacy & Security**. [Apple’s Gatekeeper guidance](https://support.apple.com/en-us/102445)

## Demo

![Hovering over Chrome and TextEdit in the Dock shows three windows for each app. Hovering over a thumbnail opens a full-size preview, and clicking brings the selected window forward.](docs/simpledock-demo.gif)

[Watch the screencast in full resolution (MP4)](docs/simpledock-demo.mp4)

## Build from a clone

Use an Apple-silicon Mac with Xcode selected and a Swift 6 toolchain. The app targets macOS 14 or later. The build uses the source, icon, and installer resources in the repository. The build and packaging check used Xcode 27.2.

From the root of the clone, build the release app and native Apple-silicon installer together.

```sh
tools/package-installer
```

The command prints the versioned `.pkg` path. Both the `.pkg` and `SimpleDock.app` are in `local/build/distribution/`. Run `tools/build-probe release` for the app bundle alone. For a ZIP and an installer containing the same signed app, run both commands below.

```sh
tools/package-preview
tools/package-installer local/build/distribution/SimpleDock.app
```

A clean clone builds with an ad hoc app signature. Release builds strip debug symbols before signing to remove local build paths. To reuse a self-signed identity for local release builds, create or import a **Code Signing** identity in your login Keychain. Run `security find-identity -p codesigning`, then save the 40-character certificate fingerprint from **Matching identities** as the only line in `local/self-signing-identity`. This file holds the public fingerprint. The private key lives in Keychain. Reuse the same certificate and bundle ID across releases. [Create a self-signed certificate](https://support.apple.com/guide/keychain-access/create-self-signed-certificates-kyca8916/mac)

An explicit `SIMPLEDOCK_SIGNING_IDENTITY` overrides the local selection. Use `-` for an ad hoc signature or a Developer ID Application identity for Apple’s distribution signing. Set `SIMPLEDOCK_INSTALLER_SIGNING_IDENTITY` independently for Developer ID Installer signing. Debug builds use the ad hoc **SimpleDock-dev** identity. [Apple’s packaging guidance](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) · [Apple’s code-signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)

Run the Swift and installer tests from the clone using these commands. The installer tests use Python 3.11 or later.

```sh
swift test --scratch-path local/build/swiftpm
python3 -B -m unittest discover -v -s tests
```

## Run the Dock preview helper

Open the Apple-silicon `.pkg` from `local/build/distribution/` and follow Installer. It puts **SimpleDock** in `/Applications` and upgrades existing SimpleDock installations there. Upgrade backups are in `/Library/Application Support/SimpleDock/Backups`. If you have a per-user copy in `~/Applications`, move it aside before installing the system-wide copy. Installer opens SimpleDock automatically when you install from a signed-in desktop session.

The installer closes a running packaged copy before replacing it. The release bundle ID is `local.simpledock.SimpleDock`. Installer recognizes earlier packaged copies and carries forward their saved preview opacity.

For workspace installs, `tools/install-preview` installs and opens the built release. It preserves the previous bundle when replacing it. You can also extract the Apple-silicon ZIP and pass its `.app` path to that script.

On every install, including a reinstall of the same version, Installer registers the installed bundle and resets its Accessibility and Screen Recording decisions for the signed-in user. SimpleDock requests Accessibility on launch, then requests Screen Recording once Accessibility is enabled. Approve each in macOS and choose **Quit & Reopen** if System Settings offers it. You can retry either native request from the SimpleDock menu. Ordinary app launches use your existing grants. [Accessibility settings](https://support.apple.com/en-us/guide/mac-help/mh43185/mac) · [Screen Recording settings](https://support.apple.com/en-us/guide/mac-help/mchld6aa7d23/mac)

**Launch at Login** is enabled by default on the first launch of an installed SimpleDock release. You can turn it off from the same menu. If macOS asks for approval, use **Launch at Login Needs Approval…** to open Login Items & Extensions. Clear **Launch at Login** before removing the app. [Apple’s login-item settings](https://support.apple.com/en-gb/guide/mac-help/mtusr003/mac)

Hover a running app’s Dock icon to see its window strip. Move into the strip to hover for an original-size preview or click to restore and focus a window. In the SimpleDock menu, **Large Preview Opacity** defaults to 95% and remembers your selection across launches. Full-size hover requests a new still at the window’s native pixel resolution. Leave the icon and strip to dismiss the previews. **Last seen image** marks a saved in-memory frame for a minimized or hidden window. When capture is unavailable, the tile still shows the window’s title and state and can be selected.

Windows on active Spaces come first, in creation order. A **Space** label identifies a window on another desktop. Hover keeps the current desktop active. Clicking that tile visits its Space through Mission Control and focuses the exact window.

To reproduce the Finder test, open two folders named `Inbox` under different parents and give them different contents and window sizes. Minimize one before starting the helper and the second afterward. Bring a text editor forward, hover Finder in the Dock, then hover each tile to check its original-size image and continued editor focus. Click the second tile to restore its window, then close it and hover Finder again to confirm that the first is still listed.

## Credits and license

Product and design idea by Peter Litvak. Implementation by Codex. Inspired by [HyperDock](https://bahoom.com/hyperdock/).

SimpleDock is available under the [MIT License](LICENSE).
