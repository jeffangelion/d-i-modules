# d-i-modules

A collection of independent udeb components for the Debian Installer, kept
in one repository. Current modules:

- **netcfg-lag** — creates a Linux bonding interface (LAG) before `netcfg`,
  so the installer can use it for DHCP or static configuration.
- **esp-raid** — mirrors the EFI system partitions into an mdadm RAID1 array
  at the end of the installation.

The modules are architecture-independent udebs and are primarily intended
for amd64 UEFI systems. CI builds them on Debian 12 (bookworm) and Debian 13
(trixie). Debian 11 (bullseye) is archived and is not part of the regular
CI matrix; older releases are not supported.

## Build

Build dependencies:

```sh
sudo apt install build-essential debhelper po-debconf dpkg-dev
```

Build all modules:

```sh
make
```

The resulting files are written to the repository root:

```text
netcfg-lag_1.0.0_all.udeb
esp-raid_1.0.0_all.udeb
```

Build one package:

```sh
cd netcfg-lag && dpkg-buildpackage -b -us -uc
cd esp-raid     && dpkg-buildpackage -b -us -uc
```

## Tests

```sh
make test          # unit + static
make test-unit
make test-static
```

The tests need no root, KVM or external hardware. They cover the shell
helpers, debconf value parsing, udeb packaging, template and hook structure,
and optionally ISO compatibility (`TEST_ISO=... make test-static`). CI also
runs `lintian --fail-on error` on the generated `.changes` files. See
[test/README.md](test/README.md).

## Adding the udebs to an installer ISO

The modules are normal udebs. They can be added to a d-i ISO build
(`debian-cd`, `simple-cdd`, `build/pkg-lists/*`) or injected into an
existing ISO:

```sh
tools/add-udebs-to-iso.sh \
  --input debian-13-amd64-netinst.iso \
  --udebs "netcfg-lag_1.0.0_all.udeb esp-raid_1.0.0_all.udeb" \
  --output debian-13-amd64-netinst-modules.iso \
  --print-preseed
```

The tool validates the ISO, architecture, udeb dependencies and the target
packages declared by the modules in `XB-Installer-Target-Packages`
(`Installer-Target-Packages` in the built udeb; `ifenslave` for netcfg-lag,
`mdadm` for esp-raid). It also honors `XB-Installer-Requires-EFI` and
`XB-Installer-Target-Architectures` (stored without the `XB-` prefix in the
udeb), so adding a module does not require changing the tool. Use
`--target-package` for additional target packages that are not declared by
a udeb.

The tool updates the `debian-installer` index, `Release` and `md5sum.txt`,
and does not modify the initrd.

To load the components automatically, add to the preseed:

```text
d-i anna/choose_modules string netcfg-lag esp-raid
```

### Target packages and offline installs

`netcfg-lag` installs `ifenslave` into the target; `esp-raid` requires
`mdadm`. Both are declared in `XB-Installer-Target-Packages`, so the ISO
tool checks them automatically. These target packages must be available to
the target's apt. A netinst ISO still needs a Debian mirror for the base
system. For a fully offline install use DVD-1 or a local repository
containing the required target packages.

## netcfg-lag

Installer menu item **1750**, between `ethdetect` (1700) and `netcfg`
(1800).

Features:

- interface multiselect with name, MAC, driver and `UP`/`DOWN` state;
- `802.3ad`, `active-backup` and the other Linux bonding modes;
- primary interface selection for `active-backup`;
- transmit hash policy for `802.3ad` (`layer2+3` by default, `layer3+4`
  optional);
- `<Go Back>` on every question;
- keeps the bond members up during the installer session;
- writes the persistent ifupdown configuration into the target and installs
  `ifenslave`.

Preseed example:

```text
d-i netcfg-lag/enable boolean true
d-i netcfg-lag/slaves multiselect eth0, eth1
d-i netcfg-lag/mode select 802.3ad
d-i netcfg-lag/hash_policy select layer2+3
d-i netcfg-lag/name string bond0
```

For `active-backup`:

```text
d-i netcfg-lag/primary select eth1
```

Known limitations:

- exactly one bond per installation;
- the target must use ifupdown; with NetworkManager the
  `/etc/network/interfaces` bond configuration is ignored;
- `802.3ad` requires matching LACP configuration on the switch;
- `active-backup` fails over on link loss, not on a failed DHCP exchange.
  Use `primary` if the ports are on different VLANs.

## esp-raid

Installer menu item **7500**, after the bootloader step.

Features:

- explicit multiselect of ESPs (parent disk and size are shown);
- validates at least two ESPs of equal size on distinct disks;
- creates an mdadm RAID1 with metadata 1.0, using the first free md device;
- restores the ESP contents, updates `/etc/fstab` and
  `/etc/mdadm/mdadm.conf`, regenerates the initramfs;
- re-runs `grub-install` on the md-backed ESP with `--no-nvram
  --force-extra-removable` when GRUB is installed;
- does not create, modify or delete EFI NVRAM entries.

The module depends on the virtual `bootable-system` package, so selecting it
before the bootloader step makes main-menu ask to run the bootloader step
first.

Preseed example:

```text
d-i esp-raid/enable boolean true
d-i esp-raid/devices multiselect /dev/sda1, /dev/sdb1
```

ESP layout requirements:

- at least two ESPs;
- equal size (within 1 MiB);
- on different disks;
- created in partman before the module runs.

Known limitations:

- UEFI only (the menu item is hidden in BIOS/Legacy/CSM);
- GRUB only; systemd-boot is not supported yet;
- the firmware must support the removable path
  `EFI/BOOT/BOOTX64.EFI` (or `BOOTAA64.EFI`);
- automatic boot from the second disk depends on firmware behaviour;
- no NVRAM changes are made.

## Releases

Each module is released separately. Tag the repository as:

```text
netcfg-lag-v1.0.0
esp-raid-v1.0.0
```

The release workflow builds the tagged package, runs the unit/static tests
and lintian, writes a `.sha256` file and publishes the udeb as a GitHub
release. The release body is generated from the latest entry of the module's
`debian/changelog`. A manual `workflow_dispatch` run builds the selected
package and version without publishing it.

The regular CI workflow builds all modules and runs `make test` and lintian
on Debian 12 and 13. It runs on every push and pull request.

## License

GPL-2 or later. See [LICENSE](LICENSE) and the per-package
`debian/copyright` files.
