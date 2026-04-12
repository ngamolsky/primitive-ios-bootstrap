# Primitive `fresh-init` template: `pnpm install && pnpm build` fails on pristine install

**Date:** 2026-04-08
**Reporter:** Nikita
**Environment:** macOS 26.2, Xcode 26.4, Node 22.22.0 (also repro'd on 20.18.0), pnpm 10.28.2 (also repro'd on 10.17.1)

## Short summary (for Notion Notes field)

A freshly-initialized Primitive app template (`npx primitive-admin init`, as captured in `primitive-ios-bootstrap/fixtures/fresh-init`) cannot complete `pnpm install --frozen-lockfile && pnpm build` as-is.

Vite's config loader crashes with `SyntaxError: Named export 'expand' not found. The requested module 'brace-expansion' is a CommonJS module` at `.pnpm/glob@11.1.0/node_modules/minimatch/dist/esm/index.js:1`.

Root cause: the template's dep tree contains **parallel legacy (CJS) and modern (ESM-native) versions** of several key transitives — `glob`, `minimatch`, `brace-expansion`, `lru-cache`, and two minor versions of `esbuild`. pnpm's isolated node_modules layout should prevent them from colliding, but in this tree it breaks down: copies of the legacy versions end up in the shared hoisted `.pnpm/node_modules/`, and ESM files from inside the modern subtree resolve upward into the wrong (CJS) copy, producing structurally-impossible named imports.

This is not a single-package fix. Patching `brace-expansion` via `pnpm.overrides` surfaces the identical pattern with `lru-cache`; patching that surfaces it with `esbuild`'s version mismatch.

**Full details below** (or in `docs/primitive-fixture-bug-report.md` in primitive-ios-bootstrap repo).

---

## Reproducing

```bash
# From any primitive-ios-bootstrap checkout:
rm -rf /tmp/repro && cp -r fixtures/fresh-init /tmp/repro
cd /tmp/repro
pnpm install --frozen-lockfile   # succeeds
pnpm build                       # fails
```

Or from scratch: `npx primitive-admin init /tmp/repro && cd /tmp/repro && pnpm build`.

## Error (abridged)

```
file:///private/tmp/repro/node_modules/.pnpm/glob@11.1.0/node_modules/minimatch/dist/esm/index.js:1
import { expand } from 'brace-expansion';
         ^^^^^^
SyntaxError: Named export 'expand' not found. The requested module 'brace-expansion' is a CommonJS module,
which may not support all module.exports as named exports.
```

The stack trace shows vite's config loader → `loadConfigFromBundledFile` → Node's ESM loader failing to resolve the named import.

## Dep tree — the two parallel chains

From `pnpm why brace-expansion`:

| Chain | Via | Versions |
|---|---|---|
| **Legacy (CJS)** | `@tailwindcss/vite → vite → stylus → glob@7.2.3 → minimatch@3.1.5 → brace-expansion@1.1.13` | Old pre-ESM world. `brace-expansion@1.1.13` uses `module.exports = expand` (a plain function — no named exports possible). |
| **Legacy (CJS) #2** | `eslint@9.39.4 → minimatch@3.1.5 → brace-expansion@1.1.13` | Same |
| **Legacy (CJS) #3** | `shadcn-vue → vue-metamorph → postcss-styl → stylus → glob@7.2.3 → ...` | Same |
| **Modern (ESM)** | `primitive-app@2.1.7 → glob@11.1.0 → minimatch@10.2.5 → brace-expansion@5.0.5` | ESM-native. `brace-expansion@5.0.5` exports `expand` as a proper named ESM export. |
| **Modern (ESM) #2** | `shadcn-vue → ts-morph@27 → @ts-morph/common@0.28 → minimatch@10.2.5 → brace-expansion@5.0.5` | Same |
| **Modern (ESM) #3** | `shadcn-vue → vue-metamorph → glob@11.1.0 → minimatch@10.2.5 → brace-expansion@5.0.5` | Same |

Every other broken package has the same shape: `lru-cache` v6-era CJS vs v10+ ESM; `esbuild@0.27.3` vs `@0.27.7`.

## Why pnpm's isolation breaks down here

Normally pnpm lays out `.pnpm/<pkg>@<ver>/node_modules/<dep>` as **symlinks** into other `.pnpm/<other>@<ver>/node_modules/<other>/` areas, so each package resolves transitives through its own isolated sibling tree.

In this install, inspection shows:

