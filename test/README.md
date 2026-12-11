# Tests

The repository keeps only tests that run without root, KVM or external
hardware.

## Unit tests

```sh
make test-unit
```

They cover the shell helpers and the debconf value parsers in each module's
`scripts/lib.sh`.

## Static checks

```sh
make test-static
```

They check the built udebs and the ISO injection tool:

- `dpkg-deb` readability and the package fields;
- `Section: debian-installer` and `Installer-Menu-Item`;
- debconf templates and descriptions;
- executable `postinst`, `isinstallable` and finish-install hooks;
- `sh -n` / `bash -n` syntax (and `shellcheck` when installed);
- absence of `db_stop` in udeb maintainer scripts.

The udebs must be built first:

```sh
make
```

CI additionally runs `lintian --fail-on error` on the generated `.changes`
files. The matrix builds on Debian 12 and 13; Debian 11 and older are not
part of the regular matrix.

## ISO compatibility check

If `bsdtar` and `xorriso` are installed, the injection tool can validate an
ISO without modifying it:

```sh
TEST_ISO=debian-13.8.0-amd64-netinst.iso make test-static
```

Or directly:

```sh
tools/add-udebs-to-iso.sh --check-only \
  --input debian-13.8.0-amd64-netinst.iso \
  --udeb netcfg-lag_1.0.0_all.udeb \
  --udeb esp-raid_1.0.0_all.udeb \
  --target-package ifenslave
```

## Hardware testing

Real UEFI/BIOS and LACP testing is intentionally not automated in this
repository. Use the preseed examples in `test/` as a starting point and test
the resulting ISO on the target hardware:

- `test/preseed-lag.cfg` — LAG/active-backup preseed;
- `test/preseed-esp-raid.cfg` — ESP RAID1 preseed.

The known limitations are listed in the main `README.md`.
