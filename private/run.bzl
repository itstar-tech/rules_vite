"""Vite dev server as a `bazel run` target with native HMR.

The executable is a compiled native stub that runs node on a driver
script. The driver serves the real workspace tree so vite watches the
developer's actual sources and serves websocket HMR directly. The linked
node_modules tree is symlinked into the workspace for the servers'
lifetime and removed by the last server to exit; a pre-existing real
node_modules directory is never touched. Source edits trigger HMR without
a server restart; dependency changes require restarting the server.
"""

load("@hermetic_launcher//launcher:lib.bzl", "launcher")
load("//private/helpers:js_stub_binary.bzl", "js_stub_binary")
load("//private/helpers:node.bzl", "external_link_error", "overlay_root_error", "package_config_path", "package_entry_path", "runfiles_node_modules_spec", "runfiles_tree_root")

def _vite_run_impl(ctx):
    node = ctx.toolchains["@rules_nodejs//nodejs:toolchain_type"].nodeinfo.node

    for link in ([ctx.attr.node_modules] if ctx.attr.node_modules else []) + ctx.attr.deps:
        error = external_link_error(link.label, ctx.label.name)
        if error:
            fail(error)
    node_modules_spec = runfiles_node_modules_spec(ctx.attr.node_modules, ctx.attr.deps, ctx.workspace_name, ctx.label.name)

    overlay_sources = []
    if ctx.attr.shared_dir:
        overlay_sources.append("ws:" + ctx.attr.shared_dir)
    if ctx.attr.shared_srcs:
        shared_files = depset(transitive = [
            dep[DefaultInfo].files
            for dep in ctx.attr.shared_srcs
        ])
        shared_root = runfiles_tree_root(shared_files, ctx.workspace_name)
        error = overlay_root_error(shared_root, ctx.label.name)
        if error:
            fail(error)
        overlay_sources.append("rf:" + shared_root)
    overlay_spec = "-"
    if ctx.attr.inject_dir and overlay_sources:
        overlay_spec = ctx.attr.inject_dir + "=" + ",".join(overlay_sources)

    vite_entry = ctx.workspace_name + "/" + ctx.attr.vite_entry if ctx.attr.vite_entry else package_entry_path(
        ctx.attr.node_modules.label if ctx.attr.node_modules else None,
        [dep.label for dep in ctx.attr.deps],
        ctx.attr.cli_package,
        ctx.attr.cli_entry,
        ctx.workspace_name,
        ctx.label.name,
    )

    config_args = []
    if ctx.attr.config:
        config_relative_path, error = package_config_path(ctx.file.config.short_path, ctx.label.package, ctx.label.name)
        if error:
            fail(error)
        config_args = ["--config", config_relative_path]

    manifest_file = ctx.actions.declare_file(ctx.label.name + "_manifest.json")
    ctx.actions.write(manifest_file, json.encode({
        "node_modules": node_modules_spec,
        "vite_entry": vite_entry,
        "package": ctx.label.package or ".",
        "overlay": overlay_spec,
    }))

    executable = js_stub_binary(
        ctx,
        node,
        ctx.file._driver,
        runfiles = [manifest_file],
        embedded_args = ctx.attr.cli_args + config_args,
    )

    trees = ([ctx.attr.node_modules[DefaultInfo].files] if ctx.attr.node_modules else []) + [
        dep[DefaultInfo].files
        for dep in ctx.attr.deps
    ] + [
        dep[DefaultInfo].files
        for dep in ctx.attr.shared_srcs
    ] + [
        dep[DefaultInfo].files
        for dep in ctx.attr.data
    ]
    runfiles = ctx.runfiles(
        files = [node, ctx.file._driver, manifest_file],
        transitive_files = depset(transitive = trees),
    )

    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        RunEnvironmentInfo(environment = dict(ctx.attr.env)),
    ]

