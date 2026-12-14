"""Analysis and unit tests for vite_build wiring and fail() paths.

The ViteBuild action's block-network execution requirement is not
assertable here: skylib 1.9.0's analysistest Action introspection exposes
no execution_requirements field. The requirement itself is exercised by
every sandboxed e2e build.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//private:validation.bzl", "vite_build_validation_error")
load("//private/helpers:node.bzl", "consumer_path", "external_link_error", "foreign_src_error", "overlay_root_error", "package_config_path", "package_entry_path", "runfiles_node_modules_spec", "runfiles_tree_root", "strip_injected_path")

def _subject_ok_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    files = target[DefaultInfo].files.to_list()
    asserts.true(env, len(files) >= 1, "the target must have an output")
    asserts.true(
        env,
        files[0].is_directory,
        "the default output must be the out_dir TreeArtifact",
    )
    actions = analysistest.target_actions(env)
    build_actions = [a for a in actions if a.mnemonic == "ViteBuild"]
    asserts.equals(env, 1, len(build_actions), "ViteBuild action count")
    argv = build_actions[0].argv
    asserts.true(
        env,
        len([a for a in argv if "vite_driver.mjs" in a]) == 1,
        "the action must run node on the vite driver",
    )
    asserts.true(
        env,
        len([a for a in argv if "subject_ok_manifest.json" in a]) == 1,
        "the action must receive the staged manifest",
    )
    return analysistest.end(env)

def _subject_strip_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "inject_strip")
    return analysistest.end(env)

_subject_ok_test = analysistest.make(_subject_ok_impl)

_subject_strip_test = analysistest.make(
    _subject_strip_impl,
    expect_failure = True,
)

def _validation_impl(ctx):
    env = unittest.begin(ctx)

    asserts.true(
        env,
        vite_build_validation_error("app", "dist", [], [], None) == None,
        "valid deps mode",
    )
    asserts.true(
        env,
        vite_build_validation_error("app", "dist", ["--x"], [], "//:node_modules") == None,
        "valid tree mode",
    )
    asserts.true(
        env,
        vite_build_validation_error("app", "/abs", [], [], None) != None,
        "absolute out_dir must fail",
    )
    asserts.true(
        env,
        vite_build_validation_error("app", "", [], [], None) != None,
        "empty out_dir must fail",
    )
    asserts.true(
        env,
        vite_build_validation_error("app", "dist", "--host", [], None) != None,
        "string args must fail",
    )
    asserts.true(
        env,
        vite_build_validation_error("app", "dist", [], ["//:x"], "//:node_modules") != None,
        "deps plus node_modules must fail",
    )

    rel, err = strip_injected_path("components/src/ui/button.tsx", "components/src/")
    asserts.equals(env, "ui/button.tsx", rel, "strip keeps subdirectories")
    asserts.true(env, err == None, "matching strip has no error")

    rel, err = strip_injected_path("components/src/ui/button.tsx", "")
    asserts.equals(env, "button.tsx", rel, "empty strip falls back to basename")
    asserts.true(env, err == None, "basename strip has no error")

    rel, err = strip_injected_path("components/src/ui/button.tsx", "wrong/")
    asserts.true(env, rel == None, "mismatching strip yields no path")
    asserts.true(env, err != None and "injected_srcs" in err and "inject_strip" in err, "mismatching strip must name injected_srcs and inject_strip")

    asserts.true(env, foreign_src_error("apps/web/src/main.tsx", "t") == None, "own-repo src is stageable")
    asserts.true(env, foreign_src_error("../shadcn+/components/ui/button.tsx", "t") != None, "external src must fail")
    asserts.equals(env, "apps/web/src/main.tsx", consumer_path("apps/web/src/main.tsx", "", ""), "main repository src keeps its path")
    asserts.equals(env, "ui/src/App.tsx", consumer_path("../app+/ui/src/App.tsx", "external/app+", "external/app+"), "src of the consumer's own non-main repository is re-rooted")
    asserts.equals(env, "../shadcn+/components/ui/button.tsx", consumer_path("../shadcn+/components/ui/button.tsx", "external/shadcn+", "external/app+"), "src of another repository stays foreign")
    asserts.equals(env, "../shadcn+/components/ui/button.tsx", consumer_path("../shadcn+/components/ui/button.tsx", "external/shadcn+", ""), "an external src of a main repository target stays foreign")

    rel, err = package_config_path("apps/web/vite.config.ts", "apps/web", "t")
    asserts.equals(env, "vite.config.ts", rel, "a config in the package is named relative to it")
    asserts.true(env, err == None, "a config in the package has no error")

    rel, err = package_config_path("apps/web/fixtures/vitest.config.ts", "apps/web", "t")
    asserts.equals(env, "fixtures/vitest.config.ts", rel, "a config in a subdirectory of the package keeps its path below the package")

    rel, err = package_config_path("apps/web/vite.config.ts", "", "t")
    asserts.equals(env, "apps/web/vite.config.ts", rel, "a root target reaches any config of the repository")
    asserts.true(env, err == None, "a config below the repository root has no error")

    rel, err = package_config_path("shared/vite.config.ts", "apps/web", "t")
    asserts.true(env, rel == None, "a config from another package yields no path")
    asserts.true(env, err != None and "package apps/web" in err, "a config from another package names the package")

    rel, err = package_config_path("../shadcn+/vite.config.ts", "", "t")
    asserts.true(env, rel == None, "an external config yields no path")
    asserts.true(env, err != None and "another repository" in err, "an external config names the other repository, from the root package too")

    asserts.true(env, overlay_root_error("itstar_rules_vite++shadcn+shadcn/components", "t") == None, "rooted overlay is usable")
    asserts.true(env, overlay_root_error("", "t") != None, "empty overlay root must fail")
    asserts.true(env, overlay_root_error("_main", "t") != None, "bare repository overlay root must fail")

    return unittest.end(env)

_validation_test = unittest.make(_validation_impl)

def _nm_spec_impl(ctx):
    env = unittest.begin(ctx)

    nm = struct(label = Label("//:node_modules"))
    vite = struct(label = Label("//:node_modules/vite"))
    external_vite = struct(label = Label("@aspect_rules_js//:node_modules/vite"))
    asserts.equals(env, "node_modules:_main/node_modules", runfiles_node_modules_spec(nm, [], "_main", "t"), "tree spec")
    asserts.equals(env, "links:_main/node_modules/vite", runfiles_node_modules_spec(None, [vite], "_main", "t"), "links spec")
    asserts.equals(
        env,
        "links:_main/node_modules/vite,aspect_rules_js+/node_modules/vite",
        runfiles_node_modules_spec(None, [vite, external_vite], "_main", "t"),
        "external links are addressed by canonical repository name",
    )
    asserts.true(env, runfiles_node_modules_spec(None, [], "_main", "t") == None, "neither yields None")

    asserts.equals(
        env,
        "_main/node_modules/vitest/vitest.mjs",
        package_entry_path(Label("//:node_modules"), [], "vitest", "vitest.mjs", "_main", "t"),
        "root tree entry",
    )
    asserts.equals(
        env,
        "_main/apps/web/node_modules/vite/bin/vite.js",
        package_entry_path(Label("//apps/web:node_modules"), [], "vite", "bin/vite.js", "_main", "t"),
        "nested importer tree entry",
    )
    asserts.equals(
        env,
        "_main/apps/web/node_modules/vitest/vitest.mjs",
        package_entry_path(
            None,
            [Label("//apps/web:node_modules/react"), Label("//apps/web:node_modules/vitest")],
            "vitest",
            "vitest.mjs",
            "_main",
            "t",
        ),
        "nested importer link entry",
    )
    asserts.equals(
        env,
        "aspect_rules_js+/tools/node_modules/vitest/vitest.mjs",
        package_entry_path(Label("@aspect_rules_js//tools:node_modules"), [], "vitest", "vitest.mjs", "_main", "t"),
        "external tree entry",
    )

    asserts.true(env, external_link_error(Label("//:node_modules/vite"), "t") == None, "main repository link is linkable")
    asserts.true(
        env,
        external_link_error(Label("@aspect_rules_js//:node_modules/vite"), "t") != None,
        "external link must fail for the dev server",
    )

    asserts.equals(
        env,
        "_main/components/ui",
        runfiles_tree_root(
            depset([struct(short_path = "components/ui/button.tsx"), struct(short_path = "components/ui/card.tsx")]),
            "_main",
        ),
        "main repository tree root carries the workspace name",
    )
    asserts.equals(
        env,
        "shadcn+/components",
        runfiles_tree_root(
            depset([struct(short_path = "../shadcn+/components/ui/button.tsx"), struct(short_path = "../shadcn+/components/lib/cn.ts")]),
            "_main",
        ),
        "external tree root is addressed by canonical repository name",
    )
    asserts.equals(
        env,
        "",
        runfiles_tree_root(
            depset([struct(short_path = "components/ui/button.tsx"), struct(short_path = "../shadcn+/components/ui/card.tsx")]),
            "_main",
        ),
        "files across repositories share no tree root",
    )

    return unittest.end(env)

_nm_spec_test = unittest.make(_nm_spec_impl)

def rule_validation_test_suite(name = "rule_validation_tests"):
    _subject_ok_test(
        name = "subject_ok_test",
        target_under_test = ":subject_ok",
    )
    _subject_strip_test(
        name = "subject_strip_test",
        target_under_test = ":subject_strip",
    )
    _validation_test(name = name + "_validation")
    _nm_spec_test(name = name + "_nm_spec")
