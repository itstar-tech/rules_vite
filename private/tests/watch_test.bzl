"""Analysis tests for the targets a vitest_test derives: `<name>.watch`, and
the defaults that keep `vite_run` on vite.

The watcher runs against the developer's workspace, outside any sandbox, so
what it does there is checked by .github/scripts/vitest_watch.sh in CI. Here
only what the rules wire is asserted: the manifest the driver reads and the
argv the stub embeds.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_FIXTURES = "_main/private/tests/fixtures"
_DRIVER = "_main/private/tools/dev_driver.mjs"

def _action_creating(actions, output_suffix):
    """The action of `actions` whose output file name ends with `output_suffix`."""
    for action in actions:
        for output in action.outputs.to_list():
            if output.basename.endswith(output_suffix):
                return action
    return None

def _driver_inputs(env, target_name):
    """The manifest and the embedded argv of the `bazel run` target `target_name`.

    Args:
      env: the analysistest environment.
      target_name: the label name of the target under test.

    Returns:
      A (manifest, argv) tuple, or None when a driver input is missing (the
      failure is already recorded).
    """
    actions = analysistest.target_actions(env)
    manifest_action = _action_creating(actions, target_name + "_manifest.json")
    stub_action = _action_creating(actions, target_name + "_stub")
    if manifest_action == None or stub_action == None:
        asserts.true(env, False, target_name + " must write a manifest and compile a stub")
        return None
    stub_argv = stub_action.argv
    embedded = stub_argv[stub_argv.index("--") + 1:]
    return json.decode(manifest_action.content), embedded

def _watch_tree_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(
        env,
        target[DefaultInfo].files_to_run.executable != None,
        "the watch target must be runnable with bazel run",
    )
    wiring = _driver_inputs(env, "watched.watch")
    if wiring == None:
        return analysistest.end(env)
    manifest, embedded = wiring
    asserts.equals(
        env,
        {
            "node_modules": "node_modules:" + _FIXTURES + "/node_modules",
            "vite_entry": _FIXTURES + "/node_modules/vitest/vitest.mjs",
            "package": "private/tests/fixtures",
            "overlay": "-",
        },
        manifest,
        "the watcher links the test's node_modules and runs the test's vitest",
    )
    asserts.equals(
        env,
        [
            _DRIVER,
            _FIXTURES + "/watched.watch_manifest.json",
            "watch",
            "--config",
            "vite.config.js",
        ],
        embedded[1:],
        "the stub starts vitest watch with the test's config",
    )
    return analysistest.end(env)

def _watch_deps_impl(ctx):
    env = analysistest.begin(ctx)
    wiring = _driver_inputs(env, "watched_deps.watch")
    if wiring == None:
        return analysistest.end(env)
    manifest, embedded = wiring
    asserts.equals(
        env,
        {
            "node_modules": "links:" + _FIXTURES + "/node_modules/react," + _FIXTURES + "/node_modules/vitest",
            "vite_entry": _FIXTURES + "/node_modules/vitest/vitest.mjs",
            "package": "private/tests/fixtures",
            "overlay": "-",
        },
        manifest,
        "in deps mode the watcher links the test's packages and finds vitest among them",
    )
    asserts.equals(
        env,
        [
            _DRIVER,
            _FIXTURES + "/watched_deps.watch_manifest.json",
            "watch",
            "--config",
            "vite.config.js",
        ],
        embedded[1:],
        "the stub starts vitest watch with the test's config",
    )
    return analysistest.end(env)

def _watch_without_vitest_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "deps must include the vitest link")
    return analysistest.end(env)

def _vite_run_defaults_impl(ctx):
    env = analysistest.begin(ctx)
    wiring = _driver_inputs(env, "dev")
    if wiring == None:
        return analysistest.end(env)
    manifest, embedded = wiring
    asserts.equals(
        env,
        {
            "node_modules": "node_modules:" + _FIXTURES + "/node_modules",
            "vite_entry": _FIXTURES + "/node_modules/vite/bin/vite.js",
            "package": "private/tests/fixtures",
            "overlay": "-",
        },
        manifest,
        "vite_run still runs vite from the linked node_modules",
    )
    asserts.equals(
        env,
        [_DRIVER, _FIXTURES + "/dev_manifest.json"],
        embedded[1:],
        "vite_run embeds no CLI arguments of its own",
    )
    return analysistest.end(env)

_watch_tree_test = analysistest.make(_watch_tree_impl)

_watch_deps_test = analysistest.make(_watch_deps_impl)

_watch_without_vitest_test = analysistest.make(
    _watch_without_vitest_impl,
    expect_failure = True,
)

_vite_run_defaults_test = analysistest.make(_vite_run_defaults_impl)

def watch_test_suite():
    _watch_tree_test(
        name = "watch_tree_test",
        target_under_test = ":watched.watch",
    )
    _watch_deps_test(
        name = "watch_deps_test",
        target_under_test = ":watched_deps.watch",
    )
    _watch_without_vitest_test(
        name = "watch_without_vitest_test",
        target_under_test = ":watched_without_vitest.watch",
    )
    _vite_run_defaults_test(
        name = "vite_run_defaults_test",
        target_under_test = ":dev",
    )
