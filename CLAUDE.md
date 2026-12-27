# streamplace-tvos

> Created from `Work-Right/project-template` on 2026-12-11

<!--
  This file gives Claude Code context for THIS project AND carries the
  cross-project conventions that used to live in ~/.claude/CLAUDE.md.

  Why the duplication: claude.ai cloud sessions read this file from the
  repo at session start, but they DO NOT read your local ~/.claude/CLAUDE.md.
  So anything the cloud session needs to know — workflow norms, deploy
  target, GitHub org — has to live in the repo. Local Mac mini sessions
  read both this file and ~/.claude/CLAUDE.md; the local file keeps
  machine-specific stuff (Safehouse sandbox, M-series hardware, installed
  toolchain inventory). This file owns the portable parts.

  Sections below are scaffolds — delete the ones that don't apply,
  expand the ones that do.
-->

## Cross-project conventions

These hold across every project Bryan owns. Cloud sessions need them in-repo;
local sessions get them from both here and `~/.claude/CLAUDE.md`.

- **Architect / implementer split.** Bryan describes *what* and *why*. You
  figure out *how* and execute. When you hit an ambiguous decision, make the
  call and document it — don't block.
- **Commits.** Conventional commits. `feat:`, `fix:`, `chore:`, `docs:`,
  `refactor:`, `test:`, `perf:`, `style:`. Commit frequently. Push to a
  branch, not main.
- **PRs.** All work goes through PRs — direct commits and pushes to main
  are blocked.
- **Review before the PR.** When the work on a branch is done, run
  `/code-review <branch>` on that branch and fix what it finds before
  opening the PR. Say in the PR body that it ran and what you changed.
- **AI review is PR-Agent, not CodeRabbit.** CodeRabbit is gone: don't
  wait for it, `@coderabbitai` it, or treat old CodeRabbit comments as
  current. The `AI review` workflows (`.github/workflows/review-*.yml`)
  run PR-Agent on Claude, which posts one review comment per PR and
  updates it on each non-bot push. Draft PRs are skipped: the first
  review runs when the PR is marked ready. Dependabot PRs are skipped
  too (they run without the API key); comment `/review` to review one.
  A PR comment starting with
  `/` (`/review`, `/describe`, `/improve`) re-runs it on demand, but only
  from someone with write access and only on a same-repo branch, not a
  fork. Its findings are input, not orders: check each one before
  changing code.
- **Deploy.** Railway unless stated otherwise. Frontend is SvelteKit unless
  stated otherwise.
- **GitHub org.** `Work-Right`.
- **Issue tracking: Jira project `ST`** on `makeworkbetter.atlassian.net`,
  through the Atlassian MCP. Jira is the only tracker. Before starting work,
  find the item (JQL) or create one. Put its key in the branch name and the
  PR title (`ST-123: …`); the `Jira key` CI check fails a PR whose title has
  none (bot PRs and the decision-graph cleanup PR are exempt). Move the item
  to *In Progress* when you start; Jira automation moves it after that (PR
  opened → *In Review*, merged to `main` → *Done*), matching items by the
  keys in the PR's branch name, title, body and commit messages, so mention
  only the keys the PR ships. Before you stop, add a comment starting
  `Handoff:` saying where things stand and what's next. When resuming an
  item, read its latest `Handoff:` comment first. Cloud sessions use Jira
  the same way.
- **Decisions: deciduous.** Decisions via `deciduous nodes`. The
  database lives in `.deciduous/deciduous.db` (gitignored; the pre-commit
  hook backs it up to R2 — project-template ADR 0002). `scripts/restore-dbs.sh`
  restores a fresh clone from the **last successful** R2 upload — the backup
  step is non-blocking, so a failed or unconfigured upload means recovery is
  stale or unavailable; heed the hook's backup warnings. Every upload also
  keeps a dated copy (`restore-dbs.sh --list`, then `--from STAMP`), and the
  hook refuses to upload a DB with under half the last backup's rows — a 🛑
  there usually means the live DB was destroyed and recreated empty:
  restore, don't commit around it. Only for an intended shrink:
  `BACKUP_ALLOW_SHRINK=1 git commit …`.
