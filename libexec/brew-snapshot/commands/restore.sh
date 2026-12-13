#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${BREW_SNAPSHOT_DIR:-${HOME}/.local/share/brew-snapshot}"
BREWFILE="${STATE_DIR}/Brewfile"

if [[ ! -f "${BREWFILE}" ]]; then
  echo "Error: No Brewfile found at ${BREWFILE}" >&2
  echo "Run 'brew-snapshot snapshot' first." >&2
  exit 1
fi

if [[ "${1:-}" == --dry-run ]]; then
  if ! command -v brew >/dev/null; then
    echo "Error: brew not found on PATH" >&2
    exit 1
  fi
  echo "Would install from ${BREWFILE} with brew bundle"
  exit 0
fi

echo "→ Installing from ${BREWFILE}"
brew bundle --file="${BREWFILE}"

echo ""
echo "✓ Restore complete."
echo ""
echo "To check version differences against the last snapshot:"
echo "  jq '.formulae[] | {name, version: .installed[0].version}' ${STATE_DIR}/Brewfile.lock"
