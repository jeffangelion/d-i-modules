# Print the first free md device number (0..127).
first_free_md() {
	n=0
	while [ "$n" -lt 128 ]; do
		if [ ! -e "/dev/md$n" ] &&
		   [ ! -d "/sys/block/md$n" ] &&
		   ! grep -q "^md$n[[:space:]]" /proc/mdstat 2>/dev/null; then
			printf '%s\n' "$n"
			return 0
		fi
		n=$((n + 1))
	done
	return 1
}

target_pkg_installed() {
	dpkg-query --admindir=/target/var/lib/dpkg \
		-W -f='${Status}' "$@" 2>/dev/null |
		grep -q 'install ok installed'
}

# Print "grub", "systemd-boot" or "none" for the target system.
target_bootloader() {
	case "$(archdetect 2>/dev/null || true)" in
		amd64/efi)
			grub_pkgs="grub-efi-amd64 grub-efi-amd64-signed"
			;;
		arm64/efi)
			grub_pkgs="grub-efi-arm64 grub-efi-arm64-signed"
			;;
		*)
			printf 'none\n'
			return 0
			;;
	esac
	if target_pkg_installed $grub_pkgs ||
	   [ -f /target/boot/grub/grub.cfg ]; then
		printf 'grub\n'
	elif target_pkg_installed systemd-boot systemd-boot-efi ||
	     [ -f /target/boot/efi/EFI/systemd/systemd-bootx64.efi ] ||
	     [ -f /target/boot/efi/EFI/systemd/systemd-bootaa64.efi ] ||
	     [ -f /target/boot/efi/loader/loader.conf ]; then
		printf 'systemd-boot\n'
	else
		printf 'none\n'
	fi
}

# Shared helpers for esp-raid. Sourced by the udeb postinst, isinstallable and
# the finish-install hook.

log() {
	if command -v logger >/dev/null 2>&1; then
		logger -t esp-raid "$@" || true
	fi
}

esp_parent_disk() {
	real=$(readlink -f "$1" 2>/dev/null) || return 1
	case "$real" in
		/dev/*) ;;
		*) return 1 ;;
	esac
	name=${real#/dev/}
	sys=/sys/class/block/$name
	[ -e "$sys/partition" ] || return 1
	basename "$(dirname "$(readlink -f "$sys")")"
}

esp_partnum() {
	real=$(readlink -f "$1" 2>/dev/null) || return 1
	name=${real#/dev/}
	cat "/sys/class/block/$name/partition" 2>/dev/null
}

# Return true if the device looks like a GPT EFI System Partition even when
# partman's device state is no longer available (for example after commit).
is_esp_partition() {
	real=$(readlink -f "$1" 2>/dev/null) || return 1
	[ -b "$real" ] || return 1
	command -v blkid >/dev/null 2>&1 || return 1
	udev=$(blkid -o udev "$real" 2>/dev/null) || udev=
	[ -n "$udev" ] || udev=$(blkid -p -o udev "$real" 2>/dev/null) || udev=
	fstype=$(printf '%s\n' "$udev" | sed -n 's/^ID_FS_TYPE=//p')
	[ -n "$fstype" ] ||
		fstype=$(blkid -p -s TYPE -o value "$real" 2>/dev/null)
	[ "$fstype" = vfat ] || return 1
	ptype=$(printf '%s\n' "$udev" |
		sed -n 's/^ID_PART_ENTRY_TYPE=//p' | tr 'A-F' 'a-f')
	if [ -z "$ptype" ]; then
		name=${real#/dev/}
		devno=$(cat "/sys/class/block/$name/dev" 2>/dev/null)
		if [ -n "$devno" ]; then
			ptype=$(sed -n 's/^E:ID_PART_ENTRY_TYPE=//p' \
				"/run/udev/data/b$devno" 2>/dev/null |
				tr 'A-F' 'a-f')
		fi
	fi
	[ "$ptype" = c12a7328-f81f-11d2-ba4b-00a0c93ec93b ]
}

# Output: "<device> <size> <parent disk> <partition number>" for every
# partition whose partman method is "efi", plus a fallback scan of GPT ESPs
# for cases where partman state has already been discarded.
list_esps() {
	for dev in /var/lib/partman/devices/*; do
		[ -d "$dev" ] || continue
		for part in "$dev"/*; do
			[ -d "$part" ] || continue
			[ -f "$part/method" ] || continue
			[ "$(cat "$part/method" 2>/dev/null)" = efi ] || continue
			[ -f "$part/path" ] || continue
			path=$(cat "$part/path" 2>/dev/null)
			[ -b "$path" ] || continue
			real=$(readlink -f "$path" 2>/dev/null) || continue
			disk=$(esp_parent_disk "$real" 2>/dev/null) || continue
			num=$(esp_partnum "$real" 2>/dev/null) || continue
			[ -n "$disk" ] && [ -n "$num" ] || continue
			size=$(blockdev --getsize64 "$real" 2>/dev/null || echo 0)
			printf '%s %s %s %s\n' "$real" "$size" "$disk" "$num"
		done
	done

	for part in /sys/class/block/*; do
		[ -e "$part/partition" ] || continue
		real=/dev/${part##*/}
		is_esp_partition "$real" || continue
		disk=$(esp_parent_disk "$real" 2>/dev/null) || continue
		num=$(esp_partnum "$real" 2>/dev/null) || continue
		[ -n "$disk" ] && [ -n "$num" ] || continue
		size=$(blockdev --getsize64 "$real" 2>/dev/null || echo 0)
		printf '%s %s %s %s\n' "$real" "$size" "$disk" "$num"
	done | sort -u
}

