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
    case "$t" in (''|*[!0-9]*) ;; (*) v="$t" ;; esac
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
  hash="$(printf '%s' "$key_src" | { shasum 2>/dev/null || sha1sum 2>/dev/null || md5sum 2>/dev/null; } | cut -c1-8)"
  [ -n "$hash" ] || return 0
  printf '%s/tmux-gh/%s-%s' "${TMPDIR:-/tmp}" "$hash" "$num"
}

cmd_refresh() { # <dir> <num> <cachefile> — synchronous fetch worker
  local dir="$1" num="$2" cache_file="$3" tmp title
  mkdir -p "$(dirname "$cache_file")" 2>/dev/null
  tmp="$cache_file.tmp.$$"
  if title="$(cd "$dir" 2>/dev/null && gh issue view "$num" --json title -q .title 2>/dev/null)" \
     && [ -n "$title" ]; then
    printf '%s' "$title" > "$tmp"
  else
    : > "$tmp"  # negative cache
  fi
  mv "$tmp" "$cache_file" 2>/dev/null || rm -f "$tmp"
}

cmd_main() { # <dir> — the status command
  local dir="${1:-$PWD}" num cache_file ttl lock
  num="$(detect_issue "$dir")"
  [ -n "$num" ] || return 0
  cache_file="$(cmd_cachefile "$dir" "$num")"
  mkdir -p "$(dirname "$cache_file")" 2>/dev/null
  ttl="$(get_ttl)"

  if [ -f "$cache_file" ] && fresh "$cache_file" "$ttl"; then
    cat "$cache_file"
    return 0
  fi

  # Stale or missing: show whatever we have, then refresh.
  [ -f "$cache_file" ] && cat "$cache_file"

  if [ -n "${GH_ISSUE_SYNC:-}" ]; then
    cmd_refresh "$dir" "$num" "$cache_file"
    return 0
  fi

  lock="$cache_file.lock"
  if [ -d "$lock" ] && ! fresh "$lock" "$ttl"; then rm -rf "$lock"; fi
  if mkdir "$lock" 2>/dev/null; then
    ( cmd_refresh "$dir" "$num" "$cache_file"; rmdir "$lock" 2>/dev/null ) >/dev/null 2>&1 &
  fi
  return 0
}

# --- dispatch --------------------------------------------------------------

case "${1:-}" in
  __detect)    shift; detect_issue "$@" ;;
  __cachefile) shift; cmd_cachefile "$@" ;;
  __refresh)   shift; cmd_refresh "$@" ;;
  *) cmd_main "$@" ;;
esac
