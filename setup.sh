#!/bin/sh
# setup.sh - bootique: the boot-cosmetics suite. A GRUB menu theme + a Plymouth
# boot splash + the shared forest photo, styled to match each other and the
# desktop. Unlike a ~/.local gadget this is a "theme pack with a SYSTEM
# installer": it installs to /boot/grub/themes/bootique and /usr/share/plymouth/
# themes/bootique (root, sudo) and rebuilds the initramfs + grub.cfg. The SINGLE
# entry point a consumer or provisioning layer uses.
#
#   ./setup.sh install    place both themes + early-KMS; regen initramfs + grub
#   ./setup.sh uninstall  remove the themes + drop-ins; regen back to plain boot
#   ./setup.sh check      audit; [OK]/[FAIL]/[WARN]/[FAULT]; non-zero on drift
#   ./setup.sh ack-crashes  acknowledge plymouthd crashes check warned about
#   ./setup.sh test       run the in-repo suite (test/run)
#   ./setup.sh deps       the system deps (share/deps), one per line
#   ./setup.sh deps install [runtime|test|optional...]
#                         install the missing ones (default runtime) with
#                         sudo apt-get; `install` offers it
#   ./setup.sh version    the packaged version
#
# POSIX sh. sudo for privileged steps. Each piece is cmp/size/stamp-gated, so a
# settled box is a no-op; the initramfs/grub regenerate only on a change.
# Every system path is overridable (the in-repo test drives it against a scratch
# tree with a stubbed sudo). The one per-box BEHAVIOUR knob is the unlock
# prompt's mode (BS_UNLOCK_MODE / /etc/bootique/unlock-mode, autodetected by
# default; see _load_mode). Deps: share/deps, the only list (check probes
# it; the integrator installs it). NOT fused with the
# remote-unlock mechanism (a separate, boot-critical owner); its dracut
# drop-ins just compose with this one's via update-initramfs.
set -eu

PKG=bootique
VERSION=0.1.0
# shellcheck disable=SC1007  # `CDPATH= cd` is the idiom that neutralises a
# set CDPATH for ONE command, not a botched assignment.
_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
RC=0
# shellcheck disable=SC1007  # two flags cleared on one line, deliberately.
NEED_GRUB= NEED_INITRAMFS=

# marker contract: plain [OK]/[FAIL]/[WARN] an integrator styles in its palette;
# self-coloured at a terminal, plain when piped or under NO_COLOR.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  _G=$(printf '\033[32m'); _R=$(printf '\033[31m')
  _Y=$(printf '\033[33m'); _O=$(printf '\033[0m')
else _G=; _R=; _Y=; _O=; fi

