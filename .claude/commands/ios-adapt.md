Adapt a Primitive app's source code for iOS/Capacitor compatibility.

Run this after `bootstrap-ios.sh` has set up the Capacitor project and configured the Primitive backend. This skill handles the source code changes that a bash script can't do safely.

## Context

Capacitor wraps a web app in a native iOS `WKWebView`. Three auth methods that work in browsers fail inside this webview:

1. **Google OAuth** — popup-based OAuth is blocked in WKWebView. Google explicitly rejects sign-in from embedded webviews.
2. **Passkeys / WebAuthn** — `navigator.credentials` APIs are unavailable or restricted in WKWebView (they work in Safari, not in app webviews).
3. **Magic links** — clicking a `https://...` link on iOS opens Safari, not the Capacitor app. The user never returns to the app.

**OTP (one-time email code)** is the only auth method that works reliably — the user types their email, gets a 6-digit code, types it back. No redirects, no popups, no browser-specific APIs.

## What to do

### Step 1: Install the CapacitorHttp fetch shim in main.ts

**This is the most critical change.** WKWebView enforces CORS on all fetch requests. Since the app runs at `capacitor://localhost` and the API lives at `https://primitiveapi.com`, every API call gets CORS-blocked. The shim replaces `window.fetch` with Capacitor's native HTTP client, which bypasses CORS entirely.

Find `src/main.ts` and add the following:

1. Add imports at the top:
   ```ts
   import { Capacitor, CapacitorHttp } from "@capacitor/core";
   ```

2. Add this function before the `bootstrap()` function:
   ```ts
   function installNativeFetchShim(): void {
     if (!Capacitor.isNativePlatform()) return;
     if (typeof window === "undefined") return;

     const win = window as unknown as {
       fetch?: typeof fetch;
       __primitiveNativeFetchShimInstalled?: boolean;
     };
     if (win.__primitiveNativeFetchShimInstalled) return;

     const originalFetch = win.fetch?.bind(window);
     if (!originalFetch) return;

     win.fetch = async (
       input: RequestInfo | URL,
       init?: RequestInit
     ): Promise<Response> => {
       const req =
         typeof input === "string" || input instanceof URL
           ? new Request(String(input), init)
           : input instanceof Request
             ? input
             : new Request(String(input), init);

       const method = (req.method || "GET").toUpperCase();
       const headers: Record<string, string> = {};
       req.headers.forEach((value, key) => {
         headers[key] = value;
       });

       let data: unknown = undefined;
       if (method !== "GET" && method !== "HEAD") {
         const contentType = req.headers.get("content-type") || "";
         if (contentType.includes("application/json")) {
           try { data = await req.json(); } catch { data = await req.text(); }
         } else {
           data = await req.text();
         }
       }

       try {
         const result = await CapacitorHttp.request({
           url: req.url, method, headers, data,
         });
         const responseHeaders = new Headers();
         if (result.headers) {
           for (const [key, value] of Object.entries(result.headers)) {
             if (typeof value === "string") responseHeaders.set(key, value);
           }
         }
         const body = typeof result.data === "string"
           ? result.data : JSON.stringify(result.data ?? null);
         return new Response(body, { status: result.status, headers: responseHeaders });
       } catch {
         return originalFetch(req);
       }
     };

     win.__primitiveNativeFetchShimInstalled = true;
   }
   ```

3. Call `installNativeFetchShim()` inside `bootstrap()`, **BEFORE** `initializeJsBao()` and any network calls.

4. Guard the service worker registration so it only runs on web:
   ```ts
   if (!Capacitor.isNativePlatform() && "serviceWorker" in navigator) { ... }
   ```

### Step 2: Fix the auth proxy URL in envConfig.ts

Find `src/config/envConfig.ts` and update `getRefreshProxyBaseUrl()`. The current version uses `window.location.origin/proxy` which resolves to `capacitor://localhost/proxy` — a non-existent local path. On native, derive the proxy URL from the OAuth redirect URI origin instead (typically a Cloudflare Worker).

```ts
import { Capacitor } from "@capacitor/core";

function getRefreshProxyBaseUrl(): string {
  if (typeof window === "undefined") return "/proxy";

  if (Capacitor.isNativePlatform()) {
    const redirectUri = config.oauthRedirectUri;
    if (!redirectUri || typeof redirectUri !== "string") {
      throw new Error(
        "oauthRedirectUri must be configured when auth proxy is enabled on native"
      );
    }
    return `${new URL(redirectUri).origin}/proxy`;
  }

  return `${window.location.origin}/proxy`;
}
```

