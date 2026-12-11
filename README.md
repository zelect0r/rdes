# Root Disable Enable Switch
![](https://raw.githubusercontent.com/zelect0r/zamr-app/main/assets/zelect0r-banner.png)

Root off for daily use, root back on by booting OrangeFox. A small one-time
hook in the OrangeFox ramdisk makes the restore automatic even on FBE/PIN
protected devices, the ORS and `root-on.zip` remain as fallbacks. Everything
ships in one module ZIP: the `rdes` module, a multilingual WebUI and the restore
assets.

<details>
<summary>Changelog: all versions since v1.0.0</summary>

### v2.7.1: mirrors probe-refresh fix

Fixes a regression in the mirror probe refresh: after refreshing the mirror probe
(the refresh button), `mirrors_action` read from its temporary file after it had
already been atomically moved into the cache, so the mirror list came back empty
(`{"count":0,"list":[]}`). The list is now read from the cache after the move,
and probe refreshes again return the official mirror plus any reachable mirrors.

### v2.7.0: audit fixes across locking, downloads, payload, updater and UI

Hardened lock ownership (inode-verified takeover, ownership-checked release, boot-age reclaim), a shared partition-write lock, atomic fetch/payload/download states, sync refetch end states, setsid guards, the sysupd cancel/done race fix with cross-updater busy checks, flash verification for disable/enable, recovery candidate and preflash alignment, and UI hardening (guarded storage, new localized strings, MiB/ETA fixes, bounded polling). See the Audit fixes sections below for details.

### Audit fixes: shared flash lock, atomic states and verified writes

- Partition writes (recovery reflash, flash-both, sysupd recovery/boot) are now serialized by a shared flash lock, so two write actions can never run concurrently.
- Locks: `lock_acquire` verifies the directory inode both before and after writing the PID (a steal between mkdir and the PID write can no longer hand one lock to two owners, and the error path only ever removes its own stale copy); `lock_release` refuses to delete a lock whose PID is not its own (or already dead).
- Restore: a failed ORS write also removes a stale ORS file, so an old openrecoveryscript can no longer trigger a restore on the next recovery boot.
- OTA/LOS fetch: the cache shortcut now verifies a non-empty catalog and publishes its `done` state atomically; fetch start publishes the running state before spawning (with setsid guarded); the sync refetch paths in list/download/verify publish an end state too, so the WebUI poll can never mistake a finished refetch for a stale running state.
- Download workers (OTA/LOS/GApps/rdes) now release their lock when the final state is published - a lock directory can no longer linger with a dead PID and block the next download until the stale reclaim.
- rdes updater: the download/verify actions no longer read a spawn heredoc (shell-injection hardening), and size parsing uses a strict greater-than-zero check.
- Payload dump: the parent publishes its running state atomically and only hands over to the worker PID while still running; the worker writes every status atomically, survives a slow spawn without clobbering another worker's status, and checks file existence/size before reporting success.
- System Updater: the start actions cross-check the other updater's live state (crDroid vs LineageOS) to prevent two parallel `update_engine` runs on the same inactive slot; cancel no longer overwrites an already-finished apply (`cancelled-after-done` logs and keeps the success state with the correct target slot).
- Flash stats: the "flash on both slots" action is counted in the per-slot statistics.
- Timeline: an invalid filter now returns `ERROR=BAD_FILTER` instead of an empty line; snapshots are written with a monotonic suffix so two captures in one second cannot collide.
- ZAMR: install checks for `setsid` before spawning; info output is a proper JSON envelope (no unescaped quotes).
- Disable/Enable: the boot partition write is verified with a read-back SHA (like the updater/recovery paths) before the toggle reports success.
- Backup inventory: the boot-identification cache is written atomically with dedup and the lookup is bounded to one line, so a parallel inventory can never tear the single-line output.
- Recovery: the candidate check requires a valid Android image before any name-based accept; `preflash` aligns with flash-both by accepting slot backups.
- GApps: an empty/` version list is now an explicit error instead of a silent empty panel.
- UI: storage access is guarded everywhere (private mode/limit) via `lsGet/lsSet/lsDel`; new localized strings for the timeline confirmation, filter placeholder/all and PIF label; ETA uses MiB consistently and no longer shows "2m 1s" for exactly two minutes; OTA/LOS progress tolerates up to three idle polls before failing; `showToast` with 0 ms stays until dismissed; the `run()` error regex no longer matches "usage:" in the middle of a value; ZAMR progress polling is bounded (600 polls) with a clean stop.

### Audit fixes: lock ownership, recovery gating and updater polish

- Locks: takeover claim is verified via the directory inode (a contender can no longer steal a freshly recreated live lock); a stat failure on the lock directory counts as unknown age and is never reclaimed; a dead redundant uptime cut was removed.
- Restore script refresh: when only the restore script is rewritten, a failed ORS write no longer disarms an already-pending restore (the pending marker stays).
- Recovery candidates: stock recovery content is refused for renamed files (only the exact slot backups `recovery_a.img`/`recovery_b.img` stay flashable by name); slot backups are now identified as stock/lineageos(stock) instead of boot.
- ZAMR install: a single-instance lock prevents a double-start race.
- System Updater start: manual lock release removed (EXIT trap only), so a foreign fresh lock can never be deleted.
- Payload dump: a percent fallback guards divide-by-zero on huge selections; an empty selection publishes a done/skipped state instead of silently idling; fetch worker end states are written atomically (tmp+mv).
- rdes updater: zero-size entries are rejected.
- sysupd worker: a dead exit-code variable was removed; bootctl parsing now accepts a trailing "(current)" suffix.
- Backup inventory: boot kind signatures use fixed strings (no regex over whole images).
- UI: the space warning shows both MiB values (free and needed); hook update failures/interruptions are localized; LineageOS boot reflash shows the pre-flash preview like crDroid; the ZAMR progress timer is stopped after five failed polls.

### v2.6.0: recovery detection fixes, updater reliability and faster scans

- Lock reclaim now also detects locks from a previous boot (boot age check), so
  a PID reused by an unrelated process after a reboot can never hold a lock
  forever; `lock_release` also cleans up the staged stale copies.
- Slot and boot-device caches are keyed by the kernel boot id, so a value from
  a previous boot can never serve a stale slot suffix after a slot switch.
- Disable Root: the pending-restore marker is removed when the ORS fallback
  write fails, so a failed disable never leaves an armed restore behind.
- Keybox: `<Keybox>` root XML is now accepted by `keybox_valid`, matching the
  import path (doctor no longer reports `KB_XML_OK=no` for valid keyboxes).
- LineageOS: list/download/verify refuse to run while a LOS fetch worker is
  active (same guard as OTA/GApps), and the fetch start publishes the worker
  PID immediately - the double-start window and torn cache are closed.
- Payload dump: the start state now carries the worker PID instead of the
  short-lived action PID, so a long first partition cannot flip the status to
  `INTERRUPTED`.
- System Updater: removed a dead no-op line in the final result rule (success
  still requires an OK engine status).
- UI: cancel buttons are also hidden when polling fails five times in a row
  (OTA/LOS/GApps/rdes); hook-update renders the decoded worker log instead of
  raw base64; downloads are no longer blocked when the free-space probe failed
  (unknown space now passes the check).
- Recovery: renamed images are accepted by content, but only OrangeFox/TWRP
  signatures pass - a boot image can never be flashable as a recovery; a
  patched boot signature (KernelPatch/Magisk/KernelSU) wins over any recovery
  marker, so a boot image containing `twrp`/`orangefox` strings is identified
  as Boot, never TWRP/OrangeFox; valid Android images without a recovery
  signature are classified as Boot; the whole-image `recovery` string search
  was removed. The signature scan now uses fixed strings instead of regex:
  regex grep over a 100 MiB image took ~17 s per file on device and hung the
  WebUI, fixed strings take ~0.3 s.
- System Updater: the worker re-reads the client log after it exits, so a late
  `UPDATED_NEED_REBOOT` line is not missed (a false failed/kSuccess state was
  reported when the poll loop just missed the final line); the boot flash used
  a global device variable that `boot_is_patched()` inside the diff capture
  rewrote to the active slot - the flash now targets the OTA slot, so root
  survives the reboot into the slot that received the update.

### Audit fixes: lock reclaim, keybox import and update parsing

- Lock reclaim is hardened: a live lock is never touched, a fresh lock with no
  PID yet is left alone for 30 seconds, and the stale takeover now only ever
  removes the contender's own staged copy - two processes can never hold one
  lock, and an owner's lock can never be deleted by another process.
- The active slot suffix is normalized (`a`/`b` -> `_a`/`_b`) inside `slot()`,
  so the boot partition path is always correct even when the property reports an
  unsuffixed slot.
- Mirror pick: index 0 now correctly selects the first mirror (official) in
  `ota_mirror_pick`, matching the cached variant.
- Keybox: `AndroidKeybox` XML (older Google attestation format) is accepted by
  the keybox detection and import validation; a failed keybox state write now
  rolls back the Secure key like the target/patch failure path, so no import is
  reported as OK without a usable undo state.
- System Updater: `bootctl get-current-slot` output is parsed for both the AOSP
  `Current slot: 0` form and a plain `0`/`a`/`b` token; the fetch start actions
  (OTA and GApps) publish the worker PID in the state file immediately after
  spawn, closing the double-start window; `ota_fail_status` honors the active
  provider's cancellation marker instead of only the OTA one; LOS downloads
  reject zero-size entries like OTA/GApps; the rdes updater download uses its
  own cancellation marker so an earlier OTA cancel cannot cancel it.
- UI: `run()` strips the `ERROR=` prefix before localizing, so error codes like
  `BOOTDEV_FAILED` are translated; hook-update reports a failed result as an
  error instead of success; a cancelled LineageOS download clears the progress
  bar; the ZAMR install reset also clears the stale ETA sample.

### v2.5.0: audit fixes, concurrent download refinements and edge-to-edge layout

- Lock take-over is atomic: a stale lock is claimed via a single rename, so two
  processes can never both win a dead lock (disable/enable/sysupd/hook actions
  after a crash).
- System Updater: AOSP `bootctl` output (`Current slot: 0`) is parsed
  correctly, so `kUpdatedButNotActive` is actually activated; the double-start
  window is closed by publishing the worker PID right after spawn; cancel now
  uses a marker the worker honors, so `cancelled` is never overwritten; success
  only counts when update_engine reported an OK status; payload and props
  offsets must fit inside the ZIP.
- GApps: list/download/verify and the mirror lookup refuse to run while a fetch
  worker is active; downloads reject zero-size catalog entries.
- OTA/LOS/GApps cancel now works during the start window, and each provider uses
  its own cancellation marker.
- Keybox: JSON PIF values (`custom.pif.json`) are recognized by status and
  doctor; a value that merely starts with `<` must still contain a real keybox
  tag; an import rolls back the Secure key when target/patch application fails.
- Payload extraction runs under the payload lock so parallel list/dump calls
  cannot corrupt the shared cache; the mirror-pick helper now returns the
  selected URL correctly; the flash stats row keeps the full timestamp (date
  and time); the rdes updater verify sanitizes the tag before building the
  file name; ZAMR version lookups no longer share one cache key for every
  non-numeric input.
- UI: German `ERROR:` lines are recognized as failures in `run()`; hook-update
  failures show the status detail instead of raw base64; sysupd/losupd polling
  stops cleanly after 600 tries and hides the cancel button; download ETA state
  is tracked per provider (OTA, LOS, GApps, rdes, ZAMR, sysupd, flash) so
  parallel activity cannot corrupt the estimates; ZAMR install polls report a
  bridge failure after five failed attempts instead of spinning silently.
- Layout: the accent frames of the status card and sections sit flush with the
  screen edges (body side padding removed), so the UI uses the full width.

### v2.4.3: ZAMR module management, per-dropdown filters and backend fixes

- ZAMR module management: disable/enable/remove buttons for installed modules, a
  dedicated disabled-modules dropdown with a counter, a reboot button that
  appears only after enabling a module, and timestamped entries for every module
  action in the action log.
- Per-dropdown filters in the ZAMR section: the repository, installed modules,
  disabled modules and updates each have their own filter field; filtering no
  longer triggers backend calls on every keystroke.
- The OTA fetch progress bar is shown optimistically and a list-from-cache hint
  replaces the silent cached-list return.
- The About banner is aligned flush to the section frame.
- Module lookups tolerate normalized IDs without dashes (fixes BAD_ENTRY:
  musicmorphe).
- Backend fixes: update-check inversion, mirror TTL typo, double-base64 in zamr
  versions, payload-dump lock handoff, stale-lock reclaim, OTA cancel vs worker
  race, unique temp files for parallel repository lookups, quoted keys in
  zamr-info output, enable verification checks the block device, cache
  invalidation on clean/update, curl max-time and zero-size download guard.
- Korean dictionary retranslated; custom recovery images allowed on reflash;
  bounded hook-update polling; fail-fast payload dump polling.

- Parallel OTA fetch: GitHub branch JSONs and SourceForge listings are fetched
  per branch, with a 30 minute SF listing cache; the button click forces a
  real worker refresh instead of serving the cache shortcut.
- Animated mirror-search progress bar; instruction sections extended with the
  new features and timing hints ("this may take a while").
- NikGapps metadata via GitHub raw (index and release manifests) instead of
  SourceForge HTML; ZIP download URLs remain on SourceForge.
- Double-start protection: spawn/download locks for OTA/LOS/GApps/rdes, unique
  temp files, newline-injection guard in the system-updater job, sanitized
  rdes tag filename, one-line hook result, keybox restore always answers when
  no handoff exists.
- UI fixes: lazy init for restored open sections, poll-failure counters in all
  downloaders, sysupd/losupd double-start guards, GApps fetch invalidation on
  selection change, mirror probing no longer touches active progress lines,
  regex anchors in payloadMsg/run, closest fallback, i18n does not overwrite
  progress elements, dead code removed, busy controls extended.
- Icon/layout unification: checkmark icons restored on functional buttons,
  success pills without background blocks, dynamic section spacing (18/24px),
  refined symmetry and language order.

#### audit fixes

- Lock take-over is atomic: a stale lock is claimed via a single rename, so
  two processes can never both win a dead lock (disable/enable/sysupd/hook
  actions after a crash).
- System Updater: AOSP `bootctl` output (`Current slot: 0`) is parsed
  correctly, so `kUpdatedButNotActive` is actually activated; the double-start
  window is closed by publishing the worker PID right after spawn; cancel now
  uses a marker the worker honors, so `cancelled` is never overwritten;
  success only counts when update_engine reported an OK status; payload and
  props offsets must fit inside the ZIP.
- GApps: list/download/verify and the mirror lookup refuse to run while a
  fetch worker is active; downloads reject zero-size catalog entries.
- OTA/LOS/GApps cancel now works during the start window, and each provider
  uses its own cancellation marker.
- Keybox: JSON PIF values (`custom.pif.json`) are recognized by status and
  doctor; a value that merely starts with `<` must still contain a real
  keybox tag; a failed import rolls back the Secure key and state.
- Payload dumper: list and dump hold the lock while extracting, so concurrent
  calls cannot tear the shared payload cache.
- Mirror selection helper returns the correct status; flash stats keep the
  full timestamp; rdes updater verify sanitizes the tag; zamr versions cache
  only numeric keys.
- UI: `run()` treats backend `ERROR: ...` lines as failures, so failed root
  toggles and flashes show red, not green; hook-update failures show the
  status detail instead of a raw base64 log blob; sysupd/losupd polling
  exhaustion clears the running flag and hides Cancel; ETA state is
  per-provider (OTA/LOS/GApps/rdes/zamr/sysupd), so parallel downloads no
  longer corrupt each other's speed estimates; ZAMR install polling surfaces
  bridge errors after five consecutive failures instead of spinning silently.

### v2.4.2: UI polish, filters and fetch progress

- Section cards: rounded panels with layered shadows and a primary accent left
  border while open; the About banner is softened with a subtle gloss.
- Status values render as colored pills (green pass with ✓, red fail with ✕,
  orange warn with !); messages and toasts use the same pill language, driven
  by theme variables instead of hard-coded colors.
- Progress bars animate smoothly (soft width easing plus a gentle light sweep);
  end states stay green on success and red on failure.
- The crDroid and LineageOS OTA catalog fetch now shows a live progress bar in
  the upper fetch line until the list is loaded - no duplicate bars.
- Open/closed sections and selections survive a WebUI reload (localStorage).
- Live filters: type in the ZAMR section to filter the repository, installed
  modules and updates; the Backup Manager inventory filter matches paths,
  kinds and kernel/root info.
- The Restore hook status row is neutral ("no") unless a restore is staged,
  so it no longer shows a misleading red error in normal use.

### v2.4.1: refactor, performance, live payload progress and unified UI

- WebUI split into 13 modular scripts (i18n dictionary, core, status, shell,
  actions, sysupd, losupd, downloads, gapps, updater, info, zamr, main)
  with the same behavior; the CI checks cover every module.
- Backend dispatch rewritten: every action is now a named function
  (action_<name>), the case only routes to it.
- Faster startup: OTA, LineageOS and GApps catalogs load lazily when their
  section is opened instead of on page load.
- Read-only lookups (slot, boot device, boot/off images, keybox sources) are
  cached in $ROOT/.cache with short TTLs, so repeated refreshes are cheaper.
- Hardening: single-instance locks for disable/enable and other critical
  actions with stale-lock reclaim; JSON output strips control characters;
  glob expansion disabled around payload/gapps/branch parsing; cache dir is
  created mode 0700.
- Payload Dumper runs as an async worker with a shared progress bar (percent,
  ETA, MiB/s) matching every other download surface; progress is linear per
  partition plus a verifying phase before the result list is shown.
- payload_dump is rebuilt for arm64 with the NDK (-Os, stripped, 445 KB) and
  emits intermediate progress (IMAGE_SIZE/PCT) consumed by the worker.
- OTA catalog fetch caches fresh results for 3 hours and probes SourceForge
  file sizes in parallel waves; installed-module version checks run in
  parallel (up to 4 at once) with a busy indicator and honest checked counts.
- The LineageOS updater panel matches crDroid, including pre-flash check
  buttons and the correct losupd-meta binding.
- All progress bars share one component; end states are green on success and
  red on failure across every section.
- The global busy pill was removed again: actions still disable the controls
  while running, but no persistent overlay stays visible.
- Additional speedups: single-awk JSON generation for backend lists, cached
  status keys, a sed fast path for LineageOS device lists, and micro-caches
  for source lists.
- New CI steps: POSIX bashism checker and cache/lock unit self-tests.

### v2.4.0: ZAMR module repository

- New **zelect0r's Android Module Repositorys** section: load the module index
  from ZAMR, pick a module and install or update it directly from the WebUI.
- The version dropdown lists all GitHub releases of a module (draft,
  prerelease and debug builds are hidden), including the zip file name;
  installed modules are detected and updates are offered in their own list
  with an Install Update button.
- Installation runs through the active root solution, downloads the zip,
  verifies `module.prop` and shows every step live in a log window; a reboot
  button appears on success. **Note: the module install flow was tested with
  APatch only; Magisk and KernelSU support is implemented via their official
  CLIs but not yet verified on real devices.**
- The repository banner is shown at the top of every section; opening a second
  section now closes the previously opened one by default and scrolls it to
  the top edge.

### v2.3.1: fixes and UI polish

- Fixed GApps downloads always failing with `BAD_MIRROR`: the mirror index was
  read after the variant row parsing, so the packages list was used instead of
  the selected mirror.
- The Pre-Flash Check buttons in Disable/Enable Root are now labelled Stock and
  Root-On; successful checks show "OK - ..." with what passed.
- Download progress bars moved directly under their Download/Verify/Cancel
  buttons; verify results appear right at the action row.
- Status results (messages, notes, finished bars) auto-hide after 10 seconds;
  valid results show green, failures red.
- Raw Helper log viewer: new Clear button; empty logs show "No Logs Found"
  instead of an OTA error.
- Backup Manager: new Clear Backups button, sizes shown as MB/KB, recovery
  backups identify their type (orangefox/twrp/stock) and boot backups show the
  kernel name/version plus root kind (apatch/magisk/kernelsu/stock).

### v2.3.0: About rdes section

- New **About rdes** section at the end of the Instructions with a graffiti
  banner image, links to the rdes releases, MMRL (note: use MMRL v34016, other
  versions are currently broken) and the **ZAMR** module repository with both
  add methods (manual URL and via the MMRL menu), plus a short explanation,
  thanks for using the module and the copyright line.
- The module ZIPs (`rdes.zip`, `root-on.zip`) are no longer committed to the
  repository; the CI workflow builds and verifies them on every push.
- Screenshots: the WebUI photo is now part of the screenshots gallery in both
  READMEs.

### v2.2.1: rdes updater fix

- The rdes Updater now sorts releases newest-first and uses a 5 minute cache,
  so newly published releases appear immediately at the top.

### v2.2: recovery both slots, rdes updater and auto update checker

- New **Recovery** section with two nested modes: **Flash On Active Slot**
  (moved) and **Flash On Both Slots** (writes one selected custom recovery
  image to both partitions, with validation, first backups and SHA-256
  read-back; slot-named backups are refused). Both modes have a Pre-Flash
  Check.
- New **rdes Updater** section: loads the GitHub releases of the module and
  downloads the selected `rdes-vX.Y.Z.zip` with the verified range engine
  (percent + ETA) into the working folder; Verify rechecks size and the
  `.sha256` sidecar. Downloads never flash or reboot.
- **Auto update checker**: checks every 4 hours (6x per day) while the WebUI
  is open for a newer rdes release and notifies with a toast and a persistent
  banner (once per version, silent network failures).
- Fetch progress bars with percent, phase and ETA for the crDroid, LineageOS
  and GApps catalogs; SourceForge scans may take longer.
- The global Pre-Flash Check in Check And Prepare verifies both root images
  against the active boot slot, and Check Update shows its result directly at
  the button (both previously only wrote to the bottom message area).
- Update OrangeFox Hook shows its percentage as a progress bar.
- Instructions extended (rdes Updater, Check Update, pre-flash explanations,
  temporary payload note) in all 23 languages; README rewritten for the new
  features (386 i18n keys, 39 WebUI sections).

- **MMRL:** Please use [MMRL v34016](https://github.com/MMRLApp/MMRL/releases/tag/v34016) with [ZAMR](https://github.com/zelect0r/zamr) (MMRL base URL: https://zelect0r.github.io/zamr/). Other MMRL versions are currently broken.

### v2.1.3: quality-of-life improvements

- Fetch progress is now also shown under the release selection of the crDroid,
  LineageOS and GApps catalogs.
- The Event Timeline gains a type filter and a clear button; System Diff
  snapshots can be pruned and are taken automatically before every flash;
  pre-flash checks are recorded in the timeline.
- **Check Update** compares the installed module version with the latest GitHub
  release directly below the button.

### v2.1.2: theming and catalog reliability

- Dialogs, dropdowns and inputs follow the theme (Light/Dark/AMOLED) and
  the selected accent; AMOLED dialogs and selects are black, all texts
  stay contrast-safe across colors.
- Added `theme-color` and `color-scheme` meta tags so supporting hosts
  tint the system status bar and native popups correctly.
- Restored the complete, sequential crDroid catalog fetch with robust
  timeouts so no releases are missed.

### v2.1.1: recovery section rename and docs polish

- Renamed the recovery section to **Recovery - Flash On Active Slot** in the
  WebUI, all 23 languages and the documentation.

### v2.1.0: diagnostics, mirrors and speed

- Added an **Event Timeline** section to the WebUI: important root toggles,
  restores, keybox handoffs, recovery reflashes, OTA applies, hook updates and
  System Diff snapshots/changes are recorded with a timestamp in
  `/data/adb/rdes/timeline.log` and rendered newest first (the last 50
  events) with a refresh button.
- Added a **Boot Health Monitor** row to Safety Check: every check run
  records slot, boot state and boot-image SHA-256; deviations (pending disable
  while root is still on, root lost without a registered disable, boot image
  changed externally) are shown in Safety Check and written once to the event
  timeline.
- Added the **Pre-Flash Check** everywhere: next to every image selection
  (Disable/Enable Root stock and root-on images, active recovery, post-OTA
  recovery and boot), in both System Updaters for the selected OTA ZIP
  (magic, payload, slot and SPL comparison), and as a global check button at
  the top of the WebUI. The result is shown in green (OK / downgrade) or red
  (refusal / error); the check is read-only and never flashes.
- The System Updater confirmation dialog shows the SPL comparison (ZIP vs.
  installed) before flashing.
- Added a **System Diff** section: captures hash snapshots of the boot and
  recovery partitions and shows what changed since the latest snapshot
  (slot, boot state/SHA, recovery SHA). Changes are logged once to the event
  timeline.
- Added a **Backup Manager** section: read-only inventory of all backup
  artifacts (recovery backups, default images, root-on.zip copies, staged
  restore, keybox state) with sizes and dates, deduplicated across the two
  visible folder paths.
- Added a **mirror selector** to the crDroid, LineageOS and GApps downloaders:
  for each selected file the available mirrors are detected automatically at
  selection time (LineageOS via the official mirror list, crDroid via the
  live SourceForge mirror list with availability probes), cached for 5
  minutes, and offered in a dropdown with a default "Official" choice. Only
  mirrors that currently serve the exact file are offered. Size and SHA-256
  are still verified against the official catalog.
- The mirror probes run in small waves and the download start uses the cached
  list, so confirmation-to-start is immediate.
- Sped up the crDroid catalog fetch: branch JSON downloads and SourceForge
  listing/size probes now run in parallel, so loading the build list takes a
  few seconds instead of minutes.
- The first status window opens instantly: the last known status is rendered
  from local storage while the fresh status loads in the background, and the
  expensive boot-state scan is cached for 15 seconds (invalidated on every
  boot flash).
- The WebUI header shows the module version and build date
  (`rdes-v2.7.1 - Build 20261208`).
- Extended the **Instructions** section with blocks for the Event Timeline,
  System Diff, Backup Manager, Mirror and Pre-Flash Check, translated in all
  23 languages.
- Fixed a device-shell incompatibility (`${var%%|*}` expansions) that broke
  mirror probing on some Android shells, and moved module backups outside
  `/data/adb/modules/` so the manager shows only one module entry.

### v2.0.0: System Updater, multilingual UI and module overhaul

- Added the **System Updater - crDroid** section: applies a downloaded crDroid
  A/B OTA ZIP to the inactive slot through `update_engine` with percent
  progress, phase names (download, verify, finalize), ETA and throughput, then
  offers recovery and patched boot image selects for the new slot before the
  reboot. The ROM is checked against the installed security patch level; an
  older build is only flashed as a downgrade when the SPL matches.
- Added the **System Updater - LineageOS** section: the same engine with its
  own state and sources, shown only when a real LineageOS build is active.
- Recovery and boot writes are hardened: `blockdev --setrw` clears the
  read-only block-layer flag that update_engine leaves on the target slot,
  every write is verified by a SHA-256 read-back, and all actions are logged to
  `/data/adb/rdes/sysupd-actions.log` with a built-in log viewer and flash
  statistics in the WebUI.
- The recovery scan accepts custom images (`OrangeFox-R11.3-OPKONA-V33.img`,
  TWRP builds, any `recovery*.img`) and labels them with their detected kind.
- Added a time scheduler for the crDroid, LineageOS and GApps downloaders,
  battery/WLAN warnings before downloads and flashes, a storage-space display
  and automatic deletion of the extracted payload cache after a successful dump
  or flash.
- The WebUI gained 16 accent colors, smooth transitions, accent-tinted
  scrollbars, syntax-highlighted raw helper output, progress bars with percent,
  a compact view and per-action instructions in 23 languages (added Korean,
  Turkish, Swedish, Norwegian and Ukrainian).

### v1.8.3: reliability, performance and documentation

- Fixed stale download states that could leave crDroid, LineageOS or GApps
  polling forever after a worker crash or reboot.
- Sped up recovery identification with a size/mtime cache and single-pass
  signature detection, and reuse resolved slots and boot devices.
- Moved recovery backups after the two-tap confirmation, so the first tap no
  longer reads both recovery partitions.
- Deduplicated recovery sources that point to the same file through `/sdcard`
  and `/data/media/0`.
- Hardened OTA and GApps field parsing against pathname expansion and cached
  hash and manager bridge lookups.
- Corrected the Undo/Restore instructions in all 23 languages and added
  contextual help for **Update OrangeFox Hook** and **Delete Old Restore File**.
- Documented the automatic Play Store reset and refreshed the READMEs.

### v1.8.2: GApps downloader, recovery reflash and product name

- Added the **Download GApps** section (MindTheGapps and NikGapps with Android
  version, NikGapps release selection, included package list and SHA-256/size
  verification).
- Added the **Recovery - Flash On Active Slot** section to scan and reflash
  `recovery_a.img` / `recovery_b.img` onto the active slot while preserving
  existing backups.
- Updated the product name in module metadata, WebUI and docs to **Root Disable
  Enable Switch**.

### v1.8.1: descriptive product name

- The module manager and WebUI show **Root Enable Disable Switch** as the
  product name. Module IDs and file names remain `rdes`.

### v1.8.0: hook update progress

- Hook repair runs in the background so the WebUI stays responsive. Percentage
  progress covers image backup/read, unpacking, hook insertion, repacking,
  verification, writing and standalone restore-script rebuild.

### v1.7.18: background hook repair

- Hook updates can rebuild the pending restore script and patch available
  recovery slots while preserving original backups.

### v1.7.17: handle confirmation button directly

- The hook confirmation dialog reacts directly to the confirmation button.

### v1.7.16: start repair on form submit

- Starting the hook repair is triggered by submitting the form.

### v1.7.15: use form-driven hook confirmation

- The hook confirmation uses a proper form flow.

### v1.7.14: start hook repair directly

- The hook repair can be started directly from Safety Check.

### v1.7.13: handle Android dialog touch events

- The confirmation dialog handles Android touch events reliably.

### v1.7.12: close hook dialog and confirm success

- The hook dialog closes after finishing and confirms success.

### v1.7.11: show hook fix in Safety Check

- Safety Check shows when the active OrangeFox slot needs its hook updated and
  offers the repair button only when needed.

### v1.7.10: improve OrangeFox hook detection

- Improved detection of the OrangeFox restore hook in the recovery ramdisk.

### v1.7.9: detect stale slot restore scripts

- A pending restore script that still targets the previous slot is detected and
  flagged.

### v1.7.8: conditional OrangeFox hook updater

- The Update OrangeFox Hook button appears only when it is needed.

### v1.7.7: fix bundled ZIP consistency

- Fixed the consistency of the bundled `root-on.zip` artifact.

### v1.7.6: active slot detection in recovery

- The recovery restore script detects the active slot when OrangeFox starts, so
  ROM updates that switch slots no longer leave it tied to the previous slot.

### v1.7.5: polish Material 3 WebUI

- Visual polish of the Material 3 WebUI themes, dialogs and controls.

### v1.7.4: Material 3 WebUI themes

- New Material 3 design with Light/Dark/AMOLED themes, accent colors and tinted
  status bar.

### v1.7.3: range fallback, ZIP verify and CI checks

- Downloads fall back to a single stream when a mirror answers with 200 instead
  of range requests; downloaded ZIPs are verified by size and SHA-256; CI smoke
  checks added.

### v1.7.2: clearer OTA errors and documentation polish

- OTA size and hash failures are reported as separate error codes;
  documentation updated.

### v1.7.1: LineageOS JSON fix and WebUI colors

- Fixed LineageOS build-list parsing and gave the WebUI consistent colors.

### v1.7.0: OTA downloaders and payload dumper

- Added crDroid and LineageOS downloaders with thread control, size and SHA-256
  verification, and a Payload Dumper that extracts images from OTA payloads.

### v1.6.2: safety check, root guard, 18 languages

- Added the Safety Check pre-flight checklist and a root-state guard; the WebUI
  now ships in 18 languages.

### v1.6.1: bugfix release

- Bug fixes and small polish.

### v1.6.0: module overhaul

- Reworked module internals and WebUI architecture.

### v1.4.0: safety check, recovery backups and shared i18n helper

- Introduced the Safety Check, automatic recovery backups and a shared i18n
  helper.

### v1.3.0: multilingual WebUI

- 14-language WebUI with automatic system language detection, reboot button and
  compact dialogs.

### v1.2.1: image instructions polish

- Polished the boot image instructions and rebuilt the release ZIPs.

### v1.2.0: FBE-safe auto restore

- FBE-safe automatic root restore via the OrangeFox hook, renamed Undo button
  and responsive WebUI.

### v1.1.0: encrypted-device restore fix

- Fixed the restore path for encrypted devices and made the WebUI layout
  responsive.

### v1.0.0: initial release

- First public release of the module: WebUI with root toggle, OrangeFox restore
  assets, Ko-fi link and copyright.

</details>

> **MMRL:** Please use [MMRL v34016](https://github.com/MMRLApp/MMRL/releases/tag/v34016) with [ZAMR](https://github.com/zelect0r/zamr) (MMRL base URL: https://zelect0r.github.io/zamr/). Other MMRL versions are currently broken.

- **Module id:** `rdes`
- **Module name:** `Root Disable Enable Switch`
- **Works on:** any A/B Android device with a root manager and OrangeFox - including OnePlus 8T / KB2003 (verified there: Android 17, APatch, active slot `_b`)

## Features

### Root toggles and restore

- `boot.img` is the **stock / root-off** image; `apatch*.img` (or any other
  recognized patched image) is the **patched / root-on** image. User-supplied
  images always take priority over the built-in defaults.
- Two-tap **Disable Root** and confirmed **Undo Disable Root** in the WebUI.
- **Prepare folder** and **Disable Root** both back up `recovery_a.img` and
  `recovery_b.img` into `/sdcard/Download/rdes/` before anything is flashed.
  Existing backups are never overwritten.
- OrangeFox restores root automatically via a ramdisk hook (works with FBE + PIN).
  `openrecoveryscript` (ORS) and `root-on.zip` are kept as fallbacks.
- **Reboot** button next to Disable Root / Undo Disable Root, with confirmation.
- **Update root-on image** (while root is on): dumps the active boot partition
  to a timestamped `apatch-on-*.img` in `/sdcard/Download/rdes/`. Existing
  images are not overwritten, the newest dump takes priority for Undo. This
  replaces the manual `dd` command after an OTA or root-manager update.
- **Reset Play Store**: clears Play Store, Play Services and GSF data after
  confirmation. Both root toggles run this reset automatically after a
  successful disable or undo, so Play Store re-evaluates certification for the
  current boot state. The manual button remains available.

### Safety, diagnostics and preparational checks

- **Safety Check** is a read-only pre-flight checklist. It compares SHA-256
  hashes of the active `boot_<slot>` against the expected image and the staged
  `/data/unencrypted/rdes-on.img`, and checks slot, magic, hook, ORS and FBE
  before disabling root. It also shows SELinux state, keybox/target/PIF
  validity and crDroid detection; all read-only.
- **Boot Health Monitor** (Safety Check row): records slot, boot state and
  boot image SHA-256 on every check and warns about deviations (pending disable
  while root is on, root lost without a registered disable, boot image changed
  externally).
- **Pre-Flash Check**: a read-only check next to every flash action
  (Disable/Enable Root, active recovery and both-slot recovery, post-OTA
  recovery and boot, both System Updaters for the selected OTA ZIP) and as a
  global button in "Check And Prepare" that verifies both root images against
  the active boot slot. It verifies image magic, slot/target mapping and device
  existence; for OTA ZIPs it validates the payload and compares the security
  patch level with the installed ROM. The result is shown in green (OK /
  downgrade) or red (refusal / error). Every check is recorded in the event
  timeline. It never flashes.
- **Check Update**: compares the installed module version with the latest
  GitHub release and shows the result directly below the button. It is a pure
  information check and never downloads or installs anything.
- **Auto update checker**: while the WebUI is open, the module checks every
  4 hours (6x per day) and on load for a newer rdes release. If a newer
  version exists that has not been notified yet, a toast and a persistent
  banner below the message line appear. Network failures stay silent. Real
  system push notifications would require a companion app or boot service.
- **Event Timeline**: lists the most recent events (root toggles, restores,
  keybox handoffs, recovery reflashes, OTA applies, hook updates, diff
  snapshots and changes) with timestamps, newest first. It can be filtered by
  event type and cleared.
- **System Diff**: captures hash snapshots of the boot and recovery partitions
  and shows what changed since the latest snapshot (slot, boot state/SHA,
  recovery SHA). A **Prune** button keeps only the newest snapshots, and a
  snapshot is taken automatically before every flash.
- **Backup Manager**: read-only inventory of all backup artifacts with sizes,
  dates and deduplication across the two visible folder paths, including
  module backups from `/data/adb/rdes-backups/`.
- **Export state report**: writes status plus Safety Check output to
  `/sdcard/Download/rdes/rdes-report.txt` for comparison across boots.
- **Stale staged restore** after an external APatch, Magisk, kernel or boot
  change: the old `/data/unencrypted/rdes-on.img` no longer matches the current
  patched image. Safety Check shows it as a warning, not a fatal error, while
  no restore is pending. The next **Disable Root** stages the current image
  again. **Delete Old Restore File** appears under Safety &amp; Notes only for
  that warning; long-press shows an explanation in the current language.
- After an active A/B slot change, Safety Check inspects the active OrangeFox
  ramdisk. **Update OrangeFox Hook** appears directly in Safety Check only when
  the active recovery hook or a pending restore script is missing; it rewrites
  only the script when possible, otherwise patches the recovery slots, runs in
  the background, reports percent progress and preserves first backups.

### Downloaders (crDroid, LineageOS, GApps)

- Every downloader shows a live fetch progress bar with percent, phase and ETA
  while the catalog is loaded. Fetching SourceForge listings and sizes can take
  longer depending on the catalog.

- **crDroid OTA downloader**: lists all officially supported crDroid devices
  for the current Android branch, lets you pick any device, then any build from
  its official OTA JSON and a thread count from 1 to 16. The ZIP is downloaded
  in HTTP ranges into `/sdcard/Download/rdes/` and verified against its size and
  SHA-256. If a mirror ignores `Range` and answers `200` instead of `206`, the
  worker retries once as a single stream before reporting `BAD_RANGE`.
  SourceForge-only builds are included and marked `[SF]`. **Verify ZIP**
  rechecks an already downloaded file without downloading it again.
- **LineageOS OTA downloader**: uses the official LineageOS updater API,
  offers every device for the selected Android version and downloads the chosen
  nightly with the same 1-16 range engine. The SHA-256 from the API `id` is
  verified; **Verify ZIP** rechecks an existing file against it.
- **GApps downloader**: supports **MindTheGapps** and **NikGapps** for the
  detected device architecture, lets you pick an Android version, NikGapps
  release folder and variant, previews the included packages, and downloads
  with the 1-16 range engine. **Verify ZIP** checks SHA-256 when the provider
  publishes it, or verifies size and records the SHA-256 locally.
- **Mirror selector** (all three downloaders): a dropdown per selected file
  lists only mirrors that currently serve the exact file; the list is built
  automatically at selection time, cached for 5 minutes and can be refreshed
  manually. The download uses the chosen mirror and is still verified against
  the official size and SHA-256.
- **rdes Updater**: fetches the published `rdes` module releases from GitHub
  and downloads the selected `rdes-vX.Y.Z.zip` into the working folder with
  the same verified range engine (percent + ETA). Size is checked against the
  release metadata and a `.sha256` sidecar is written for local verification.
  The ZIP still has to be installed through the module manager; downloads
  never flash or reboot. The auto update checker (see Safety / diagnostics)
  points you here when a newer release exists.

### Module repository and flasher (ZAMR)

- The WebUI ships a **module repository** section ("zelect0r's Android Module
  Repositorys") that lists modules published in the
  [ZAMR](https://zelect0r.github.io/zamr/) repository with name, version,
  author and description.
- **Load Modules** fetches the catalog (cached for a few minutes). A versions
  dropdown loads all releases of the selected module from the GitHub release
  API, so an older build can be installed too.
- **Install module** downloads the selected ZIP into the working folder and
  installs it through the active root solution: `apd module install` on APatch,
  `magisk --install-module` on Magisk and `ksud module install` on KernelSU.
  The installation runs in the background with a live log window, percent state
  and a Reboot button after success. It never flashes partitions and never
  reboots by itself. (Verified on APatch; Magisk/KernelSU use their official
  CLIs but have not been tested on real hardware yet.)
- **Installed modules** lists the modules under `/data/adb/modules/` with their
  enabled state; an **Updates** sub-list highlights modules for which the
  repository offers a newer version, with a one-tap update install.

### System Updater (crDroid and LineageOS)

- **System Updater - crDroid**: applies a downloaded crDroid A/B OTA ZIP to
  the inactive slot through `update_engine` with percent progress, phase names,
  ETA and throughput. Before the confirmation the ZIP is checked against the
  security patch level of the installed ROM: only the installed SPL or a newer
  one may be flashed, an older build with the same SPL is flashed as a
  downgrade. The confirmation dialog shows the SPL comparison.
- **System Updater - LineageOS**: the same updater for LineageOS OTA ZIPs,
  with its own state, marker and logs.
- After a successful flash the post-flash row appears with a recovery select, a
  boot select, **Reflash Recovery (New Slot)**, **Reflash Root Boot Image (New
  Slot)** and **Reboot**. Both selects list only images for the slot that
  received the OTA; every write is verified by SHA-256 read-back and logged.
  The Reboot button stays hidden until the OTA was written successfully. The
  GApps survive because the OTA never touches `/data`.

### Recovery and payload

- **Recovery**: a top-level section with two nested modes.
  - **Recovery - Flash On Active Slot**: scans `/sdcard/Download/rdes/` for
    the slot backups and custom recovery builds, identifies each image
    (`OrangeFox`, `TWRP`, `StockRecovery`), verifies the `ANDROID!` magic,
    preserves the first-copy backups and flashes to the active recovery slot
    without rebooting. The written range is read back and compared by SHA-256.
  - **Recovery - Flash On Both Slots**: writes one selected custom recovery
    image to both recovery partitions (`recovery_a` and `recovery_b`) with the
    same validation, backup and SHA-256 read-back guarantees. Slot-named
    backups (`recovery_a.img` / `recovery_b.img`) are refused here.
  - Both modes have a **Pre-Flash Check** that verifies the selected image
    against the target partition(s) (magic, device existence, pending restore)
    before any write.
- **Payload Dumper - Extract Images**: scans Downloads for OTA ZIPs or
  `payload.bin`, lists partitions and extracts selected images directly from a
  ZIP, checked against the manifest SHA-256. Supports raw, XZ and bzip2; never
  flashes or reboots. During a dump or flash the payload is extracted
  temporarily into the working folder (`payload-dump.bin`) and removed again
  afterwards.

### Keybox handoff (crDroid only)

- **Keybox → crDroid** imports the current `keybox.xml` into crDroid's
  `Settings.Secure` while root is still active, with backup of the previous
  value, the XML file, TrickyStore target/patch and PIF config. **Undo
  Disable Root** returns the XML and removes the crDroid values. The handoff is
  intended **exclusively for official crDroid builds** and is hidden on other
  ROMs.

### WebUI

- Status reports slot, boot state, images, magic checks, ZIP, ORS, encryption,
  hook and pending state; the header shows the module version and build date
  (`rdes-v2.7.1 - Build 20261208`).
- Language button (top right) with 23 languages, system-language default,
  manual choice and Arabic RTL. Mode button (Dark, Light, AMOLED) and accent
  button (16 Material-3-derived colors) with local persistence.
- The layout adapts to narrow and 1080p WebView widths; confirmation uses an
  in-page dialog with compact buttons.
- Every action row shows its result directly below the buttons: download
  progress bars sit under Download/Verify/Cancel, verify results appear at the
  action row, and all status results (messages, notes, finished progress bars)
  are colored (green = OK, red = error) and auto-hide after 10 seconds.
- Raw Helper Output has a log viewer with an Actions / System Updater log
  selector and a Clear button; empty logs show "No Logs Found".
- Backup Manager lists backup artifacts with human-readable sizes (MB/KB),
  identifies recovery backups (OrangeFox/TWRP/Stock/LineageOS-stock) and shows
  kernel name/version plus root kind (APatch/Magisk/KernelSU/Stock) for boot
  images; a Clear Backups button removes the listed artifacts after
  confirmation (protected: packaged asset and staged restore while pending).
- Downloads and fetches show progress bars with percent, phase and ETA; the
  auto-update banner sits below the message line (see Safety / diagnostics).

## Requirements

- A rooted device with an A/B boot layout (active slot detected automatically).
- APatch, KernelSU, Magisk or MMRL with a root WebUI bridge.
- OrangeFox recovery. For automatic restore on an encrypted device, apply the
  one-time ramdisk hook with [`tools/patch-orangefox.sh`](tools/patch-orangefox.sh)
  (reapply after every OrangeFox update). For the OnePlus 8T use
  [OrangeFox R11.3 V33](https://github.com/Wishmasterflo/device_oneplus_opkona/releases/tag/R11.3_V33)
  (`OrangeFox-R11.3-OPKONA-V33.img`).
- Two boot images in the download folder:
  - `boot.img` - stock image from your ROM build (root off)
  - `apatch*.img` - APatch-patched image (root on)
  - Patched images do **not** need to be renamed: `apatch*.img`,
    `magisk_patched*.img`, `magisk*.img`, `kernelsu*.img`, `ksu*.img`,
    `rooted*.img`, `boot-patched*.img`, `boot_patched*.img` and `patched*.img`
    are all detected, in that order. A timestamped `apatch-on-*.img` created by
    **Update root-on image** takes priority over them. `boot.img` stays reserved
    for the stock image.
  - If you do not already have copies:
    - **Stock:** extract `boot.img` from the `payload.bin` of your ROM/firmware
      with the WebUI **Payload Dumper - Extract Images** (directly from the OTA ZIP), or with
      `payload-dumper-go` / another payload dumper.
    - **Patched:** while root is still on, dump the active boot partition, e.g.
      `dd if=/dev/block/by-name/boot_b of=/sdcard/Download/rdes/apatch.img bs=4M`
      (`boot_a`/`boot_b` depends on `ro.boot.slot_suffix`, the `by-name` symlink
      resolves to the real block device). If you only have the stock image,
      patch a copy with APatch instead.

## Folder layout

`/sdcard/Download/rdes/` (visible to OrangeFox without root):

| File | Purpose |
|---|---|
| `boot.img` | Stock image, flashed by **Disable Root** |
| `apatch*.img` (or other patched names) | Patched image, first recognized match is used for restore |
| `apatch-on-YYYYmmdd-HHMMSS.img` | Timestamped dump created by **Update root-on image**, newest one wins over the older images |
| `recovery_a.img`, `recovery_b.img` | First-copy backups of both recovery slots, created by **Prepare folder** or automatically by **Disable Root** |
| `rdes-report.txt` | Status + Safety Check export created by **Export state report** |
| `crDroidAndroid-*.zip` | OTA ZIP created by **crDroid OTA downloader** (verified) |
| `*.img` extracted from `payload.bin` | Partition images created by **Payload Dumper - Extract Images**. `boot.img` here is the stock image |
| `payload-dump.bin`, `.payload-source` | Internal cache for the direct-ZIP payload dumper |
| `lineage-*.zip` | OTA ZIP created by **LineageOS OTA downloader** (verified) |
| `MindTheGapps-*.zip`, `NikGapps-*.zip` | GApps ZIP created by **Download GApps** (verified) |
| `.ota-status`, `.ota-fetch-status`, `.ota-parts/` | Internal progress/status files for the crDroid downloader |
| `.los-ota-status`, `.los-fetch-status`, `.los-parts/` | Internal progress/status files for the LineageOS downloader |
| `.gapps-status`, `.gapps-fetch-status`, `.gapps-parts/` | Internal progress/status files for the GApps downloader |
| `root-on.zip` | Manual-install fallback ZIP |

`/data/adb/rdes/keybox/` holds the temporary handoff backup: `keybox.xml`,
`source` (original path), `secure-key`, `secure-format`, `secure-backup`
(previous value. `secure-unset` means it was never set), `target-backup` /
`target-unset` for `spoof_trickystore_target`, `patch-backup` / `patch-unset`
for `spoof_trickystore_patch`, `pif-backup` / `pif-unset` /
`pif-imported` / `pif-source` for `spoof_pif_config`, and `crdroid-applied`.
The backup is removed after a successful restore or handback.

When a disable is pending, the patched image and its restore script are staged
in `/data/unencrypted/rdes-on.img` and `/data/unencrypted/rdes-restore.sh`.
Fallback defaults are stored in `/data/adb/rdes/images/` as `boot-off.img` and
`boot-on.img`. **Copy defaults to folder** never overwrites your own files.

## Installation

1. Download the module ZIP from the latest release (for example `rdes-v2.7.1.zip`).
2. Install it in APatch (or another root manager that supports Magisk-style modules).
   `customize.sh` sets the executable bits on the helper scripts and OrangeFox hook updater.
3. Reboot, then open the module WebUI.
4. Place your `boot.img` and patched image (for example `apatch*.img` or
   `magisk_patched*.img`) in `/sdcard/Download/rdes/`.
5. Tap **Prepare folder** once to stage `root-on.zip` and back up the current
   patched boot image.
6. On FBE devices, run Safety Check after an active slot change. Use
   **Update OrangeFox Hook** only when it reports a missing hook or a pending
   restore script for the previous slot. The button and its explanation appear
   only while that check is relevant.

## WebUI

| Button | Action |
|---|---|
| **Refresh status** | Shows slot, boot state, images, magic checks, ZIP, ORS, encryption, hook and pending state |
| **Safety Check** | Read-only pre-flight checks, including boot/staged SHA-256 comparison and the Boot Health Monitor verdict |
| **Pre-Flash Check** | Read-only check next to every flash action (Disable/Enable Root, Recovery, both System Updaters for the selected OTA ZIP, post-OTA reflashes) and as a global button at the top; shows OK (green) or refusal (red), records every check in the event timeline, never flashes |
| **Check Update** | In Check And Prepare: compares the installed version with the latest GitHub release |
| **Event Timeline / System Diff / Backup Manager** | Sections between Safety Check and Actions: event history with timestamps, boot/recovery hash snapshots with change view, and a read-only backup inventory |
| **Mirror** | Dropdown in the crDroid, LineageOS and GApps downloaders: reflects the currently available mirrors for the selected file, auto-refreshes at selection, cached 5 minutes, with a manual refresh button |
| **Update OrangeFox Hook** | Shown under Safety Check only when the active recovery hook or pending restore script is missing; rewrites only the script when possible, otherwise patches recovery slots, with percent progress shown while running |
| **Delete Old Restore File** | Shown only when a stale restore is detected; removes the outdated staged copy, blocked while a restore is pending; long-press shows help |
| **Prepare folder** | Stages `root-on.zip`, backs up the patched boot image and both recovery slots (also done automatically before disabling) |
| **Copy defaults to folder** | Copies saved images without touching existing files |
| **Keybox → crDroid** | Optional: imports `keybox.xml`, target list, patch level and PIF config into crDroid after backing up the old values and file |
| **Reset Play Store** | Clears Play Store / Play Services / GSF data after confirmation |
| **Verify ZIP** | In the crDroid, LineageOS and GApps panels: checks an existing ZIP in the target folder against catalog size and SHA-256 (or size + recorded hash), without downloading again |
| **Load GApps** | In the GApps panel: fetches available variants, release metadata and included package lists for MindTheGapps or NikGapps |
| **Scan OTA ZIPs** | In the System Updater - crDroid panel: lists crDroid A/B OTA ZIPs from `/data/crdroid_updates/`, `/sdcard/Download/` and `/sdcard/Download/rdes/` |
| **Scan OTA ZIPs (LineageOS)** | In the System Updater - LineageOS panel: lists LineageOS OTA ZIPs from `/data/lineageos_updates/`, `/sdcard/Download/` and `/sdcard/Download/rdes/` |
| **Flash To Inactive Slot** | Validates the selected crDroid A/B OTA ZIP and applies it to the inactive slot with `update_engine`, with percent progress and no reboot |
| **Reflash Recovery (New Slot)** | Shown after a successful flash; writes the selected recovery image to the slot that received the OTA, without rebooting. The list holds `recovery_<slot>.img` plus custom OrangeFox or TWRP builds from the working folder, and the written range is verified by SHA-256 |
| **Reflash Root Boot Image (New Slot)** | Shown after a successful flash when a root system is detected; writes the patched boot image selected in the boot select (APatch, KernelSU or Magisk) to the slot that received the OTA, without rebooting, and verifies the written range by SHA-256 |
| **Scan Recovery Images** | Scans `/sdcard/Download/rdes/` for `recovery_a.img`, `recovery_b.img` and custom OrangeFox or TWRP images |
| **Reflash Active Recovery** | Validates the selected recovery backup and flashes it to the active recovery slot (no reboot) |
| **Flash Both Slots** | In Recovery - Flash On Both Slots: writes one selected custom recovery image to both recovery partitions with the same validation, backup and SHA-256 read-back guarantees; slot-named backups are refused |
| **rdes Updater** | Loads the published module releases from GitHub; **Download ZIP** fetches the selected release with the range engine (percent + ETA) into the target folder; **Verify ZIP** rechecks size and the recorded `.sha256` sidecar |
| **Disable Root** | Tap twice, then confirm: backs up both recovery slots, flashes `boot.img`, stages the restore and resets Play data for a fresh certification check |
| **Undo Disable Root** | Flashes the patched image, cancels a pending disable, returns the XML to TrickyStore, deletes crDroid's keybox/target/patch/PIF values and resets Play data (only while root is on) |
| **Reboot** | Confirms, then reboots the device normally |
| **🌐 language button** | Switches the whole UI (including status and messages). **Auto (system)** follows the WebView locale |
| **🌙 mode button** | Switches between Dark, Light and AMOLED, the choice is remembered |
| **🎨 accent button** | Switches between 16 accent colors (Blue, Green, Red, Purple, Orange, Cyan, Pink, Yellow, Teal, Indigo, Slate, Lime, Brown, Magenta, Mint, Crimson), independent of the mode; color dot and check mark show the selection |

The confirmation uses an in-page dialog, so no native WebView title/URL is shown.
Its buttons are intentionally compact rather than full-width. Status is emitted
as one `KEY=value` line because WebUI bridges such as `ksu.exec()` return only
the last output line.

## How it works

<p align="center">
  <img src="rdes/screenshots/Screenshot_20261130-023914_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-102920_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-104456_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141747_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141755_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141803_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141817_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141822_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141834_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141845_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141911_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141916_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-141924_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142028_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142033_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142049_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142053_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142112_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142138_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142226_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142257_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142322_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142324_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142341_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142359_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142415_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142439_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142443_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142446_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142514_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142527_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142600_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142611_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142617_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142628_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-142638_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-163753_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-164745_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-165923_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-171404_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/Screenshot_20261207-171503_APatch.png" alt="rdes WebUI - screenshot" width="240">
  <img src="rdes/screenshots/photo_2026-11-30_09-00-20.jpg" alt="rdes WebUI - screenshot" width="240">
</p>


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

### Conditional WebUI buttons

Two buttons appear only when their check finds a matching condition:

- **Update OrangeFox Hook** is shown in Safety Check when the active recovery
  hook is missing or a pending restore script still targets the previous slot.
  If only the script is missing, it rewrites the script and leaves the staged
  image and recovery partitions untouched. If the hook is missing, it patches
  the available recovery slots, keeps the first backups and refreshes a pending
  script. It runs in the background and reports progress in percent.
- **Delete Old Restore File** is shown under Instructions - Safety and Notes
  only when a staged restore image is stale and no restore is pending. It
  removes the outdated copy from `/data/unencrypted` and `/data/cache` without
  flashing or rebooting. It is blocked while a restore is pending. Long-press
  the button for a short help text in the current language.

### System Updater - crDroid

The panel is shown only when crDroid is detected. It reads the A/B OTA
metadata from the ZIP to locate `payload.bin` and `payload_properties.txt`,
then runs `update_engine_client` against the ZIP with the payload offset, size
and properties as headers. The payload is not extracted. Progress is parsed
from the client status lines and shown in percent. The update is written to the
inactive slot; the running system and the active slot stay untouched. Before
the client starts, the ZIP `post-timestamp` and `post-security-patch-level`
are compared with the installed build. The selected ZIP is checked with the
read only `sysupd-meta` action before the confirmation dialog. The security
patch level of the installed ROM is read from the build.prop of the running
system, not from the spoofable runtime property. Only the installed SPL or a
newer one may be flashed. An older build with the same SPL is a legal
downgrade and is flashed with the downgrade properties set; a lower SPL is
rejected with `SYSUPD_OLD_BUILD`. For the duration of the apply, the worker
aligns the runtime SPL with the payload and sets `ro.debuggable` and
`ro.ota.allow_downgrade` with `resetprop -n`, then restores them afterwards.

If update_engine reports that the payload was written but the new slot was not
made active, the worker activates the slot through `bootctl` and the panel
shows the `notactive` state. Without that step the next reboot would stay on
the old slot.

When the client reports `UPDATED_NEED_REBOOT`, rdes records the target slot in
`/data/adb/rdes/sysupd-done`. Only then the post-flash row appears with a
recovery select, a boot select, **Reflash Recovery (New Slot)** and
**Reboot**; **Reflash Root Boot Image (New Slot)** is added when a root
system is detected. Both selects and all three buttons point at the slot that
just received the OTA, which becomes the active slot after the reboot. The
recovery select lists `recovery_a.img` or `recovery_b.img` for that slot plus
custom builds from the working folder such as
`OrangeFox-R11.3-OPKONA-V33.img`, and labels each entry with its detected kind
(`OrangeFox`, `TWRP`, `StockRecovery` or `Unknown`), because the OTA replaced
the recovery with the stock one and the OrangeFox hook would be lost. A
`recovery_a.img` or `recovery_b.img` entry is only offered for the slot that
received the OTA, a custom image is offered for either slot. The boot select
lists the patched images from the working folder, for APatch the
`apatch-on-*.img` dump with its SuperKey. The two scan buttons refresh both
selects from the working folder without flashing anything. Writing a selected
image to the new slot keeps the root patch and recovery alive across the
reboot. Both actions validate the `ANDROID!` magic, write with `dd`, sync,
then read the written range back and compare its SHA-256 with the source. A
mismatch, a short write or a wrong target fails the action instead of ending in
an unbootable slot, and every write is recorded with slot, source, device and
hash in `/data/adb/rdes/sysupd-actions.log`. Neither action reboots. The
Reboot button stays hidden until the OTA was written successfully.

Magisk is carried over automatically when it is installed, so it needs no
extra step here. KernelSU and APatch are not carried over, so their patched
boot images must be reflashed to the new slot with the buttons. The GApps
survive on their own because the A/B update never touches `/data`.


### System Updater - LineageOS

The panel is shown only when LineageOS is detected and sits directly below the
crDroid updater. It is the same engine with its own state files: status
`/data/adb/rdes/losupd-status`, done marker
`/data/adb/rdes/losupd-done`, worker folder `/data/adb/rdes/losupd-work`,
log `/data/adb/rdes/losupd.log`, and the staged ZIP
`/data/ota_package/rdes-losupd.zip`. OTA ZIPs are found in
`/data/lineageos_updates/`, `/sdcard/Download/` and the rdes folder; crDroid
ZIPs are excluded by name. The A/B metadata, payload offsets, `update_engine`
apply, progress, SPL check, downgrade handling and the post-flash recovery and
boot selects are identical to the crDroid panel. All writes are verified by
read-back SHA-256 and recorded in
`/data/adb/rdes/sysupd-actions.log`. The two panels can run independently and
never overwrite each other's status or done marker.
### Instructions - Actions

The WebUI has a dedicated section that explains every action group:
status/prepare/doctor/export, Disable/Enable Root, the OrangeFox hook,
keybox handoff, Recovery Flash, Payload Dumper, the crDroid and LineageOS
 downloaders, GApps, both System Updaters, Mirror, Pre-Flash Check, Event
 Timeline, System Diff and Backup Manager. Each block is a collapsible
<details> under Instructions - Actions, translated in all 23 languages.

### Optional crDroid keybox handoff

crDroid keeps its TrickyStore keybox in `Settings.Secure`, which can only be
written while root is active. **Keybox → crDroid** imports the on-disk keybox
before root is disabled. It never runs automatically with **Disable Root**.

The helper mirrors an existing keybox-looking Secure value (raw XML or base64)
back to **the same key in the same format**. If none exists yet, it uses the
documented crDroid 13 / branch `17.0` default: `spoof_trickystore_keybox` with
one unwrapped base64 layer of the trimmed, BOM-stripped XML. That avoids the
wrong key on other ROM generations while still working out of the box.

crDroid alone defaults to AUTO targets and no patch spoof, which drops a
keybox-only handoff to BASIC. The import therefore also copies
`/data/adb/tricky_store/target.txt` and `security_patch.txt` into
`spoof_trickystore_target` and `spoof_trickystore_patch`. The `!` target syntax
is supported by both implementations. Undo restores the previous values (or
deletes them if they were unset), so crDroid is left exactly as before.

crDroid also needs its own PIF config. Without `spoof_pif_config` it returns
BASIC even with a valid keybox. The import copies the installed
PlayIntegrityFix / Integrity Box config (`custom.pif.json`, `custom.pif.prop`
or a `pif.*` file in the rdes download folder) into `spoof_pif_config`. If no
PIF config is found, the keybox is still imported and the WebUI reports
`PIF: nicht gefunden`, in that case configure PIF in crDroid Settings first.

Keybox lookup order:

1. `/data/adb/tricky_store/keybox.xml`
2. `/data/adb/teesim/keybox.xml`
3. `/sdcard/Download/rdes/keybox.xml`
4. `/data/media/0/Download/rdes/keybox.xml`

The first handoff wins: later imports never overwrite the saved original.
While the patched boot image is written, Undo returns the XML byte-exact to
its saved source path - and also to `/data/adb/tricky_store/keybox.xml` if the
source was elsewhere - then removes the `Settings.Secure` keybox key plus the
`spoof_trickystore_target`, `spoof_trickystore_patch` and `spoof_pif_config`
values this import wrote, restoring any previous values. Older handoffs that
pre-date PIF support are migrated so their live PIF value is removed too. The
temporary backups are removed afterwards. No separate boot service is
installed in this version. The WebUI shows a toast when a keybox file is found
(with its path) or missing, and the status lists the PIF state.

### Reset Play Store data

Both **Disable Root** and **Undo Disable Root** clear Play Store, Play Services
and GSF data automatically after the boot image is written and before the
reboot. This is deliberate:

- The toggle still runs with root available. After the reboot root is off, so
  the WebUI can no longer run `pm clear`.
- Play Integrity and Play Store cache the previous certification result.
  Clearing the data forces a fresh check against the new boot state, so a
  cached result cannot make the toggle look unsuccessful.
- The reset is best effort. If it fails, the toggle still completes and the
  WebUI shows a note. The manual button remains available.

**Reset Play Store** next to the keybox button runs the same reset on demand.
It force-stops Google Play Services, Play Store and GSF, then clears their data.
Google accounts normally remain, but Play services and the store reconfigure
and resync. The keybox handoff itself never starts this reset automatically.

### Manual fallback

If the hook is missing (for example right after an OrangeFox update), tap
**Install → `/sdcard/Download/rdes/root-on.zip` → Reboot System** in OrangeFox.
The ZIP flashes the recognized patched image itself, no image selection is needed.

## Build from source

```sh
sh build.sh
```

This produces:

- `rdes.zip` - module ZIP containing:
  - `module.prop`, `customize.sh`, `action.sh`
  - `tools/webui.sh`, `tools/patch-orangefox.sh`, `tools/payload_dump`
  - `webroot/index.html`, `webroot/i18n.js`
  - `README.md`
  - `assets/root-on.zip` (the fallback ZIP, as in previous builds)
- `root-on.zip` - standalone OrangeFox recovery ZIP

`Prepare folder` copies `assets/root-on.zip` to `/sdcard/Download/rdes/root-on.zip`.

## Safety and notes

- The `ANDROID!` magic is checked before every flash.
- The recovery restore script detects the active slot from `ro.boot.slot_suffix`
  or `androidboot.slot_suffix` in `/proc/cmdline` when OrangeFox starts. This
  handles ROM updates that switch A/B slots. The Android-side slot is only a
  fallback for recovery builds that expose neither value.
- `/cache` is a symlink to `/data/cache` on many A/B devices. OrangeFox checks
  the ORS before decryption, so FBE devices need the ramdisk hook. The WebUI
  shows `Encrypted: yes`, `Restore hook` and `Pending undo` for diagnosis.
- The ramdisk hook is device-specific and must be reapplied after updating
  OrangeFox. Original recovery images are backed up by the patch script.
- Flashing the wrong image can make the system unbootable. In an emergency,
  manually flash the other image to `boot` in OrangeFox.
- The ROM SELinux rule `shell → su` comes from the ROM, not from APatch. It stays
  visible even with root off, this switch only removes the APatch/Magisk signals.

## Support

If you find rdes useful and would like to support its development and maintenance, you can support me on Ko-fi.

[☕️ Support zelect0r/rdes on Ko-fi](https://ko-fi.com/zelect0r)

Your support helps me continue developing and maintaining rdes. Thank you! ❤️

## License

Use at your own risk. Adapt and redistribute freely with attribution.

---

Copyright © 2026 zelect0r.