- **Git guardrails** are Claude Code permissions (`permissions.deny` in
  `.claude/settings.json`): rebase, reset, cherry-pick, tag, branch
  delete/rename, clean, am, apply, `checkout .`, `restore .`, force-push and
  turning the git hooks off (`--no-verify`, `core.hooksPath`) are refused
  in their common spellings. These are pattern rules, not a sandbox:
  `git -C <dir> …`, wrappers (`env`, `xargs`, `sh -c`) and `GIT_CONFIG_*`
  variables get past them. Treat the rules as the policy, not the limit.
  `git merge` is allowed. Don't work around a refusal; say so instead.
  The rules match anywhere in a command, so a commit message or PR body
  that quotes a denied flag is refused too: describe it, or pass the text
  from a file (`git commit -F`, `gh pr create --body-file`).
- **Historical `#N` references (chainlink) mean `ST-N`.** Issues before the
  move to Jira were chainlink `#N`; each was imported as `ST-N` with the
  same number. The chainlink JSON export is attached to Jira item `ST-56`,
  not committed (this repo is public). This covers chainlink issue refs
  only: a `(#N)` in a PR title or merge commit is a GitHub PR, and `#N` in
  template-managed files is a project-template issue.
- **Test environment for hooks.** The pre-push hook runs the test suite
  without `.env`. Variables the tests need go in `.hookenv` (gitignored,
  `KEY=value` lines), which the hook loads first.
- **Decision-graph exports are not committed.** `deciduous sync` writes
  `docs/graph-data.json` and `docs/git-history.json`. The first holds
  verbatim prompts, so both are gitignored and the pre-commit hook leaves
  them alone. Don't `git add -f` them unless Bryan asks to publish the
  graph (`/sync-graph`). The database backup in R2 is the record. If
  merging `main` into an older branch stops with a modify/delete conflict
  on them, resolve it with
  `git rm --cached --ignore-unmatch docs/graph-data.json docs/git-history.json`,
  never `git add`. If a commit fails because they are ignored, the clone has an old hook: run
  `./scripts/install-hooks.sh`.
- **Cloud-session decisions don't survive.** A claude.ai cloud session's
  deciduous database is discarded with the sandbox and never backed up.
  Put decisions that matter in an ADR, the PR body or the tracker.
- **Changelog merges.** `CHANGELOG.md` uses git's built-in union driver
  (`.gitattributes`), so two branches adding entries merge locally without
  a conflict. If GitHub still shows one, run
  `git pull --no-rebase origin main` locally, then push.
- **Project-specific gitignore.** The shipped `.gitignore` is
  template-managed — `update-project-from-template` overwrites it. Put
  project-only ignore patterns (credentials, build outputs, research
  scratch dirs, ML models, etc.) in `.gitignore.local` instead. The
  shipped `.gitignore` already lists `.gitignore.local` so it never
  gets committed. Git does NOT read `.gitignore.local` automatically,
  so `scripts/install-hooks.sh` (run at scaffold time and on every
  clone) symlinks `.git/info/exclude` → `.gitignore.local` — that's
  git's per-clone extension point, and the symlink means edits
  propagate live. If you add a `.gitignore.local` for the first time
  after scaffolding, re-run `./scripts/install-hooks.sh` to wire it up.
  Migrate any project-specific patterns from `.gitignore` before the
  next template backfill.
- **Tool reach for risky actions.** Pause and confirm before destructive
  git operations, force-pushes, deletions, or actions visible to others
  (PR comments, etc.). The "executing actions with care" pattern applies.

## Cloudflare CLI - cf - v20260928

`cf` is Cloudflare's current CLI and covers the whole Cloudflare platform. Prefer it over Wrangler: create projects with `cf init`, develop with `cf dev`, deploy with `cf deploy`, and manage account resources with `cf <product> …` (for example `cf d1 list`).