def _cli_run_attrs():
    """The attributes of the rules that run an npm CLI against the workspace."""
    return {
        "vite_entry": attr.string(
            doc = "The vite CLI entry script, workspace-relative inside runfiles. " +
                  "Empty derives it from node_modules (or the vite link in deps).",
        ),
        "cli_package": attr.string(
            doc = "npm package whose CLI runs against the workspace.",
            default = "vite",
        ),
        "cli_entry": attr.string(
            doc = "The CLI script inside cli_package.",
            default = "bin/vite.js",
        ),
        "cli_args": attr.string_list(
            doc = "Arguments placed before the ones bazel run appends (e.g. a subcommand).",
        ),
        "config": attr.label(
            doc = "Config file passed to the CLI as --config.",
            allow_single_file = True,
        ),
        "node_modules": attr.label(
            doc = "The whole npm_link_all_packages tree; prefer deps.",
        ),
        "deps": attr.label_list(
            doc = "Per-package node_modules links; linked individually under " +
                  "node_modules in the workspace for the server's lifetime.",
        ),
        "inject_dir": attr.string(
            doc = "Package-relative directory the shared sources are linked at.",
        ),
        "shared_dir": attr.string(
            doc = "Workspace-relative directory whose files are linked at inject_dir.",
        ),
        "shared_srcs": attr.label_list(
            doc = "Labels whose files are linked at inject_dir from runfiles " +
                  "(generated shared trees); their deepest common directory " +
                  "is used as the source root.",
        ),
        "env": attr.string_dict(
            doc = "Environment variables exported for the dev server.",
        ),
        "data": attr.label_list(
            doc = "Extra targets built before the server starts and exposed in " +
                  "its runfiles (for example the npm_link_package link of a " +
                  "first-party package the vite config aliases).",
            allow_files = True,
        ),
        "_driver": attr.label(
            doc = "The node driver that links node_modules and runs vite.",
            default = Label("//private/tools:dev_driver.mjs"),
            allow_single_file = True,
        ),
    }

_CLI_RUN_TOOLCHAINS = [
    launcher.finalizer_toolchain_type,
    launcher.template_toolchain_type,
    "@rules_nodejs//nodejs:toolchain_type",
]

_vite_run = rule(
    implementation = _vite_run_impl,
    attrs = _cli_run_attrs(),
    executable = True,
    toolchains = _CLI_RUN_TOOLCHAINS,
)

workspace_cli_run = rule(
    implementation = _vite_run_impl,
    doc = "Runs an npm CLI against the real workspace tree, the way vite_run " +
          "runs vite. vitest_test uses it for `<name>.watch`.",
    attrs = _cli_run_attrs(),
    executable = True,
    toolchains = _CLI_RUN_TOOLCHAINS,
)

def vite_run(
        name,
        args = [],
        inject_dir = "",
        shared_dir = "",
        shared_srcs = [],
        env = {},
        deps = [],
        node_modules = "//:node_modules",
        vite_entry = "",
        tags = [],
        visibility = None,
        **kwargs):
    """Runs the vite dev server (`bazel run`) with native HMR.

    Sources are served live from the workspace - vite's own watcher and
    websocket HMR with no intermediate process restarts. The linked
    node_modules tree is symlinked into the workspace for the lifetime of
    the server and removed on exit; an existing real node_modules
    directory is respected and left untouched. Concurrent servers on the
    same workspace share the link; the last one to exit removes it.
    Dependency (lockfile/BUILD) changes need a server restart; source
    changes do not - that is what HMR is for.

    Args:
        name: Target name.
        args: Arguments appended to the vite CLI (e.g. ["--host",
            "--port", "5173"]). Passed by bazel run after the driver's
            own argv; a plain list, no shell interpolation.
        inject_dir: Package-relative directory the shared sources are
            linked at for the dev server overlay.
        shared_dir: Workspace-relative directory whose files are linked
            (individually, live for HMR) at inject_dir.
        shared_srcs: Labels whose files are linked at inject_dir from
            runfiles; use for generated shared trees (e.g. a shadcn
            component set).
        env: Environment variables for the dev server (e.g. VITE_* flags
            consumed by the app's vite config).
        deps: Per-package node_modules links; linked individually under
            node_modules in the workspace for the server's lifetime.
        node_modules: The npm_link_all_packages target of the consuming
            workspace ("//:node_modules").
        vite_entry: vite CLI entry script, workspace-relative inside
            runfiles. Empty (the default) derives it from node_modules, or
            from the vite link in deps; override only for exotic layouts.
        tags: Standard tags.
        visibility: Standard visibility (None = package default).
        **kwargs: Forwarded to the rule (tags, testonly, target_compatible_with).
    """
    if deps:
        node_modules = None

    _vite_run(
        name = name,
        vite_entry = vite_entry,
        node_modules = node_modules,
        deps = deps,
        inject_dir = inject_dir,
        shared_dir = shared_dir,
        shared_srcs = shared_srcs,
        env = env,
        args = args,
        tags = tags,
        visibility = visibility,
        **kwargs
    )
