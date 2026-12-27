#!/bin/sh
# crashwatch.t - the plymouthd crash watch (lib/crashwatch_lib), driven
# against test/stub-journalctl fixtures and a scratch archive. Asserts: no
# crash and an unreadable journal each say so; only real crashes count (a
# TERM is not one); each unacknowledged crash is its own FAULT naming its
# stack and its core; install MOVES a core out of the coredump store; ack
# silences exactly what it acknowledged; a later crash with the same stack
# reads KNOWN, with another reads NEW; only the newest cores are kept.
set -eu
# shellcheck source=test/harness_lib
. "$(dirname "$0")/harness_lib"
harness_init crashwatch

FIX=$T/journal; STORE=$T/coredump; ARCH=$T/crashes
mkdir -p "$FIX" "$STORE" "$T/sbin"
printf '#!/bin/sh\nexec "$@"\n' > "$T/sbin/sudo"; chmod +x "$T/sbin/sudo"
printf '%s\n' '-2 b1 x' '-1 b2 y' ' 0 b3 z' > "$FIX/boots"

# cw <function> [args]: the lib's function in a fresh shell, as setup.sh
# would call it, with the markers it relies on.
cw() {
  ( PATH="$T/sbin:$PATH" JOURNALCTL="$HERE/test/stub-journalctl" \
    JOURNAL_FIX="$FIX" BS_CRASH_DIR="$ARCH" BS_CRASH_KEEP="${KEEP:-3}" \
    PKG=bootique _root=/pkg
    export JOURNAL_FIX
    # shellcheck disable=SC2329 # called by the sourced lib, not here
    ok()   { printf '[OK] %s\n' "$1"; }
    # shellcheck disable=SC2329 # called by the sourced lib
    warn() { printf '[WARN] %s\n' "$1"; }
    # shellcheck disable=SC2329 # called by the sourced lib
    fault() { printf '[FAULT] %s\n' "$1"; }
    # shellcheck disable=SC2329 # called by the sourced lib
    bad()  { printf '[FAIL] %s\n' "$1"; }
    # shellcheck source=lib/crashwatch_lib
    . "$HERE/lib/crashwatch_lib"
    "$@" )
}
# exit <usec> <boot> <code> <status> [unit]: append a unit-exit record.
exit_rec() {
  printf '%s\n' "__REALTIME_TIMESTAMP=$1" "_BOOT_ID=$2" "EXIT_CODE=$3" \
    "EXIT_STATUS=$4" >> "$FIX/exits"
  printf 'UNIT=%s\n\n' "${5:-plymouth-start.service}" >> "$FIX/exits"
}
# record <boot> <address-prefix> [fn]: a coredump record with the real
# stack; fn is what a SECOND thread was doing, which must not matter.
record() {
  { echo 'Process 483 (plymouthd) of user 0 dumped core.'; echo
    echo 'Stack trace of thread 483:'
    echo "#0  0x${2}d84 ply_list_get_first_node (libply.so.5 + 0x8d84)"
    echo "#1  0x${2}5b9 ply_keyboard_remove_input_handler (libply-sc + 0x1)"
    echo "#2  0x${2}21e stop_script_animation (script.so + 0x1021e)"
    echo "#3  0x${2}3c6 n/a (script.so + 0x103c6)"
    echo; echo 'Stack trace of thread 510:'
    echo "#0  0x${2}000 ${3:-poll} (libc.so.6 + 0x1)"; } > "$FIX/record.$1"
}
core() {
  echo "core of $1" > "$STORE/core.plymouthd.0.$1.zst"
  echo "$STORE/core.plymouthd.0.$1.zst" > "$FIX/corefile.$1"
}
BA=aaaaaaaa11111111; BB=bbbbbbbb22222222; BC=cccccccc33333333
TA=1790000000000000; TB=1791000000000000; TC=1792000000000000

# --- nothing to report, said with its count -----------------------------
cw crash_check > "$T/o"
grep -qx '\[OK\] no plymouthd crash in 3 retained boots' "$T/o" \
  || fail "no crash, not counted: $(cat "$T/o")"

# --- an unreadable journal is NOT "no crash" -----------------------------
: > "$FIX/unreadable"
cw crash_check > "$T/o"
grep -q '^\[FAULT\] plymouthd crash watch NOT run' "$T/o" \
  || fail "an unreadable journal read as clean: $(cat "$T/o")"
cw crash_ack > "$T/o" 2>&1 && fail "ack succeeded on an unreadable journal"
rm -f "$FIX/unreadable"

