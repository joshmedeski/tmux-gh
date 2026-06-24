#!/usr/bin/env bash
# tmux-gh — register the @gh_issue status placeholder.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmux set -g @gh_issue "#($SCRIPT_DIR/scripts/gh-issue.sh '#{pane_current_path}')"