Wrangler is only for projects that already use it – a `wrangler.jsonc`, `wrangler.json` or `wrangler.toml` file – or when the user asks for it. Keep using Wrangler in those projects unless asked to migrate, and use `cf migrate` in this case.

`cf` commands differ from Wrangler's; check `cf --help` or `cf cli search <what you want to do>` instead of guessing. If a `cf` command fails in a project that doesn't use Wrangler, don't fall back to Wrangler (including `npx wrangler`) without offering to report it.

A migrated project wins over the Wrangler-file rule: if the project has a
`cloudflare.config.ts` or lists `cf` in its `package.json`, use `cf` even
when a Wrangler config file is still present.

Cloud sessions: the `cloud-setup.sh` SessionStart hook installs a pinned
`cf` only when it is missing or not the pinned version, and reports that
install or why it failed; when the pinned `cf` is already present it stays
silent. Installing is not
authenticating: account commands need `CLOUDFLARE_API_TOKEN` set as an
**environment variable** in the cloud environment (a scoped account API
token), a `CLOUDFLARE_API_TOKEN` line in the project's `.env`, or a
configured `cf` auth profile (`cf auth whoami`). The environment's network
access must also reach `api.cloudflare.com`: if it restricts outbound
hosts, add that one. A claude.ai
network secret does not work for `cf`: `cf` refuses to run without a local
token, and the proxy does not replace an `Authorization` header `cf` has
already set. `cf` caches account details in `.cloudflare/` (gitignored).

## What this project is

<!-- One paragraph: what does this project do, who is it for? -->

**Oxbow** (App Store: "Oxbow for Streamplace"): a native SwiftUI tvOS client
for Streamplace (atproto live streaming), plus **Oxbow Remote**, an iOS/iPadOS
companion that pairs with the TV over the LAN for second-screen
chat and remote control. See `README.md`.

## Architecture at a glance

<!--
  Mental model first: how should Claude reason about this codebase?
  System diagram or short description of the moving parts.
-->

- `Packages/StreamplaceKit`: the shared Swift package (Swift 6 language mode).
  - API: node XRPC, HLS URLs, chat WebSocket URLs.
  - Chat: models, a pure `ChatState` reducer, and the `ChatRoom` socket.
  - Composer: facets.
  - OAuth through the node's oatproxy (PAR + PKCE + DPoP) and `AuthenticatedClient`.
  - Companion protocol: Bonjour + length-prefixed TCP + HMAC pairing (ADR 0003).
- `Apps/TV` (target `OxbowTV`): browse grid, AVPlayer, read-only chat overlay, pairing. Never
  holds user credentials.
- `Apps/Companion` (target `OxbowRemote`): pairing and remote, chat, sign-in (Keychain).
- `Apps/Shared`: UI shared by both apps.
- Multiview (ADR 0005): rules, geometry and messages in the kit's `Multiview/`;
  `TVAppModel` owns the players (`StreamSession`); the phone's map and chat
  switcher are in `Apps/Companion/MultiviewRemote.swift`.
- Picture in Picture on tvOS (ADR 0006): `Apps/TV/PictureInPicture.swift` and
  `TVAppModel`'s `.pictureInPicture` mode. Needs a real Apple TV to test.
- `project.yml` is the xcodegen spec; the `.xcodeproj` is generated and gitignored.
- `infra/node.sh` runs a local Streamplace node in Docker.
- Upstream source for reference: `Work-Right/streamplace` (fork), cloned at
  `~/Code/streamplace`. ADR 0002 explains why we didn't use the RN tvOS port.

## How to work on this

<!--
  Project-specific workflow on top of the cross-project conventions above.
  Examples: which feature flags to use, which commands run tests,
  which environments to deploy to, what NOT to touch without checking.
-->

### Quick reference

```
# Run tests
cd Packages/StreamplaceKit && swift test

# Build + run both apps in simulators (regenerates the Xcode project)
scripts/sim.sh [tv|phone|both] [--local] [--play-test] [--pair CODE]

# Build, sign, install and launch on the paired Apple TV / iPhone
scripts/sim.sh [tv|phone|both] --device

# Local Streamplace node
infra/node.sh up|status|down      infra/push-stream.sh

# Deploy
Not deployed: native apps. Releases are Streamplace's to run.
```