# plymouthd crash watch: check, install and ack-crashes (see the lib).
# shellcheck source=lib/crashwatch_lib
. "$_root/lib/crashwatch_lib"
# shellcheck source=lib/deps_lib
. "$_root/lib/deps_lib"
# BS_DEPS_LIST is a TEST seam: deps.t feeds a list it can fail.
BS_DEPS_LIST=${BS_DEPS_LIST:-$_root/share/deps}
ok()   { printf '  %s[OK]%s   %s\n' "$_G" "$_O" "$1"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$_R" "$_O" "$1"; RC=1; }
warn() { printf '  %s[WARN]%s %s\n' "$_Y" "$_O" "$1"; }
# A FAULT: a human must act and no install can repair it, so it is not drift
# and leaves RC alone; an integrator lists each one where a person reads it.
fault() { printf '  %s[FAULT]%s %s\n' "$_R" "$_O" "$1"; }

# A REPORTER MUST NOT DIE IN SILENCE, which is what this trap exists to
# guarantee. Under `set -eu` any command whose non-zero status leaks kills this
# script WHERE IT STANDS, with whatever it had printed so far and nothing more:
# a function falling off a failing test, or an assignment taking the status of a
# failing command substitution. An integrator then reads exit 1 with no [FAIL]
# and no message, which tackup's driver classifies as a crash and which before
# that read as drift with nothing under it. One real instance was fixed in
# `_native_mode` (since removed); this is the backstop for the CLASS, so the
# next one names
# itself here rather than costing another 70-minute VM gate run to locate.
#
# Armed before the first system read, because the instance that bit was a
# TOP-LEVEL assignment: a trap armed inside the `check` arm would have been too
# late to see it. `_reported` is set at each exit that has already said its
# piece, so this speaks only for the ones that have not.
_STAGE=startup
_reported=
_on_exit() {
  _s=$?
  { [ -n "$_reported" ] || [ "$_s" = 0 ]; } && exit "$_s"
  printf '  %s[FAIL]%s %s\n' "$_R" "$_O" \
    "ABORTED in stage '$_STAGE' at status $_s, before reporting a verdict."
  printf '  %s[FAIL]%s %s\n' "$_R" "$_O" \
    "That is a bug in $PKG's own setup.sh, NOT drift on this box."
  exit 1
}
trap _on_exit EXIT

# The identity that must own anything root reads. Overridable ONLY so the
# in-repo test can drive these checks as an ordinary user in a scratch tree;
# on a real box it is root and nothing sets it.
BS_OWNER=${BS_OWNER:-root}

# _own_ok <path> <label>: a file root SOURCES or EXECUTES must be root-owned and
# not writable by anyone else. A privilege boundary, not tidiness: plymouthd
# interprets bootique.script AS ROOT (in the initramfs, then again after
# switch-root), dracut SOURCES the KMS drop-in as shell, and grub-mkconfig
# sources the grub drop-in, so a user-writable copy of any of them is
# arbitrary code in a root context at boot or at image-build time. install
# already writes them root-owned 0644; nothing asserted they STAYED that way,
# which is precisely the asserted-vs-actual gap a check exists to close.
# A missing file is not reported here: the content check above already did.
_own_ok() {
  [ -e "$1" ] || return 0
  # Read the owner and COMPARE, rather than asking find to match it: `find
  # ! -user <name>` errors out on a name the system does not know and prints
  # nothing, so an unknown owner read as "no problem found" and the check
  # passed having looked at nothing. A check that cannot evaluate its own
  # condition must say so, never report clean.
  _u=$(stat -c %U "$1" 2>/dev/null) || _u=
  if [ -z "$_u" ]; then
    warn "$2: ownership not readable here; NOT checked"
    return 0
  fi
  if [ "$_u" != "$BS_OWNER" ]; then
    bad "$2 is owned by $_u, not $BS_OWNER; root reads this file"
    return 0
  fi
  if [ -n "$(find "$1" -maxdepth 0 \
             \( -perm -0020 -o -perm -0002 \) 2>/dev/null)" ]; then
    bad "$2 is group- or world-writable; root reads this file"
    return 0
  fi
  ok "$2 owned by $BS_OWNER, not writable by others"
}

# _stale_ok <built> <input> <built-label> <input-label>: does the artifact that
# actually RUNS still derive from this input? The content checks above compare
# the installed copy against the repo, which says nothing about whether the
# GENERATED thing (grub.cfg, the initramfs) was rebuilt afterwards. A WARN, not
# a failure: mtime is a proxy, a `touch` would trip it, and a btrfs rollback of
# /boot produces it legitimately. For a definitive answer read the input back
# out of the image (`lsinitrd -f`), which needs root and so cannot live in a
# check that must stay sudo-free.
_stale_ok() {
  [ -e "$1" ] && [ -e "$2" ] || return 0
  if [ "$2" -nt "$1" ]; then
    warn "$4 is NEWER than $3; the running $3 predates it (re-run install)"
  else
    ok "$3 is newer than the $4 it was built from"
  fi
}

# The shared photo: the grub theme's desktop-image AND the plymouth background.
_bg_src="$_root/background.png"

# =========================== GRUB menu theme ================================
# A GRUB THEME (not the 16-colour menu_color knob) so colours are exact hex:
# deep-purple menu text, a light-green selection bar, a purple frame near the
# screen edges, light labels over the dark foliage; the bar + frame are made
# with ImageMagick.
#
# THE FONT IS THE ONE INSIDE THE SIGNED GRUB, Unifont 16, and the menu is made
# readable by RESOLUTION instead (GRUB_GFXMODE=1024x768 in grub/bootique.cfg),
# because nothing else can be made to work on a Secure Boot box. Its signed
# grubx64.efi lets only an allow-list of file types through unverified
# (grub-core/kern/efi/sb.c: config, theme, images and friends) and FONT is not
# on it, nor is there any verified type for one, so every .pf2 this package
# generated was refused "prohibited by secure boot policy" at boot and the menu
# fell back to the built-in Unifont. MEASURED on dragonfly 2026-11-12: `lsfonts`
# at the real GRUB console listed only "GNU Unifont Regular 16" while the
# theme, frame and rows all applied, and a VM with shim + the signed GRUB +
# OVMF's enforced Secure Boot reproduces the refusal exactly. So the generated
# fonts were a cost with no effect, and every size ever judged "right" here was
# judged on Unifont. They are gone; prune_fonts removes ones an older install
# left, since grub-mkconfig emits a loadfont for every .pf2 it finds.
# The selection bar colour (one flat green). 1px slice: gfxmenu draws the styled
# box at item_height + 2*slice, so a fat slice bleeds into neighbour rows.
GRUB_SELECT_BG=${GRUB_SELECT_BG:-#CBEBA6}
GRUB_SELECT_PX=${GRUB_SELECT_PX:-1}
# The menu frame: a GRUB_FRAME_PX edge in GRUB_FRAME_BG, transparent centre.
GRUB_FRAME_BG=${GRUB_FRAME_BG:-#8A6FD0}
GRUB_FRAME_PX=${GRUB_FRAME_PX:-4}
GRUB_ASSETDIR=${GRUB_ASSETDIR:-/boot/grub/themes/bootique}
GRUB_BG_DST=${GRUB_BG_DST:-$GRUB_ASSETDIR/background.png}
GRUB_THEME_DST=${GRUB_THEME_DST:-$GRUB_ASSETDIR/theme.txt}
GRUB_SELECT_STAMP=${GRUB_SELECT_STAMP:-$GRUB_ASSETDIR/.sel.bg}
GRUB_FRAME_STAMP=${GRUB_FRAME_STAMP:-$GRUB_ASSETDIR/.frame.spec}
# Records that WE flipped quiet_boot, so uninstall reverts only its own edit.
GRUB_QB_STAMP=${GRUB_QB_STAMP:-$GRUB_ASSETDIR/.quiet_boot}
GRUB_DROPIN_DST=${GRUB_DROPIN_DST:-/etc/default/grub.d/bootique.cfg}
GRUB_CFG=${GRUB_CFG:-/boot/grub/grub.cfg}
GRUB_MKCONFIG=${GRUB_MKCONFIG:-grub-mkconfig}
# Ubuntu's 10_linux hardcodes quiet_boot="1", suppressing the post-selection
# "Loading Linux ..." echoes on the default entry; on a long-POST box that reads
# as HUNG before plymouth appears. quiet_boot="0" restores them.
GRUB_10LINUX=${GRUB_10LINUX:-/etc/grub.d/10_linux}
IM_CONVERT=${IM_CONVERT:-convert}
_gtheme_src="$_root/grub/theme.txt"
_gdropin_src="$_root/grub/bootique.cfg"

_sel_slices() { echo c n s e w nw ne sw se; }
_has_grub() { command -v "$GRUB_MKCONFIG" >/dev/null 2>&1; }
# ':rgba' recipe tag: bumping the generation recipe invalidates old-way slices.
_bar_spec()   { printf '%s:%s:rgba' "$GRUB_SELECT_BG" "$GRUB_SELECT_PX"; }
_frame_spec() { printf '%s:%s:rgba' "$GRUB_FRAME_BG" "$GRUB_FRAME_PX"; }
_bar_ok() {
  [ -f "$GRUB_ASSETDIR/sel_c.png" ] \
    && [ "$(cat "$GRUB_SELECT_STAMP" 2>/dev/null)" = "$(_bar_spec)" ]
}
_frame_ok() {
  [ -f "$GRUB_ASSETDIR/frame_c.png" ] \
    && [ "$(cat "$GRUB_FRAME_STAMP" 2>/dev/null)" = "$(_frame_spec)" ]
}

# _place <src> <dst> <mode> <label>: install src at dst when it differs, root-
# owned at <mode>; a no-op note otherwise. Any change flags a grub regen.
_place() {
  if cmp -s "$1" "$2" 2>/dev/null; then
    echo "$PKG: $4 current"
  else
    sudo install -D -m "$3" -o root -g root "$1" "$2"
    echo "$PKG: wrote $4"; NEED_GRUB=1
  fi
}

# The fonts an older bootique generated, by name: never a glob, so nothing
# else in the theme dir can be taken with them.
_legacy_fonts() { echo mono.pf2 mono-bold.pf2 mono-sm.pf2 mono-sm-bold.pf2; }
prune_fonts() {
  for _f in $(_legacy_fonts); do
    [ -e "$GRUB_ASSETDIR/$_f" ] || continue
    sudo rm -f "$GRUB_ASSETDIR/$_f"
    echo "$PKG: removed $_f (Secure Boot refuses theme fonts)"; NEED_GRUB=1
  done
}

# gen_bar: the selected-item bar, one flat GRUB_SELECT_BG tile copied to all 9
# slices. -alpha on is LOAD-BEARING: gfxmenu draws NOTHING for a slice
# with no alpha channel (VM-verified, GPU-independent).
gen_bar() {
  if _bar_ok; then echo "$PKG: selection bar current"; return 0; fi
  command -v "$IM_CONVERT" >/dev/null 2>&1 \
    || { echo "$PKG: convert absent; skipping selection bar"; return 0; }
  _tmp=$(mktemp --suffix=.png)
  "$IM_CONVERT" -size "${GRUB_SELECT_PX}x${GRUB_SELECT_PX}" \
    "xc:$GRUB_SELECT_BG" -alpha on PNG32:"$_tmp" \
    || { rm -f "$_tmp"; echo "$PKG: convert failed" >&2; return 1; }
  for _s in $(_sel_slices); do
    sudo install -D -m 0644 -o root -g root "$_tmp" "$GRUB_ASSETDIR/sel_$_s.png"
  done
  rm -f "$_tmp"
  _bar_spec | sudo tee "$GRUB_SELECT_STAMP" >/dev/null
  echo "$PKG: generated selection bar ($GRUB_SELECT_BG)"; NEED_GRUB=1
}

# gen_frame: the menu frame's 9 slices, a GRUB_FRAME_PX edge in GRUB_FRAME_BG,
# transparent centre (alpha PNG; the photo shows inside). Every slice needs an
# alpha channel or gfxmenu draws nothing.
gen_frame() {
  if _frame_ok; then echo "$PKG: menu frame current"; return 0; fi
  command -v "$IM_CONVERT" >/dev/null 2>&1 \
    || { echo "$PKG: convert absent; skipping menu frame"; return 0; }
  _t=$GRUB_FRAME_PX; _d=$(mktemp -d)
  "$IM_CONVERT" -size 2x2 xc:none PNG32:"$_d/c.png"
  "$IM_CONVERT" -size "8x$_t" "xc:$GRUB_FRAME_BG" -alpha on PNG32:"$_d/h.png"
  "$IM_CONVERT" -size "${_t}x8" "xc:$GRUB_FRAME_BG" -alpha on PNG32:"$_d/v.png"
  "$IM_CONVERT" -size "${_t}x$_t" "xc:$GRUB_FRAME_BG" -alpha on \
    PNG32:"$_d/k.png"
  for _m in c:c n:h s:h e:v w:v nw:k ne:k sw:k se:k; do
    sudo install -D -m 0644 -o root -g root "$_d/${_m#*:}.png" \
      "$GRUB_ASSETDIR/frame_${_m%:*}.png"
  done
  rm -rf "$_d"
  _frame_spec | sudo tee "$GRUB_FRAME_STAMP" >/dev/null
  echo "$PKG: generated menu frame ($GRUB_FRAME_BG, ${GRUB_FRAME_PX}px)"
  NEED_GRUB=1
}

manage_quiet_boot() {
  [ -f "$GRUB_10LINUX" ] \
    || { echo "$PKG: $GRUB_10LINUX absent; skipping quiet_boot"; return 0; }
  if grep -q '^quiet_boot="0"' "$GRUB_10LINUX"; then
    echo "$PKG: post-selection loading messages already on"; return 0
  fi
  grep -q '^quiet_boot="1"' "$GRUB_10LINUX" \
    || { echo "$PKG: quiet_boot line not found in 10_linux; skipping"
         return 0; }
  sudo sed -i 's/^quiet_boot="1"/quiet_boot="0"/' "$GRUB_10LINUX"
  # Stamp the fact that WE flipped it. Without this, uninstall cannot tell a
  # value bootique set from one that was already there, and would either strand
  # the edit or clobber a pre-existing preference; the branch above returns
  # early on an already-0 file, so "it is 0" proves nothing about who did it.
  printf '%s\n' "$GRUB_10LINUX" | sudo tee "$GRUB_QB_STAMP" >/dev/null
  echo "$PKG: enabled post-selection loading messages (quiet_boot=0)"
  NEED_GRUB=1
}

# revert_quiet_boot: put back the ONE file bootique edits that it does not own.
# Everything else it installs lives under its own paths and is simply removed,
# so this is the only change that could outlive an uninstall, and it is in a
# DISTRO-MANAGED file, which makes "uninstalled (reverts to a plain boot)" a
# false claim while it stands. Reverts ONLY against the stamp: no stamp means
# either we never flipped it or the install predates the stamp, and in both
# cases the conservative answer is to leave a file we cannot prove we changed.
revert_quiet_boot() {
  [ -f "$GRUB_QB_STAMP" ] || return 0
  [ -f "$GRUB_10LINUX" ] || return 0
  if grep -q '^quiet_boot="0"' "$GRUB_10LINUX"; then
    sudo sed -i 's/^quiet_boot="0"/quiet_boot="1"/' "$GRUB_10LINUX"
    echo "$PKG: restored quiet_boot=1 in $GRUB_10LINUX"
    NEED_GRUB=1
  fi
}

grub_install() {
  _place "$_bg_src" "$GRUB_BG_DST" 0644 "grub background"
  prune_fonts
  gen_bar
  gen_frame
  _place "$_gtheme_src" "$GRUB_THEME_DST" 0644 "grub theme"
  _place "$_gdropin_src" "$GRUB_DROPIN_DST" 0644 "grub theme drop-in"
  manage_quiet_boot
}

# _same <src> <dst> <ok-msg> <bad-msg>: the content verdict for one installed
# file. Written as if/then/else, NOT `cmp && ok || bad`: in that form a failing
# `ok` also runs `bad`, so one audit line could print BOTH verdicts and set the
# drift flag. ok/bad are printf wrappers that return 0 in practice, so this was
# never live, but it was twelve shellcheck warnings in the one function whose
# job is to be trusted, and warnings that are always benign are how a real one
# goes unread.
_same() {
  if cmp -s "$1" "$2" 2>/dev/null; then ok "$3"; else bad "$4"; fi
}

grub_check() {
  _same "$_bg_src" "$GRUB_BG_DST" "grub background installed" \
    "grub background missing or stale (install)"
  _lf=
  for _f in $(_legacy_fonts); do
    [ -e "$GRUB_ASSETDIR/$_f" ] && _lf="$_lf $_f"
  done
  if [ -n "$_lf" ]; then
    bad "theme fonts left from an older install:$_lf; Secure Boot refuses\
 them, and grub.cfg still loads them (install removes)"
  else ok "no theme fonts (the menu uses GRUB's built-in Unifont)"; fi
  if _bar_ok; then ok "grub selection bar ($GRUB_SELECT_BG)"
  else bad "grub selection bar missing or wrong colour (install)"; fi
  if _frame_ok; then ok "grub menu frame ($GRUB_FRAME_BG/${GRUB_FRAME_PX}px)"
  else bad "grub menu frame missing or wrong spec (install)"; fi
  _same "$_gtheme_src" "$GRUB_THEME_DST" "grub theme current" \
    "grub theme missing or stale (install)"
  _same "$_gdropin_src" "$GRUB_DROPIN_DST" \
    "grub theme drop-in current (GRUB_THEME set)" \
    "grub theme drop-in missing or stale (install)"
  if [ ! -f "$GRUB_10LINUX" ]; then ok "10_linux absent; quiet_boot n/a"
  elif grep -q '^quiet_boot="0"' "$GRUB_10LINUX"; then
    ok "post-selection loading messages on (quiet_boot=0)"
  else bad "post-selection loading messages suppressed (install)"; fi
  _own_ok "$GRUB_DROPIN_DST" "grub theme drop-in"
  _stale_ok "$GRUB_CFG" "$GRUB_DROPIN_DST" "grub.cfg" "grub theme drop-in"
  return 0
}

# =========================== Plymouth boot splash ===========================
# plymouth's graphical screen from the LUKS passphrase prompt through systemd to
# the greetd handoff. A 'script' theme (forest photo, a green unlock pill,
# a rolling boot-log). The theme is GENERATED per box, not copied: the unlock
# prompt's copy differs where an auto-unlock (clevis/Tang) races the human, and
# the plymouth script language can read no file and no kernel cmdline, so
# install time is the only place that per-box fact can enter (see _load_mode).
# Selected via the default.plymouth alternative; enabled by
# a grub 'quiet splash' drop-in; the theme is BAKED INTO THE INITRAMFS (the
# rebuild). EARLY-KMS forces the GPU driver + firmware into the initramfs so the
# panel is native BEFORE the first frame (post-unlock resize fix; xe/dracut).
BS_THEMEDIR=${BS_THEMEDIR:-/usr/share/plymouth/themes/bootique}
BS_ALT_LINK=${BS_ALT_LINK:-/usr/share/plymouth/themes/default.plymouth}
BS_ALT_NAME=${BS_ALT_NAME:-default.plymouth}
BS_DROPIN=${BS_DROPIN:-/etc/default/grub.d/splash.cfg}
BS_CMDLINE=${BS_CMDLINE:-quiet splash}
BS_HOOK_DST=${BS_HOOK_DST:-/etc/initramfs-tools/hooks/bootique-kms}
# The unlock prompt's mode (see the UNLOCK UX note in plymouth/bootique.script).
# auto|local|remote, resolved by _load_mode below and BAKED into the
# installed theme, because the plymouth script language can read no file and no
# kernel cmdline: install time is the only place a per-box fact can enter.
# The systemd drop-in that closes the plymouth-to-greeter race (see
# _quitwait_conf). Overridable so the test can drive it against a scratch tree.
_qwd=/etc/systemd/system/plymouth-quit-wait.service.d
BS_QUITWAIT_DROPIN=${BS_QUITWAIT_DROPIN:-$_qwd/10-bootique-wait-exit.conf}
SYSTEMCTL=${SYSTEMCTL:-systemctl}
NEED_DAEMON_RELOAD=

BS_UNLOCK_MODE=${BS_UNLOCK_MODE:-auto}
BS_MODE_FILE=${BS_MODE_FILE:-/etc/bootique/unlock-mode}
BS_CLEVIS_BIN=${BS_CLEVIS_BIN:-clevis}
BS_DRACUT_MODDIR=${BS_DRACUT_MODDIR:-/usr/lib/dracut/modules.d}
BS_DRACUT_CONF=${BS_DRACUT_CONF:-/etc/dracut.conf.d/90-bootique-kms.conf}
# THE UNLOCK SCREEN'S MONITORS (see plymouth/heads/bootique-heads): a dracut
# module that reads the lid in the initramfs and keeps the splash on the
# laptop panel when it is open. Dracut only finds modules in its own tree, so
# that is where it goes, root-owned (root runs it at boot); the conf asks for
# it. A box that is not on dracut gets neither, and stays mirrored.
BS_HEADS_MODDIR=${BS_HEADS_MODDIR:-$BS_DRACUT_MODDIR/90bootique-heads}
BS_HEADS_CONF=${BS_HEADS_CONF:-/etc/dracut.conf.d/91-bootique-heads.conf}
# THE DESK (libexec/bootique-desk-apply): at shutdown and reboot, a unit
# ordered before plymouth's splash lays it out on the desk this box is at.
# Root runs all three helpers, so they are root's, in /usr; the unit is
# enabled INTO plymouth's four shutdown units (WantedBy), so it runs only
# when one of them does. Turned wallpaper slices are cached under /var.
BS_LIBEXEC_DIR=${BS_LIBEXEC_DIR:-/usr/libexec/bootique}
BS_DESK_UNIT=${BS_DESK_UNIT:-/etc/systemd/system/bootique-desk.service}
BS_DESK_CACHE=${BS_DESK_CACHE:-/var/cache/bootique/desk}
BS_FW_ROOT=${BS_FW_ROOT:-/lib/firmware}
UPDATE_INITRAMFS=${UPDATE_INITRAMFS:-update-initramfs}
UPDATE_ALTERNATIVES=${UPDATE_ALTERNATIVES:-update-alternatives}
_pkroot="$_root/plymouth"
_hook_src="$_pkroot/bootique-kms"
_alt_target=$BS_THEMEDIR/bootique.plymouth

# The DRM tree _gpu_driver reads. Overridable ONLY so the in-repo test can plant
# a state; nothing sets it on a real box.
BS_DRM_ROOT=${BS_DRM_ROOT:-/sys/class/drm}

# Theme files into BS_THEMEDIR: "<dst-name> <src-path>". background.png is
# the shared photo (same source as the grub desktop-image). bootique.script is
# NOT here: it is generated per box (see _gen_script) rather than copied.
_theme_files() {
  printf '%s\n' \
    "bootique.plymouth $_pkroot/bootique.plymouth" \
    "pill.png $_pkroot/pill.png" \
    "dot.png $_pkroot/dot.png" \
    "shutdown-bg.png $_pkroot/shutdown-bg.png" \
    "scrim.png $_pkroot/scrim.png" \
    "background.png $_bg_src"
}
_has_plymouth() {
  command -v "$UPDATE_ALTERNATIVES" >/dev/null 2>&1 \
    && [ -d "$(dirname "$BS_THEMEDIR")" ]
}
_alt_is_bootique() {
  [ "$("$UPDATE_ALTERNATIVES" --query "$BS_ALT_NAME" 2>/dev/null \
      | awk '/^Value:/{print $2}')" = "$_alt_target" ]
}

# --- unlock mode: which prompt copy the installed theme carries ---------------
# Precedence is explicit over detected:
#   BS_UNLOCK_MODE=local|remote   an override for this run (tests, one-offs)
#   $BS_MODE_FILE                 the PERSISTENT override a provisioning layer
#                                 writes. A file, not an env var, because
#                                 `check` is invoked with a bare environment by
#                                 an integrator: an env-only override would be
#                                 invisible there and every audit would report
#                                 drift it could not explain.
#   autodetect                    clevis tooling present -> something races us
# Detection stays sudo-free on purpose. `check` must remain a cheap read-only
# audit that can run unattended, and a sudo prompt inside it would HANG. So this
# reads "this box carries clevis", not "this disk has a binding". That weaker
# question is safe here because both misreadings are now harmless: the pill is
# live and typeable in either mode, so the whole cost of guessing wrong is one
# wrong line of hint copy. The file override covers the rest.
# shellcheck disable=SC1007  # two values cleared on one line, deliberately.
_MODE= _MODE_WHY=
_load_mode() {
  case "$BS_UNLOCK_MODE" in
    local|remote) _MODE=$BS_UNLOCK_MODE; _MODE_WHY=BS_UNLOCK_MODE; return 0 ;;
    auto) : ;;
    *) echo "$PKG: BS_UNLOCK_MODE must be auto, local or remote (got" \
            "'$BS_UNLOCK_MODE')" >&2; _reported=1; exit 2 ;;
  esac
  # -e before -r: a file that EXISTS but cannot be read is an operator saying
  # something we cannot hear. Falling through to autodetection there would
  # silently discard an explicit override, then report the result as settled.
  if [ -e "$BS_MODE_FILE" ]; then
    [ -r "$BS_MODE_FILE" ] || { echo "$PKG: $BS_MODE_FILE exists but is not" \
      "readable; refusing to guess the unlock mode" >&2; _reported=1; exit 2; }
    _fm=$(awk 'NF && $1 !~ /^#/ {print $1; exit}' "$BS_MODE_FILE")
    case "$_fm" in
      local|remote) _MODE=$_fm; _MODE_WHY=$BS_MODE_FILE; return 0 ;;
      '') echo "$PKG: $BS_MODE_FILE is empty; write 'local' or 'remote', or" \
               "delete it to autodetect" >&2; _reported=1; exit 2 ;;
      *) echo "$PKG: $BS_MODE_FILE: expected 'local' or 'remote', got" \
              "'$_fm'" >&2; _reported=1; exit 2 ;;
    esac
  fi
  if command -v "$BS_CLEVIS_BIN" >/dev/null 2>&1; then
    _MODE=remote; _MODE_WHY='clevis present'; return 0
  fi
  for _cm in "$BS_DRACUT_MODDIR"/*clevis*; do
    if [ -d "$_cm" ]; then
      _MODE=remote; _MODE_WHY="dracut $(basename "$_cm")"; return 0
    fi
  done
  _MODE=local; _MODE_WHY='no auto-unlock found'
}

# _gen_script <dst>: the theme with the resolved mode baked in. Comparing the
# GENERATED content (not the source) is what keeps the plain cmp gate honest in
# both directions: install still rewrites only on a real change, and check
# compares the box against what this box SHOULD have, so a theme whose baked
# mode no longer matches the box reads as drift instead of passing.
_gen_script() {
  sed "s|^unlock_mode = .*|unlock_mode = \"$_MODE\";|" \
    "$_pkroot/bootique.script" > "$1"
  # Fail loud: a renamed or reflowed marker line would otherwise ship the repo
  # default to a box that needs the other mode, silently.
  grep -qx "unlock_mode = \"$_MODE\";" "$1" || {
    echo "$PKG: bootique.script has no 'unlock_mode = ' line to set" >&2
    _reported=1; exit 1
  }
}

# _place_theme <src> <dst> <label>: install a theme file (root 0644) when it
# differs; a change flags an initramfs rebuild (the LUKS-prompt theme lives
# there).
_place_theme() {
  if cmp -s "$1" "$2" 2>/dev/null; then echo "$PKG: $3 current"
  else sudo install -D -m 0644 -o root -g root "$1" "$2"
       echo "$PKG: wrote $3"; NEED_INITRAMFS=1; fi
}
place_theme() {
  _st=$(mktemp)
  _gen_script "$_st"
  _place_theme "$_st" "$BS_THEMEDIR/bootique.script" \
    "plymouth theme bootique.script ($_MODE unlock)"
  rm -f "$_st"
  while read -r _name _srcpath; do
    [ -n "$_name" ] || continue
    _place_theme "$_srcpath" "$BS_THEMEDIR/$_name" "plymouth theme $_name"
  done <<EOF
$(_theme_files)
EOF
}
select_theme() {
  if _alt_is_bootique; then
    echo "$PKG: default.plymouth already bootique"; return 0
  fi
  sudo "$UPDATE_ALTERNATIVES" --install "$BS_ALT_LINK" "$BS_ALT_NAME" \
    "$_alt_target" 200
  sudo "$UPDATE_ALTERNATIVES" --set "$BS_ALT_NAME" "$_alt_target"
  echo "$PKG: selected default.plymouth -> bootique"; NEED_INITRAMFS=1
}
# The splash cmdline drop-in APPENDS each word of BS_CMDLINE to
# GRUB_CMDLINE_LINUX_DEFAULT, skipping a word already there. grub-mkconfig
# sources grub.d/*.cfg in name order, and when this file ASSIGNED the value it
# discarded whatever sorted before it: kdump-tools.cfg's crashkernel=, so kdump
# was silently dead (measured on dragonfly, /proc/cmdline had none). The words
# land in a file root sources, so anything but plain cmdline characters is
# refused rather than quoted.
_splash_dropin() {
  case "$BS_CMDLINE" in
    ''|*[!A-Za-z0-9._=,:/+\ -]*)
      echo "$PKG: BS_CMDLINE '$BS_CMDLINE' is not plain cmdline words" >&2
      return 1 ;;
  esac
  printf '%s\n' \
    '# Enable the bootique plymouth splash. APPENDS to, never replaces,' \
    '# GRUB_CMDLINE_LINUX_DEFAULT and skips a word already there, so the' \
    "# base file's and other drop-ins' parameters survive. Remove +" \
    '# update-grub to stop adding them. No GRUB_GFXMODE: the theme drop-in' \
    '# sets the menu mode, and this one is sourced after it.' \
    "for _bootique_w in $BS_CMDLINE; do"
  cat <<'EOF'
  case " ${GRUB_CMDLINE_LINUX_DEFAULT-} " in
    *" $_bootique_w "*) ;;
    *) GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT-} $_bootique_w"
      ;;
  esac
done
unset _bootique_w
GRUB_GFXPAYLOAD_LINUX=keep
EOF
}
place_dropin() {
  _tmp=$(mktemp)
  _splash_dropin > "$_tmp" || { rm -f "$_tmp"; return 1; }
  if cmp -s "$_tmp" "$BS_DROPIN" 2>/dev/null; then
    echo "$PKG: splash cmdline drop-in current"
  else
    sudo install -D -m 0644 -o root -g root "$_tmp" "$BS_DROPIN"
    echo "$PKG: wrote splash cmdline drop-in (appends $BS_CMDLINE)"
    NEED_GRUB=1
  fi
  rm -f "$_tmp"
}
# The drop-in that makes `plymouth-quit-wait` mean what its Description says.
# MEASURED on this fleet: that unit runs `plymouth --wait`, which is a CLIENT
# and returns when the daemon ACKNOWLEDGES the quit, not when the process is
# gone. So it finished 37ms before plymouthd exited on one boot and 200ms
# before on another, and `greetd.service` is `After=` exactly that unit, so
# systemd releases the greeter into that window to race a dying plymouthd for
# the console. The head start tracked the outcome: 32ms and the greeter came
# up, 192ms and the box came up with NO login screen, reachable only by ssh.
#
# MainPID is the signal because it is the only one TRUE IN BOTH STATES: it
# reads 0 exactly when the process is gone. `/run/plymouth/pid` is already
# absent after a crash, so waiting on that file protects nothing.
#
# `$$` is how a unit file spells a literal `$` for the shell it launches;
# verified by parsing a probe unit and reading back what it ran.
#
# IT REPORTS WHAT IT DID, ON EVERY BOOT, and that is not decoration: systemd
# logs NOTHING when plymouthd exits normally (measured on three clean boots),
# so without a line of its own there is no way to tell on a clean boot whether
# the hold ran at all, let alone for how long. One line per path turns every
# boot into evidence instead of costing a boot to find out.
#
# THREE ANSWERS, THREE BEHAVIOURS, because they mean different things and two
# of them are not "keep waiting": a PID means plymouthd is alive, so hold; `0`
# means it is gone, so go; and EMPTY means the question could not be asked at
# all, so go rather than add the full 10s cap to a boot where systemctl or the
# bus is broken. Note `systemctl show` answers `0` for a unit the manager does
# not know, so an absent plymouth-start reads as gone, which is correct.
_quitwait_conf() {
  # A QUOTED heredoc, so every character below is literal: no shell expansion,
  # no escaping to get wrong, and the text reads as the file it becomes. The
  # `$$` are for SYSTEMD to turn into `$` for the shell it launches, which is
  # exactly why this must not be expanded here.
  cat <<'EOF'
# bootique: hold the boot until plymouthd has actually EXITED.
#
# plymouth --wait is a CLIENT and returns when the daemon acknowledges the
# quit, not when it is gone, so this unit used to finish with plymouthd still
# alive and anything ordered After= it raced a dying process for the console.
# Bounded at 10s and then PROCEEDS anyway: a box that never greets is worse
# than one that sometimes races.
#
# Remove this file and run `systemctl daemon-reload` to revert.
[Service]
ExecStartPost=/bin/sh -c 'i=0; while [ "$$i" -lt 200 ]; do \
  p=$$(systemctl show -p MainPID --value plymouth-start.service) \
    || p=; \
  [ -z "$$p" ] && { echo "bootique: cannot read plymouth-start MainPID;" \
    "not holding the boot"; exit 0; }; \
  [ "$$p" = 0 ] && { echo "bootique: plymouthd gone after $$i polls of 50ms;" \
    "releasing the boot"; exit 0; }; \
  i=$$((i+1)); sleep 0.05; done; \
  echo "bootique: plymouthd STILL running after 10s; proceeding anyway"; \
  exit 0'
EOF
}

place_quitwait() {
  _tmp=$(mktemp)
  _quitwait_conf > "$_tmp"
  if cmp -s "$_tmp" "$BS_QUITWAIT_DROPIN" 2>/dev/null; then
    echo "$PKG: plymouth-quit-wait drop-in current"
  else
    sudo install -D -m 0644 -o root -g root "$_tmp" "$BS_QUITWAIT_DROPIN"
    echo "$PKG: wrote plymouth-quit-wait drop-in (hold for plymouthd exit)"
    NEED_DAEMON_RELOAD=1
  fi
  rm -f "$_tmp"
}

# A systemd drop-in is read when the unit is loaded, so a change needs a
# reload to be live THIS boot. Absent systemctl is a NOTE, not a failure: the
# file is still read at the next boot, which is the only boot it affects.
_reload_systemd() {
  [ -n "$NEED_DAEMON_RELOAD" ] || return 0
  if ! command -v "$SYSTEMCTL" >/dev/null 2>&1; then
    echo "$PKG: $SYSTEMCTL absent; the drop-in applies at the next boot" >&2
    return 0
  fi
  sudo "$SYSTEMCTL" daemon-reload
  echo "$PKG: reloaded systemd units"
}

_gpu_driver() {
  [ -n "${BS_GPU_DRIVER+x}" ] && { printf '%s' "$BS_GPU_DRIVER"; return 0; }
  for _d in "$BS_DRM_ROOT"/card*/device/driver; do
    [ -e "$_d" ] || continue
    [ "$(basename "$(readlink -f "$_d")")" = xe ] && { printf xe; return 0; }
  done
  # PROPHYLACTIC, not a fix for a live bug: every call site today reads this
  # through `[ "$(_gpu_driver)" = xe ]`, where the status is discarded, so
  # falling off cannot bite. It is one bare call away from the failure the
  # since-removed `_native_mode` actually had, and it has no test for that
  # reason.
  return 0
}
_uses_dracut() {
  case "${BS_USES_DRACUT:-auto}" in 1) return 0 ;; 0) return 1 ;; esac
  command -v dracut >/dev/null 2>&1 && [ -d /etc/dracut.conf.d ]
}
_rm_managed() {
  [ -e "$1" ] || return 0
  sudo rm -f "$1"; echo "$PKG: removed $2"; NEED_INITRAMFS=1
}
_dracut_conf() {
  printf '%s\n' \
    '# bootique early-KMS. Load the GPU driver early so the panel is native' \
    '# BEFORE the splash draws -- no low->native modeset to strand/zoom it.' \
    'force_drivers+=" xe "'
  _items=
  for _f in i915/xe2lpd_dmc.bin xe/lnl_guc_70.bin xe/lnl_huc.bin \
            xe/lnl_gsc_1.bin; do
    for _c in "$BS_FW_ROOT/$_f" "$BS_FW_ROOT/$_f.zst"; do
      [ -e "$_c" ] && _items="$_items $_c"
    done
  done
  [ -n "$_items" ] && printf 'install_items+="%s "\n' "$_items"
}
place_hook() {
  if cmp -s "$_hook_src" "$BS_HOOK_DST" 2>/dev/null; then
    echo "$PKG: early-KMS initramfs hook current"
  else
    sudo install -D -m 0755 -o root -g root "$_hook_src" "$BS_HOOK_DST"
    echo "$PKG: wrote early-KMS initramfs hook"; NEED_INITRAMFS=1
  fi
}
place_kms() {
  if _uses_dracut; then
    _rm_managed "$BS_HOOK_DST" "stale initramfs-tools hook (dracut box)"
    if [ "$(_gpu_driver)" = xe ]; then
      _tmp=$(mktemp); _dracut_conf > "$_tmp"
      if cmp -s "$_tmp" "$BS_DRACUT_CONF" 2>/dev/null; then
        echo "$PKG: dracut early-KMS conf current"
      else
        sudo install -D -m 0644 -o root -g root "$_tmp" "$BS_DRACUT_CONF"
        echo "$PKG: wrote dracut early-KMS conf (force xe)"; NEED_INITRAMFS=1
      fi
      rm -f "$_tmp"
    else
      _rm_managed "$BS_DRACUT_CONF" "dracut early-KMS conf (non-xe GPU)"
    fi
  else
    _rm_managed "$BS_DRACUT_CONF" "dracut early-KMS conf (non-dracut box)"
    place_hook
  fi
}

