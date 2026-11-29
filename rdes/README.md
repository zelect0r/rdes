# Root Disable Enable Switch

Root off for daily use, root back on by booting OrangeFox. A small one-time
hook in the OrangeFox ramdisk makes the restore automatic even on FBE/PIN
protected devices; the ORS and `root-on.zip` remain as fallbacks. Everything
ships in one module ZIP: the `rdes` module, a multilingual WebUI and the restore
assets.

- **Module id:** `rdes`
- **Module name:** `Root Disable Enable Switch`
- **Works on:** any A/B Android device with a root manager and OrangeFox - including OnePlus 8T / KB2003 (verified there: Android 17, APatch, active slot `_b`)

## Features

- `boot.img` is the **stock / root-off** image.
- `apatch*.img` (or any other recognized patched image) is the **patched / root-on** image.
- User-supplied images always take priority over the built-in defaults.
- One-tap **Disable Root** / **Undo Disable Root** in the WebUI.
- **Prepare folder** also backs up `recovery_a.img` and `recovery_b.img` into
  `/sdcard/Download/rdes/`; existing backups are never overwritten.
- OrangeFox restores root automatically via a ramdisk hook (works with FBE + PIN);
  `openrecoveryscript` (ORS) and `root-on.zip` are kept as fallbacks.
- WebUI status reports slot, boot state, images, magic checks, ZIP, ORS,
  encryption, hook and pending state. The layout adapts to narrow and 1080p
  WebView widths, with compact confirmation buttons.
- **Safety Check** is a read-only pre-flight checklist. It compares SHA-256
  hashes of the active `boot_<slot>` against the expected image and the staged
  `/data/unencrypted/rdes-on.img`, and checks slot, magic, hook, ORS and FBE
  before disabling root.
- WebUI language button at the top right: English, German, French, Spanish,
  Russian, Polish, Chinese, Danish, Finnish, Greek, Italian, Japanese, Dutch
  and Czech. It defaults to the system language and remembers a manual choice.
  The menu uses the shared `webroot/i18n.js` helper; each module keeps its own dictionary.
- **Reboot** button next to Disable Root / Undo Disable Root, with confirmation.
- **crDroid keybox handoff:** before disabling root, the current `keybox.xml` is
  imported into crDroid's `Settings.Secure`. The previous setting **and** the
  original XML file (including its path) are backed up. As soon as root is back —
  via **Undo Disable Root** or on the next rooted boot — both are put back, so
  the original keybox is used again.

## Requirements

