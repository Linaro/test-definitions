#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Qualcomm Technologies, Inc. and/or its subsidiaries.
#
# CPU hotplug through the firmware (PSCI CPU_OFF and CPU_ON).
#
# Rounds: each hotpluggable CPU goes offline and back online ROUNDS times,
# idle and then under stress-ng load on the other CPUs, then all of them go
# offline together and come back.
#
# Race: one loop per hotpluggable CPU, all in parallel under stress-ng load
# for RACE_SECONDS, takes its CPU offline and at once back online, so that
# CPU_ON reaches the firmware as soon as PSCI AFFINITY_INFO reports the CPU
# off, while other CPUs go off and on around it.
#
# A sysfs write that does not return within TIMEOUT seconds (a CPU_ON or
# CPU_OFF that never completes), a CPU that does not come back, an online
# mask that is not restored, or a PSCI error, warning or oops in the kernel
# log is a failure.

# shellcheck disable=SC1091
. ../../lib/sh-test-lib
OUTPUT="$(pwd)/output"
RESULT_FILE="${OUTPUT}/result.txt"
export RESULT_FILE

ROUNDS=5
RACE_SECONDS=300
TIMEOUT=20
IGNORE=""

usage() {
    echo "Usage: $0 [-r <rounds>] [-s <race seconds>] [-t <timeout>] [-i <ignore regex>]" 1>&2
    exit 1
}

while getopts "r:s:t:i:h" o; do
    case "$o" in
        r) ROUNDS="${OPTARG}" ;;
        s) RACE_SECONDS="${OPTARG}" ;;
        t) TIMEOUT="${OPTARG}" ;;
        i) IGNORE="${OPTARG}" ;;
        h|*) usage ;;
    esac
done

SYS_CPU=/sys/devices/system/cpu

create_out_dir "${OUTPUT}"

# CPUs with an online control that are online now.
cpus=""
for d in "${SYS_CPU}"/cpu[0-9]*; do
    [ -w "${d}/online" ] || continue
    [ "$(cat "${d}/online")" = 1 ] || continue
    cpus="${cpus} ${d##*cpu}"
done
cpus="${cpus# }"
before="$(cat "${SYS_CPU}/online")"
info_msg "online CPUs: ${before}; hotpluggable:${cpus:- none}"
online_count="$(cpu_list_count "${before}")"
if [ -z "${cpus}" ] || [ "${online_count}" -le 1 ]; then
    report_skip "hotplug-all-together"
    report_skip "hotplug-race"
    exit 0
fi

set_online() {
    bounded "${TIMEOUT}" sh -c 'echo "$1" > "$2"' sh "$2" "${SYS_CPU}/cpu$1/online" &&
        [ "$(cat "${SYS_CPU}/cpu$1/online")" = "$2" ]
}

# Keep both writes in one process so that there is no poll between them.
cycle() {
    bounded "$((2 * TIMEOUT))" sh -c 'echo 0 > "$1" && echo 1 > "$1"' sh "${SYS_CPU}/cpu$1/online" &&
        [ "$(cat "${SYS_CPU}/cpu$1/online")" = 1 ]
}

check_mask() {
    after="$(cat "${SYS_CPU}/online")"
    info_msg "online CPUs before ${before}, after ${after}"
    if [ "${after}" = "${before}" ]; then
        report_pass "$1"
    else
        report_fail "$1"
        for c in ${cpus}; do
            set_online "${c}" 1
        done
    fi
}

# The kernel log from here on is this test's. The races print more than
# the log buffer holds, so the log is streamed from /dev/kmsg for the whole
# test and kept from a marker on (log timestamps stop during suspend,
# /proc/uptime does not); the buffer is left intact for later tests.
# Without the marker, or once it has left the buffer, the whole log is
# checked.
marker="cpu-hotplug: start $$"
kmsg_mark "${marker}" || marker=""
kmsg_pid=""
if [ -r /dev/kmsg ]; then
    cat /dev/kmsg > "${OUTPUT}/kmsg.txt" 2>/dev/null &
    kmsg_pid=$!
fi

for load in idle load; do
    if [ "${load}" = load ] && ! cpu_load_start 3600; then
        warn_msg "stress-ng not found: running without load"
    fi
    for c in ${cpus}; do
        result=pass
        r=1
        while [ "${r}" -le "${ROUNDS}" ]; do
            if ! set_online "${c}" 0 || ! set_online "${c}" 1; then
                warn_msg "cpu${c}: ${load} round ${r} failed"
                set_online "${c}" 1
                result=fail
                break
            fi
            r=$((r + 1))
        done
        "report_${result}" "hotplug-${load}-cpu${c}"
    done
    [ "${load}" = load ] && cpu_load_stop
