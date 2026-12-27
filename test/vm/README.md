# VM render harness (heavy, manual)

This renders the actual Plymouth splash headlessly in a KVM guest and dumps
frames, so the theme's real DRM look (the LUKS prompt with bullets, three-state
unlock hint, the dense boot scroll) is verified WITHOUT rebooting a box. It is
SEPARATE from the fast stub suite (`test/run`): it needs KVM + a full LUKS OS
install, so it is run by hand, not on every change.

## Pieces

- `build-luks-base`: builds the base image the render runs against: boots an
  Ubuntu cloud image as an installer and runs `tackdisk install` onto a blank
  disk. `PLYVM_SUITE` picks the release (default `noble`) for both the installer
  image and the debootstrapped suite, so they always match. EXTERNAL DEP:
  `tackdisk` (the day-zero disk installer) lives in a separate checkout; point
  `TACKDISK_REPO` at it (default `$HOME/src/tackup`). This is the one piece that
  reaches outside bootique, and installing a bootable LUKS OS is the installer's
  job, not the theme's.
- `plymouth-vmcheck` is the driver: injects THIS repo's theme (`plymouth/` +
  `background.png`) into an overlay on the base, boots, and screendumps. Reads
  the theme from the repo root by default (override `PLYVM_BOOTIQUE`).
- `plymouth-prep` runs in the guest: installs plymouth, injects the theme,
  rebuilds the initramfs.
- `plymouth-capture`: drives the boot over the qemu monitor/serial and
  screendumps the key frames, including the racing -> required -> rejected
  unlock states.
- `plymouth-verify`: asserts the frames rendered the expected elements
  (background fills every corner; the prompt pill is present); turns the harness
  from a screenshot tool into a pass/fail test.
- `vmexpect`: a generic expect-over-serial-socket driver.

## The late renderer

The capture VM carries a SECOND display device (`bochs-display`) whose driver is
held back by a modprobe.d blacklist and loaded by `late-renderer.service` a few
seconds into the splash hold. That reproduces the event this harness was
otherwise blind to, and it is the event behind the worst bug the theme has had:
a DRM device appearing while plymouthd is ALREADY RUNNING, after the unlock, so
plymouth attaches a new renderer and replays its password state onto it.

What is late is the DRIVER, not the hardware, which is the faithful model,
since on the real box the GPU was never absent, only its module was late. It is
done this way because qemu refuses to hotplug a display device at all
(`Device 'virtio-gpu-pci' does not support hotplugging`).

The gpu1 frames are named `boot-late-*` so the post-unlock "no pill" assertion
covers them with the rest. `plymouth-verify` reports whether plymouth
actually ADOPTED the renderer, because a run where it did not has not tested the
replay path however green the rest of the output looks, and a blank frame
would otherwise bank a free pass on the one assertion that matters most.

## Shutdown / reboot

One theme serves boot AND shutdown, branched on `Plymouth.GetMode()`, and the
`is_off` half (warp background, centred bright-green scroll, scrim, bold mode
label) is nearly half the theme. It used to be checked by hand-editing
`is_off=1` and re-running the BOOT harness, which exercises the layout but never
the branch that SELECTS it, so the one thing that could not be tested was
whether a real shutdown picks it at all.

The capture now ends by pressing the ACPI power button over the qemu monitor
(no login needed, so it costs no credentials) and screendumping in a tight loop.
`sdhold.service` holds the splash: a guest with nothing to stop powers off in
about a second, and the first attempt caught exactly one already-black frame.
The ordering is the trick: `plymouth-poweroff.service` runs LATE, so the usual
slow-`ExecStop` delay would land while units are still stopping, before the
shutdown splash exists. sdhold sits in the same late window instead, after the
splash is up and before the thing that cuts power.

Two assertions: the warp background REPLACED the forest (mean 0.23 against 0.77,
not a close call), and the bold mode label is on screen. The label is found by
COUNTING bright-green pixels rather than comparing bands, because on a radial
warp the
background varies enormously across the frame, so a spatial reference measures
the background rather than the text, which is how the first attempt managed to
measure noise. Bright-green-pixel fraction separates absolutely: 0.1224 in the
label band on every frame that drew it, EXACTLY 0.0000 on every control.

Frames that rendered nothing are excluded FIRST. A black frame is dark, so
"dark means the warp is up" would otherwise be satisfied by a display that had
already been torn down, which is precisely what the first run did, reporting a
cheerful pass over a single blank frame.

KNOWN, and visible in the `boot-late-*` frames: the second display renders at
its own size (1280x800) while the layout was computed for the primary
(1440x900), so the boot-log scroll sits partly off its left edge. A `script`
theme has ONE coordinate space and plymouth draws every sprite to every
renderer, so a two-display guest of MIXED sizes cannot have both right. It is
not known to affect the fleet (one GPU driving several outputs is a different
case) and is not asserted on; treat these frames as evidence about the PROMPT,
not about scroll placement.

## Initramfs generator: `PLYVM_INITRD`

`initramfs-tools` (the default) is the path this harness verifies today, and it
passes. `dracut` switches the guest to dracut, which matters because it is what
a real box here runs AND it changes who asks for the passphrase: systemd-
cryptsetup and systemd-ask-password, rather than initramfs-tools calling
`plymouth ask-for-password`. The theme's rejected state depends on how that path
sequences `display_normal`, so it deserves its own pass.