1. `.pnpm/glob@11.1.0/node_modules/minimatch/` is a **real directory** containing the minimatch files, **not a symlink** to `.pnpm/minimatch@10.2.5/node_modules/minimatch/`.
2. That same `.pnpm/glob@11.1.0/node_modules/` directory has **no sibling `brace-expansion`** at all.
3. `.pnpm/node_modules/` (pnpm's shared hoisted area) contains **real-file copies** of `brace-expansion@1.1.13`, `minimatch@3.1.5`, etc — also not symlinks.
4. Numerous leftover `.ignored_*` real-directory copies exist inside pnpm virtual dirs (e.g. `.pnpm/vite@7.3.2_.../node_modules/.ignored_esbuild`, `.ignored_postcss`, `.ignored_rollup`, `.ignored_fsevents`…), alongside normal symlinks for the same packages. These appear to relate to the "Ignored build scripts" warning pnpm shows at install time.

### Resolution walk that fails

```
vite loads config → static imports chain →
  .pnpm/glob@11.1.0/node_modules/minimatch/dist/esm/index.js   (real copy, not symlinked)
    ↓
  import { expand } from 'brace-expansion'
    ↓
  Node walks:
    .../minimatch/node_modules/brace-expansion     → not present
    .../glob@11.1.0/node_modules/brace-expansion   → NOT PRESENT  ← the isolation gap
    .pnpm/node_modules/brace-expansion             → FOUND (v1.1.13, CJS)
    ↓
  brace-expansion@1.1.13 is `module.exports = function expand(){}`
  Node ESM cannot synthesize a named `expand` export from a function-valued CJS default.
    ↓
  SyntaxError: Named export 'expand' not found.
```

Meanwhile `.pnpm/minimatch@10.2.5/node_modules/minimatch/` DOES have its sibling `brace-expansion@5.0.5` correctly placed. That copy would work — it's just never the one being reached.

## What this is NOT

- **Not a `bootstrap-ios.sh` bug.** Reproduces on the fixture before any Capacitor additions.
- **Not a pnpm version regression within 10.x.** pnpm 10.17.1 and 10.28.2 fail identically (same `.ignored_*` leftovers, same layout).
- **Not a Node regression.** Node 20.18.0 and Node 22.22.0 fail identically — and the failing `import { expand }` against a function-valued CJS default is structurally impossible in any Node version.
- **Not lockfile corruption.** Reproduces with `--frozen-lockfile`.
- **Not a single-package issue.** Overriding `brace-expansion: ^5.0.5` in `pnpm.overrides` surfaces the same error with `lru-cache` (`Named export 'LRUCache' not found`). Overriding `lru-cache: ^11.0.0` too surfaces esbuild's `Cannot start service: Host version "0.27.7" does not match binary version "0.27.3"` — two esbuild minor versions also collide in the virtual store.

## Suggested fix paths

In decreasing order of cleanliness:

1. **Dedupe the template's transitive deps upstream.** One of the Primitive template's direct deps is pulling in the legacy `glob@7 / minimatch@3 / brace-expansion@1 / lru-cache@v6` chain — most likely via an older `stylus`, `postcss-styl`, or `eslint` pin. Upgrading the offender (or swapping `stylus` if it's no longer needed) should collapse the dual chains to one each. Similarly investigate why both `esbuild@0.27.3` and `@0.27.7` end up resolved — probably a peer-dep pin on one of the direct deps.

2. **`pnpm dedupe`** on the template — may help if lockfile simply doesn't reflect what a clean re-resolution would produce.

3. **Ship `pnpm.overrides` in the template's `package.json`** pinning `brace-expansion: ^5.0.5`, `lru-cache: ^11.0.0`, `minimatch: ^10.0.0`, `glob: ^11.0.0`, and a single `esbuild` version. Whack-a-mole, but unblocks users immediately.

4. **Report to pnpm.** The fact that `.pnpm/glob@11.1.0/node_modules/minimatch` is a real directory rather than a symlink into `.pnpm/minimatch@10.2.5/...` looks like a genuine pnpm isolation-contract violation. A minimal repro for their issue tracker: this fixture + `pnpm install --frozen-lockfile && pnpm build`. May be related to the `.ignored_*` handling for packages with un-approved build scripts (`esbuild`, `better-sqlite3`, `sharp`, `workerd`, etc).

## Impact

Blocks:
- Any new `primitive-admin init` → `pnpm build` flow (so: new users onboarding to Primitive).
- The `primitive-ios-bootstrap` script's test fixture (cannot validate the bootstrap against a known-good template snapshot).
- Any tooling / CI that rebuilds the template from scratch.

Not blocking for existing Primitive apps like `compstack` whose lockfiles were pinned before the conflicting deps merged.
