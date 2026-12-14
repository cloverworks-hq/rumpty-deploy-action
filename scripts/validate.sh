#!/usr/bin/env bash
# Validates the action inputs before anything is downloaded or sent.
# The API key is not passed to this step; only whether it is set.
set -euo pipefail

# shellcheck source=scripts/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

validate_inputs || exit 1
printf 'Deploying %d source(s) to %s:%s in workspace %s\n' "${#SOURCES[@]}" "$VM" "$TARGET" "$WS"
