#!/usr/bin/env bash
# Runs every test_* function of tests/test_*.sh, each in its own subshell with
# errexit on and a fresh temp dir in $T. Integration scripts (tests/it_*.sh)
# are not run here. RUN_TEST_FILES_DIR points the runner at another directory
# of test_*.sh files (used by the runner self-test).
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/..
set -u

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$TESTS_DIR")"
FILES_DIR="${RUN_TEST_FILES_DIR:-$TESTS_DIR}"
export ROOT_DIR TESTS_DIR

# Configuration keys that must not leak in from the caller's environment.
CONFIG_KEYS=(MODE VPN_ENDPOINT VPN_PORT VPN_SUBNET VPN_ROUTES VPN_DNS VPN_MTU
	AMNEZIAWG_GO_VERSION AMNEZIAWG_TOOLS_VERSION USERS USERS_FILE STATIC_CLIENTS
	AWG_I1 AWG_I2 AWG_I3 AWG_I4 AWG_I5)

# run_one <file> <name> — must be called as a plain command, never inside an
# `if`/`||` list: errexit is ignored in a condition context, even in a subshell.
run_one() {
	local file="$1" name="$2" key
	(
		for key in "${CONFIG_KEYS[@]}"; do unset "$key"; done
		T="$(mktemp -d)"
		trap 'rm -rf "$T"' EXIT
		export T
		export FAKE_DOCKER_LOG="$T/docker.log"
		PATH="$TESTS_DIR/fakebin:$PATH"
		source "$TESTS_DIR/assert.sh"
		# Every lib/*.sh only defines functions, so all of them are loaded.
		for lib in "$ROOT_DIR"/lib/*.sh; do
			# shellcheck disable=SC1090
			source "$lib"
		done
		# shellcheck disable=SC1090
		source "$file"
		set +u -e
		"$name"
	)
}

report() { # report <rc> <name> <output>
	local rc="$1" name="$2" out="$3"
	if ((rc == 0)); then
		printf 'PASS %s\n' "$name"
		passed=$((passed + 1))
	else
		printf 'FAIL %s: %s[exit %d]\n' "$name" "${out//$'\n'/ | } " "$rc"
		failed=$((failed + 1))
	fi
}

passed=0 failed=0
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
shopt -s nullglob
for file in "$FILES_DIR"/test_*.sh; do
	# List the tests in a subshell; a file that fails to source is a failure.
	# shellcheck disable=SC1090
	listing="$(
		source "$file" >/dev/null 2>"$scratch/err" || exit 99
		compgen -A function test_
	)"
	rc=$?
	if ((rc == 99)); then
		report 1 "$(basename "$file")" "failed to source: $(<"$scratch/err")"
		continue
	fi
	if [[ -z "$listing" ]]; then
		report 1 "$(basename "$file")" "defines no test_* functions"
		continue
	fi
	while IFS= read -r name; do
		run_one "$file" "$name" >"$scratch/out" 2>&1
		report $? "$name" "$(<"$scratch/out")"
	done <<<"$listing"
done

printf '%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
