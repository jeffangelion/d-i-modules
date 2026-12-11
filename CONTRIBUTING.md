# Contributing

The repository contains several independent debian-installer udebs. Small,
focused changes are preferred; a change to one module should not require a
change to the others. New modules are added as a new top-level directory
with its own `debian/` source package.

## Reporting issues

Use the issue forms:

- **Bug report** — the installer or the installed system misbehaves;
- **Feature request** — an improvement for an existing module;
- **New module** — a proposal for another installer component.

Please include the module version, the Debian installer version, the firmware
mode (UEFI or BIOS/Legacy) and the relevant installer log lines.

## Project layout

```text
<module>/            one source package per module
tools/               ISO injection and validation script
test/unit/           shell tests for the module helpers
test/static/         udeb, template, hook and syntax checks
.github/workflows/   CI and release workflows
```

The current modules are `netcfg-lag` and `esp-raid`; additional modules use
the same top-level layout.

Each package is a normal Debian source package:

```text
<pkg>/debian/control        package metadata, dependencies, menu item
<pkg>/debian/changelog      version and history
<pkg>/debian/templates      debconf questions
<pkg>/debian/config         debconf configuration script
<pkg>/debian/postinst       installer-side postinst
<pkg>/debian/isinstallable  menu visibility
<pkg>/debian/finish-install finish-install hook, if needed
<pkg>/debian/rules          build rules
<pkg>/scripts/lib.sh        shared helpers
```

## Build

```sh
sudo apt install build-essential debhelper po-debconf dpkg-dev
make
```

The resulting `<module>_*.udeb` files are written to the repository root. To
build a single package:

```sh
cd netcfg-lag && dpkg-buildpackage -b -us -uc
```

## Tests

```sh
make test          # unit + static
make test-unit
make test-static
```

The tests do not need root, KVM or real hardware. CI also runs
`lintian --fail-on error` on the generated `.changes` files. If `bsdtar` and
`xorriso` are available, an ISO can be checked without modifying it:

```sh
TEST_ISO=debian-13.8.0-amd64-netinst.iso make test-static
```

CI builds and tests on Debian 12 and 13. Debian 11 (bullseye) is archived
and is not part of the regular matrix; older releases are not supported
because they do not provide the required debhelper compatibility level.

A change that affects the debconf flow, the target configuration or the
installer menu should be tested in a real or virtual machine before a release.
LACP needs a switch or a lab peer that speaks LACP; active-backup can be
tested with two links on the same bridge.

## Coding conventions

- Use POSIX `sh` in maintainer scripts and helpers unless bash is required.
- Keep debconf questions under the module namespace (`<module>/*`).
- Always provide `<Go Back>` where the debconf flow has several steps.
- Do not call `db_stop` in udeb maintainer scripts.
- Do not modify EFI NVRAM entries from `esp-raid`.
- Do not install packages or run `grub-install` unless the module explicitly
  requires it and the target files are present.
- Declare target `.deb` packages in `XB-Installer-Target-Packages`. Use
  `XB-Installer-Requires-EFI` and `XB-Installer-Target-Architectures` for
  module-specific ISO or architecture requirements. The ISO tool reads the
  corresponding `Installer-*` fields from the built udeb instead of
  hardcoding module names.
- Lintian does not know the custom `Installer-*` fields. Add a
  `debian/<module>.lintian-overrides` and install it into
  `/usr/share/lintian/overrides/<module>` from `debian/rules`, because
  `dh_lintian` skips udebs.
- Write files under `/target`, not in a manually entered `chroot`.
- Remove generated files from the working tree before committing; build
  artifacts are ignored by `.gitignore`.

## Commits and pull requests

- Keep commits focused and use `type(scope): summary` messages, for example
  `fix(esp-raid): drop duplicate /boot/efi entries`.
- Update the affected `debian/changelog` in the same commit as the code
  change.
- Mention the tested Debian versions and firmware mode in the pull request.
- Do not add CI that requires self-hosted runners, root, KVM or external
  hardware. The public CI is intentionally limited to unit and static tests.

## Releases

The modules are released separately with tags such as:

```text
netcfg-lag-v1.0.0
esp-raid-v1.0.0
```

The tag format is `<module>-v<version>`, and the version must match
`debian/changelog`. The release workflow builds only the tagged package,
runs the unit/static tests and lintian, writes a `.sha256` file and publishes
the udeb as a GitHub release. The release body comes from the latest
`debian/changelog` entry, so keep that entry descriptive and module-specific.

## License

Contributions are accepted under GPL-2 or later. See `LICENSE` and the
per-package `debian/copyright` files.
