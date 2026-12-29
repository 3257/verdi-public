#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

# One id per run so the ledger rows can be promoted into a build-time baseline.
export BUILD_TIMES_RUN_ID="${BUILD_TIMES_RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)}"

file_provider_workspace=0
if xattr -p com.apple.file-provider-domain-id "$repo_root/.." >/dev/null 2>&1; then
  file_provider_workspace=1
fi

echo "== Architecture boundaries =="
python3 scripts/build_times.py run --label architecture -- \
  python3 scripts/check_architecture.py

echo "== Feature-flow coverage =="
python3 scripts/build_times.py run --label feature-flows -- \
  python3 scripts/feature_flows.py --check

echo "== Script tests =="
python3 scripts/build_times.py run --label script-tests -- \
  python3 -B -m unittest discover -s scripts/tests -q

echo "== macOS unit tests =="
unit_derived_data_args="-derivedDataPath Verdi/.derivedData"
if [[ "$file_provider_workspace" -eq 1 ]]; then
  echo "== Using Xcode default DerivedData for tests in File Provider workspace =="
  unit_derived_data_args=""
fi
python3 scripts/build_times.py run --label unit-tests -- \
  xcodebuild -quiet \
    -project Verdi/Verdi.xcodeproj \
    -scheme Verdi \
    -destination 'platform=macOS' \
    $unit_derived_data_args \
    CODE_SIGNING_ALLOWED=NO \
    test

if [[ "${1:-}" == "--ui" ]]; then
  echo "== Isolated fixture UI smoke tests =="
  ui_run="artifacts/ui-tests/$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$ui_run"
  # Parallel UI testing launches several fixture instances that fight to activate; macOS then
  # reports "Failed to activate application (current state: Running Background)" for every test.
  # One runner at a time, and clear any fixture left by an earlier run.
  pkill -f "VerdiFixture.app/Contents/MacOS/VerdiFixture" 2>/dev/null || true
  ui_derived_data_args="-derivedDataPath Verdi/.derivedData"
  # Xcode cannot sign bundles inside an iCloud Drive/File Provider domain: the provider adds
  # FinderInfo xattrs while Xcode copies the app. Keep the normal workspace path unless the
  # repository is in such a domain, then use Xcode's stable per-project default DerivedData.
  if [[ "$file_provider_workspace" -eq 1 ]]; then
    echo "== Using Xcode default DerivedData for signed UI tests in File Provider workspace =="
    ui_derived_data_args=""
  fi
  set +e
  python3 scripts/build_times.py run --label ui-tests -- \
    xcodebuild -quiet \
      -project Verdi/Verdi.xcodeproj \
      -scheme VerdiUITests \
      -destination 'platform=macOS' \
      $ui_derived_data_args \
      -parallel-testing-enabled NO \
      -resultBundlePath "$ui_run/VerdiUITests.xcresult" \
      CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM='' \
      test
  ui_status=$?
  set -e
  python3 scripts/ui-tour/export-gallery.py "$ui_run/VerdiUITests.xcresult" \
    --output-dir "$ui_run/gallery"
  if [[ "$ui_status" -ne 0 ]]; then
    exit "$ui_status"
  fi
fi

echo "== Build times (run $BUILD_TIMES_RUN_ID) =="
python3 scripts/build_times.py report --run-id "$BUILD_TIMES_RUN_ID" || true

echo "All requested tests passed."
