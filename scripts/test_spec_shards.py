"""Regression checks for spec discovery, growth and compiler invocation."""

from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import ANY, call, patch

import spec_shards as runner


class RepositoryTest(unittest.TestCase):
    def test_every_spec_runs_once(self):
        expected = Counter(p.as_posix() for p in Path("spec").glob("**/*_spec.cr"))
        shards = runner.plan()
        actual = Counter(p for paths in shards.values() for p in paths)
        self.assertEqual(actual, expected)
        # Windows runs its smoke test on the first job, which must build hwaro.
        self.assertTrue(next(iter(shards)).startswith("cli"))


class SpecShardsTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(tmp.name)

    def write(self, name, contents="test"):
        path = Path("spec") / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents, encoding="utf-8")
        return path.as_posix()

    def test_discovery(self):
        self.write("support/helper.cr")
        with self.assertRaises(SystemExit):
            runner.plan()
        root = self.write("root_spec.cr")
        nested = self.write("new/group/example_spec.cr")
        functional = self.write("functional/example_spec.cr")
        binary = self.write("new/binary_spec.cr", "run(hwaro_binary)")
        self.assertEqual(runner.plan(), {"cli": [functional, binary], "library": [nested, root]})

    def test_growth_only_splits_the_overflowing_group(self):
        cli = self.write("unit/cli/example_spec.cr")
        paths = [self.write(f"unit/{i}_spec.cr") for i in range(2)]
        self.assertEqual(runner.plan(8), {"cli": [cli], "library": paths})
        paths += [self.write(f"unit/{i}_spec.cr") for i in range(2, 31)]
        shards = runner.plan(8)
        self.assertEqual(shards, runner.plan(8))
        self.assertEqual(shards["cli"], [cli])
        self.assertEqual(Counter(p for files in shards.values() for p in files), Counter(paths + [cli]))
        for files in shards.values():
            self.assertTrue(files)
            self.assertLessEqual(sum(Path(p).stat().st_size for p in files), 8)

    def test_timing_profile_only_contains_positive_whole_seconds(self):
        estimates = json.loads(runner.TIMINGS.read_text(encoding="utf-8"))
        self.assertIsInstance(estimates, dict)
        for path, seconds in estimates.items():
            self.assertTrue(path.startswith("spec/") and path.endswith("_spec.cr"))
            self.assertIs(type(seconds), int)
            self.assertGreater(seconds, 0)

    @patch("spec_shards.sys.stderr")
    def test_runtime_budget_splits_small_files_without_touching_cli(self, stderr):
        cli = self.write("functional/a_spec.cr")
        a, b, c = [self.write(f"{i}_spec.cr") for i in range(3)]
        times = {a: 9, b: 1, c: 2, "spec/deleted_spec.cr": 100}
        self.assertEqual(runner.plan(seconds=10, timings=times),
                         {"cli": [cli], "library-0": [a], "library-1": [b, c]})
        self.assertEqual(runner.plan(seconds=12, timings=times),
                         {"cli": [cli], "library": [a, b, c]})
        self.assertEqual(list(runner.plan(4, seconds=2, timings=times).values()),
                         [[cli], [a], [b], [c]])
        self.assertIn(a, stderr.write.call_args_list[0].args[0])

    def test_profile_merges_processes_and_normalizes_paths(self):
        first, second = Path("one.xml"), Path("two.xml")
        first.write_text(r'''<testsuite>
            <testcase file="C:\work\spec\unit\a_spec.cr" time="0.6"/>
            <testcase file="spec/b_spec.cr" time="0.1"/>
            <testcase file="/work/spec/support/helper.cr" time="10"/>
        </testsuite>''')
        second.write_text('<testsuite><testcase file="/work/spec/unit/a_spec.cr" time="0.5"/></testsuite>')
        self.assertEqual(runner.profile([first, second]), {"spec/unit/a_spec.cr": 2})
        second.write_text("<testsuite/>")
        with self.assertRaises(ValueError):
            runner.profile([second])

    @patch("spec_shards.sys.stderr")
    def test_oversized_spec_is_isolated(self, stderr):
        large = self.write("a_spec.cr", "x" * 100)
        other = self.write("b_spec.cr")
        self.assertEqual(list(runner.plan(8).values()), [[large], [other]])
        self.assertIn(large, stderr.write.call_args_list[0].args[0])

    def test_cache_tracks_paths_and_contents_per_shard(self):
        self.write("functional/example_spec.cr")
        path = self.write("unit/example_spec.cr")
        before = runner.matrix(runner.plan())
        self.write("unit/example_spec.cr", "edit")
        after = runner.matrix(runner.plan())
        self.assertEqual(before[0], after[0])
        self.assertNotEqual(before[1], after[1])
        Path(path).rename("spec/unit/renamed_spec.cr")
        self.assertNotEqual(after[1], runner.matrix(runner.plan())[1])

    def test_missing_cli_fails_instead_of_skipping_examples(self):
        path = self.write("functional/cli_spec.cr")
        for prebuilt in (False, True):
            with self.assertRaisesRegex(SystemExit, "shards build"):
                runner.run("cli-0", [path], prebuilt=prebuilt)

    @patch.dict(os.environ, {}, clear=True)
    @patch("spec_shards.subprocess.check_output", return_value="untagged: 8\n scaling: 2\n")
    @patch("spec_shards.subprocess.run")
    def test_scaling_checks_run_separately_from_the_same_build(self, command, tags):
        runner.run("library", [self.write("unit/example_spec.cr")])
        build = command.call_args_list[0].args[0]
        binary = build[build.index("-o") + 1]
        tags.assert_called_once_with([binary, "--list-tags"], text=True)
        self.assertEqual(command.call_args_list[1:], [
            call([binary, "--tag", "scaling"], check=True, env={"GC_MARKERS": "1"}),
            call([binary, "--tag", "~scaling"], check=True, env={"GC_MARKERS": "1"}),
        ])

    @patch.dict(os.environ, {"GC_MARKERS": "2"}, clear=True)
    @patch("spec_shards.subprocess.check_output", return_value="untagged: 4\n")
    @patch("spec_shards.subprocess.run")
    def test_ordinary_shard_runs_once_and_respects_gc_override(self, command, tags):
        runner.run_binary("bin/spec")
        command.assert_called_once_with(["bin/spec"], check=True, env={"GC_MARKERS": "2"})

    @patch.dict(os.environ, {"HWARO_SPEC_JOBS": "2"}, clear=True)
    @patch("spec_shards.MAX_BYTES", 12)
    @patch("spec_shards.subprocess.run")
    @patch("spec_shards.sys.platform", "linux")
    def test_only_small_shards_use_parallel_codegen(self, command):
        for size, expected in [(8, "2"), (9, "1")]:
            paths = [self.write("one_spec.cr", "x" * size)]
            runner.compile_spec(Path("bin/main.cr"), Path("bin/spec"), paths)
            args = command.call_args.args[0]
            self.assertEqual(args[args.index("--threads") + 1], expected)
            with patch("spec_shards.sys.platform", "win32"):
                runner.compile_spec(Path("bin/main.cr"), Path("bin/spec.exe"), paths)
                args = command.call_args.args[0]
                self.assertEqual(args[args.index("--threads") + 1], "1")
                self.assertFalse(any(str(arg).startswith("--link-flags") for arg in args))

    @patch.dict(os.environ, {"HWARO_SPEC_JOBS": "2"}, clear=True)
    @patch("spec_shards.subprocess.check_output", return_value=" scaling: 1\nresource: 3\n")
    @patch("spec_shards.subprocess.Popen")
    @patch("spec_shards.subprocess.run")
    def test_parallel_filters_partition_after_scaling(self, command, spawn, tags):
        resource = spawn.return_value.__enter__.return_value
        resource.wait.return_value = 0
        runner.run_binary("bin/spec")
        self.assertEqual([c.args[0] for c in command.call_args_list], [
            ["bin/spec", "--tag", "scaling"],
            ["bin/spec", "--tag", "~scaling", "--tag", "~resource"],
        ])
        spawn.assert_called_once_with(
            ["bin/spec", "--tag", "~scaling", "--tag", "resource"],
            env={"GC_MARKERS": "1", "HWARO_SPEC_JOBS": "2"}, stdout=ANY, stderr=subprocess.STDOUT,
        )
        resource.wait.assert_called_once()
        command.return_value.check_returncode.assert_called_once()

    @patch.dict(os.environ, {"HWARO_SPEC_JOBS": "2"}, clear=True)
    @patch("spec_shards.subprocess.check_output", return_value="resource: 3\n")
    @patch("spec_shards.subprocess.Popen")
    @patch("spec_shards.subprocess.run")
    def test_either_parallel_failure_fails_the_shard(self, command, spawn, tags):
        for background, foreground in [(7, 0), (0, 8)]:
            spawn.return_value.__enter__.return_value.wait.return_value = background
            command.return_value = subprocess.CompletedProcess(["bin/spec"], foreground)
            with self.assertRaises(subprocess.CalledProcessError) as failure:
                runner.run_binary("bin/spec")
            self.assertEqual(failure.exception.returncode, background or foreground)

    def cached_binary(self):
        path = Path("bin/hwaro-spec-library.exe" if os.name == "nt" else "bin/hwaro-spec-library")
        path.parent.mkdir()
        path.touch()
        return path

    @patch.dict(os.environ, {}, clear=True)
    @patch("spec_shards.compile_spec")
    @patch("spec_shards.run_binary")
    def test_cache_hit_still_runs_tests_and_default_rebuilds(self, execute, compile_spec):
        binary = self.cached_binary()
        paths = [self.write("example_spec.cr")]
        runner.run("library", paths, prebuilt=True)
        compile_spec.assert_not_called()
        execute.assert_called_once_with(binary)
        runner.run("library", paths)
        compile_spec.assert_called_once_with(binary.with_suffix(".cr"), binary, paths)
        self.assertEqual(execute.call_args_list, [call(binary), call(binary)])

    @patch("spec_shards.run_binary")
    def test_missing_cached_binary_fails_closed(self, execute):
        with self.assertRaisesRegex(SystemExit, "Missing cached binary"):
            runner.run("library", [self.write("example_spec.cr")], prebuilt=True)
        execute.assert_not_called()

    @patch("spec_shards.subprocess.run")
    def test_compilation_failure_stops_before_execution(self, command):
        self.cached_binary()  # A failed rebuild must never execute the old binary.
        command.side_effect = subprocess.CalledProcessError(1, "crystal")
        paths = [self.write("one_spec.cr"), self.write("sub dir/two_spec.cr")]
        with self.assertRaises(subprocess.CalledProcessError):
            runner.run("library", paths)
        command.assert_called_once()
        self.assertTrue(command.call_args.kwargs["check"])
        entry = command.call_args.args[0][-1]
        self.assertEqual([json.loads(line.removeprefix("require ")) for line in entry.read_text().splitlines()],
                         ["../" + p for p in paths])


if __name__ == "__main__":
    unittest.main()