# The module's files: "<name> <mode>". All three are root's at boot.
_heads_files() {
  printf '%s\n' "module-setup.sh 0755" "bootique-heads 0755" \
    "bootique-heads.service 0644"
}
_heads_conf() {
  printf '%s\n' \
    '# bootique: the unlock screen on the laptop panel while its lid is open' \
    '# (plymouth/heads/bootique-heads); mirrored on every monitor otherwise.' \
    'add_dracutmodules+=" bootique-heads "'
}
# _rm_heads <why>: the module and its conf, file by file (no rm -r on a
# variable), then the directory only if that left it empty.
_rm_heads() {
  _had=
  while read -r _n _m; do
    [ -e "$BS_HEADS_MODDIR/$_n" ] || continue
    sudo rm -f "$BS_HEADS_MODDIR/$_n"; _had=1
  done <<EOF
$(_heads_files)
EOF
  # `|| :`: a directory something else put a file in stays, and under
  # set -e a failed last command of an && list would end the script.
  [ -d "$BS_HEADS_MODDIR" ] && sudo rmdir "$BS_HEADS_MODDIR" 2>/dev/null || :
  [ -e "$BS_HEADS_CONF" ] && { sudo rm -f "$BS_HEADS_CONF"; _had=1; }
  [ -n "$_had" ] && { echo "$PKG: removed the unlock-screen module ($1)"
                      NEED_INITRAMFS=1; }
  return 0
}
place_heads() {
  _uses_dracut || { _rm_heads "non-dracut box"; return 0; }
  while read -r _n _m; do
    if cmp -s "$_pkroot/heads/$_n" "$BS_HEADS_MODDIR/$_n" 2>/dev/null; then
      continue
    fi
    sudo install -D -m "$_m" -o root -g root "$_pkroot/heads/$_n" \
      "$BS_HEADS_MODDIR/$_n"
    echo "$PKG: wrote unlock-screen module $_n"; NEED_INITRAMFS=1
  done <<EOF
$(_heads_files)
EOF
  _tmp=$(mktemp); _heads_conf > "$_tmp"
  if ! cmp -s "$_tmp" "$BS_HEADS_CONF" 2>/dev/null; then
    sudo install -D -m 0644 -o root -g root "$_tmp" "$BS_HEADS_CONF"
    echo "$PKG: wrote dracut conf for the unlock-screen module"
    NEED_INITRAMFS=1
  fi
  rm -f "$_tmp"
}
heads_check() {
  if ! _uses_dracut; then
    ok "unlock-screen module not applicable (not a dracut box): mirrored"
    return 0
  fi
  while read -r _n _m; do
    _same "$_pkroot/heads/$_n" "$BS_HEADS_MODDIR/$_n" \
      "unlock-screen module $_n current" \
      "unlock-screen module $_n missing or stale (install)"
    _own_ok "$BS_HEADS_MODDIR/$_n" "unlock-screen module $_n"
  done <<EOF
$(_heads_files)
EOF
  _hc=$(mktemp); _heads_conf > "$_hc"
  _same "$_hc" "$BS_HEADS_CONF" \
    "dracut conf asks for the unlock-screen module" \
    "dracut conf for the unlock-screen module missing or stale (install)"
  rm -f "$_hc"
  _own_ok "$BS_HEADS_CONF" "unlock-screen dracut conf"
}

