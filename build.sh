#!/bin/zsh
set -eu
umask 077
cd "$0:A:h"
dest=${1:-.build}
mkdir -p "$dest"
dest=${dest:A}
[[ -O "$dest" && "$dest" != "$PWD" ]]
mode=${2:-validation}
case "$mode" in
  validation|test|core)
    name="Touken Validation"
    identifier="local.interaction.tokenpreview.validation"
    channel="Validation" ;;
  rc)
    [[ ! -e REHEARSAL.txt ]] || { echo "演练版不能生成候选应用"; exit 1; }
    name="Touken"
    identifier="local.interaction.tokenpreview.live"
    channel="Stable" ;;
  *) echo "用法  ./build.sh .build [validation|test|rc]";exit 2 ;;
esac
if [[ -n "${TOUKEN_DEVELOPER_ID:-}" ]]; then
  [[ "$mode" == rc && -z "${TOUKEN_UPDATE_CONFIG:-}${TOUKEN_SPARKLE_ZIP:-}" && "$TOUKEN_DEVELOPER_ID" =~ '^[[:xdigit:]]{40}$' ]] || {
    echo "Developer ID 仅适用于无更新配置的 RC，请提供完整证书指纹" >&2
    exit 2
  }
fi
app="$dest/$name.app"
if [[ "$mode" == rc && ( -e "$app" || -L "$app" ) ]]; then
  echo "目标目录已有候选应用，请选择新的构建目录"
  exit 1
