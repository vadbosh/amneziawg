#!/usr/bin/env bash
# Tests for lib/obfs.sh. Run through tests/run.sh.
# shellcheck disable=SC2034,SC2016

gen() { obfs_generate "${1:-1280}" KEY= >"$T/obfs.env"; }

test_rand_between_bounds() {
	local i v
	for i in $(seq 1 200); do
		v="$(rand_between 3 5)"
		((v >= 3 && v <= 5)) || fail "out of range: $v"
	done
	v="$(rand_between 4294967290 4294967295)"
	((v >= 4294967290 && v <= 4294967295)) || fail "out of range: $v"
}
test_generate_limits_50_runs() {
	local i
	for i in $(seq 1 50); do
		gen
		obfs_check "$T/obfs.env" 1280 || fail "run $i: $(obfs_check "$T/obfs.env" 1280)"
	done
}
test_generate_keys_complete() {
	local k
	gen
	for k in S1 S2 S3 S4 H1 H2 H3 H4 HeaderProtectionKey RandomTrailers Jc Jmin Jmax; do
		[[ -n "$(obfs_get "$T/obfs.env" "$k")" ]] || fail "missing $k"
	done
	assert_eq "$(obfs_get "$T/obfs.env" HeaderProtectionKey)" "KEY="
	assert_eq "$(obfs_get "$T/obfs.env" RandomTrailers)" "1"
}
test_s_shared() {
	local s
	gen
	s="$(obfs_get "$T/obfs.env" S1)"
	((s >= 12 && s <= 32)) || fail "S out of range: $s"
	assert_eq "$(obfs_get "$T/obfs.env" S2)" "$s"
	assert_eq "$(obfs_get "$T/obfs.env" S3)" "$s"
	assert_eq "$(obfs_get "$T/obfs.env" S4)" "$s"
}
test_h_disjoint_and_above_4() {
	local i r lo hi prev=0
	gen
	for i in 1 2 3 4; do
		r="$(obfs_get "$T/obfs.env" "H$i")"
		[[ "$r" =~ ^([0-9]+)-([0-9]+)$ ]] || fail "H$i not a range: $r"
		lo="${BASH_REMATCH[1]}" hi="${BASH_REMATCH[2]}"
		((lo > 4 && lo <= hi && hi <= 4294967295)) || fail "H$i bad: $r"
		((lo > prev)) || fail "H$i overlaps the previous range"
		prev="$hi"
	done
}
test_jmax_below_mtu() {
	local i jmin jmax
	for i in $(seq 1 20); do
		gen 1280
		jmin="$(obfs_get "$T/obfs.env" Jmin)" jmax="$(obfs_get "$T/obfs.env" Jmax)"
		((jmin >= 40 && jmin <= 80)) || fail "Jmin $jmin"
		((jmax >= jmin + 50 && jmax <= 1180)) || fail "Jmax $jmax (Jmin $jmin)"
	done
}
test_check_rejects_small_s() {
	gen
	sed -i 's/^S1=.*/S1=8/' "$T/obfs.env"
	assert_fails obfs_check "$T/obfs.env" 1280
	assert_contains "$(obfs_check "$T/obfs.env" 1280)" "S1"
}
test_check_rejects_overlap_h() {
	gen
	sed -i "s/^H2=.*/H2=$(obfs_get "$T/obfs.env" H1)/" "$T/obfs.env"
	assert_contains "$(obfs_check "$T/obfs.env" 1280)" "H2"
}
test_check_rejects_jmax_ge_mtu() {
	gen
	sed -i 's/^Jmax=.*/Jmax=1280/' "$T/obfs.env"
	assert_contains "$(obfs_check "$T/obfs.env" 1280)" "Jmax"
}
test_check_rejects_missing_key() {
	gen
	sed -i '/^HeaderProtectionKey=/d' "$T/obfs.env"
	assert_contains "$(obfs_check "$T/obfs.env" 1280)" "HeaderProtectionKey"
}
test_check_missing_file() {
	assert_contains "$(obfs_check "$T/none.env" 1280)" "missing"
	assert_fails obfs_check "$T/none.env" 1280
}
test_regen_junk_keeps_s_h_key() {
	local before after
	gen 1420
	before="$(grep -Ev '^J' "$T/obfs.env")"
	obfs_regen_junk "$T/obfs.env" 1280
	after="$(grep -Ev '^J' "$T/obfs.env")"
	assert_eq "$after" "$before"
	obfs_check "$T/obfs.env" 1280
}
test_get_does_not_eval() {
	printf 'S1=$(touch %s/x)\n' "$T" >"$T/obfs.env"
	assert_eq "$(obfs_get "$T/obfs.env" S1)" "\$(touch $T/x)"
	[[ ! -e "$T/x" ]] || fail "obfs_get ran a command"
}
test_runs_differ() {
	local a
	gen
	a="$(obfs_get "$T/obfs.env" H1)"
	gen
	[[ "$(obfs_get "$T/obfs.env" H1)" != "$a" ]] || fail "two runs gave the same H1"
}
