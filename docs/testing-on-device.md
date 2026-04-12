# Testing a Primitive iOS app, end-to-end

This guide walks a first-time user from "nothing installed" to "build on TestFlight." Each phase is independently verifiable — stop at whichever phase matches your goal.

| Phase | Goal | Needs paid Apple account? |
|---|---|---|
| 0 | Prereqs | no |
| 1 | Bootstrap Capacitor/iOS | no |
| 2 | Run on Simulator | no |
| 3 | Run on real device (personal team, 7-day cert) | no |
| 4 | Sign with paid team | **yes** |
| 5 | Archive locally | yes |
| 6 | Create App Store Connect app record | yes |
| 7 | Upload to TestFlight via Xcode GUI | yes |
| 8 | Upload to TestFlight via script | yes |
| 9 | Re-run bootstrap (idempotency) | no |

---

## Phase 0 — Prerequisites

### Required
- **macOS** — Apple Silicon or Intel, recent enough to run current Xcode
- **Xcode** — install from the Mac App Store. This is ~15GB and can take 30+ minutes. Launch it once after install so it can finish component setup.
- **Xcode Command Line Tools** — `xcode-select --install`
- **Xcode license accepted** — `sudo xcodebuild -license accept`
- **Node** ≥ 20 and **pnpm** ≥ 9 — the bootstrap script requires both

### Verify
```bash
xcodebuild -version           # Xcode 16+ recommended
xcode-select -p               # should point inside Xcode.app
xcrun simctl list devices available | grep iPhone   # at least one simulator
node -v                       # v20+
pnpm -v                       # 9+
```

If `xcode-select -p` points to `/Library/Developer/CommandLineTools` instead of inside `Xcode.app`, fix it:
```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

### The prereq most guides forget: install the iOS platform

Installing Xcode ships the **current iOS SDK** (e.g. `iPhoneSimulator26.4.sdk`) but not necessarily the corresponding **iOS platform runtime**. Without the platform, `ibtool` (the storyboard compiler) fails with:

```
error: iOS 26.4 Platform Not Installed.
```

Even though Swift compilation succeeds against the SDK. This blocks simulator builds of any Capacitor-generated iOS project.

Install it from the CLI (~several GB, slow):
```bash
xcodebuild -downloadPlatform iOS
```
Or from Xcode: **Settings → Components → iOS → Get**.

You'll also want the platform if your physical iPhone is running the current iOS (e.g. a brand-new iOS 26.4 device won't be a valid `xcodebuild` destination without it).

### Tested against
This guide was verified on: macOS 26.2, Xcode 26.4, Node 22.22, pnpm 10.28.

---

## Phase 1 — Bootstrap an existing Primitive app

> **Note on the fixture:** the current `fixtures/fresh-init` snapshot can't be used as a test target because the Primitive template has an upstream dep-resolution bug that blocks `pnpm build`. See `docs/primitive-fixture-bug-report.md`. Until upstream ships a fix, Phase 1 is verified against a real existing Primitive app (in our case, `~/Projects/compstack`).

Copy the app to `/tmp` so we don't mutate the working copy:

```bash
rsync -a --exclude node_modules --exclude dist --exclude .git \
  --exclude ios --exclude .wrangler --exclude .worktrees \
  ~/Projects/YOUR_APP/ /tmp/YOUR_APP-cap/
cd /tmp/YOUR_APP-cap
APP_ID=com.yourco.yourapp APP_NAME=YourApp \
  bash ~/path/to/primitive-ios-bootstrap/scripts/bootstrap-ios.sh
```

Expected artifacts after the run:
- `ios/App/App.xcodeproj` and `ios/App/CapApp-SPM/` (Capacitor 8 uses SPM, not CocoaPods — no `.xcworkspace`)
- `capacitor.config.ts` at the repo root with your `appId`/`appName`
- `dist/` containing a real vite build output
- Three new scripts in `package.json`: `cap:sync:ios`, `cap:open:ios`, `ios`

Harmless warnings you'll see: vite will complain that `os`, `path`, `fs`, and `util` were "externalized for browser compatibility" from `js-bao-wss-client`'s sqlite storage provider and from `better-sqlite3`. This is expected — those Node-only modules aren't available in the iOS webview, but the code paths that use them aren't exercised on mobile.

## Phase 2 — Build for iOS Simulator

With Capacitor 8 + SPM, use `-project` (not `-workspace`). The auto-generated `App` scheme's introspection can be flaky with SPM, so build via `-target` directly:

```bash
cd /tmp/YOUR_APP-cap/ios/App
xcodebuild \
  -project App.xcodeproj \
  -target App \
  -configuration Debug \
  -sdk iphonesimulator \
  -arch arm64 \
  -derivedDataPath build \
  build \
  CODE_SIGNING_ALLOWED=NO
```

`CODE_SIGNING_ALLOWED=NO` is safe for simulator — no signing identity needed. The resulting `.app` lands under `ios/App/build/Debug-iphonesimulator/App.app`.

### Pitfalls we actually hit

**"Unable to find a destination matching the provided destination specifier"** with `-destination 'platform=iOS Simulator,name=iPhone 16'`: happens when xcodebuild's scheme introspection reports "Supported platforms for the buildables in the current scheme is empty." Known SPM + auto-scheme interaction. Workaround: use `-target` + `-sdk iphonesimulator` directly (as above) instead of `-scheme` + `-destination`.

**"iOS 26.x Platform Not Installed"** from `ibtool` during `CompileStoryboard`: see Phase 0 prereqs — you need `xcodebuild -downloadPlatform iOS`.

### Launching the simulator (after build)

```bash
# Boot a simulator that matches an installed runtime
xcrun simctl list runtimes                    # see what you have
xcrun simctl boot "iPhone 17"                 # or any device on an installed runtime
open -a Simulator

# Install and launch the built .app
xcrun simctl install booted ios/App/build/Debug-iphonesimulator/App.app
xcrun simctl launch booted com.yourco.yourapp
```

*(Phases 3–9 follow.)*
