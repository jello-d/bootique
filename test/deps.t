#!/bin/sh
# test/deps.t - `setup.sh deps` and the deps half of `check` (shared-notes
# _install-placement.md, "setup.sh deps"):
#   - deps prints share/deps validated, takes no option (exit 1), and an
#     unknown verb exits 2, which a provisioner reads as "not adopted";
#   - check: a missing runtime dep FAILs naming its package (or saying it is
#     not apt), a missing test dep WARNs, optional deps are never probed, a
#     failing list claims no OK, a malformed list is named;
#   - need_dep: present returns, missing skips naming the package from the
#     list, undeclared fails.
# check runs with grub and plymouth made absent, so only its deps stage
# reads anything.
# shellcheck source=test/harness_lib
. "$(dirname "$0")/harness_lib"
harness_init deps
S=$HERE/setup.sh
# shellcheck source=lib/deps_lib
. "$HERE/lib/deps_lib"

# --- deps: the validated list, no option, the usage exit --------------------
_o=$(sh "$S" deps) || fail "setup.sh deps failed"
[ "$_o" = "$(deps_lines < "$HERE/share/deps")" ] ||
  fail "deps did not print the validated share/deps"
[ -n "$_o" ] || fail "deps printed nothing"
_rc=0; sh "$S" deps --system >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps took an option (exit $_rc)"
_rc=0; sh "$S" no-such-verb >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown verb exited $_rc, not the usage exit 2"

# --- check: runtime FAILs, test WARNs, optional unprobed --------------------
chk() {
  env -i PATH="/usr/bin:/bin" NO_COLOR=1 BS_DEPS_LIST="$L" \
    GRUB_MKCONFIG=no-such-grub-mkconfig BS_THEMEDIR="$T/none/bootique" \
    sh "$S" check 2>&1
}
L=$T/list
printf 'runtime cmd sh dash\nruntime cmd no-such-r pkg-r\n' > "$L"
printf 'test cmd no-such-t pkg-t\noptional cmd no-such-o pkg-o\n' >> "$L"
printf 'runtime cmd no-such-n - # built elsewhere\n' >> "$L"
_rc=0; _o=$(chk) || _rc=$?
[ "$_rc" = 1 ] || fail "a missing runtime dep left check at exit $_rc: $_o"
case $_o in *"[FAIL] missing runtime dep: cmd no-such-r (install pkg-r)"*) ;;
  *) fail "a missing runtime dep was not a FAIL naming pkg-r: $_o" ;; esac
case $_o in *"[WARN] missing test dep: cmd no-such-t (install pkg-t)"*) ;;
  *) fail "a missing test dep was not a WARN naming pkg-t: $_o" ;; esac
case $_o in *"missing runtime dep: cmd no-such-n (not an apt package"*) ;;
  *) fail "a missing - dep was not named as not apt: $_o" ;; esac
case $_o in *no-such-o*) fail "an optional dep was probed: $_o" ;; esac
case $_o in *"runtime and test deps present"*)
  fail "a failing deps check also claimed OK: $_o" ;; esac

printf 'runtime cmd sh dash\ntest cmd no-such-t pkg-t\n' > "$L"
_rc=0; _o=$(chk) || _rc=$?
[ "$_rc" = 0 ] || fail "a missing TEST dep failed check (exit $_rc): $_o"

printf 'runtime cmd sh dash\noptional cmd no-such-o pkg-o\n' > "$L"
_rc=0; _o=$(chk) || _rc=$?
case $_rc:$_o in
  0:*"[OK]   1 runtime and test deps present; 1 optional not probed"*) ;;
  *) fail "a good list was not counted (exit $_rc): $_o" ;; esac

printf 'runtime deb x y\n' > "$L"
_rc=0; _o=$(chk) || _rc=$?
case $_rc:$_o in
  1:*"unknown kind 'deb'"*"[FAIL] share/deps is malformed"*) ;;
  *) fail "a malformed list was not named (exit $_rc): $_o" ;; esac

# --- need_dep: present, missing naming its package, undeclared --------------
printf 'test cmd sh dash\ntest cmd no-such-h pkg-h\n' > "$L"
( BS_DEPS_LIST=$L; need_dep cmd sh; echo present ) > "$T/o" 2>&1 ||
  fail "need_dep stopped on a present dep: $(cat "$T/o")"
grep -qx present "$T/o" || fail "need_dep did not return: $(cat "$T/o")"
_rc=0; ( BS_DEPS_LIST=$L; need_dep cmd no-such-h; echo went-on ) \
  > "$T/o" 2>&1 || _rc=$?
case $_rc:$(cat "$T/o") in
  "0:skip deps: needs cmd no-such-h (install pkg-h)") ;;
  *) fail "need_dep did not skip naming pkg-h (exit $_rc): $(cat "$T/o")" ;;
esac
_rc=0; ( BS_DEPS_LIST=$L; need_dep cmd undeclared-z ) > "$T/o" 2>&1 ||
  _rc=$?
case $_rc:$(cat "$T/o") in
  1:*"does not declare it"*) ;;
  *) fail "need_dep accepted an undeclared dep (exit $_rc): $(cat "$T/o")" ;;
esac

pass "deps: the verb, the usage exit, check's deps stage, need_dep"
