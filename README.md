# primitive-ios-bootstrap

Convert a [Primitive](https://primitive.app) app into an iOS app via Capacitor, in one script.

## Usage

From the root of your Primitive app:

```bash
curl -fsSL https://raw.githubusercontent.com/YOUR_GH/primitive-ios-bootstrap/main/scripts/bootstrap-ios.sh | bash
```

Or clone and run:

```bash
bash path/to/primitive-ios-bootstrap/scripts/bootstrap-ios.sh
```

Non-interactive:

```bash
APP_ID=com.yourco.yourapp APP_NAME="YourApp" bash bootstrap-ios.sh
```

## What it does

1. Installs Capacitor deps (`@capacitor/core`, `ios`, `app`, `splash-screen`, `cli`)
2. Writes `capacitor.config.ts`
3. Runs `pnpm build && npx cap add ios`
4. Adds `cap:sync:ios`, `cap:open:ios`, `ios` scripts to `package.json`

The script is **idempotent** — re-running it skips completed steps.

## Manual follow-ups

- Replace the 1024x1024 app icon
- Set `email-auth-method="one_time_code"` on `<PrimitiveLogin>` (Google Sign-In does not work on iOS)
- Register Bundle ID at developer.apple.com
- Configure Xcode signing → Archive → upload to TestFlight

See the full guide: [Bootstrapping a New Primitive iOS App](https://www.notion.so/326f89839569812fb3f4fafe92d8280d)

## Testing

```bash
# snapshot a fresh primitive-admin init once
npx primitive-admin init fixtures/fresh-init

# then iterate:
rm -rf /tmp/cap-test && cp -r fixtures/fresh-init /tmp/cap-test
cd /tmp/cap-test && APP_ID=com.test.app APP_NAME=Test bash ../../scripts/bootstrap-ios.sh
```