done

# All together, but one CPU stays online: where every CPU is hotpluggable
# (cpu0 included), the first one in the list. The races run on the same
# CPUs, since the last online CPU refuses to go offline.
together="${cpus}"
# shellcheck disable=SC2086
if [ "$(set -- ${cpus}; echo $#)" -ge "${online_count}" ]; then
    together="${cpus#* }"
fi
result=pass
for c in ${together}; do
    set_online "${c}" 0 || result=fail
done
for c in ${together}; do
    set_online "${c}" 1 || result=fail
done
"report_${result}" "hotplug-all-together"
check_mask "hotplug-online-mask-restored"

if [ "${RACE_SECONDS}" -gt 0 ]; then
    cpu_load_start $((RACE_SECONDS + 120)) || warn_msg "racing without stress-ng"
    end=$(( $(date +%s) + RACE_SECONDS ))
    pids=""
    for c in ${together}; do
        (
            n=0
            f=0
            while [ "$(date +%s)" -lt "${end}" ]; do
                if cycle "${c}"; then
                    n=$((n + 1))
                else
                    f=$((f + 1))
                    warn_msg "cpu${c}: race cycle ${n} failed"
                    set_online "${c}" 1 || break
                fi
            done
            echo "${n} ${f}" > "${OUTPUT}/race-cpu${c}"
        ) &
        pids="${pids} $!"
    done
    for p in ${pids}; do
        wait "${p}"
    done
    cpu_load_stop
    total=0
    result=pass
    for c in ${together}; do
        # shellcheck disable=SC2046
        set -- $(cat "${OUTPUT}/race-cpu${c}" 2>/dev/null || echo "0 1")
        total=$((total + $1))
        info_msg "cpu${c}: ${1} race cycles, ${2} failed"
        if [ "$2" = 0 ] && [ "$1" -gt 0 ]; then
            add_metric "race-cpu${c}" pass "$1" cycles
        else
            result=fail
            add_metric "race-cpu${c}" fail "$1" cycles
        fi
    done
    add_metric "race-total-cycles" "${result}" "${total}" cycles
    check_mask "race-online-mask-restored"
else
    report_skip "hotplug-race"
fi

pattern="${KERNEL_ERROR_RE}|[Ff]ailed to come online|CPU[0-9]+: [Ff]ailed|[Pp][Ss][Cc][Ii]: .*([Ff]ail|[Ee]rror)|hung_task"
if [ -n "${kmsg_pid}" ] && kill -0 "${kmsg_pid}" 2>/dev/null; then
    kill "${kmsg_pid}"
    wait "${kmsg_pid}" 2>/dev/null
    # /dev/kmsg prefixes the message with comma-separated fields and a semicolon.
    sed -n 's/^[^;]*;//p' "${OUTPUT}/kmsg.txt" > "${OUTPUT}/dmesg.txt"
elif dmesg > "${OUTPUT}/dmesg.txt" 2>/dev/null; then
    warn_msg "the kernel log was not streamed: lines pushed out of the log buffer are not checked"
else
    warn_msg "cannot read the kernel log"
    report_skip "hotplug-kernel-clean"
    exit 0
fi
dmesg_since_mark "${marker}" "${OUTPUT}/dmesg.txt" > "${OUTPUT}/dmesg-test.txt"
info_msg "$(wc -l < "${OUTPUT}/dmesg-test.txt") kernel log lines during the test"
grep -E "[Pp][Ss][Cc][Ii]|[Cc][Pp][Uu][0-9]+: (shutdown|killed|failed)|${pattern}" "${OUTPUT}/dmesg-test.txt" | tail -n 40
if [ -n "${IGNORE}" ]; then
    grep -E "${pattern}" "${OUTPUT}/dmesg-test.txt" | grep -v -E -- "${IGNORE}" > "${OUTPUT}/issues.txt"
else
    grep -E "${pattern}" "${OUTPUT}/dmesg-test.txt" > "${OUTPUT}/issues.txt"
fi
bad="$(wc -l < "${OUTPUT}/issues.txt")"
if [ "${bad}" = 0 ]; then
    report_pass "hotplug-kernel-clean"
else
    add_metric "hotplug-kernel-clean" "fail" "${bad}" "lines"
fi
exit 0
