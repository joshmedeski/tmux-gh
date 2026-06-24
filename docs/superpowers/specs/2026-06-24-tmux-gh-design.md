# tmux-gh — Design

**Date:** 2026-06-24

## Purpose

Show the GitHub issue title for the current branch in the tmux status bar.
When the active pane's git branch contains an issue number, the plugin fetches
that issue's title via the `gh` CLI and exposes it as a tmux placeholder
(`@gh_issue`) that can be appended to `status-left`. Output is plain text so it
inherits whatever style precedes it in the status line.

## Goals

- Zero perceptible latency in the status bar: the status command never calls
  `gh` directly and never blocks.
- Title only, no truncation, plain text (caller controls color).
- Drop-in for an existing `status-left` alongside `gitmux`.

## Non-Goals

- Rendering icons, issue numbers, or PR data.
- Truncation / max-length handling.
- Supporting hosts other than github.com (whatever `gh` is authed against).

## Usage

`gh.tmux` registers a tmux user option `@gh_issue`. The user appends it to
`status-left`:

```tmux
set -g status-left "#[fg=blue,bold]#S #[fg=white,nobold]#(gitmux -cfg $HOME/.config/tmux/gitmux.yml) #{@gh_issue}"
```

`@gh_issue` expands to `#(<plugin>/scripts/gh-issue.sh #{pane_current_path})`.
tmux re-expands the option recursively, so the `#(...)` command and
`#{pane_current_path}` are evaluated normally.

## Structure

```
tmux-gh/
├── gh.tmux                 # TPM entry — registers the @gh_issue placeholder
├── scripts/gh-issue.sh     # the status command (fast, cache-reading)
├── tests/test.sh           # tests with a stubbed `gh`
└── README.md
```

## Components

### gh.tmux (entry point)

- Resolves its own directory (`SCRIPT_DIR`).
- Sets `@gh_issue` to the status command string referencing
  `scripts/gh-issue.sh` and passing `#{pane_current_path}`.
- Idempotent: safe to source repeatedly (TPM may re-source).

### scripts/gh-issue.sh (status command)

Invoked as `gh-issue.sh <dir>`. `<dir>` defaults to `$PWD` if omitted.

Algorithm:

1. **Branch:** `git -C <dir> symbolic-ref --short HEAD 2>/dev/null`.
   Empty (no repo / detached HEAD) → print nothing, exit 0.
2. **Issue number:** extract the first run of digits anywhere in the branch
   name (e.g. `123` from `josh/fix-123-login`). No digits → print nothing,
   exit 0.
3. **Cache key:** `<repo-hash>-<issue-number>` where `repo-hash` is the first 8
   characters of a hash (`shasum`/`md5`) of `git -C <dir> config --get
   remote.origin.url`. Falls back to a hash of `<dir>` if no remote.
4. **Fresh cache** (file exists and mtime within TTL): `cat` it and exit. This
   is the hot path — `stat` + `cat`, no parsing.
5. **Stale or missing:**
   - If a (stale) cache file exists, `cat` it first so the bar never flickers
     empty.
   - Spawn a backgrounded refresh (see below), guarded by a lock dir so
     concurrent status refreshes don't stack fetches.
6. The background refresh runs
   `gh issue view <num> --json title -q .title` with `<dir>` as the working
   directory, writes the result to a temp file, then atomically `mv`s it over
   the cache file (resetting mtime).
7. **Negative caching:** if `gh` fails (number isn't a real issue, network
   down, not authed), write an empty cache file. Subsequent refreshes are
   suppressed until the TTL expires, so a branch like `feature-2024-cleanup`
   doesn't hammer the API.

### Cache

- **Location:** `${TMPDIR:-/tmp}/tmux-gh/`. Per-user on macOS (`$TMPDIR` is
  user-scoped); `/tmp/tmux-gh/` on Linux. Disposable by design — clears on
  reboot.
- **One file per (repo, issue):** filename `<repo-hash>-<issue-number>`.
- **Format:** the file contains exactly the rendered status text — the raw
  issue title, or empty for a negative-cache hit. No JSON, no headers.
- **Freshness:** carried by the file's mtime, not stored inside the file. TTL
  check is a `stat`/`find -mmin` comparison; the atomic `mv` on refresh resets
  mtime for free.
- **Lock:** a transient `<cache-file>.lock/` directory created with `mkdir`
  (atomic) around a fetch; removed when the background job finishes. A stale
  lock is ignored once older than TTL.

## Config Options

Read via `tmux show -gqv <option>` with defaults:

- `@gh-issue-ttl` — cache lifetime in seconds. Default `300`.

## Error Handling

- Every external call (`git`, `gh`, hashing) is guarded; any failure yields
  empty output, never error text or a hang in the status bar.
- The status command never calls `gh` synchronously, so the bar can never
  block on the network.
- Detached HEAD, no remote, no `gh` on PATH, `gh` not authed — all degrade to
  empty output.

## Testing

`tests/test.sh` runs without touching the real GitHub API by putting a stubbed
`gh` on `PATH`. Cases:

1. **Number extraction:** branch `josh/fix-123-login` → background fetch is
   asked for issue `123`; after the fetch the cache holds the stub title and
   the script prints it.
2. **No number:** branch `main` → prints nothing, no cache file, no `gh` call.
3. **Cache read:** a pre-populated fresh cache file is printed verbatim with no
   `gh` invocation (assert via a `gh` stub that records calls).
4. **Negative caching:** stub `gh` exits non-zero → an empty cache file is
   written and a second run within TTL does not re-invoke `gh`.
5. **Detached HEAD / no repo:** prints nothing, exits 0.

Tests use temp git repos and a temp `TMPDIR` so they leave no residue.