fi
native="$PWD/Core"
z=${ZSTD_PREFIX:-/opt/homebrew/opt/zstd}
[[ -f "$z/lib/libzstd.a" && -f "$z/include/zstd.h" && -f "$z/LICENSE" ]] || { echo "请设置 ZSTD_PREFIX，需静态库、头文件和许可";exit 1; }
common=(-swift-version 5 -parse-as-library -target arm64-apple-macosx26.0 -module-cache-path "$dest/cache" -I "$native/Sources/CZstd" -Xcc "-I$z/include")
appFiles=(Sources/AccountControls.swift Sources/Accounts.swift Sources/AlertSettings.swift Sources/AlertTransport.swift Sources/ActivityTools.swift Sources/App.swift Sources/AppLanguage.swift Sources/AppearancePreferences.swift Sources/CacheMix.swift Sources/Chart.swift Sources/ComparePeriods.swift Sources/ComparePeriodsView.swift Sources/ClaudeStatus.swift Sources/ClaudeSetup.swift Sources/GitInspection.swift Sources/GitSheet.swift Sources/ClaudeProtection.swift Sources/CodexOnline.swift Sources/Connection.swift Sources/Content.swift Sources/CopilotOnline.swift Sources/Data.swift Sources/DataPreferences.swift Sources/CyclePaymentSheet.swift Sources/BillingReview.swift Sources/FloatingReadings.swift Sources/FloatingQuota.swift Sources/EditorExport.swift Sources/PairAccess.swift Sources/PairEnrollment.swift Sources/PairHub.swift Sources/PairTransfer.swift Sources/PairTransferView.swift Sources/TeamClient.swift Sources/TeamSchedule.swift Sources/TeamView.swift Sources/PairView.swift Sources/Export.swift Sources/GoogleQuota.swift Sources/GrokOnline.swift Sources/GuidedSignIn.swift Sources/History.swift Sources/HistoryBackup163.swift Sources/LocalPricing.swift Sources/PriceSettings.swift Sources/PriceUpdates.swift Sources/CostSummary.swift Sources/LocalRules.swift Sources/LoginFlow.swift Sources/MenuController.swift Sources/MenuData.swift Sources/MenuInsights.swift Sources/MenuPreferences.swift Sources/MenuSettings.swift Sources/Monitor.swift Sources/OnlineTypes.swift Sources/Panel.swift Sources/PhoneConnections.swift Sources/PhoneConnectionView.swift Sources/QuotaAlerts.swift Sources/PeriodComparison.swift Sources/PlotSeries.swift Sources/Plots.swift Sources/PreferenceStyle.swift Sources/ProviderAccess.swift Sources/ProviderControls.swift Sources/ProviderQuery.swift Sources/Query.swift Sources/QuotaRows.swift Sources/QuotaScenario.swift Sources/RankAnalysis.swift Sources/RankCards.swift Sources/RankData.swift Sources/RankDonut.swift Sources/RankSummary.swift Sources/RateManagement.swift Sources/Refresh.swift Sources/Scope.swift Sources/SessionAnalysis.swift Sources/SessionContext.swift Sources/ExtensionReview.swift Sources/ExtensionSheet.swift Sources/InstructionReview.swift Sources/InstructionSheet.swift Sources/CohortAnalysis.swift Sources/CohortView.swift Sources/ModelAdvice.swift Sources/ModelAdviceView.swift Sources/ModelDefault.swift Sources/ModelReview.swift Sources/Retention.swift Sources/SessionTurns.swift Sources/Settings.swift Sources/SoftwareUpdates.swift Sources/SpendMonitor.swift Sources/Spending.swift Sources/SpendingView.swift Sources/SubscriptionReview.swift Sources/Subscriptions164.swift Sources/ToolDiscovery.swift Sources/UsageInsights.swift Sources/DetectionEngine.swift Sources/DetectionFeedback.swift Sources/DetectionLibrary.swift Sources/DetectionPage.swift Sources/DetectionResult.swift Sources/DetectionSession.swift Sources/DetectionWorkspace.swift Sources/AttributionChart.swift Sources/DatePanel.swift Sources/ImpactData.swift Sources/ImpactPanel.swift Sources/SessionTimeline.swift Sources/UsageAttribution.swift)
sources=(Core/Sources/UsageCore/Activity.swift Core/Sources/UsageCore/AntigravityGeneration.swift Core/Sources/UsageCore/Backup.swift Core/Sources/UsageCore/BudgetPreferences.swift Core/Sources/UsageCore/CLIQuotaReport.swift Core/Sources/UsageCore/ChangePreview.swift Core/Sources/UsageCore/ClaudeStatusLine.swift Core/Sources/UsageCore/CodexArchive.swift Core/Sources/UsageCore/CodexArchiveEvidence.swift Core/Sources/UsageCore/CodexQuotaConnection.swift Core/Sources/UsageCore/CollectionPolicy.swift Core/Sources/UsageCore/Comparison.swift Core/Sources/UsageCore/Contract.swift Core/Sources/UsageCore/CursorSnapshot.swift Core/Sources/UsageCore/CursorWorkspaces.swift Core/Sources/UsageCore/EstimateRevision.swift Core/Sources/UsageCore/FolderScanner.swift Core/Sources/UsageCore/FolderScannerIO.swift Core/Sources/UsageCore/GrokBuildLog.swift Core/Sources/UsageCore/GrokBuildScanner.swift Core/Sources/UsageCore/HistoryIndex.swift Core/Sources/UsageCore/ImportAntigravity.swift Core/Sources/UsageCore/ImportBatch.swift Core/Sources/UsageCore/ImportCline.swift Core/Sources/UsageCore/ImportCodex.swift Core/Sources/UsageCore/ImportConversations.swift Core/Sources/UsageCore/ImportCursor.swift Core/Sources/UsageCore/ImportDatabase.swift Core/Sources/UsageCore/ImportOpenCode.swift Core/Sources/UsageCore/ImportPi.swift Core/Sources/UsageCore/ImportTurns.swift Core/Sources/UsageCore/Importer.swift Core/Sources/UsageCore/IntakeBreakdown.swift Core/Sources/UsageCore/IntakeTiming.swift Core/Sources/UsageCore/Ledger.swift Core/Sources/UsageCore/LiveDatabaseScanner.swift Core/Sources/UsageCore/LocalModel.swift Core/Sources/UsageCore/LocalVault.swift Core/Sources/UsageCore/ManualSubscription.swift Core/Sources/UsageCore/MenuBarLayout.swift Core/Sources/UsageCore/ModelBreakdown.swift Core/Sources/UsageCore/ModelEvidence.swift Core/Sources/UsageCore/ModelEvidenceFile.swift Core/Sources/UsageCore/ModelPeriod.swift Core/Sources/UsageCore/MonthlyBudget.swift Core/Sources/UsageCore/OpenRouterActivity.swift Core/Sources/UsageCore/OpenRouterClient.swift Core/Sources/UsageCore/OpenRouterReference.swift Core/Sources/UsageCore/OwnershipReport.swift Core/Sources/UsageCore/PanelLayout.swift Core/Sources/UsageCore/PanelScope.swift Core/Sources/UsageCore/PanelShortcut.swift Core/Sources/UsageCore/PayerReview.swift Core/Sources/UsageCore/PeriodComparison.swift Core/Sources/UsageCore/PeriodTrend.swift Core/Sources/UsageCore/PlanEstimate.swift Core/Sources/UsageCore/ProjectGroups.swift Core/Sources/UsageCore/ProjectSearch.swift Core/Sources/UsageCore/QuotaAlerts.swift Core/Sources/UsageCore/QuotaExchange.swift Core/Sources/UsageCore/QuotaMonitor.swift Core/Sources/UsageCore/QuotaPace.swift Core/Sources/UsageCore/RateComparison.swift Core/Sources/UsageCore/RateReport.swift Core/Sources/UsageCore/RateSheet.swift Core/Sources/UsageCore/SavedEstimate.swift Core/Sources/UsageCore/SelectedFile.swift Core/Sources/UsageCore/SourceChange.swift Core/Sources/UsageCore/StatementArchive.swift Core/Sources/UsageCore/StatementBatch.swift Core/Sources/UsageCore/StatementCSV.swift Core/Sources/UsageCore/StatementJSON.swift Core/Sources/UsageCore/StatementMonth.swift Core/Sources/UsageCore/SubscriptionSplit.swift Core/Sources/UsageCore/TaskSearch.swift Core/Sources/UsageCore/ThreadReconciliation.swift Core/Sources/UsageCore/TokenNotation.swift Core/Sources/UsageCore/TurnOutput.swift Core/Sources/UsageCore/UpgradeSafety.swift Core/Sources/UsageCore/UsageFindings.swift Core/Sources/UsageCore/UsageOwner.swift Core/Sources/UsageCore/UsagePeriods.swift Core/Sources/UsageCore/UsagePurpose.swift Core/Sources/UsageCore/WeekReport.swift Bridge/DisplayNames.swift Bridge/TurnCapture.swift Bridge/ClineCLI.swift)
hash=$( { sed -n '1,/^if .* == core /p' "$0"; shasum -a 256 Bridge/AppendGrowth.py Bridge/Guardian.py Bridge/Spawn.py Bridge/ClineCLI.py Bridge/LedgerDelta.py Bridge/Metadata.py Bridge/Guardian.swift Bridge/Index.swift "${sources[@]}"; } | shasum -a 256)
if [[ ! -f "$dest/engine.sha" || "$(cat "$dest/engine.sha")" != "$hash" || ! -f "$dest/libUsageCore.a" ]]; then
  engine=$(mktemp -d "$dest/engine.XXXXXXXX")
  cp "${sources[@]}" "$engine/"
  python3 -IB Bridge/AppendGrowth.py "$engine"
  [[ $(grep -c '^        row.responseLabel = responseLabel$' "$engine/Importer.swift") == 1 ]]
  sed -i '' '/^        row.responseLabel = responseLabel$/i\
        DisplayNames.active?.note(project, row.project)
