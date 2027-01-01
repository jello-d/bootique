# bootique

**One boot look, from the GRUB menu through the LUKS prompt to the greeter.**

bootique is a boot-cosmetics suite: a GRUB menu theme and a Plymouth boot
splash that share one forest photo and one palette, so a machine looks like
itself from power-on to login. Unlike a `~/.local` gadget it is a *theme pack
with a system installer*: its `setup.sh` installs to `/boot/grub/themes/
bootique` and `/usr/share/plymouth/themes/bootique` (root, sudo) and rebuilds
the initramfs + `grub.cfg`.

- **GRUB menu theme**: a photo background, deep-purple menu text, a
  light-green selection bar, and a purple frame near the screen edges. A real
  GRUB theme (not the 16-colour `menu_color` knob) so the colours are exact
  hex. The menu runs at 1024x768 so the panel scales it up: the font is GRUB's
  built-in Unifont 16, because Secure Boot refuses every font file from disk.
- **Plymouth boot splash**: a `script`-plugin theme: the forest photo, a green
  "unlock disk" pill with passphrase bullets, a three-state unlock prompt (see
  below), and a rolling boot-log. One theme serves boot and shutdown, branched
  on `Plymouth.GetMode()`.
- **Early-KMS**: forces the GPU driver + firmware into the initramfs so the
  panel is at native resolution *before* Plymouth's first frame, killing the
  post-unlock resize/zoom. Self-gating: a dracut `force_drivers` drop-in on a
  dracut box with an `xe` GPU, the initramfs-tools hook otherwise, nothing on a
  non-xe box. Composes with other initramfs drop-ins (e.g. an early-boot ssh
  server for remote unlock) via `update-initramfs -u`.

## Install

    ./setup.sh install     # place both themes + early-KMS; regen initramfs+grub
    ./setup.sh uninstall   # remove the themes + drop-ins; back to a plain boot
    ./setup.sh check       # audit; [OK]/[FAIL] markers; non-zero on drift
    ./setup.sh ack-crashes # acknowledge the plymouthd crashes check warned of
    ./setup.sh test        # the in-repo stub suite (no root, nothing touched)
    ./setup.sh deps        # the system dependencies, one per line
    ./setup.sh deps install # install the missing ones (sudo apt-get)

`install` is idempotent because every piece is cmp/size/stamp-gated, so a
settled box
is a no-op and the initramfs/`grub.cfg` regenerate only on a change. It needs
sudo for the system installs. The system dependencies have one list,
`share/deps` (`deps` prints it): Plymouth, ImageMagick, systemd-coredump and
python3 at runtime, bubblewrap, git and shellcheck for the tests. `check`
FAILs on a missing runtime one, naming its package and the remedy, and
warns on a test one. `deps install [runtime|test|optional...]` (default
runtime) says what is missing, then runs `sudo apt-get install`. `install`
checks the runtime ones first: on a terminal it offers to install them, off
one it names that command and fails, and under a provisioner (which sets
`DEPS_INTEGRATOR`) it only warns.
plymouth-label (the splash's text) is not in the list: it ships only a
plugin under a multiarch library path, which the list has no way to probe.
A box without GRUB or without Plymouth simply skips that half.

`uninstall` removes everything it placed. It also reverts the one file bootique
edits but does not own (`/etc/grub.d/10_linux`), and *only* where a stamp
records that the edit was bootique's: where the setting already matched, it
cannot tell its own change from your preference, so it leaves it alone.

Tunables are environment variables read by `setup.sh`: the selection and frame
colours, and every system path (the last so the test can drive it against a
scratch tree).

There is no font setting. An earlier version generated DejaVu Sans Mono fonts
and sized them per panel, but on a Secure Boot box the signed GRUB refuses
every font file ("prohibited by secure boot policy"), so they never loaded and
the menu always used the built-in Unifont. Install removes fonts an older
version left, and the menu's size now comes from its resolution
(`GRUB_GFXMODE` in `grub/bootique.cfg`).

## The unlock prompt

Where a network auto-unlock (clevis/Tang) exists it races the human for the
*same* passphrase request: Plymouth is told to prompt at the instant clevis
starts trying, and nothing in the protocol says which one is expected. So the
pill is live from the first frame in either mode (typing has always worked;
the theme used to hide that), and the block around it carries the state:

| state    | what the screen says                                          |
| -------- | ------------------------------------------------------------- |
| racing   | **Unlocking automatically over the home network** as the       |
|          | headline, a progress track counting its window down, and the   |
|          | pill below under *or type your passphrase*                     |
| required | amber **Auto-unlock did not answer** + *type your passphrase   |
|          | to continue*                                                   |
| rejected | amber *incorrect passphrase, type it again* under the pill     |

While an auto-unlock is actually running it owns the headline, because that is
the thing happening, because a boot waiting on the network should say so rather
than
bury it in a caption. The track fills one cell per second with a pulsing head,
so the wait reads as *active* rather than hung, and the seconds beside it say
how long the racing copy has left.

`required` arrives on a timer (~20s), so the racing copy can never linger on a
box whose anchor is unreachable. Since the pill no longer gates the ability to
type, that timer is cosmetic: guessing wrong relabels early or late, it can
never delay an unlock. The window and the tick rate it is counted in are one
declaration each, with the escalation derived from them, so the countdown on
screen and the state change can never disagree.

Once the root filesystem is mounted the prompt is **latched shut** for the rest
of the boot. Plymouth replays its state to the theme when a late-loading GPU
driver brings up a new renderer, which happens after switch-root on a discrete
GPU; without the latch the theme read that replay as a second attempt and put a
pill reading "incorrect passphrase" over a boot that had already succeeded.

A box with no auto-unlock skips `racing` altogether and never claims to be
auto-unlocking. That is the whole point of the mode being a per-box fact:

- `remote`: *expect a network unlock attempt.* Show the auto-unlock headline
  and its track, and escalate to amber if nothing answers.
- `local`: *never attempt, never imply one.* No racing state, no track, no
  headline about a home network. A box that cannot auto-unlock must not make a
  promise it cannot keep, so this is enforced in the theme rather than left to
  copy: in `local` the racing state is closed before the first frame.

Either way the pill is live and typeable, so the mode only ever changes what
the screen *claims*, never what you can do. Which mode a box gets is baked into
the theme at install time, because the Plymouth script language can read
neither a file nor the kernel command line:

    ./setup.sh install                        # autodetect (is clevis here?)
    BS_UNLOCK_MODE=remote ./setup.sh install  # override, this run only
    echo remote | sudo tee /etc/bootique/unlock-mode   # persistent override

The file is the hook for a provisioning layer: it is read by `check` too, which
an environment variable would not be, so a box pinned by policy audits clean
instead of reporting drift it cannot explain. Pin it explicitly on any box
whose answer must not depend on detection, because autodetection asks the cheap,
sudo-free question ("does this box carry clevis?"), which is not the same as
"is this disk actually bound to it".

`check` compares the installed theme against what *this* box should have, so a
box that gains or loses its auto-unlock reports drift instead of passing with
stale copy.

## Plymouth crashes

A plymouthd crash is never silent and never nags. `check` gives each crash
it has not seen acknowledged its own `[FAULT]`, read from systemd's journal
record of the unit's unclean exit (so it sees a crash whatever caught the
core), with a stack signature marked NEW or KNOWN against the acknowledged
ones and where the core is. `ack-crashes` records them, after which `check`
only counts them; a later crash reports again. A crash is a `[FAULT]`, not
a `[FAIL]`: a human must act and no `install` can repair it, so it is not
drift and leaves the exit code alone.

