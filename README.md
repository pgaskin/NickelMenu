<h1 align="center">NickelMenu</h1>

The easiest way to launch custom scripts, change hidden settings, and run actions on Kobo eReaders.

See the [website](https://pgaskin.net/NickelMenu) and [thread on MobileRead](https://mobileread.com/forums/showthread.php?t=329525) for screenshots and more details.

This branch targets **Kobo OS 6.0 (Qt 6.5.2)**. For firmware 4.x, use an earlier release.

## Installation
You can download pre-built packages of the latest stable release from the [releases](https://github.com/pgaskin/NickelMenu/releases) page, or you can find bleeding-edge builds of each commit from [here](https://github.com/pgaskin/NickelMenu/actions).

After you download the package, copy `Kobo.tgz` into the `.kobo` folder of your eReader, then eject it.

After it installs, NickelMenu automatically writes its reference documentation to `.adds/nm/doc` (also readable [here](./res/doc)) and adds a `NickelMenu` entry with further instructions.

To uninstall NickelMenu, just create a new file named `uninstall` in `.adds/nm/`, or trigger the failsafe mechanism by immediately powering off the Kobo after it starts booting.

Most errors, if any, will be displayed as a menu item in the main menu. If no new menu entries appear here after a reboot, try reinstalling NickelMenu. If that still doesn't work, connect over telnet or SSH and check syslog.

## Compiling

NickelMenu for Kobo OS 6.0 is compiled with [`kobuild:nickel-qt6`](https://github.com/nicoverbruggen/kobuild). To compile `Kobo.tgz` with Docker/Podman:

```sh
docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/work" -w /work \
  ghcr.io/nicoverbruggen/kobuild:nickel-qt6 \
  make VERSION="$(git describe --tags --always --dirty)" all strip kobo
```

## Integration Testing

See [`test/kfw/README.md`](./test/kfw/README.md) for running the `kfw` emulator integration test suite on Kobo OS 6.0.

<!-- TODO: a lot more stuff -->
