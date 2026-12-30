#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
check_dir=$(mktemp -d "${TMPDIR:-/tmp}/XcodeRunnerChecks.XXXXXX")
trap 'rm -rf "$check_dir"' EXIT
sdk_path=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -typecheck -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  -sdk "$sdk_path" -module-cache-path "$check_dir/ModuleCache" XcodeRunner/*.swift CompanionShared/*.swift
# Intel Macs import SSLCipherSuite as UInt32, which the native arm64 check misses.
if [[ "$(uname -m)" == arm64 ]]; then
  xcrun swiftc -typecheck -swift-version 5 -target x86_64-apple-macos14.0 \
    -sdk "$sdk_path" -module-cache-path "$check_dir/ModuleCache" CompanionShared/*.swift
fi
xcrun swiftc -typecheck -swift-version 5 -target arm64-apple-ios17.0 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -module-cache-path "$check_dir/ModuleCache" \
  XcodeRunnerMobile/*.swift CompanionShared/*.swift
xcrun swiftc -parse-as-library -module-cache-path "$check_dir/ModuleCache" \
  XcodeRunner/XcodeArchiveOpener.swift XcodeRunner/GitLineStats.swift XcodeRunner/GitDiff.swift XcodeRunner/GitChanges.swift XcodeRunner/GitRepository.swift XcodeRunner/ProjectIconCache.swift XcodeRunner/AppBuildSettings.swift XcodeRunner/ProjectAppIcon.swift XcodeRunner/ArchivePlan.swift XcodeRunner/TestFlightProgress.swift XcodeRunner/ProjectVersion.swift XcodeRunner/Models.swift XcodeRunner/CommandRunner.swift XcodeRunner/BuildProgress.swift XcodeRunner/BuildDiagnostic.swift XcodeRunner/AppConsoleSession.swift \
  XcodeRunner/ProjectWatcher.swift XcodeRunner/XcodeTools.swift XcodeRunner/ToolJSON.swift XcodeRunner/SchemeRecommendation.swift XcodeRunner/DeviceUnlockGate.swift XcodeRunner/ConsoleTextUpdate.swift XcodeRunner/AppResourceStats.swift \
  CompanionShared/*.swift XcodeRunner/CompanionGit.swift XcodeRunner/CompanionHost.swift XcodeRunner/CompanionRuns.swift XcodeRunnerMobile/ReviewState.swift XcodeRunnerMobile/MobilePairing.swift \
  Scripts/CompanionChecks.swift Scripts/GitWorkflowChecks.swift Scripts/RegressionChecks.swift -o "$check_dir/RegressionChecks"
"$check_dir/RegressionChecks"
plutil -lint XcodeRunner.xcodeproj/project.pbxproj