Full setup, device, local-node and CI guide: `docs/DEVELOPMENT.md` (its
"Notes for agents" section covers the device-testing gotchas).

CI: `.github/workflows/build.yml` runs `swift test` and both simulator builds,
skipping drafts and docs-only changes. This private repo runs it on the org's
self-hosted Tart macOS VMs, started per job on demand (Xcode 27.2;
`infra/gha-macos-runners/runners.sh status`);
public repos fall back to hosted `macos-26` (Xcode 26.6).

### Design work on the TV app

Before designing, reviewing or changing UI in `Apps/TV` (or `Apps/Shared` UI
the TV shows), with or without `/impeccable`, read
`.claude/skills/tvos-design/SKILL.md`. It overrides Impeccable's iOS rules for
the TV app.

### Hot zones

<!--
  Areas that need extra care. Things where a "normal" change has
  surprising consequences. Examples: schema migrations, public APIs,
  pricing logic, OAuth flows.
-->

- `Companion/CompanionServer.swift` and `CompanionClient.swift`: pairing and
  auth. Read ADR 0003 before changing them, and keep `CompanionTests` green;
  those tests run over real sockets.
- `Auth/`: DPoP nonce retry, refresh coalescing, Keychain session.
- Companion sign-in must use `signInNodeURL` (Settings), never the
  TV-advertised node.
- `ChatModels.swift`: facets are untrusted input. Use `Facet.range(in:)` and
  `safeLinkURL`, never raw byte offsets.

## Decision log

Architecturally significant decisions live in `docs/decisions/` as ADRs.
Lightweight in-the-moment decisions are captured in deciduous (`deciduous nodes`).

To capture a new decision: `/decision` (slash command).

## Notes for Claude

<!--
  Hard-won lessons that should NOT be re-learned.
  Examples: "the auth module looks like it should use X but it can't because Y",
  or "always run cargo fmt after editing parser.rs because the macros confuse
  rustfmt the first time."
-->

- Network.framework WebSocket between NWListener/NWConnection aborted in
  `.waiting`, so the companion protocol uses plain length-prefixed TCP. Treat
  `.waiting` as non-fatal.
- Swift Testing: `#expect(try …)` and some key paths in `#expect` don't
  compile; bind to a `let` first.
- `simctl openurl` can leave a system "Open in…?" prompt on the tvOS sim that
  blocks input. Use the DEBUG launch arguments (README) instead.
- The local node's test streams are `did:key` with no livestream record: they
  play but aren't in `getLiveUsers`.
- The `infra/` and `scripts/` shell scripts use `set -o pipefail`; avoid
  `| head` in helpers whose output is captured (SIGPIPE → exit 141).
- The simulator doesn't enforce privacy rules (e.g. microphone access without
  a usage string); those crashes only appear on hardware. Test WebRTC and
  anything touching protected resources with `scripts/sim.sh --device`.

<!-- deciduous:start -->
## Decision Graph Workflow

**THIS IS MANDATORY. Log decisions IN REAL-TIME, not retroactively.**

### Available Slash Commands

| Command | Purpose |
|---------|---------|
| `/decision` | Manage decision graph - add nodes, link edges, sync |
| `/recover` | Recover context from decision graph on session start |
| `/work` | Start a work transaction - creates goal node before implementation |
| `/document` | Generate comprehensive documentation for a file or directory |
| `/build-test` | Build the project and run the test suite |
| `/serve-ui` | Start the decision graph web viewer |
| `/sync-graph` | Export decision graph to GitHub Pages |
| `/decision-graph` | Build a decision graph from commit history |
| `/sync` | Multi-user sync - pull events, rebuild, push |

### Available Skills

| Skill | Purpose |
|-------|---------|
| `/pulse` | Map current design as decisions (Now mode) |
| `/narratives` | Understand how the system evolved (History mode) |
| `/archaeology` | Transform narratives into queryable graph |

### The Node Flow Rule - CRITICAL

