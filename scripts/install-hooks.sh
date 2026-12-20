#!/usr/bin/env bash
# Install git hooks for this project.
#
# Run this once after `new-project` (or after cloning):
#   ./scripts/install-hooks.sh
#
# Hooks installed:
#   pre-commit  — blocks main commits; runs format check; auto-exports
#                 chainlink issues + deciduous graph; backs up DBs to S3
#   pre-push    — blocks main pushes; runs full lint + tests
#   pre-merge-commit — blocks merge commits on main
#
# This file is a TEMPLATE. Customize the language-specific quality gates
# (search "CUSTOMIZE" in the heredocs below) for your project's stack.

set -e

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Resolve the shared hooks directory. In a regular repo `--git-common-dir`
# returns `.git` (relative to REPO_ROOT); in a git worktree it returns the
# absolute path to the primary checkout's `.git` (worktrees share hooks
# with the primary). Either way, `cd + pwd -P` normalizes to an absolute
# path so the rest of the script works regardless of cwd.
#
# The assignment lives inside an `if` conditional so `set -e` doesn't
# abort us on a failed `git rev-parse` before we get a chance to print
# the friendly "not a git repo" error. Both the exit-nonzero case and
# the succeeded-but-empty case land in the same branch.
if ! _common_gitdir="$(cd "$REPO_ROOT" && git rev-parse --git-common-dir 2>/dev/null)" || [ -z "$_common_gitdir" ]; then
    echo "❌ Not inside a git repository ($REPO_ROOT). Run 'git init' first."
    exit 1
fi
HOOKS_DIR="$(cd "$REPO_ROOT" && cd "$_common_gitdir" && pwd -P)/hooks"

# If core.hooksPath is set, git ignores $GIT_COMMON_DIR/hooks entirely —
# everything this script installs would be silently dead. Say so instead
# of printing a success message for hooks that will never run.
# Test for the key's PRESENCE via exit code, not for a non-empty value:
# `core.hooksPath=` (set but empty) still overrides — git resolves it to
# `./` — while `git config --get` prints an empty string for it.
# The per-clone setup further down (.gitignore.local, merge driver) doesn't
# depend on where hooks live, so it still runs; only writing the hooks is
# skipped, and the script exits non-zero at the end.
HOOKS_DEAD=""
if _hooks_path="$(cd "$REPO_ROOT" && git config --get core.hooksPath 2>/dev/null)"; then
    HOOKS_DEAD="⚠️  core.hooksPath is set to '${_hooks_path:-(empty)}' — git will NOT read $HOOKS_DIR.
    Unset it (git config --unset core.hooksPath) or install these hooks there instead."
    echo "$HOOKS_DEAD"
    echo "    Skipping the hooks; still doing the per-clone setup."
fi

PROJECT_NAME="$(basename "$REPO_ROOT")"

if [ -z "$HOOKS_DEAD" ]; then
if [ ! -d "$HOOKS_DIR" ]; then
    echo "❌ $HOOKS_DIR does not exist. Corrupted git repo?"
    exit 1
fi

echo "Installing $PROJECT_NAME git hooks..."

# ── pre-commit ───────────────────────────────────────────────────────

cat > "$HOOKS_DIR/pre-commit" << 'HOOK'
#!/usr/bin/env bash
# pre-commit hook
#
# Rules:
#   1. Block commits directly to main (use a feature branch + PR)
#   2. Run language-specific format check on staged files
#   3. Always: export chainlink issues (chainlink projects only) + sync
#      deciduous graph into the commit
#   4. Always: upload the .db files to S3-compatible storage (if configured):
#      deciduous always, chainlink's issues.db only when the tracker is chainlink
#
# Bypass (emergency only, by hand): git commit --no-verify. Claude Code
# sessions are denied it (permissions.deny in .claude/settings.json).

set -e

REPO_ROOT="$(git rev-parse --show-toplevel)"

# Load .env safely — handles quoted values, export prefixes, special chars.
# Does NOT execute the file as bash; parses key=value line by line.
_load_env() {
    local line key value
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^[[:space:]]*# ]] && continue        # skip comments
        [[ -z "${line//[[:space:]]/}" ]] && continue        # skip blank lines
        line="${line#export }"                               # strip leading 'export '
        [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"
        value="${value%\"}" ; value="${value#\"}"            # strip surrounding double quotes
        value="${value%\'}" ; value="${value#\'}"            # strip surrounding single quotes
        export "$key=$value"
    done < "$1"
}
if [ -f "$REPO_ROOT/.env" ]; then
    _load_env "$REPO_ROOT/.env"
fi

# Which issue tracker this project uses: "tracker" in .project-template.json,
# or chainlink when that file is missing (projects from before the setting).
# A file python3 can't read gives "unknown", which skips the chainlink steps.
_tracker() {
    local cfg="$1/.project-template.json"
    [ -f "$cfg" ] || { echo chainlink; return; }
    python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("tracker") or "chainlink")' "$cfg" 2>/dev/null \
        || echo unknown
}
TRACKER="$(_tracker "$REPO_ROOT")"
if [ "$TRACKER" = unknown ]; then
    echo "⚠️  .project-template.json isn't readable JSON — skipping the chainlink steps"
fi

# ── 1. Block commits to main ─────────────────────────────────────────
CURRENT_BRANCH=$(git branch --show-current)
if [ "$CURRENT_BRANCH" = "main" ]; then
    echo ""
    echo "❌ Direct commits to main are not allowed."
    echo "   Create a feature branch: git checkout -b feat/your-feature"
    echo ""
    exit 1
