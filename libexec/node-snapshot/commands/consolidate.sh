#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${NODE_SNAPSHOT_DIR:-${HOME}/.local/share/node-snapshot}"
DEFAULT_CONFIG=$'{\n  "tracked": ["iron", "jod", "krypton"],\n  "check_interval_days": 7,\n  "last_check_utc": ""\n}'

DRY_RUN=false
alias_arg=""
for arg in "$@"; do
    case "${arg}" in
        --dry-run) DRY_RUN=true ;;
        *)         alias_arg="${alias_arg:-${arg}}" ;;
    esac
done

NVM_DIR="${NVM_DIR:-${HOME}/.nvm}"
if [[ ! -s "${NVM_DIR}/nvm.sh" ]]; then
    echo "error: nvm not found at ${NVM_DIR}/nvm.sh" >&2
    echo "Install nvm: https://github.com/nvm-sh/nvm" >&2
    exit 1
fi
# Preview reads nvm metadata directly. Sourcing nvm can activate a version.
if ! ${DRY_RUN}; then
    # shellcheck source=/dev/null
    \. "${NVM_DIR}/nvm.sh"
    # Drop nvm's PATH entry so `nvm use` prepends its bin. Otherwise nvm swaps
    # the entry in place, behind any earlier node (e.g. a ~/.local/bin/node symlink).
    nvm deactivate >/dev/null 2>&1 || true
fi

_self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_ensure_config() {
    mkdir -p "${STATE_DIR}"
    if [[ ! -f "${STATE_DIR}/config.json" ]]; then
        printf '%s\n' "${DEFAULT_CONFIG}" > "${STATE_DIR}/config.json"
    fi
}

# Emit "pkg_name=version" lines for user-installed packages in a node_modules directory.
# Reads directly from disk — no nvm activation needed. Handles @scope/pkg layout.
_scan_modules_dir() {
    local modules_dir="$1"
    [[ -d "${modules_dir}" ]] || return 0

    for entry in "${modules_dir}"/*/; do
        [[ -d "${entry}" ]] || continue
        local name
        name="$(basename "${entry}")"

        if [[ "${name}" == @* ]]; then
            for scoped_entry in "${entry}"*/; do
                [[ -d "${scoped_entry}" ]] || continue
                local scoped_name
                scoped_name="${name}/$(basename "${scoped_entry}")"
                local pkg_json="${scoped_entry}package.json"
                [[ -f "${pkg_json}" ]] || continue
                local ver
                if [[ -L "${scoped_entry%/}" ]]; then
                    ver="file:$(cd "${scoped_entry}" && pwd -P)"
                else
                    ver="$(jq -r '.version // ""' "${pkg_json}" 2>/dev/null || true)"
                fi
                [[ -n "${ver}" ]] && printf '%s=%s\n' "${scoped_name}" "${ver}"
            done
            continue
        fi

        [[ "${name}" == "npm" ]]      && continue
        [[ "${name}" == "corepack" ]] && continue
        [[ "${name}" == .* ]]         && continue

        local pkg_json="${entry}package.json"
        [[ -f "${pkg_json}" ]] || continue
        local ver
        if [[ -L "${entry%/}" ]]; then
            ver="file:$(cd "${entry}" && pwd -P)"
        else
            ver="$(jq -r '.version // ""' "${pkg_json}" 2>/dev/null || true)"
        fi
        [[ -n "${ver}" ]] && printf '%s=%s\n' "${name}" "${ver}"
    done
}

