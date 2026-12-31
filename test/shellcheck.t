#!/bin/sh
# test/shellcheck.t: every tracked shell file is shellcheck-clean.
# The suite carried 19 benign warnings once, which is how a real one goes
# unread: nobody scans a list that is always noise. Clean now, so any new
# warning is signal; each deliberate exception carries an inline
# `# shellcheck disable=` with its reason.
#
# SKIPS, saying so, when shellcheck is absent: a linter that silently does
# not run is worse than none, because the suite still reads green.
#
# Run from the REPO ROOT: `# shellcheck source=` resolves against the cwd.
# WHAT gets linted is DERIVED, not listed: every tracked file whose shebang
# is not python. A hand-kept list once left test/vm's shell files unlinted
# for months, and a list held in a variable left `*.t` literal; `set --`
# puts the derived list in command position. test/harness_lib has no
# shebang (linting it alone draws only SC2148); `-x` reaches it from the
# files that source it, which is the honest way to lint a sourced file.
# shellcheck source=test/harness_lib
. "$(dirname "$0")/harness_lib"
harness_init shellcheck

command -v shellcheck >/dev/null 2>&1 ||
  skip "shellcheck not installed (lint NOT run)"
cd "$HERE" || fail "cannot cd to $HERE"
set --
for _f in $(git ls-files); do
  [ "$(head -c 2 "$_f")" = '#!' ] || continue
  case "$(head -1 "$_f")" in *python*) continue ;; esac
  set -- "$@" "$_f"
done
# A derivation that finds nothing must FAIL, not lint an empty set green.
[ "$#" -ge 8 ] || fail "only $# shell file(s) found (expected 8+)"
shellcheck -x "$@" >&2 || fail "shellcheck found problems (above)"
pass "shellcheck clean ($# shell files)"
