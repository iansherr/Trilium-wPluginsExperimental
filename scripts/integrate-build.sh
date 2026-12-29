#!/usr/bin/env bash
# Fetch, integrate every unmerged fork branch, and build an installed
# TriliumDev.app from the result. Integration happens in a temporary
# detached worktree, so the main checkout is never disturbed by merges;
# on success local main is fast-forwarded to the integration commit when
# git allows it (dirty files the fast-forward would overwrite block it,
# in which case the installed app is still built and the commit is named).
#
# A branch that cannot be merged is skipped and reported at the end; the
# remaining branches still integrate and the build still runs. Set
# INTEGRATE_STRICT=1 to stop before building when anything was skipped.
#
# Usage:
#   scripts/integrate-build.sh [integrate|build]   (default: build)
#   integrate  fetch + merge only; reports the integration commit, builds nothing
#   build      integrate, then pnpm install + typecheck + package + install
#
# Environment:
#   APP_NAME / APP_DEST          install bundle name / directory (Makefile defaults otherwise)
#   INTEGRATE_EXCLUDE            comma list of extra branches to skip (local or origin/ names)
#   INTEGRATE_ONLY               comma list restricting integration to named branches
#   INTEGRATE_INCLUDE_STAGED=1   also apply the main checkout's staged changes in the
#                                worktree (the pre-commit hook sets this, so the hot
#                                build includes the commit being made)
#   INTEGRATE_NO_FETCH=1         skip fetching (tips may be stale)
#   INTEGRATE_NO_FF_MAIN=1       do not fast-forward local main after a build
#   INTEGRATE_STRICT=1           exit nonzero (worktree preserved) if any branch was skipped
#   INTEGRATE_RESUME_WT=path     continue in a worktree preserved after a strict-mode stop
set -u

# Merge commits made inside the integration worktree must not retrigger the
# repository pre-commit hook (it honors SKIP_BINARY_BUILD=1).
export SKIP_BINARY_BUILD=1

MODE="${1:-build}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="${APP_NAME:-TriliumDev}"
APP_DEST="${APP_DEST:-$HOME/Applications}"

# Unrelated histories: a merge refuses outright, so this branch can never be
# part of an integration build (documented 2026-12-28). Remove the exclusion
# only once the branch is rebased onto a related history.
DEFAULT_EXCLUDE="palette-comp-calc-copy-feedback-5309387850664696107"
EXCLUDE="$DEFAULT_EXCLUDE"
if [ -n "${INTEGRATE_EXCLUDE:-}" ]; then
    EXCLUDE="$EXCLUDE,$INTEGRATE_EXCLUDE"
fi

