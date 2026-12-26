#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/build_common.sh"
build_architecture "$(uname -m)" "$BINARY"
sign_bundle
install_if_requested
