#!/usr/bin/env bash
# tmux-gh: show the GitHub issue title for the current branch.
set -u

# --- helpers ---------------------------------------------------------------

file_mtime() { # <file> -> epoch seconds (macOS then GNU)
  stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null
}

fresh() { # <file> <ttl-seconds> -> true if mtime within ttl
  local m now
  m="$(file_mtime "$1")" || return 1
  [ -n "$m" ] || return 1
  now="$(date +%s)"
  [ "$((now - m))" -lt "$2" ]
}

get_ttl() { # -> ttl seconds (@gh-issue-ttl or 300)
  local v=300 t
  if command -v tmux >/dev/null 2>&1; then
    t="$(tmux show -gqv @gh-issue-ttl 2>/dev/null)"
    [ -n "$t" ] && v="$t"
  fi
  printf '%s' "$v"
}

detect_issue() { # <dir> -> first digit-run in branch name, or nothing
  local dir="$1" branch num
  branch="$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null)" || return 0
  [ -n "$branch" ] || return 0
  num="$(printf '%s' "$branch" | grep -oE '[0-9]+' | head -n1)"
  [ -n "$num" ] && printf '%s' "$num"
}

cmd_cachefile() { # <dir> <num> -> cache file path
  local dir="$1" num="$2" url key_src hash
  url="$(git -C "$dir" config --get remote.origin.url 2>/dev/null)"
  key_src="${url:-$dir}"
  hash="$(printf '%s' "$key_src" | shasum 2>/dev/null | cut -c1-8)"
  printf '%s/tmux-gh/%s-%s' "${TMPDIR:-/tmp}" "$hash" "$num"
}

cmd_refresh() { # <dir> <num> <cachefile> — synchronous fetch worker
  local dir="$1" num="$2" cache_file="$3" tmp title
  tmp="$cache_file.tmp.$$"
  if title="$(cd "$dir" 2>/dev/null && gh issue view "$num" --json title -q .title 2>/dev/null)" \
     && [ -n "$title" ]; then
    printf '%s' "$title" > "$tmp"
  else
    : > "$tmp"  # negative cache
  fi
  mv "$tmp" "$cache_file" 2>/dev/null || rm -f "$tmp"
}

# --- dispatch --------------------------------------------------------------

case "${1:-}" in
  __detect)    shift; detect_issue "$@" ;;
  __cachefile) shift; cmd_cachefile "$@" ;;
  __refresh)   shift; cmd_refresh "$@" ;;
  *) : ;;  # cmd_main added in Task 3
esac
