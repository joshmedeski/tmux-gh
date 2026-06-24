# tmux-gh

Show the GitHub issue title for your current branch in the tmux status bar.

When the active pane's git branch contains an issue number (the first run of
digits anywhere in the branch name, e.g. `123` in `josh/fix-123-login`),
tmux-gh fetches that issue's title with the [`gh`](https://cli.github.com) CLI
and exposes it as the `@gh_issue` placeholder. Output is plain text, so it
inherits whatever style precedes it in your `status-left`.

The status command never blocks: it reads a cached title instantly and
refreshes it in the background.

## Requirements

- `gh` CLI, authenticated (`gh auth status`)
- `git`, `tmux`

## Install (TPM)

```tmux
set -g @plugin 'joshmedeski/tmux-gh'
```

Then append `#{@gh_issue}` to your `status-left`:

```tmux
set -g status-left "#[fg=blue,bold]#S #[fg=white,nobold]#(gitmux -cfg $HOME/.config/tmux/gitmux.yml) #{@gh_issue}"
```

## Options

| Option           | Default | Description                       |
| ---------------- | ------- | --------------------------------- |
| `@gh-issue-ttl`  | `300`   | Cache lifetime in seconds.        |

```tmux
set -g @gh-issue-ttl 600
```

## How it works

- Cache lives in `${TMPDIR:-/tmp}/tmux-gh/`, one plain-text file per
  (repo, issue), keyed by a hash of the repo remote URL.
- Freshness is the cache file's mtime; once older than the TTL the next status
  refresh triggers a backgrounded `gh issue view` that atomically replaces it.
- If the number isn't a real issue (or `gh` fails), an empty result is cached
  so the API isn't hit again until the TTL expires.
