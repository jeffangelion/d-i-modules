#!/bin/sh
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$HERE/harness.sh"

REPO_ROOT=$(CDPATH= cd -- "$HERE/../.." && pwd)
. "$REPO_ROOT/esp-raid/scripts/lib.sh"

log() { :; }
list_esps() { :; }

# check_esp_layout() validates that the ZFS installer tools exist.
fakebin=$(mktemp -d)
trap 'rm -rf "$fakebin"' EXIT
for tool in mdadm mkfs.fat blkid; do
	printf '#!/bin/sh\nexit 0\n' >"$fakebin/$tool"
	chmod +x "$fakebin/$tool"
done
PATH="$fakebin:$PATH"

# Simulate partman's ESP view without requiring real block devices.
esp_info_for_device() {
	case "$1" in
		/dev/sda1) printf '/dev/sda1 536870912 sda 1\n' ;;
		/dev/sdb1) printf '/dev/sdb1 536870912 sdb 1\n' ;;
		/dev/sdc1) printf '/dev/sdc1 536870912 sdc 1\n' ;;
		/dev/same1) printf '/dev/same1 536870912 sda 1\n' ;;
		/dev/same2) printf '/dev/same2 536870912 sda 2\n' ;;
		/dev/big) printf '/dev/big 547356672 sdb 1\n' ;;
		*) return 1 ;;
	esac
}

ESPRAID_DEVICES=""
check_esp_layout
assert_rc 1 $? "empty selection"
assert_contains "$ESPRAID_ERROR" "no ESP devices" "empty selection reason"

ESPRAID_DEVICES="/dev/sda1"
check_esp_layout
assert_rc 1 $? "single ESP"
assert_contains "$ESPRAID_ERROR" "at least two" "single ESP reason"

ESPRAID_DEVICES="/dev/same1 /dev/same2"
check_esp_layout
assert_rc 1 $? "same disk"
assert_contains "$ESPRAID_ERROR" "different disk" "same disk reason"

ESPRAID_DEVICES="/dev/sda1 /dev/big"
check_esp_layout
assert_rc 1 $? "size mismatch"
assert_contains "$ESPRAID_ERROR" "same size" "size mismatch reason"

ESPRAID_DEVICES="/dev/sda1 /dev/nope"
check_esp_layout
assert_rc 1 $? "unknown device"
assert_contains "$ESPRAID_ERROR" "not a block device" "unknown device reason"

ESPRAID_DEVICES="/dev/sda1 /dev/sdb1"
check_esp_layout
assert_rc 0 $? "valid selection"
assert_eq 2 "$ESP_COUNT" "valid selection count"
assert_eq "/dev/sda1
/dev/sdb1" "$ESP_MEMBERS" "valid selection members"

# Commas and duplicate selections are normalized/deduplicated.
ESPRAID_DEVICES="/dev/sda1, /dev/sdb1 /dev/sda1"
check_esp_layout
assert_rc 0 $? "duplicate selection"
assert_eq 2 "$ESP_COUNT" "duplicate selection count"

assert_eq "/dev/sda1 /dev/sdb1" \
	"$(parse_esp_devices '/dev/sda1 [disk sda 510.7 MB], /dev/sdb1 [disk sdb 510.7 MB]')" \
	"parse labelled multiselect values"
assert_eq "/dev/sda1 /dev/sdb1" \
	"$(parse_esp_devices '/dev/sda1, /dev/sdb1')" \
	"parse comma-separated paths"
assert_eq "/dev/sda1 /dev/sdb1" \
	"$(parse_esp_devices '/dev/sda1 /dev/sdb1')" \
	"parse space-separated paths"

# Regression: the finish-install hook used $arch before assigning it.
# With "set -u" that aborts the hook, so the ESP RAID and the grub reinstall
# were never done even when grub-installer itself succeeded.
awk '
	/^[[:space:]]*arch=\$\(archdetect/ { assigned = 1 }
	/\$arch/ && !assigned { found = 1 }
	END { exit(found ? 1 : 0) }
' "$REPO_ROOT/esp-raid/scripts/08esp-raid" ||
	fail "08esp-raid uses \$arch before assigning it"

pass "esp-raid layout selection"
