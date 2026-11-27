# NickelMenu `kfw` Integration Test Suite (Kobo OS 6.0)

This directory contains an end-to-end integration test suite for NickelMenu on
Kobo OS 6.0 (Qt 6.5.2), powered by
[`wolffshots/kfw`](https://github.com/wolffshots/kfw).

## Prerequisites

1. Build the Qt 6 `Kobo.tgz` package:

   ```sh
   docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/work" -w /work \
     ghcr.io/nicoverbruggen/kobuild:nickel-qt6 \
     make VERSION=v0.6.0 clean all strip kobo
   ```

2. Build `kfw` and run `./kfw sync` once in your local `kfw` checkout to index
   the target 6.0 firmware and rootfs image.

> **Note:** Per Kobo Terms of Use and `kfw` guidelines, never schedule
> `kfw sync` on an automated cron job. Run `kfw sync` manually when preparing
> local or manual `workflow_dispatch` test runs.

## Running

```sh
KFW=/path/to/kfw/kfw FAT=1 sh test/kfw/integration-test.sh
```

### Environment Variables

| Variable | Default | Description |
|---|---|---|
| `KFW` | `kfw` | Path to the `kfw` executable (run inside its repo directory). |
| `PKG` | `<repo>/Kobo.tgz` | Path to the Qt 6 `Kobo.tgz` package. |
| `FW` | `6.0.279225` | Indexed 6.0 firmware version. |
| `ID` | `nm-qt6` | `kfw vm` container name. |
| `FAT` | `0` | Set to `1` to emulate the user partition as a FAT32 disk image (`-fat`). |

## What Is Verified

1. **`kfw test -fw 6.0.279225`** on `Kobo.tgz` (ABI, glibc/libstdc++, Qt 6.5
   metadata, zero `dev` warnings).
2. **`kfw check -qt 6`** on `src/` confirming zero missing `libnickel` symbols
   on 6.0.
3. **Clean 6.0 boot (`FAT=1`)**: `libnm.so` extraction and failsafe disarm,
   runtime provisioning of `/mnt/onboard/.adds/nm/doc` matching `res/doc`,
   parsing of `test/kfw/fixtures/config`, reboot persistence, screenshot capture,
   in-place `Kobo.tgz` update, and clean removal of `libnm.so` on uninstall.
