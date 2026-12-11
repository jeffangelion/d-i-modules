#!/bin/sh
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

failed=0
for test in "$HERE"/test-*.sh; do
	[ -f "$test" ] || continue
	printf '\n== %s ==\n' "${test##*/}"
	if sh "$test"; then
		:
	else
		failed=1
	fi
done

if [ "$failed" -ne 0 ]; then
	printf '\nunit tests failed\n' >&2
	exit 1
fi
printf '\nunit tests passed\n'
