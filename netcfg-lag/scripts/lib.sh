# Shared helpers for netcfg-lag. Sourced by the udeb postinst and by the
# finish-install hook.

log() {
	if command -v logger >/dev/null 2>&1; then
		logger -t netcfg-lag "$@" || true
	fi
}

physical_ifaces() {
	for d in /sys/class/net/*; do
		[ -e "$d" ] || continue
		iface=${d##*/}
		case "$iface" in
			lo|bond*|br*|vlan*|veth*|tap*|docker*|virbr*)
				continue
				;;
		esac
		[ -e "$d/device" ] || continue
		if [ -e "$d/wireless" ]; then
			continue
		fi
		if [ -e "$d/phy80211" ]; then
			continue
		fi
		printf '%s\n' "$iface"
	done
}

normalize_slaves() {
	printf '%s\n' "$1" | tr ',' ' ' | tr -s ' ' | sed -e 's/^ //' -e 's/ $//'
}

iface_driver() {
	driver=$(readlink -f "/sys/class/net/$1/device/driver" 2>/dev/null) ||
		driver=
	[ -n "$driver" ] || return 1
	basename "$driver"
}

iface_state() {
	if [ "$(cat "/sys/class/net/$1/carrier" 2>/dev/null)" = 1 ]; then
		printf 'UP\n'
	else
		printf 'DOWN\n'
	fi
}

# Multiselect label: "ens18 [bc:24:11:cd:2f:78 virtio_net UP]".
iface_label() {
	mac=$(cat "/sys/class/net/$1/address" 2>/dev/null) || mac='?'
	driver=$(iface_driver "$1" 2>/dev/null) || driver='?'
	state=$(iface_state "$1")
	printf '%s [%s %s %s]\n' "$1" "$mac" "$driver" "$state"
}

# Accept both plain "eth0, eth1" / "eth0 eth1" values and the labelled
# multiselect values, returning a space-separated list of interface names.
parse_slaves_value() {
	value=$1
	case "$value" in
		*'['*)
			printf '%s\n' "$value" | tr ',' '\n' |
				awk 'NF { print $1 }' | tr '\n' ' ' |
				sed -e 's/ $//'
			;;
		*)
			normalize_slaves "$value"
			;;
	esac
}

sort_words() {
	for word in $1; do
		printf '%s\n' "$word"
	done | sort | tr '\n' ' ' | sed -e 's/ $//'
}

valid_mode() {
	case "$1" in
		802.3ad|active-backup|balance-rr|balance-xor|broadcast|balance-tlb|balance-alb)
			return 0
			;;
	esac
	return 1
}

valid_bond_name() {
	case "$1" in
		''|*[!a-zA-Z0-9_-]*)
			return 1
			;;
	esac
	return 0
}

bond_exists() {
	[ -d "/sys/class/net/$1/bonding" ]
}

# Wait up to 10 seconds for the bond to report carrier (an active slave with
# an up link). A bond without carrier cannot pass DHCP or any other traffic.
bond_wait_carrier() {
	bond=$1
	i=0
	while [ "$i" -lt 10 ]; do
		if [ "$(cat "/sys/class/net/$bond/carrier" 2>/dev/null)" = 1 ]; then
			return 0
		fi
		sleep 1
		i=$((i + 1))
	done
	return 1
}

# write_bond_options <interfaces file> <bond> <slaves> <mode> [primary] [hash_policy]
write_bond_options() {
	iface_file=$1
	bond=$2
	slaves=$3
	mode=$4
	primary=${5:-}
	hash_policy=${6:-layer2+3}

	opts_file=$(mktemp /tmp/netcfg-lag-opts.XXXXXX) || return 1
	tmp_file=$(mktemp /tmp/netcfg-lag-interfaces.XXXXXX) || {
		rm -f "$opts_file"
		return 1
	}

	{
		printf '\tbond-slaves %s\n' "$slaves"
		printf '\tbond-mode %s\n' "$mode"
		printf '\tbond-miimon 100\n'
		case "$mode" in
			802.3ad)
				printf '\tbond-lacp-rate 1\n'
				printf '\tbond-xmit-hash-policy %s\n' "$hash_policy"
				;;
			active-backup)
				[ -n "$primary" ] || primary=${slaves%% *}
				printf '\tbond-primary %s\n' "$primary"
				;;
		esac
	} > "$opts_file"

	if ! awk -v bond="$bond" -v optsfile="$opts_file" '
		BEGIN { inserted = 0 }
		$1 == "iface" && $2 == bond {
			print
			if (!inserted) {
				while ((getline line < optsfile) > 0)
					print line
				close(optsfile)
				inserted = 1
			}
			next
		}
		{ print }
	' "$iface_file" > "$tmp_file"; then
		log "failed to rewrite $iface_file"
		rm -f "$opts_file" "$tmp_file"
		return 1
	fi

	if ! cat "$tmp_file" > "$iface_file"; then
		log "failed to write $iface_file"
		rm -f "$opts_file" "$tmp_file"
		return 1
	fi
	rm -f "$opts_file" "$tmp_file"

	has_auto=0
	if awk -v bond="$bond" '
		$1 == "auto" {
			for (i = 2; i <= NF; i++)
				if ($i == bond)
					found = 1
		}
		END { exit(found ? 0 : 1) }
	' "$iface_file"; then
		has_auto=1
	fi

	if [ "$has_auto" -eq 0 ]; then
		tmp_file=$(mktemp /tmp/netcfg-lag-auto.XXXXXX) || return 1

		if awk -v bond="$bond" '
			$1 == "allow-hotplug" && $2 == bond { found = 1 }
			END { exit(found ? 0 : 1) }
		' "$iface_file"; then
			# netcfg writes "allow-hotplug bond0" because the bond was
			# detected as hotpluggable in the installer. At boot the bond is
			# created by the module load, so replace it with "auto".
			awk -v bond="$bond" '
				$1 == "allow-hotplug" && $2 == bond {
					print "auto " bond
					next
				}
				{ print }
			' "$iface_file" > "$tmp_file"
		else
			awk -v bond="$bond" '
				!inserted && $1 == "iface" && $2 == bond {
					print "auto " bond
					inserted = 1
				}
				{ print }
			' "$iface_file" > "$tmp_file"
		fi

		if ! cat "$tmp_file" > "$iface_file"; then
			log "failed to write $iface_file"
		else
			log "added 'auto $bond' to $iface_file"
		fi
		rm -f "$tmp_file"
	fi

	return 0
}