**Important:** This requires that the domain in `VITE_OAUTH_REDIRECT_URI` (e.g. `https://compstack.app` or a Cloudflare Worker) actually serves a `/proxy/*` endpoint. If the app doesn't have a proxy worker deployed, the auth refresh will fail even with this fix. Check with the app's deployment setup.

### Step 3: Find PrimitiveLogin usage (auth UI changes)

Search `src/` for files that use the `PrimitiveLogin` component (usually in a login page). Look for:
- `<PrimitiveLogin` in templates
- `import PrimitiveLogin` in script blocks

### Step 2: Add Capacitor platform detection

In each file that uses `PrimitiveLogin`, add the Capacitor import and platform check:

```ts
import { Capacitor } from '@capacitor/core';

const isNative = Capacitor.isNativePlatform();
```

Place this alongside other imports and reactive state in the `<script setup>` block.

### Step 3: Make emailAuthMethod platform-conditional

Find the `emailAuthMethod` prop on `<PrimitiveLogin>` and make it conditional:

- If it's currently `emailAuthMethod="magic_link"` → change to `:emailAuthMethod="isNative ? 'one_time_code' : 'magic_link'"`
- If it's currently `emailAuthMethod="one_time_code"` → leave it (already correct for mobile)
- If it's not set at all → add `:emailAuthMethod="isNative ? 'one_time_code' : 'magic_link'"`

### Step 4: Hide non-mobile auth in the PrimitiveLogin component

Find `src/components/auth/PrimitiveLogin.vue` (or wherever the PrimitiveLogin component is defined locally).

Add a Capacitor platform check:
```ts
import { Capacitor } from '@capacitor/core';
const isNative = Capacitor.isNativePlatform();
```

Then modify the computed properties that control auth method visibility:

- `showGoogleButton` — should return `false` when `isNative` is true:
  ```ts
  const showGoogleButton = computed(() => {
    if (isNative) return false;
    return authConfig.value?.hasOAuth ?? false;
  });
  ```

- For passkeys, find where `browserSupportsWebAuthn()` is checked and add an `isNative` guard. Look for `supportsPasskeyAutofill` or passkey-related conditional UI and ensure it's disabled when native:
  ```ts
  // In startPasskeyConditionalUI or equivalent:
  if (isNative) return; // Skip passkey setup on native
  ```

### Step 7: Fix Dynamic Island / safe area layout

On devices with a Dynamic Island or notch, the login form content renders directly under the status bar cutout. On web, the browser chrome handles this automatically. In Capacitor's WKWebView, the app fills the entire screen and must handle safe areas itself.

Find the login page layout (usually `LoginPage.vue` or the component that wraps `PrimitiveLogin`). The login form section should be **vertically centered** on mobile rather than top-aligned. Look for the container that holds the `<PrimitiveLogin>` component and apply:

For the login form container (the `<aside>` or wrapper around PrimitiveLogin):
```vue
<aside
  class="w-full lg:basis-5/12"
  :class="{ 'flex items-center justify-center min-h-screen': isNative }"
>
```

This vertically centers the login form on native while preserving the existing top-aligned layout on web (where the marketing carousel sits beside it).

If the app uses a custom root layout, also add viewport-fit and safe area padding to `index.html`:
```html
<meta name="viewport" content="viewport-fit=cover, width=device-width, initial-scale=1.0">
```

And in the app's root CSS (e.g. `style.css` or `App.vue`):
```css
body {
  padding-top: env(safe-area-inset-top);
  padding-bottom: env(safe-area-inset-bottom);
}
```

This ensures content respects the safe area on ALL screens, not just login.

### Step 8: Verify the changes compile

After making changes, run:
```bash
pnpm type-check
```

If there are type errors related to `@capacitor/core`, verify it was installed (it should have been by `bootstrap-ios.sh`).

### Step 6: Rebuild and test

```bash
pnpm build && npx cap sync ios
```

Then rebuild the iOS app:
```bash
cd ios/App && xcodebuild -project App.xcodeproj -target App -configuration Debug \
  -sdk iphonesimulator -arch arm64 build CODE_SIGNING_ALLOWED=NO
```

## Important notes

- **Do NOT remove auth methods from the Primitive backend** unless the user explicitly asks for mobile-only mode. Web users still need Google OAuth, passkeys, and magic links. The source code changes are purely UI-level conditional hiding.
- **Do NOT modify files outside `src/`** — this skill only touches application source code.
- **Preserve all existing functionality** for web/desktop users. The `isNative` check ensures changes only affect the Capacitor-wrapped iOS build.
- If PrimitiveLogin is imported from `primitive-app` package (not a local component), you cannot modify it directly. In that case, wrap it in a local component that passes the conditional props, or advise the user to request a `disableNonMobileAuth` prop upstream.