' "$engine/Importer.swift"
  cat "$engine/CodexArchiveEvidence.swift" >> "$engine/FolderScanner.swift"
  : > "$engine/CodexArchiveEvidence.swift"
  cat Bridge/Index.swift >> "$engine/FolderScanner.swift"
  python3 -IB Bridge/Guardian.py "$engine"
  python3 -IB Bridge/Spawn.py "$engine"
  python3 -IB Bridge/ClineCLI.py "$engine"
  python3 -IB Bridge/LedgerDelta.py "$engine"
  python3 -IB Bridge/Metadata.py "$engine"
  swiftc -j 3 -O "${common[@]}" -module-name UsageCore -emit-module -emit-module-path "$dest/UsageCore.swiftmodule" -emit-library -static "$engine"/*.swift -o "$dest/libUsageCore.a"
  echo "$hash" > "$dest/engine.sha"
fi

if [[ "${2:-}" == core ]]; then exit 0; fi
links=(-I "$dest" -L "$dest" -lUsageCore "$z/lib/libzstd.a")
if [[ "$mode" == test ]]; then
  export TOUKEN_LANGUAGE=${TOUKEN_LANGUAGE:-zh-Hans}
  mkdir -p "$dest/screens" "$dest/tmp"
  export TMPDIR="$dest/tmp"
  cp -R PricingAssets DetectionAssets "$dest/"
  zsh Tools/install-marks.sh "$dest/marks"
  tests=(Language168 AnalysisOrder Attribution52 DatePanel55 RollingCompare57 SoftwareUpdates168 Consent159 Navigation159 Scan159 Comparison147 Copilot156 Discovery152 ConnectionRC2 UXRC2 EngineRC2 CoverageRC2 CheckpointsRC3 ArchiveRC3 Account161 Analytics162 Interval163 Backup163 DataRules163 AlertJourney MacAlertRules PhoneConnectionsTests AlertTransportTests Menu164 Subscription164 Pricing168 Cohort168 CohortUI168 ModelAdvice168 ModelAdviceUI168 ModelDefault168 ModelReview168 Retention168 ClineCLI168 GitReview168 PaymentCycle168 BillingReview168 FloatingReadings168 FloatingQuota168 MenuInsights168 MenuBar168 EditorExport168 PairView168 PairAccess168 PairTransferView168 PairJourney168 TeamView168 TeamJourney168 SessionContext168 SessionContextUI168 ExtensionReview168 ExtensionReviewUI168 InstructionReview168 InstructionReviewUI168 SubscriptionReview168 Spending168 Rules168 Period168 TurnCapture168 Turns168 ProviderQuery168 ProviderAccess168 ClaudeSetup168 Protection168 Journey168 RoleDelta LedgerDelta MetadataDelta DetectionJourney)
  swiftc -j 3 -Onone -whole-module-optimization "${common[@]}" -DCANDIDATE_TEST -enable-testing -I "$dest" -module-name PreviewLib -emit-module -emit-module-path "$dest/PreviewLib.swiftmodule" -emit-library -static "${appFiles[@]}" Tests/Sample.swift -o "$dest/libPreviewLib.a"
  set -o pipefail
  # Only the current executable is needed, including its child invocations.
  # Keep it next to the resources. Never overwrite a caller's existing files.
  cacheRoot="$HOME/Library/Caches"
  [[ -d "$cacheRoot" && ! -L "$cacheRoot" && -O "$cacheRoot" ]] || { echo "测试缓存目录不可用"; exit 2; }
  fixtures=$(mktemp -d "$cacheRoot/TokenPreview-tests.XXXXXXXX")
  export TOUKEN_TEST_INSTALL_ROOT="${fixtures:A}"
  runner=""
  function cleanup_touken_tests() {
    if [[ -n "$runner" && -f "$runner" && ! -L "$runner" && -O "$runner" ]]; then unlink "$runner"; fi
    if [[ -d "$fixtures" && ! -L "$fixtures" && -O "$fixtures" ]]; then /bin/rm -r -- "$fixtures"; fi
  }
  trap cleanup_touken_tests EXIT
  for t in "${tests[@]}"; do
    echo "运行 $t"
    if [[ "${TOUKEN_KEEP_TEST_BINARIES:-0}" == 1 ]]; then
      program="$dest/$t"
      [[ ! -e "$program" && ! -L "$program" ]] || { echo "已存在 $program"; exit 2; }
    else
      runner=$(mktemp "$dest/$t.XXXXXXXX")
      program="$runner"
    fi
    { echo "@testable import PreviewLib"; cat "Tests/$t.swift"; } |
      swiftc -Onone "${common[@]}" -DCANDIDATE_TEST -lPreviewLib "${links[@]}" -module-name "$t" - -o "$program"
    # Grok fixtures resolve auth.json next to their own .grok/bin directory.
    TZ=Asia/Singapore /usr/bin/env -u GROK_HOME "$program" "$dest/screens"
    if [[ "$t" = Language168 ]]; then
      other=en; [[ "$TOUKEN_LANGUAGE" != en ]] || other=zh-Hans
      TOUKEN_LANGUAGE=$other TZ=Asia/Singapore /usr/bin/env -u GROK_HOME "$program" "$dest/screens"
    fi
    if [[ -n "$runner" ]]; then unlink "$runner"; runner=""; fi
  done
  echo "通过 ${#tests[@]} 组测试"
  exit 0
fi
flags=(-O -whole-module-optimization "${common[@]}" "${links[@]}")
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
zsh Tools/install-marks.sh "$app/Contents/Resources/marks"
cp "$native/Sample/CodeBurn-Notices.txt" "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/PricingAssets"
cp PricingAssets/{Standard.json,LiteLLM-LICENSE.txt} "$app/Contents/Resources/PricingAssets/"
mkdir -p "$app/Contents/Resources/DetectionAssets"
cp DetectionAssets/{Dubias-LICENSE.txt,Ready.wav,Templates.json,bank.json,example-reports.json,examples.json,rerank.b64,scoring.js} "$app/Contents/Resources/DetectionAssets/"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp BRAND.md "$app/Contents/Resources/"
# Use the reviewed web vector for the Mac icon too. Render each representation
# at its native pixel size, including the small Finder and notification sizes.
iconwork=$(mktemp -d "$dest/icon.XXXXXXXX")
icons="$iconwork/Touken.iconset"
mkdir "$icons"
for pt in 16 32 128 256 512; do
  for factor in 1 2; do
    suffix=""
    if [[ $factor == 2 ]]; then suffix="@2x"; fi
    px=$((pt * factor))
    /usr/bin/sips -s format png -z "$px" "$px" Assets/icon.svg --out "$icons/icon_${pt}x${pt}${suffix}.png" >/dev/null
  done
done
/usr/bin/iconutil -c icns "$icons" -o "$app/Contents/Resources/Touken.icns"
rm -r "$iconwork"
mkdir -p "$app/Contents/Resources/claude"
cp Helpers/claude/{collector,index,lock,native}.mjs "$app/Contents/Resources/claude/"
mkdir -p "$app/Contents/Resources/protect"
cp Helpers/protect/{index,runner,native}.mjs "$app/Contents/Resources/protect/"
mkdir -p "$app/Contents/Resources/defaults"
cp Helpers/defaults/{index,settings,native,retention-native}.mjs "$app/Contents/Resources/defaults/"
mkdir -p "$app/Contents/Resources"/{git,readers,insights}
cp Helpers/git/{native,index,repository,evidence}.mjs "$app/Contents/Resources/git/"
cp Helpers/readers/{core,logs,index,databases,antigravity}.mjs "$app/Contents/Resources/readers/"
cp Helpers/insights/{capture,index}.mjs "$app/Contents/Resources/insights/"
mkdir -p "$app/Contents/Resources/peers"
cp Helpers/peers/{ledger,native,presentation,summary,enroll,index,transfer}.mjs "$app/Contents/Resources/peers/"
mkdir -p "$app/Contents/Resources/team"
cp Helpers/team/{native,index,state,wire,oidc}.mjs "$app/Contents/Resources/team/"
cp Helpers/language.mjs Helpers/report.mjs "$app/Contents/Resources/"
cp "$z/LICENSE" "$app/Contents/Resources/zstd-LICENSE.txt"
cat > "$app/Contents/Info.plist" <<END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>CFBundleExecutable</key><string>TokenPreview</string>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundleIconFile</key><string>Touken.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.2</string>
<key>CFBundleVersion</key><string>168.0.86</string>
<key>TokenPreviewChannel</key><string>$channel</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSLocalNetworkUsageDescription</key><string>Touken connects to your paired Mac to sync usage summaries when you choose to sync.</string>
</dict>
</plist>
END
mkdir -p "$app/Contents/Resources"/{en,zh-Hans}.lproj
echo '"NSLocalNetworkUsageDescription" = "Touken connects to your paired Mac to sync usage summaries when you choose to sync.";' > "$app/Contents/Resources/en.lproj/InfoPlist.strings"
echo '"NSLocalNetworkUsageDescription" = "当你选择同步时，Touken 会通过本地网络与已配对的 Mac 交换用量汇总。";' > "$app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
if [[ -n "${TOUKEN_UPDATE_CONFIG:-}" || -n "${TOUKEN_SPARKLE_ZIP:-}" ]]; then
  # Hardened runtime rejects ad-hoc frameworks even when codesign --verify passes.
  if [[ -z "${TOUKEN_UPDATE_CONFIG:-}" || -z "${TOUKEN_SPARKLE_ZIP:-}" || "$identifier" != local.interaction.tokenpreview.live ]]; then
    echo "内置更新需要同时提供 Sparkle ZIP 和正式签名配置，且不能使用验证版标识" >&2; exit 1
  fi
  python3 -IB Release168/sparkle.py validate "$TOUKEN_UPDATE_CONFIG"
  sdk=$(mktemp -d "$dest/sparkle.XXXXXXXX")
  python3 -IB Release168/sparkle.py prepare "$TOUKEN_SPARKLE_ZIP" "$sdk/sdk"
  flags+=(-DTOUKEN_SPARKLE -F "$sdk/sdk/Sparkle.xcframework/macos-arm64_x86_64" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
fi
swiftc "${flags[@]}" "${appFiles[@]}" -o "$app/Contents/MacOS/TokenPreview"
# Normalize only the staged application. Keep private histories and receipts private.
find "$app" -type d -exec chmod 755 {} +
find "$app/Contents/Resources" -type f -exec chmod 644 {} +
chmod 644 "$app/Contents/Info.plist"
chmod 755 "$app/Contents/MacOS/TokenPreview"
if [[ -n "${TOUKEN_SPARKLE_ZIP:-}" ]]; then
  python3 -IB Release168/sparkle.py embed "$sdk/sdk" "$app" "${TOUKEN_UPDATE_CONFIG:-}"
  rm -r "$sdk"
else
  if [[ -n "${TOUKEN_DEVELOPER_ID:-}" ]]; then
    codesign -f -s "$TOUKEN_DEVELOPER_ID" --options runtime --timestamp "$app"
    codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
  else
    codesign -f -s - --options runtime --timestamp=none "$app"
  fi
fi
codesign --verify --strict "$app"
[[ "$("$app/Contents/MacOS/TokenPreview" --verify-launch)" == "Touken launch verified" ]]

[[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") == "$identifier" ]]
if [[ -n "${TOUKEN_UPDATE_CONFIG:-}" ]]; then
  track=$(plutil -extract Track raw "$TOUKEN_UPDATE_CONFIG")
  [[ "$mode" == rc && $(plutil -extract ToukenUpdateTrack raw "$app/Contents/Info.plist") == "$track" ]]
  case "$track" in
    stable) channel="Stable" ;;
    beta) channel="Beta" ;;
    *) exit 1 ;;
  esac
fi
[[ $(plutil -extract TokenPreviewChannel raw "$app/Contents/Info.plist") == "$channel" ]]
echo "$app"
