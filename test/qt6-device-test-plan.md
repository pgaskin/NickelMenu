# NickelMenu Qt 6 (Kobo OS 6.0) On-Device Integration Test Plan

This document defines the on-device integration test plan for **NickelMenu on Kobo OS 6.0 (Qt 6.5.2)**.

Local checks (`test/kfw/integration-test.sh`) already validate static ELF/Qt 6 metadata (`kfw test`), `libnickel` symbol presence (`kfw check -qt 6`), clean emulator boot, failsafe disarm, runtime `res/doc` provisioning, config parsing, reboot persistence, in-place `Kobo.tgz` updates, and `uninstall` flag removal.

However, **local emulator tests are insufficient** to qualify a release on real hardware because they do not exercise:
- Interactive Qt 6 widget rendering, layout, icons, separators, and touch gesture shims (`SIGNAL(tapped(bool))`) on a real e-ink display.
- Runtime C++ ABI, struct-size, and vtable assumptions that only execute when menu items are opened or tapped (e.g., `Settings` vtable patching, 64-byte opaque `Bookmark` struct in `SelectionMenuController::currentBookmark()`, `ServiceLocator` `std::shared_ptr`/`QSharedPointer` returns in `nickel_bluetooth`, 4-argument `BrowserWorkflowManager::openBrowser()`, and `QWindowSystemInterface::handleScreenOrientationChange()` without Qt 5's `setOrientationUpdateMask`).
- Real hardware subsystems: e-ink display/dark mode/inversion, Wi-Fi and Bluetooth radios, orientation sensor, power management (`sleep`/`reboot`/`shutdown`), and USB mass storage unmount/remount of `/mnt/onboard`.

---

## Verification Modes

Each test case is explicitly tagged with one of the following modes, prioritizing **Telnet automation and screenshots** wherever possible:

| Tag | Meaning |
|---|---|
| **Automated (Telnet)** | Triggered and verified entirely over Telnet via `tools/kobo-shell` (filesystem state, `logread`, `ps`, `Kobo eReader.conf`, etc.). |
| **Automated (Telnet + Screenshot)** | Setup, UI taps (`tools/kobo-touch`), log/state verification, and visual verification using Kobo's built-in `FeatureSettings.Screenshots` capture (`tools/kobo-power -s`), all driven over Telnet using the calibrated `.env`. |
| **Semi-Automated (Telnet + Manual UI/HW)** | Setup and log/filesystem/screenshot verification use Telnet, but a physical interaction or hardware observation is required (e.g., tapping `Telnet` after a reboot, text selection drag gesture, waking from sleep). |
| **Manual** | Cannot be verified automatically via Telnet (e.g., physical USB mass storage host mount, accelerometer rotation, power-off state, Bluetooth peripheral pairing). |

---

## Agent Execution Protocol

If an autonomous agent is executing this plan end-to-end, follow these rules:

1. **Always pass `--json`** to `./tools/kobo-shell`, `./tools/kobo-power`, `./tools/kobo-touch`, and `./tools/kobo-calibrate --detect` so outputs are machine-readable and errors fail fast.
2. **Keep `/mnt/onboard/.adds/nm/00_telnet` intact:** All test cases write their per-test configuration to `/mnt/onboard/.adds/nm/config`, leaving `00_telnet` untouched so the **NickelMenu → Telnet** launcher remains available after every reboot. (Only `CFG-01` temporarily removes `.adds/nm/` and restores `00_telnet` immediately afterward.)
3. **Check `.env` before starting:** Run `./tools/kobo-calibrate --detect --json`. If `env_exists` is `false`, **pause and ask the user** to run `./tools/kobo-calibrate --host <ip>` interactively (physical corner taps require a human). Do not proceed until `.env` exists and `FS-03` passes.
4. **Never tap blindly — screenshot, locate, tap, verify:** Capture a PNG (`./tools/kobo-power -s ./shots/<name>.png --json`), read the image to determine the target button's pixel `(x, y)`, then invoke `./tools/kobo-touch <x> <y> --json`.
5. **Capture toasts in the same shell command:** NickelMenu toasts (`MainWindowController::toast`) expire after **1500 ms**. Always chain the tap and screenshot in a single command rather than across separate agent turns:
   ```sh
   ./tools/kobo-touch <x> <y> --json && sleep 0.3 && ./tools/kobo-power -s ./shots/<toast>.png --json
   ```
6. **Present every screenshot to the user after each test case:** Immediately after completing each test case that captures one or more screenshots, display/present each captured PNG (`./shots/<file>.png`) to the user along with the Test ID, PASS/FAIL verdict, and a brief note on what was observed—do not batch screenshots until the end of the run.
7. **Confirm before advancing to the next phase:** At the end of every phase (Phase 0 through Phase 5), summarize the phase's PASS/FAIL results and explicitly ask the user whether to proceed to the next phase before starting it.
8. **Pause cleanly after reboots and on `Manual`/`Semi-Automated` steps:** Because BusyBox `telnetd` is launched from NickelMenu, after any reboot ask the user to tap **NickelMenu → Telnet** (unless `tools/kobo-touch` can tap it directly), then run `./tools/kobo-shell --wait 60 --json`. Similarly, pause for physical steps (`CFG-04` USB host mount, `UI-05` text-selection drag, `HW-02` Bluetooth peripheral pairing, `HW-03` sleep/shutdown wake).
9. **Health-check after every test:** Confirm Nickel is still alive (`./tools/kobo-shell "pidof nickel" --json`; note that BusyBox `ps | grep nickel` returns empty on Kobo 6.0). Also always pass **single-line** (`;`-separated) shell commands to `./tools/kobo-shell`, as multi-line scripts can break Telnet marker framing. If Nickel crashes or any Phase 0 gate fails, **stop immediately**, dump `./tools/kobo-shell "logread | tail -n 100"`, and report.
10. **Per-phase & post-run cleanup:** After **each phase** (and especially **before** running `NAV-04` `rescan_books`), remove temporary `/mnt/onboard/screen_*.png` files (`./tools/kobo-shell "rm -f /mnt/onboard/screen_*.png" --json`) so Nickel does not import them into **My Books**. After `HW-04` (which must run last since it uninstalls NickelMenu), follow the **Post-Run Device Cleanup & Restore** section at the end of Phase 6 to restore `./backups/Kobo eReader.conf.bak`, delete any leftover `screen_*.png` files over USB, and let Kobo's post-USB eject scan purge any imported screenshot entries from **My Books**.
11. **Track progress in `.test-runs/progress.md`:** Record PASS/FAIL/SKIPPED status, screenshot paths, and the current resume point in `.test-runs/progress.md` (git-ignored) after each test case so multi-session runs can resume cleanly.

---

## Telnet Test Harness Primitives

The Telnet helper tools live in the **[KoboAgentTools](https://github.com/VTWoods/KoboAgentTools)** submodule at `tools/`. Initialize it before running the plan if you did not clone with `--recurse-submodules`:

```sh
git submodule update --init tools
```

It provides four pure-stdlib Python 3 Telnet helpers (compatible with Python 3.13+/3.14+) that share calibration values stored in `.env` (git-ignored) at the repository root:

- `tools/kobo-shell` — runs remote shell commands, binary-safe `--push` / `--pull` (via `openssl base64` / BusyBox `base64`), and `--wait <secs>` over Kobo 6.0's `xinetd` Telnet server (default port `23`).
- `tools/kobo-calibrate` — interactive calibration wizard that connects over Telnet, detects `/dev/input/event*` nodes, records three corner taps (top-left, top-right, bottom-right), infers MT protocol (`A`/`B` via `ABS_MT_SLOT` + `SYN_MT_REPORT` — Kobo 6.0's `cyttsp5_mt` uses Protocol `A`) and axis orientation (`SWAP_XY`, `INVERT_X`, `INVERT_Y`), and saves `KOBO_HOST`, `KOBO_PORT`, and all touch/power settings to `.env`.
- `tools/kobo-power` — injects a `KEY_POWER` press/release over Telnet using `PWR_DEV` from `.env`; pass `-s <out.png>` / `--screenshot <out.png>` to wait for a newly created `/mnt/onboard/screen_*.png` to finish flushing its PNG `IEND` trailer, pull it, and validate CRC32s before writing `OUT_PNG`.
- `tools/kobo-touch` — injects a calibrated touchscreen tap (`./tools/kobo-touch <x> <y>`) using screenshot pixel coordinates mapped via `.env` (supports `--raw` for rotated screens and `--dry-run`).

### One-Time Setup (Required Before Starting)

Complete these steps **once** before starting Phase 0. All subsequent test cases rely on NickelMenu's `Telnet` item, `Screenshots=true`, and `.env` being populated and verified.

1. **Install `Kobo.tgz` and the `Telnet` launcher over USB** (also back up untouched stock `Kobo eReader.conf` to `./backups/Kobo eReader.conf.bak` before editing it):
   - Connect the Kobo via USB, tap **Connect**, and copy:
     - `Kobo.tgz` → `.kobo/Kobo.tgz`
     - Create `.adds/nm/00_telnet` using Kobo OS 6.0's built-in `xinetd` + `in.telnetd` (`/etc/xinetd.d/telnet` is already enabled on port `23`; Kobo 6.0 removed BusyBox `tcpsvd`):
       ```text
       menu_item :main :Telnet :cmd_spawn :quiet:/usr/bin/pkill -x xinetd || true; exec /usr/sbin/xinetd -dontfork
         chain_success :dbg_toast :Started Telnet server on port 23.
       ```
     - Copy `.kobo/Kobo/Kobo eReader.conf` to `./backups/Kobo eReader.conf.bak` on your host (and back up any existing `.adds/nm/` files).
   - Safely eject and unplug the Kobo; let it unpack `Kobo.tgz` and boot to the home screen.
   - Ensure Wi-Fi is connected, then tap **NickelMenu → Telnet** on the Kobo (toast: `Started Telnet server on port 23.`).

2. **Enable `Screenshots=true` and `ForceWifiOn=true`** in `Kobo eReader.conf` via Telnet (single-line command; takes effect after the reboot in `FS-02`; `ForceWifiOn=true` keeps Wi-Fi/Telnet alive during multi-step test phases instead of idling off):

   ```sh
   export KOBO_HOST=<kobo-ip>   # e.g. 10.0.0.99
   ./tools/kobo-shell 'CONF="/mnt/onboard/.kobo/Kobo/Kobo eReader.conf"; if grep -q "^Screenshots=" "$CONF"; then sed -i "s/^Screenshots=.*/Screenshots=true/" "$CONF"; elif grep -q "^\[FeatureSettings\]" "$CONF"; then sed -i "/^\[FeatureSettings\]/a Screenshots=true" "$CONF"; else printf "\n[FeatureSettings]\nScreenshots=true\n" >> "$CONF"; fi; if grep -q "^ForceWifiOn=" "$CONF"; then sed -i "s/^ForceWifiOn=.*/ForceWifiOn=true/" "$CONF"; elif grep -q "^\[DeveloperSettings\]" "$CONF"; then sed -i "/^\[DeveloperSettings\]/a ForceWifiOn=true" "$CONF"; else printf "\n[DeveloperSettings]\nForceWifiOn=true\n" >> "$CONF"; fi' --json
   ```

3. **Run calibration once to populate `.env`** (discovers `PWR_DEV` and `TOUCH_DEV`, records three corner taps, and writes `KOBO_HOST`, `KOBO_PORT=23`, and all power/touch calibration values to `.env`):

   ```sh
   ./tools/kobo-calibrate --host "$KOBO_HOST"
   ```

   *(If you already have a baseline screenshot from this device, pass `--shot ./shots/00_stock_home.png` to auto-detect `SCREEN_W`/`SCREEN_H` from the PNG.)*

   > **Note:** While `Screenshots=true` is active, short power-button presses take screenshots instead of sleeping the device. Remember to temporarily set `Screenshots=false` during `SET-02` and `HW-03`, and restore `Screenshots=false` (and optionally delete `/mnt/onboard/screen_*.png`) once testing is finished.

### Helper Commands

```sh
# 1. Verify root Telnet shell
./tools/kobo-shell "id" --json

# 2. Tail or search NickelHook / NickelMenu logs
./tools/kobo-shell "logread | grep -E 'NickelHook|NickelMenu'"

# 3. Capture a device screenshot to the host (loads KOBO_HOST & PWR_DEV from .env)
./tools/kobo-power -s ./shots/nm_shot.png --json

# 4. Send a calibrated tap at screenshot coordinates (loads touch config from .env)
./tools/kobo-touch 1100 1600 --json

# 5. Push a test config to the device
./tools/kobo-shell --push test.cfg /mnt/onboard/.adds/nm/config --json
```

---

## Phase 0: Pre-Flight & Failsafe Verification (Mandatory Safety Gate)

> **STOP GATE:** Do **not** proceed to Phase 1 until **every** test in Phase 0 passes. The goal of Phase 0 is to prove that Telnet access, `.env` calibration, backups, and NickelHook's Qt 6 failsafe mechanisms all work reliably on this device.

### FS-01: Verify Root Telnet Shell, Filesystem Access, & Pre-Test Backups
- **Mode:** `Automated (Telnet)`
- **Why needed:** Confirms root Telnet access to `/usr/local/Kobo` and `/mnt/onboard`, verifies `libnm.so` installed cleanly with failsafe disarmed, and verifies the untouched stock backup exists on the host.
- **Procedure:**
  ```sh
  ./tools/kobo-shell "id && ls -la /usr/local/Kobo/imageformats/ /usr/local/Kobo/libnm.so.failsafe /mnt/onboard/.kobo 2>&1" --json
  ./tools/kobo-shell "touch /usr/local/Kobo/.telnet_rw_test && rm -f /usr/local/Kobo/.telnet_rw_test" --json
  ./tools/kobo-shell "logread | grep -E 'NickelHook|NickelMenu'"
  test -s "./backups/Kobo eReader.conf.bak" && echo "BACKUP_OK"
  ```
- **Pass Criteria:**
  - `id` reports `uid=0(root)`.
  - `/usr/local/Kobo/imageformats/libnm.so` exists, `/usr/local/Kobo/libnm.so.failsafe` does **not** exist, and `logread` shows `failsafe: info: renaming ...` and `destroying failsafe after 3s` with zero `failsafe: error` lines.
  - `./backups/Kobo eReader.conf.bak` exists and is non-empty on the host.

### FS-02: Verify Reboot Persistence & Telnet Restart
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why needed:** Activates `Screenshots=true` from One-Time Setup and verifies NickelMenu persists across a reboot and cleanly re-launches Telnet.
- **Procedure:**
  ```sh
  ./tools/kobo-shell "sync && reboot" || true
  ```
  - Wait for the Kobo to finish rebooting, then tap **NickelMenu → Telnet** on the device.
  ```sh
  ./tools/kobo-shell --wait 60 --json
  ./tools/kobo-shell "id && pidof nickel" --json
  ```
- **Pass Criteria:**
  - Device reboots cleanly with `NickelMenu` intact.
  - Tapping **NickelMenu → Telnet** brings port `23` back up and `./tools/kobo-shell` reconnects.

### FS-03: Verify Built-in Screenshot Capture & Touch Calibration Baseline
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why needed:** Confirms `.env` calibration is accurate for both `tools/kobo-power -s` (screenshots) and `tools/kobo-touch` (taps) so all subsequent visual and interactive tests run reliably over Telnet.
- **Preconditions:** One-time setup complete (`Screenshots=true` active after `FS-02` reboot and `.env` populated via `./tools/kobo-calibrate`).
- **Procedure:**
  ```sh
  # 1. Capture baseline home screen
  ./tools/kobo-power -s ./shots/00_home.png --json
  # 2. Measure the (x, y) pixel coordinates of "My Books" in ./shots/00_home.png, then tap it:
  ./tools/kobo-touch <x> <y> --json
  sleep 1
  ./tools/kobo-power -s ./shots/00_cal_mybooks.png --json
  ```
- **Pass Criteria:**
  - `./shots/00_home.png` opens cleanly with correct orientation/colors and shows the home screen with the `NickelMenu` bottom-nav tab.
  - `./shots/00_cal_mybooks.png` shows the **My Books** view, confirming `tools/kobo-touch` coordinates match screenshot pixels accurately.

### FS-04: Verify In-Place `Kobo.tgz` Update & Failsafe Arm/Disarm Window
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why needed:** Verifies pushing `Kobo.tgz` via `tools/kobo-shell --push` and confirms firmware 6.0 unpacks it in-place and disarms the 3-second failsafe cleanly.
- **Procedure:**
  ```sh
  ./tools/kobo-shell --push Kobo.tgz /mnt/onboard/.kobo/Kobo.tgz --json
  ./tools/kobo-shell "sync && reboot" || true
  ```
  - After reboot, tap **NickelMenu → Telnet**, then run:
  ```sh
  ./tools/kobo-shell --wait 60 --json
  ./tools/kobo-shell "test ! -f /mnt/onboard/.kobo/Kobo.tgz && ls -la /usr/local/Kobo/imageformats/ /usr/local/Kobo/libnm.so.failsafe 2>&1"
  ./tools/kobo-shell "logread | grep -E 'NickelHook|NickelMenu'"
  ```
- **Pass Criteria:**
  - `/mnt/onboard/.kobo/Kobo.tgz` was consumed.
  - `/usr/local/Kobo/imageformats/libnm.so` exists and `/usr/local/Kobo/libnm.so.failsafe` does **not** exist.
  - Zero `failsafe: error` lines in `logread`.

### FS-05: Verify Failsafe Parking on Early Power-Off / Startup Interrupt
- **Mode:** `Manual`
- **Why needed:** Verifies the core crash-loop protection on Qt 6: if Nickel crashes or the device is powered off during the 3-second startup window while `libnm.so` is parked at `/usr/local/Kobo/libnm.so.failsafe`, Qt 6 must **not** load the parked `.failsafe` file on the next boot, and Nickel must boot cleanly into stock UI.
- **Procedure:**
  1. Reboot the Kobo (`./tools/kobo-shell "reboot" || true`).
  2. Immediately force power off (hold power button) as soon as the boot animation/loading dots appear (within the 3-second `failsafe_delay` window).
  3. Power the Kobo back on normally and observe the home screen.
- **Pass Criteria:**
  - Kobo boots cleanly into stock UI with **no** `NickelMenu` tab (proving Qt 6 ignored the parked `/usr/local/Kobo/libnm.so.failsafe`).
  - **Recovery for next test:** Connect via USB, copy `Kobo.tgz` to `.kobo/Kobo.tgz`, eject/reboot, and tap **NickelMenu → Telnet** (note: `libnm.so.failsafe` can be removed via `./tools/kobo-shell "rm -f /usr/local/Kobo/libnm.so.failsafe"`).

### FS-06: Verify `uninstall` Flag Failsafe
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why needed:** Verifies that creating `/mnt/onboard/.adds/nm/uninstall` (which can always be done over USB mass storage even without Telnet) cleanly removes `libnm.so` on next boot without harming Nickel.
- **Procedure:**
  ```sh
  ./tools/kobo-shell "touch /mnt/onboard/.adds/nm/uninstall && sync && reboot" || true
  ```
  - Observe the Kobo boot into stock UI (no `NickelMenu` tab).
  - Connect via USB and confirm `.adds/nm/uninstall` was deleted automatically.
- **Pass Criteria:**
  - Nickel boots cleanly into stock UI with no `NickelMenu` tab, and `.adds/nm/uninstall` was consumed.
  - **Reinstall `Kobo.tgz` over USB, eject/reboot, and tap NickelMenu → Telnet before `FS-07`.**

### FS-07: Verify Emergency Manual Removal Drill
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why needed:** Confirms manual removal of `libnm.so` over Telnet cleanly restores stock Nickel.
- **Procedure:**
  ```sh
  ./tools/kobo-shell "rm -f /usr/local/Kobo/imageformats/libnm.so /usr/local/Kobo/libnm.so.failsafe && sync && reboot" || true
  ```
  - Observe the Kobo boot cleanly into stock UI with no `NickelMenu` tab.
- **Pass Criteria:**
  - Device boots cleanly into stock Nickel.

### FS-08: Pre-Execution Safety & Blast-Radius Review
- **Mode:** `Automated (Telnet)`
- **Why needed:** Verifies before entering Phases 1–6 that the `Kobo.tgz` archive cannot overwrite stock firmware files and that **every** test case in Phases 1–6 has a bounded, non-bricking failure mode with a verified rollback path.
- **Procedure:**
  ```sh
  # 1. Verify Kobo.tgz contains ONLY the NickelMenu plugin (no stock binaries, init scripts, or u-boot files)
  tar -tzf Kobo.tgz
  # 2. Verify pre-test backup from One-Time Setup is present on the host
  test -s "./backups/Kobo eReader.conf.bak" && echo "BACKUP_OK"
  ```
- **Test-Case Safety Audit (Phases 1–6):**

  | Test Group | Worst-Case Failure Mode | Can It Brick Device? | Verified Rollback |
  |---|---|---|---|
  | **CFG-01..03, UI-01..04, ACT-01..04** | Config parse error, bad UI layout, or `nickel` crash on tap | **No** — only touches `/mnt/onboard/.adds/nm/` and in-RAM Qt widgets | Edit/remove `/mnt/onboard/.adds/nm/config` via Telnet or USB, or create `.adds/nm/uninstall` over USB |
  | **CFG-04 (USB mass storage)** | Dirty unmount if unplugged without ejecting | **No** — standard user-partition USB mount | Safely eject from host PC before unplugging |
  | **UI-05, NAV-01..03, SET-01..03, HW-02** (ABI / vtable / QPA / smart-pointer tests) | Segfault in `nickel` when tapped, or flipped setting in `Kobo eReader.conf` | **No** — crashes occur only on tap after boot; no flash/system writes | Restore `./backups/Kobo eReader.conf.bak` via `tools/kobo-shell --push` (or USB) + reboot |
  | **NAV-04 (`rescan_books_full`, `force_usb_connection`)** | Temporary `/mnt/onboard` unmount if `unplugged()` fails | **No** — runtime state only; `force_usb_connection` only shows dialog | Reboot cleanly remounts `/mnt/onboard` |
  | **HW-01 (`nickel_wifi`)** | Wi-Fi left disabled or disconnected (temporarily drops Telnet) | **No** — toggleable via UI or `Kobo eReader.conf` | Re-enable Wi-Fi in UI (or use `nickel_wifi:enable` / `toggle`) |
  | **HW-03 (`power:sleep/reboot/shutdown`)** | Device stays asleep or powered off | **No** — calls stock `N3PowerWorkflowManager` | Press physical power button (or hold 15s for hard reset) |
  | **HW-04 (`uninstall`)** | Removes only `/usr/local/Kobo/imageformats/libnm.so` (hardcoded in `src/action_c.c`) and reboots | **No** — cannot delete stock system files | Re-copy `Kobo.tgz` over USB if you want NickelMenu reinstalled |

- **Pass Criteria:**
  - `tar -tzf Kobo.tgz` lists **only** `imageformats/libnm.so` (plus parent directory entry if any).
  - `./backups/Kobo eReader.conf.bak` exists and is non-empty.
  - All Phase 0 checks (`FS-01`–`FS-08`) have passed.
  - **Reinstall `Kobo.tgz` over USB, reboot, and tap NickelMenu → Telnet before starting Phase 1.**

---

## Phase 1: Installation, Runtime Provisioning, & Config Lifecycle

### CFG-01: Fresh Install Runtime `res/doc` Provisioning & Default Menu Item
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** Verifies real FAT32 `/mnt/onboard` write permissions and visual rendering of the default help item on first boot with no user config.
- **Preconditions:** Confirm `./backups/` was saved in One-Time Setup, then temporarily move `.adds/nm` aside (`./tools/kobo-shell "mv /mnt/onboard/.adds/nm /mnt/onboard/.adds/nm_saved && sync && reboot" || true`).
- **Procedure:**
  1. After reboot (with no config files), observe the default `NickelMenu` bottom-nav button, tap it, and tap the default `NickelMenu` help item to verify the `ConfirmationDialog` renders cleanly.
  2. Restore `00_telnet` (either over USB or if you kept `Screenshots=true`, take a physical power-button screenshot first), then tap **NickelMenu → Telnet** and verify:
     ```sh
     ./tools/kobo-shell "ls -la /mnt/onboard/.adds/nm/ && wc -c /mnt/onboard/.adds/nm/doc" --json
     ./tools/kobo-shell "cp /mnt/onboard/.adds/nm_saved/00_telnet /mnt/onboard/.adds/nm/00_telnet && rm -rf /mnt/onboard/.adds/nm_saved" --json
     ```
- **Pass Criteria:**
  - `/mnt/onboard/.adds/nm/doc` was automatically recreated on boot and its byte size matches `res/doc` in the repo.
  - Default `NickelMenu` item and help dialog rendered cleanly without crashing.

### CFG-02: Dynamic Config Hot-Reload (No Reboot)
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** `kfw` only tests config loading across reboots; this verifies `nm_global_config_update()` live revision detection and menu rebuilding in Qt 6 without restarting Nickel.
- **Procedure:**
  ```sh
  ./tools/kobo-shell 'printf "menu_item:main:Hot Reload V1:dbg_toast:V1 OK\n" > /mnt/onboard/.adds/nm/config' --json
  ```
  - Open `NickelMenu` and capture `./shots/cfg02_v1.png`. Close menu.
  ```sh
  ./tools/kobo-shell 'printf "menu_item:main:Hot Reload V2:dbg_toast:V2 OK\n" > /mnt/onboard/.adds/nm/config' --json
  ```
  - Open `NickelMenu` again (no reboot) and capture `./shots/cfg02_v2.png`.
  - Check `./tools/kobo-shell "logread | grep 'revision ='"`.
- **Pass Criteria:**
  - `cfg02_v1.png` shows `Hot Reload V1`; `cfg02_v2.png` shows `Hot Reload V2` (and `V1` is gone).
  - `logread` shows config revision incrementing cleanly.

### CFG-03: Malformed Config Error Reporting
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Verifies error item injection and `ConfirmationDialogFactory::showOKDialog` rendering on Qt 6 when config parsing fails.
- **Procedure:**
  ```sh
  ./tools/kobo-shell 'printf "menu_item:main:Bad Action:nonexistent_action:foo\n" > /mnt/onboard/.adds/nm/config' --json
  ```
  - Open `NickelMenu`, capture `./shots/cfg03_error_item.png`, tap the error item, capture `./shots/cfg03_error_dialog.png`.
- **Pass Criteria:**
  - Menu displays a `Config Error` item; tapping it shows an OK dialog describing the invalid action/line number without crashing Nickel.

### CFG-04: USB Mass Storage Unmount / Remount Safety
- **Mode:** `Manual`
- **Why Local Tests Are Insufficient:** Requires physical USB host connection so the Kobo unmounts `/mnt/onboard` and exposes it as a USB mass storage gadget. Verifies NickelMenu holds zero open file handles on `/mnt/onboard` (per NickelHook guidelines).
- **Procedure:**
  1. Connect Kobo via USB to a host PC and tap **Connect** on the device.
  2. Edit `/mnt/onboard/.adds/nm/config` from the host PC (add a new `dbg_toast` item).
  3. Safely eject the Kobo from the host PC and unplug.
  4. Open `NickelMenu` on the device and tap the newly added item.
- **Pass Criteria:**
  - Device cleanly enters and exits USB mass storage mode with no filesystem corruption or mount errors.
  - Newly added item appears in `NickelMenu` and displays its toast.

---

## Phase 2: Menu Injection Locations & Qt 6 UI Hooks

### UI-01: `main` Menu & Experimental Bottom Nav Customization
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** Exercises `_nm_menu_hook2` (`MainNavView`), `MainNavButton` 256-byte allocation, `NickelTouchMenu` 512-byte allocation, `MenuTextItem` 256-byte allocation, `SIGNAL(tapped(bool))` shim, popup positioning, and Qt 6 `QImage`/`QPixmap` scaling in `nm_menu_pixmap()`.
- **Config:**
  ```text
  experimental:menu_main_15505_label:NM Test
  experimental:menu_main_15505_icon:/mnt/onboard/.adds/test_icon.png
  menu_item:main:Item One:dbg_toast:One
  menu_item:main:Item Two:dbg_toast:Two
  ```
  *(Place the icon outside `/mnt/onboard/.adds/nm/`—otherwise NickelMenu will try to parse the PNG as a config file! Generate and push a small valid PNG to `/mnt/onboard/.adds/test_icon.png`: `python3 -c 'import struct,zlib; p=lambda t,d: struct.pack(">I",len(d))+t+d+struct.pack(">I",zlib.crc32(t+d)&0xffffffff); raw=b"".join(b"\x00"+b"\x00\x00\x00\xff"*32 for _ in range(32)); open("/tmp/test_icon.png","wb").write(b"\x89PNG\r\n\x1a\n"+p(b"IHDR",struct.pack(">IIBBBBB",32,32,8,6,0,0,0))+p(b"IDAT",zlib.compress(raw))+p(b"IEND",b""))' && ./tools/kobo-shell --push /tmp/test_icon.png /mnt/onboard/.adds/test_icon.png --json`, then reboot because `experimental:` options apply at `MainNavView` construction.)*
- **Procedure:**
  - Reboot via `./tools/kobo-shell "sync && reboot" || true`, tap **NM Test → Telnet** after boot, run `./tools/kobo-shell --wait 60 --json`, capture `./shots/ui01_nav_custom.png`.
  - Tap `NM Test`, capture `./shots/ui01_popup.png`.
  - Verify `/tmp/nm_menu.png` was cleaned up: `./tools/kobo-shell "test ! -e /tmp/nm_menu.png && echo CLEAN" --json`.
  - Remove `experimental:` lines from `/mnt/onboard/.adds/nm/config` before moving on.
- **Pass Criteria:**
  - Bottom nav tab displays label `NM Test` with the custom scaled icon, properly aligned.
  - Popup opens directly above the tab button with separators between items; tapping `Item One` triggers the toast and closes the menu.
  - Temporary `/tmp/nm_menu.png` is removed after load.

### UI-02: `reader` Menu Injection
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Exercises `_nm_menu_hook` matching translated `"Dictionary"` in `AbstractNickelMenuController::createMenuTextItem` and `QMenu::aboutToShow` injection inside an open book.
- **Config:**
  ```text
  menu_item:reader:Reader Toast:dbg_toast:Reader Menu OK
  ```
- **Procedure:**
  - Open any sideloaded EPUB/KEPUB book on the device.
  - Tap center of screen -> open the top-right overflow (`...`) menu.
  - Capture `./shots/ui02_reader_menu.png`.
  - Tap `Reader Toast` (chaining toast screenshot), check `logread`.
- **Pass Criteria:**
  - `Reader Toast` appears in the reader overflow menu with proper separator and font styling.
  - Tapping it shows `Reader Menu OK` toast and closes the menu without disturbing reading position.

### UI-03: `library` Menu Injection
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Exercises `_nm_menu_hook` matching `"Manage downloads"` in the "My Books" library overflow menu.
- **Config:**
  ```text
  menu_item:library:Library Toast:dbg_toast:Library Menu OK
  ```
- **Procedure:**
  - Navigate to **My Books**, open the overflow (`...`) menu in the filter bar.
  - Capture `./shots/ui03_library_menu.png`.
  - Tap `Library Toast` and capture `./shots/ui03_library_toast.png`.
- **Pass Criteria:**
  - `Library Toast` appears in the library menu and displays `Library Menu OK` toast when tapped.

### UI-04: `browser` Menu Injection
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Exercises `_nm_menu_hook` matching `"Keyboard"` in `N3BrowserSettingsMenuController` inside the Qt 6 web browser.
- **Config:**
  ```text
  menu_item:main:Open Browser:nickel_browser:
  menu_item:browser:Browser Toast:dbg_toast:Browser Menu OK
  menu_item:browser:Quit Browser:nickel_misc:home
  ```
- **Procedure:**
  - Tap `Open Browser` from `NickelMenu`.
  - Open the browser bottom-right menu (`...`), capture `./shots/ui04_browser_menu.png`.
  - Tap `Browser Toast` (verify toast), then re-open browser menu and tap `Quit Browser` (verify return to home screen, capture `./shots/ui04_after_quit.png`).
- **Pass Criteria:**
  - Both custom items appear in the browser menu.
  - `Browser Toast` fires; `Quit Browser` cleanly exits the non-modal browser back to Home.

### UI-05: `selection` & `selection_search` Menu Injection + Arg Transforms (High Risk on 6.0)
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** **High Qt 6 / 6.0 risk.** Directly exercises the newly ported 6.0 symbols (`SelectionMenuController::currentBookmark`, `Bookmark::getText`, `Bookmark::~Bookmark`, `SelectionMenuController::lookupWikipedia(QString const&)`) with an opaque 64-byte `Bookmark` stack buffer, plus Qt 6 `QStringView`/`capturedView` regex substitution in `_nm_selmenu_argtransform`. A struct size mismatch in `Bookmark` will corrupt the stack and crash Nickel.
- **Config:**
  ```text
  menu_item:selection:Show Selection:dbg_msg:Raw={1||} Low={1|aS|} URL={1|S|%}
  menu_item:selection:Shell Escape:cmd_output:2000:echo 'sel={1|S|$}'
  menu_item:selection_search:Custom Search:dbg_toast:Search: {1|A|}
  ```
- **Procedure:**
  1. Open a book and manually long-press + drag to select a multi-word phrase (ideally containing mixed case, spaces, and an apostrophe or punctuation).
  2. Capture `./shots/ui05_selection_menu.png`.
  3. Tap `Show Selection`, capture `./shots/ui05_selection_msg.png`.
  4. Select text again, tap `Shell Escape`, capture `./shots/ui05_selection_cmd.png`.
  5. Select text again, tap **Search** -> verify `Custom Search` appears in the search submenu, capture `./shots/ui05_selection_search.png`, tap it and verify toast.
  6. **Regression check:** Select a word, tap **Search** -> tap stock **Wikipedia** to confirm `_nm_menu_hook4` still forwards non-NM lookups to `WebSearchMixinBase::doWikipediaSearch` cleanly.
  7. Check `./tools/kobo-shell "logread | grep -E 'hook3|hook4|argtransform'"`.
- **Pass Criteria:**
  - Zero crashes or stack corruption when selecting text and invoking items.
  - `Show Selection` displays accurately transformed raw, lowercase/simplified, and URL-encoded text.
  - `Shell Escape` safely prints the selected text via `/bin/sh` without quoting errors.
  - `Custom Search` appears in the search submenu and fires with uppercase text.
  - Stock **Wikipedia** search continues to work normally.

---

## Phase 3: Core Actions — Diagnostics, Shell, Chains, & Generators

### ACT-01: Diagnostic Actions (`dbg_syslog`, `dbg_toast`, `dbg_msg`, `dbg_error`)
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Verifies Qt 6 `QString::fromUtf8` marshaling into `MainWindowController::toast` and `ConfirmationDialogFactory::showOKDialog`.
- **Config:**
  ```text
  menu_item:main:Diag Syslog:dbg_syslog:NM_TEST_SYSLOG_MARKER
  menu_item:main:Diag Toast:dbg_toast:NM Toast Check
  menu_item:main:Diag Msg:dbg_msg:NM Dialog Body
  menu_item:main:Diag Error:dbg_error:NM Expected Error
  ```
- **Procedure:**
  - Tap each item in turn.
  - For `Diag Syslog`: verify `./tools/kobo-shell "logread | grep NM_TEST_SYSLOG_MARKER" --json`.
  - For `Diag Toast`, `Diag Msg`, `Diag Error`: capture screenshots confirming the toast overlay and OK dialogs render cleanly.
- **Pass Criteria:**
  - Syslog contains `dbgsyslog: NM_TEST_SYSLOG_MARKER`.
  - Toast and OK dialogs display exact expected text with no crash or garbled encoding.

### ACT-02: Shell Execution (`cmd_spawn` & `cmd_output`)
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Exercises Qt 6 `QProcess::startDetached`, `QProcess::start`, `waitForFinished`, `MergedChannels`, and `Qt::convertFromPlainText` on device `/bin/sh`.
- **Config:**
  ```text
  menu_item:main:Spawn PID:cmd_spawn:touch /tmp/nm_spawn_ok
  menu_item:main:Spawn Quiet:cmd_spawn:quiet:touch /tmp/nm_spawn_quiet_ok
  menu_item:main:Output OK:cmd_output:2000:uname -a
  menu_item:main:Output Quiet:cmd_output:2000:quiet:touch /tmp/nm_out_quiet_ok
  menu_item:main:Output Fail:cmd_output:2000:exit 42
  menu_item:main:Output Timeout:cmd_output:500:sleep 2
  ```
- **Procedure:**
  - Tap each item and capture screenshots for `Spawn PID`, `Output OK`, `Output Fail`, and `Output Timeout`.
  - Verify side-effect files via Telnet:
    ```sh
    ./tools/kobo-shell "ls -la /tmp/nm_spawn_ok /tmp/nm_spawn_quiet_ok /tmp/nm_out_quiet_ok && rm -f /tmp/nm_spawn_ok /tmp/nm_spawn_quiet_ok /tmp/nm_out_quiet_ok" --json
    ```
- **Pass Criteria:**
  - `Spawn PID` shows PID toast and creates `/tmp/nm_spawn_ok`; `Spawn Quiet` creates `/tmp/nm_spawn_quiet_ok` with no toast.
  - `Output OK` shows an OK dialog containing the kernel `uname -a` output; `Output Quiet` creates file with no dialog.
  - `Output Fail` shows dialog `process exited with status 42`.
  - `Output Timeout` shows dialog `timed out` after ~500 ms without freezing Nickel.

### ACT-03: Action Chains (`chain_success`, `chain_failure`, `chain_always`, `skip`)
- **Mode:** `Automated (Telnet)`
- **Why Local Tests Are Insufficient:** Verifies end-to-end runtime execution of conditional chain branching and `skip` logic inside `nm_menu_item_do`.
- **Config:**
  ```text
  menu_item:main:Chain Test:cmd_output:1000:quiet:false
    chain_success:dbg_syslog:CHAIN_ERR_SHOULD_NOT_RUN
    chain_failure:dbg_syslog:CHAIN_FAIL_RAN
    chain_always:skip:1
    chain_always:dbg_syslog:CHAIN_SKIP_SHOULD_NOT_RUN
    chain_always:dbg_syslog:CHAIN_FINAL_RAN
  ```
- **Procedure:**
  - Tap `Chain Test`.
  - Check syslog via Telnet:
    ```sh
    ./tools/kobo-shell "logread | grep CHAIN_" --json
    ```
- **Pass Criteria:**
  - `CHAIN_FAIL_RAN` and `CHAIN_FINAL_RAN` appear in `logread`.
  - `CHAIN_ERR_SHOULD_NOT_RUN` and `CHAIN_SKIP_SHOULD_NOT_RUN` do **not** appear.

### ACT-04: Built-in Generators (`_test`, `_test_time`, and optional `kfmon`)
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Exercises dynamic item generation and 10-second timestamp refresh inside `generator_c.c` (modified for glibc `asprintf` checks in Qt 6 port).
- **Config:**
  ```text
  generator:main:_test:3
  generator:main:_test_time
  ```
- **Procedure:**
  - Open `NickelMenu`, capture `./shots/act04_gen1.png` (note the `HH:MM:SS` label).
  - Wait 12 seconds, re-open `NickelMenu`, capture `./shots/act04_gen2.png`.
  - Tap `Generated 1` and verify `Pressed` dialog.
  - *(Optional, only if KFMon is installed on the device)*: Add `generator:main:kfmon` and verify KFMon watches populate and launch.
- **Pass Criteria:**
  - `Generated 1`, `Generated 2`, `Generated 3` appear and show `Pressed` when tapped.
  - `_test_time` label updates to a newer timestamp after >10 seconds.

---

## Phase 4: Nickel Navigation, Browser, Extras, & Misc Actions

### NAV-01: `nickel_open` Views (`*NavMixin` & `MoreController`)
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Calls `alloca(512)` + placement `new QObject()` + `*NavMixin` constructors/destructors and `MoreController` (`::operator new(128)`) on Qt 6; any ABI or size change in Kobo 6.0 will segfault here.
- **Config:**
  ```text
  menu_item:main:Open All Books:nickel_open:library:all
  menu_item:main:Open Authors:nickel_open:library:authors
  menu_item:main:Open Series:nickel_open:library:series
  menu_item:main:Open Collections:nickel_open:library:shelves
  menu_item:main:Open Stats:nickel_open:reading_life:stats
  menu_item:main:Open Search:nickel_open:store:search
  menu_item:main:Open Dropbox:nickel_open:library:dropbox
  menu_item:main:Open GDrive:nickel_open:library:gdrive
  ```
- **Procedure:**
  - Tap each item, wait 1–2s, capture a screenshot (`./shots/nav01_<view>.png`), and check `./tools/kobo-shell "pidof nickel" --json` to confirm Nickel stayed alive.
- **Pass Criteria:**
  - Each view opens the expected Kobo screen cleanly with zero crashes. (Dropbox/GDrive may show sign-in/setup screen if not linked; that is a pass as long as `MoreController` does not crash.)

### NAV-02: `nickel_browser` (Modal, URL, & CSS Injection — High Risk on 6.0)
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** **High 6.0 risk.** Switched to the new 4-argument 6.0 overload `BrowserWorkflowManager::openBrowser(bool, QUrl const&, QString const&, bool)` with heap-allocated `BrowserWorkflowManager`, `QUrl`, and `QString`.
- **Config:**
  ```text
  menu_item:main:Browser Modal Home:nickel_browser:modal
  menu_item:main:Browser Modal URL:nickel_browser:modal:https://example.com
  menu_item:main:Browser Modal CSS:nickel_browser:modal:https://example.com body{background:#000 !important;color:#fff !important;}
  ```
- **Preconditions:** Wi-Fi connected (for URL/CSS cases).
- **Procedure:**
  - Tap `Browser Modal Home`, capture `./shots/nav02_modal_home.png`, close modal.
  - Tap `Browser Modal URL`, wait for page load, capture `./shots/nav02_modal_url.png`, close modal.
  - Tap `Browser Modal CSS`, wait for page load, capture `./shots/nav02_modal_css.png`, close modal.
- **Pass Criteria:**
  - Modal browser opens with a close button (X) and does not crash.
  - `example.com` loads cleanly.
  - CSS-injected page renders with inverted black background / white text, proving the 3rd `QString*` CSS parameter and 4th `bool` parameter match 6.0's ABI.

### NAV-03: `nickel_extras` Graceful Unsupported Error on 6.0
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** Verifies that legacy configs using `nickel_extras` fail gracefully on 6.0 (where `ExtrasPluginLoader` was removed) instead of crashing.
- **Config:**
  ```text
  menu_item:main:Extras Test:nickel_extras:sketch_pad
  ```
- **Procedure:**
  - Tap `Extras Test` and capture `./shots/nav03_extras_err.png`.
- **Pass Criteria:**
  - OK dialog displays `nickel_extras is not supported on firmware 6.0+` and Nickel remains stable.

### NAV-04: `nickel_misc` (`home`, `rescan_books`, `rescan_books_full`, `force_usb_connection`)
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** Exercises `MainNavController::home`, `PlugWorkflowManager` (`sync`, `onCancelAndConnect`, `unplugged`), and `/tmp/nickel-hardware-status` IPC pipe.
- **Config:**
  ```text
  menu_item:library:Go Home:nickel_misc:home
  menu_item:main:Rescan Books:nickel_misc:rescan_books
  menu_item:main:Rescan Full:nickel_misc:rescan_books_full
  menu_item:main:Force USB:nickel_misc:force_usb_connection
  ```
- **Procedure:**
  - From **My Books**, tap `Go Home` -> verify screenshot returns to Home screen.
  - Push a test `.epub` to `/mnt/onboard/nm_rescan_test.epub` via `./tools/kobo-shell --push`, tap `Rescan Books`, capture screenshot / check `logread` for import activity.
  - Tap `Rescan Full`, verify import cycle completes without hanging or corrupting `/mnt/onboard`.
  - Tap `Force USB` (while USB is connected) -> verify the "Computer detected" USB connection dialog appears; capture `./shots/nav04_usb_dialog.png`, tap **Cancel**.
  - Cleanup `/mnt/onboard/nm_rescan_test.epub`.
- **Pass Criteria:**
  - All 4 actions execute without crashing Nickel; `Rescan Books` imports the sideloaded book; `Force USB` triggers the USB prompt.

---

## Phase 5: Settings, Display, Orientation, & Screenshot (High-Risk ABI & Hardware)

### SET-01: `nickel_setting` Vtable-Patched Settings (High Risk on Qt 6)
- **Mode:** `Automated (Telnet + Screenshot)`
- **Why Local Tests Are Insufficient:** **High Qt 6 / compiler ABI risk.** `nickel_setting` manually overwrites the C++ vtable pointer (`vtable_ptr(settings) = vtable_target(...)`) for `FeatureSettings`, `ReadingSettings`, `PowerSettings`, and `DevSettings`. Any change in GCC/Qt 6 vtable layout or `Settings` size (>128 bytes) will fail or crash at runtime.
- **Config:**
  ```text
  menu_item:reader:Dark Mode Toggle:nickel_setting:toggle:dark_mode
  menu_item:main:Invert Toggle:nickel_setting:toggle:invert
  menu_item:main:Screenshots Toggle:nickel_setting:toggle:screenshots
  menu_item:main:Lockscreen Toggle:nickel_setting:toggle:lockscreen
  menu_item:main:Force WiFi Toggle:nickel_setting:toggle:force_wifi
  menu_item:main:Auto USB Toggle:nickel_setting:toggle:auto_usb_gadget
  ```
- **Procedure:**
  1. Inspect `/mnt/onboard/.kobo/Kobo/Kobo eReader.conf` before running:
     ```sh
     ./tools/kobo-shell "grep -E 'InvertScreen|DarkMode|UnlockEnabled|Screenshots|ForceWifiOn|AutoUsbGadget' '/mnt/onboard/.kobo/Kobo/Kobo eReader.conf'"
     ```
  2. Open a book -> tap `Dark Mode Toggle` -> capture `./shots/set01_dark_on.png` -> tap again -> capture `./shots/set01_dark_off.png` (verifies immediate `ReadingView` `QShowEvent` refresh!).
  3. On Home screen, tap `Screenshots Toggle`, `Lockscreen Toggle`, `Force WiFi Toggle`, `Auto USB Toggle`, and `Invert Toggle` (then toggle each back to restore original state—especially `Lockscreen Toggle` before sleeping/rebooting).
  4. Re-check `Kobo eReader.conf` via Telnet after each toggle to confirm values flipped in persisted config.
- **Pass Criteria:**
  - Zero `unexpected vtable layout` or `failed to set setting` errors.
  - `Dark Mode Toggle` visibly switches the open `ReadingView` between light and dark immediately (confirmed in screenshots).
  - Non-visual settings (`screenshots`, `lockscreen`, `force_wifi`, `auto_usb_gadget`) display `enabled/disabled <setting>` toasts and update `Kobo eReader.conf`.

### SET-02: `nickel_screenshot:capture` (High Risk on Qt 6)
- **Mode:** `Automated (Telnet)`
- **Why Local Tests Are Insufficient:** Calls `Nickel3Application::notify` with synthesized Qt 6 `QKeyEvent(QEvent::KeyPress/KeyRelease, Qt::Key_Escape)` while temporarily flipping `FeatureSettings.Screenshots` and restoring it.
- **Config:**
  ```text
  menu_item:main:Take Screenshot:nickel_screenshot:capture
  ```
- **Procedure:**
  1. Temporarily set `Screenshots=false` (e.g., via `nickel_setting:disable:screenshots` from `SET-01`) and note existing PNGs in `/mnt/onboard/`:
     ```sh
     ./tools/kobo-shell "ls -la /mnt/onboard/screen_*.png 2>/dev/null || true"
     ```
  2. Tap `Take Screenshot`.
  3. Wait 2s and verify via Telnet:
     ```sh
     ./tools/kobo-shell "ls -la /mnt/onboard/screen_*.png"
     ./tools/kobo-shell "grep -i Screenshots '/mnt/onboard/.kobo/Kobo/Kobo eReader.conf'"
     ```
  4. Pull the generated PNG to the host (`./tools/kobo-shell --pull`) and inspect it, then re-enable `Screenshots=true` (via `nickel_setting:enable:screenshots`) before continuing to `SET-03`.
- **Pass Criteria:**
  - A new valid PNG screenshot appears in `/mnt/onboard/`.
  - `Screenshots` setting in `Kobo eReader.conf` is restored to `false`.
  - Device does **not** go to sleep (Escape key was handled as screenshot, not power button).

### SET-03: `nickel_orientation` (High Risk on Qt 6)
- **Mode:** `Automated (Telnet + Screenshot)` *(plus optional Manual accelerometer check)*
- **Why Local Tests Are Insufficient:** **High Qt 6 risk.** Qt 5's `QScreen::setOrientationUpdateMask` was removed in the Qt 6 port, and this action calls private Qt 6 QPA symbol `QWindowSystemInterface::handleScreenOrientationChange` plus `ApplicationSettings::setLockedOrientation`.
- **Preconditions:** On devices without an orientation sensor (or to test landscape on Home), set `ForceAllowLandscape=true` under `[DeveloperSettings]` in `Kobo eReader.conf` (or test inside `ReadingView` on a device with an orientation sensor).
- **Config:**
  ```text
  menu_item:reader:Orient Landscape:nickel_orientation:landscape
  menu_item:reader:Orient Inv Landscape:nickel_orientation:inverted_landscape
  menu_item:reader:Orient Portrait:nickel_orientation:portrait
  menu_item:reader:Orient Invert:nickel_orientation:invert
  menu_item:reader:Orient Swap:nickel_orientation:swap
  ```
- **Procedure:**
  - Open a book, tap each orientation item in sequence, and capture a screenshot after each (`./shots/set03_<mode>.png`).
  - **Agent coordinate note:** `.env` calibration is in portrait orientation. Once the screen rotates to `landscape` / `inverted_landscape` / `inverted_portrait`, screenshot pixel coordinates rotate relative to the physical touch panel. Either map rotated screenshot coordinates back to portrait before calling `tools/kobo-touch`, or pause for manual taps during the rotated states and always finish on `Orient Portrait` so `.env` coordinates match again.
  - Verify `LockedOrientation` updates in `Kobo eReader.conf` via Telnet.
  - **Manual sub-check (devices with orientation sensor):** Physically rotate the device after locking orientation and verify the sensor respects the locked orientation.
- **Pass Criteria:**
  - Each action visibly rotates the display to the expected orientation (confirmed via screenshots) with zero crashes.
  - `invert` flips 180°; `swap` toggles between portrait and landscape.

---

## Phase 6: Hardware Radios, Power Management, & In-App Uninstall

### HW-01: `nickel_wifi` (`disable`, `enable`, `toggle`, `autoconnect`, `autoconnect_silent`)
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** Requires real Wi-Fi hardware and `WirelessWorkflowManager` runtime state. *(Note: disabling Wi-Fi temporarily drops Telnet until Wi-Fi is re-enabled on-device.)*
- **Config:**
  ```text
  menu_item:main:WiFi Disable:nickel_wifi:disable
  menu_item:main:WiFi Enable:nickel_wifi:enable
  menu_item:main:WiFi Toggle:nickel_wifi:toggle
  menu_item:main:WiFi Autoconnect:nickel_wifi:autoconnect
  menu_item:main:WiFi Silent:nickel_wifi:autoconnect_silent
  ```
- **Procedure:**
  - Tap `WiFi Disable` -> observe Wi-Fi icon turns off (and Telnet temporarily disconnects).
  - Manually tap `WiFi Enable` and `WiFi Autoconnect` on-device -> wait 10s, run `./tools/kobo-shell --wait 30 --json`, and verify IP address (`./tools/kobo-shell "ip addr show"`).
  - Tap `WiFi Toggle` twice (or re-enable) and `WiFi Silent`, verifying no errors in `./tools/kobo-shell "logread | grep -i -E 'wifi|wireless|NickelMenu'"`.
- **Pass Criteria:**
  - Radio state transitions match each action; device reconnects to known Wi-Fi network and Telnet returns without crashes.

### HW-02: `nickel_bluetooth` (High Risk on 6.0)
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** **High 6.0 risk.** Completely rewritten for 6.0 to call `ServiceLocator::sharedInstance` (returning `std::shared_ptr`), `ServiceLocator::getService<IBluetoothService>` (returning `QSharedPointer`), `BluetoothService::requestTurnOn`, and `BluetoothService::turnOff`. Any smart-pointer ABI mismatch between toolchain and `libnickel` will crash or leak. *(Only applicable on Kobo models with Bluetooth hardware.)*
- **Config:**
  ```text
  menu_item:main:BT Check:nickel_bluetooth:check
  menu_item:main:BT Enable:nickel_bluetooth:enable
  menu_item:main:BT Scan:nickel_bluetooth:scan
  menu_item:main:BT Disable:nickel_bluetooth:disable
  menu_item:main:BT Toggle:nickel_bluetooth:toggle
  ```
- **Procedure:**
  1. Tap `BT Check` -> capture screenshot of toast (`Bluetooth is off.` or `on.`).
  2. Tap `BT Enable` -> capture screenshot (`Bluetooth turned on.`), wait 3s, check `hciconfig` / `bluetoothctl show` / `ps` via Telnet and tap `BT Check` again (must report `on`).
  3. Tap `BT Scan` -> capture screenshot (`Bluetooth scan initiated.`), check `logread`.
  4. Tap `BT Disable` -> capture screenshot (`Bluetooth turned off.`), wait 3s, tap `BT Check` (must report `off`).
  5. Tap `BT Toggle` twice to verify on -> off transition.
  6. **Manual sub-check:** Confirm a nearby Bluetooth audio device or page-turner can actually see/connect after `BT Enable`.
- **Pass Criteria:**
  - All 5 actions succeed with accurate status toasts, real Bluetooth controller state changes confirmed via Telnet, and zero crashes/segfaults.

### HW-03: `power` Actions (`sleep`, `reboot`, `shutdown`)
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** Exercises real `N3PowerWorkflowManager` hardware power states (`requestSleep`, `reboot`, `powerOff`).
- **Config:**
  ```text
  menu_item:main:Power Sleep:power:sleep
  menu_item:main:Power Reboot:power:reboot
  menu_item:main:Power Shutdown:power:shutdown
  ```
- **Procedure:**
  1. **Sleep (Manual verification):** First disable `Screenshots=false` (so the power button wakes normally instead of capturing a screenshot). Tap `Power Sleep`. Observe device enters sleep screen and frontlight turns off. Physically press power button to wake and confirm Nickel resumes cleanly.
  2. **Reboot:** Tap `Power Reboot`. Confirm `Rebooting...` toast, let device reboot, tap **NickelMenu → Telnet**, run `./tools/kobo-shell --wait 60 --json`, and confirm NickelMenu is intact.
  3. **Shutdown (Manual verification):** Tap `Power Shutdown`. Confirm `Shutting down...` toast, device powers off completely (frontlight off, Telnet disconnects). Physically press power button to boot back up, then tap **NickelMenu → Telnet**.
- **Pass Criteria:**
  - Each power state transition completes cleanly with no filesystem corruption or Nickel crash.

### HW-04: Built-in `uninstall` Action
- **Mode:** `Semi-Automated (Telnet + Manual UI/HW)`
- **Why Local Tests Are Insufficient:** Tests the in-app `uninstall` action (`src/action_c.c`), which directly calls `remove("/usr/local/Kobo/imageformats/libnm.so")` and invokes `power:reboot` (distinct from the boot-time `uninstall` flag tested in `kfw` and FS-06).
- **Config:**
  ```text
  menu_item:main:Uninstall NM:uninstall:
  ```
- **Procedure:**
  - Tap `Uninstall NM`.
  - Observe the device reboot automatically into stock UI with **no** `NickelMenu` tab.
  - Restore `Screenshots=false` (or copy `./backups/Kobo eReader.conf.bak` back over USB) to leave the device in its original stock state.
- **Pass Criteria:**
  - Device reboots automatically into stock Nickel without `NickelMenu`.

### Post-Run Device Cleanup & Restore (Required After `HW-04`)
Because `HW-04` uninstalls NickelMenu (stopping Telnet) and `NAV-04` (`rescan_books`) or reboots may have imported `screen_*.png` files into Kobo's library database (**My Books**), perform this final USB cleanup pass to leave the device in its exact pre-test stock state:

1. Connect the Kobo via USB, tap **Connect**, and mount it on the host (e.g. `/run/media/$USER/KOBOeReader`).
2. Restore the untouched stock `Kobo eReader.conf` backup (which cleanly resets `Screenshots=false`, `ForceWifiOn=false`, `lockedOrientation`, `DarkMode`, `AutoUsbGadget`, `UnlockEnabled`, and `InvertScreen`):
   ```sh
   KOBO_MNT="/run/media/$USER/KOBOeReader"
   cp "./backups/Kobo eReader.conf.bak" "$KOBO_MNT/.kobo/Kobo/Kobo eReader.conf"
   ```
3. Delete all remaining screenshots and temporary test files from the device:
   ```sh
   rm -f "$KOBO_MNT"/screen_*.png "$KOBO_MNT/.adds/nm/config" "$KOBO_MNT/.adds/test_icon.png"
   sync
   ```
   *(Optional: remove `$KOBO_MNT/.adds/nm` completely if you do not plan to reinstall NickelMenu.)*
4. Safely eject and unplug the Kobo. Kobo's automatic post-USB content scan will detect the deleted `screen_*.png` files and purge them from **My Books**.

---

## Execution Checklist & Summary Matrix

| ID | Phase | Test Case | Mode | Qt 6 / 6.0 Risk | Status |
|---|---|---|---|---|---|
| **FS-01** | 0 - Safety Gate | Root Telnet shell, R/W access, & pre-test backups | Automated (Telnet) | Gate | [ ] |
| **FS-02** | 0 - Safety Gate | Reboot persistence & Telnet restart | Semi-Automated (Telnet + Manual UI/HW) | Gate | [ ] |
| **FS-03** | 0 - Safety Gate | Screenshot & touch calibration baseline (`.env`) | Automated (Telnet + Screenshot) | Gate | [ ] |
| **FS-04** | 0 - Safety Gate | In-place `Kobo.tgz` update & failsafe arm/disarm | Semi-Automated (Telnet + Manual UI/HW) | High | [ ] |
| **FS-05** | 0 - Safety Gate | Failsafe parking on early power-off | **Manual** | High | [ ] |
| **FS-06** | 0 - Safety Gate | `uninstall` flag failsafe | Semi-Automated (Telnet + Manual UI/HW) | Medium | [ ] |
| **FS-07** | 0 - Safety Gate | Emergency manual Telnet removal drill | Semi-Automated (Telnet + Manual UI/HW) | Gate | [ ] |
| **FS-08** | 0 - Safety Gate | Pre-execution safety & blast-radius review | Automated (Telnet) | Gate | [ ] |
| **CFG-01** | 1 - Lifecycle | Runtime `res/doc` provisioning & default menu | Semi-Automated (Telnet + Manual UI/HW) | Medium | [ ] |
| **CFG-02** | 1 - Lifecycle | Dynamic config hot-reload (no reboot) | Automated (Telnet + Screenshot) | Medium | [ ] |
| **CFG-03** | 1 - Lifecycle | Malformed config error dialog | Automated (Telnet + Screenshot) | Low | [ ] |
| **CFG-04** | 1 - Lifecycle | USB mass storage unmount/remount safety | **Manual** | Medium | [ ] |
| **UI-01** | 2 - Menus | `main` bottom nav + experimental icon/label | Semi-Automated (Telnet + Manual UI/HW) | High | [ ] |
| **UI-02** | 2 - Menus | `reader` overflow menu injection | Automated (Telnet + Screenshot) | Medium | [ ] |
| **UI-03** | 2 - Menus | `library` filter bar menu injection | Automated (Telnet + Screenshot) | Medium | [ ] |
| **UI-04** | 2 - Menus | `browser` menu injection & quit | Automated (Telnet + Screenshot) | Medium | [ ] |
| **UI-05** | 2 - Menus | `selection` & `selection_search` + argtransform | Semi-Automated (Telnet + Manual UI/HW) | **Critical** | [ ] |
| **ACT-01** | 3 - Core Actions | `dbg_syslog`, `dbg_toast`, `dbg_msg`, `dbg_error` | Automated (Telnet + Screenshot) | Low | [ ] |
| **ACT-02** | 3 - Core Actions | `cmd_spawn` & `cmd_output` (`QProcess`) | Automated (Telnet + Screenshot) | Medium | [ ] |
| **ACT-03** | 3 - Core Actions | Action chains & `skip` | Automated (Telnet) | Low | [ ] |
| **ACT-04** | 3 - Core Actions | Generators (`_test`, `_test_time`, opt. `kfmon`) | Automated (Telnet + Screenshot) | Low | [ ] |
| **NAV-01** | 4 - Navigation | `nickel_open` (`*NavMixin` & `MoreController`) | Automated (Telnet + Screenshot) | High | [ ] |
| **NAV-02** | 4 - Navigation | `nickel_browser` (modal, URL, CSS) | Automated (Telnet + Screenshot) | **Critical** | [ ] |
| **NAV-03** | 4 - Navigation | `nickel_extras` unsupported error on 6.0 | Automated (Telnet + Screenshot) | Low | [ ] |
| **NAV-04** | 4 - Navigation | `nickel_misc` (`home`, `rescan_books*`, `force_usb`) | Semi-Automated (Telnet + Manual UI/HW) | Medium | [ ] |
| **SET-01** | 5 - Settings/UI | `nickel_setting` vtable-patched settings | Automated (Telnet + Screenshot) | **Critical** | [ ] |
| **SET-02** | 5 - Settings/UI | `nickel_screenshot:capture` | Automated (Telnet) | High | [ ] |
| **SET-03** | 5 - Settings/UI | `nickel_orientation` | Automated (Telnet + Screenshot) | **Critical** | [ ] |
| **HW-01** | 6 - Hardware | `nickel_wifi` actions | Semi-Automated (Telnet + Manual UI/HW) | Medium | [ ] |
| **HW-02** | 6 - Hardware | `nickel_bluetooth` (6.0 `ServiceLocator`) | Semi-Automated (Telnet + Manual UI/HW) | **Critical** | [ ] |
| **HW-03** | 6 - Hardware | `power` (`sleep`, `reboot`, `shutdown`) | Semi-Automated (Telnet + Manual UI/HW) | Medium | [ ] |
| **HW-04** | 6 - Hardware | In-app `uninstall` action | Semi-Automated (Telnet + Manual UI/HW) | Medium | [ ] |
