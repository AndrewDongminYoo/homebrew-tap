#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${BREW_SNAPSHOT_DIR:-${HOME}/.local/share/brew-snapshot}"
mkdir -p "${STATE_DIR}"

echo "→ Brewfile"
brew bundle dump --file="${STATE_DIR}/Brewfile" --force

# brew bundle dump lists the global packages of the npm on PATH, including
# packages linked from a local checkout (npm link, npm install -g <dir>).
# The registry cannot restore those, so drop their entries.
drop_linked_npm_entries() {
  local brewfile="$1" npm_root name tmp
  local names=()
  command -v npm >/dev/null 2>&1 || return 0
  npm_root="$(npm root -g 2>/dev/null)" || return 0
  while IFS= read -r name; do
    names+=("${name}")
  done < <(sed -n 's/^npm "\([^"]*\)".*/\1/p' "${brewfile}")
  for name in "${names[@]+"${names[@]}"}"; do
    [[ -L "${npm_root}/${name}" ]] || continue
    echo "  skip npm \"${name}\": linked to $(readlink "${npm_root}/${name}")"
    tmp="$(mktemp)"
    awk -v line="npm \"${name}\"" '$0 != line' "${brewfile}" > "${tmp}"
    cat "${tmp}" > "${brewfile}"
    rm -f "${tmp}"
  done
}
drop_linked_npm_entries "${STATE_DIR}/Brewfile"

echo "→ Brewfile.lock"
brew info --json=v2 --installed > "${STATE_DIR}/Brewfile.lock"

echo "→ Brewfile.deps"
brew deps --tree --installed > "${STATE_DIR}/Brewfile.deps"

echo "→ Brewfile.taps"
brew tap > "${STATE_DIR}/Brewfile.taps"

echo "→ Brewfile.refs"
: > "${STATE_DIR}/Brewfile.refs"
while IFS= read -r tap; do
  repo="$(brew --repository "${tap}" 2>/dev/null || true)"
  if [[ -n "${repo}" && -d "${repo}/.git" ]]; then
    ref="$(git -C "${repo}" rev-parse HEAD)"
    printf "%s %s\n" "${tap}" "${ref}" >> "${STATE_DIR}/Brewfile.refs"
  fi
done < "${STATE_DIR}/Brewfile.taps"

echo "→ last_snapshot_utc"
date -u +"%Y-%m-%dT%H:%M:%SZ" > "${STATE_DIR}/last_snapshot_utc"

echo ""
echo "✓ Snapshot complete → ${STATE_DIR}"