The canonical flow through the decision graph is:

```
goal -> options -> decision -> actions -> outcomes
```

- **Goals** lead to **options** (possible approaches to explore)
- **Options** lead to a **decision** (choosing which option to pursue)
- **Decisions** lead to **actions** (implementing the chosen approach)
- **Actions** lead to **outcomes** (results of the implementation)
- **Observations** attach anywhere relevant
- Goals do NOT lead directly to decisions -- there must be options first
- Options do NOT come after decisions -- options come BEFORE decisions
- Decision nodes should only be created when an option is actually chosen, not prematurely

### The Core Rule

```
BEFORE you do something -> Log what you're ABOUT to do
AFTER it succeeds/fails -> Log the outcome
CONNECT immediately -> Link every node to its parent
AUDIT regularly -> Check for missing connections
```

### Behavioral Triggers - MUST LOG WHEN:

| Trigger | Log Type | Example |
|---------|----------|---------|
| User asks for a new feature | `goal` **with -p** | "Add dark mode" |
| Exploring possible approaches | `option` | "Use Redux for state" |
| Choosing between approaches | `decision` | "Choose state management" |
| About to write/edit code | `action` | "Implementing Redux store" |
| Something worked or failed | `outcome` | "Redux integration successful" |
| Notice something interesting | `observation` | "Existing code uses hooks" |

### Document Attachments

Attach files (images, PDFs, diagrams, specs, screenshots) to decision graph nodes for rich context.

```bash
# Attach a file to a node
deciduous doc attach <node_id> <file_path>
deciduous doc attach <node_id> <file_path> -d "Architecture diagram"
deciduous doc attach <node_id> <file_path> --ai-describe

# List documents
deciduous doc list              # All documents
deciduous doc list <node_id>    # Documents for a specific node

# Manage documents
deciduous doc show <doc_id>     # Show document details
deciduous doc describe <doc_id> "Updated description"
deciduous doc describe <doc_id> --ai   # AI-generate description
deciduous doc open <doc_id>     # Open in default application
deciduous doc detach <doc_id>   # Soft-delete (recoverable)
deciduous doc gc                # Remove orphaned files from disk
```

**When to suggest document attachment:**

| Situation | Action |
|-----------|--------|
| User shares an image or screenshot | Ask: "Want me to attach this to the current goal/action node?" |
| User references an external document | Ask: "Should I attach a copy to the decision graph?" |
| Architecture diagram is discussed | Suggest attaching it to the relevant goal node |
| Files not in the project are dropped in | Attach to the most relevant active node |

**Do NOT aggressively prompt for documents.** Only suggest when files are directly relevant to a decision node. Files are stored in `.deciduous/documents/` with content-hash naming for deduplication.

### CRITICAL: Capture VERBATIM User Prompts

**Prompts must be the EXACT user message, not a summary.** When a user request triggers new work, capture their full message word-for-word.

**BAD - summaries are useless for context recovery:**
```bash
# DON'T DO THIS - this is a summary, not a prompt
deciduous add goal "Add auth" -p "User asked: add login to the app"
```

**GOOD - verbatim prompts enable full context recovery:**
```bash
# Use --prompt-stdin for multi-line prompts
deciduous add goal "Add auth" -c 90 --prompt-stdin << 'EOF'
I need to add user authentication to the app. Users should be able to sign up
with email/password, and we need OAuth support for Google and GitHub. The auth
should use JWT tokens with refresh token rotation.
EOF

# Or use the prompt command to update existing nodes
deciduous prompt 42 << 'EOF'
The full verbatim user message goes here...
EOF
```

**When to capture prompts:**
- Root `goal` nodes: YES - the FULL original request
- Major direction changes: YES - when user redirects the work
- Routine downstream nodes: NO - they inherit context via edges

**Updating prompts on existing nodes:**
```bash
deciduous prompt <node_id> "full verbatim prompt here"
cat prompt.txt | deciduous prompt <node_id>  # Multi-line from stdin
```

Prompts are viewable in the web viewer.

