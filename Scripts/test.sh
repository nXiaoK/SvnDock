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
    historyPagesAndDetailsStayWithinMainActorBudget
    comparesFiftyThousandLinesWithinBudget
  )
  window_snapshots=(
    composerSnapshotsAndNativeCommitRangeControls
    capturesCommitProgressAndSuccess
    capturesRecoverableOutOfDateCommit
    capturesIncomingAndUpdateResult
    capturesHistoryListWithNativePagination
    capturesHistorySearchAndDirectJump
    capturesRevisionDetailAndPathsTree
    capturesFileHistoryAndBlame
    capturesComparisonBetweenTwoNativeSelections
    capturesReverseMergeConfirmation
  )
  separate_appearances=(
    capturesMissingSectionAndRevertLight
    capturesMissingSectionAndRevertDark
    capturesHoveredRevertAndUndoLight
    capturesHoveredRevertAndUndoDark
    capturesWelcomeAndCheckoutLight
    capturesWelcomeAndCheckoutDark
    capturesLoginLight
    capturesLoginDark
    capturesRecoveryBannersLight
    capturesRecoveryBannersDark
  )
  # These native windows need fresh Swift Testing hosts on macOS 26.
  isolated_pattern="$(IFS="|"; echo "${window_snapshots[*]}|${separate_appearances[*]}|CompareWindowTests|sidebarWithFixtureCounts|historyPagesAndDetailsStayWithinMainActorBudget")"
  swift test --disable-sandbox "$@" --skip "$isolated_pattern"

  verify_report() {
    grep -F "Test $1(" "$2" | grep -qF "passed after"
  }

  run_isolated_test() {
    local test="$1"
    shift
    local output="$TMPDIR/svndock-$test.txt"
    swift test --disable-sandbox "$@" --skip-build --no-parallel --filter "$test" | tee "$output"
    verify_report "$test" "$output"
  }

  echo "Running performance checks in fresh, serial test processes."
  for test in "${benchmarks[@]}"; do
    SVNDOCK_TEST_PERFORMANCE=1 run_isolated_test "$test" "$@"
  done

  output="$TMPDIR/svndock-comparison-snapshots.txt"
  swift test --disable-sandbox "$@" --skip-build --no-parallel \
    --filter "comparisonSnapshotsUseFixtureContent|scrollsAFullTenThousandLineDocumentDrawingOnlyVisibleRows" | tee "$output"
  verify_report comparisonSnapshotsUseFixtureContent "$output"
  verify_report scrollsAFullTenThousandLineDocumentDrawingOnlyVisibleRows "$output"

  for test in "${window_snapshots[@]}"; do
    for appearance in light dark; do
      SVNDOCK_TEST_APPEARANCE="$appearance" run_isolated_test "$test" "$@"
    done
  done
  for test in "${separate_appearances[@]}"; do
    run_isolated_test "$test" "$@"
  done
' svndock-test "$@"
