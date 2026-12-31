#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
d="$(mktemp -d "${TMPDIR:-/tmp}/TokenUsageBench.XXXXXX")"
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/home"
swiftc -O -parse-as-library -swift-version 5 -lsqlite3 \
    Sources/{Models,CodexSpeed,CodexQuota,SessionCache,UsageCollector,UsageExporter,QuotaHistory,QuotaBoardData,QuotaTrend,QuotaProgress,GistSyncService,GitHubRelease,AppUpdater}.swift \
    Tests/ScanBenchmark.swift -o "$d/ScanBenchmark"
cp Resources/pricing.json "$d/pricing.json"
HOME="$d/home" CFFIXED_USER_HOME="$d/home" CODEX_HOME="$d/home/.codex" "$d/ScanBenchmark"
