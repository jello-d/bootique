#!/bin/sh
# desk.t - libexec/bootique-desk, which desk this box is at and which
# plymouth head is which monitor. Driven against fixture DRM sysfs trees,
# desk directories and a stubbed order command, asserting its answer:
#   - one desk holding every connected monitor: that desk, its heads in
#     the KERNEL'S LIST order (not connector_id order), primary resolved;
#   - an order it cannot read, or one missing a connector: heads still
#     listed, index `-`, and it says why;
#   - every way the data can be bad refuses that desk with a fault naming
#     the line, and a good desk beside it still matches;
#   - files root does not own, or others can write, are refused;
#   - a known desk with a monitor missing from the registry is a FAULT;
#     the laptop alone, or strangers, are not;
#   - one monitor, no desks, two GPUs, ambiguity, a monitor with no EDID,
#     two with one EDID: no layout, said why;
#   - exit 0 on every path.
# shellcheck source=test/harness_lib
. "$(dirname "$0")/harness_lib"
harness_init desk
S=$HERE/libexec/bootique-desk
ME=$(id -un)

mkdir -p "$T/bin"
# The order stub prints $ORDER_OUT; ORDER_FAIL makes it fail, as an
# unreadable /dev/dri does.
cat > "$T/bin/order" <<'EOF'
#!/bin/sh
if [ -n "${ORDER_FAIL:-}" ]; then echo "$ORDER_FAIL" >&2; exit 1; fi
printf '%s\n' "$ORDER_OUT"
EOF
chmod +x "$T/bin/order"

# conn <name> <id> [edid-text] [status] [card]: one sysfs connector.
conn() {
  _d="$F/drm/${5:-card0}-$1"
  mkdir -p "$_d"
  echo "${4:-connected}" > "$_d/status"
  echo 1920x1080 > "$_d/modes"
  echo "$2" > "$_d/connector_id"
  printf '%s' "${3-edid-of-$1}" > "$_d/edid"
}
# sha <edid-text>: its sha16, as the matcher computes it.
sha() { printf '%s' "$1" | sha256sum | cut -c1-16; }
E=$(sha edid-of-eDP-1); A=$(sha edid-of-DP-5); B=$(sha edid-of-DP-6)
X=$(sha edid-of-DP-7)

# fresh: laptop panel + two externals. DP-6 has the LOWER id but the kernel
# lists it LAST (a replug that reused a freed id): 516 600 520.
fresh() {
  F=$(mktemp -d "$T/case.XXXXXX")
  mkdir -p "$F/desks" "$F/lid/LID0"
  echo "state:      ${1:-open}" > "$F/lid/LID0/state"
  conn eDP-1 516; conn DP-5 600; conn DP-6 520
  conn HDMI-A-1 530 '' disconnected
  ORDER_OUT='card0 516 530 600 520'; ORDER_FAIL=
}
# desk <name> <lines...>: a desk dir with a panels file.
desk() {
  mkdir -p "$F/desks/$1"; _n=$1; shift
  printf '%s\n' "$@" > "$F/desks/$_n/panels"
  chmod 644 "$F/desks/$_n/panels"   # umask may leave it group-writable
}
home() {
  desk home "$E 0 0 1080 1440 900 builtin" "$A 90 1440 0 1440 2560" \
    "$B 0 2880 0 2560 1440 primary"
}
run() {
  env BS_DRM_ROOT="$F/drm" BS_DESKS="$F/desks" BS_OWNER="${OWNER:-$ME}" \
    BS_LID="$F/lid" BS_DRM_ORDER="$T/bin/order" ORDER_OUT="$ORDER_OUT" \
    ORDER_FAIL="$ORDER_FAIL" sh "$S"
  _rc=$?
  [ "$_rc" = 0 ] || fail "exit $_rc: it must always exit 0"
}
has() {   # has <output> <line>: that exact line
  printf '%s\n' "$1" | grep -qxF -- "$2" \
    || fail "expected line '$2' in:$NL$1"
}
lacks() {
  printf '%s\n' "$1" | grep -q -- "$2" && fail "unexpected '$2' in:$NL$1"
  return 0
}
NL='
'