# THE DESK UNIT. The helpers, and the unit, generated so ExecStart names
# where the helpers really are.
_desk_files() { echo bootique-desk bootique-drm-order bootique-desk-apply; }
_desk_name() { basename "$BS_DESK_UNIT"; }
_desk_unit() {
  _u='plymouth-poweroff.service plymouth-reboot.service'
  _u="$_u plymouth-halt.service plymouth-kexec.service"
  printf '%s\n' \
    '# bootique: lay the shutdown splash out on the desk this box is at.' \
    '# Written by setup.sh install; removed by setup.sh uninstall.' \
    '[Unit]' \
    'Description=bootique: the shutdown splash on this desk' \
    'DefaultDependencies=no' "Before=$_u" \
    'ConditionKernelCommandLine=splash' \
    'ConditionKernelCommandLine=!nosplash' \
    'ConditionKernelCommandLine=!plymouth.enable=0' \
    'ConditionPathIsDirectory=/etc/bootique/desks' \
    '[Service]' 'Type=oneshot' \
    "ExecStart=$BS_LIBEXEC_DIR/bootique-desk-apply" \
    '# A Wants, not a Requires: a hung run delays the splash, never blocks.' \
    'TimeoutStartSec=15' \
    '[Install]' "WantedBy=$_u"
}
# _desk_enabled: systemctl says the unit is enabled. Absent systemctl: no.
_desk_enabled() {
  [ "$("$SYSTEMCTL" is-enabled "$(_desk_name)" 2>/dev/null)" = enabled ]
}
place_desk() {
  for _n in $(_desk_files); do
    cmp -s "$_root/libexec/$_n" "$BS_LIBEXEC_DIR/$_n" 2>/dev/null && continue
    sudo install -D -m 0755 -o root -g root "$_root/libexec/$_n" \
      "$BS_LIBEXEC_DIR/$_n"
    echo "$PKG: wrote desk helper $_n"
  done
  _tmp=$(mktemp); _desk_unit > "$_tmp"
  if ! cmp -s "$_tmp" "$BS_DESK_UNIT" 2>/dev/null; then
    sudo install -D -m 0644 -o root -g root "$_tmp" "$BS_DESK_UNIT"
    echo "$PKG: wrote $(_desk_name)"; NEED_DAEMON_RELOAD=1
  fi
  rm -f "$_tmp"
  if ! command -v "$SYSTEMCTL" >/dev/null 2>&1; then
    echo "$PKG: $SYSTEMCTL absent; $(_desk_name) NOT enabled" >&2
  elif ! _desk_enabled; then
    sudo "$SYSTEMCTL" enable "$(_desk_name)" >/dev/null 2>&1 \
      && echo "$PKG: enabled $(_desk_name)" \
      || echo "$PKG: could not enable $(_desk_name)" >&2
  fi
  return 0
}
# _rm_desk: disable, then remove file by file (no rm -r on a variable); the
# cache's turned slices by name pattern; each directory only if empty.
_rm_desk() {
  if [ -e "$BS_DESK_UNIT" ]; then
    if _desk_enabled; then
      sudo "$SYSTEMCTL" disable "$(_desk_name)" >/dev/null 2>&1 || :
    fi
    sudo rm -f "$BS_DESK_UNIT"; NEED_DAEMON_RELOAD=1
    echo "$PKG: removed $(_desk_name)"
  fi
  for _n in $(_desk_files); do
    if [ -e "$BS_LIBEXEC_DIR/$_n" ]; then sudo rm -f "$BS_LIBEXEC_DIR/$_n"; fi
  done
  [ -d "$BS_LIBEXEC_DIR" ] && sudo rmdir "$BS_LIBEXEC_DIR" 2>/dev/null || :
  if [ -d "$BS_DESK_CACHE" ]; then
    sudo find "$BS_DESK_CACHE" -maxdepth 1 -type f -name '*.png' -delete
    sudo rmdir "$BS_DESK_CACHE" 2>/dev/null || :
  fi
  return 0
}
# desk_unit_check: the helpers and the unit current and root's, and the
# unit ENABLED. Enabled is the live state for a shutdown oneshot: it never
# stays running, and "will it run" is exactly whether it is wanted.
desk_unit_check() {
  for _n in $(_desk_files); do
    _same "$_root/libexec/$_n" "$BS_LIBEXEC_DIR/$_n" \
      "desk helper $_n current" "desk helper $_n missing or stale (install)"
    _own_ok "$BS_LIBEXEC_DIR/$_n" "desk helper $_n"
  done
  _du=$(mktemp); _desk_unit > "$_du"
  _same "$_du" "$BS_DESK_UNIT" "$(_desk_name) current" \
    "$(_desk_name) missing or stale (install)"
  rm -f "$_du"
  _own_ok "$BS_DESK_UNIT" "$(_desk_name)"
  if _desk_enabled; then ok "$(_desk_name) enabled (runs before the splash)"
  else bad "$(_desk_name) not enabled (install)"; fi
}

