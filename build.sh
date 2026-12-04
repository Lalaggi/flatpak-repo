#!/usr/bin/env bash
# Build a self-hosted Flatpak repository from the apps listed in apps.toml.
#
# What it does, in order:
#   1. For each app: clone/fetch the source and build it with flatpak-builder.
#   2. Export every build into a single OSTree repo at ./repo.
#   3. Finalize the repo (optionally GPG-sign, static deltas, prune old builds).
#   4. Generate lalaggi-flatpak.flatpakrepo (with the public key embedded) for users.
#
# The ./repo directory is the thing you publish — it is never committed to git.
#
# Usage:
#   ./build.sh                       # build all apps
#   ./build.sh --app velox           # build only velox (repeatable)
#   ./build.sh --no-sign             # skip GPG signing
#   ./build.sh --sign                # force GPG signing (needs the private key)
#   ./build.sh --arch aarch64        # build a different architecture
#   ./build.sh --no-deltas           # skip static deltas (faster, larger downloads)
#   ./build.sh --url https://x.y/z  # override the served URL for the .flatpakrepo file
#
# Environment:
#   GPG_KEYID   signing key (default: 15BEFD7494A5643F8006D952AA866B6E5DC676F5)
#   REPO_URL    served URL (overrides apps.toml base_url)
#   WORKSPACE_ROOT  parent dir used to resolve local `source` paths (default: parent of this repo)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$SCRIPT_DIR/repo"
CACHE_DIR="$SCRIPT_DIR/.cache"
# Persistent cache dirs — respect CI variables if set (flatpak-data, etc.).
# Fall back to local defaults for plain `./build.sh` usage.
FLATPAK_BUILDER_STATE="${FLATPAK_BUILDER_STATE:-$SCRIPT_DIR/.flatpak-builder}"
CCACHE_DIR="${CCACHE_DIR:-$SCRIPT_DIR/ccache}"
CARGO_HOME="${CARGO_HOME:-$SCRIPT_DIR/cargo-home}"
PIP_CACHE_DIR="${PIP_CACHE_DIR:-$SCRIPT_DIR/pip-cache}"
WORKSPACE_ROOT="${WORKSPACE_ROOT:-$(dirname "$SCRIPT_DIR")}"
APPS_TOML="$SCRIPT_DIR/apps.toml"
PUBKEY="$SCRIPT_DIR/flatpak-repo.pub.asc"

ARCH="${ARCH:-x86_64}"
GPG_KEYID="${GPG_KEYID:-15BEFD7494A5643F8006D952AA866B6E5DC676F5}"
SIGN="${SIGN:-auto}"          # auto | yes | no
DELTA=yes
PRUNE=yes
REPO_URL="${REPO_URL:-}"
BASE_URL=""
BUILD_APPS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)       ARCH="$2"; shift 2;;
        --no-sign)    SIGN=no; shift;;
        --sign)       SIGN=yes; shift;;
        --no-deltas)  DELTA=no; shift;;
        --no-prune)   PRUNE=no; shift;;
        --app)        BUILD_APPS+=("$2"); shift 2;;
        --url)        REPO_URL="$2"; shift 2;;
        -h|--help)    sed -n '2,28p' "$0"; exit 0;;
        *) echo "Unknown option: $1" >&2; exit 1;;
    esac
done

command -v flatpak >/dev/null || { echo "Error: flatpak is not installed." >&2; exit 1; }
command -v flatpak-builder >/dev/null || { echo "Error: flatpak-builder is not installed." >&2; exit 1; }
command -v python3 >/dev/null || { echo "Error: python3 is required to parse apps.toml." >&2; exit 1; }
[[ -f "$APPS_TOML" ]] || { echo "Error: $APPS_TOML not found." >&2; exit 1; }

# --- Read apps.toml (emits TAB-separated: name id source ref manifest) ---
read_apps() {
    python3 - "$APPS_TOML" <<'PY'
import tomllib, sys
d = tomllib.load(open(sys.argv[1], "rb"))
print(d.get("base_url", ""))
for name, app in d.get("apps", {}).items():
    src = app.get("git") or app.get("source") or ""
    print(f"{name}\t{app.get('id','')}\t{src}\t{app.get('ref','')}\t{app.get('manifest','')}")
PY
}

