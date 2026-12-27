#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
sandbox="$(mktemp -d "${TMPDIR:-/tmp}/TokenUsageTests.XXXXXX")"
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/home"
swiftc -parse-as-library -swift-version 5 -lsqlite3 \
  Sources/{Models,CodexSpeed,CodexQuota,SessionCache,UsageCollector,QuotaHistory,QuotaBoardData,QuotaTrend,QuotaProgress,GistSyncService,AppUpdater}.swift \
  Tests/{MonitorTests,UpdateTests,ProgressTests,SpeedTests,QuotaBoardTests,CodexQuotaTests}.swift -o "$sandbox/MonitorTests"
cp Resources/pricing.json "$sandbox/pricing.json"
export CFFIXED_USER_HOME="$sandbox/home" HOME="$sandbox/home" CODEX_HOME="$sandbox/home/custom-codex"
"$sandbox/MonitorTests" "$@"
python3 -B -m unittest discover -s Tests -p 'test_*.py'
