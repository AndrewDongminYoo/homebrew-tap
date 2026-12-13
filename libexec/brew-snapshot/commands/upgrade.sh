#!/usr/bin/env bash
set -euo pipefail

_commands_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

STATE_DIR="${BREW_SNAPSHOT_DIR:-${HOME}/.local/share/brew-snapshot}"
DRY_RUN=false
upgrade_args=(upgrade)
for arg in "$@"; do
  case "${arg}" in
    --dry-run) DRY_RUN=true ;;
    --greedy) upgrade_args=(upgrade --greedy) ;;
    *) ;;
  esac
done

if ${DRY_RUN}; then
  if ! command -v brew >/dev/null; then
    echo "Error: brew not found on PATH" >&2
    exit 1
  fi
  echo "Would run: brew update"
  echo "Would run: brew ${upgrade_args[*]}"
  echo "Would save a snapshot to ${STATE_DIR}"
  exit 0
fi

echo "→ brew update"
brew update

echo "→ brew ${upgrade_args[*]}"
brew "${upgrade_args[@]}"

exec "${_commands_dir}/snapshot.sh"
