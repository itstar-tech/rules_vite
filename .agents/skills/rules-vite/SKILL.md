---
name: rules-vite
description: Set up and troubleshoot Vite builds, Vitest tests, native HMR dev servers (vite_run), npm CLIs (node_cli), and experimental, opt-in shadcn components in Bazel 8+ with bzlmod using itstar-tech/rules_vite.
---

# rules_vite

Use this skill when adding or debugging Vite, Vitest, or shadcn targets in a Bazel 8+ bzlmod workspace with `rules_vite`.

## Quick setup checklist

1. Ensure `.bazelignore` ignores `node_modules` (and any nested `<pkg>/node_modules` directories).
2. Add `itstar_rules_vite`, `aspect_rules_js`, and `rules_nodejs` to `MODULE.bazel`:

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

3. Link npm packages and declare targets in `BUILD.bazel`:

```starlark
load("@npm//:defs.bzl", "npm_link_all_packages")
load("@itstar_rules_vite//:defs.bzl", "node_cli", "vite_build", "vite_run", "vitest_test")

npm_link_all_packages(name = "node_modules")

vite_build(
    name = "web",
    srcs = glob(["src/**"]) + ["index.html", "package.json", "vite.config.ts"],
    deps = [
        "//:node_modules/@vitejs/plugin-react",
        "//:node_modules/react",
        "//:node_modules/react-dom",
        "//:node_modules/vite",
    ],
)

vitest_test(
    name = "unit_tests",
    srcs = glob(["src/**"]) + ["index.html", "package.json", "vite.config.ts"],
    config = "vite.config.ts",
    node_modules = "//:node_modules",
)

vite_run(
    name = "web.dev",
    args = ["--host", "--port", "5173"],
)

node_cli(
    name = "shadcn",
    package = "//:node_modules/shadcn",
)
```

## Choosing attributes correctly

- **Rule names:** Load `vite_build`, `vitest_test`, `vite_run`, `node_cli` from `@itstar_rules_vite//:defs.bzl`. Do not invent `vite_dev_server`.
- **`deps` vs `node_modules`:** Use `deps` with per-package links (`"//:node_modules/vite"`, `"//:node_modules/react"`, ...) for slim build/test sandboxes, OR `node_modules = "//:node_modules"` for the full linked tree. Never set both on the same target.
- **Nested pnpm workspaces:** Call `npm_link_all_packages(name = "node_modules")` in the sub-package and pass `node_modules = ":node_modules"` (or `":node_modules/<pkg>"` in `deps`). Vite and Vitest entry points are derived automatically.
- **Dev server (`vite_run`):** Run `bazel run //pkg:web.dev` directly. Do not wrap with `ibazel`; Vite watches real workspace files with native HMR. Add `node_modules` and `*.rules_vite` to `.gitignore`.
- **Watch mode (`vitest_test`):** Every `vitest_test` also declares `<name>.watch`, tagged `manual`. Run `bazel run //pkg:unit_tests.watch -- src/lib/feature.test.js` directly, without `ibazel`; Vitest watches the real workspace with the test's config and node_modules. It is not CI mode: missing snapshots are written to the source tree, and tests that assert `CI` semantics fail there, so run those with `bazel test`.
- **Shared components & shadcn:**
  - External files (such as `@shadcn//:all_files`) cannot go in `srcs`. Pass them in `injected_srcs` with `inject_dir` and `inject_strip` on `vite_build` and `vitest_test`, and in `shared_srcs` (or `shared_dir` for live workspace directories) on `vite_run`.
  - Lock shadcn components in `shadcn-lock.json` via `@itstar_rules_vite//experimental/shadcn:extensions.bzl` (`shadcn.components(name = "shadcn", lock = "//:shadcn-lock.json")`), using `urls` with a mirror first to guard against mutable upstream JSON at `ui.shadcn.com`.

## Troubleshooting

- **`verify_node_modules_ignored` fails:** Add `node_modules` to `.bazelignore`.
- **Vitest snapshots fail:** Run `bazel run //pkg:unit_tests -- -u` (never `bazel test --test_arg=-u`), commit `__snapshots__/`, and include them in `srcs`.
- **A test fails only under `<name>.watch`:** The watcher is not CI mode, unlike `bazel test`. Run tests that assert `CI` semantics with `bazel test`, and review snapshots the watcher wrote before committing them.
- **`bazel coverage` produces no JS coverage:** Add `@vitest/coverage-v8` to `package.json`, regenerate `pnpm-lock.yaml`, and pass `--instrument_test_targets`.
- **Tailwind v4 drops classes from injected components:** Add `@source` pointing to the real shared source directory, not the gitignored overlay path.
- **GitHub Actions annotations:** Run `bazel test //... --test_env=GITHUB_ACTIONS --test_output=errors` (add `--test_env=RULES_VITE_ANNOTATION_PREFIX=<subdir>` if the Bazel workspace is nested).

## Verification commands

```bash
bazel build //:web
bazel test //:unit_tests
bazel coverage --instrument_test_targets //:unit_tests
```
