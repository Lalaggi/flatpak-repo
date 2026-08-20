#!/usr/bin/env bash
# Upload the built ./repo directory to a static host.
#
# Targets:
#   ./publish.sh r2        Publish to Cloudflare R2 (recommended — reliable, cheap)
#   ./publish.sh codeberg   Publish to a Codeberg Pages "pages" branch of this repo
#
# Nothing here builds anything — run ./build.sh first.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$SCRIPT_DIR/repo"

[[ -d "$REPO_DIR" ]] || { echo "Error: $REPO_DIR not found. Run ./build.sh first." >&2; exit 1; }

target="${1:-}"
case "$target" in
    r2)
        : "${R2_ACCOUNT_ID:?set R2_ACCOUNT_ID (Cloudflare account ID)}"
        : "${R2_BUCKET:?set R2_BUCKET (R2 bucket name)}"
        : "${R2_ACCESS_KEY_ID:?set R2_ACCESS_KEY_ID}"
        : "${R2_SECRET_ACCESS_KEY:?set R2_SECRET_ACCESS_KEY}"
        endpoint="https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com"
        export AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
        export AWS_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
        command -v aws >/dev/null || { echo "Error: aws cli not installed (pip install awscli)." >&2; exit 1; }
        echo "=== Syncing ./repo -> R2 bucket $R2_BUCKET ==="
        aws s3 sync "$REPO_DIR/" "s3://${R2_BUCKET}/" \
            --endpoint-url "$endpoint" \
            --delete \
            --cache-control "public, max-age=3600"
        echo "Done. Point a Cloudflare DNS record at this R2 bucket and enable public access."
        ;;
    codeberg)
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