### CRITICAL: Maintain Connections

**The graph's value is in its CONNECTIONS, not just nodes.**

| When you create... | IMMEDIATELY link to... |
|-------------------|------------------------|
| `outcome` | The action that produced it |
| `action` | The decision that spawned it |
| `decision` | The option(s) it chose between |
| `option` | Its parent goal |
| `observation` | Related goal/action |
| `revisit` | The decision/outcome being reconsidered |

**Root `goal` nodes are the ONLY valid orphans.**

### Quick Commands

```bash
deciduous add goal "Title" -c 90 -p "User's original request"
deciduous add action "Title" -c 85
deciduous link FROM TO -r "reason"  # DO THIS IMMEDIATELY!
deciduous serve   # View live (auto-refreshes every 30s)
deciduous sync    # Export for static hosting

# Metadata flags
# -c, --confidence 0-100   Confidence level
# -p, --prompt "..."       Store the user prompt (use when semantically meaningful)
# -f, --files "a.rs,b.rs"  Associate files
# -b, --branch <name>      Git branch (auto-detected)
# --commit <hash|HEAD>     Link to git commit (use HEAD for current commit)
# --date "YYYY-MM-DD"      Backdate node (for archaeology)

# Branch filtering
deciduous nodes --branch main
deciduous nodes -b feature-auth
```

### CRITICAL: Link Commits to Actions/Outcomes

**After every git commit, link it to the decision graph!**

```bash
git commit -m "feat: add auth"
deciduous add action "Implemented auth" -c 90 --commit HEAD
deciduous link <goal_id> <action_id> -r "Implementation"
```

The `--commit HEAD` flag captures the commit hash and links it to the node. The web viewer will show commit messages, authors, and dates.

### Git History & Deployment

```bash
# Export graph AND git history for the static web viewer
deciduous sync

# This creates (gitignored, not committed: they hold verbatim prompts):
# - docs/graph-data.json (decision graph)
# - docs/git-history.json (commit info for linked nodes)
```

This repo is public, so committing the exports publishes every prompt in
them. Only when Bryan asks to publish the graph, follow `/sync-graph`: it
checks the prompts, adds the files with `git add -f`, and
`.github/workflows/deploy-pages.yml` publishes `docs/` to the `gh-pages`
branch once they reach main.

### Branch-Based Grouping

Nodes are auto-tagged with the current git branch. Configure in `.deciduous/config.toml`:
```toml
[branch]
main_branches = ["main", "master"]
auto_detect = true
```

### Audit Checklist (Before Every Sync)

1. Does every **outcome** link back to what caused it?
2. Does every **action** link to why you did it?
3. Any **dangling outcomes** without parents?

### Git Staging Rules - CRITICAL

**NEVER use broad git add commands that stage everything:**
- ❌ `git add -A` - stages ALL changes including untracked files
- ❌ `git add .` - stages everything in current directory
- ❌ `git add -a` or `git commit -am` - auto-stages all tracked changes
- ❌ `git add *` - glob patterns can catch unintended files

**ALWAYS stage files explicitly by name:**
- ✅ `git add src/main.rs src/lib.rs`
- ✅ `git add Cargo.toml Cargo.lock`
- ✅ `git add .claude/commands/decision.md`

**Why this matters:**
- Prevents accidentally committing sensitive files (.env, credentials)
- Prevents committing large binaries or build artifacts
- Forces you to review exactly what you're committing
- Catches unintended changes before they enter git history

### Session Start Checklist

```bash
deciduous check-update    # Update needed? Run 'deciduous update' if yes
deciduous nodes           # What decisions exist?
deciduous edges           # How are they connected? Any gaps?
deciduous doc list        # Any attached documents to review?
git status                # Current state
```

### Multi-User Sync

Sync decisions with teammates via event logs:

```bash
# Check sync status
deciduous events status

# Apply teammate events (after git pull)
deciduous events rebuild

# Compact old events periodically
deciduous events checkpoint --clear-events
```

Events auto-emit on add/link/status commands. Git merges event files automatically.
<!-- deciduous:end -->
