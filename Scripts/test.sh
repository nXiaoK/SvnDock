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
    opensAndNavigatesLargeMergeWithinMainActorBudget
    hundredThousandChangesStayVirtualizedWithinMainActorBudget
    comparesFiftyThousandLinesWithinBudget
    generatesHundredThousandBadgeItemsWithinBudget
    decodesAndIndexesHundredThousandItemsAndLooksUpBadgesWithinBudget
    actualFSEventsRepublishBadgesWithoutAWindowWithinThreeSeconds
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
    capturesConflictDescription
    capturesChangesWithoutConflictCopies
    capturesAndResolvesMixedConflict
    capturesAlignedMergeDecisions
    capturesInlineMergeEditor
    capturesFreeMergeEditor
    capturesAndResolvesBinaryConflict
    capturesAndResolvesPropertyConflict
    capturesAndResolvesTreeConflict
    capturesSixFinderBadges
    capturesMenuBarPanel
    capturesGeneralSettings
    capturesFinderSettings
    capturesAdditionalSettingsPages
    capturesFirstRunGuide
    capturesAndCopiesLongBlameLines
    capturesMainModesWithTraditionalScrollers
    capturesMergeWithTraditionalScrollers
    capturesSettingsWithTraditionalScrollers
    capturesKeyboardAndContrastInMainModes
    capturesMergeWithIncreasedContrast
    capturesSettingsWithIncreasedContrast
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
    keepsTheNativeMergePanesWhenAdvancingToAnotherConflict
  )
  runtime_checks=(
    actualFSEventsRepublishBadgesWithoutAWindowWithinThreeSeconds
    keepsSharedDirectoryUntouchedForSixtyIdleSeconds
  )
  # These native windows need fresh Swift Testing hosts on macOS 26.
  isolated_pattern="$(IFS="|"; echo "${window_snapshots[*]}|${separate_appearances[*]}|${runtime_checks[*]}|CompareWindowTests|sidebarWithFixtureCounts|historyPagesAndDetailsStayWithinMainActorBudget|opensAndNavigatesLargeMergeWithinMainActorBudget|hundredThousandChangesStayVirtualizedWithinMainActorBudget")"
  swift test --disable-sandbox "$@" --skip "$isolated_pattern"

  verify_report() {
    grep -F "Test $1(" "$2" | grep -qF "passed after"
  }

  run_isolated_test() {
    local test="$1"
    shift
    local output="$TMPDIR/svndock-$test.txt"
    swift test --disable-sandbox "$@" --skip-build --no-parallel --filter "$test" | tee "$output" \
      && verify_report "$test" "$output"
  }

  # A pause caused by the code under test repeats in every fresh process. Scheduling noise on a
  # loaded machine does not. A benchmark is retried only when every issue it recorded is a missed
  # duration budget, and it fails once three consecutive processes miss that budget.
  run_benchmark() {
    local test="$1" output="$TMPDIR/svndock-$1.txt" attempt issues budgets
    shift
    for attempt in 1 2 3; do
      if SVNDOCK_TEST_PERFORMANCE=1 run_isolated_test "$test" "$@"; then return 0; fi
      issues="$(grep -c "recorded an issue" "$output" || true)"
      budgets="$(grep -Ec "recorded an issue .*Expectation failed: [A-Za-z]+ <= \.(microseconds|milliseconds|seconds)\([0-9]+\)[[:space:]]*$" "$output" || true)"
      if [[ "$issues" -eq 0 || "$issues" -ne "$budgets" ]]; then return 1; fi
      echo "Benchmark $test missed a duration budget in attempt $attempt of 3."
    done
    return 1
  }

  echo "Running performance checks in fresh, serial test processes."
  for test in "${benchmarks[@]}"; do
    run_benchmark "$test" "$@"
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
  for test in "${runtime_checks[@]}"; do
    SVNDOCK_TEST_IDLE=1 run_isolated_test "$test" "$@"
  done
' svndock-test "$@"
