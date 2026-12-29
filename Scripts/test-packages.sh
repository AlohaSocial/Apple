#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

jobs=${ALOHA_TEST_JOBS:-4}
if [[ ! "$jobs" =~ ^[1-8]$ ]]; then
    printf 'ALOHA_TEST_JOBS must be an integer from 1 to 8.\n' >&2
    exit 2
fi

packages=(
    AlohaDesign
    AlohaHTML
    AlohaIntelligence
    AlohaMedia
    AlohaModels
    AlohaNetwork
    AlohaStore
    AlohaUI
)

mkdir -p .build/package-test-logs

printf '%s\n' "${packages[@]}" \
    | xargs -P "$jobs" -I '{}' sh -c \
        '
            set -eu
            package="$1"
            log=".build/package-test-logs/$package.log"
            if swift test --package-path "Packages/$package" >"$log" 2>&1; then
                summary=$(awk "/Test run with [0-9]+ tests/ { last=\$0 } /Executed [0-9]+ tests/ { last=\$0 } END { print last }" "$log")
                if [ -z "$summary" ]; then summary=$(tail -n 1 "$log"); fi
                printf "%-22s %s\\n" "$package" "$summary"
            else
                printf "FAILED: %s\\n" "$package" >&2
                tail -n 60 "$log" >&2
                exit 1
            fi
        ' _ '{}'