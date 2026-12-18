"""Real runner contracts, with Godot represented only at its process boundary.

RunnerOptionsTests rejects input before mutation and may run as an ordinary test.
RunnerProtocolTests applies the unchanged catalog to disposable source copies:
run ONLY under the shared mutation lock and heavy-run, e.g.:
flock -w 45 /coord/engine-mutation.lock agent-mutate taskset -c 0,1 timeout 180 python3 test/tooling/test_mutant_runner.py
The protocol fixture supplies engine exits, not gameplay mutation evidence.
"""

import hashlib
import json
import math
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(os.environ.get("MUTANT_TEST_ROOT", Path(__file__).resolve().parents[2]))
# Captured from keeper-light-scale with the vendored GUT and strict hook.
FAILURE = (
    'GUT CI: failed: { &"failing": 2, &"failing_tests": 1, &"passing": 1369, '
    '&"passing_tests": 79, &"pending": 0, &"risky": 0, &"scripts": 14, &"tests": 80, '
    '&"deprecated": 0, &"errors": 0, &"warnings": 0, &"orphans": 0 }'
)
ENGINE = r"""#!/usr/bin/env python3
import json, os, signal, sys, time
from pathlib import Path
state = Path(os.environ["PROTOCOL_STATE"])
calls = json.loads(state.read_text()) if state.exists() else []
calls.append(sys.argv[1:])
state.write_text(json.dumps(calls))
mode = os.environ.get("PROTOCOL_MODE", "killed")
if mode == "options":
    sys.exit(99)  # An old runner that ignores invalid flags must stop before mutation.
if "--import" in sys.argv:
    if mode == "import_marker":
        print("ERROR: broken import")
    sys.exit(9 if mode == "import_error" else 0)
gut = sum("--script" in args for args in calls)
if gut == 1:
    if mode == "failed_baseline":
        print(os.environ["PROTOCOL_MARKER"])
        sys.exit(1)
    if mode == "missing_baseline":
        sys.exit(0)
    if mode == "dirty_baseline":
        print("SCRIPT ERROR: broken baseline")
    print("GUT CI: passed")
    sys.exit(7 if mode == "red_baseline" else 0)
if mode == "interrupt_second" and gut == 3:
    ready = Path(os.environ["PROTOCOL_READY"])
    ready.write_text("ready")
    deadline = time.monotonic() + 10
    while not ready.with_suffix(".release").exists():
        if time.monotonic() >= deadline:
            sys.exit(88)
        time.sleep(.01)
    os.kill(os.getppid(), signal.SIGTERM)
    sys.exit(1)
if mode == "survive" and gut == 2:
    print("GUT CI: passed")
    sys.exit(0)
if mode == "crash":
    os.kill(os.getpid(), signal.SIGSEGV)
if mode == "no_hook":
    sys.exit(1)
if mode == "false_pass":
    sys.exit(0)
if mode == "dirty_mutant":
    print("ERROR: broken mutant")
if mode == "bad_status":
    print("GUT CI: passed")
    sys.exit(1)
if mode == "broken_hook":
    print("GUT CI: failed: {")
    sys.exit(1)
if mode == "marker":
    print(os.environ["PROTOCOL_MARKER"])
    sys.exit(1)
totals = dict(
    tests=1, failing_tests=1, errors=int(mode == "errors"), pending=0, risky=0, orphans=0,
    failing=1, passing=0, passing_tests=0, scripts=1, deprecated=0, warnings=0,
)
fields = [f'&"{k}": {v}' for k, v in totals.items()]
if mode == "duplicate_errors":
    fields.insert(2, '&"errors": 1')
if mode == "duplicate_tests":
    fields.insert(0, '"tests": 1')
print("GUT CI: failed: { " + ", ".join(fields) + " }")
if mode == "timeout":
    sys.exit(124)
sys.exit(1)
"""


