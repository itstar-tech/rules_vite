# rules_vite

[![CI](https://img.shields.io/github/actions/workflow/status/itstar-tech/rules_vite/ci.yml?branch=main&style=flat-square&label=CI&labelColor=1B1240&color=14B8A6)](https://github.com/itstar-tech/rules_vite/actions/workflows/ci.yml)
[![BCR](https://img.shields.io/badge/BCR-itstar__rules__vite-5EEAD4?style=flat-square&labelColor=1B1240)](https://registry.bazel.build/modules/itstar_rules_vite)
[![Bazel](https://img.shields.io/badge/Bazel-8%2B-BE49F0?style=flat-square&labelColor=1B1240)](https://bazel.build/)
[![License](https://img.shields.io/badge/License-Apache%202.0-14B8A6?style=flat-square&labelColor=1B1240)](LICENSE)

[Vite](https://vite.dev/) build, [Vitest](https://vitest.dev/) test, dev
server, and node CLI rules for Bazel with bzlmod.

## Quickstart

Requires the standard rules_js setup: a pnpm lockfile translated with
`npm_translate_lock`, packages linked at the workspace root, and the
rules_nodejs toolchain registered.

`MODULE.bazel`:

```starlark
bazel_dep(name = "itstar_rules_vite", version = "0.1.3")
bazel_dep(name = "aspect_rules_js", version = "3.1.2")
bazel_dep(name = "rules_nodejs", version = "6.7.4")

node = use_extension("@rules_nodejs//nodejs:extensions.bzl", "node", dev_dependency = True)
node.toolchain(node_version = "22.14.0")
use_repo(node, "nodejs")

npm = use_extension("@aspect_rules_js//npm:extensions.bzl", "npm", dev_dependency = True)
npm.npm_translate_lock(
    name = "npm",
    pnpm_lock = "//:pnpm-lock.yaml",
    verify_node_modules_ignored = "//:.bazelignore",
)
use_repo(npm, "npm")
```

`BUILD.bazel`:

```starlark
load("@npm//:defs.bzl", "npm_link_all_packages")
load("@itstar_rules_vite//:defs.bzl", "vite_build", "vite_run", "vitest_test")

npm_link_all_packages(name = "node_modules")

vite_build(
    name = "web",
    srcs = glob(["src/**"]) + ["index.html", "package.json", "vite.config.js"],
)

vitest_test(
    name = "unit_tests",
    srcs = glob(["src/**"]) + ["index.html", "package.json", "vite.config.js"],
    config = "vite.config.js",
)

vite_run(
    name = "web.dev",
    args = ["--host"],
)
```

`bazel build //:web` produces the bundle as a TreeArtifact. `bazel test
//:unit_tests` runs vitest with network access blocked. `bazel run //:web.dev`
starts the dev server. See [e2e/](e2e/) for complete working modules.

## Rules

### vite_build

Runs `vite build` as a sandboxed action. The node runtime is the action
executable, invoked on a driver that stages sources, config, and
node_modules into an ephemeral directory, then runs the vite CLI. The
action runs with `block-network` and produces `out_dir` as a TreeArtifact.

Sourcemap `sources` are rewritten to host-independent paths once vite
exits: application files become workspace-relative (`src/App.jsx`) and
linked packages keep their path below the bin directory
(`node_modules/.aspect_rules_js/react@18.3.1/node_modules/react/index.js`).
Without it every `.map` would encode the staging directory, the output base
and the spawn strategy, and the TreeArtifact digest would change on every
clean build. Inline sourcemaps (`--sourcemap inline`) are not rewritten.

By default the entire `node_modules` tree enters the sandbox. Pass
per-package links via `deps` to include only what the app declares; each
link carries its full dependency closure:

```starlark
vite_build(
    name = "web",
    srcs = glob(["src/**"]) + ["index.html"],
    deps = [
        "//:node_modules/@vitejs/plugin-react",
        "//:node_modules/react",
        "//:node_modules/react-dom",
        "//:node_modules/vite",
    ],
)
```

### vitest_test

Runs `vitest run` via a compiled native stub. The stub invokes a node
driver that stages sources, config, and node_modules into a temp directory
under `TEST_TMPDIR`, then runs vitest with the project root pinned to the
staged package. Tests always run with the `block-network` tag.

Snapshots are compared, never written: the test runs vitest in CI mode, so
a `toMatchSnapshot()` with no committed snapshot fails instead of silently
writing one into the throwaway stage. Commit the `__snapshots__/` files and
keep them in `srcs`. Write or update them with
`bazel run //pkg:tests -- -u [file...]`: the driver copies new or changed
`__snapshots__/` files (and sources rewritten by inline snapshots) back
into the source tree and removes the ones vitest dropped as obsolete.
`bazel test --test_arg=-u` fails instead, since its writes would land in
the stage. `--test_env=CI=false` restores vitest's default.

Results are reported per test case: under `bazel test` vitest's JUnit
reporter writes Bazel's `XML_OUTPUT_FILE`, so `bazel-testlogs/<pkg>/<name>/test.xml`
(and anything that reads it: CI test views, BES backends) lists every
case with its file, duration and failure message instead of one entry for
the whole target. The console keeps vitest's `default` reporter unless the
target's `args` pass their own `--reporter`.

`--test_filter=<pattern>` is passed to vitest as `-t <pattern>`: only cases
whose name matches run, the rest are reported as skipped. The test log is
plain text (`NO_COLOR=1`); `--test_env=FORCE_COLOR=1` keeps vitest's colors.

On GitHub Actions, failures become annotations on the pull request at the
failing line, as with plain vitest. Pass the runner's flag through and let
Bazel print the failing logs to the job output, where GitHub reads them:

```
bazel test //... --test_env=GITHUB_ACTIONS --test_output=errors
```

Annotation paths are rewritten from the test's stage to repository paths.
When the Bazel workspace is not the repository root, add
`--test_env=RULES_VITE_ANNOTATION_PREFIX=<workspace path in the repo>`.

Reports vitest writes to disk (`--reporter=html`, `--reporter=json` with
`--outputFile`, a junit `outputFile` of your own, coverage directories)
are kept: files the run creates under the package are copied, at the
same package-relative path, to `TEST_UNDECLARED_OUTPUTS_DIR`, i.e.
`bazel-testlogs/<pkg>/<target>/test.outputs/` (zipped as `outputs.zip`
when `--zip_undeclared_test_outputs` is on).

`bazel coverage` runs vitest with coverage (v8; vitest's default `text`,
`html`, `clover` and `json` reporters plus `lcov`): the text table lands in
the test log, the html/json reports in `test.outputs/coverage/`, and the
lcov, rewritten to workspace paths, feeds Bazel's `coverage.dat` and
`--combined_report=lcov`. It needs `@vitest/coverage-v8` among the test's
node_modules, and `--instrument_test_targets` (the sources are attributes
of the test target itself, which Bazel does not instrument by default):

```
coverage --instrument_test_targets
```

Each `vitest_test` also declares `<name>.watch`: `bazel run //pkg:tests.watch`
runs `vitest watch` against the real workspace tree, like `npx vitest`
outside Bazel, with the same config and node_modules as the test. Edits
rerun the affected tests; trailing args go to vitest
(`bazel run //pkg:tests.watch -- src/lib/calc.test.js`). It is not CI mode,
so as with plain vitest a missing snapshot is written into the source
tree. The node_modules link follows the `vite_run` rules below and is
removed when the watcher exits. The target is tagged `manual`, so
`bazel build //...` and `bazel test //...` leave it out.

### vite_run

Runs the vite dev server against the real workspace tree. Vite watches
the developer's actual sources and serves websocket HMR directly. The
linked `node_modules` tree is symlinked into the workspace for the
server's lifetime and removed on exit. Source edits trigger HMR without
restarting the server; dependency changes require a restart. The links
land at their own path in the workspace, so `node_modules` and `deps` must
come from the main repository; analysis fails for links from another one.

### node_cli

Exposes an npm CLI package as a `bazel run` executable. The entry script
defaults to the `bin` field of the package's `package.json`. The working
directory is set to `BUILD_WORKSPACE_DIRECTORY`:

```starlark
node_cli(
    name = "shadcn",
    package = "//:node_modules/shadcn",
)
```

## Shared component injection

`injected_srcs` stages files into `inject_dir` inside each app's tree,
preserving subdirectories via `inject_strip`:

```starlark
vite_build(
    name = "web",
    srcs = glob(["src/**"]),
    injected_srcs = ["//libs/components:ui"],
    inject_dir = "src/components/ui",
    inject_strip = "libs/components/src/ui/",
)
```

The dev server links the shared directory at the same path via a
workspace symlink. A complete working setup - five applications, one
component set, one lockfile - lives in [example/](example/README.md).

## shadcn components (experimental)

> Experimental: `@itstar_rules_vite//experimental/shadcn` is opt-in and outside semver; it may change or move to its own module without a major release. The old `@itstar_rules_vite//shadcn` path still works but is deprecated.

```starlark
shadcn = use_extension("@itstar_rules_vite//experimental/shadcn:extensions.bzl", "shadcn")
shadcn.components(name = "shadcn", lock = "//:shadcn-lock.json")
use_repo(shadcn, "shadcn")
```

Each locked component is extracted from the registry JSON into a tree
that mirrors the registry layout (`@shadcn//:all_files`; also one
js_library per component, `@shadcn//:button`), with registry-internal
imports rewritten to relative paths. Components are pinned by sha256 in
the lock file. A lock entry missing a component that another one
declares as a registry dependency fails the repository fetch with the
name to add.

ui.shadcn.com is mutable: a republished JSON keeps its URL but changes
its bytes, and cold builds break on the sha mismatch. Pin entries with
`urls` (tried in order) and keep the upstream registry behind a mirror
you control:

```json
{
  "components": {
    "button": {
      "urls": [
        "https://mirrors.example.com/shadcn/new-york-v4/button.json",
        "https://ui.shadcn.com/r/styles/new-york-v4/button.json"
      ],
      "sha256": "..."
    }
  }
}
```

## Labels

| Label | Default | Description |
| --- | --- | --- |
| `node_modules` | `//:node_modules` | The `npm_link_all_packages` tree. |
| `node` | toolchain | Resolved from the registered rules_nodejs toolchain. |

Both are overridable. A nested pnpm importer (a sub-package with its own
`npm_link_all_packages`) passes `node_modules = ":node_modules"`, or its own
`":node_modules/<pkg>"` links as `deps`; the vite and vitest entry points
are derived from those same links, so nothing else needs overriding.
`e2e/nested` is the working example. Runfiles address every repository,
including external ones, by canonical name - exactly the form
File.short_path already carries.

## Dev server links

`bazel run` dev servers symlink the linked `node_modules` tree (or the
per-package `deps` links), the `shared_dir` workspace directory and any
`shared_srcs` runfiles trees into the real workspace for their lifetime.
Concurrent servers share those paths through a refcount marker
(`<path>.rules_vite`) that also records every file the driver created in
overlay directories; the last server to exit removes exactly those files
and never touches anything else. A directory holding untracked files
refuses to be adopted, and a stale marker (after kill -9) makes the next
start fail loudly instead of deleting unknown content. The marker is
read-modify-write without a lock: two servers starting in the same
instant can drop a PID from the list, which at worst leaves the path for
manual removal (marker writes are atomic, so a reader never sees a torn
file). A real `node_modules` directory is never touched.

Removal is conditional: a tracked entry goes away only while it is still a
symlink, or a runfiles copy with its original bytes. An editor's "safe
write" (JetBrains, vim with `backupcopy=no`) replaces the symlink with a
regular file, so that edit never reached the shared source; the server
keeps such files and names them on exit, and the next start refuses the
directory until the change is moved where it belongs. Overlays never
mirror `BUILD`, `BUILD.bazel`, `MODULE.bazel`, `WORKSPACE` or `REPO.bazel`,
so no phantom Bazel package appears inside the app while a server runs.

vite's dependency optimizer cache is pinned per application under
`$TMPDIR/rules_vite_dev/<hash>/cache`: a generated config wraps the app's
own and sets `cacheDir` only when the app did not. The default,
`<root>/node_modules/.vite`, would resolve through the linked tree into
`bazel-out`, and every concurrent server of the workspace would share one
cache and invalidate each other's pre-bundles (`504 Outdated Optimize
Dep`, blank pages).

Consumers should gitignore the symlinked paths (`node_modules` without a
trailing slash also matches the symlink, `*.rules_vite` covers the
markers) and any `inject_dir` the dev server links into app packages.
Gitignored paths are invisible to Tailwind v4's automatic content
detection, so a stylesheet that must style overlay-injected components
registers them with an explicit `@source`; without it the dev stylesheet
silently loses every class only those components use. Register the real
shared directory (for a `shared_dir` overlay, `@source` relative to it),
not the overlay path: vite's module graph holds symlink targets by real
path, so a change Tailwind sees under the overlay path falls outside the
graph and forces a full page reload, while the real path keeps it a hot
update. The example's globals.css (`@source "../"`) already lives in the
shared tree.

## Common errors and fixes

- **`verify_node_modules_ignored` fails in `npm_translate_lock`**: Add
  `node_modules` (and any nested `<pkg>/node_modules` directories) to
  `.bazelignore` at the workspace root so Bazel ignores linked trees.
- **Missing package link after editing `package.json` (`no such target '//:node_modules/<pkg>'`)**:
  Regenerate `pnpm-lock.yaml` with `pnpm install --lockfile-only` (or
  `pnpm install`) and verify the package is declared in `package.json` for that
  importer. When using `deps = [...]` instead of `node_modules = "//:node_modules"`,
  include `//:node_modules/vite` (for `vite_build` / `vite_run`) or
  `//:node_modules/vitest` (for `vitest_test`) plus every package imported by
  your config and sources.
- **`vitest_test` snapshots fail in CI mode or `bazel test --test_arg=-u` fails**:
  `vitest_test` runs Vitest in CI mode so missing snapshots fail instead of
  silently writing into the ephemeral stage. Update snapshots with
  `bazel run //pkg:unit_tests -- -u [file...]` (never `bazel test --test_arg=-u`),
  commit the generated `__snapshots__/` files, and include them in `srcs`.
- **Dev server (`vite_run`) and `ibazel` / stale `.rules_vite` markers**:
  The dev server rule is `vite_run` (not `vite_dev_server`). Run it directly
  with `bazel run //:web.dev` without `ibazel`: Vite watches real workspace
  sources and serves native HMR. Restart only when `BUILD.bazel` or
  `pnpm-lock.yaml` changes. If a previous process was killed with `kill -9` and
  startup refuses to adopt a stale `<path>.rules_vite` marker, inspect and
  remove the stale symlink and `.rules_vite` marker file, then rerun.
- **`shadcn` extension fails on missing dependency or sha256 mismatch**:
  If a fetch fails with `<component> is required by another component but missing from the lock`,
  add that component entry with `urls` and `sha256` to `shadcn-lock.json`.
  Because `ui.shadcn.com` republishes JSON in place, pin `urls` with a mirror
  you control first. For Tailwind v4 styling of overlay-injected components,
  add `@source` pointing at the real shared directory (not the gitignored
  overlay path).

## Known limitations

- `block-network` is enforced by the local sandbox; remote executors
  honor it only if the platform supports network isolation.
- Staging directories are cleaned by exit and signal handlers; `kill -9`
  still leaks the temp directory.
- On macOS the staging directory lives in TMPDIR, outside the sandbox;
  contents are cleaned but never sandbox-confined.

## Repo layout

```
defs.bzl                    public API
shadcn/                     module extension + repo rules
docs/api/defs.md            generated API reference
example/                    five-app monorepo sharing one component set
e2e/{vanilla,react,shadcn}  standalone consumer modules
private/
  build.bzl, run.bzl, test.bzl, cli.bzl
  helpers/                  js_stub_binary, node, js_library
  tools/                    node drivers
  snapshots/                committed snapshots of generated repos
  tests/                    bazel_skylib unittest suites
```

## Development

```bash
bazel run //:buildifier -- --mode=check --lint=warn <files>
bazel run //:gazelle
bazel run //docs:update_docs
bazel run //private/snapshots:snapshots
bazel test //private/...
```

## Compatibility

Bazel 8+ (bzlmod), macOS and Linux. CI (Bazel 8.7.0 and 9.2.0, ubuntu and
macos) covers vite 7.3.1 and 8.3.1, vitest 3.2.4 and 5.0.3 across the
consumer modules under `e2e/` and `example/`.