BASE_URL="$(read_apps | head -1)"
mapfile -t APP_LINES < <(read_apps | tail -n +2)

[[ ${#APP_LINES[@]} -gt 0 ]] || { echo "Error: no apps defined in apps.toml." >&2; exit 1; }

# --- Resolve which apps to build ---
declare -a SELECTED
if [[ ${#BUILD_APPS[@]} -gt 0 ]]; then
    for want in "${BUILD_APPS[@]}"; do
        hit=0
        for line in "${APP_LINES[@]}"; do
            name="${line%%$'\t'*}"
            [[ "$name" == "$want" ]] && { SELECTED+=("$line"); hit=1; break; }
        done
        [[ $hit -eq 1 ]] || { echo "Error: unknown app '$want'." >&2; exit 1; }
    done
else
    SELECTED=("${APP_LINES[@]}")
fi

mkdir -p "$REPO_DIR" "$CACHE_DIR" "$FLATPAK_BUILDER_STATE" "$CCACHE_DIR" "$CARGO_HOME" "$PIP_CACHE_DIR"
# Prime ccache limits (CI also does this, but local builds benefit).
if command -v ccache >/dev/null 2>&1; then
    ccache --max-size=2G >/dev/null 2>&1 || true
fi
# Ensure cargo cache dir is visible to flatpak-builder sandbox.
# We use a bind-mount via --bind-mount if available; otherwise the
# manifests' CARGO_HOME inside the sandbox is patched to a host path
# that flatpak-builder exposes (see patch_manifest below).
export CCACHE_DIR CARGO_HOME PIP_CACHE_DIR

# --- Decide on signing ---
want_sign=no
if [[ "$SIGN" == "yes" ]]; then
    want_sign=yes
elif [[ "$SIGN" == "auto" ]]; then
    if [[ -f "$PUBKEY" ]] && gpg --list-keys "$GPG_KEYID" >/dev/null 2>&1; then
        want_sign=yes
    fi
fi
if [[ "$want_sign" == "yes" && "$SIGN" != "yes" ]]; then
    echo "GPG key $GPG_KEYID found — signing the repo."
elif [[ "$want_sign" == "yes" ]]; then
    echo "GPG signing forced with key $GPG_KEYID."
else
    echo "Not GPG-signing (no key in keyring). Users will need --no-gpg-check."
fi

# --- Prepare a source checkout for one app, print its path ---
prepare_source() {
    local name="$1" src="$2" ref="$3"
    local dir
    if [[ "$src" == http://* || "$src" == https://* || "$src" == git@* ]]; then
        dir="$CACHE_DIR/$name"
        if [[ -d "$dir/.git" ]]; then
            git -C "$dir" fetch --quiet --force origin
        else
            git clone --filter=blob:none --quiet "$src" "$dir"
        fi
        if [[ -n "$ref" ]]; then
            git -C "$dir" checkout --quiet --force "origin/$ref"
        fi
    elif [[ -n "$src" ]]; then
        case "$src" in
            /*) dir="$src";;
            *)  dir="$WORKSPACE_ROOT/$src";;
        esac
        [[ -d "$dir" ]] || { echo "Error: local source '$src' not found at $dir" >&2; exit 1; }
    else
        echo "Error: app '$name' needs a 'git' or 'source' field." >&2; exit 1
    fi
    echo "$dir"
}

# --- Helpers for manifest patching (cargo cache, broken ccache property) ---
# Patch a manifest on-the-fly so CARGO_HOME points at the persistent host
# cache. We copy the manifest to $CACHE_DIR/manifest-$name.json, sed-patch it,
# and return the patched path. Also strip the deprecated per-module "ccache"
# key that triggers the warning "Unknown property ccache for type BuilderOptions".
patch_manifest() {
    local src_manifest="$1" name="$2" out
    # Keep patched manifest next to the original so relative includes (e.g.
    # "python3-yt-dlp.json") and dir sources ("../../") stay valid.
    out="$(dirname "$src_manifest")/.patched-$name.json"
    python3 - "$src_manifest" "$out" "$CARGO_HOME" "$name" <<'PY'
import json, sys, os
src, dst, cargo_home, name = sys.argv[1:5]
with open(src) as f:
    data = json.load(f)
patched = False
for m in data.get("modules", []):
    if isinstance(m, dict):
        bo = m.get("build-options")
        if bo and "ccache" in bo:
            bo.pop("ccache", None)
            patched = True
# Keep dir sources as-is (patched file lives next to original, so "../../" still works).
if cargo_home and name in ("streamline", "wayclicker"):
    for m in data.get("modules", []):
        if isinstance(m, dict) and m.get("name") == name:
            if "build-options" not in m:
                m["build-options"] = {}
            if "env" not in m["build-options"]:
                m["build-options"]["env"] = {}
            if m["build-options"]["env"].get("CARGO_HOME") != "/run/host/cargo-home":
                m["build-options"]["env"]["CARGO_HOME"] = "/run/host/cargo-home"
                m["build-options"]["env"]["RUSTUP_HOME"] = "/run/host/rustup-home"
                patched = True
            if "build-args" not in m["build-options"]:
                m["build-options"]["build-args"] = []
            if "--share=network" not in m["build-options"]["build-args"]:
                m["build-options"]["build-args"].append("--share=network")
                patched = True
if patched:
    with open(dst, "w") as out:
        json.dump(data, out, indent=4)
else:
    if os.path.exists(dst):
        os.remove(dst)
    sys.exit(2)
PY
    rc=$?
    if [[ $rc -eq 0 && -f "$out" ]]; then
        echo "$out"
    else
        echo "$src_manifest"
    fi
}

# --- Build loop (version = git commit, skip if already built) ---
for line in "${SELECTED[@]}"; do
    IFS=$'\t' read -r name id src ref manifest <<< "$line"
    echo "=== Building $name ($id) ==="
    srcdir="$(prepare_source "$name" "$src" "$ref")"
    manifest_path="$srcdir/$manifest"
    [[ -f "$manifest_path" ]] || { echo "Error: manifest not found at $manifest_path" >&2; exit 1; }

    # Optionally patch manifest for persistent cargo cache
    if [[ "$manifest_path" == *.json ]]; then
        patched="$(patch_manifest "$manifest_path" "$name")"
        # Use patched manifest if it was created
        if [[ -f "$patched" ]]; then
            manifest_path="$patched"
            echo "[patch] using patched manifest $patched"
        fi
    fi

    cur_sha="$(git -C "$srcdir" rev-parse HEAD 2>/dev/null || echo "")"
    cur_short="${cur_sha:0:12}"
    # Find actual ostree ref for this app (flatpak uses app/$id/$ARCH, but ostree lists as app/$id/$ARCH/$ARCH)
    actual_ref="$(ostree --repo="$REPO_DIR" refs 2>/dev/null | grep -E "^app/$id/" | head -1 || true)"
    if [[ -z "$actual_ref" ]]; then
        actual_ref="app/$id/$ARCH"
    fi
    if [[ -n "$cur_sha" ]]; then
        built_ver="$(ostree --repo="$REPO_DIR" show --print-metadata-key=version "$actual_ref" 2>/dev/null | tr -d "'\"" || echo "")"
        if [[ -z "$built_ver" ]]; then
            built_ver="$(ostree --repo="$REPO_DIR" show --print-metadata-key=xa.version "$actual_ref" 2>/dev/null | tr -d "'\"" || echo "")"
        fi
        if [[ -n "$built_ver" && ( "$built_ver" == "$cur_sha" || "$built_ver" == "$cur_short" ) ]]; then
            # Also verify the commit has valid flatpak metadata; buggy commits from
            # the previous --tree handling lost xa.metadata and will fail validation.
            has_xa_meta="$(ostree --repo="$REPO_DIR" show --list-metadata-keys "$actual_ref" 2>/dev/null | grep -c "^xa.metadata$" || true)"
            if [[ "$has_xa_meta" -gt 0 ]]; then
                echo "=== Skipping $name ($id) - $cur_sha already in repo (version=$built_ver) ==="
                continue
            else
                echo "=== Not skipping $name ($id) - $cur_sha version matches but xa.metadata missing (buggy commit), rebuilding ==="
            fi
        fi
    fi

    build_dir="$CACHE_DIR/build-$name"
    rm -rf "$build_dir"
    # flatpak-builder args: use persistent --state-dir, ccache, and bind-mount
    # cargo-home into the sandbox for Rust apps. This avoids re-downloading crates.
    BUILDER_ARGS=(--force-clean --user --install-deps-from=flathub --disable-rofiles-fuse --ccache --state-dir="$FLATPAK_BUILDER_STATE" --arch="$ARCH")
    # Bind-mount persistent cargo cache into sandbox (flatpak-builder 1.4+ supports --bind-mount)
    if [[ -d "$CARGO_HOME" ]] && flatpak-builder --help 2>&1 | grep -q "bind-mount"; then
        BUILDER_ARGS+=(--bind-mount="/run/host/cargo-home=$CARGO_HOME")
        mkdir -p "$CARGO_HOME/../rustup-home"
        BUILDER_ARGS+=(--bind-mount="/run/host/rustup-home=$CARGO_HOME/../rustup-home")
    fi
    flatpak-builder "${BUILDER_ARGS[@]}" "$build_dir" "$manifest_path"
    EXPORT_ARGS=()
    [[ "$want_sign" == "yes" ]] && EXPORT_ARGS+=(--gpg-sign="$GPG_KEYID")
    flatpak build-export "${EXPORT_ARGS[@]}" "$REPO_DIR" "$build_dir" "$ARCH"
    # Tag the OSTree commit with git SHA so `flatpak remote-ls --columns=version` shows it
    # (app's own version from meson/Cargo/metainfo stays semantic: 1.3.2 etc.)
    if [[ -n "$cur_sha" ]]; then
        # Re-detect actual ref after build-export (it now exists)
        actual_ref_after="$(ostree --repo="$REPO_DIR" refs 2>/dev/null | grep -E "^app/$id/" | head -1 || true)"
        if [[ -z "$actual_ref_after" ]]; then
            actual_ref_after="app/$id/$ARCH"
        fi
        # Preserve flatpak metadata (xa.metadata etc.) when adding version.
        # Without --keep-metadata the new commit loses xa.metadata and flatpak
        # validation fails with "Commit metadata ... not matching expected metadata".
        parent="$(ostree --repo="$REPO_DIR" rev-parse "$actual_ref_after" 2>/dev/null || echo "")"
        keep_args=()
        if [[ -n "$parent" ]]; then
            while IFS= read -r key; do
                [[ -z "$key" ]] && continue
                case "$key" in
                    version|xa.version|xa.git-commit) continue ;;
                    *) keep_args+=(--keep-metadata="$key") ;;
                esac
            done < <(ostree --repo="$REPO_DIR" show --list-metadata-keys "$parent" 2>/dev/null | tr -d '\r' || true)
        fi
        # Fallback to explicit keeps if parent has no keys (e.g. first build)
        if [[ ${#keep_args[@]} -eq 0 ]]; then
            keep_args=(--keep-metadata=xa.metadata --keep-metadata=xa.download-size --keep-metadata=xa.installed-size --keep-metadata=ostree.ref-binding --keep-metadata=xa.ref --keep-metadata=ostree.collection-binding)
        fi
        ostree --repo="$REPO_DIR" commit \
            --branch="$actual_ref_after" \
            "${keep_args[@]}" \
            --add-metadata-string="version=$cur_sha" \
            --add-metadata-string="xa.version=$cur_sha" \
            --add-metadata-string="xa.git-commit=$cur_sha" \
            --tree="ref=$actual_ref_after" \
            --timestamp="$(date --iso-8601=seconds)" >/dev/null 2>&1 || true
        if [[ "$want_sign" == "yes" ]]; then
            ostree --repo="$REPO_DIR" gpg-sign "$actual_ref_after" "$GPG_KEYID"
        fi
    fi
    rm -rf "$build_dir"
done

# --- Finalize the OSTree repo ---
echo "=== Finalizing repo ==="
UPDATE_ARGS=()
[[ "$want_sign" == "yes" ]] && UPDATE_ARGS+=(--gpg-sign="$GPG_KEYID")
[[ "$DELTA" == "yes" ]] && UPDATE_ARGS+=(--generate-static-deltas)
[[ "$PRUNE" == "yes" ]] && UPDATE_ARGS+=(--prune)
flatpak build-update-repo "${UPDATE_ARGS[@]}" "$REPO_DIR"

# build-update-repo only guarantees the summary is signed. Cached refs (notably
# appstream2) can be carried over unsigned, and flatpak then fails on the client
# with "GPG verification enabled, but no signatures found". Re-sign every ref
# explicitly and verify before the artifact is published.
if [[ "$want_sign" == "yes" ]]; then
    keyid_short="${GPG_KEYID: -16}"
    echo "=== Signing all refs with $GPG_KEYID ==="
    while IFS= read -r ref; do
        [[ -z "$ref" ]] && continue
        if ostree --repo="$REPO_DIR" show "$ref" 2>/dev/null | grep -q "key ID ${keyid_short}"; then
            echo "  already signed: $ref"
        else
            echo "  signing: $ref"
            ostree --repo="$REPO_DIR" gpg-sign "$ref" "$GPG_KEYID"
        fi
    done < <(ostree --repo="$REPO_DIR" refs)

    echo "=== Verifying GPG signatures ==="
    missing=0
    while IFS= read -r ref; do
        [[ -z "$ref" ]] && continue
        if ! ostree --repo="$REPO_DIR" show "$ref" 2>/dev/null | grep -q "key ID ${keyid_short}"; then
            echo "Error: $ref is not signed with $GPG_KEYID" >&2
            missing=1
        fi
    done < <(ostree --repo="$REPO_DIR" refs)
    if [[ "$missing" -ne 0 ]]; then
        echo "Error: one or more refs are unsigned; refusing to publish." >&2
        exit 1
    fi
fi

# --- Generate the install file ---
URL="${REPO_URL:-$BASE_URL}"
if [[ -z "$URL" ]]; then
    echo "Warning: no base URL set (apps.toml base_url or --url). Using placeholder." >&2
    URL="https://CHANGE-ME.example.com"
fi
URL="${URL%/}"

GPGVERIFY=false
GPGKEY_LINE=""
if [[ "$want_sign" == "yes" ]]; then
    GPGVERIFY=true
    GPGKEY_B64="$(gpg --dearmor < "$PUBKEY" | base64 -w0)"
    GPGKEY_LINE="GPGKey=$GPGKEY_B64"
fi

cat > "$REPO_DIR/lalaggi-flatpak.flatpakrepo" <<EOF
[Flatpak Repo]
Title=Lalaggi Flatpak Repo
Url=$URL/
Homepage=https://gitlab.com/Lalaggi
Comment=Lalaggi Flatpak repository
Description=Lalaggi's personal Flatpak repository
GPGVerify=$GPGVERIFY
$GPGKEY_LINE
EOF

cp -f "$PUBKEY" "$REPO_DIR/flatpak-repo.pub.asc"

echo "=== Done ==="
echo "Built repo at: $REPO_DIR"
echo "Install file:   $REPO_DIR/lalaggi-flatpak.flatpakrepo"
echo ""
echo "Users install with:"
echo "  flatpak remote-add --if-not-exists lalaggi-flatpak $URL/lalaggi-flatpak.flatpakrepo"
for line in "${SELECTED[@]}"; do
    IFS=$'\t' read -r name id _ <<< "$line"
    echo "  flatpak install lalaggi-flatpak $id"
done
echo ""
echo "Publish it with: ./publish.sh r2   (or: ./publish.sh codeberg)"