class RunnerFixture(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory(
            prefix="runner-contract-", dir=os.environ.get("TMPDIR")
        )
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        source = (ROOT / "tools/planted-mutants.sh").read_text()
        block = re.findall(r"^mutants=\(\s*\n(.*?)^\)\s*$", source, re.MULTILINE | re.DOTALL)
        self.assertEqual(len(block), 1)
        self.entries = shlex.split(block[0], comments=True)
        self.names = [entry.split("|", 1)[0] for entry in self.entries]
        self.assertEqual(len(self.names), 55)
        paths = {"tools/planted-mutants.sh"}
        paths.update(
            str(path.relative_to(ROOT))
            for path in (ROOT / "test/tooling").glob("*")
            if path.is_file()
        )
        if (ROOT / "tools/check-mutant-shards.py").exists():
            paths.add("tools/check-mutant-shards.py")
        paths.update(entry.split("|", 3)[1] for entry in self.entries)
        for relative in paths:
            target = self.repo / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, target)
        for args in (["init", "-q"], ["add", "."]):
            subprocess.run(["git", *args], cwd=self.repo, check=True, capture_output=True)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        (self.bin / "godot").write_text(ENGINE)
        (self.bin / "godot").chmod(0o755)
        self.state = self.root / "calls.json"
        self.manifest = self.root / "manifest.json"
        self.ready = self.root / "ready"
        self.env = os.environ.copy()
        for key in ("MUTANT_SHARD", "MUTANT_SHARDS", "MUTANT_MANIFEST"):
            self.env.pop(key, None)
        self.env.update(
            TMPDIR=str(self.root),
            PATH=str(self.bin) + os.pathsep + self.env["PATH"],
            PROTOCOL_STATE=str(self.state),
            PROTOCOL_READY=str(self.ready),
            MUTANT_MANIFEST=str(self.manifest),
        )

    def run_runner(self, *args, mode="killed", env=None):
        environment = dict(self.env, PROTOCOL_MODE=mode)
        environment.update(env or {})
        return subprocess.run(
            ["bash", "tools/planted-mutants.sh", *args],
            cwd=self.repo,
            env=environment,
            text=True,
            capture_output=True,
            check=False,
            timeout=90,
        )

    def calls(self):
        return json.loads(self.state.read_text()) if self.state.exists() else []


class RunnerOptionsTests(RunnerFixture):
    def run_runner(self, *args, mode="options", env=None):
        return super().run_runner(*args, mode=mode, env=env)

    def test_invalid_options_fail_before_engine_or_manifest(self):
        cases = [
            (["--shard"], "requires a value"),
            (["--shards"], "requires a value"),
            (["--manifest"], "requires a value"),
            (["--wat"], "unknown option"),
            (["--shard", "-1"], "nonnegative decimal"),
            (["--shard", "1+1"], "nonnegative decimal"),
            (["--shard", "1.0"], "nonnegative decimal"),
            (["--shards", ""], "nonnegative decimal"),
            (["--shards", "1000000000"], "nonnegative decimal"),
            (["--shards", "56"], "shard count exceeds"),
            (["--shards", "0"], "require 0 <= shard"),
            (["--shard", "4", "--shards", "4"], "require 0 <= shard"),
        ]
        for args, diagnostic in cases:
            with self.subTest(args=args):
                result = self.run_runner(*args)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn(diagnostic, result.stderr)
                self.assertEqual(self.calls(), [])
                self.assertFalse(self.manifest.exists())

    def test_invalid_environment_is_rejected_before_engine(self):
        for env in (
            {"MUTANT_SHARD": ""},
            {"MUTANT_SHARD": "-1"},
            {"MUTANT_SHARDS": "0"},
            {"MUTANT_SHARD": "4", "MUTANT_SHARDS": "4"},
        ):
            with self.subTest(env=env):
                result = self.run_runner(env=env)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn("planted-mutants:", result.stderr)
                self.assertEqual(self.calls(), [])
                self.assertFalse(self.manifest.exists())

    def test_help_does_not_start_baseline_or_mutation(self):
        result = self.run_runner("--help")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("--shard K --shards N", result.stdout)
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.manifest.exists())