fi

# ── 2. Language-specific format gate ─────────────────────────────────
# CUSTOMIZE: add/remove language gates as your project's stack requires.
# Each gate is fast (format-check only, no clippy/tsc/etc).

# Rust: cargo fmt --check
if [ -f "$REPO_ROOT/Cargo.toml" ]; then
    RUST_FILES=$(git diff --cached --name-only --diff-filter=ACMR | grep -E '\.(rs|toml)$' || true)
    if [ -n "$RUST_FILES" ]; then
        echo "🔍 Pre-commit: cargo fmt --check..."
        if ! (cd "$REPO_ROOT" && cargo fmt --check 2>/dev/null); then
            echo ""
            echo "❌ Rust code is not formatted. Run: cargo fmt"
            echo ""
            exit 1
        fi
        echo "✅ Rust formatting OK"
    fi
fi

# Node/TS: prettier --check (if .prettierrc* present)
if [ -f "$REPO_ROOT/package.json" ] && ls "$REPO_ROOT"/.prettierrc* >/dev/null 2>&1; then
    # Read staged files into an array (via while+append, portable to bash
    # 3.2 on macOS — no mapfile) then splat with "${JS_FILES[@]}". Using
    # $JS_FILES unquoted would word-split filenames with spaces or shell
    # metachars into bogus prettier args.
    JS_FILES=()
    while IFS= read -r _f; do
        [ -n "$_f" ] && JS_FILES+=("$_f")
    done < <(git diff --cached --name-only --diff-filter=ACMR | grep -E '\.(js|ts|tsx|jsx|mjs|cjs|json|md|yml|yaml)$' || true)
    if [ ${#JS_FILES[@]} -gt 0 ]; then
        echo "🔍 Pre-commit: prettier --check..."
        if ! (cd "$REPO_ROOT" && npx prettier --check "${JS_FILES[@]}" 2>/dev/null); then
            echo ""
            echo "❌ Files not formatted. Run: npx prettier --write ."
            echo ""
            exit 1
        fi
        echo "✅ JS/TS formatting OK"
    fi
fi

# Python: ruff format --check (if pyproject.toml or ruff.toml present)
if [ -f "$REPO_ROOT/pyproject.toml" ] || [ -f "$REPO_ROOT/ruff.toml" ]; then
    # See JS_FILES note above — same word-splitting hazard, same fix.
    PY_FILES=()
    while IFS= read -r _f; do
        [ -n "$_f" ] && PY_FILES+=("$_f")
    done < <(git diff --cached --name-only --diff-filter=ACMR | grep -E '\.py$' || true)
    if [ ${#PY_FILES[@]} -gt 0 ] && command -v ruff &>/dev/null; then
        echo "🔍 Pre-commit: ruff format --check..."
        if ! (cd "$REPO_ROOT" && ruff format --check "${PY_FILES[@]}" 2>/dev/null); then
            echo ""
            echo "❌ Python code is not formatted. Run: ruff format ."
            echo ""
            exit 1
        fi
        echo "✅ Python formatting OK"
    fi
fi

# ── Helper: skip an export add if it would clobber committed content ─
# When a worktree lacks the underlying .db source (e.g. a fresh clone,
# cloud sandbox, or ephemeral worktree), running `chainlink export` /
# `deciduous sync` produces a valid-shape but *empty* JSON. Adding that
# to the commit silently overwrites HEAD's rich version. This helper
# compares the item count at $2 (e.g. "issues", "nodes") between the
# fresh file and HEAD — if fresh has 0 but HEAD has some, we treat it
# as a worktree without state and preserve HEAD's version.
#
# Args: $1 = repo-relative path, $2 = top-level JSON key (list-typed)
# Returns 0 (true) if adding would clobber; 1 (false) if safe to add; 2 if
# the export is empty or invalid and either HEAD doesn't track the file at
# all or the index doesn't have it (untracked, or `git rm`'d): nothing worth
# committing, so leave it unstaged (a project whose main has no exports yet
# would otherwise get empty ones in every PR, and a `git rm` of committed
# empty exports would be undone by the regenerated copies).
# Requires python3; degrades to always-safe-to-add if python3 missing.
_would_clobber() {
    # $1 = path, $2 = the list to count: a top-level key, or "." when the
    # whole document is the list (git-history.json).
    local path="$1" key="$2"
    [ -f "$REPO_ROOT/$path" ] || return 1  # nothing to add anyway
    command -v python3 >/dev/null 2>&1 || return 1

    # NB: using `python3 -c '...'` (not `python3 - <<HEREDOC`) so that
    # stdin stays available for the piped `git show` in the second call.
    # A heredoc on `python3 -` would clobber the pipe.
    #
    # fresh_count semantics:
    #   >0  → fresh export has content, safe to add
    #    0  → fresh export is a valid-shape but empty JSON (worktree may
    #         lack the .db source) → check HEAD before deciding
    #   -1  → fresh file is unreadable, malformed, truncated, or otherwise
    #         invalid — the `except Exception` catches any load / decode /
    #         type failure. Treat the same as 0: check HEAD; if HEAD has
    #         real content, preserve it rather than committing garbage on
    #         top of it.
    local fresh_count committed_count
    fresh_count=$(python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    v = d if sys.argv[2] == "." else d.get(sys.argv[2], [])
    print(len(v) if isinstance(v, list) else 0)
except Exception:
    print(-1)
' "$REPO_ROOT/$path" "$key" 2>/dev/null || echo -1)

    # Fresh has verifiable content → safe to add.
    if [ "$fresh_count" != "0" ] && [ "$fresh_count" != "-1" ]; then
        return 1
    fi
    # Not in the index: the user removed it (or never added it). An empty
    # regenerated copy is no reason to put it back.
    git cat-file -e ":$path" 2>/dev/null || return 2
    git cat-file -e "HEAD:$path" 2>/dev/null || return 2

    committed_count=$(git show "HEAD:$path" 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    v = d if sys.argv[1] == "." else d.get(sys.argv[1], [])
    print(len(v) if isinstance(v, list) else 0)
except Exception:
    print(-1)
' "$key" 2>/dev/null || echo -1)

    # HEAD empty, missing, or itself unparseable → nothing to preserve.
    # (`committed_count -le 0` matches both 0 and -1, and -eq'ing against a
    #  potentially-empty string is why the `${committed_count:-0}` default.)
    if ! [ "${committed_count:-0}" -gt 0 ] 2>/dev/null; then
        return 1
    fi

    # Would clobber (either fresh is empty-but-valid, or fresh is
    # invalid/unreadable and we refuse to overwrite HEAD with
    # unverifiable data). Restore working tree so the file that lands
    # matches HEAD.
    git checkout HEAD -- "$path" 2>/dev/null || true
    return 0
}

# Remove `$1` from the index if the staged copy's list (`$2`, as in
# _would_clobber) is empty or unreadable. `-f`: the staged copy may differ
# from the regenerated file (whitespace), which plain `rm --cached` refuses.
_unstage_if_empty() {
    local path="$1" key="$2" staged
    git cat-file -e ":$path" 2>/dev/null || return 0
    staged=$(git show ":$path" 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    v = d if sys.argv[1] == "." else d.get(sys.argv[1], [])
    print(len(v) if isinstance(v, list) else 0)
except Exception:
    print(0)
' "$key" 2>/dev/null || echo 0)
    if [ "${staged:-0}" = 0 ]; then
        git rm --cached -f --quiet -- "$path" >/dev/null 2>&1 || true
    fi
}

# ── 3. Export chainlink issues ───────────────────────────────────────
if [ "$TRACKER" != chainlink ]; then
    : # Jira (or unknown) tracker: no chainlink export. Jira is the record.
elif ! echo "📦 Pre-commit: exporting chainlink issues..."; then
    :
elif (cd "$REPO_ROOT" && chainlink export --format json -o .chainlink/issues-export.json 2>/dev/null); then
    # The export is a regenerated artifact and .gitignore lists it. It is
    # deliberately NOT committed (ADR 0005): the authoritative issue records
    # are .chainlink/issues.db, which step 5 below backs up to R2 on every
    # commit. Committing the export made every branch integration conflict
    # on churned JSON, and the record-level merge driver that used to paper
    # over that was one more moving part downstream projects had to carry.
    #
    # `git check-ignore --no-index` asks "do the ignore rules cover this?"
    # rather than "is it tracked?", so the answer stays correct even if the
    # file is re-added to the index by accident. No _would_clobber guard
    # here, unlike the graph-data.json branch below — that guard protects a
    # COMMITTED file from being overwritten by an empty export, and this
    # file is not committed.
    if (cd "$REPO_ROOT" && git check-ignore -q --no-index .chainlink/issues-export.json); then
        # A project generated before ADR 0005 still has the export in its
        # index; the ignore rule alone does not untrack it, so it would sit
        # there with stale content forever. Say so once per commit rather
        # than silently editing the index — the fix is a one-line command.
        if (cd "$REPO_ROOT" && git ls-files --error-unmatch .chainlink/issues-export.json >/dev/null 2>&1); then
            echo "⚠️  .chainlink/issues-export.json is gitignored but still tracked — untrack it once with:"
            echo "      git rm --cached .chainlink/issues-export.json"
        fi
        echo "✅ Chainlink issues exported (gitignored — not staged)"
    else
        # The template-managed .gitignore always carries this rule, so
        # reaching here means the project's ignore rules were edited or
        # the file was renamed. Never stage regardless — staging is the
        # behaviour ADR 0005 removed — and say why. Non-blocking, like
        # every other step in this hook.
        echo "⚠️  .chainlink/issues-export.json is NOT gitignored — not staging it (ADR 0005)."
        echo "      Restore the '.chainlink/issues-export.json' line in .gitignore."
    fi
else
    echo "⚠️  Chainlink export failed (non-blocking)"
fi

# ── 4. Sync deciduous decision graph ────────────────────────────────
echo "📦 Pre-commit: syncing decision graph..."
if (cd "$REPO_ROOT" && deciduous sync 2>/dev/null); then
    if [ -f "$REPO_ROOT/docs/graph-data.json" ]; then
        _rc=0; _would_clobber "docs/graph-data.json" "nodes" || _rc=$?
        case $_rc in
            0) echo "⚠️  Skipping graph-data.json: fresh export empty or invalid but HEAD has content (worktree may lack .deciduous/deciduous.db, or the export was truncated/corrupt). Committed version preserved." ;;
            2) # Also undo a `git add -A` that staged it since (when HEAD has no copy),
               # if what's staged is empty too; staged real content stays.
               _unstage_if_empty "docs/graph-data.json" "nodes"
               echo "⏭️  Not staging graph-data.json: the export is empty and the file isn't committed yet (or was removed from the index)." ;;
            *) git add docs/graph-data.json ;;
        esac
    fi
    # git-history.json is derived from git log, not from .deciduous state,
    # so it's not at clobber risk in an empty-state worktree.
    if [ -f "$REPO_ROOT/docs/git-history.json" ]; then
        _rc=0; _would_clobber "docs/git-history.json" "." || _rc=$?
        case $_rc in
            0) echo "⚠️  Skipping git-history.json: fresh export empty or invalid but HEAD has content (worktree may lack .deciduous/deciduous.db). Committed version preserved." ;;
            2) # Also undo a `git add -A` that staged it since (when HEAD has no copy),
               # if what's staged is empty too; staged real content stays.
               _unstage_if_empty "docs/git-history.json" "."
               echo "⏭️  Not staging git-history.json: the export is empty and the file isn't committed yet (or was removed from the index)." ;;
            *) git add docs/git-history.json ;;
        esac
    fi
    echo "✅ Decision graph synced"
else
    echo "⚠️  Deciduous sync failed (non-blocking)"
fi

# ── 5. Upload DBs to S3-compatible blob storage ─────────────────────
# A claude.ai cloud session's DBs start empty and never sync back (see the
# template CLAUDE.md), so uploading them would overwrite the real backup —
# even when the cloud environment happens to hold the credentials.
if [ "$CLAUDE_CODE_REMOTE" = "true" ]; then
    echo "⏭️  Cloud session: not backing up databases (cloud DBs never sync back)"
elif [ -n "$BACKUP_S3_BUCKET" ] && [ -n "$BACKUP_S3_ACCESS_KEY_ID" ] && [ -n "$BACKUP_S3_SECRET_ACCESS_KEY" ] && [ -n "$BACKUP_S3_ENDPOINT" ]; then
    if ! command -v aws &>/dev/null; then
        echo "⚠️  Backup configured but aws CLI not found — skipping (run: brew install awscli)"
    else
    echo "☁️  Pre-commit: backing up databases to $BACKUP_S3_BUCKET..."
    ENDPOINT=(--endpoint-url "$BACKUP_S3_ENDPOINT" --region "${BACKUP_S3_REGION:-auto}")

    export AWS_ACCESS_KEY_ID="$BACKUP_S3_ACCESS_KEY_ID"
    export AWS_SECRET_ACCESS_KEY="$BACKUP_S3_SECRET_ACCESS_KEY"
    # BACKUP_S3_PREFIX (set by `new-project --finish` on a second machine
    # sharing the bucket) keeps each machine's objects apart.
    S3="s3://$BACKUP_S3_BUCKET${BACKUP_S3_PREFIX:+/${BACKUP_S3_PREFIX%/}}"

    BACKUP_OK=true

    # In a linked worktree (a Sesh session, `git worktree add`), back up a
    # DB only when it's a symlink to the primary checkout's own DB (see
    # scripts/link-shared-dbs.sh). A real file there is a worktree-local
    # copy — often one chainlink/deciduous just created empty — and it, or
    # a link to any other DB, would overwrite the real backup. The primary
    # is found and verified the same way link-shared-dbs.sh does it.
    _git_in() { (cd "$1" && unset $(git rev-parse --local-env-vars) && git rev-parse --path-format=absolute "${@:2}") 2>/dev/null; }
    _common_dir="$(_git_in "$REPO_ROOT" --git-common-dir)"
    _linked=false
    _primary=""
    if [ "$(_git_in "$REPO_ROOT" --git-dir)" != "$_common_dir" ]; then
        _linked=true
        for _candidate in "${SESH_ROOT_PATH:-}" "$(dirname "$_common_dir")"; do
            [ -n "$_candidate" ] && [ -d "$_candidate" ] || continue
            _top="$(_git_in "$_candidate" --show-toplevel)" || continue
            if [ -n "$_top" ] && [ "$(_git_in "$_top" --git-dir)" = "$_common_dir" ]; then
                _primary="$_top"
                break
            fi
        done
    fi
    # The file behind $1, through a linked file or a linked folder (Sesh
    # setups link either). Best effort: what can't be resolved stays as is.
    _real_path() {
        local p="$1" t d n=0
        while [ -L "$p" ] && [ $n -lt 40 ]; do
            t="$(readlink "$p")"
            case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
            n=$((n + 1))
        done
        d="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || { echo "$p"; return; }
        echo "$d/$(basename "$p")"
    }
    _backup_db() {
        [ -f "$REPO_ROOT/$1" ] || return 1
        [ "$_linked" = true ] || return 0
        if [ -n "$_primary" ] && [ -f "$_primary/$1" ] \
            && [ "$(_real_path "$REPO_ROOT/$1")" = "$(_real_path "$_primary/$1")" ]; then
            return 0
        fi
        echo "  ⚠️  Skipping $1: not a link to the primary checkout's DB (run scripts/link-shared-dbs.sh)"
        return 1
    }

    # R2 has no bucket versioning, so `$S3/<name>.db` alone is a single
    # object every commit overwrites. Two guards make up for it:
    #   1. Every upload also writes history/<name>-<UTC stamp>-<pid>.db, so
    #      older copies survive (restore one with restore-dbs.sh --from).
    #   2. A DB with under half the rows of the last backup (recorded in
    #      `$S3/<name>.db.rows`) isn't uploaded: that's what a destroyed DB
    #      that chainlink/deciduous silently recreated looks like, and
    #      uploading it would overwrite the copy you'd restore from. An
    #      intended shrink goes through with BACKUP_ALLOW_SHRINK=1.
    # With sqlite3, the rows are counted in a `.backup` snapshot and that
    # same snapshot is uploaded, so the count describes the bytes that land
    # (the live DB can change in between, and a plain copy of a DB mid-write
    # can be torn).
    # Without sqlite3 the guard fails open: the live file is uploaded and
    # the row check skipped (and the stored count dropped, since it no
    # longer describes the backup).
    # Otherwise it fails closed: a DB sqlite3 can't snapshot or count
    # (corrupt, or not a DB) or a stored count that can't be read (anything
    # but "not found") skips the upload, so a bad DB never replaces a good
    # backup. A failed history copy doesn't fail the backup.
    BACKUP_STAMP="$(date -u +%Y%m%dT%H%M%SZ)-$$"
    _rows() {  # $1 = db, $2 = table → row count; nothing without sqlite3; fails if the query does
        command -v sqlite3 &>/dev/null || return 0
        local out
        out=$(sqlite3 "$1" "SELECT COUNT(*) FROM $2;" 2>/dev/null) || return 1
        out=$(printf '%s' "$out" | tr -dc '0-9')
        [ -n "$out" ] || return 1
        echo "$out"
    }
    # _upload_db only owns the snapshot's temp file, so every return path
    # of _upload_snapshot cleans it up.
    _upload_db() {  # $1 = path under REPO_ROOT, $2 = object name, $3 = table
        local snap rc=0
        if ! snap="$(mktemp)"; then
            echo "  ⚠️  $2.db: couldn't create a temp file for its snapshot — not uploading (non-blocking)"
            return 1
        fi
        _upload_snapshot "$1" "$2" "$3" "$snap" || rc=$?
        rm -f "$snap"
        return $rc
    }
    _upload_snapshot() {  # $1-$3 as _upload_db, $4 = temp file for the snapshot
        local src="$REPO_ROOT/$1" name="$2" snap="$4" up="$REPO_ROOT/$1" rows="" prev tmp err shrink=false rc=0
        if command -v sqlite3 &>/dev/null; then
            # `.backup` goes through SQLite's locking, so it's consistent
            # even if chainlink/deciduous is writing right now.
            if sqlite3 "$src" ".backup '$snap'" >/dev/null 2>&1; then
                up="$snap"
            fi
            if [ "$up" != "$snap" ] || ! rows=$(_rows "$snap" "$3"); then
                if [ "${BACKUP_ALLOW_SHRINK:-}" != 1 ]; then
                    echo "  🛑 sqlite3 can't count $name.db's $3 rows — refusing to overwrite the backup with it."
                    echo "     It may be corrupt. Check it, restore it (scripts/restore-dbs.sh), or if it's fine:"
                    echo "     BACKUP_ALLOW_SHRINK=1 git commit ..."
                    return 1
                fi
                rows=""
            fi
        fi
        tmp="$(mktemp)"; err="$(mktemp)"
        # Only the CLI's own missing-object status means "no count yet";
        # any other failure (a 404 in an endpoint URL included) is a failure.
        if aws s3 cp "$S3/$name.db.rows" - "${ENDPOINT[@]}" >"$tmp" 2>"$err"; then
            prev=$(tr -dc '0-9' <"$tmp")
        elif grep -qE 'An error occurred \((404|NoSuchKey)\) when calling the [A-Za-z]+ operation' "$err"; then
            prev=""  # no count stored yet: nothing to compare against
        else
            rm -f "$tmp" "$err"
            echo "  ⚠️  $name.db's last row count couldn't be read — not uploading (non-blocking)"
            return 1
        fi
        rm -f "$tmp" "$err"
        if [ -n "$rows" ] && [ -n "$prev" ] && [ "$prev" -ge 4 ] && [ $((rows * 2)) -lt "$prev" ] \
            && [ "${BACKUP_ALLOW_SHRINK:-}" != 1 ]; then
            echo "  🛑 $name.db has $rows rows; the last backup had $prev — refusing to overwrite it."
            echo "     A DB that suddenly lost most of its rows was usually destroyed and recreated"
            echo "     empty. Restore it (scripts/restore-dbs.sh), or if the shrink is intended:"
            echo "     BACKUP_ALLOW_SHRINK=1 git commit ..."
            return 1
        fi
        # The stored count must never sit below the DB it describes: a stale
        # lower count would let a later, shrunken DB past the guard. So:
        #   - Not a shrink: the count goes first (a higher count is only
        #     stricter). If it can't be saved (or, without sqlite3, the stale
        #     one can't be dropped), skip the upload. If the DB upload then
        #     fails, put back the count that matches the backup still there
        #     (or drop it if there was none).
        #   - A shrink: the DB goes first and the lower count after it, so a
        #     crash in between leaves the old, higher count in place.
        if [ -n "$rows" ] && [ -n "$prev" ] && [ "$rows" -lt "$prev" ]; then
            shrink=true
        elif [ -n "$rows" ]; then
            if ! printf '%s\n' "$rows" | aws s3 cp - "$S3/$name.db.rows" "${ENDPOINT[@]}" --quiet 2>&1; then
                echo "  ⚠️  $name.db row count couldn't be saved — not uploading (non-blocking)"
                return 1
            fi
        elif ! aws s3 rm "$S3/$name.db.rows" "${ENDPOINT[@]}" --quiet 2>&1; then
            echo "  ⚠️  $name.db's old row count couldn't be cleared — not uploading (non-blocking)"
            return 1
        fi
        if ! aws s3 cp "$up" "$S3/$name.db" "${ENDPOINT[@]}" --quiet 2>&1; then
            echo "  ⚠️  $name.db upload failed (non-blocking)"
            if [ "$shrink" = true ]; then
                :  # the count wasn't touched
            elif [ -n "$prev" ]; then
                printf '%s\n' "$prev" | aws s3 cp - "$S3/$name.db.rows" "${ENDPOINT[@]}" --quiet 2>&1 \
                    || echo "  ⚠️  $name.db row count couldn't be restored to $prev — the next guard check may be off"
            else
                aws s3 rm "$S3/$name.db.rows" "${ENDPOINT[@]}" --quiet 2>&1 || true
            fi
            return 1
        fi
        if [ "$shrink" = true ] && ! printf '%s\n' "$rows" | aws s3 cp - "$S3/$name.db.rows" "${ENDPOINT[@]}" --quiet 2>&1; then
            # Still the old, higher count: stricter, never looser.
            echo "  ⚠️  $name.db row count couldn't be lowered to $rows (still $prev) — the next commit may need BACKUP_ALLOW_SHRINK=1"
            rc=1
        fi
        aws s3 cp "$up" "$S3/history/$name-$BACKUP_STAMP.db" "${ENDPOINT[@]}" --quiet 2>&1 \
            || echo "  ⚠️  $name.db history copy failed (non-blocking)"
        echo "  ✅ $name.db → ${S3#s3://} (+ history/$name-$BACKUP_STAMP.db)"
        return $rc
    }

    # Jira projects stop backing up issues.db: Jira is the record, and the
    # file left on disk after the move must not trip the shrink guard.
    if [ "$TRACKER" = chainlink ] && _backup_db .chainlink/issues.db; then
        _upload_db .chainlink/issues.db issues issues || BACKUP_OK=false
    fi

    if _backup_db .deciduous/deciduous.db; then
        _upload_db .deciduous/deciduous.db deciduous decision_nodes || BACKUP_OK=false
    fi

    if [ "$BACKUP_OK" = true ]; then
        echo "✅ Backup complete"
    fi
    fi  # end aws CLI check
else
    echo "⏭️  Backup not configured (set BACKUP_S3_* vars in .env)"
fi

echo "✅ Pre-commit: all checks passed."
HOOK

chmod +x "$HOOKS_DIR/pre-commit"
echo "  ✓ pre-commit"

# ── pre-push ─────────────────────────────────────────────────────────

cat > "$HOOKS_DIR/pre-push" << 'HOOK'
#!/usr/bin/env bash
# pre-push hook
#
# Rules:
#   1. Block pushes to main (PRs only — GitHub enforces this too, but belt+suspenders)
#   2. Run full lint + tests for changed files in commits being pushed
#
# Bypass (emergency only, by hand): git push --no-verify. Claude Code
# sessions are denied it (permissions.deny in .claude/settings.json).

set -e

REMOTE="$1"
REPO_ROOT="$(git rev-parse --show-toplevel)"

# Tests below run without the project's runtime environment (test binaries
# don't load .env). Variables they need go in `.hookenv` — untracked,
# KEY=value lines, parsed (not executed) like .env.
if [ -f "$REPO_ROOT/.hookenv" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        line="${line#export }"
        [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
        value="${BASH_REMATCH[2]}"
        value="${value%\"}" ; value="${value#\"}"
        value="${value%\'}" ; value="${value#\'}"
        export "${BASH_REMATCH[1]}=$value"
    done < "$REPO_ROOT/.hookenv"
fi

# ── 1. Block pushes to main ──────────────────────────────────────────
# Git passes push targets on stdin: <local_ref> <local_sha> <remote_ref> <remote_sha>
while read local_ref local_sha remote_ref remote_sha; do
    if [ "$remote_ref" = "refs/heads/main" ]; then
        echo ""
        echo "❌ Direct push to main is not allowed. Open a pull request instead."
        echo ""
        exit 1
    fi
done

# ── 2. Determine changed files vs the remote ─────────────────────────
CURRENT_BRANCH=$(git branch --show-current)
# --verify: for a branch not on the remote yet, a bare rev-parse still
# prints the name, which made CHANGED empty and skipped every gate below.
REMOTE_REF=$(git rev-parse --verify --quiet "$REMOTE/$CURRENT_BRANCH" || echo "")

if [ -n "$REMOTE_REF" ]; then
    CHANGED=$(git diff --name-only "$REMOTE_REF"..HEAD || true)
else
    # New branch: check what it adds since it left the remote's main. A
    # local main can be far behind (a primary checkout nobody pulled), and
    # main..HEAD would then re-check every commit already merged upstream.
    BASE=$(git merge-base HEAD "$REMOTE/main" 2>/dev/null || git merge-base HEAD main 2>/dev/null || echo "")
    if [ -n "$BASE" ]; then
        CHANGED=$(git diff --name-only "$BASE"..HEAD || true)
    else
        CHANGED=$(git diff --name-only main..HEAD 2>/dev/null || true)
    fi
fi

# ── 3. Language-specific quality gates ───────────────────────────────
# CUSTOMIZE: add/remove gates as your project's stack requires.

# Rust: clippy + tests
if [ -f "$REPO_ROOT/Cargo.toml" ]; then
    if echo "$CHANGED" | grep -qE '\.(rs|toml)$'; then
        echo "🔍 Pre-push: cargo clippy..."
        if ! (cd "$REPO_ROOT" && cargo clippy --all-targets --quiet 2>&1); then
            echo ""
            echo "❌ Clippy warnings. Fix them before pushing."
            echo ""
            exit 1
        fi

        echo "🔍 Pre-push: cargo test..."
        if ! (cd "$REPO_ROOT" && cargo test --quiet 2>&1); then
            echo ""
            echo "❌ Tests failed. Fix them before pushing."
            echo ""
            exit 1
        fi
        echo "✅ Rust gates passed"
    fi
fi

# Node/TS: typecheck + tests
if [ -f "$REPO_ROOT/package.json" ]; then
    # Svelte/Vue/Astro components and the config that decides what's
    # checked count too: a push touching only those still gets checked.
    # Files under .claude/ are template tooling (the cloud-tools lockfile,
    # hooks), not the app, so they don't trigger the app's checks (#123).
    if echo "$CHANGED" | grep -v '^\.claude/' | grep -qE '\.(ts|tsx|js|jsx|mjs|cjs|mts|cts|svelte|vue|astro)$|(^|/)package\.json$|(^|/)tsconfig[^/]*\.json$'; then
        RUNNER="npm"
        command -v pnpm &>/dev/null && [ -f "$REPO_ROOT/pnpm-lock.yaml" ] && RUNNER="pnpm"
        # Whether package.json defines script $1 (node reads it when it's
        # there; otherwise a grep for the key inside "scripts").
        _has_script() {
            if command -v node &>/dev/null; then
                (cd "$REPO_ROOT" && node -e 'const s = require("./package.json").scripts || {}; process.exit(Object.prototype.hasOwnProperty.call(s, process.argv[1]) ? 0 : 1)' "$1") 2>/dev/null
            else
                tr -d '\n' < "$REPO_ROOT/package.json" | grep -qE "\"scripts\"[[:space:]]*:[[:space:]]*\\{[^}]*\"$1\"[[:space:]]*:"
            fi
        }

        # The project's own type check comes first: it's where generated
        # types get made (`cf workers types`, `svelte-kit sync`) and where
        # svelte-check / vue-tsc run, none of which a bare tsc does. A fresh
        # worktree has no generated types, so bare tsc fails there.
        # `check` is what `sv create` names it in SvelteKit projects; it's
        # only used when it runs svelte-check, since elsewhere `check` can
        # be anything (`biome check --write` would rewrite files mid-push).
        TYPECHECK=""
        if _has_script typecheck; then
            TYPECHECK="$RUNNER run typecheck"
        elif _has_script check && tr -d '\n' < "$REPO_ROOT/package.json" \
                | grep -qE '"check"[[:space:]]*:[[:space:]]*"[^"]*svelte-check'; then
            TYPECHECK="$RUNNER run check"
        elif [ -f "$REPO_ROOT/tsconfig.json" ]; then
            TYPECHECK="npx tsc --noEmit"
        fi
        if [ -n "$TYPECHECK" ]; then
            echo "🔍 Pre-push: $TYPECHECK..."
            if ! (cd "$REPO_ROOT" && $TYPECHECK 2>&1); then
                echo ""
                echo "❌ Type errors. Fix them before pushing."
                echo ""
                exit 1
            fi
        fi

        # Run the tests if a "test" script exists
        if _has_script test; then
            echo "🔍 Pre-push: $RUNNER test..."
            if ! (cd "$REPO_ROOT" && $RUNNER test 2>&1); then
                echo ""
                echo "❌ Tests failed. Fix them before pushing."
                echo ""
                exit 1
            fi
        fi
        echo "✅ JS/TS gates passed"
    fi
fi

# Python: ruff check + pytest
if [ -f "$REPO_ROOT/pyproject.toml" ] || [ -f "$REPO_ROOT/ruff.toml" ]; then
    if echo "$CHANGED" | grep -qE '\.py$'; then
        if command -v ruff &>/dev/null; then
            echo "🔍 Pre-push: ruff check..."
            if ! (cd "$REPO_ROOT" && ruff check . 2>&1); then
                echo ""
                echo "❌ Ruff issues. Fix them before pushing."
                echo ""
                exit 1
            fi
        fi

        if command -v pytest &>/dev/null && [ -d "$REPO_ROOT/tests" ]; then
            echo "🔍 Pre-push: pytest..."
            if ! (cd "$REPO_ROOT" && pytest -q 2>&1); then
                echo ""
                echo "❌ Tests failed. Fix them before pushing."
                echo ""
                exit 1
            fi
        fi
        echo "✅ Python gates passed"
    fi
fi

echo "✅ Pre-push: all checks passed."
HOOK

chmod +x "$HOOKS_DIR/pre-push"
echo "  ✓ pre-push"

# ── pre-merge-commit ─────────────────────────────────────────────────
# git merge is allowed (so a feature branch can take main in), but a merge
# commit on main itself is refused, like a plain commit there. git runs
# pre-merge-commit, not pre-commit, for merges.

cat > "$HOOKS_DIR/pre-merge-commit" << 'HOOK'
#!/usr/bin/env bash
# pre-merge-commit hook: no merge commits on main.
# Bypass (emergency only, by hand): git merge --no-verify. Claude Code
# sessions are denied it (permissions.deny in .claude/settings.json).
if [ "$(git branch --show-current)" = "main" ]; then
    echo ""
    echo "❌ Merging into main locally is not allowed."
    echo "   Merge main into your feature branch instead, or merge the PR on GitHub."
    echo ""
    exit 1
fi
HOOK

chmod +x "$HOOKS_DIR/pre-merge-commit"
echo "  ✓ pre-merge-commit"
fi  # end: hooks are only written when git will read them (core.hooksPath unset)

# Returns 0 iff $1 is Git's default `info/exclude` stub — i.e. contains
# only comment lines and blanks, no real ignore patterns. We can't
# byte-compare against a canonical stub because different git versions
# ship different stub text; instead, treat "no non-comment, non-blank
# lines" as the safe signature. This preserves user files that keep
# Git's header AND add patterns below.
_exclude_is_default_stub() {
    local file="$1"
    [ -f "$file" ] || return 1
    # Look for any line that has content and isn't a comment.
    if grep -qE '^[[:space:]]*[^[:space:]#]' "$file" 2>/dev/null; then
        return 1
    fi
    return 0
}

# ── Wire .gitignore.local into git's per-repo excludes ────────────────
#
# Git does NOT read `.gitignore.local` automatically — only the main
# `.gitignore` is read by default. To make the extension convention
# actually work, this script symlinks the per-clone `.git/info/exclude`
# (git's documented "in-repo but untracked" gitignore extension point)
# to the project's `.gitignore.local`. Git resolves the symlink
# transparently and applies its patterns on top of `.gitignore` +
# the user's global excludes.
#
# Per-clone by design: each clone runs `install-hooks.sh` once, so each
# clone gets the wiring. If a downstream user changes `.gitignore.local`
# later, the symlink means live edits propagate — no re-run needed.
#
# Detect linked worktrees. Git resolves `info/` from `$GIT_COMMON_DIR`,
# which is the primary checkout's `.git` — shared across all worktrees.
# `LOCAL_IGNORE` however points to the CURRENT worktree. If we run the
# wiring from a linked worktree we'd repoint the shared exclude at that
# worktree's local file, hijacking ignore behavior for every worktree.
# Skip and let the primary worktree handle it.
_git_dir_abs="$(cd "$REPO_ROOT" && cd "$(git rev-parse --git-dir)" && pwd -P)"
_common_dir_abs="$(cd "$REPO_ROOT" && cd "$_common_gitdir" && pwd -P)"
EXCLUDE_FILE="$_common_dir_abs/info/exclude"
LOCAL_IGNORE="$REPO_ROOT/.gitignore.local"

if [ "$_git_dir_abs" != "$_common_dir_abs" ]; then
    echo "  ⏭  Linked worktree — .gitignore.local wiring belongs to the primary"
    echo "     checkout; run install-hooks.sh there once. This worktree already"
    echo "     inherits whatever the primary set up (worktrees share info/exclude)."
elif [ -e "$LOCAL_IGNORE" ] || [ -h "$EXCLUDE_FILE" ]; then
    if [ -h "$EXCLUDE_FILE" ]; then
        # Only touch symlinks we can positively identify as ours (pointing
        # at $LOCAL_IGNORE). Any other symlink is user-managed — leave it.
        _current="$(readlink "$EXCLUDE_FILE" 2>/dev/null || true)"
        if [ "$_current" = "$LOCAL_IGNORE" ]; then
            echo "  ✓ .git/info/exclude -> .gitignore.local (already wired)"
        else
            echo "  ⚠️  .git/info/exclude is a symlink pointing elsewhere — leaving alone."
            echo "     Current target: $_current"
            echo "     To wire .gitignore.local, remove the symlink and re-run."
        fi
    elif [ ! -e "$EXCLUDE_FILE" ] || _exclude_is_default_stub "$EXCLUDE_FILE"; then
        # File is missing or is Git's default stub with zero real patterns.
        # `_exclude_is_default_stub` verifies the ENTIRE file is comment /
        # blank lines only — not just the first line — so a user who kept
        # the header and added their own patterns below is preserved.
        mkdir -p "$(dirname "$EXCLUDE_FILE")"
        ln -sf "$LOCAL_IGNORE" "$EXCLUDE_FILE"
        echo "  ✓ .git/info/exclude -> .gitignore.local (wiring project-local ignores)"
    else
        echo "  ⚠️  .git/info/exclude has custom content — leaving alone."
        echo "     To wire .gitignore.local, back up .git/info/exclude and re-run."
    fi
fi

# ── Merge drivers for machine-generated exports ──────────────────────
#
# Merge drivers live in git CONFIG, not in .gitattributes, so each clone
# wires them here (same per-clone contract as the exclude symlink above).
# One custom driver, named in .gitattributes:
#
#   keep-ours (deciduous docs exports): the pre-commit hook regenerates
#   docs/graph-data.json and docs/git-history.json from the local database
#   on every commit, and deciduous's git-merged event files are the real
#   source of truth — so at merge time the branch's own copy is always an
#   acceptable resolution. `true` exits 0 leaving %A (ours) in place.
#
# (.chainlink/issues-export.json used to have a record-level union driver
# here. It is no longer committed at all — see ADR 0005 — so there is
# nothing to merge. Clones wired before that change keep a harmless
# `merge.chainlink-union.*` entry in .git/config; `git config --unset-all`
# it if you want a tidy config.)
(cd "$REPO_ROOT" && git config merge.keep-ours.driver true)
echo "  ✓ merge driver (keep-ours for docs exports)"

echo ""
if [ -n "$HOOKS_DEAD" ]; then
    echo "$HOOKS_DEAD"
    echo "Per-clone setup done; the hooks were NOT installed."
    exit 1
fi
echo "Done. The hooks are installed."
echo "Bypass any hook with --no-verify (emergency only, by hand; Claude Code is denied it)."
