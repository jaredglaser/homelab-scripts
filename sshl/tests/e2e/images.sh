#!/usr/bin/env bash
# Builds the hosts that the end-to-end tests log in to, one per Debian release.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
builds=()
for debian in 11 12 13; do
    docker build -q -t "sshl-test:$debian" --build-arg "DEBIAN=$debian" . &
    builds+=($!)
done
for build in "${builds[@]}"; do wait "$build"; done
