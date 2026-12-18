"""Local matrix and job-output contracts. Run under the mutation lock.

Uses PyYAML from tools/ci-requirements.txt and the isolated protocol fixture.
Only the runner, result guard and coverage commands are exercised here.
"""

import json
import subprocess
import unittest

import test_mutant_runner as runner
import yaml

WORKFLOW = runner.ROOT / ".github/workflows/ci.yml"
RUN_ID = "${{ github.run_id }}-${{ github.run_attempt }}"


class WorkflowTests(runner.RunnerFixture):
    def setUp(self):
        super().setUp()
        self.jobs = yaml.safe_load(WORKFLOW.read_text())["jobs"]

    def test_matrix(self):
        self.assertIn("mutant-shards", self.jobs.keys())
        job = self.jobs["mutant-shards"]
        self.assertEqual(job["strategy"], {"matrix": {"shard": [0, 1, 2, 3]}, "fail-fast": False})
        self.assertEqual(self.jobs["ci"]["timeout-minutes"], 10)
        aggregate = self.jobs["planted-mutants"]
        self.assertEqual(aggregate["name"], "planted mutants")
        self.assertEqual(aggregate["needs"], "mutant-shards")
        self.assertEqual(aggregate["if"], "always()")
        self.assertNotIn("if", job)
        for current in (job, aggregate):
            self.assertEqual(current["timeout-minutes"], 15)
            self.assertNotIn("continue-on-error", current)
            for step in current["steps"]:
                self.assertNotIn("continue-on-error", step)
                if step.get("name") != "Remove scratch directory":
                    self.assertNotIn("if", step)
        checkout, prepare, install, mutants, cleanup = job["steps"]
        self.assertEqual(checkout, self.jobs["ci"]["steps"][0])
        self.assertEqual(aggregate["steps"][1], checkout)
        self.assertEqual(prepare["run"], 'mkdir -p "$TMPDIR"')
        self.assertEqual(install["run"], "bash tools/install-godot-ci.sh")
        self.assertEqual(cleanup, self.jobs["ci"]["steps"][-1])
        self.assertEqual(
            mutants["env"],
            {
                "MUTANT_SHARD": "${{ matrix.shard }}",
                "MUTANT_SHARDS": "${{ strategy.job-total }}",
                "MUTANT_RUN_ID": RUN_ID,
            },
        )

    def execute(self, step, **env):
        return subprocess.run(
            ["bash", "-eo", "pipefail", "-c", step["run"]],
            cwd=self.repo,
            env=dict(self.env, **env),
            capture_output=True,
            check=False,
            text=True,
            timeout=60,
        )

    def test_aggregate_requires_success(self):
        guard = self.jobs["planted-mutants"]["steps"][0]
        self.assertEqual(guard["env"], {"RESULT": "${{ needs.mutant-shards.result }}"})
        for status in ("success", "failure", "skipped", "cancelled", ""):
            with self.subTest(status=status):
                result = self.execute(guard, RESULT=status)
                self.assertEqual(result.returncode == 0, status == "success")

    def test_matrix_outputs_reach_real_checker(self):
        job = self.jobs["mutant-shards"]
        step = job["steps"][3]
        verify = self.jobs["planted-mutants"]["steps"][2]
        self.assertEqual(verify["env"]["MUTANT_RUN_ID"], RUN_ID)
        matrix = job["strategy"]["matrix"]["shard"]
        reports = {}
        for shard in reversed(matrix):
            self.state.unlink(missing_ok=True)
            output = self.root / f"output-{shard}"
            result = self.execute(
                step,
                MUTANT_SHARD=str(shard),
                MUTANT_SHARDS=str(len(matrix)),
                MUTANT_RUN_ID="test-1",
                GITHUB_OUTPUT=str(output),
                TMPDIR=str(self.root),
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            key, value = output.read_text().strip().split("=", 1)
            self.assertEqual(key, f"shard_{shard}")
            self.assertEqual(
                job["outputs"][key], "${{ steps." + step["id"] + ".outputs." + key + " }}"
            )
            self.assertEqual(
                verify["env"][key.upper()], "${{ needs.mutant-shards.outputs." + key + " }}"
            )
            self.assertEqual(json.loads(value)["shard"], shard)
            reports[key.upper()] = value

        def check(run="test-1", **changes):
            return self.execute(verify, MUTANT_RUN_ID=run, **(reports | changes))

        result = check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("55 catalog mutants killed exactly once", result.stdout)
        for key in reports:
            with self.subTest(missing=key):
                self.assertNotEqual(check(**{key: ""}).returncode, 0)
        self.assertNotEqual(check(SHARD_3=reports["SHARD_0"]).returncode, 0)
        self.assertNotEqual(check(run="test-2").returncode, 0)
        partial = json.loads(reports["SHARD_0"])
        partial["mutants"].pop()
        self.assertNotEqual(check(SHARD_0=json.dumps(partial)).returncode, 0)


if __name__ == "__main__":
    unittest.main()
