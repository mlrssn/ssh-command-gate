#!/usr/bin/env bash
# Proves the gate by BREAKING it: every refusal below is a command an attacker would try with the key.
# Usage: tests/test.sh [shell]   (default sh; run it under busybox sh too if you have it: tests/test.sh "busybox sh")
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd); SH=${1:-sh}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/logger"; chmod +x "$T/bin/logger"   # keep syslog clean
export PATH="$T/bin:$PATH"
fails=0; ok() { if [ "$2" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
gate() { SSH_ORIGINAL_COMMAND="$1" $SH "$HERE/ssh-command-gate" "$T" 2>/dev/null; }
GA="python3 $HERE/gate-allow"

# 1. learn mode: records the encoded command and runs it
echo learn > "$T/ssh-command-gate.mode"
out=$(gate 'echo hello'); ok "learn mode runs the command" "$([ "$out" = hello ]; echo $?)"
ok "learn mode records it, encoded" "$(grep -q $'\techo hello\\\\n$' "$T/ssh-command-gate.learn"; echo $?)"

# 2. the encoding: gate-allow must produce exactly what the gate records, for tricky commands
CMDS=("uci -q get firewall.@redirect[0].dest_ip" 'echo "a\\b" | sed "s/x/y/"' $'line one\nline two' $'trailing\n' 'cat /etc/os-release | grep -E "^(ID|VERSION)="')
for c in "${CMDS[@]}"; do : > "$T/ssh-command-gate.learn"; gate "$c" >/dev/null
  rec=$(cut -f2- "$T/ssh-command-gate.learn"); mine=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from importlib.machinery import SourceFileLoader as L; m = L("ga", sys.argv[1] + "/gate-allow").load_module(); print(m.encode(sys.argv[2]), end="")' "$HERE" "$c")
  ok "encoding agrees: $(printf %s "$c" | head -c 40 | tr '\n' '/')" "$([ "$rec" = "$mine" ]; echo $?)"; done

# 3. enforce with an allow-list built by gate-allow
for c in "${CMDS[@]}"; do $GA literal "$c"; done > "$T/ssh-command-gate.allow"
echo enforce > "$T/ssh-command-gate.mode"
for c in "${CMDS[@]}"; do gate "$c" >/dev/null 2>&1; r=$?; [ "$c" = "${CMDS[0]}" ] || r=0   # uci may not exist here: judge by "not allowed"
  msg=$(SSH_ORIGINAL_COMMAND="$c" $SH "$HERE/ssh-command-gate" "$T" 2>&1 >/dev/null); ok "allowed command passes: $(printf %s "$c" | head -c 30 | tr '\n' '/')" "$([ "$msg" != "not allowed" ]; echo $?)"; done

# 4. what must be refused
deny() { msg=$(SSH_ORIGINAL_COMMAND="$2" $SH "$HERE/ssh-command-gate" "$T" 2>&1 >/dev/null); ok "REFUSED: $1" "$([ "$msg" = "not allowed" ]; echo $?)"; }
deny "a variant of an allowed command"          "uci -q get firewall.@redirect[1].dest_ip"
deny "allowed line + a smuggled second line"    $'line one\nline two\nid'
deny "an allowed line alone (whole command, not per line)" "line one"
deny "allowed command + ; another"               'echo "a\\b" | sed "s/x/y/"; id'
deny "allowed command + && another"              'echo "a\\b" | sed "s/x/y/" && id'
deny "a literal backslash-n posing as a newline"  'line one\nline two\n'
deny "an interactive shell (no command)"         ""
rm -f "$T/ssh-command-gate.mode"
deny "missing mode file means enforce"          "id"
ok "...and an allowed command still runs then" "$(out=$(gate $'line one\nline two' 2>&1); [ "$out" != "not allowed" ]; echo $?)"
echo garbage > "$T/ssh-command-gate.mode"
deny "an unknown mode means enforce"            "id"

# 5. gate-allow check / test agree with the gate
printf '1\t%s\n' 'echo hello\n' 'uci -q get firewall.@redirect[1].dest_ip\n' > "$T/replay.learn"
$GA check "$T/ssh-command-gate.allow" "$T/replay.learn" > "$T/check.out"; r=$?
ok "check reports the misses and exits 1" "$([ $r = 1 ] && grep -q '2 distinct' "$T/check.out"; echo $?)"
$GA test "$T/ssh-command-gate.allow" $'line one\nline two' >/dev/null; ok "test: MATCH for an allowed command" $?
$GA test "$T/ssh-command-gate.allow" $'line one\nline two\nid' >/dev/null; ok "test: NOMATCH for a smuggled line" "$([ $? = 1 ]; echo $?)"
$GA learned "$T/ssh-command-gate.learn" >/dev/null; ok "learned runs" $?

echo; [ $fails = 0 ] && echo "ALL PASS ($SH)" || { echo "$fails FAILED ($SH)"; exit 1; }