The cores are kept, because systemd's own store ages them out after two
weeks: `install` and `ack-crashes` both move any core still there into
`/var/lib/bootique/crashes/<stamp>-<boot>/` with the stack text. They stay
root-only (plymouthd is what reads a typed disk passphrase, so its memory
may hold one) and only the newest three keep their core; the stack text is
kept for all. `check` needs the system journal readable (the `adm` group)
and says so, as a `[FAULT]`, when it is not.

## Desk layouts

At a known desk the shutdown and reboot splash is laid out across its
monitors instead of mirrored: each monitor shows its own slice of the desk
wallpaper, and the label and scroll go on one upright monitor (the main
one if it is upright; plymouth's image rotation keeps an image's own size,
so a quarter-turned label would be clipped). The unlock screen is not done
yet.

A desk is `/etc/bootique/desks/<desk>/`, written by a provisioning layer:
`panels`, one line per monitor (`<edid-sha16> <rot> <x> <y> <w> <h>
[builtin] [primary]`, the sha256 of its EDID cut to 16 hex, `rot` the
degrees the monitor is turned clockwise seen from the front, `w h` its
logical size), and `<edid-sha16>.png`, that monitor's slice as it should
look on the glass. bootique only reads it, and only if root owns it and no
one else can write it.

`bootique-desk.service`, enabled into plymouth's shutdown units, runs just
before the splash. It matches the connected monitors (by EDID) to a desk,
predicts which splash head is which monitor (the kernel's connector order,
which is plymouth's), turns each slice to its monitor's scanout (cached in
`/var/cache/bootique/desk`), and binds a copy of the theme with the desk
written into it over the theme directory, for this shutdown only; nothing
under `/usr` is written. The theme re-checks the live monitors on every
frame (count, and each one's shape against the desk) and mirrors, as
before, on any mismatch. So does every case the unit is not sure of.

`check` reports the desk this box is at, its head order and the main
monitor, or why there is no layout. Bad desk data, or a known desk with a
monitor the data lacks, is a `[FAULT]`.

## Not the unlock mechanism

bootique is deliberately **just the look**. It is not fused with the disk-unlock
mechanism (clevis / dracut-sshd remote unlock); that is a separate,
boot-critical security path with a different owner. bootique only *reads*
whether such a mechanism is present, to pick its prompt copy; its early-KMS
drop-in *composes* with that setup's own initramfs drop-ins.

## Development

`./setup.sh test` runs the whole in-repo suite: the stub-driven install/check
tests, a shellcheck gate over every shell file (derived from the tracked set,
so a new script is covered the day it lands), and `test/conventions.t`, which
asserts eight conventions over the tracked files: 80 columns, no stray tabs,
indentation per language (2 spaces, and 4 for Python because PEP 8 and black
say so), bare names for what is executed, the `*_lib` marker for what is
sourced, the exec bit agreeing with the shebang, no em-dashes, and every shell
file parsing under its own interpreter.

The runner (`test/run`) and its sandbox (`test/jail`) are vendored from
agent-tools; bootique's part is data (`test/run.conf`, `test/jail.conf`).
Every test runs in a bubblewrap jail with an empty home, no network and
bootique's installed copies masked, and passes only when it exits 0 AND its
last verdict line reads `ok` or `skip`: a test that dies silently fails.

A tracked pre-commit hook RUNS that same test rather than reimplementing any of
it, and over the whole tree rather than your staged diff, so a violation
anywhere blocks the commit. Enable it once per clone:

    git config core.hooksPath .githooks

It is a backstop, not the rule: `--no-verify` bypasses it in one keystroke. A
deliberate exception is a path glob with its reason in
`test/conventions.exempt`, which this repo does not currently need.

## License

Apache-2.0.
