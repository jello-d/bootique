#!/bin/sh
# jail.t - the suite really runs in test/jail, behind bootique's walls.
#   - TEST_JAILED is 1 (or `host`, only with a TEST_HOST_REASON said);
#   - every `mask` in test/jail.conf hides its directory: nothing in it;
#   - no file an install places is visible. That list is a second copy of
#     what jail.conf masks, deliberately: dropping a mask must fail HERE on
#     a box that has bootique installed, not pass because the list that
#     checks it shrank too.
# shellcheck source=test/harness_lib
. "$(dirname "$0")/harness_lib"
harness_init jail

case ${TEST_JAILED:-} in
  1|vm) ;;
  host) [ -n "${TEST_HOST_REASON:-}" ] ||
          fail "TEST_JAILED=host with no TEST_HOST_REASON" ;;
  *) fail "not jailed (TEST_JAILED='${TEST_JAILED:-}')" ;;
esac

if [ "$TEST_JAILED" = 1 ]; then
  _n=0
  while read -r _d _p; do
    [ "$_d" = mask ] || continue
    _n=$((_n + 1))
    [ ! -d "$_p" ] || [ -z "$(ls -A "$_p")" ] ||
      fail "mask $_p: the live directory shows through: $(ls -A "$_p")"
  done < "$HERE/test/jail.conf"
  [ "$_n" -gt 0 ] || fail "test/jail.conf declares no mask"

  for _f in /usr/libexec/bootique/bootique-desk \
            /usr/share/plymouth/themes/bootique/bootique.script \
            /boot/grub/themes/bootique/theme.txt \
            /etc/bootique/desks \
            /usr/lib/dracut/modules.d/90bootique-heads/module-setup.sh \
            /var/lib/bootique/crashes \
            /var/cache/bootique/desk; do
    [ ! -e "$_f" ] || fail "installed $_f is visible inside the jail"
  done
  pass "jail: jailed, $_n masks hold, no installed file visible"
else
  pass "jail: TEST_JAILED=$TEST_JAILED (walls not checked)"
fi
