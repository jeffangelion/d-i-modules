#!/bin/sh
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$HERE/harness.sh"

REPO_ROOT=$(CDPATH= cd -- "$HERE/../.." && pwd)
. "$REPO_ROOT/netcfg-lag/scripts/lib.sh"

# Do not touch syslog in unit tests.
log() { :; }

assert_eq "eth0 eth1 eth2" "$(normalize_slaves 'eth0, eth1  eth2')" "normalize_slaves"
assert_eq "eth0 eth1" "$(sort_words 'eth1 eth0')" "sort_words"

assert_eq "ens18 ens19" \
	"$(parse_slaves_value 'ens18 [bc:24:11:cd:2f:78 virtio_net UP], ens19 [bc:24:11:92:6a:e5 virtio_net DOWN]')" \
	"parse labelled multiselect values"
assert_eq "ens18 ens19" \
	"$(parse_slaves_value 'ens18, ens19')" \
	"parse comma-separated names"
assert_eq "ens18 ens19" \
	"$(parse_slaves_value 'ens18 ens19')" \
	"parse space-separated names"

for mode in 802.3ad active-backup balance-rr balance-xor broadcast balance-tlb balance-alb; do
	valid_mode "$mode" || fail "valid_mode rejected $mode"
done
if valid_mode "not-a-mode"; then
	fail "valid_mode accepted an invalid mode"
fi

valid_bond_name bond0 || fail "valid_bond_name rejected bond0"
valid_bond_name lag0 || fail "valid_bond_name rejected lag0"
if valid_bond_name "bad name"; then
	fail "valid_bond_name accepted a name with a space"
fi
if valid_bond_name ""; then
	fail "valid_bond_name accepted an empty name"
fi

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

cat >"$tmp" <<'EOF'
source /etc/network/interfaces.d/*

auto lo
iface lo inet loopback

auto bond0
iface bond0 inet dhcp
	hostname test
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" 802.3ad ||
	fail "write_bond_options failed"
assert_contains "$(cat "$tmp")" "bond-slaves eth0 eth1" "bond-slaves"
assert_contains "$(cat "$tmp")" "bond-mode 802.3ad" "bond-mode"
assert_contains "$(cat "$tmp")" "bond-lacp-rate 1" "bond-lacp-rate"
assert_contains "$(cat "$tmp")" "bond-xmit-hash-policy layer2+3" "default hash policy"

cat >"$tmp" <<'EOF'
auto bond0
iface bond0 inet dhcp
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" 802.3ad "" layer3+4 ||
	fail "write_bond_options explicit hash policy failed"
assert_contains "$(cat "$tmp")" "bond-xmit-hash-policy layer3+4" "explicit hash policy"

cat >"$tmp" <<'EOF'
auto bond0
iface bond0 inet static
	address 192.0.2.2/24
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" active-backup ||
	fail "write_bond_options active-backup failed"
assert_contains "$(cat "$tmp")" "bond-primary eth0" "bond-primary default"

cat >"$tmp" <<'EOF'
auto bond0
iface bond0 inet static
	address 192.0.2.2/24
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" active-backup eth1 ||
	fail "write_bond_options explicit primary failed"
assert_contains "$(cat "$tmp")" "bond-primary eth1" "bond-primary explicit"

# A primary is meaningless outside active-backup and must not be written.
cat >"$tmp" <<'EOF'
auto bond0
iface bond0 inet dhcp
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" 802.3ad eth1 ||
	fail "write_bond_options 802.3ad with primary failed"
if grep -q 'bond-primary' "$tmp"; then
	fail "bond-primary written for 802.3ad"
fi

cat >"$tmp" <<'EOF'
iface bond0 inet dhcp
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" 802.3ad ||
	fail "write_bond_options without auto failed"
assert_eq "auto bond0" "$(head -n1 "$tmp")" "auto insertion"

# netcfg writes allow-hotplug for the bond it detected; replace it with auto
# instead of adding a duplicate activation line.
cat >"$tmp" <<'EOF'
# The primary network interface
allow-hotplug bond0
iface bond0 inet dhcp
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" active-backup eth0 ||
	fail "write_bond_options with allow-hotplug failed"
assert_eq 1 "$(grep -c '^auto bond0$' "$tmp")" "auto replaces allow-hotplug"
assert_eq 0 "$(grep -c '^allow-hotplug bond0$' "$tmp")" "allow-hotplug removed"

# An existing auto line listing several interfaces must not be duplicated.
cat >"$tmp" <<'EOF'
auto lo bond0
iface bond0 inet dhcp
EOF

write_bond_options "$tmp" bond0 "eth0 eth1" active-backup eth0 ||
	fail "write_bond_options with auto list failed"
assert_eq 1 "$(grep -c 'auto.*bond0' "$tmp")" "auto list not duplicated"

# Regression: the kernel expects "+name" when creating a bond through
# bonding_masters. A bare name is rejected with "no command found", which is
# exactly the real-hardware failure this test guards against.
grep -qF 'echo "+$bond" > /sys/class/net/bonding_masters' \
	"$REPO_ROOT/netcfg-lag/scripts/lib.sh" ||
	fail "create_bond must write +name to bonding_masters"

pass "netcfg-lag shell helpers"
