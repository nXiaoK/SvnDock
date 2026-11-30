#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/lib/rebuild-environment.sh

svndock_locate_xcode
export SVNDOCK_TESTING=1
unset SVNDOCK_TEST_PERFORMANCE
svndock_isolated /bin/bash -euo pipefail -c '
  source Scripts/lib/rebuild-environment.sh
  svndock_verify_xcode

  # Targeted invocations keep the SwiftPM selection and build options intact.
  if [[ "${1:-}" == --performance ]]; then
    shift
    export SVNDOCK_TEST_PERFORMANCE=1
    exec swift test --disable-sandbox "$@" --no-parallel
  fi
  for argument in "$@"; do
    case "$argument" in
      --filter|--filter=*|--skip|--skip=*|--help|-h|--version|list|last|--list-tests)
        exec swift test --disable-sandbox "$@"
        ;;
    esac
  done

  benchmarks=(
    fullFixtureMeetsBudgetAndInvalidatesOnlyTheEditedFile
    fullFixturePreservesChangesAndMeetsRefreshBudget
    sidebarWithFixtureCounts
    comparesTwoThousandLinesAndKeepsTheViewportThroughRefreshAndResize
    commitsExactlyTheDefaultScopeAndPreservesRepositoryLineEndings
    checksIncomingAndReopensTheBeforeAndAfterComparison
    comparesFiftyThousandLinesWithinBudget
  )
  window_snapshots=(
    composerSnapshotsAndNativeCommitRangeControls
    capturesCommitProgressAndSuccess
    capturesRecoverableOutOfDateCommit
    capturesIncomingAndUpdateResult
  )
  # These native windows need fresh Swift Testing hosts on macOS 26.
  isolated_pattern="$(IFS="|"; echo "${window_snapshots[*]}|CompareWindowTests|sidebarWithFixtureCounts")"
  swift test --disable-sandbox "$@" --skip "$isolated_pattern"

  echo "Running performance checks in fresh, serial test processes."
  for test in "${benchmarks[@]}"; do
    SVNDOCK_TEST_PERFORMANCE=1 swift test --disable-sandbox "$@" --skip-build --no-parallel --filter "$test"
  done

  swift test --disable-sandbox "$@" --skip-build --no-parallel \
    --filter "comparisonSnapshotsUseFixtureContent|scrollsAFullTenThousandLineDocumentDrawingOnlyVisibleRows"
  for test in "${window_snapshots[@]}"; do
    output="$TMPDIR/svndock-$test.txt"
    swift test --disable-sandbox "$@" --skip-build --no-parallel --filter "$test" | tee "$output"
    grep -F "Test $test" "$output" | grep -qF "with 2 test cases passed"
  done
' svndock-test "$@"
