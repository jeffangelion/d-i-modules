#!/bin/sh
# Tiny assertion helpers for the shell unit tests.
set -u

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

assert_eq() {
	expected=$1
	actual=$2
	label=${3:-value}
	[ "$expected" = "$actual" ] ||
		fail "$label: expected [$expected], got [$actual]"
}

assert_ne() {
	left=$1
	right=$2
	label=${3:-value}
	[ "$left" != "$right" ] ||
		fail "$label: expected different values, got [$left]"
}

assert_contains() {
	haystack=$1
	needle=$2
	label=${3:-value}
	case "$haystack" in
		*"$needle"*) ;;
		*) fail "$label: [$haystack] does not contain [$needle]" ;;
	esac
}

assert_rc() {
	expected=$1
	actual=$2
	label=${3:-command}
	[ "$expected" -eq "$actual" ] ||
		fail "$label: expected rc $expected, got $actual"
}

pass() {
	printf 'ok: %s\n' "$*"
}
