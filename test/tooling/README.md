# Planted mutant shards

Adapted from the unmerged #30 tooling commits
`360af80881934ddb397c92abc4b618b4dc51b9df` (runner and checker) and
`f2e5a6746f8251e1eadc4317d0d5e68ef850d0bf` (contract tests). The workflow
integration is new. The only catalog is the literal Bash array. Case index
`i` belongs to shard `i % N`, in original order.

The matrix supplies the zero-based index and job count. Each worker imports a
scratch copy, runs a clean unit baseline, applies its cases individually and
writes one distinct job output. The final `planted mutants` check requires
matrix success and validates the four reports against the checkout. Reports
from another workflow attempt fail. Rerun all shards together.

## Local verification

On the shared desktop, use a fresh scratch directory with isolated HOME,
XDG cache, config and data directories and TMPDIR. Run serially with the
engine lock and the desktop mutation and heavy-work guards. The example uses
the repository's existing PyYAML tooling to read the same matrix as CI.

```bash
set -euo pipefail
ulimit -c 0
run_locked() {
  agent-budget
  HEAVY_WAIT=40 flock -w 45 /coord/engine-mutation.lock /usr/local/bin/agent-mutate \
    taskset -c 0,1 timeout -k 10 "$@"
}
run_locked 180 python3 -m unittest discover -s test/tooling -v
reports=$(mktemp -d)
export MUTANT_RUN_ID="${reports##*/}"
indices=$(python3 -c 'import yaml
with open(".github/workflows/ci.yml") as stream:
    print(*yaml.safe_load(stream)["jobs"]["mutant-shards"]["strategy"]["matrix"]["shard"])')
read -ra shards <<< "$indices"
for i in "${shards[@]}"; do
  run_locked 900 bash tools/planted-mutants.sh --shard "$i" --shards "${#shards[@]}" \
    --manifest "$reports/$i.json"
done
python3 tools/check-mutant-shards.py --shards 4 "$reports"
```

The normal GUT suite discovers `test_mutant_shards.gd`, which runs the checker
fixtures and option tests outside the mutant unit baseline. The Python
protocol tests substitute only the Godot process in disposable Git trees.
They cover default selection, CLI and environment options, interrupted
writes and engine failures. The workflow tests exercise the actual shell
steps with those fixtures. Only real Godot runs provide mutation evidence.
