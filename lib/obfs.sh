#!/usr/bin/env bash
# AmneziaWG 3.1 obfuscation parameters: generation, checks, repair.
# awg-data/obfs.env holds KEY=value lines with the AmneziaWG key names. It is
# data: read with obfs_get, never sourced.

OBFS_KEYS="S1 S2 S3 S4 H1 H2 H3 H4 HeaderProtectionKey RandomTrailers Jc Jmin Jmax"
OBFS_H_MIN=5
OBFS_H_MAX=4294967295

# rand_between <lo> <hi> — a uniform integer in [lo, hi], from /dev/urandom.
# Works for any range inside 0..2^32-1.
rand_between() {
	local lo="$1" hi="$2" span r limit
	span=$((hi - lo + 1))
	# Rejection sampling over 32-bit values keeps the result uniform.
	limit=$((4294967296 - 4294967296 % span))
	while :; do
		r="$(od -An -N4 -tu4 /dev/urandom)"
		r="${r//[[:space:]]/}"
		((r < limit)) && break
	done
	printf '%d' $((lo + r % span))
}

# obfs_junk <mtu> — Jc, Jmin and Jmax lines for this MTU: 4 <= Jc <= 12,
# 40 <= Jmin <= 80, Jmin + 50 <= Jmax <= mtu - 100, so junk packets never
# fragment.
obfs_junk() {
	local mtu="$1" jmin
	jmin="$(rand_between 40 80)"
	printf 'Jc=%d\nJmin=%d\nJmax=%d\n' "$(rand_between 4 12)" "$jmin" "$(rand_between $((jmin + 50)) $((mtu - 100)))"
}

# obfs_generate <mtu> <header-protection-key> — a new obfs.env on stdout.
# S1-S4 share one value in 12..32: header protection needs at least 12, and
# with RandomTrailers the AmneziaWG README advises equal values. H1-H4 take one
# random range in each quarter of 5..2^32-1, so they never overlap and never
# touch WireGuard's own message types 1-4.
obfs_generate() {
	local mtu="$1" key="$2" s q i lo hi w start
	s="$(rand_between 12 32)"
	printf 'S1=%d\nS2=%d\nS3=%d\nS4=%d\n' "$s" "$s" "$s" "$s"
	q=$(((OBFS_H_MAX - OBFS_H_MIN + 1) / 4))
	for i in 0 1 2 3; do
		lo=$((OBFS_H_MIN + i * q))
		hi=$((lo + q - 1))
		w="$(rand_between 65536 1048576)"
		start="$(rand_between "$lo" $((hi - w)))"
		printf 'H%d=%d-%d\n' $((i + 1)) "$start" $((start + w))
	done
	printf 'HeaderProtectionKey=%s\nRandomTrailers=1\n' "$key"
	obfs_junk "$mtu"
}

# obfs_get <file> <key> — the value of one key, or nothing.
obfs_get() {
	local line
	[[ -f "$1" ]] || return 0
	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ "$line" == "$2="* ]]; then
			printf '%s' "${line#*=}"
			return 0
		fi
	done <"$1"
}

# obfs_check <file> <mtu> — one line per violated limit; exit 1 when any.
obfs_check() {
	local file="$1" mtu="$2" k v errs=() i s1 prev=0 lo hi jc jmin jmax
	if [[ ! -f "$file" ]]; then
		printf 'obfs.env missing: %s\n' "$file"
		return 1
	fi
	for k in $OBFS_KEYS; do
		[[ -n "$(obfs_get "$file" "$k")" ]] || errs+=("$k missing")
	done
	s1="$(obfs_get "$file" S1)"
	for i in 1 2 3 4; do
		v="$(obfs_get "$file" "S$i")"
		[[ -z "$v" ]] && continue
		if ! [[ "$v" =~ ^[0-9]+$ ]] || ((v < 12)); then
			errs+=("S$i=$v must be at least 12 (header protection)")
		elif [[ "$v" != "$s1" ]]; then
			errs+=("S$i=$v differs from S1=$s1")
		fi
	done
	for i in 1 2 3 4; do
		v="$(obfs_get "$file" "H$i")"
		[[ -z "$v" ]] && continue
		if [[ "$v" =~ ^([0-9]+)-([0-9]+)$ ]]; then
			lo="${BASH_REMATCH[1]}" hi="${BASH_REMATCH[2]}"
			if ((lo < OBFS_H_MIN || lo > hi || hi > OBFS_H_MAX)); then
				errs+=("H$i=$v must be a range inside $OBFS_H_MIN-$OBFS_H_MAX")
			elif ((lo <= prev)); then
				errs+=("H$i=$v overlaps or precedes H$((i - 1))")
			fi
			prev="$hi"
		else
			errs+=("H$i=$v must be a range a-b")
		fi
	done
	v="$(obfs_get "$file" RandomTrailers)"
	[[ -z "$v" || "$v" == 1 ]] || errs+=("RandomTrailers=$v must be 1")
	jc="$(obfs_get "$file" Jc)" jmin="$(obfs_get "$file" Jmin)" jmax="$(obfs_get "$file" Jmax)"
	if [[ "$jc$jmin$jmax" =~ ^[0-9]+$ && -n "$jc" && -n "$jmin" && -n "$jmax" ]]; then
		((jc >= 4 && jc <= 12)) || errs+=("Jc=$jc must be 4-12")
		((jmin <= jmax)) || errs+=("Jmin=$jmin must not exceed Jmax=$jmax")
		((jmax < mtu)) || errs+=("Jmax=$jmax must be below the MTU $mtu")
	elif [[ -n "$jc$jmin$jmax" ]]; then
		errs+=("Jc, Jmin and Jmax must be numbers")
	fi
	((${#errs[@]} == 0)) && return 0
	printf '%s\n' "${errs[@]}"
	return 1
}

# obfs_regen_junk <file> <mtu> — replace only Jc, Jmin and Jmax. They are
# client-side only, so the server needs no change; profiles do.
obfs_regen_junk() {
	local file="$1" mtu="$2" tmp
	tmp="$(mktemp "${file}.XXXXXX")"
	grep -Ev '^(Jc|Jmin|Jmax)=' "$file" >"$tmp" || true
	obfs_junk "$mtu" >>"$tmp"
	chmod 600 "$tmp"
	mv "$tmp" "$file"
}