- A rooted device with an A/B boot layout (active slot detected automatically).
- APatch, KernelSU, Magisk or MMRL with a root WebUI bridge.
- OrangeFox recovery. For automatic restore on an encrypted device, apply the
  one-time ramdisk hook with [`tools/patch-orangefox.sh`](tools/patch-orangefox.sh)
  (reapply after every OrangeFox update). For the OnePlus 8T use
  [OrangeFox R11.3 V33](https://github.com/Wishmasterflo/device_oneplus_opkona/releases/tag/R11.3_V33)
  (`OrangeFox-R11.3-OPKONA-V33.img`).
- Two boot images in the download folder:
  - `boot.img` — stock image from your ROM build (root off)
  - `apatch*.img` — APatch-patched image (root on)
  - Patched images do **not** need to be renamed: `apatch*.img`,
    `magisk_patched*.img`, `magisk*.img`, `kernelsu*.img`, `ksu*.img`,
    `rooted*.img`, `boot-patched*.img`, `boot_patched*.img` and `patched*.img`
    are all detected, in that order. `boot.img` stays reserved for the stock
    image.
  - If you do not already have copies:
    - **Stock:** extract `boot.img` from the `payload.bin` of your ROM/firmware
      (for example with `payload-dumper-go` or another payload dumper).
    - **Patched:** while root is still on, dump the active boot partition, e.g.
      `dd if=/dev/block/by-name/boot_b of=/sdcard/Download/rdes/apatch.img bs=4M`
      (`boot_a`/`boot_b` depends on `ro.boot.slot_suffix`; the `by-name` symlink
      resolves to the real block device). If you only have the stock image,
      patch a copy with APatch instead.

## Folder layout

`/sdcard/Download/rdes/` (visible to OrangeFox without root):

| File | Purpose |
|---|---|
| `boot.img` | Stock image, flashed by **Disable Root** |
| `apatch*.img` (or other patched names) | Patched image, first recognized match is used for restore |
| `recovery_a.img`, `recovery_b.img` | First-copy backups of both recovery slots, created by **Prepare folder** |
| `root-on.zip` | Manual-install fallback ZIP |

`/data/adb/rdes/keybox/` holds the temporary crDroid handoff backup:
`keybox.xml`, `source` (original path), `secure-backup` (previous
`Settings.Secure` value) and `crdroid-applied`. These files are removed after a
successful restore.

When a disable is pending, the patched image and its restore script are staged
in `/data/unencrypted/rdes-on.img` and `/data/unencrypted/rdes-restore.sh`.
Fallback defaults are stored in `/data/adb/rdes/images/` as `boot-off.img` and
`boot-on.img`. **Copy defaults to folder** never overwrites your own files.

## Installation

1. Download `rdes.zip`.
2. Install it in APatch (or another root manager that supports Magisk-style modules).
   `customize.sh` sets the executable bits on the helper scripts.
3. Reboot, then open the module WebUI.
4. Place your `boot.img` and patched image (for example `apatch*.img` or
   `magisk_patched*.img`) in `/sdcard/Download/rdes/`.
5. Tap **Prepare folder** once to stage `root-on.zip` and back up the current
   patched boot image.
6. On FBE devices, run `tools/patch-orangefox.sh` once from a root shell to add
   the restore hook to both recovery slots.

## WebUI

| Button | Action |
|---|---|
| **Refresh status** | Shows slot, boot state, images, magic checks, ZIP, ORS, encryption, hook and pending state |
| **Safety Check** | Read-only pre-flight checks, including boot/staged SHA-256 comparison |
| **Prepare folder** | Stages `root-on.zip`, backs up the patched boot image and both recovery slots |
| **Copy defaults to folder** | Copies saved images without touching existing files |
| **Keybox → crDroid** | Imports `keybox.xml` into crDroid after backing up the old setting and file |
| **Disable Root** | Tap twice, then confirm: flashes `boot.img`, stages the restore and imports the keybox |
| **Undo Disable Root** | Flashes the patched image and cancels a pending disable (only while root is on) |
| **Reboot** | Confirms, then reboots the device normally |
| **🌐 language button** | Switches the whole UI (including status and messages); **Auto (system)** follows the WebView locale |

The confirmation uses an in-page dialog, so no native WebView title/URL is shown.
Its buttons are intentionally compact rather than full-width. Status is emitted
as one `KEY=value` line because WebUI bridges such as `ksu.exec()` return only
the last output line.

## How it works

![Root Disable Enable Switch WebUI](Screenshot_20261129-172805_APatch.png)

### Disable root

**Disable Root** checks the `ANDROID!` magic, detects the active slot, copies the
patched image plus a restore script to `/data/unencrypted/`, writes a short ORS
for unencrypted devices and flashes `boot.img` to `boot_<slot>`. After the
reboot, APatch/Magisk signals are gone.

<details>
<summary>ORS written by Disable Root (fallback for unencrypted devices)</summary>

```sh
cmd sh /data/unencrypted/rdes-restore.sh
reboot
```

</details>

### Re-enable root automatically

Boot OrangeFox (key combo or `adb reboot recovery`). The patched ramdisk calls
`/data/unencrypted/rdes-restore.sh` from `system/bin/runatboot.sh` *before* the
FBE decryption prompt, and again from `system/bin/postrecoveryboot.sh` after
decryption as a fallback. The script flashes the staged patched image to the
active boot slot, clears the pending marker and reboots into the patched system.

> While a disable is pending, booting OrangeFox for any reason restores root.
> This is the intended trigger.

### Undo a pending disable

While the running system is still rooted, **Undo Disable Root** flashes the
patched image back and removes the marker, ORS and staged files. After that, a
reboot stays rooted and OrangeFox will not restore anything.

### crDroid keybox handoff

crDroid keeps its TrickyStore keybox as base64 in `Settings.Secure`, which can
only be written while root is active. **Disable Root** therefore imports the
keybox *before* flashing the stock boot image. The keybox is looked for in this
order:

1. `/data/adb/tricky_store/keybox.xml`
2. `/data/adb/teesim/keybox.xml`
3. `/sdcard/Download/rdes/keybox.xml`
4. `/sdcard/Download/keybox.xml`

Before writing, rdes saves the previous `Settings.Secure` value and a copy of
the XML plus its original path under `/data/adb/rdes/keybox/`. The same handoff
can be triggered at any time with **Keybox → crDroid**.

After the import (and after the restore), rdes stops the GMS family and clears
the Play Store app data with `pm clear com.android.vending`. crDroid does the
same after a keybox change: Play Integrity otherwise keeps serving its cached
verdict, so a keybox change can look ineffective until that cache is gone.

The restore runs in two places, so it does not depend on which way root came
back:

- **Undo Disable Root** restores it immediately in the running system.
- `service.sh` restores it on the next rooted boot, including the OrangeFox
  auto-restore path where the WebUI was never opened.

Both paths write the old value back to `Settings.Secure` and copy the saved XML
to its original location (`/data/adb/tricky_store/keybox.xml` in the usual case)
with mode `0644`. The temporary backups are then deleted. If an import fails,
the disable is aborted before the boot partition is touched.

### Manual fallback

If the hook is missing (for example right after an OrangeFox update), tap
**Install → `/sdcard/Download/rdes/root-on.zip` → Reboot System** in OrangeFox.
The ZIP flashes the recognized patched image itself; no image selection is needed.

## Build from source

```sh
sh build.sh
```

This produces:

- `rdes.zip` — module ZIP containing:
  - `module.prop`, `customize.sh`, `action.sh`, `service.sh`
  - `tools/webui.sh`
  - `webroot/index.html`
  - `README.md`
  - `assets/root-on.zip` (the fallback ZIP, as in previous builds)
- `root-on.zip` — standalone OrangeFox recovery ZIP

`Prepare folder` copies `assets/root-on.zip` to `/sdcard/Download/rdes/root-on.zip`.

## Safety and notes

- The `ANDROID!` magic is checked before every flash.
- The slot comes from `ro.boot.slot_suffix` or `androidboot.slot_suffix` in `/proc/cmdline`
  and is baked into the recovery restore script.
- `/cache` is a symlink to `/data/cache` on many A/B devices. OrangeFox checks
  the ORS before decryption, so FBE devices need the ramdisk hook. The WebUI
  shows `Encrypted: yes`, `Restore hook` and `Pending undo` for diagnosis.
- The ramdisk hook is device-specific and must be reapplied after updating
  OrangeFox. Original recovery images are backed up by the patch script.
- Flashing the wrong image can make the system unbootable. In an emergency,
  manually flash the other image to `boot` in OrangeFox.
- The ROM SELinux rule `shell → su` comes from the ROM, not from APatch. It stays
  visible even with root off; this switch only removes the APatch/Magisk signals.

## Support

If you find rdes useful and would like to support its development and maintenance, you can support me on Ko-fi.

[☕️ Support zelect0r/rdes on Ko-fi](https://ko-fi.com/zelect0r)

Your support helps me continue developing and maintaining rdes. Thank you! ❤️

## License

Use at your own risk. Adapt and redistribute freely with attribution.

---

Copyright © 2026 zelect0r.
