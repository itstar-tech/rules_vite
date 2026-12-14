"""Analysis tests for the targets a vitest_test derives: `<name>.watch`, and
the defaults that keep `vite_run` on vite.

The watcher runs against the developer's workspace, outside any sandbox, so
what it does there is checked by .github/scripts/vitest_watch.sh in CI. Here
only what the rules wire is asserted: the manifest the driver reads, the
argv the stub embeds, and the `manual` tag that keeps a watcher from
failing a wildcard build of a test that is valid.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//private:test.bzl", "vitest_watch_tags")

_FIXTURES = "_main/private/tests/fixtures"
_DRIVER = "_main/private/tools/dev_driver.mjs"
_CONFIG = "../../../private/tests/fixtures/vite.config.js"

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
            _CONFIG,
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
            _CONFIG,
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

def _watch_tags_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ["manual"], vitest_watch_tags([]), "an untagged test gets a manual watcher")
    asserts.equals(env, ["exclusive", "manual"], vitest_watch_tags(["exclusive"]), "the watcher keeps the test's tags and adds manual")
    asserts.equals(env, ["manual"], vitest_watch_tags(["manual"]), "manual is not repeated")
    given = ["small"]
    vitest_watch_tags(given)
    asserts.equals(env, ["small"], given, "the test's own tags are not modified")
    return unittest.end(env)

_watch_tags_test = unittest.make(_watch_tags_impl)

def _shared_config_watch_impl(ctx):
    env = analysistest.begin(ctx)
    wiring = _driver_inputs(env, "shared_config_test.watch")
    if wiring == None:
        return analysistest.end(env)
    manifest, embedded = wiring
    asserts.equals(
        env,
        _FIXTURES + "/node_modules/vitest/vitest.mjs",
        manifest["vite_entry"],
        "the watcher runs the vitest of the node_modules the test links",
    )
    asserts.equals(
        env,
        [
            _FIXTURES + "/nested/shared_config_test.watch_manifest.json",
            "watch",
            "--config",
            "../" + _CONFIG,
        ],
        embedded[2:],
        "the watcher reaches a config of the parent package with one ../ per directory of its own",
    )
    return analysistest.end(env)

_shared_config_watch_test = analysistest.make(_shared_config_watch_impl)

def watch_test_suite():
    """Declares the watcher tests of the fixtures of its package.

    Those fixtures are the tests `watched`, `watched_deps` and
    `watched_without_vitest`, and the dev server `dev`.
    """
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
    _watch_tags_test(name = "watch_tags_test")

def shared_config_watch_suite(name = "shared_config_watch_test"):
    """Declares, in a package that holds `shared_config_test`, the test of its watcher.

    That vitest_test takes its config from another package, which the watcher
    must reach without failing the build.
    """
    _shared_config_watch_test(
        name = name,
        target_under_test = ":shared_config_test.watch",
    )