# --- one desk holds every monitor: its heads in the kernel's list order -----
fresh; home
_o=$(run)
[ "$_o" = "desk home
head 0 eDP-1 $E 0 0 1080 1440 900 builtin
head 1 DP-5 $A 90 1440 0 1440 2560 -
head 2 DP-6 $B 0 2880 0 2560 1440 primary
primary DP-6
order ok" ] || fail "full match, list order:$NL$_o"
pass "a matched desk: heads in list order, not id order"

# --- the order cannot be read: heads listed, index unknown, said why --------
fresh; home; ORDER_FAIL="cannot open /dev/dri/card0: Permission denied"
_o=$(run)
has "$_o" "head - DP-6 $B 0 2880 0 2560 1440 primary"
has "$_o" "order unread cannot open /dev/dri/card0: Permission denied"
fresh; home; ORDER_OUT='card0 516 600'
_o=$(run)
has "$_o" "order unread connector 520 is not in the kernel's list"
lacks "$_o" "^head [0-9]"
fresh; home; ORDER_OUT='card1 516 600 520'
has "$(run)" "order unread the kernel lists no connectors on card0"
pass "an unreadable or incomplete order: index '-', and why"

# --- primary: flagged, else open lid's panel, else first unrotated ----------
fresh open; desk home "$E 180 0 1080 1440 900 builtin" \
  "$A 90 1440 0 1440 2560" "$B 0 2880 0 2560 1440"
has "$(run)" "primary eDP-1"   # the open lid's panel, though rotated
fresh closed; desk home "$E 180 0 1080 1440 900 builtin" \
  "$A 90 1440 0 1440 2560" "$B 0 2880 0 2560 1440"
has "$(run)" "primary DP-6"    # lid closed: the first unrotated
fresh closed; desk home "$E 180 0 1080 1440 900 builtin" \
  "$A 90 1440 0 1440 2560" "$B 270 2880 0 2560 1440"
has "$(run)" "primary eDP-1"   # every one rotated: the first head
pass "primary: flagged, open lid, first unrotated, first"

# --- a desk listing more than is connected still matches; comments ok -------
fresh; desk home "# written by tackup" "" "$E 0 0 1080 1440 900 builtin" \
  "$A 90 1440 0 1440 2560" "$B 0 2880 0 2560 1440" "$X 0 5440 0 2560 1440"
has "$(run)" "desk home"
pass "a superset desk matches; blank and # lines allowed"

# --- ambiguous, no desks dir, one monitor, two GPUs -------------------------
fresh; home; desk work "$E 0 0 0 1 1" "$A 0 0 0 1 1" "$B 0 0 0 1 1"
has "$(run)" "none ambiguous: desks home work each hold these monitors"
fresh; rmdir "$F/desks"
has "$(run)" "none no desks declared ($F/desks)"
fresh; home; echo disconnected > "$F/drm/card0-DP-5/status"
echo disconnected > "$F/drm/card0-DP-6/status"
has "$(run)" "none 1 monitor(s): nothing to lay out"
fresh; home; : > "$F/drm/card0-DP-6/modes"; : > "$F/drm/card0-DP-5/modes"
has "$(run)" "none 1 monitor(s): nothing to lay out"
fresh; home; conn DP-1 700 edid-of-DP-1 connected card1
_o=$(run)
has "$_o" "none monitors on 2 GPUs (card0 card1): plymouth's head order\
 across GPUs is not predictable"
pass "ambiguous, undeclared, single, modeless, two-GPU: no layout"

# --- monitors that cannot be identified -------------------------------------
fresh; home; conn DP-6 520 ''
has "$(run)" "none DP-6 has no EDID, so it cannot be identified"
fresh; home; conn DP-6 520 edid-of-DP-5
has "$(run)" "none two monitors share one EDID ($A)"
pass "no EDID, or a shared EDID: no layout"

# --- bad data refuses the desk, names the line; a good desk still wins ------
bad() {   # bad <panels line> <reason>
  fresh; home; desk junk "$E 0 0 0 1 1" "$1"
  _o=$(run)
  has "$_o" "fault desk junk refused: line 2: $2"
  has "$_o" "desk home"
}
bad "$A 45 0 0 1 1" "rot '45' is not 0/90/180/270"
bad "${A%?} 0 0 0 1 1" "edid hash '${A%?}' is not 16 hex"
bad "$(echo "$A" | tr a-f A-F) 0 0 0 1 1 builtin" \
  "edid hash '$(echo "$A" | tr a-f A-F)' is not hex"
bad "$A 0 0 0 0 1" "size '0 1' is not positive"
bad "$A 0 0 0 1 -1" "size '1 -1' is not positive"
bad "$A 0 1.5 0 1 1" "position '1.5 0' is not integers"
bad "$A 0 0 - 1 1" "position '0 -' is not integers"
bad "$A 0 0 1- 1 1" "position '0 1-' is not integers"
bad "$A 0 0 0 1 1 foo" "unknown flag 'foo'"
bad "$A 0 0 0 1 1 primary primary" "flag 'primary' twice"
bad "$A 0 0 0 1" "wants 6 to 8 fields"
bad "$A 0 0 0 1 1 builtin primary x" "wants 6 to 8 fields"
bad "$E 0 0 0 1 1" "$E listed twice"
fresh; home; desk junk "$E 0 0 0 1 1 primary" "$A 0 0 0 1 1 primary"
has "$(run)" "fault desk junk refused: 2 panels flagged primary"
fresh; home; mkdir -p "$F/desks/empty"; : > "$F/desks/empty/panels"
chmod 644 "$F/desks/empty/panels"
mkdir -p "$F/desks/nofile"
_o=$(run)
has "$_o" "fault desk empty refused: no panels listed"
has "$_o" "fault desk nofile refused: no panels file"
fresh; home; mkdir -p "$F/desks/b@d"
has "$(run)" "fault desk 'b@d': name is not [A-Za-z0-9._-]"
fresh; desk home "$E 0 -1080 -5 1440 900 builtin" "$A 0 0 0 1 1" \
  "$B 0 1 0 1 1"
has "$(run)" "head 0 eDP-1 $E 0 -1080 -5 1440 900 builtin"
pass "bad panels data: the desk refused, the line named"

# --- ownership ------------------------------------------------------------
fresh; home; OWNER=somebody-else
has "$(run)" "fault desk home refused: owned by $ME, not somebody-else"
OWNER=
fresh; home; chmod o+w "$F/desks/home/panels"
has "$(run)" "fault desk home refused: group- or world-writable"
fresh; home; chmod g+w "$F/desks/home/panels"
has "$(run)" "fault desk home refused: group- or world-writable"
pass "panels root does not own, or others can write: refused"

# --- a known desk not fully registered is a FAULT; strangers are not -------
fresh; desk home "$E 0 0 0 1 1 builtin" "$A 0 0 0 1 1"
_o=$(run)
has "$_o" "fault monitors in a known desk (DP-5) beside unregistered ones:\
 DP-6 ($B); let hwdp see this desk in a session, then run tackup"
has "$_o" "none the desk is not fully registered"
fresh; desk home "$E 0 0 0 1 1 builtin" "$A 0 0 0 1 1"
desk work "$E 0 0 0 1 1 builtin" "$B 0 0 0 1 1"
_o=$(run)
has "$_o" "fault every monitor is registered (DP-5 DP-6) but no desk holds\
 them all: let hwdp record this arrangement, then run tackup"
fresh; desk home "$E 0 0 0 1 1 builtin" "$X 0 0 0 1 1"
_o=$(run)
has "$_o" "none no desk declares these monitors"
lacks "$_o" "^fault"
pass "a half-registered desk FAULTs; the laptop with strangers does not"

# --- --script: the desk written into a copy of the theme -------------------
TH=$T/theme.script
printf '%s\n' 'before = 1;' '# @bootique-desk: the heads go after this' \
  'after = 1;' > "$TH"
gen() {   # gen: stdout to $F/out, stderr to $F/err
  env BS_DRM_ROOT="$F/drm" BS_DESKS="$F/desks" BS_OWNER="${OWNER:-$ME}" \
    BS_LID="$F/lid" BS_DRM_ORDER="$T/bin/order" ORDER_OUT="$ORDER_OUT" \
    ORDER_FAIL="$ORDER_FAIL" sh "$S" --script "${1:-$TH}" \
    > "$F/out" 2> "$F/err"
  _rc=$?
  [ "$_rc" = 0 ] || fail "--script exit $_rc: $(cat "$F/err")"
}
unchanged() {
  cmp -s "$F/out" "$TH" || fail "theme changed, expected as is:$NL$(cat \
    "$F/out")"
  grep -q "$1" "$F/err" || fail "stderr lacks '$1':$NL$(cat "$F/err")"
}
fresh; home; gen
[ "$(cat "$F/out")" = 'before = 1;
# @bootique-desk: the heads go after this
desk_n = 3;
desk_ui = 2;
desk_rot[0] = 0;
desk_lw[0] = 1440;
desk_lh[0] = 900;
desk_img[0] = "desk-0.png";
desk_rot[1] = 90;
desk_lw[1] = 1440;
desk_lh[1] = 2560;
desk_img[1] = "desk-1.png";
desk_rot[2] = 0;
desk_lw[2] = 2560;
desk_lh[2] = 1440;
desk_img[2] = "desk-2.png";
after = 1;' ] || fail "--script wrote:$NL$(cat "$F/out")"
grep -qx 'bootique-desk: desk home' "$F/err" || fail "stderr: $(cat "$F/err")"
# the primary turned: the label goes on the first UPRIGHT head
fresh; desk home "$E 0 0 1080 1440 900 builtin" "$A 90 1440 0 1440 2560" \
  "$B 0 2880 0 2560 1440" ; desk home "$E 180 0 0 1 1" "$A 90 0 0 1 1 primary" \
  "$B 0 0 0 1 1"
gen; grep -qx 'desk_ui = 2;' "$F/out" || fail "turned primary: $(cat "$F/out")"
fresh; desk home "$E 180 0 0 1 1" "$A 90 0 0 1 1" "$B 270 0 0 1 1"; gen
unchanged "desk not laid out (no upright monitor for the label): mirrored"
fresh; home; ORDER_FAIL=denied; gen
unchanged "desk not laid out (the head order is not known): mirrored"
fresh; gen; unchanged "bootique-desk: none no desk declares these monitors"
fresh; desk home "$E 45 0 0 1 1"; gen
unchanged "bootique-desk: fault desk home refused"
fresh; home; grep -v '@bootique-desk' "$TH" > "$F/nomark"; gen "$F/nomark"
cmp -s "$F/out" "$F/nomark" || fail "a theme without the marker was changed"
grep -q "has no '# @bootique-desk' line: mirrored" "$F/err" \
  || fail "no marker, not said: $(cat "$F/err")"
pass "--script: the desk written after the marker, or the theme as is"

echo "  ok   desk: all cases"
