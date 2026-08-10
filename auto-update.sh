#!/bin/bash
# Auto-update: rebuild only apps that changed since the last build.
# Can be run manually or hooked into per-project build scripts.
#
# Usage:
#   ./auto-update.sh              # rebuild changed apps
#   ./auto-update.sh --force      # rebuild all apps regardless
#   ./auto-update.sh --app velox  # rebuild only velox (skip change detection)
#   ./auto-update.sh --dry-run    # show what would be rebuilt without doing it
#
# State is stored in .last-build (maps app name → last built commit hash).
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_ROOT="${WORKSPACE_ROOT:-$(dirname "$SCRIPT_DIR")}"
CONF="${SCRIPT_DIR}/apps.conf"
STATE_FILE="${SCRIPT_DIR}/.last-build"
ARCH="${ARCH:-x86_64}"
GPG_KEYID="${GPG_KEYID:-B1EAB7259FA1C8748F127216710BA1A16C99D05C}"
REPO_DIR="${SCRIPT_DIR}"

FORCE=false
DRY_RUN=false
MANUAL_APPS=()

while [[ $# -gt 0 ]]; do
    case $1 in
        --force)
            FORCE=true
            shift
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --app)
            MANUAL_APPS+=("$2")
            shift 2
            ;;
        --arch)
            ARCH="$2"
            shift 2
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [[ ! -f "$CONF" ]]; then
    echo "Error: apps.conf not found at $CONF" >&2
    exit 1
fi

# Parse apps.conf
declare -A APP_PROJECT APP_MANIFEST
ALL_APP_NAMES=()
while IFS='|' read -r name project manifest; do
    name="$(echo "$name" | xargs)"
    project="$(echo "$project" | xargs)"
    manifest="$(echo "$manifest" | xargs)"
    [[ -z "$name" || "$name" == \#* ]] && continue
    APP_PROJECT["$name"]="$project"
    APP_MANIFEST["$name"]="$manifest"
    ALL_APP_NAMES+=("$name")
done < "$CONF"

# Initialize state file if missing
[[ -f "$STATE_FILE" ]] || touch "$STATE_FILE"

# Load previous state
declare -A LAST_COMMIT
while IFS='=' read -r name commit; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    LAST_COMMIT["$name"]="$commit"
done < "$STATE_FILE"

# Check if a project has changes since last build
has_changes() {
    local name="$1"
    local project="${APP_PROJECT[$name]}"
    local project_dir="${WORKSPACE_ROOT}/${project}"

    if [[ ! -d "${project_dir}/.git" ]]; then
        echo "  Warning: ${project} is not a git repo, always rebuilding" >&2
        return 0
    fi

    local last="${LAST_COMMIT[$name]}"
    local current
    current="$(cd "$project_dir" && git rev-parse HEAD 2>/dev/null || echo "")"

    if [[ -z "$current" ]]; then
        return 0
    fi

    if [[ -z "$last" ]]; then
        echo "  No previous build record for $name, rebuilding" >&2
        return 0
    fi

    if [[ "$last" == "$current" ]]; then
        return 1
    fi

    # Check if any tracked files changed
    local changed
    changed="$(cd "$project_dir" && git diff --name-only "$last".."$current" 2>/dev/null | wc -l)"
    if [[ "$changed" -gt 0 ]]; then
        return 0
    fi

    return 1
}

# Save state after successful build
save_state() {
    local name="$1"
    local project="${APP_PROJECT[$name]}"
    local project_dir="${WORKSPACE_ROOT}/${project}"
    local current
    current="$(cd "$project_dir" && git rev-parse HEAD 2>/dev/null || echo "")"
    if [[ -n "$current" ]]; then
        # Remove old entry, add new
        grep -v "^${name}=" "$STATE_FILE" > "${STATE_FILE}.tmp" 2>/dev/null || true
        echo "${name}=${current}" >> "${STATE_FILE}.tmp"
        mv "${STATE_FILE}.tmp" "$STATE_FILE"
    fi
}

build_and_export() {
    local name="$1"
    local project="${APP_PROJECT[$name]}"
    local manifest="${APP_MANIFEST[$name]}"
    local manifest_path="${WORKSPACE_ROOT}/${project}/${manifest}"

    if [[ ! -f "$manifest_path" ]]; then
        echo "Error: manifest not found at $manifest_path" >&2
        return 1
    fi

    echo "=== Building $name ==="
    flatpak-builder --force-clean --user --install-deps-from=flathub --disable-rofiles-fuse \
        --arch="$ARCH" "flatpak-build-$name" "$manifest_path"
    flatpak build-export "$REPO_DIR" "flatpak-build-$name" "$ARCH"
    rm -rf "flatpak-build-$name"
}

# Determine which apps to build
APPS_TO_BUILD=()

if [[ ${#MANUAL_APPS[@]} -gt 0 ]]; then
    # Specific apps requested
    for name in "${MANUAL_APPS[@]}"; do
        if [[ -z "${APP_PROJECT[$name]}" ]]; then
            echo "Error: unknown app '$name'. Use --list to see available apps." >&2
            exit 1
        fi
        APPS_TO_BUILD+=("$name")
    done
else
    # Auto-detect changes
    for name in "${ALL_APP_NAMES[@]}"; do
        if $FORCE || has_changes "$name"; then
            APPS_TO_BUILD+=("$name")
        fi
    done
fi

if [[ ${#APPS_TO_BUILD[@]} -eq 0 ]]; then
    echo "No apps need updating."
    exit 0
fi

echo "Apps to build: ${APPS_TO_BUILD[*]}"

if $DRY_RUN; then
    echo "(dry run, not building)"
    exit 0
fi

mkdir -p "$REPO_DIR"

for name in "${APPS_TO_BUILD[@]}"; do
    build_and_export "$name"
    save_state "$name"
done

echo "=== Finalizing repo ==="
flatpak build-update-repo --gpg-sign="$GPG_KEYID" --prune "$REPO_DIR"

echo "=== Done ==="
echo "Updated apps: ${APPS_TO_BUILD[*]}"
echo "Push this directory to the lalaggi-flatpak repo to publish."
