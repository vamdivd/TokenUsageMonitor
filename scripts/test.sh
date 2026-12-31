#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
sandbox="$(mktemp -d "${TMPDIR:-/tmp}/TokenUsageTests.XXXXXX")"
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/home"
swiftc -parse-as-library -swift-version 5 -lsqlite3 \
  Sources/{Models,CodexSpeed,CodexQuota,SessionCache,UsageCollector,UsageExporter,QuotaHistory,QuotaBoardData,QuotaTrend,QuotaProgress,GistSyncService,GitHubRelease,AppUpdater}.swift \
  Tests/{MonitorTests,UpdateTests,ProgressTests,SpeedTests,QuotaBoardTests,CodexQuotaTests}.swift -o "$sandbox/MonitorTests"
cp Resources/pricing.json "$sandbox/pricing.json"
# Like package_dmg.sh, verify the build in a local directory without FinderInfo
# added by cloud providers. The DMG and the installed copy are checked as-is.
if [[ -n "${1:-}" && -d "$1" && ! -L "$1" && "$1" -ef dist/TokenUsageMonitor.app ]]; then
  cp -RX "$1" "$sandbox/TokenUsageMonitor.app"
  shift
  set -- "$sandbox/TokenUsageMonitor.app" "$@"
fi
export CFFIXED_USER_HOME="$sandbox/home" HOME="$sandbox/home" CODEX_HOME="$sandbox/home/custom-codex"
"$sandbox/MonitorTests" "$@"
python3 -B -m unittest discover -s Tests -p 'test_*.py'
