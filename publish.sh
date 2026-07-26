#!/bin/bash
# Build all (or selected) apps into a single flatpak repo for self-hosting on Codeberg Pages.
# Target repo URL: https://el1lovescomputers.codeberg.page/flatpak-repo/
#
# Usage:
#   ./publish.sh              # build all apps
#   ./publish.sh --app velox  # build only velox
#   ./publish.sh --app semitone --app velox  # build specific apps
#   ./publish.sh --list       # list available apps
#
# Options:
#   --app NAME        Build only this app (repeatable; default: all)
#   --list            List available apps and exit
#   --no-sign         Skip GPG signing
#   --arch ARCH       Build for specific architecture (default: x86_64)
#   --generate-static-deltas   Generate static deltas (recommended for Codeberg Pages)
#   --prune           Remove old versions from the repo
#
# Optional GPG signing:
#   The repo is signed by default with the key below; the public key lives at
#   flatpak-repo.pub.asc and is served alongside the repo.
#   To use a different key:  GPG_KEYID=KEYID ./publish.sh
#
# Users install with the public key:
#   flatpak remote-add --if-not-exists el1-flatpak \
#     --gpg-import=https://el1lovescomputers.codeberg.page/flatpak-repo/flatpak-repo.pub.asc \
#     https://el1lovescomputers.codeberg.page/flatpak-repo/
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE_ROOT="${WORKSPACE_ROOT:-$(dirname "$SCRIPT_DIR")}"
CONF="${SCRIPT_DIR}/apps.conf"
ARCH="${ARCH:-x86_64}"
GPG_KEYID="${GPG_KEYID:-B1EAB7259FA1C8748F127216710BA1A16C99D05C}"
REPO_DIR="${SCRIPT_DIR}"

APPS=()
SIGN=true
LIST=false
DELTA=false
PRUNE=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --app)
            APPS+=("$2")
            shift 2
            ;;
        --list)
            LIST=true
            shift
            ;;
        --no-sign)
            SIGN=false
            shift
            ;;
        --arch)
            ARCH="$2"
            shift 2
            ;;
        --generate-static-deltas)
            DELTA=true
            shift
            ;;
        --prune)
            PRUNE=true
            shift
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

# Load app registry
if [[ ! -f "$CONF" ]]; then
    echo "Error: apps.conf not found at $CONF" >&2
    exit 1
fi

# Parse apps.conf: name | project_dir | manifest_path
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

# --list: print available apps and exit
if $LIST; then
    echo "Available apps:"
    for name in "${ALL_APP_NAMES[@]}"; do
        echo "  $name  (${APP_PROJECT[$name]}/${APP_MANIFEST[$name]})"
    done
    exit 0
fi

# Default: build all
if [[ ${#APPS[@]} -eq 0 ]]; then
    APPS=("${ALL_APP_NAMES[@]}")
fi

# Validate requested apps
for name in "${APPS[@]}"; do
    if [[ -z "${APP_PROJECT[$name]}" ]]; then
        echo "Error: unknown app '$name'. Use --list to see available apps." >&2
        exit 1
    fi
done

mkdir -p "$REPO_DIR"

build_and_export() {
    local name="$1"
    local project="${APP_PROJECT[$name]}"
    local manifest="${APP_MANIFEST[$name]}"
    local manifest_path="${WORKSPACE_ROOT}/${project}/${manifest}"

    if [[ ! -f "$manifest_path" ]]; then
        echo "Error: manifest not found at $manifest_path" >&2
        return 1
    fi

    echo "=== Building $name ($manifest) ==="
    flatpak-builder --force-clean --user --install-deps-from=flathub \
        --arch="$ARCH" "flatpak-build-$name" "$manifest_path"
    flatpak build-export "$REPO_DIR" "flatpak-build-$name" "$ARCH"
    rm -rf "flatpak-build-$name"
}

for name in "${APPS[@]}"; do
    build_and_export "$name"
done

echo "=== Finalizing repo ==="
UPDATE_ARGS=()
if $SIGN; then
    echo "Signing repo with GPG key ${GPG_KEYID}"
    UPDATE_ARGS+=(--gpg-sign="$GPG_KEYID")
fi
if $DELTA; then
    UPDATE_ARGS+=(--generate-static-deltas)
fi
if $PRUNE; then
    UPDATE_ARGS+=(--prune)
fi

flatpak build-update-repo "${UPDATE_ARGS[@]}" "$REPO_DIR"

echo "=== Done ==="
echo ""
echo "Push the contents of flatpak-repo/ to the codeberg flatpak-repo repo."
echo ""
echo "Install command for users:"
echo "  flatpak remote-add --if-not-exists el1-flatpak \\"
echo "    --gpg-import=https://el1lovescomputers.codeberg.page/flatpak-repo/flatpak-repo.pub.asc \\"
echo "    https://el1lovescomputers.codeberg.page/flatpak-repo/"
for name in "${APPS[@]}"; do
    appid="${APP_MANIFEST[$name]}"
    appid="${appid##*/}"
    appid="${appid%.json}"
    appid="${appid%.yml}"
    appid="${appid%.yaml}"
    echo "  flatpak install el1-flatpak $appid"
done
