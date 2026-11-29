# Root Disable Enable Switch (`rdes`)

Root off for daily use — root back on by simply booting OrangeFox. No manual
"Flash image to boot" step is needed. Everything ships in one module ZIP:
the `rdes` module, an English WebUI, and the auto-restore assets.

- **Module id:** `rdes`
- **Module name:** `Root Disable Enable Switch`
- **Works on:** any A/B Android device with a root manager and OrangeFox - including OnePlus 8T / KB2003 (verified there: Android 17, APatch, active slot `_b`)

## Features

- `boot.img` is the **stock / root-off** image.
- `apatch*.img` is the **patched / root-on** image.
- User-supplied images always take priority over the built-in defaults.
- One-tap **Disable Root** / **Enable Root** in the WebUI.
- OrangeFox automatically restores root via `openrecoveryscript` (ORS).
- WebUI status reports slot, boot state, image paths, magic checks, ZIP and ORS state.

## Requirements

- A rooted device with an A/B boot layout (active slot detected automatically).
- APatch, KernelSU, Magisk or MMRL with a root WebUI bridge.
- OrangeFox recovery with OpenRecoveryScript support. For the OnePlus 8T use
  [OrangeFox R11.3 V33](https://github.com/Wishmasterflo/device_oneplus_opkona/releases/tag/R11.3_V33)
  (`OrangeFox-R11.3-OPKONA-V33.img`).
- Two boot images in the download folder:
  - `boot.img` — stock image from your ROM build (root off)
  - `apatch*.img` — APatch-patched image (root on)

## Folder layout

`/sdcard/Download/rdes/` (visible to OrangeFox without root):

| File | Purpose |
|---|---|
| `boot.img` | Stock image, flashed by **Disable Root** |
| `apatch*.img` | Patched image, first match is used for restore |
| `root-on.zip` | Manual-install fallback ZIP |

Fallback defaults are stored in `/data/adb/rdes/images/` as `boot-off.img` and
`boot-on.img`. **Copy defaults to folder** never overwrites your own files.

## Installation

1. Download `rdes.zip`.
2. Install it in APatch (or another root manager that supports Magisk-style modules).
   `customize.sh` sets the executable bits on the helper scripts.
3. Reboot, then open the module WebUI.
4. Place your `boot.img` and `apatch*.img` in `/sdcard/Download/rdes/`.
5. Tap **Prepare folder** once to stage `root-on.zip` and back up the current
   patched boot image.

## WebUI

| Button | Action |
|---|---|
| **Refresh status** | Shows slot, boot state, image paths, magic checks, ZIP and ORS state |
| **Prepare folder** | Stages `root-on.zip` and backs up the patched boot image |
| **Copy defaults to folder** | Copies saved images without touching existing files |
| **Disable Root** | Tap twice, then confirm: writes the ORS and flashes `boot.img` |
| **Enable Root** | Flashes `apatch*.img` directly and removes the ORS (only while root is on) |

The confirmation uses an in-page dialog, so no native WebView title/URL is shown.
Status is emitted as one `KEY=value` line because WebUI bridges such as
`ksu.exec()` return only the last output line.

## How it works

![Root Disable Enable Switch WebUI](Screenshot_20261129-154329_APatch.png)

### Disable root

**Disable Root** checks the `ANDROID!` magic, detects the active slot, writes the
ORS, then flashes `boot.img` to `boot_<slot>`. After the reboot, APatch/Magisk
signals are gone.

<details>
<summary>ORS written by Disable Root</summary>

```sh
cmd F=$(ls /sdcard/Download/rdes/apatch*.img /data/media/0/Download/rdes/apatch*.img 2>/dev/null | head -1); [ -n "$F" ] || F=/data/adb/rdes/images/boot-on.img; S=$(getprop ro.boot.slot_suffix 2>/dev/null); [ -n "$S" ] || S=$(grep -o "androidboot.slot_suffix=[^ ]*" /proc/cmdline | head -1 | cut -d= -f2); B=/dev/block/by-name/boot$S; [ -e "$B" ] || B=/dev/block/by-name/boot; dd if="$F" of="$B" bs=4M 2>/dev/null && sync
reboot
```

</details>

OrangeFox's ORS `cmd` executes the line directly in its shell. This avoids the
ZIP installer and signature checks, so the restore does not depend on
`root-on.zip`. The ZIP is still shipped for manual installation.

### Re-enable root

Boot OrangeFox (key combo or `adb reboot recovery`). OrangeFox runs the ORS
automatically, flashes `apatch*.img` back to the active boot slot, and reboots
into the patched system. No manual flashing is required.

> The ORS is consumed on **every** recovery start. Booting OrangeFox for any
> other reason while root is off will bring root back. That is the intended trigger.

## Build from source

```sh
sh build.sh
```

This produces:

- `rdes.zip` — module ZIP containing:
  - `module.prop`, `customize.sh`, `action.sh`
  - `tools/webui.sh`
  - `webroot/index.html`
  - `README.md`
  - `assets/root-on.zip` (the auto-restore ZIP, as in previous builds)
- `root-on.zip` — standalone OrangeFox recovery ZIP

`Prepare folder` copies `assets/root-on.zip` to `/sdcard/Download/rdes/root-on.zip`.

## Safety and notes

- The `ANDROID!` magic is checked before every flash.
- The slot comes from `ro.boot.slot_suffix` or `androidboot.slot_suffix` in `/proc/cmdline`.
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