Both modes pass, but the dracut one only on a base matching the target release,
which is what `PLYVM_SUITE` is for:

    PLYVM_SUITE=resolute sh test/vm/build-luks-base
    PLYVM_INITRD=dracut sh test/vm/plymouth-vmcheck \
        /var/tmp/plyvm/base-resolute-target.qcow2 testpass123

On a NOBLE base the dracut mode proves nothing, and it is worth knowing why
before trusting a green run there. noble ships dracut 060, whose plymouth module
gates on a Fedora-ism Debian and Ubuntu never shipped, so the module is skipped
and the initramfs gets no splash (`plymouth-prep` shims that check; the shim
is a harmless no-op on a release that does not need it). Even shimmed, that
guest brings up no DRM device in the initramfs, so plymouth falls back to TEXT
mode, the `script` plugin never loads, and no theme state can be observed at
all. resolute ships dracut 110, which checks for `plymouth-populate-initrd`
instead and works.

## The unlock screen's monitors: `heads-vmcheck`

A separate, lighter driver for `plymouth/heads` (the dracut module that keeps
the unlock screen on the laptop panel while its lid is open). It boots to the
passphrase prompt with TWO virtio-gpu displays and screendumps both, without
unlocking:

    heads-vmcheck <base.qcow2> <passphrase> open|closed [outdir]

A VM has no lid and its panels are `Virtual-N`, so `heads-prep` puts the
module's own knobs on the kernel command line (`bootique.lid=`,
`bootique.panel=Virtual-1`). `open` must keep the first display (the photo and
the pill on it, nothing on the other); `closed` must mirror (the photo on
both). The kept display is the SMALLER one on purpose, so a kept head laid
out for the whole scene instead of itself shows a crop of it; `heads-verify`
catches that by the pill's WIDTH against the display (0.36 laid out for
itself, 0.51 as a crop, measured), since the pill's position alone could not:
the first version of this check passed a mirrored crop. Which display was
kept is read from the module's own log line on the serial console, not assumed
from device order. `heads-verify` judges the two frames.

## Desk layout (desk-vmcheck)

The shutdown splash laid out across a desk (`libexec/bootique-desk`), in a
real plymouth:

    desk-vmcheck <base.qcow2> <passphrase> desk|mirror|skew [outdir]

One virtio-gpu with THREE named outputs (qemu 10's `outputs`), so each has
its own EDID, as distinct monitors do, and plymouth sees them as one card.
qemu enables an output only once a display client gives it a size, which
`-display none` never does, so the display is `dbus` on a PRIVATE bus at a
fixed socket path (a generated address carries a comma qemu's option parser
splits on), and `SetUIInfo` sizes them 1280x800, 1920x1080, 1280x720.

`desk-prep` installs the SHIPPED pieces: the three helpers in
`/usr/libexec/bootique` and `bootique-desk.service` (its text cut from
setup.sh's `_desk_unit`, so there is one source), enabled. `desk-gen` plays
the integrator, at shutdown just before that unit: a desk from the LIVE
EDIDs, output 2 turned 90, each slice a solid colour chosen by CONNECTOR,
output 2's portrait with a white block top-left. `desk-verify` requires
each output's four corners: its own colour, the label on output 0 only, and
output 2's block BOTTOM-left (turned anti-clockwise, as a clockwise-turned
monitor needs; the wrong way puts it top-right). A head order other than
the predicted one puts a colour on the wrong output, and a failed
validation in the theme shows as a mirrored frame. plymouth-prep installs
imagemagick for the guest (`extra-packages`, from universe). `mirror` is
a negative control (a desk holding none of these monitors, so the theme
is left as installed); `skew` is the theme's own (the right desk with output
0's size transposed, which only the theme's aspect check can refuse). Both
must show the old mirrored look on every output. `desk-verify` reads qemu's
8-bit PPMs in pure Python and refuses deeper ones (ImageMagick writes 16-bit
by default). It counts green-dominant pixels for the label: the bold label is
a darker green than the scroll, and a bright-green fraction threshold failed
the first real frame that visibly drew both.

## Run

    # once per suite: drop its cloud image in the scratch dir, from
    #   https://cloud-images.ubuntu.com/<suite>/current/
    sh test/vm/build-luks-base                 # ~5-8 min, needs TACKDISK_REPO
    sh test/vm/plymouth-vmcheck \
        /var/tmp/plyvm/base-noble-target.qcow2 testpass123

    # the dracut pass, on a base matching the release a real box runs
    PLYVM_SUITE=resolute sh test/vm/build-luks-base
    PLYVM_INITRD=dracut sh test/vm/plymouth-vmcheck \
        /var/tmp/plyvm/base-resolute-target.qcow2 testpass123

PNG frames land in `/var/tmp/plyvm/shots`. Needs `kvm`, `qemu-system-x86_64`,
`OVMF`, `python3`, `imagemagick`, `socat`, `xorriso`. Host-side, NO sudo (the
guest is root). Re-run at a second resolution (`PLYVM_XRES`/`PLYVM_YRES`) to
exercise the fraction-based layout scaling.
