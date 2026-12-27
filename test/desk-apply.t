#!/bin/sh
# desk-apply.t - libexec/bootique-desk-apply, the shutdown step that lays
# the splash out on the desk. Driven against fixture DRM sysfs, desks, a
# theme dir, and stubbed mount and convert, asserting what plymouth would
# load and what the step says:
#   - a matched desk: a NEW directory under the run dir holds the theme,
#     the desk-written script and each head's slice, and is bound over the
#     theme dir; the installed theme is never written;
#   - a slice for a turned monitor is turned ANTI-clockwise by its angle,
#     cached by content and angle, and a second run turns nothing;
#   - no desk, a missing or foreign-owned slice, no convert, a failed turn,
#     a failed mount: no layout (the theme as installed), and why;
#   - a second run sees its copy in place and says so;
#   - it exits 0 on every path.
# shellcheck source=test/harness_lib
. "$(dirname "$0")/harness_lib"
harness_init desk-apply
S=$HERE/libexec/bootique-desk-apply
ME=$(id -un)
NL='
'

mkdir -p "$T/bin"
cat > "$T/bin/order" <<'EOF'
#!/bin/sh
echo 'card0 516 600 520'
EOF
# mount --bind SRC DST is RECORDED, not done; MOUNT_FAILS refuses.
cat > "$T/bin/mount" <<'EOF'
#!/bin/sh
[ -n "${MOUNT_FAILS:-}" ] && { echo "mount: not permitted" >&2; exit 32; }
[ "$1" = --bind ] || { echo "mount: expected --bind: $*" >&2; exit 2; }
printf '%s %s\n' "$2" "$3" > "$F/mounted"
EOF
# convert SRC -rotate ANG png:DEST: records the call, writes SRC+ANG.
cat > "$T/bin/convert" <<'EOF'
#!/bin/sh
echo "$*" >> "$F/converted"
[ -n "${CONVERT_FAILS:-}" ] && exit 1
{ cat "$1"; echo " turned $3"; } > "${4#png:}"
EOF
chmod +x "$T/bin/order" "$T/bin/mount" "$T/bin/convert"

conn() {   # conn <name> <id>
  mkdir -p "$F/drm/card0-$1"
  echo connected > "$F/drm/card0-$1/status"
  echo 1920x1080 > "$F/drm/card0-$1/modes"
  echo "$2" > "$F/drm/card0-$1/connector_id"
  printf 'edid-of-%s' "$1" > "$F/drm/card0-$1/edid"
}
sha() { printf 'edid-of-%s' "$1" | sha256sum | cut -c1-16; }
E=$(sha eDP-1); A=$(sha DP-5); B=$(sha DP-6)
CACHE=$T/cache    # shared by every case: the second-run case needs it