class RunnerTempDirectoryTests(unittest.TestCase):
    def test_options_without_tmpdir(self):
        env = os.environ.copy()
        env.pop("TMPDIR", None)
        with tempfile.TemporaryDirectory() as fallback:
            env.update(TEMP=fallback, TMP=fallback)
            result = subprocess.run(
                [sys.executable, __file__, "RunnerOptionsTests", "-v"],
                env=env,
                text=True,
                capture_output=True,
                check=False,
                timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(list(Path(fallback).iterdir()), [])


class RunnerProtocolTests(RunnerFixture):
    def assert_manifest(self, shard, shards, output):
        manifest = json.loads(self.manifest.read_text())
        self.assertEqual(manifest["schema_version"], 1)
        self.assertIs(manifest["complete"], True)
        self.assertEqual((manifest["shard"], manifest["shards"]), (shard, shards))
        digest = hashlib.sha256(("\n".join(self.entries) + "\n").encode()).hexdigest()
        self.assertEqual(manifest["catalog_sha256"], digest)
        expected = [
            (index, name) for index, name in enumerate(self.names) if index % shards == shard
        ]
        self.assertEqual(
            [(record["index"], record["name"]) for record in manifest["mutants"]], expected
        )
        self.assertEqual(manifest["baseline"]["outcome"], "passed")
        for record in [manifest, manifest["baseline"], *manifest["mutants"]]:
            self.assertIsInstance(record["duration_seconds"], (int, float))
            self.assertTrue(math.isfinite(record["duration_seconds"]))
            self.assertGreaterEqual(record["duration_seconds"], 0)
            self.assertLessEqual(record["duration_seconds"], manifest["duration_seconds"])
        lines = [line for line in output.splitlines() if line.startswith("MUTANT ")]
        self.assertEqual(len(lines), len(expected))
        for line, record in zip(lines, manifest["mutants"]):
            self.assertRegex(
                line,
                rf"^MUTANT name={record['name']} index={record['index']} "
                rf"shard={shard}/{shards} outcome={record['outcome']} duration_seconds=\d+\.\d+$",
            )
            self.assertEqual(record["shard"], shard)
        gut_calls = [args for args in self.calls() if "--script" in args]
        self.assertEqual(len(gut_calls), 1 + len(expected))
        self.assertEqual(sum("--import" in args for args in self.calls()), 1)
        for args in gut_calls:
            self.assertIn("-gdir=res://test/unit", args)
            self.assertIn("-gpost_run_script=res://tools/gut-ci-post-run.gd", args)
        return manifest

    def limit_to_two_entries(self):
        # Bound even an old runner that ignores all arguments to two cases.
        runner = self.repo / "tools/planted-mutants.sh"
        source = runner.read_text()
        first, rest = source.split("mutants=(\n")
        lines, last = rest.split("\n)\n", 1)
        runner.write_text(
            first + "mutants=(\n" + "\n".join(lines.splitlines()[:2]) + "\n)\n" + last
        )

    def test_implicit_manifest_leaves_project_untouched(self):
        self.limit_to_two_entries()
        del self.env["MUTANT_MANIFEST"]
        scratch = self.root / "tmp"
        scratch.mkdir()
        self.env["TMPDIR"] = str(scratch)
        sentinel = self.repo / "mutant-manifest-0-of-1.json"
        for mode in ("import_error", "killed"):
            with self.subTest(mode=mode):
                self.state.unlink(missing_ok=True)
                if mode == "import_error":
                    sentinel.write_text("keep me")
                else:
                    sentinel.unlink(missing_ok=True)
                before = set(self.repo.iterdir())
                result = self.run_runner(mode=mode)
                if mode == "import_error":
                    self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                    self.assertIn("import of the temp copy failed", result.stderr)
                    self.assertEqual(sentinel.read_text(), "keep me")
                else:
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn("2 mutants, 2 killed, 0 survived", result.stdout)
                self.assertEqual(set(self.repo.iterdir()), before)
                self.assertEqual(list(scratch.iterdir()), [])

    def test_explicit_cli_manifest_records_import_failure(self):
        output = self.root / "reports" / "cli.json"
        result = self.run_runner("--manifest", str(output), mode="import_error")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        data = json.loads(output.read_text())
        self.assertIs(data["complete"], False)
        self.assertEqual(data["baseline"]["outcome"], "error")
        self.assertEqual(data["mutants"], [])
        self.assertFalse(self.manifest.exists())

    def test_two_entry_fixture_selects_only_second(self):
        self.limit_to_two_entries()
        result = self.run_runner("--shard", "1", "--shards", "2")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        kills = [line for line in result.stdout.splitlines() if line.startswith("KILLED ")]
        self.assertEqual(kills, ["KILLED " + self.names[1]])

    def test_default_runs_all_55_in_catalog_order(self):
        result = self.run_runner()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        data = self.assert_manifest(0, 1, result.stdout)
        self.assertTrue(all(record["outcome"] == "killed" for record in data["mutants"]))
        self.assertIn("55 mutants, 55 killed, 0 survived", result.stdout)

    def test_every_shard_has_full_baseline_and_cli_matches_environment(self):
        explicit = None
        for shard in range(4):
            with self.subTest(shard=shard):
                self.state.unlink(missing_ok=True)
                result = self.run_runner("--shard", str(shard), "--shards", "4")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                data = self.assert_manifest(shard, 4, result.stdout)
                self.assertEqual(len(data["mutants"]), [14, 14, 14, 13][shard])
                if shard == 1:
                    explicit = [(r["index"], r["name"], r["outcome"]) for r in data["mutants"]]
        self.state.unlink()
        result = self.run_runner(env={"MUTANT_SHARD": "1", "MUTANT_SHARDS": "4"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        data = self.assert_manifest(1, 4, result.stdout)
        self.assertEqual([(r["index"], r["name"], r["outcome"]) for r in data["mutants"]], explicit)

    def test_red_baseline_or_import_error_replaces_stale_success(self):
        for mode, outcome in (
            ("red_baseline", "failed"),
            ("failed_baseline", "failed"),
            ("import_error", "error"),
            ("import_marker", "error"),
            ("dirty_baseline", "failed"),
            ("missing_baseline", "failed"),
        ):
            with self.subTest(mode=mode):
                self.state.unlink(missing_ok=True)
                self.manifest.write_text('{"complete":true,"mutants":[{"name":"stale"}]}')
                result = self.run_runner(
                    "--shard", "1", "--shards", "4", mode=mode, env={"PROTOCOL_MARKER": FAILURE}
                )
                self.assertNotEqual(result.returncode, 0)
                data = json.loads(self.manifest.read_text())
                self.assertIs(data["complete"], False)
                self.assertEqual(data["baseline"]["outcome"], outcome)
                self.assertEqual(data["mutants"], [])
                self.assertGreaterEqual(
                    data["duration_seconds"], data["baseline"]["duration_seconds"]
                )
                self.assertNotIn("MUTANT ", result.stdout)
                self.assertEqual(len(self.calls()), 1 if mode.startswith("import") else 2)

    def test_crash_or_invalid_gut_result_is_never_a_kill(self):
        for mode in (
            "crash",
            "timeout",
            "no_hook",
            "broken_hook",
            "duplicate_errors",
            "duplicate_tests",
            "false_pass",
            "dirty_mutant",
            "bad_status",
            "errors",
        ):
            with self.subTest(mode=mode):
                self.state.unlink(missing_ok=True)
                result = self.run_runner("--shard", "0", "--shards", "55", mode=mode)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                data = json.loads(self.manifest.read_text())
                self.assertIs(data["complete"], False)
                self.assertEqual([r["outcome"] for r in data["mutants"]], ["error"])
                self.assertNotIn("KILLED", result.stdout)

    def test_malformed_failure_totals_are_never_a_kill(self):
        for marker in (
            # Exact review cases, then single faults in the full GUT record.
            (
                'GUT CI: failed: { &"tests": 1, &"failing_tests": 1, &"failing": -1, '
                '&"errors": 0, &"pending": 0, &"risky": 0, &"orphans": 0 }'
            ),
            (
                'GUT CI: failed: { &"tests": 1, &"failing_tests": 1, &"failing": 1, '
                '&"errors&": 0, &"pending": 0, &"risky": 0, &"orphans": 0 }'
            ),
            FAILURE.replace('"errors"', '"errors&"'),
            FAILURE.replace('"failing": 2', '"failing": -1'),
            FAILURE.replace('"warnings": 0', '"warnings": -1'),
            FAILURE.replace('&"failing": 2, ', ""),
            FAILURE.replace('&"deprecated": 0, ', ""),
            FAILURE.replace('"warnings"', '"unknown"'),
            FAILURE.replace("{ ", '{ "unknown": 0, '),
            FAILURE.replace('&"errors"', '&&"errors"'),
            FAILURE.replace('&"errors"', r'"\u0065rrors"'),
            FAILURE.replace('"errors": 0', '"errors": -0'),
            FAILURE.replace('"errors": 0', '"errors": 00'),
            FAILURE.replace('"errors": 0', '"errors": false'),
            FAILURE.replace('"failing": 2', '"failing": 2.0'),
            FAILURE.replace('"failing": 2', '"failing": "2"'),
            FAILURE.replace('"failing": 2', '"failing": 0'),
            FAILURE.replace('"failing": 2', '"failing": 1')
            .replace('"failing_tests": 1', '"failing_tests": 2')
            .replace('"passing_tests": 79', '"passing_tests": 78'),
            FAILURE.replace('"passing": 1369', '"passing": 78'),
            FAILURE.replace('"passing_tests": 79', '"passing_tests": 80'),
            FAILURE.replace('"passing_tests": 79', '"passing_tests": 78'),
            FAILURE.replace('"scripts": 14', '"scripts": 0'),
            FAILURE.replace('"pending": 0', '"pending": 1'),
            FAILURE.replace('"risky": 0', '"risky": 1'),
            FAILURE.replace('"orphans": 0', '"orphans": 1'),
            FAILURE.replace('"warnings": 0', '"warnings": 9223372036854775808'),
            FAILURE.replace('"failing_tests": 1', '"failing_tests": 0').replace(
                '"passing_tests": 79', '"passing_tests": 80'
            ),
            FAILURE.replace('"tests": 80', '"tests": 0'),
            FAILURE.replace(" }", ", }"),
            FAILURE + ",",
            FAILURE + "\n" + FAILURE,
        ):
            with self.subTest(marker=marker):
                self.state.unlink(missing_ok=True)
                result = self.run_runner(
                    "--shard", "0", "--shards", "55", mode="marker", env={"PROTOCOL_MARKER": marker}
                )
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                data = json.loads(self.manifest.read_text())
                self.assertIs(data["complete"], False)
                self.assertEqual(data["baseline"]["outcome"], "passed")
                self.assertEqual([r["outcome"] for r in data["mutants"]], ["error"])
                self.assertNotIn("KILLED", result.stdout)

    def test_real_failure_totals(self):
        for marker in (
            FAILURE,
            FAILURE.replace("&", ""),
            FAILURE.replace('&"errors"', '"errors"').replace('"warnings": 0', '"warnings": 1'),
        ):
            with self.subTest(marker=marker):
                self.state.unlink(missing_ok=True)
                result = self.run_runner(
                    "--shard", "0", "--shards", "55", mode="marker", env={"PROTOCOL_MARKER": marker}
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                data = self.assert_manifest(0, 55, result.stdout)
                self.assertEqual(data["mutants"][0]["outcome"], "killed")

    def test_surviving_case_fails_even_with_complete_manifest(self):
        result = self.run_runner("--shard", "0", "--shards", "55", mode="survive")
        self.assertNotEqual(result.returncode, 0)
        data = self.assert_manifest(0, 55, result.stdout)
        self.assertEqual(data["mutants"][0]["outcome"], "survived")
        self.assertIn("1 mutants, 0 killed, 1 survived", result.stdout)

    def test_immediate_result_is_persisted_when_next_case_is_interrupted(self):
        env = dict(self.env, PROTOCOL_MODE="interrupt_second")
        log = self.root / "runner.log"
        with log.open("w+") as stream:
            process = subprocess.Popen(
                ["bash", "tools/planted-mutants.sh", "--shard", "0", "--shards", "4"],
                cwd=self.repo,
                env=env,
                stdout=stream,
                stderr=subprocess.STDOUT,
            )
            try:
                deadline = time.monotonic() + 15
                while (
                    not self.ready.exists()
                    and process.poll() is None
                    and time.monotonic() < deadline
                ):
                    time.sleep(0.01)
                self.assertTrue(self.ready.exists(), log.read_text())
                current = json.loads(self.manifest.read_text())
                self.assertIs(current["complete"], False)
                self.assertEqual(
                    [(r["index"], r["outcome"]) for r in current["mutants"]], [(0, "killed")]
                )
                self.assertIn(
                    f"MUTANT name={self.names[0]} index=0 shard=0/4 outcome=killed", log.read_text()
                )
                self.ready.with_suffix(".release").write_text("release")
                self.assertNotEqual(process.wait(timeout=15), 0)
            finally:
                self.ready.with_suffix(".release").write_text("release")
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=15)
        data = json.loads(self.manifest.read_text())
        self.assertIs(data["complete"], False)
        self.assertEqual(
            [(r["index"], r["outcome"]) for r in data["mutants"]], [(0, "killed"), (4, "error")]
        )
        self.assertNotIn("totals:", log.read_text())


if __name__ == "__main__":
    unittest.main(verbosity=2)
