# Build-time baselines

Wall-clock build and test durations are tracked alongside the functional coverage, so a
regression in build time is visible instead of silently accumulating. This is a planning and
regression aid; it is not a correctness gate.

## What is recorded

`scripts/test_all.sh` times each phase and appends a record to the local ledger at
`artifacts/build-times/ledger.jsonl` (git-ignored):

| Phase | Command |
| --- | --- |
| `architecture` | `scripts/check_architecture.py` |
| `feature-flows` | `scripts/feature_flows.py --check` |
| `script-tests` | `unittest discover -s scripts/tests` |
| `unit-tests` | `xcodebuild … -scheme Verdi test` |
| `ui-tests` | `xcodebuild … -scheme VerdiUITests test` (with `--ui`) |

Each record carries the run id, label, seconds, status, source revision and the detected
environment (Xcode version, OS build, architecture, machine). Timings only compare meaningfully
on the same environment, so the environment travels with the baseline.

## Promote a run

```sh
scripts/test_all.sh --ui
python3 scripts/build_times.py promote --run-id <id>   # id is printed at the end of the run
```

Promotion is explicit, like the golden baselines: tests never overwrite the baseline on their own.
Promoting a run updates the phases that run measured and keeps the rest.

## Inspect

```sh
python3 scripts/build_times.py report [--run-id <id>]   # baseline vs the latest (or named) run
python3 scripts/build_times.py check                     # structural validation (run by verify_all.py)
python3 scripts/build_times.py check --strict --run-id <id>
```

`--strict` fails only when a measured phase exceeds the committed baseline by more than the
baseline's `tolerance` (default 1.5×), which is deliberately generous because shared machines are
noisy.

The committed baseline is `docs/testing/build-times.json`. It is validated structurally by
`scripts/verify_all.py`; a regression is reported by `check --strict`, not by the static gate.
Its `sourceRevision` names the commit that was measured. The current baseline was measured before
the first commit of this repository, so that commit is not in this history; the next `promote`
replaces it.
