#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Qualcomm Technologies, Inc. and/or its subsidiaries.
#
# Check the state the boot firmware hands over to Linux: the boot CPU, the
# number of CPUs brought up, the exception level every CPU entered the
# kernel at, KVM and its mode, the TEE driver and the PSCI CPU idle mode.
# Optionally check build IDs and bring up CPUs left offline by maxcpus.
# Each check but the CPU count is skipped when its parameter is empty.

# shellcheck disable=SC1091
. ../../lib/sh-test-lib
OUTPUT="$(pwd)/output"
RESULT_FILE="${OUTPUT}/result.txt"
export RESULT_FILE

BOOT_CPU=""
CPUS=""
EXCEPTION_LEVEL=""
KVM=""
TEE=""
PSCI_MODE=""

FINGERPRINT=""
LINUX_FINGERPRINT=""
ROOTFS_FINGERPRINT=""
ROOTFS_FILES="/etc/issue /etc/os-release"
FIRMWARE_FINGERPRINT=""

MAXCPUS=""
ALLOW_CAPABILITY_CONFLICT="true"

usage() {
    echo "Usage: $0 [-b <boot cpu mpidr>] [-c <cpus>] [-e <EL1|EL2>]" 1>&2
    echo "          [-k <any|vhe|nvhe|protected>] [-t <optee|any>] [-p <osi|pc>]" 1>&2
    echo "          [-f <fingerprint>] [-l <linux ID>] [-r <rootfs ID>] [-R <rootfs files>]" 1>&2
    echo "          [-F <firmware ID|none>] [-n <maxcpus|auto>] [-a <true|false>]" 1>&2
    exit 1
}

while getopts "b:c:e:k:t:p:f:l:r:R:F:n:a:h" o; do
    case "$o" in
        b) BOOT_CPU="${OPTARG}" ;;
        c) CPUS="${OPTARG}" ;;
        e) EXCEPTION_LEVEL="${OPTARG}" ;;
        k) KVM="${OPTARG}" ;;
        t) TEE="${OPTARG}" ;;
        p) PSCI_MODE="${OPTARG}" ;;
        f) FINGERPRINT="${OPTARG}" ;;
        l) LINUX_FINGERPRINT="${OPTARG}" ;;
        r) ROOTFS_FINGERPRINT="${OPTARG}" ;;
        R) ROOTFS_FILES="${OPTARG}" ;;
        F) FIRMWARE_FINGERPRINT="${OPTARG}" ;;
        n) MAXCPUS="${OPTARG}" ;;
        a) ALLOW_CAPABILITY_CONFLICT="${OPTARG}" ;;
        h|*) usage ;;
    esac
done

create_out_dir "${OUTPUT}"
DMESG="${OUTPUT}/dmesg.txt"
have_log=true
if ! dmesg > "${DMESG}"; then
    warn_msg "cannot read the kernel log"
    have_log=false
fi
SYS_CPU=/sys/devices/system/cpu

# The boot CPU is the one the firmware started Linux on.
boot_cpu="$(sed -n 's/.*Booting Linux on physical CPU \(0x[0-9a-fA-F]*\).*/\1/p' "${DMESG}" | head -n 1)"
info_msg "boot CPU: ${boot_cpu:-unknown}"
if ! "${have_log}" || [ -z "${BOOT_CPU}" ]; then
    report_skip "boot-cpu"
elif [ -z "${boot_cpu}" ]; then
    info_msg "no 'Booting Linux on physical CPU' line in the kernel log"
    report_fail "boot-cpu"
elif [ "$(printf '%d' "${boot_cpu}")" -eq "$(printf '%d' "${BOOT_CPU}")" ]; then
    report_pass "boot-cpu"
else
    info_msg "expected boot CPU ${BOOT_CPU}"
    report_fail "boot-cpu"
fi

online="$(cat "${SYS_CPU}/online")"
present="$(cat "${SYS_CPU}/present")"
n_online="$(cpu_list_count "${online}")"
n_present="$(cpu_list_count "${present}")"
info_msg "CPUs online ${online} (${n_online}), present ${present} (${n_present})"
grep -E "smp: Brought up|SMP: Total of" "${DMESG}"
if [ -n "${MAXCPUS}" ]; then
    cmdline="$(tr ' ' '\n' < /proc/cmdline | sed -n 's/^maxcpus=//p' | tail -n 1)"
    [ "${MAXCPUS}" != auto ] || MAXCPUS="${cmdline}"
    if [ -z "${MAXCPUS}" ]; then
        report_skip "maxcpus-cmdline"
        report_skip "maxcpus-all-online"
    elif [ "${cmdline}" = "${MAXCPUS}" ]; then
        report_pass "maxcpus-cmdline"
    else
        info_msg "expected maxcpus=${MAXCPUS}, got ${cmdline:-none}"
        report_fail "maxcpus-cmdline"
    fi