fresh() {
  F=$(mktemp -d "$T/case.XXXXXX")
  mkdir -p "$F/desks/home" "$F/theme" "$F/lid/LID0"
  echo "state: open" > "$F/lid/LID0/state"
  conn eDP-1 516; conn DP-5 600; conn DP-6 520
  printf '%s\n' "$E 0 0 0 1440 900 builtin primary" \
    "$A 90 1440 0 1440 2560" "$B 0 2880 0 2560 1440" \
    > "$F/desks/home/panels"
  for _h in "$E" "$A" "$B"; do echo "slice $_h" > "$F/desks/home/$_h.png"
  done
  chmod 644 "$F/desks/home/panels" "$F/desks/home"/*.png
  sed -n '1,/^# @bootique-desk/p' "$HERE/plymouth/bootique.script" \
    > "$F/theme/bootique.script"
  echo png > "$F/theme/background.png"
  cp -R "$F/theme" "$F/theme.orig"
  : > "$F/converted"
}
run() {
  env PATH="$T/bin:$PATH" F="$F" BS_THEMEDIR="${THEMEDIR:-$F/theme}" \
    BS_DESKS="$F/desks" BS_DESK_RUN="$F/run" BS_DESK_CACHE="$CACHE" \
    BS_DESK_BIN="$HERE/libexec/bootique-desk" BS_OWNER="${OWNER:-$ME}" \
    BS_DRM_ROOT="$F/drm" BS_DRM_ORDER="$T/bin/order" BS_LID="$F/lid" \
    BS_CONVERT="${CONVERT:-convert}" sh "$S"
  _rc=$?
  [ "$_rc" = 0 ] || fail "exit $_rc: it must always exit 0"
}
untouched() {
  diff -r "$F/theme" "$F/theme.orig" >/dev/null \
    || fail "the INSTALLED theme was written; only a copy may be"
}
nomount() { [ -f "$F/mounted" ] && fail "bound a copy: $(cat "$F/mounted")"
  return 0; }
said() { case $1 in *"$2"*) ;; *) fail "expected '$2' in: $1" ;; esac; }

# --- a matched desk: a copy, the desk in its script, slices, bound ----------
fresh; _o=$(run)
said "$_o" "bootique-desk: desk home laid out on 3 monitors"
[ -f "$F/mounted" ] || fail "nothing was bound: $_o"
_src=$(cut -d' ' -f1 "$F/mounted"); _dst=$(cut -d' ' -f2 "$F/mounted")
[ "$_dst" = "$F/theme" ] || fail "bound over $_dst, not the theme dir"
case $_src in "$F/run/theme."*) ;; *) fail "bound from $_src" ;; esac
untouched
grep -qx 'desk_n = 3;' "$_src/bootique.script" \
  || fail "the copy's script has no desk: $(grep desk_ "$_src/bootique.script")"
cmp -s "$_src/background.png" "$F/theme/background.png" \
  || fail "the rest of the theme was not copied"
# head order 516 600 520: eDP-1, DP-5 (turned 90), DP-6
[ "$(cat "$_src/desk-0.png")" = "slice $E" ] || fail "desk-0 is not eDP-1's"
[ "$(cat "$_src/desk-1.png")" = "slice $A${NL} turned -90" ] \
  || fail "desk-1 (DP-5, turned 90) not turned -90: $(cat "$_src/desk-1.png")"
[ "$(cat "$_src/desk-2.png")" = "slice $B" ] || fail "desk-2 is not DP-6's"
[ "$(grep -c . "$F/converted")" = 1 ] || fail "turns: $(cat "$F/converted")"
pass "a matched desk: a bound copy with the desk and its slices"

# --- the turn is cached: a second box state turns nothing -------------------
fresh; run >/dev/null
[ -s "$F/converted" ] && fail "a cached turn was redone: $(cat "$F/converted")"
[ "$(cat "$(cut -d' ' -f1 "$F/mounted")/desk-1.png")" = \
  "slice $A${NL} turned -90" ] || fail "the cached slice was not used"
# a changed slice is a new key, so it is turned again
fresh; echo "new art" > "$F/desks/home/$A.png"; chmod 644 "$F/desks/home/$A.png"
run >/dev/null
[ "$(grep -c . "$F/converted")" = 1 ] || fail "a changed slice was not turned"
fresh; sed -i "s/^$A 90/$A 270/" "$F/desks/home/panels"; run >/dev/null
grep -q -- '-rotate -270' "$F/converted" || fail "270 not turned -270"
pass "turned slices cached by content and angle"

# --- every way it cannot lay out: the theme as installed, and why -----------
fresh; rm "$F/desks/home/panels"; _o=$(run); nomount; untouched
said "$_o" "refused: no panels file"
fresh; rm "$F/desks/home/$B.png"; _o=$(run); nomount; untouched
said "$_o" "no slice $B.png in desk home: mirrored"
fresh; chmod g+w "$F/desks/home/$B.png"; _o=$(run); nomount
said "$_o" "$B.png is not $ME's alone: mirrored"
fresh; rm -f "$CACHE"/*; CONVERT=no-such-convert; _o=$(run); CONVERT=
nomount; said "$_o" "no-such-convert absent, cannot turn $A.png: mirrored"
fresh; _o=$(CONVERT_FAILS=1 run); nomount
said "$_o" "could not turn $A.png: mirrored"
ls "$CACHE"/.turn.* >/dev/null 2>&1 && fail "a failed turn left a temp file"
[ -n "$(ls "$CACHE")" ] && fail "a failed turn cached something"
fresh; _o=$(MOUNT_FAILS=1 run)
said "$_o" "could not put the copy in place (mount: not permitted): mirrored"
fresh; rm "$F/theme/bootique.script"; _o=$(run); nomount
said "$_o" "no theme at $F/theme: mirrored"
pass "no desk, a bad slice, no or a failed turn, a failed mount: mirrored"

# --- a second run: its copy is already bound -------------------------------
fresh; mkdir -p "$F/run/theme.abcdef"
ln -s "$F/run/theme.abcdef" "$F/themelink"
_o=$(THEMEDIR=$F/themelink run); nomount
said "$_o" "bootique-desk: already in place"
pass "a second run sees its copy in place"

echo "  ok   desk-apply: all cases"