# Return "<device> <size> <disk> <partnum>" for an explicitly selected device,
# but only if partman sees it as method=efi.
esp_info_for_device() {
	real=$(readlink -f "$1" 2>/dev/null) || return 1
	[ -b "$real" ] || return 1
	if ! list_esps | awk -v dev="$real" '$1 == dev { found = 1 } END { exit(found ? 0 : 1) }'; then
		return 1
	fi
	disk=$(esp_parent_disk "$real" 2>/dev/null) || return 1
	num=$(esp_partnum "$real" 2>/dev/null) || return 1
	[ -n "$disk" ] && [ -n "$num" ] || return 1
	size=$(blockdev --getsize64 "$real" 2>/dev/null || echo 0)
	printf '%s %s %s %s\n' "$real" "$size" "$disk" "$num"
}

log_esp_layout() {
	log "Selected ESP layout: count=$ESP_COUNT"
	if [ -n "$ESP_INFO" ]; then
		printf '%s\n' "$ESP_INFO" | while read -r path size disk num; do
			[ -n "$path" ] || continue
			log "  ESP $path size=$size disk=$disk part=$num"
		done
	else
		log "  none"
	fi
}

log_available_esps() {
	log "Available ESPs:"
	list_esps | while read -r path size disk num; do
		[ -n "$path" ] || continue
		log "  $path size=$size disk=$disk part=$num"
	done
}

# Record a layout error, log the full picture and fail.
layout_error() {
	ESPRAID_ERROR=$1
	log "ESP RAID1 conditions not met: $ESPRAID_ERROR"
	log_esp_layout
	log_available_esps
	return 1
}

# Accept both plain "/dev/sda1, /dev/sdb1" values and labelled multiselect
# values such as "/dev/sda1 [disk sda 510.7 MB]".
parse_esp_devices() {
	value=$1
	case "$value" in
		*'['*)
			printf '%s\n' "$value" | tr ',' '\n' |
				awk 'NF { print $1 }' | tr '\n' ' ' |
				sed -e 's/ $//'
			;;
		*)
			printf '%s\n' "$value" | tr ',' ' ' | tr -s ' ' |
				sed -e 's/^ //' -e 's/ $//'
			;;
	esac
}

# Multiselect label for one device, e.g. "/dev/sda1 [disk sda 510.7 MB]".
esp_label_for() {
	list_esps | awk -v dev="$1" '
		NF && $1 == dev {
			printf "%s [disk %s %.1f MB]", $1, $3, $2 / 1048576
			found = 1
		}
		END { exit(found ? 0 : 1) }
	'
}

# Sets ESP_INFO, ESP_COUNT, ESP_MEMBERS and ESPRAID_ERROR. Returns 0 if the
# explicitly selected ESPs can be converted to RAID1.
check_esp_layout() {
	ESPRAID_ERROR=
	ESP_INFO=
	ESP_COUNT=0
	ESP_MEMBERS=
	ESPRAID_DEVICES=$(parse_esp_devices "${ESPRAID_DEVICES:-}")

	if [ -z "$ESPRAID_DEVICES" ]; then
		layout_error "no ESP devices explicitly selected; set esp-raid/devices"
		return 1
	fi

	ESP_INFO=
	for dev in $ESPRAID_DEVICES; do
		info=$(esp_info_for_device "$dev" 2>/dev/null) || {
			layout_error "$dev is not a block device known to partman as an ESP"
			return 1
		}
		if [ -n "$ESP_INFO" ]; then
			ESP_INFO="$ESP_INFO
$info"
		else
			ESP_INFO=$info
		fi
	done

	# Ignore duplicate selections, but keep the first occurrence.
	ESP_INFO=$(printf '%s\n' "$ESP_INFO" | awk 'NF && !seen[$1]++')
	ESP_COUNT=$(printf '%s\n' "$ESP_INFO" | awk 'NF { n++ } END { print n + 0 }')

	if [ "$ESP_COUNT" -lt 2 ]; then
		layout_error "need at least two explicitly selected ESPs"
		return 1
	fi

	disks=$(printf '%s\n' "$ESP_INFO" | awk '{ print $3 }' | sort -u | awk 'NF { n++ } END { print n + 0 }')
	if [ "$disks" -ne "$ESP_COUNT" ]; then
		layout_error "each ESP must be on a different disk"
		return 1
	fi

	min_size=$(printf '%s\n' "$ESP_INFO" | awk '{ print $2 }' | sort -n | head -n1)
	max_size=$(printf '%s\n' "$ESP_INFO" | awk '{ print $2 }' | sort -n | tail -n1)
	if [ -z "$min_size" ] || [ -z "$max_size" ]; then
		layout_error "cannot determine ESP sizes"
		return 1
	fi
	if [ $((max_size - min_size)) -gt 1048576 ]; then
		layout_error "all ESPs must have the same size (min=$min_size max=$max_size)"
		return 1
	fi

	if ! command -v mdadm >/dev/null 2>&1; then
		layout_error "mdadm is not available in the installer"
		return 1
	fi
	if ! command -v mkfs.fat >/dev/null 2>&1 && ! command -v mkfs.vfat >/dev/null 2>&1; then
		layout_error "mkfs.fat is not available in the installer"
		return 1
	fi
	if ! command -v blkid >/dev/null 2>&1; then
		layout_error "blkid is not available in the installer"
		return 1
	fi

	ESP_MEMBERS=$(printf '%s\n' "$ESP_INFO" | awk '{ print $1 }')
	log "ESP RAID1 candidate layout: $ESP_COUNT ESP(s) on distinct disks"
	return 0
}
