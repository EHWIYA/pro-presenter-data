#!/bin/sh
# Run the macOS media hub sync implementation.
exec "$(dirname "$0")/mac/sync.sh" "$@"
