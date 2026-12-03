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
    SvnKitTests/fullFixtureMeetsBudgetAndInvalidatesOnlyTheEditedFile
    SvnDockFeaturesTests/fullFixturePreservesChangesAndMeetsRefreshBudget
    sidebarWithFixtureCounts
    comparesTwoThousandLinesAndKeepsTheViewportThroughRefreshAndResize
    SvnDockFeaturesTests/commitsExactlyTheDefaultScopeAndPreservesRepositoryLineEndings
    SvnDockFeaturesTests/checksIncomingAndReopensTheBeforeAndAfterComparison
    historyPagesAndDetailsStayWithinMainActorBudget
    opensAndNavigatesLargeMergeWithinMainActorBudget
    hundredThousandChangesStayVirtualizedWithinMainActorBudget
    CompareKitTests/comparesFiftyThousandLinesWithinBudget
    SvnDockFeaturesTests/generatesHundredThousandBadgeItemsWithinBudget
    SvnDockFinderSupportTests/decodesAndIndexesHundredThousandItemsAndLooksUpBadgesWithinBudget
    SvnDockFeaturesTests/actualFSEventsRepublishBadgesWithoutAWindowWithinThreeSeconds
  )
  window_snapshots=(
    composerSnapshotsAndNativeCommitRangeControls
    capturesCommitProgressAndSuccess
    capturesRecoverableOutOfDateCommit
    capturesIncomingAndUpdateResult
    capturesIgnoreAddedConfirmation
    capturesProjectIgnoreRulesEditor
    capturesCheckoutWithDefaultDirectory
    capturesRelocateRepositorySheet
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
    capturesInterfaceThemes
    settingsListTheThemesAndAppearances
    capturesInlineMergeEditor
    capturesFreeMergeEditor
    capturesAndResolvesBinaryConflict
    capturesAndResolvesPropertyConflict
    capturesAndResolvesTreeConflict
    capturesAndResolvesLocalObstruction
    SvnDockFinderSupportTests/capturesSixFinderBadges
    capturesMenuBarPanel
    capturesGeneralSettings
    capturesAvailableSoftwareUpdate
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
    opensTheDefaultCheckoutDirectoryPicker
    savesOnlyTheConfirmedDefaultCheckoutDirectory
    capturesLoginLight
    capturesLoginDark
    capturesRecoveryBannersLight
    capturesRecoveryBannersDark
    keepsTheNativeMergePanesWhenAdvancingToAnotherConflict
  )
  idle_check=SvnDockFinderSupportTests/keepsSharedDirectoryUntouchedForSixtyIdleSeconds
  # These native windows need fresh Swift Testing hosts on macOS 26. The full-fixture switch
  # benchmark also needs isolation because it checks switching before cached status expires.
  suite_only=(CompareWindowTests sidebarWithFixtureCounts historyPagesAndDetailsStayWithinMainActorBudget
              opensAndNavigatesLargeMergeWithinMainActorBudget hundredThousandChangesStayVirtualizedWithinMainActorBudget
              fullFixturePreservesChangesAndMeetsRefreshBudget
              actualFSEventsRepublishBadgesWithoutAWindowWithinThreeSeconds "$idle_check")
  isolated_tests=("${window_snapshots[@]}" "${separate_appearances[@]}" "${suite_only[@]}")
  isolated_pattern="$(IFS="|"; echo "${isolated_tests[*]##*/}")"
  started=$SECONDS
  swift test --disable-sandbox "$@" --skip "$isolated_pattern"
  echo "Build and ordinary tests: $((SECONDS - started)) s"

  # The usual Debug and Release runs already have the needed bundles. Launch the same pinned
  # SwiftPM helper with the selected bundle so each isolated run has a fresh host without
  # reevaluating the package manifest or loading unrelated test targets.
  test_products=""
  test_helper=""
  if (( $# == 0 )) || { (( $# == 2 )) && [[ "$1" == -c || "$1" == --configuration ]]; }; then
    test_products="$(swift build --disable-sandbox "$@" --show-bin-path)"
    test_helper="$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper"
  fi

  verify_report() {
    grep -F "Test $1(" "$2" | grep -qF "passed after"
  }

  run_serial_tests() {
    local selection="$1" target=SvnDockUITests
    shift
    if [[ "$selection" == */* ]]; then
      target="${selection%%/*}"
      selection="${selection#*/}"
    fi
    local binary="$test_products/$target.xctest/Contents/MacOS/$target"
    if [[ -n "$test_products" && -x "$test_helper" && -f "$binary" ]]; then
      local platform="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer"
      # Swift Testing writes its case reports to stderr when invoked through the helper.
      DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks${DYLD_FRAMEWORK_PATH:+:$DYLD_FRAMEWORK_PATH}" \
      DYLD_LIBRARY_PATH="$platform/usr/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
        "$test_helper" --test-bundle-path "$binary" --no-parallel --filter "$selection" "$binary" --testing-library swift-testing 2>&1
    else
      swift test --disable-sandbox "$@" --skip-build --no-parallel --filter "$selection"
    fi
  }

  run_isolated_test() {
    local test="$1" name="${1##*/}" status
    shift
    local label="$name${SVNDOCK_TEST_APPEARANCE:+-$SVNDOCK_TEST_APPEARANCE}"
    local output="$TMPDIR/svndock-$label.txt"
    if run_serial_tests "$test" "$@" | tee "$output"; then
      if verify_report "$name" "$output"; then return 0; fi
      echo "No passing test report for $label." >&2
      return 1
    else
      status=$?
      echo "Test host for $label exited with status $status." >&2
      return "$status"
    fi
  }

  # A pause caused by the code under test repeats in every fresh process. Scheduling noise on a
  # loaded machine does not. A benchmark is retried only when every issue it recorded is a missed
  # duration budget, and it fails once three consecutive processes miss that budget.
  run_benchmark() {
    local test="$1" name="${1##*/}" attempt issues budgets
    local output="$TMPDIR/svndock-$name${SVNDOCK_TEST_APPEARANCE:+-$SVNDOCK_TEST_APPEARANCE}.txt"
    shift
    for attempt in 1 2 3; do
      if SVNDOCK_TEST_PERFORMANCE=1 run_isolated_test "$test" "$@"; then return 0; fi
      issues="$(grep -c "recorded an issue" "$output" || true)"
      budgets="$(grep -Ec "recorded an issue .*Expectation failed: [A-Za-z]+ <= \.(microseconds|milliseconds|seconds)\([0-9]+\)[[:space:]]*$" "$output" || true)"
      if [[ "$issues" -eq 0 || "$issues" -ne "$budgets" ]]; then return 1; fi
      echo "Benchmark $name missed a duration budget in attempt $attempt of 3."
    done
    return 1
  }

  echo "Running performance checks in fresh, serial test processes."
  started=$SECONDS
  for test in "${benchmarks[@]}"; do
    run_benchmark "$test" "$@"
  done
  echo "Isolated performance checks: $((SECONDS - started)) s"

  # The idle check only observes fixture files. It can run while offscreen windows are captured.
  started=$SECONDS
  idle_log="$TMPDIR/svndock-idle-round.txt"
  SVNDOCK_TEST_IDLE=1 run_isolated_test "$idle_check" "$@" > "$idle_log" 2>&1 &
  idle_pid=$!
  trap "wait $idle_pid || true" EXIT

  output="$TMPDIR/svndock-comparison-snapshots.txt"
  run_serial_tests "comparisonSnapshotsUseFixtureContent|scrollsAFullTenThousandLineDocumentDrawingOnlyVisibleRows" "$@" | tee "$output"
  verify_report comparisonSnapshotsUseFixtureContent "$output"
  verify_report scrollsAFullTenThousandLineDocumentDrawingOnlyVisibleRows "$output"

  run_snapshot_pair() {
    local name="${1##*/}"
    local light="$TMPDIR/svndock-$name-light-run.txt" dark="$TMPDIR/svndock-$name-dark-run.txt"
    local result=0
    SVNDOCK_TEST_APPEARANCE=light run_isolated_test "$@" > "$light" 2>&1 &
    local light_pid=$!
    SVNDOCK_TEST_APPEARANCE=dark run_isolated_test "$@" > "$dark" 2>&1 || result=$?
    wait "$light_pid" || result=$?
    cat "$light" "$dark"
    return "$result"
  }

  for test in "${window_snapshots[@]}"; do
    # Hosts that exercise the native merge editors take turns in the WindowServer session.
    if [[ -x "$test_helper" && "$test" != capturesInlineMergeEditor && "$test" != capturesFreeMergeEditor ]]; then
      run_snapshot_pair "$test" "$@"
    else
      for appearance in light dark; do
        SVNDOCK_TEST_APPEARANCE="$appearance" run_isolated_test "$test" "$@"
      done
    fi
  done
  for test in "${separate_appearances[@]}"; do
    run_isolated_test "$test" "$@"
  done
  idle_result=0
  wait "$idle_pid" || idle_result=$?
  trap - EXIT
  cat "$idle_log"
  echo "Offscreen windows and concurrent idle check: $((SECONDS - started)) s"
  exit "$idle_result"
' svndock-test "$@"