# desk_check: which desk this box is at right now, as the shutdown splash
# will see it (libexec/bootique-desk decides; this only reports). Read-only.
# No desk is normal (undocked, a stranger's monitor): OK. Bad desk data,
# or a known desk with a monitor the registry lacks, is a FAULT: install
# cannot repair it (tackup writes the desks, from hwdp), and a silent
# fallback to mirrored is how the layout would rot unseen. A head order it
# could not read here (no /dev/dri access) is said, not hidden.
# _desk_head <head line>: `<i>=<conn>`, plus `@<rot>` when it is turned.
_desk_head() {
  # shellcheck disable=SC2086  # a head line IS words
  set -- $1
  if [ "$5" = 0 ]; then echo "$2=$3"; else echo "$2=$3@$5"; fi
}
desk_check() {
  # It exits 0 on every path it knows; anything else is a bug or a missing
  # file, and FAILs rather than reading as "no desk".
  if ! _do=$(sh "$_root/libexec/bootique-desk" 2>&1); then
    bad "desk layout: libexec/bootique-desk failed: $_do"; return 0
  fi
  _dn=; _hs=; _dp=; _dord=
  while IFS= read -r _l; do
    case $_l in
      'fault '*) fault "desk layout: ${_l#fault }" ;;
      'none '*) ok "desk layout: none (${_l#none }); the splash mirrors" ;;
      'desk '*) _dn=${_l#desk } ;;
      'head '*) _hs="$_hs $(_desk_head "$_l")" ;;
      'primary '*) _dp=${_l#primary } ;;
      'order ok') _dord= ;;
      'order unread '*) _dord="; head order NOT checked: ${_l#order unread }"
        ;;
      *) bad "desk layout: bootique-desk said '$_l' (a bug)" ;;
    esac
  done <<EOF
