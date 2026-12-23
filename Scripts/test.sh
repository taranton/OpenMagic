#!/bin/zsh
# Runs every automated test. No model, no internet and none of your own files are needed.
set -euo pipefail
cd "${0:A:h}/.."
swift build --build-tests
swift test --skip-build "$@"