_consolidate_alias() {
    local lts_alias="$1"
    local alias_file="${NVM_DIR}/alias/lts/${lts_alias}"

    if [[ ! -f "${alias_file}" ]]; then
        echo "⚠ lts/${lts_alias}: alias not found in nvm" >&2
        return 1
    fi

    local latest_ver major
    latest_ver="$(tr -d 'v' < "${alias_file}")"  # e.g. "20.20.2"
    major="${latest_ver%%.*}"                      # e.g. "20"

    # `nvm ls-remote` (run by `upgrade --check`) rewrites the alias to the newest remote
    # release. Every installed patch differs from one that is not installed, so stop here.
    if [[ ! -d "${NVM_DIR}/versions/node/v${latest_ver}" ]]; then
        echo "✗ lts/${lts_alias} resolves to v${latest_ver}, which is not installed." >&2
        echo "  Run node-snapshot upgrade ${lts_alias} first." >&2
        return 1
    fi

    local action_prefix=""
    if ${DRY_RUN}; then
        action_prefix="Would run: "
        echo "→ lts/${lts_alias}: would retain v${latest_ver}"
    else
        echo "→ lts/${lts_alias}: consolidating v${major}.x.x → v${latest_ver}"
    fi

    # Collect all installed patch directories for this major, oldest → newest
    local -a patch_dirs=()
    while IFS= read -r d; do
        [[ -d "${d}" ]] && patch_dirs+=("${d}")
    done < <(find "${NVM_DIR}/versions/node" -maxdepth 1 -name "v${major}.*" -type d 2>/dev/null | sort -V || true)

    if [[ ${#patch_dirs[@]} -eq 0 ]]; then
        echo "  ⚠ no v${major}.x.x installs found" >&2
        return 1
    fi

    local version_list
    version_list="$(for d in "${patch_dirs[@]}"; do basename "${d}"; done | tr '\n' ' ')"
    echo "  scanning: ${version_list}"

    # The older patches are uninstalled at the end. The loop over all aliases runs this
    # function on the left of ||, where set -e is off, so every step before the uninstall
    # checks its own status and returns.

    # Merge packages across all patches. Process oldest→newest so that
    # a newer patch's version of a package overrides an older one.
    local merged_json
    merged_json="$(
        for patch_dir in "${patch_dirs[@]}"; do
            _scan_modules_dir "${patch_dir}/lib/node_modules"
        done | jq -Rs '
            split("\n")
            | map(select(length > 0))
            | map(split("="))
            | map(select(length >= 2))
            | map({key: .[0], value: (.[1:] | join("="))})
            | from_entries
        '
    )" || { echo "✗ lts/${lts_alias}: could not read the installed packages" >&2; return 1; }

    local total
    total="$(printf '%s' "${merged_json}" | jq 'length')" || return 1

    if [[ "${total}" -eq 0 ]]; then
        echo "  no user-installed packages found across v${major}.x.x"
    else
        echo "  ${total} unique package(s) found"

        if ! ${DRY_RUN}; then
            nvm use "lts/${lts_alias}" >/dev/null 2>&1 \
                || { echo "✗ lts/${lts_alias}: nvm use failed" >&2; return 1; }
        fi
        local target_modules="${NVM_DIR}/versions/node/v${latest_ver}/lib/node_modules"

        local installed=0 skipped=0
        while IFS="=" read -r pkg want_ver; do
            [[ -z "${pkg}" ]] && continue

            local current_ver=""
            local pkg_json="${target_modules}/${pkg}/package.json"
            if [[ -f "${pkg_json}" ]]; then
                if [[ -L "${target_modules}/${pkg}" ]]; then
                    current_ver="file:$(cd "${target_modules}/${pkg}" && pwd -P)"
                else
                    current_ver="$(jq -r '.version // ""' "${pkg_json}" 2>/dev/null || true)"
                fi
            fi

            if [[ "${current_ver}" == "${want_ver}" ]]; then
                echo "  ✓ ${pkg}@${want_ver}"
                skipped=$(( skipped + 1 ))
            else
                local install_spec="${pkg}@${want_ver}"
                [[ "${want_ver}" == file:* ]] && install_spec="${want_ver}"
                echo "  ${action_prefix}npm install -g ${install_spec}"
                if ! ${DRY_RUN}; then
                    # Without </dev/null the install inherits the rest of the package list on stdin.
                    npm install -g "${install_spec}" </dev/null \
                        || { echo "✗ lts/${lts_alias}: npm install -g ${install_spec} failed; older patches kept" >&2; return 1; }
                fi
                installed=$(( installed + 1 ))
            fi
        done < <(printf '%s' "${merged_json}" | jq -r 'to_entries[] | "\(.key)=\(.value)"' || true)

        if ${DRY_RUN}; then
            echo "  would install: ${installed}, already present: ${skipped}"
        else
            echo "  installed: ${installed}, already present: ${skipped}"
        fi
        if [[ $(( installed + skipped )) -ne "${total}" ]]; then
            echo "✗ lts/${lts_alias}: handled $(( installed + skipped )) of ${total} package(s); older patches kept" >&2
            return 1
        fi
    fi

    if ${DRY_RUN}; then
        echo "  Would save a snapshot for lts/${lts_alias}"
    else
        "${_self_dir}/snapshot.sh" "${lts_alias}" \
            || { echo "✗ lts/${lts_alias}: snapshot failed; older patches kept" >&2; return 1; }
    fi

    # Uninstall all patch versions except the latest
    local removed=0 failed=0
    for patch_dir in "${patch_dirs[@]}"; do
        local patch_ver
        patch_ver="$(basename "${patch_dir}" | tr -d 'v')"
        [[ "${patch_ver}" == "${latest_ver}" ]] && continue
        echo "  ${action_prefix}nvm uninstall v${patch_ver}"
        ${DRY_RUN} && continue
        if nvm uninstall "v${patch_ver}" 2>/dev/null; then
            removed=$(( removed + 1 ))
        else
            echo "  ⚠ failed to uninstall v${patch_ver}" >&2
            failed=1
        fi
    done
    if [[ "${removed}" -gt 0 ]]; then
        echo "  removed ${removed} old version(s)"
    fi
    return "${failed}"
}

if ! ${DRY_RUN}; then
    _ensure_config
fi

if [[ -n "${alias_arg}" ]]; then
    _consolidate_alias "${alias_arg}"
else
    config="${DEFAULT_CONFIG}"
    if [[ -f "${STATE_DIR}/config.json" ]]; then
        config="$(< "${STATE_DIR}/config.json")"
    fi
    aliases="$(jq -rs 'if length == 1 and (.[0].tracked | type == "array") then .[0].tracked[] else error("invalid config") end' <<< "${config}")" || {
        echo "✗ Could not read tracked aliases from ${STATE_DIR}/config.json" >&2
        exit 1
    }
    failed=0
    while IFS= read -r lts_alias; do
        [[ -n "${lts_alias}" ]] || continue
        # shellcheck disable=SC2310
        ( _consolidate_alias "${lts_alias}" ) </dev/null || {
            echo "⚠ lts/${lts_alias}: consolidate failed" >&2
            failed=1
        }
    done <<< "${aliases}"
    [[ "${failed}" -eq 0 ]] || exit "${failed}"
fi

echo ""
if ${DRY_RUN}; then
    echo "✓ Consolidation preview complete"
else
    echo "✓ Consolidate complete"
fi
