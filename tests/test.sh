#!/usr/bin/env bash
# Test runner for tmux-gh. Uses a stubbed `gh` on PATH; touches no real API.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_ISSUE="$SCRIPT_DIR/../scripts/gh-issue.sh"

pass=0; fail=0
ok()   { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf '  FAIL %s\n     expected: [%s]\n     actual:   [%s]\n' "$1" "$2" "$3"; }
assert_eq() { [ "$2" = "$3" ] && ok "$1" || bad "$1" "$2" "$3"; }

# Isolated cache + a stub `gh` that records its calls.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export TMPDIR="$WORK/cache"; mkdir -p "$TMPDIR"
STUB_BIN="$WORK/bin"; mkdir -p "$STUB_BIN"
GH_CALLS="$WORK/gh_calls"; : > "$GH_CALLS"
cat > "$STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
echo "\$@" >> "$GH_CALLS"
# args: issue view <num> --json title -q .title  -> \$3 is the number
echo "Title for #\$3"
EOF
chmod +x "$STUB_BIN/gh"
export PATH="$STUB_BIN:$PATH"

# Helper: make a git repo at $1 with branch $2 and a fake remote.
mkrepo() {
  local dir="$1" branch="$2"
  mkdir -p "$dir"; git -C "$dir" init -q
  git -C "$dir" remote add origin "git@github.com:acme/$3.git" 2>/dev/null || \
    git -C "$dir" remote set-url origin "git@github.com:acme/$3.git"
  git -C "$dir" checkout -q -b "$branch" 2>/dev/null || git -C "$dir" checkout -q "$branch"
}

# ---- Task 1: detection + cache path ----
R1="$WORK/r1"; mkrepo "$R1" "josh/fix-123-login" "repo1"
assert_eq "detect: first digit run" "123" "$("$GH_ISSUE" __detect "$R1")"

R2="$WORK/r2"; mkrepo "$R2" "main" "repo2"
assert_eq "detect: no number -> empty" "" "$("$GH_ISSUE" __detect "$R2")"

assert_eq "detect: non-repo -> empty" "" "$("$GH_ISSUE" __detect "$WORK/nope")"

cf="$("$GH_ISSUE" __cachefile "$R1" 123)"
case "$cf" in
  "$TMPDIR/tmux-gh/"*-123) ok "cachefile: path shape" ;;
  *) bad "cachefile: path shape" "$TMPDIR/tmux-gh/<hash>-123" "$cf" ;;
esac
# Same repo+num is stable; different repo differs.
assert_eq "cachefile: stable" "$cf" "$("$GH_ISSUE" __cachefile "$R1" 123)"
[ "$cf" != "$("$GH_ISSUE" __cachefile "$R2" 123)" ] && ok "cachefile: repo-scoped" || bad "cachefile: repo-scoped" "differs" "same"

# ---- Task 2: refresh worker ----
: > "$GH_CALLS"
cf2="$("$GH_ISSUE" __cachefile "$R1" 123)"
mkdir -p "$(dirname "$cf2")"
"$GH_ISSUE" __refresh "$R1" 123 "$cf2"
assert_eq "refresh: writes title" "Title for #123" "$(cat "$cf2")"
assert_eq "refresh: called gh once" "1" "$(wc -l < "$GH_CALLS" | tr -d ' ')"

# Failing gh -> empty (negative) cache file that still exists.
FAIL_BIN="$WORK/failbin"; mkdir -p "$FAIL_BIN"
cat > "$FAIL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$FAIL_BIN/gh"
cf3="$("$GH_ISSUE" __cachefile "$R1" 999)"
mkdir -p "$(dirname "$cf3")"
PATH="$FAIL_BIN:$PATH" "$GH_ISSUE" __refresh "$R1" 999 "$cf3"
[ -f "$cf3" ] && ok "refresh: negative cache file exists" || bad "refresh: negative cache file exists" "exists" "missing"
assert_eq "refresh: negative cache empty" "" "$(cat "$cf3")"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
