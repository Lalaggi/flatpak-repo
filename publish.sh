#!/usr/bin/env bash
# Upload the built ./repo directory to a static host.
#
# Targets:
#   ./publish.sh r2        Publish to Cloudflare R2 (recommended — reliable, cheap)
#   ./publish.sh codeberg   Publish to a Codeberg Pages "pages" branch of this repo
#
# The 'r2' target auto-fetches the latest CI-built repo/ artifact, then
# uploads it. The 'codeberg' target publishes a locally-built ./repo
# (run ./build.sh first for that one).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$SCRIPT_DIR/repo"

target="${1:-}"
case "$target" in
    r2)
        # Auto-fetch the latest CI-built repo/ so we always publish what CI built.
        CI_REF="${CI_REF:-pages}"
        DL="$SCRIPT_DIR/.publish-r2"
        rm -rf "$DL"; mkdir -p "$DL"
        command -v glab >/dev/null || { echo "Error: glab cli not installed (needed to fetch CI artifact)." >&2; exit 1; }
        echo "=== Fetching latest CI artifact (repo/) from '$CI_REF' ==="
        glab job artifact "$CI_REF" build --path "$DL" \
            || { echo "Error: failed to download CI artifact. Check CI status or run ./build.sh locally." >&2; exit 1; }
        SRC_REPO="$DL/repo"
        [[ -d "$SRC_REPO" ]] || { echo "Error: downloaded artifact has no repo/ dir." >&2; exit 1; }
        # AWS creds: default profile (configured in ~/.aws) or explicit overrides.
        bucket="${R2_BUCKET:-flatpak-repo}"
        ep=()
        if [[ -n "${R2_ACCOUNT_ID:-}" ]]; then
            ep=(--endpoint-url "https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com")
            [[ -n "${R2_ACCESS_KEY_ID:-}" ]] && export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
            [[ -n "${R2_SECRET_ACCESS_KEY:-}" ]] && export AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
        fi
        command -v aws >/dev/null || { echo "Error: aws cli not installed (pip install awscli)." >&2; exit 1; }
        echo "=== Syncing $SRC_REPO -> R2 bucket '$bucket' ==="
        sync_args=(--delete --no-progress --cache-control "public, max-age=3600")
        [[ ${#ep[@]} -gt 0 ]] && sync_args+=("${ep[@]}")
        aws s3 sync "$SRC_REPO/" "s3://${bucket}/" "${sync_args[@]}"
        echo "Done. Serve the bucket at its public R2 URL (e.g. https://flatpak.lalaggi.xyz)."
        ;;
    codeberg)
        [[ -d "$REPO_DIR" ]] || { echo "Error: $REPO_DIR not found. Run ./build.sh first." >&2; exit 1; }
        PAGES_BRANCH="${PAGES_BRANCH:-pages}"
        WORKTREE="$SCRIPT_DIR/.publish"
        command -v rsync >/dev/null || { echo "Error: rsync is required for codeberg publishing." >&2; exit 1; }
        echo "=== Syncing ./repo -> $PAGES_BRANCH branch ==="
        if git show-ref --verify --quiet "refs/heads/$PAGES_BRANCH"; then
            git worktree add --force "$WORKTREE" "$PAGES_BRANCH"
        else
            git worktree add --force --orphan "$WORKTREE" "$PAGES_BRANCH"
        fi
        rsync -a --delete --exclude='.git' "$REPO_DIR/" "$WORKTREE/"
        ( cd "$WORKTREE"
          git add -A
          if git diff --cached --quiet; then
              echo "Nothing changed."
          else
              git commit -q -m "publish flatpak repo $(date -u +%Y-%m-%dT%H:%M:%SZ)"
              git push origin "$PAGES_BRANCH"
              echo "Pushed to $PAGES_BRANCH."
          fi
        )
        git worktree remove --force "$WORKTREE"
        echo "Codeberg Pages will serve it at https://<user>.codeberg.page/<repo>/"
        ;;
    ""|-h|--help)
        sed -n '2,12p' "$0"
        exit 1
        ;;
    *)
        echo "Unknown target: $target (use 'r2' or 'codeberg')" >&2
        exit 1
        ;;
esac