$_do
EOF
  [ -z "$_dn" ] || ok "desk layout: desk $_dn, heads$_hs, primary $_dp$_dord"
}

plymouth_install() {
  _load_mode
  echo "$PKG: unlock prompt mode: $_MODE ($_MODE_WHY)"
  place_theme
  select_theme
  place_dropin
  place_quitwait
  place_kms
  place_heads
  place_desk
}

# _kms_check: whichever early-KMS mechanism this box's generator uses.
_kms_check() {
  if _uses_dracut; then
    if [ "$(_gpu_driver)" = xe ]; then
      if grep -qE 'force_drivers.*\bxe\b' "$BS_DRACUT_CONF" 2>/dev/null
      then ok "dracut early-KMS conf forces xe"
      else bad "dracut early-KMS conf missing or not forcing xe (install)"; fi
      if [ -e "$BS_HOOK_DST" ]; then
        bad "stale initramfs-tools hook on a dracut box (install)"; fi
    else ok "early-KMS not applicable (GPU is not xe)"; fi
  else
    _same "$_hook_src" "$BS_HOOK_DST" "early-KMS initramfs hook current" \
      "early-KMS initramfs hook missing or stale (install)"
  fi
  return 0
}

plymouth_check() {
  _load_mode
  ok "unlock prompt mode: $_MODE ($_MODE_WHY)"
  _st=$(mktemp)
  _gen_script "$_st"
  _same "$_st" "$BS_THEMEDIR/bootique.script" \
    "plymouth theme bootique.script current ($_MODE unlock)" \
    "plymouth theme bootique.script stale or wrong unlock mode (install)"
  rm -f "$_st"
  while read -r _name _srcpath; do
    [ -n "$_name" ] || continue
    _same "$_srcpath" "$BS_THEMEDIR/$_name" "plymouth theme $_name current" \
      "plymouth theme $_name missing or stale (install)"
  done <<EOF
$(_theme_files)
EOF
  if _alt_is_bootique; then ok "default.plymouth -> bootique"
  else bad "default.plymouth not set to bootique (install)"; fi
  _sd=$(mktemp)
  if _splash_dropin > "$_sd"; then
    _same "$_sd" "$BS_DROPIN" \
      "splash cmdline drop-in current (appends $BS_CMDLINE)" \
      "splash cmdline drop-in missing or stale (install)"
  else bad "splash cmdline words refused (BS_CMDLINE)"; fi
  rm -f "$_sd"
  _kms_check
  # Everything root reads: the theme plymouthd interprets as root, the splash
  # cmdline drop-in grub-mkconfig sources, and whichever early-KMS mechanism
  # this box uses (the dracut conf is SOURCED as shell; the hook is EXECUTED).
  _qw=$(mktemp)
  _quitwait_conf > "$_qw"
  _same "$_qw" "$BS_QUITWAIT_DROPIN" \
    "plymouth-quit-wait drop-in current (holds for plymouthd exit)" \
    "plymouth-quit-wait drop-in missing or stale (install)"
  rm -f "$_qw"
  _plymouth_root_check
  heads_check
  desk_unit_check
  return 0
}

