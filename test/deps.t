#!/bin/sh
# test/deps.t - `setup.sh deps` and the deps half of `check` (shared-notes
# _install-placement.md, "setup.sh deps"):
#   - deps prints share/deps validated, takes no option (exit 1), and an
#     unknown verb exits 2, which a provisioner reads as "not adopted";
#   - check: a missing runtime dep FAILs naming its package (or saying it is
#     not apt), a missing test dep WARNs, optional deps are never probed, a
#     failing list claims no OK, a malformed list is named;
#   - deps install: a bad scope exits 1, a miss is one sudo apt-get that
#     says it needs root; install off a terminal fails naming that command
#     and runs no apt, under an integrator it only warns;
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
  1:*"unknown kind 'deb'"*"[FAIL] list is malformed"*) ;;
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

# check's FAIL names the remedy, the one command that installs
printf 'runtime cmd no-such-r pkg-r\n' > "$L"
_o=$(chk) || :
case $_o in *"run: $S deps install (it needs root"*) ;;
  *) fail "check's runtime FAIL did not name the remedy: $_o" ;; esac

# --- deps install, and install's deps hook (deps_install, deps_ensure) ------
# One runtime dep, a file the stub apt-get creates; sudo and apt only log.
# The stub sudo clears the env as the real one does, so the stubs take their
# paths baked in. install runs with grub and plymouth absent: it places
# nothing, so a hook that lets it through touches no system path.
D=$T/dstub DLOG=$T/dlog DHAVE=$T/dhave
mkdir -p "$D"
printf '%s\n' '#!/bin/sh' "echo \"apt-get \$*\" >> '$DLOG'" 'shift' \
  "for p; do : > '$DHAVE'-\"\${p#pkg-}\"; done" > "$D/apt-get"
# shellcheck disable=SC2016  # the stub's body expands when the stub runs
printf '%s\n' '#!/bin/sh' "echo \"sudo \$*\" >> '$DLOG'" \
  'exec env -i PATH="$PATH" HOME="$HOME" "$@"' > "$D/sudo"
chmod +x "$D/apt-get" "$D/sudo"
printf 'runtime file %s-a pkg-a\n' "$DHAVE" > "$T/dlist"
# The system is a seam too: these cases assert the apt path, whatever box
# the suite runs on.
printf 'ID=ubuntu\nID_LIKE=debian\n' > "$T/os-release"
di() {   # setup.sh off a terminal, the stubs first on PATH, the list a seam
  env -i PATH="$D:/usr/bin:/bin" HOME="$T" NO_COLOR=1 \
    BS_DEPS_LIST="$T/dlist" GRUB_MKCONFIG=no-such-grub-mkconfig \
    BS_THEMEDIR="$T/none/bootique" DEPS_OS_RELEASE="$T/os-release" \
    ${DI_INT:+DEPS_INTEGRATOR="$DI_INT"} \
    sh "$S" "$@" < /dev/null
}
_rc=0; di deps install bogus >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps install took a bad scope (exit $_rc)"
[ ! -e "$DLOG" ] || fail "deps install with a bad scope ran apt"
rm -f "$DLOG" "$DHAVE-a"
di deps install > "$T/di.out" 2>&1 \
  || fail "deps install failed: $(cat "$T/di.out")"
[ -e "$DHAVE-a" ] || fail "deps install did not install the missing dep"
grep -qx 'sudo apt-get install pkg-a' "$DLOG" \
  || fail "deps install was not one sudo apt-get: $(cat "$DLOG")"
grep -q 'needs root' "$T/di.out" \
  || fail "deps install did not say root is needed: $(cat "$T/di.out")"
rm -f "$DLOG" "$DHAVE-a"
_rc=0; _o=$(di install 2>&1) || _rc=$?
[ "$_rc" = 1 ] \
  || fail "an install off a terminal with a dep missing exited $_rc: $_o"
case $_o in *'deps install (it needs root'*) ;;
  *) fail "the failed install did not name the command: $_o" ;; esac
case $_o in *ABORTED*) fail "the failed install read as a bug: $_o" ;; esac
[ ! -e "$DLOG" ] || fail "an install off a terminal ran apt"
_o=$(DI_INT=drydock di install 2>&1) \
  || fail "under an integrator, a missing dep failed the install: $_o"
case $_o in *'WARNING: missing runtime dep'*) ;;
  *) fail "under an integrator, the miss was not named: $_o" ;; esac
[ ! -e "$DLOG" ] || fail "an install under an integrator ran apt"

pass "deps: the verb and deps install, the install hook, check, need_dep"