fi
expected="${MAXCPUS:-${CPUS:-${n_present}}}"
if [ "${n_online}" -eq "${expected}" ]; then
    add_metric "cpus-online" "pass" "${n_online}" "cpus"
else
    info_msg "expected ${expected} CPUs online"
    add_metric "cpus-online" "fail" "${n_online}" "cpus"
fi

# The kernel compares the exception level every CPU entered at.
if ! "${have_log}" || [ -z "${EXCEPTION_LEVEL}" ]; then
    report_skip "cpus-exception-level"
else
    grep -E "CPU: (All CPU\(s\) started at|CPUs started in inconsistent modes)" "${DMESG}"
    if grep -q "CPU: All CPU(s) started at ${EXCEPTION_LEVEL}" "${DMESG}"; then
        report_pass "cpus-exception-level"
    else
        info_msg "not all CPUs started at ${EXCEPTION_LEVEL}"
        report_fail "cpus-exception-level"
    fi
fi

if ! "${have_log}" || [ -z "${KVM}" ] || [ "${KVM}" = "none" ]; then
    report_skip "kvm-initialized"
else
    grep -E "kvm \[[0-9]+\]: .*mode initialized successfully|kvm \[[0-9]+\]: .*error|kvm: " "${DMESG}"
    # arm64/kvm prints "kvm [N]: [Hyp |Protected ][n|h]VHE[+NV2] mode
    # initialized successfully".
    case "${KVM}" in
        vhe) mode="\]: VHE(\+NV2)? mode initialized successfully" ;;
        nvhe) mode="Hyp nVHE(\+NV2)? mode initialized successfully" ;;
        protected) mode="Protected [hn]VHE(\+NV2)? mode initialized successfully" ;;
        *) mode="mode initialized successfully" ;;
    esac
    if grep -E "kvm \[[0-9]+\]: " "${DMESG}" | grep -qE "${mode}"; then
        report_pass "kvm-initialized"
    else
        info_msg "no 'kvm: ${mode}' line in the kernel log"
        report_fail "kvm-initialized"
    fi
fi

if [ -z "${TEE}" ] || [ "${TEE}" = "none" ]; then
    report_skip "tee-driver"
    report_skip "tee-device"
else
    grep -E "optee: |tee: " "${DMESG}"
    if "${have_log}" && [ "${TEE}" = "optee" ]; then
        if grep -q "optee: initialized driver" "${DMESG}"; then
            report_pass "tee-driver"
        else
            report_fail "tee-driver"
        fi
    else
        report_skip "tee-driver"
    fi
    if [ -c /dev/tee0 ]; then
        report_pass "tee-device"
    else
        report_fail "tee-device"
    fi
fi

# cpuidle-psci-domain reports the mode it set up the CPU PM domains in.
grep -E "psci: |CPU PM domain|OSI mode" "${DMESG}"
if ! "${have_log}" || [ -z "${PSCI_MODE}" ]; then
    report_skip "psci-cpu-pm-domain-mode"
else
    case "${PSCI_MODE}" in
        osi|OSI) mode="OSI" ;;
        *) mode="PC" ;;
    esac
    if grep -q "Initialized CPU PM domain topology using ${mode} mode" "${DMESG}"; then
        report_pass "psci-cpu-pm-domain-mode"
    else
        info_msg "CPU PM domains are not in ${mode} mode"
        report_fail "psci-cpu-pm-domain-mode"
    fi
fi

LINUX_FINGERPRINT="${LINUX_FINGERPRINT:-${FINGERPRINT}}"
ROOTFS_FINGERPRINT="${ROOTFS_FINGERPRINT:-${FINGERPRINT}}"
FIRMWARE_FINGERPRINT="${FIRMWARE_FINGERPRINT:-${FINGERPRINT}}"
if [ -z "${LINUX_FINGERPRINT}" ]; then
    report_skip "fingerprint-linux"