# The splash half's PRIVILEGE assertions, split out of plymouth_check both to
# keep it under the 50-line rule and because they ask a different question:
# not "is the content current" but "is what ROOT reads safe, and is the copy
# that actually BOOTS current". plymouthd interprets the theme as root,
# grub-mkconfig sources the cmdline drop-in, systemd reads the quit-wait
# drop-in, dracut SOURCES the KMS conf and initramfs-tools EXECUTES the hook.
_plymouth_root_check() {
  _own_ok "$BS_THEMEDIR/bootique.script" "plymouth theme script"
  _own_ok "$BS_DROPIN" "splash cmdline drop-in"
  _own_ok "$BS_QUITWAIT_DROPIN" "plymouth-quit-wait drop-in"
  if _uses_dracut; then _own_ok "$BS_DRACUT_CONF" "dracut early-KMS conf"
  else _own_ok "$BS_HOOK_DST" "early-KMS initramfs hook"; fi
  _STAGE='initramfs freshness'
  _initrd_fresh
  return 0
}

# _initrd_fresh: the splash that actually runs at the LUKS prompt is the copy
# BAKED INTO THE INITRAMFS, not the one on disk, so every content check above
# can pass while the boot still shows the previous theme. install rebuilds on
# any change, so a stale image means something went wrong after it: a failed
# regen, a hand-edited theme, or a /boot rolled back by a snapshot (this fleet
# runs grub-btrfs, which makes that a real path rather than a hypothetical).
# Compares mtimes, which needs no root: /boot is traversable even though the
# image itself is 0600.
_initrd_fresh() {
  _img=$(_initrd_img) || return 0
  _newest=$BS_THEMEDIR/bootique.script
  for _f in "$BS_THEMEDIR"/* "$BS_DRACUT_CONF" "$BS_HOOK_DST" \
      "$BS_HEADS_MODDIR"/* "$BS_HEADS_CONF"; do
    [ -e "$_f" ] || continue
    [ "$_f" -nt "$_newest" ] && _newest=$_f
  done
  _stale_ok "$_img" "$_newest" "initramfs" "installed theme/early-KMS"
}

# =========================== shared regen + dispatch ========================
# The initramfs composition guard. bootique's regen rebuilds the WHOLE
# initramfs, which on a real box also carries OTHER owners' payloads (an early
# ssh server for remote unlock, a network-unlock client, forced NIC drivers).
# Those compose through their own drop-ins, so a correct rebuild keeps them, but
# a rebuild is exactly where a config problem elsewhere turns into a box that
# boots without the thing that unlocks it, and nothing would notice until the
# reboot. So: list the image before and after, and report anything that
# DISAPPEARED. Deliberately mechanism-AGNOSTIC, it never learns what clevis or
# an early-boot sshd are: that keeps bootique unfused from the unlock mechanism
# while still refusing to drop it on the floor quietly.
BS_INITRD_DIR=${BS_INITRD_DIR:-/boot}
LSINITRAMFS=${LSINITRAMFS:-lsinitramfs}
LSINITRD=${LSINITRD:-lsinitrd}
COMPOSITION_LOST=

# _initrd_img: the image `update-initramfs -u` rewrites, i.e. the DEFAULT-boot
# kernel's = the NEWEST installed, not `uname -r` (targeting the running kernel
# is the classic mismatch trap).
_initrd_img() {
  # shellcheck disable=SC2012  # kernel filenames carry no spaces or newlines,
  # and `sort -V` over `ls` is what picks the NEWEST version here.
  _k=$(ls "$BS_INITRD_DIR"/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' \
       | sort -V | tail -1)
  [ -n "$_k" ] || return 1
  [ -f "$BS_INITRD_DIR/initrd.img-$_k" ] || return 1
  printf '%s' "$BS_INITRD_DIR/initrd.img-$_k"
}

# _initrd_list <img>: sorted paths inside the image; empty if it cannot be read.
# lsinitramfs is PREFERRED because it prints bare paths. dracut's lsinitrd
# offers only an ls -l style table, so that branch has to parse it (taking the
# last field, and the link name rather than the target on a symlink line).
_initrd_list() {
  if command -v "$LSINITRAMFS" >/dev/null 2>&1; then
    sudo "$LSINITRAMFS" "$1" 2>/dev/null | sort -u
  elif command -v "$LSINITRD" >/dev/null 2>&1; then
    sudo "$LSINITRD" "$1" 2>/dev/null | awk '
      /^[-dlbcps][rwxsStT-][rwxsStT-]/ {
        if ($(NF - 1) == "->") print $(NF - 2); else print $NF }' | sort -u
  fi
}

# _report_dropped <before-file> <after-file>: loud on anything that vanished.
_report_dropped() {
  _gone=$(comm -23 "$1" "$2")
  if [ -z "$_gone" ]; then
    echo "$PKG: initramfs composition intact ($(wc -l < "$2") paths)"
    return 0
  fi
  _n=$(printf '%s\n' "$_gone" | wc -l)
  echo "$PKG: !! the rebuilt initramfs DROPPED $_n path(s) the previous one" \
       "carried:" >&2
  printf '%s\n' "$_gone" | head -20 | sed 's/^/  - /' >&2
  [ "$_n" -gt 20 ] && echo "  ... and $((_n - 20)) more" >&2
  echo "$PKG: another owner's payload may now be missing (remote unlock, a" \
       "network unlock client, a forced NIC). CHECK BEFORE YOU REBOOT." >&2
  COMPOSITION_LOST=1
}

# The initramfs half of a regen. Split from the grub half because the two have
# nothing in common but their trigger: different tool, different failure mode
# (a missing generator is fatal here, a missing grub is merely not applicable),
# and only this one carries the composition guard.
_regen_initramfs() {
  [ -n "$NEED_INITRAMFS" ] || return 0
  echo "$PKG: rebuilding initramfs (theme or early-KMS changed)"
  _img=$(_initrd_img) || _img=
  _before=
  if [ -n "$_img" ]; then
    _before=$(mktemp)
    _initrd_list "$_img" > "$_before"
    # An unreadable image is not a pass: say the guard did not run.
    if [ ! -s "$_before" ]; then
      rm -f "$_before"; _before=
      echo "$PKG: cannot list $_img; composition NOT checked this run" >&2
    fi
  fi
  # An ABSENT generator is a real failure, not a skip: a theme change is
  # pending and nothing will bake it in, so the next boot shows the old splash.
  # Said plainly, because the bare failure is a 127 out of sudo.
  if ! command -v "$UPDATE_INITRAMFS" >/dev/null 2>&1; then
    echo "$PKG: $UPDATE_INITRAMFS absent; the initramfs CANNOT be rebuilt," \
         "so the theme change will not take effect" >&2
    _reported=1; return 1
  fi
  sudo "$UPDATE_INITRAMFS" -u
  [ -n "$_before" ] || return 0
  _after=$(mktemp)
  _initrd_list "$_img" > "$_after"
  _report_dropped "$_before" "$_after"
  rm -f "$_before" "$_after"
}

# The grub half. The _has_grub gate lives HERE and not at the call site,
# because a GRUBLESS box still reaches this: the splash half writes a cmdline
# drop-in under /etc/default/grub.d, which sets NEED_GRUB even when the grub
# half was skipped. Without the gate, install announced "skipping the grub
# theme" and then died 127 on the very command it had just called absent.
_regen_grub() {
  [ -n "$NEED_GRUB" ] || return 0
  if _has_grub; then
    echo "$PKG: regenerating grub.cfg (menu or cmdline changed)"
    sudo "$GRUB_MKCONFIG" -o "$GRUB_CFG"
  else
    echo "$PKG: no grub here; nothing to regenerate (drop-in left in place)"
    NEED_GRUB=
  fi
}

regen() {
  _regen_initramfs || return 1
  _regen_grub
  [ -n "$NEED_INITRAMFS$NEED_GRUB" ] \
    && echo "$PKG: boot cosmetics changed; reboot to see them."
  return 0
}

do_install() {
  # Deps first, before anything is placed: on a terminal the missing ones
  # are installed (sudo asks); off one the command is named and this fails.
  # Under an integrator (DEPS_INTEGRATOR) a miss only warns.
  deps_ensure "$BS_DEPS_LIST" "$0" || { _reported=1; return 1; }
  _did=
  if _has_grub; then grub_install; _did=1
  else echo "$PKG: grub-mkconfig absent; skipping the grub theme"; fi
  if _has_plymouth; then plymouth_install; _did=1
  else echo "$PKG: plymouth absent; skipping the boot splash"; fi
  [ -n "$_did" ] || { echo "$PKG: neither grub nor plymouth here; nothing"
                      return 0; }
  _reload_systemd
  regen
  if _has_plymouth; then crash_preserve; fi
  # A rebuild that lost another owner's payload exits NON-ZERO: the cosmetics
  # installed fine, but the box's boot may no longer be able to unlock itself,
  # and that must not read as success to a human or to a provisioning layer.
  # Self-clearing: the next run's "before" no longer has those paths either, so
  # an intended removal warns exactly once.
  [ -z "$COMPOSITION_LOST" ] || { _reported=1; return 1; }
}

do_uninstall() {
  for _f in "$GRUB_DROPIN_DST" "$BS_DROPIN" "$BS_DRACUT_CONF" \
            "$BS_HOOK_DST" "$BS_QUITWAIT_DROPIN"; do
    [ -e "$_f" ] && { sudo rm -f "$_f"; echo "$PKG: removed $_f"
                      NEED_DAEMON_RELOAD=1; }
  done
  # Leave no empty .d behind. rmdir only ever removes an EMPTY directory, so
  # it cannot take anything else's drop-in with it.
  _rm_heads uninstall
  _rm_desk
  _qwdir=$(dirname "$BS_QUITWAIT_DROPIN")
  [ -d "$_qwdir" ] && sudo rmdir "$_qwdir" 2>/dev/null || :
  revert_quiet_boot
  _has_plymouth && _alt_is_bootique && {
    sudo "$UPDATE_ALTERNATIVES" --remove "$BS_ALT_NAME" "$_alt_target" \
      2>/dev/null || :; echo "$PKG: removed default.plymouth alternative"; }
  [ -d "$GRUB_ASSETDIR" ] && { sudo rm -rf "$GRUB_ASSETDIR"
                              echo "$PKG: removed $GRUB_ASSETDIR"; }
  [ -d "$BS_THEMEDIR" ] && { sudo rm -rf "$BS_THEMEDIR"
                            echo "$PKG: removed $BS_THEMEDIR"; }
  NEED_GRUB=1 NEED_INITRAMFS=1
  _reload_systemd
  regen
  [ -d "$BS_CRASH_DIR" ] && echo "$PKG: kept the plymouthd crash archive" \
    "$BS_CRASH_DIR (evidence, not theme; remove it by hand)"
  echo "$PKG: uninstalled (reverts to a plain boot on the next rebuild)."
}

# deps_check: share/deps probed (shared-notes _install-placement.md,
# "setup.sh deps"), rendered by the canonical deps_report: a missing runtime
# dep FAILs naming its package, a missing test dep WARNs, optional ones are
# counted, never probed. Reports, never installs: its FAIL names the remedy
# (`deps install`), and the integrator installs.
# Its lines are plain, never coloured (the library's own form).
deps_check() {
  deps_report "$BS_DEPS_LIST" '  ' "$0" || RC=1
  return 0
}

do_check() {
  _STAGE='check header'
  echo "== $PKG (boot cosmetics: grub menu + plymouth splash) =="
  _STAGE='system deps'; deps_check
  _any=
  _STAGE='grub assertions'
  if _has_grub; then grub_check; _any=1
  else ok "grub-mkconfig absent; boot-menu styling not applicable"; fi
  _STAGE='plymouth assertions'
  if _has_plymouth; then plymouth_check; _any=1
    _STAGE='desk layout'; desk_check
    _STAGE='plymouthd crash watch'; crash_check
  else ok "plymouth absent; boot splash not applicable"; fi
  _STAGE='check tail'
  [ -n "$_any" ] || ok "neither grub nor plymouth present"
}

_U="usage: setup.sh [install|uninstall|check|ack-crashes|test|deps|version]"
_U="$_U
       setup.sh deps install [runtime|test|optional...]"
# _deps_verb deps [install [scope...]]: the list, or installing from it
# (deps_install: what is missing, that root is needed, then sudo apt-get).
# Any other argument is refused with 1: 2 would read as "not adopted".
_deps_verb() {
  [ "$#" -gt 1 ] || { deps_lines < "$BS_DEPS_LIST"; return; }
  [ "$2" = install ] || {
    echo "setup.sh: deps takes only 'install' ('$2'): one list" >&2; exit 1; }
  shift 2
  for _ds; do
    case $_ds in runtime|test|optional) ;;
      *) echo "setup.sh: deps install: no scope '$_ds'" >&2; exit 1 ;; esac
  done
  deps_install "$BS_DEPS_LIST" "$@"
}
case "${1:-install}" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
  check)     do_check; _reported=1; exit "$RC" ;;
  ack-crashes) crash_ack ;;
  test)      exec sh "$_root/test/run" ;;
  deps)      _reported=1; _deps_verb "$@" || exit 1 ;;
  version)   echo "$PKG $VERSION" ;;
  -h|--help|help) echo "$_U" ;;
  *) echo "setup.sh: unknown command '${1:-}'" >&2; echo "$_U" >&2
     _reported=1; exit 2 ;;
esac