# create_bond <name> <mode> <space separated slaves> [primary] [hash_policy]
create_bond() {
	bond=$1
	mode=$2
	slaves=$3
	primary=${4:-}
	hash_policy=${5:-layer2+3}

	# primary only makes sense for active-backup and must be one of the slaves
	if [ "$mode" = active-backup ]; then
		case " $slaves " in
			*" $primary "*) ;;
			*) primary=${slaves%% *} ;;
		esac
	else
		primary=
	fi
	CREATE_BOND_REASON=

	if ! command -v modprobe >/dev/null 2>&1; then
		log "modprobe is not available"
		return 1
	fi
	modprobe bonding 2>/dev/null || true

	if [ ! -e /sys/class/net/bonding_masters ]; then
		log "bonding driver is not available"
		return 1
	fi

	if [ -d "/sys/class/net/$bond" ]; then
		cur_slaves=$(cat "/sys/class/net/$bond/bonding/slaves" 2>/dev/null)
		if [ -n "$cur_slaves" ]; then
			cur_slaves=$(sort_words "$cur_slaves")
		fi
		new_slaves=$(sort_words "$slaves")
		cur_mode=$(awk '{print $1}' "/sys/class/net/$bond/bonding/mode" 2>/dev/null)

		if [ "$cur_mode" = "$mode" ] && [ "$cur_slaves" = "$new_slaves" ]; then
			log "bond $bond already has the requested configuration"
			if [ -n "$primary" ] &&
			   [ "$(cat "/sys/class/net/$bond/bonding/primary" 2>/dev/null)" != "$primary" ]; then
				if echo "$primary" > "/sys/class/net/$bond/bonding/primary"; then
					echo "$primary" > "/sys/class/net/$bond/bonding/active_slave" 2>/dev/null || true
					log "set primary $primary on $bond"
				else
					log "cannot set primary $primary on $bond"
				fi
			fi
			ip link set dev "$bond" up 2>/dev/null || true
			for slave in $slaves; do
				ip link set dev "$slave" up 2>/dev/null || true
			done
			if ! bond_wait_carrier "$bond"; then
				log "no carrier on $bond (slaves: $slaves); check cables, switch ports or VM NIC links"
				CREATE_BOND_REASON=no_link
				return 1
			fi
			return 0
		fi

		log "removing existing bond $bond"
		echo "-$bond" > /sys/class/net/bonding_masters 2>/dev/null || true
		i=0
		while [ -d "/sys/class/net/$bond" ] && [ "$i" -lt 20 ]; do
			sleep 1
			i=$((i + 1))
		done
		if [ -d "/sys/class/net/$bond" ]; then
			log "cannot remove existing interface $bond"
			return 1
		fi
	fi

	# The bonding driver takes "+<name>" to create and "-<name>" to remove.
	# Without the "+" prefix the kernel answers "no command found".
	if ! echo "+$bond" > /sys/class/net/bonding_masters; then
		log "cannot create bond $bond"
		return 1
	fi
	if [ ! -d "/sys/class/net/$bond" ]; then
		log "bond $bond was not created"
		return 1
	fi

	if ! echo "$mode" > "/sys/class/net/$bond/bonding/mode"; then
		log "cannot set mode $mode on $bond"
		return 1
	fi

	echo 100 > "/sys/class/net/$bond/bonding/miimon" || true

	case "$mode" in
		802.3ad)
			echo fast > "/sys/class/net/$bond/bonding/lacp_rate" || true
			echo "$hash_policy" > "/sys/class/net/$bond/bonding/xmit_hash_policy" || true
			;;
	esac

	for slave in $slaves; do
		ip link set dev "$slave" down 2>/dev/null || true
		if ! echo "+$slave" > "/sys/class/net/$bond/bonding/slaves"; then
			log "cannot enslave $slave to $bond"
			return 1
		fi
	done

	if [ -n "$primary" ]; then
		if ! echo "$primary" > "/sys/class/net/$bond/bonding/primary"; then
			log "cannot set primary $primary on $bond"
		fi
	fi

	# netcfg's link detection takes down interfaces it considers linkless.
	# Make sure a re-run (or a link flap) does not leave the slaves down.
	for slave in $slaves; do
		ip link set dev "$slave" up 2>/dev/null || true
	done

	ip link set dev "$bond" up || {
		log "cannot bring up $bond"
		return 1
	}

	if [ -n "$primary" ]; then
		echo "$primary" > "/sys/class/net/$bond/bonding/active_slave" 2>/dev/null || true
	fi

	if ! bond_wait_carrier "$bond"; then
		log "no carrier on $bond (slaves: $slaves); check cables, switch ports or VM NIC links"
		CREATE_BOND_REASON=no_link
		return 1
	fi

	log "created $bond mode=$mode slaves=$slaves${primary:+ primary=$primary} carrier=$(cat "/sys/class/net/$bond/carrier" 2>/dev/null)"
	return 0
}