elif grep -qF -- "${LINUX_FINGERPRINT}" /proc/version; then
    report_pass "fingerprint-linux"
else
    info_msg "${LINUX_FINGERPRINT} is not in /proc/version"
    report_fail "fingerprint-linux"
fi

if [ -z "${ROOTFS_FINGERPRINT}" ]; then
    report_skip "fingerprint-rootfs"
else
    found=""
    checked=""
    for f in ${ROOTFS_FILES}; do
        [ -r "${f}" ] || continue
        checked="${checked} ${f}"
        if grep -qF -- "${ROOTFS_FINGERPRINT}" "${f}"; then
            found="${f}"
            break
        fi
    done
    if [ -n "${found}" ]; then
        info_msg "rootfs: ${ROOTFS_FINGERPRINT} found in ${found}"
        report_pass "fingerprint-rootfs"
    elif [ -z "${checked}" ]; then
        info_msg "none of ${ROOTFS_FILES} is readable"
        report_skip "fingerprint-rootfs"
    else
        info_msg "${ROOTFS_FINGERPRINT} is not in${checked}"
        report_fail "fingerprint-rootfs"
    fi
fi

dmi=/sys/class/dmi/id/bios_version
if [ -z "${FIRMWARE_FINGERPRINT}" ] || [ "${FIRMWARE_FINGERPRINT}" = none ]; then
    info_msg "no firmware fingerprint given"
    report_skip "fingerprint-firmware-dmi"
elif [ -r "${dmi}" ]; then
    info_msg "DMI BIOS version: $(cat "${dmi}")"
    if grep -qF -- "${FIRMWARE_FINGERPRINT}" "${dmi}"; then
        report_pass "fingerprint-firmware-dmi"
    else
        report_fail "fingerprint-firmware-dmi"
    fi
else
    info_msg "no SMBIOS BIOS version"
    report_skip "fingerprint-firmware-dmi"
fi

# A refused CPU drops out of the present mask, so use the original count.
if [ -n "${MAXCPUS}" ]; then
    refused=0
    failed=0
    unknown=0
    for n in $(cpu_list_expand "${present}"); do
        c="${SYS_CPU}/cpu${n}"
        [ -f "${c}/online" ] || continue
        [ "$(cat "${c}/online")" = 1 ] && continue
        if bounded 20 sh -c 'echo 1 > "$1"' sh "${c}/online" && [ "$(cat "${c}/online")" = 1 ]; then
            report_pass "cpu${n}-online"
            continue
        fi
        # The refusal is logged after the boot snapshot.
        if ! "${have_log}" || ! dmesg > "${OUTPUT}/hotplug.txt" 2>/dev/null; then
            if [ "${ALLOW_CAPABILITY_CONFLICT}" = true ] || [ "${ALLOW_CAPABILITY_CONFLICT}" = True ]; then
                report_skip "cpu${n}-online"
                unknown=$((unknown + 1))
            else
                report_fail "cpu${n}-online"
                failed=$((failed + 1))
            fi
            continue
        fi
        grep -E "CPU${n}: (Detected conflict|will not boot|failed to come online|died)" "${OUTPUT}/hotplug.txt" | tail -n 3
        if grep -q "CPU features: CPU${n}: Detected conflict for capability" "${OUTPUT}/hotplug.txt" &&
           { [ "${ALLOW_CAPABILITY_CONFLICT}" = "true" ] || [ "${ALLOW_CAPABILITY_CONFLICT}" = "True" ]; }; then
            info_msg "cpu${n} refused by the kernel capability check"
            report_skip "cpu${n}-online"
            refused=$((refused + 1))
        else
            report_fail "cpu${n}-online"
            failed=$((failed + 1))
        fi
    done

    online="$(cat ${SYS_CPU}/online)"
    info_msg "after hotplug: online ${online}, present $(cat ${SYS_CPU}/present), ${refused} refused, ${failed} failed"
    if [ "${failed}" -gt 0 ] || [ "$(cpu_list_count "${online}")" -ne $((n_present - refused - unknown)) ]; then
        add_metric "maxcpus-all-online" "fail" "$(cpu_list_count "${online}")" "cpus"
    elif [ "${unknown}" -gt 0 ]; then
        report_skip "maxcpus-all-online"
    else
        add_metric "maxcpus-all-online" "pass" "$(cpu_list_count "${online}")" "cpus"
    fi
fi
exit 0
