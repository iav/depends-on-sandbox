#!/usr/bin/env bash
#
# SPDX-License-Identifier: GPL-2.0
#
# Comments of depends-on.sh when runs overlap, against a fake gh
# that keeps the comments in a file: no network. DEPENDS_ON_SCRIPT names the
# script to test.
#
set -euo pipefail

export DEPENDS_ON_REPOSITORY="o/r"
# shellcheck source=/dev/null
source "${DEPENDS_ON_SCRIPT:-${HOME}/armbian-actions/depends-on/depends-on.sh}"
state_dir="$(mktemp -d)"
trap 'rm -rf "${state_dir}" "${work_dir:-}"' EXIT
set +e

failures=0
function check() {
	if [[ "${2}" == "${3}" ]]; then
		echo "ok   ${1}"
	else
		echo "FAIL ${1}: expected '${3}', got '${2}'"
		failures=$((failures + 1))
	fi
}

function gh() {
	declare arg
	case "$*" in
		*"-X POST repos/o/r/issues/7/comments"*)
			for arg in "$@"; do
				[[ "${arg}" == body=* ]] || continue
				jq --arg b "${arg#body=}" '. + [{body: $b, user: {type: "Bot"}}]' "${state_dir}/comments" > "${state_dir}/new"
				mv "${state_dir}/new" "${state_dir}/comments"
			done
			;;
		*"-X DELETE repos/o/r/issues/7/labels/"*) echo removed > "${state_dir}/label" ;;
		*"-X POST repos/o/r/issues/7/labels"*) echo added > "${state_dir}/label" ;;
		*"repos/o/r/issues/7/comments"*)
			[[ ! -e "${state_dir}/fail" ]] || return 1
			if [[ "$*" == *"--jq .[].body"* ]]; then
				jq -r '.[].body' "${state_dir}/comments"
			else
				cat "${state_dir}/comments"
			fi
			;;
		*"repos/o/r/pulls/7 --jq "*) printf 'a%.0s' {1..40} ;;
		*"repos/o/r/pulls/7"*)
			jq -n --arg b "${pr_text}" --arg s "${fake_state}" '{head: {sha: ("a" * 40)}, body: $b, state: $s,
				merged_at: (if $s == "open" then null else (now | todate) end), labels: [{name: "notify-pending"}]}'
			;;
		*"-X POST repos/o/r/statuses/"*) echo posted >> "${state_dir}/status" ;;
		*"repos/o/r/commits/"*"/status"*) echo '{"statuses": []}' ;;
		*) echo "fake gh: unexpected: $*" >&2 && return 1 ;;
	esac
}

function check_condition() {
	dep_state=ok dep_reason="https://github.com/a/b.git: in master as 0123456789ab"
	dep_link="[0123456789ab](https://github.com/a/b/commit/0123456789ab)"
}

function reset_state() {
	rm -f "${state_dir}"/*
	echo '[]' > "${state_dir}/comments"
	fake_state=closed
}
function lines() {
	declare i
	for ((i = 1; i <= ${1}; i++)); do
		echo "Notify-when: git https://github.com/a/b.git contains \"text ${i}\" in master after v1"
	done
}
function evaluated() { evaluate_pull_request 7 2> /dev/null | jq -sc '.'; }
# In its own shell with -e, as the script runs.
function applied() { (set -e && apply_decisions "${1}") > /dev/null 2>&1; }
function items() { jq -r '.[].body' "${state_dir}/comments" | grep -c '^- '; }

echo "== three overlapping runs, the last line met after the first run looked"
reset_state
pr_text="$(lines 11)" && one="$(evaluated)"
pr_text="$(lines 12)" && two="$(evaluated)" && three="$(evaluated)"
applied "${one}"
applied "${two}"
applied "${three}"
check "each line once" "$(items)" 12
check "each line quoted" "$(jq -r '.[].body' "${state_dir}/comments" | grep -oE 'contains "text [0-9]+" in master after v1`: ' | sort -u | wc -l)" 12
check "the last comment" "$(jq -r '.[11].body | split("\n")[1]' "${state_dir}/comments")" \
	'- `git https://github.com/a/b.git contains "text 12" in master after v1`: https://github.com/a/b.git: in master as [0123456789ab](https://github.com/a/b/commit/0123456789ab)'
check "label" "$(cat "${state_dir}/label")" removed
check "a later run adds nothing" "$(evaluated | jq '.[0].comments | length')" 0

echo "== the comments cannot be read again"
reset_state
pr_text="$(lines 1)" && one="$(evaluated)"
touch "${state_dir}/fail"
applied "${one}"
check "the run fails" "$?" 1
check "nothing posted" "$(items)" 0
check "label untouched" "$([[ -e "${state_dir}/label" ]] || echo untouched)" untouched
rm "${state_dir}/fail"
applied "$(evaluated)"
check "the next run comments" "$(items)" 1

echo "== a backtick in the line"
reset_state
# shellcheck disable=SC2016
pr_text='Notify-when: git https://github.com/a/b.git contains "x ` @someone" in master after v1'
applied "$(evaluated)"
check "stays inside the quote" "$(jq -r '.[0].body' "${state_dir}/comments" | grep -c '^- `[^`]*@someone[^`]*`: ')" 1

echo "== two overlapping runs, the dependencies met"
reset_state
fake_state=open
pr_text="Depends-on: #5" && one="$(evaluated)" && two="$(evaluated)"
applied "${one}"
applied "${two}"
check "one comment" "$(jq 'length' "${state_dir}/comments")" 1
check "it is the met comment" "$(jq -r '.[0].body | split("\n")[0]' "${state_dir}/comments")" "All dependencies are met:"
check "both runs set the status" "$(grep -c posted "${state_dir}/status")" 2
check "a later run adds nothing" "$(evaluated | jq '.[0].comments | length')" 0
pr_text=$'Depends-on: #5\nDepends-on: #6'
applied "$(evaluated)"
check "other lines get their own comment" "$(jq 'length' "${state_dir}/comments")" 2

if ((failures > 0)); then
	echo "${failures} failed"
	exit 1
fi
echo "all passed"
