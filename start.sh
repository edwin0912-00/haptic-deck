#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

if [[ ! -x nospeaker/nospeaker ]]; then
  echo "Building nospeaker CLI..."
  ./nospeaker/build.sh
fi

echo "Starting HapticDeck Web Cockpit on http://127.0.0.1:38910 ..."
exec node web-deck/server.mjs
