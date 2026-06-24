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

# ---- Task 3: main path ----
# Fresh cache is read verbatim with NO gh call.
: > "$GH_CALLS"
cf4="$("$GH_ISSUE" __cachefile "$R1" 123)"
mkdir -p "$(dirname "$cf4")"
printf 'Cached title' > "$cf4"   # touch sets mtime = now -> fresh
assert_eq "main: reads fresh cache" "Cached title" "$("$GH_ISSUE" "$R1")"
assert_eq "main: fresh cache makes no gh call" "0" "$(wc -l < "$GH_CALLS" | tr -d ' ')"

# No number -> empty, no gh call.
: > "$GH_CALLS"
assert_eq "main: no number -> empty" "" "$("$GH_ISSUE" "$R2")"
assert_eq "main: no number makes no gh call" "0" "$(wc -l < "$GH_CALLS" | tr -d ' ')"

# Missing cache + SYNC -> fetches and prints title (verifies number extraction end-to-end).
: > "$GH_CALLS"
R5="$WORK/r5"; mkrepo "$R5" "feature/issue-456-thing" "repo5"
out="$(GH_ISSUE_SYNC=1 "$GH_ISSUE" "$R5")"   # first run populates cache (prints nothing yet)
out="$("$GH_ISSUE" "$R5")"                    # now cache is fresh
assert_eq "main: sync fetch then read" "Title for #456" "$out"

# Negative cache suppresses repeat gh calls within TTL.
: > "$GH_CALLS"
R6="$WORK/r6"; mkrepo "$R6" "bug-777" "repo6"
PATH="$FAIL_BIN:$PATH" GH_ISSUE_SYNC=1 "$GH_ISSUE" "$R6" >/dev/null  # 1 failed gh call
first="$(wc -l < "$GH_CALLS" | tr -d ' ')"
"$GH_ISSUE" "$R6" >/dev/null                                         # fresh empty cache -> no call
second="$(wc -l < "$GH_CALLS" | tr -d ' ')"
assert_eq "main: negative cache suppresses refetch" "$first" "$second"

# Space-path regression: cmd_main must handle a path containing a space.
: > "$GH_CALLS"
R_SPACE="$WORK/repos/path with space"; mkrepo "$R_SPACE" "josh/fix-88-bar" "repo-space"
GH_ISSUE_SYNC=1 "$GH_ISSUE" "$R_SPACE" >/dev/null   # first run populates cache
out_space="$("$GH_ISSUE" "$R_SPACE")"                # second run reads fresh cache
assert_eq "main: space in path -> correct title" "Title for #88" "$out_space"

# ---- Task 4: tmux entry registers @gh_issue ----
# Stub `tmux` to capture the `set -g @gh_issue <value>` it receives.
TMUX_OUT="$WORK/tmux_set"; : > "$TMUX_OUT"
cat > "$STUB_BIN/tmux" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "set" ]; then echo "\$@" >> "$TMUX_OUT"; fi
EOF
chmod +x "$STUB_BIN/tmux"
bash "$SCRIPT_DIR/../gh.tmux"
grep -q '@gh_issue' "$TMUX_OUT" && ok "tmux: sets @gh_issue" || bad "tmux: sets @gh_issue" "@gh_issue set" "not set"
grep -q 'gh-issue.sh' "$TMUX_OUT" && ok "tmux: points at gh-issue.sh" || bad "tmux: points at gh-issue.sh" "gh-issue.sh ref" "missing"
grep -q 'pane_current_path' "$TMUX_OUT" && ok "tmux: passes pane path" || bad "tmux: passes pane path" "pane_current_path" "missing"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
