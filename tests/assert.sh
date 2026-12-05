#!/usr/bin/env bash
# Assertion helpers. A failed assertion prints a message and exits the test's
# subshell with status 1; tests/run.sh runs every test in its own subshell.

fail() {
	printf '%s\n' "$*" >&2
	exit 1
}

assert_eq() {
	[[ "$1" == "$2" ]] || fail "expected [$2], got [$1]"
}

assert_contains() {
	[[ "$1" == *"$2"* ]] || fail "expected [$1] to contain [$2]"
}

assert_file() {
	[[ -f "$1" ]] || fail "missing file: $1"
}

# assert_fails cmd args… — the command, run in a subshell, must exit non-zero.
assert_fails() {
	type -t "$1" >/dev/null || fail "not a command: $1"
	if ("$@") >/dev/null 2>&1; then
		fail "expected failure: $*"
	fi
}

# assert_fails_with pattern cmd args… — must exit non-zero and print pattern on stderr.
assert_fails_with() {
	local pattern="$1" out
	shift
	type -t "$1" >/dev/null || fail "not a command: $1"
	if out="$("$@" 2>&1 >/dev/null)"; then
		fail "expected failure: $*"
	fi
	assert_contains "$out" "$pattern"
}

assert_not_contains() {
	[[ "$1" != *"$2"* ]] || fail "expected [$1] not to contain [$2]"
}
