# Root Disable Enable Switch

Root off for daily use — root back on by booting OrangeFox. On unencrypted
devices the restore is fully automatic; on FBE/PIN-protected devices it takes
one tap in OrangeFox (`root-on.zip`). No manual "Flash image to boot" step is
needed. Everything ships in one module ZIP: the `rdes` module, an English WebUI,
and the restore assets.

- **Module id:** `rdes`
- **Module name:** `Root Disable Enable Switch`
- **Works on:** any A/B Android device with a root manager and OrangeFox - including OnePlus 8T / KB2003 (verified there: Android 17, APatch, active slot `_b`)

## Features

- `boot.img` is the **stock / root-off** image.
- `apatch*.img` is the **patched / root-on** image.
- User-supplied images always take priority over the built-in defaults.
- One-tap **Disable Root** / **Enable Root** in the WebUI.
- OrangeFox restores root via `openrecoveryscript` (ORS) on unencrypted devices;
  on FBE/PIN devices one tap installs `root-on.zip` after unlocking recovery.
- WebUI status reports slot, boot state, image paths, magic checks, ZIP, ORS and
  encryption state, and its layout adapts to narrow WebView widths.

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
| **Refresh status** | Shows slot, boot state, images, magic checks, ZIP, ORS and encryption state |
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
cmd sh /cache/recovery/rdes-restore.sh
reboot
```

</details>

OrangeFox limits an ORS line to 512 bytes, so the logic lives in
`/cache/recovery/rdes-restore.sh` with the boot block baked in from Android
(`ro.boot.slot_suffix` is not available in recovery). The restore writes
`/cache/recovery/rdes-restore.log` so a failure can be diagnosed. `root-on.zip`
is still shipped as the one-tap fallback.

### Re-enable root

Boot OrangeFox (key combo or `adb reboot recovery`).

- **Unencrypted device:** OrangeFox runs the ORS automatically, flashes
  `apatch*.img` back to the active boot slot and reboots into the patched system.
- **Encrypted device (FBE + PIN):** OrangeFox checks the ORS *before* it asks for
  the PIN, so the automatic restore is skipped. Unlock once in recovery, then tap
  **Install → `/sdcard/Download/rdes/root-on.zip` → Reboot System**. The ZIP
  flashes `apatch*.img` itself; no image selection is needed.

> The ORS is consumed on **every** recovery start. On unencrypted devices,
> booting OrangeFox for any other reason while root is off will bring root back.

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
- The slot comes from `ro.boot.slot_suffix` or `androidboot.slot_suffix` in `/proc/cmdline`
  and is baked into the recovery restore script.
- `/cache` is a symlink to `/data/cache` on many A/B devices. OrangeFox only runs
  the ORS before decryption when the device is not encrypted; the WebUI shows
  `Encrypted: yes` so this case is visible.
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