# --- two crashes and one stop that is not a crash ------------------------
exit_rec "$TA" "$BA" dumped 11; record "$BA" 7a391bad; core "$BA"
exit_rec "$TB" "$BB" killed 11
exit_rec 1791500000000000 dddddddd44444444 killed 15
cw crash_check > "$T/o"
[ "$(grep -c '^\[FAULT\] plymouthd CRASHED' "$T/o")" = 2 ] \
  || fail "want 2 crash FAULTs (TERM is not a crash): $(cat "$T/o")"
grep 'CRASHED' "$T/o" | head -n 1 | grep -q 'stack [0-9a-f]\{8\}, NEW;' \
  || fail "the cored crash does not name a NEW stack: $(cat "$T/o")"
grep -q 'core in the coredump store' "$T/o" \
  || fail "a core in the store is not reported there: $(cat "$T/o")"
grep 'CRASHED' "$T/o" | tail -n 1 | grep -q 'no stack.*core none captured' \
  || fail "a crash with no record is not said so: $(cat "$T/o")"
grep -q '^\[FAULT\] read, then acknowledge: /pkg/setup.sh ack-crashes' "$T/o" \
  || fail "the FAULT does not name the command: $(cat "$T/o")"
grep -q '\[FAIL\]' "$T/o" && fail "a crash is not drift; it must never FAIL"

# --- install's half MOVES the core out before it ages out ----------------
DA=$ARCH/$TA-aaaaaaaa
cw crash_preserve > "$T/o"
[ -f "$DA/core.plymouthd.0.$BA.zst" ] \
  || fail "core not preserved: $(ls -R "$ARCH")"
[ -e "$STORE/core.plymouthd.0.$BA.zst" ] && fail "core copied, not moved"
grep -q 'ply_keyboard_remove_input_handler' "$DA/info.txt" \
  || fail "the preserved crash has no stack text"
[ -d "$ARCH/$TB-bbbbbbbb" ] || fail "a coreless crash got no record dir"
[ "$(stat -c %a "$DA")" = 700 ] || fail "crash dir not 0700"
[ "$(stat -c %a "$DA/core.plymouthd.0.$BA.zst")" = 600 ] \
  || fail "preserved core not 0600 (plymouthd may hold a passphrase)"
cw crash_preserve > "$T/o"
[ -s "$T/o" ] && fail "a second preserve was not a no-op: $(cat "$T/o")"
cw crash_check > "$T/o"
grep -q "core preserved in $DA" "$T/o" || fail "preserved core not reported"
[ "$(grep -c '^\[FAULT\] plymouthd CRASHED' "$T/o")" = 2 ] \
  || fail "preserving silenced a crash; only ack may"

# --- ack silences exactly what it acknowledged ----------------------------
cw crash_ack > "$T/o"
[ "$(wc -l < "$ARCH/acked")" = 2 ] || fail "ack recorded $(cat "$ARCH/acked")"
cw crash_check > "$T/o"
grep -q 'FAULT\|WARN' "$T/o" \
  && fail "acknowledged crashes still report: $(cat "$T/o")"
grep -qx '\[OK\] plymouthd crashes: 2 in 3 retained boots, all acknowledged' \
  "$T/o" || fail "acknowledged crashes not counted: $(cat "$T/o")"
cw crash_ack > "$T/o"
grep -q 'no unacknowledged' "$T/o" || fail "a second ack: $(cat "$T/o")"
[ "$(wc -l < "$ARCH/acked")" = 2 ] || fail "a second ack grew the record"

# --- a NEW crash warns again; the same bug at new addresses is KNOWN ------
exit_rec "$TC" "$BC" dumped 11; record "$BC" 55aa00ff epoll_wait
core "$BC"
cw crash_check > "$T/o"
[ "$(grep -c '^\[FAULT\] plymouthd CRASHED' "$T/o")" = 1 ] \
  || fail "a new crash after ack: $(cat "$T/o")"
grep -q 'KNOWN (1 acknowledged)' "$T/o" \
  || fail "the same stack at other addresses is not KNOWN: $(cat "$T/o")"
sed -i 's/stop_script_animation/other_frame/' "$FIX/record.$BC"
cw crash_check > "$T/o"
grep -q ', NEW;' "$T/o" || fail "a different stack read as known: $(cat "$T/o")"

# --- only the newest BS_CRASH_KEEP keep their core; the stack stays -------
KEEP=1 cw crash_ack > "$T/o"
[ -f "$ARCH/$TC-cccccccc/core.plymouthd.0.$BC.zst" ] \
  || fail "the newest core was pruned"
[ -e "$DA/core.plymouthd.0.$BA.zst" ] && fail "an older core was kept past 1"
[ -f "$DA/info.txt" ] || fail "pruning took the stack text too"
grep -q 'dropped an older plymouthd core' "$T/o" || fail "prune was silent"

pass "crash watch: counted, unreadable, preserve, ack, known/new, prune"
