#!/usr/bin/env bash
# Fast golden-capture loop for the `testGolden*` UI groups.
#
#   scripts/golden_ui.sh build
#   scripts/golden_ui.sh run    [--group NAME]... [--out DIR] [--promote] [--no-build]
#   scripts/golden_ui.sh verify [--group NAME]... [--out DIR] [--no-build]
#
# `run` and `verify` first run `build-for-testing` (incremental), so they never test a stale
# binary. `--no-build` skips that step and reuses the last build; only use it when no source
# changed since `build`. Both then use `test-without-building`. `--group` selects a
# single group with -only-testing so one group can be re-captured in seconds:
#   browsing, review, actions, appearance, narrow, onboarding, settings, settings-search (default: all)
# `verify` runs the selected groups twice and checks both A/B reproducibility
# and agreement with the committed baselines (scoped to what the run collected).
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

project="Verdi/Verdi.xcodeproj"
scheme="VerdiUITests"
test_bundle="VerdiUITests/VerdiUITests"

# Signed builds must not live under the repo: ~/Documents is iCloud-synced here and the file
# provider re-adds FinderInfo xattrs, which codesign rejects ("resource fork, Finder information,
# or similar detritus not allowed"). Use Xcode's default DerivedData unless GOLDEN_DERIVED_DATA
# points somewhere outside the synced tree.
derived_data_args=()
if [[ -n "${GOLDEN_DERIVED_DATA:-}" ]]; then
  derived_data_args=(-derivedDataPath "$GOLDEN_DERIVED_DATA")
fi

signing_flags=(CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)

method_for() {
  case "$1" in
    browsing)   echo "testGoldenBrowsing" ;;
    review)     echo "testGoldenReview" ;;
    actions)    echo "testGoldenActions" ;;
    appearance) echo "testGoldenAppearance" ;;
    narrow)     echo "testGoldenNarrow" ;;
    onboarding) echo "testGoldenOnboarding" ;;
    settings)   echo "testGoldenSettings" ;;
    settings-search) echo "testGoldenSettingsSearch" ;;
    *) echo "unknown group: $1 (want browsing|review|actions|appearance|narrow|onboarding|settings|settings-search)" >&2; return 1 ;;
  esac
}

all_groups=(browsing review actions appearance narrow onboarding settings settings-search)

cmd="${1:-}"
shift || true
groups=()
out=""
promote=0
no_build=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --group) groups+=("$2"); shift 2 ;;
    --out) out="$2"; shift 2 ;;
    --promote) promote=1; shift ;;
    --no-build) no_build=1; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
if [[ ${#groups[@]} -eq 0 ]]; then
  groups=("${all_groups[@]}")
fi

only_testing=()
for group in "${groups[@]}"; do
  only_testing+=("-only-testing:${test_bundle}/$(method_for "$group")")
done

xcodebuild_common=(-quiet -project "$project" -scheme "$scheme" -destination 'platform=macOS'
  -parallel-testing-enabled NO
  "${derived_data_args[@]+"${derived_data_args[@]}"}" "${signing_flags[@]}")

build() {
  echo "== Build for testing =="
  xcodebuild "${xcodebuild_common[@]}" build-for-testing
}

run_groups() { # $1 = result bundle path
  local result="$1"
  rm -rf "$result"
  xcodebuild "${xcodebuild_common[@]}" -resultBundlePath "$result" "${only_testing[@]}" test-without-building
}

ensure_built() {
  if [[ $no_build -eq 0 ]]; then
    build
    return
  fi
  local products="${GOLDEN_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData}"
  if ! compgen -G "$products/Verdi-*/Build/Products/Debug/VerdiUITests-Runner.app" >/dev/null \
     && ! compgen -G "$products/Build/Products/Debug/VerdiUITests-Runner.app" >/dev/null; then
    echo "(no prior UI-test build found; building first)"
    build
  fi
}

timestamp() { date -u +%Y%m%dT%H%M%SZ; }

case "$cmd" in
  build)
    build
    ;;
  run)
    ensure_built
    out="${out:-artifacts/golden/run-$(timestamp)}"
    run_groups "$out.xcresult"
    promote_args=(--xcresult "$out.xcresult" --out "$out")
    if [[ $promote -eq 1 ]]; then
      promote_args+=(--promote)
    fi
    python3 scripts/promote_ui_golden.py "${promote_args[@]}"
    ;;
  verify)
    ensure_built
    out="${out:-artifacts/golden/verify-$(timestamp)}"
    echo "== Capture A =="
    run_groups "$out/a.xcresult"
    python3 scripts/promote_ui_golden.py --xcresult "$out/a.xcresult" --out "$out/a" >/dev/null
    echo "== Capture B =="
    run_groups "$out/b.xcresult"
    python3 scripts/promote_ui_golden.py --xcresult "$out/b.xcresult" --out "$out/b" >/dev/null
    echo "== Compare A/B =="
    python3 scripts/verify_golden_repeats.py --a "$out/a" --b "$out/b" --difference "$out/diffs"
    # A/B agreement only proves the two runs match each other; this proves they match the
    # committed standard. (review-diff drifted 3.15% from its baseline after a focus-stealing
    # capture step was inserted, and per-group A/B verify could not see it.) Scoped to the
    # cases this run collected, so a not-yet-promoted new case does not fail here.
    echo "== Compare vs committed =="
    scope=()
    while IFS= read -r stem; do scope+=(--case "$stem"); done \
      < <(cd "$out/a" && ls *.png 2>/dev/null | sed 's/\.png$//')
    if (( ${#scope[@]} > 0 )); then
      python3 scripts/check_golden_vs_committed.py --captured "$out/a" \
        --difference "$out/vs-committed" "${scope[@]}"
    fi
    ;;
  *)
    sed -n '2,14p' "${BASH_SOURCE[0]}"
    exit 1
    ;;
esac