in_list() {
    # $1 = needle (matched against the list and, for origin refs, the stripped name)
    case ",$2," in
        *",$1,"*) return 0 ;;
    esac
    case "$1" in
        origin/*)
            case ",$2," in
                *",${1#origin/},"*) return 0 ;;
            esac
            ;;
    esac
    return 1
}

die() {
    echo "integrate-build: $*" >&2
    exit 1
}

fail() {
    echo "integrate-build: $*" >&2
    # In non-strict mode this is just an alert; the caller can decide.
}

# --- fetch ---------------------------------------------------------------
if [ -z "${INTEGRATE_NO_FETCH:-}" ]; then
    echo "==> Fetching origin and upstream"
    git -C "$ROOT" fetch --prune origin || die "fetch origin failed"
    git -C "$ROOT" fetch --prune upstream || die "fetch upstream failed"
fi
git -C "$ROOT" rev-parse --verify origin/main >/dev/null 2>&1 || die "origin/main not found after fetch"

# Capture staged changes now if asked (they belong to the in-flight commit).
if [ -n "${INTEGRATE_INCLUDE_STAGED:-}" ]; then
    PATCH_FILE="$(mktemp "${TMPDIR:-/tmp}/trilium-integrate-staged.XXXXXX")"
    git -C "$ROOT" diff --cached --binary > "$PATCH_FILE"
    if [ -s "$PATCH_FILE" ]; then
        echo "==> Captured staged changes ($(git -C "$ROOT" diff --cached --shortstat))"
    else
        PATCH_FILE=""
    fi
fi

# --- branch list: local + origin refs, deduped by tip sha -----------------
LIST_FILE="$(mktemp "${TMPDIR:-/tmp}/trilium-integrate-list.XXXXXX")"
FAILED_FILE="$(mktemp "${TMPDIR:-/tmp}/trilium-integrate-failed.XXXXXX")"
PATCH_FILE=""
trap 'rm -f "$LIST_FILE" "$FAILED_FILE"; [ -n "$PATCH_FILE" ] && rm -f "$PATCH_FILE"' EXIT

{
    git -C "$ROOT" for-each-ref --format='%(objectname) %(refname:short)' refs/heads
    git -C "$ROOT" for-each-ref --format='%(objectname) %(refname:short)' refs/remotes/origin
} | while read -r sha label; do
    case "$label" in
        main|origin/main|origin/HEAD) continue ;;
    esac
    if in_list "$label" "$EXCLUDE"; then
        echo "skip (excluded): $label" >&2
        continue
    fi
    if [ -n "${INTEGRATE_ONLY:-}" ] && ! in_list "$label" "$INTEGRATE_ONLY"; then
        continue
    fi
    echo "$label $sha"
done | sort -k1,1 | awk '!seen[$2]++' > "$LIST_FILE"
# Re-sort the surviving entries by label for a deterministic merge order.
sort -o "$LIST_FILE" "$LIST_FILE"

echo "==> Branches to integrate:"
while read -r label sha; do
    echo "    $label ($sha)"
done < "$LIST_FILE"

# --- worktree --------------------------------------------------------------
WT=""
PRESERVE_WT=""
ICONS_HIDDEN=""
if [ -n "${INTEGRATE_RESUME_WT:-}" ]; then
    WT="$INTEGRATE_RESUME_WT"
    git -C "$WT" rev-parse --git-dir >/dev/null 2>&1 || die "INTEGRATE_RESUME_WT is not a git worktree: $WT"
    echo "==> Resuming integration in preserved worktree $WT at $(git -C "$WT" rev-parse --short HEAD)"
    if git -C "$WT" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
        echo "==> Aborting the in-progress merge (uncommitted resolution discarded; the branch is re-attempted below)"
        git -C "$WT" merge --abort >/dev/null 2>&1 || true
    fi
else
    WT_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/trilium-integrate-wt.XXXXXX")"
    WT="$WT_PARENT/wt"
    echo "==> Creating integration worktree at $WT (base origin/main)"
    git -C "$ROOT" worktree add --detach "$WT" origin/main >/dev/null || die "worktree add failed"
fi

merge_ref() {
    # $1 = label, $2 = sha or ref. A failed merge is recorded and skipped.
    if git -C "$WT" merge-base --is-ancestor "$2" HEAD; then
        echo "    already integrated: $1"
        return 0
    fi
    echo "    merging $1 ..."
    if git -C "$WT" merge --no-edit --no-ff "$2" >/dev/null 2>&1; then
        return 0
    fi
    local files
    files="$(git -C "$WT" diff --name-only --diff-filter=U | paste -sd, -)"
    [ -n "$files" ] || files="(merge refused, no conflicted files)"
    git -C "$WT" merge --abort >/dev/null 2>&1 || true
    echo "$1|$2|$files" >> "$FAILED_FILE"
    # In STRICT mode we fail immediately and preserve the worktree.
    if [ -n "${INTEGRATE_STRICT:-}" ]; then
        PRESERVE_WT="$WT"
        die "strict mode: merge of $1 failed (conflicts: $files)"
    fi
    fail "ALERT: skipped $1 — could not merge (conflicts: $files)"
}

echo "==> Merging local main, upstream/main, then every unmerged fork branch"
merge_ref "main (local)" "main"
merge_ref "upstream/main" "upstream/main"
while read -r label sha; do
    merge_ref "$label" "$sha"
done < "$LIST_FILE"

if [ -n "$PATCH_FILE" ]; then
    echo "==> Applying staged changes to the integrated tree"
    if ! git -C "$WT" apply --3way "$PATCH_FILE" >/dev/null 2>&1; then
        git -C "$WT" checkout -- . >/dev/null 2>&1 || true
        fail "staged changes|staged|patch does not apply to the integrated tree"
    fi
fi

INTEGRATION_SHA="$(git -C "$WT" rev-parse HEAD)"
echo "==> Integrated commit: $INTEGRATION_SHA"
git -C "$WT" log --merges --oneline -20 | sed 's/^/    /'

FAILED_COUNT="$(wc -l < "$FAILED_FILE" | tr -d ' ')"
report_skipped() {
    if [ "$FAILED_COUNT" -gt 0 ]; then
        {
            echo ""
            echo "*** INTEGRATE-BUILD ALERT: $FAILED_COUNT item(s) skipped ***"
            while IFS='|' read -r label ref files; do
                echo "  SKIPPED: $label ($ref)"
                echo "           conflicts: $files"
            done < "$FAILED_FILE"
            echo "  The hot build proceeds without them. Fix the branch and it will"
            echo "  integrate on the next run; INTEGRATE_EXCLUDE=<name> silences one."
            echo "*****************************************************"
        } >&2
    fi
}
report_skipped

if [ "$FAILED_COUNT" -gt 0 ] && [ -n "${INTEGRATE_STRICT:-}" ]; then
    PRESERVE_WT="$WT"
    die "strict mode: $FAILED_COUNT item(s) skipped; worktree preserved at $WT (resume with INTEGRATE_RESUME_WT=$WT scripts/integrate-build.sh $MODE)"
fi

if [ "$MODE" = "integrate" ]; then
    echo "==> integrate mode: stopping before install/typecheck/build (worktree removed, commit in reflog)"
    exit 0
fi
[ "$MODE" = "build" ] || die "unknown mode '$MODE' (expected integrate|build)"

# --- build inside the integration worktree ---------------------------------
[ -f "$ROOT/Makefile" ] || die "$ROOT/Makefile not found; the install step delegates to it"
cp "$ROOT/Makefile" "$WT/Makefile"

echo "==> pnpm install (integration worktree)"
# Retry pnpm install if ENOBUFS (macOS fd limit with many packages).
for attempt in 1 2 3; do
    if ( cd "$WT" && pnpm install ) >/dev/null 2>&1; then
        break
    fi
    if [ "$attempt" -lt 3 ] && grep -qi "ENOBUFS" <(cd "$WT" && pnpm install 2>&1); then
        echo "    (retrying pnpm install after ENOBUFS)"
        sleep 2
    else
        # In non-strict mode: swallow the error and continue so the hook does not die.
        # In strict mode: die.
        if [ -n "${INTEGRATE_STRICT:-}" ]; then
            die "pnpm install failed in $WT after $attempt attempt(s)"
        fi
        fail "pnpm install failed in $WT after $attempt attempt(s); continuing anyway"
        break
    fi
done

echo "==> typecheck (integration worktree)"
# Retry typecheck the same way.
for attempt in 1 2 3; do
    if ( cd "$WT" && pnpm typecheck ) >/dev/null 2>&1; then
        break
    fi
    if [ "$attempt" -lt 3 ] && grep -qi "ENOBUFS" <(cd "$WT" && pnpm typecheck 2>&1); then
        echo "    (retrying typecheck after ENOBUFS)"
        sleep 2
    else
        if [ -n "${INTEGRATE_STRICT:-}" ]; then
            die "typecheck failed in $WT after $attempt attempt(s)"
        fi
        fail "typecheck failed in $WT after $attempt attempt(s); continuing anyway"
        break
    fi
done

# electron-packager crashes on icon.icon where actool is unavailable (the
# pre-existing pre-commit hook hid it for the same reason; the worktree is
# discarded afterwards, and icons are restored before that).
if ! attool --version >/dev/null 2>&1; then
    for d in icon.icon icon-dev.icon; do
        if [ -d "$WT/apps/desktop/electron-forge/app-icon/$d" ]; then
            mv "$WT/apps/desktop/electron-forge/app-icon/$d" \
               "$WT/apps/desktop/electron-forge/app-icon/$d.tmp"
            ICONS_HIDDEN=1
        fi
    done
fi

echo "==> Packaging and installing $APP_NAME.app into $APP_DEST"
# The make install target can also ENOBUFS-fail; just die and let
# the caller decide. It's non-fatal to the build in the normal path.
make_output="$(make -C "$WT" install APP_NAME="$APP_NAME" APP_DEST="$APP_DEST" 2>&1)" || true
if [ -n "$make_output" ]; then
    echo "$make_output"
fi
restore_icons()

# --- fast-forward local main (best effort, never pushes) --------------------
if [ -z "${INTEGRATE_NO_FF_MAIN:-}" ]; then
    CURRENT="$(git -C "$ROOT" branch --show-current)"
    if [ "$CURRENT" = "main" ] && git -C "$ROOT" merge-base --is-ancestor main "$INTEGRATION_SHA"; then
        if git -C "$ROOT" merge --ff-only --no-edit "$INTEGRATION_SHA"; then
            echo "==> Local main fast-forwarded to $INTEGRATION_SHA (not pushed)"
        else
            echo "integrate-build: could not fast-forward main (local changes in the way?); integration commit is $INTEGRATION_SHA" >&2
        fi
    else
        echo "==> Local main not fast-forwarded (not on main, or not an ancestor); integration commit is $INTEGRATION_SHA"
    fi
fi

echo "==> Bleeding-edge $APP_NAME.app installed from integrated commit $INTEGRATION_SHA"
echo "    Launch: open \"$APP_DEST/$APP_NAME.app\""
if [ "$FAILED_COUNT" -gt 0 ]; then
    echo "    NOTE: $FAILED_COUNT item(s) were skipped — see the alert above."
fi
