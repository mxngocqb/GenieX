#!/bin/sh
# Preflight check for GenieX-on-Docker on a Qualcomm QCS8550 board. Run on the DEVICE.
# Prints one PASS/FAIL line per requirement and exits non-zero if anything failed.
set -u

fails=0

report() {
    # report <PASS|FAIL> <label> [detail]
    printf '%-5s %-34s %s\n' "$1" "$2" "${3:-}"
    [ "$1" = FAIL ] && fails=$((fails + 1))
    return 0
}

check_file() {
    if [ -e "$2" ]; then report PASS "$1" "$2"; else report FAIL "$1" "missing: $2"; fi
}

echo "── platform ─────────────────────────────────────────────────"
report INFO "soc machine" "$(cat /sys/devices/soc0/machine 2>/dev/null || echo unknown)"
report INFO "kernel" "$(uname -r)"
report INFO "cpus / mem" "$(nproc) cores, $(free -h | awk '/^Mem:/{print $2}')"

echo "── docker ───────────────────────────────────────────────────"
if command -v docker >/dev/null 2>&1; then
    report PASS "docker binary" "$(docker --version)"
else
    report FAIL "docker binary" "not in PATH"
fi

if [ "$(systemctl is-active docker 2>/dev/null)" = active ]; then
    report PASS "docker service" active
else
    report FAIL "docker service" "$(systemctl is-active docker 2>/dev/null || echo unknown)"
fi

if docker run --rm hello-world >/dev/null 2>&1; then
    report PASS "docker can run containers" "hello-world ok"
else
    report FAIL "docker can run containers" "check iptables-legacy / runc 1.1.15"
fi

if docker image inspect "${GENIEX_IMAGE:-qualcomm/geniex:latest}" >/dev/null 2>&1; then
    report PASS "geniex image present" "${GENIEX_IMAGE:-qualcomm/geniex:latest}"
else
    report FAIL "geniex image present" "docker pull qualcomm/geniex:latest"
fi

echo "── npu / gpu devices ────────────────────────────────────────"
check_file "fastrpc (cDSP) device" /dev/adsprpc-smd
check_file "dma-buf heap" /dev/dma_heap
check_file "adreno gpu device" /dev/kgsl-3d0

echo "── qualcomm host libraries ──────────────────────────────────"
check_file "QNN HTP v73 stub" /usr/lib/libQnnHtpV73Stub.so
check_file "fastrpc client lib" /usr/lib/libcdsprpc.so
check_file "adreno opencl" "${GENIEX_ADRENO_OPENCL:-/opt/qti/usr/lib/libOpenCL.so.adreno}"
check_file "affinity guard" "${GENIEX_AFFINITY_GUARD:-/usr/local/lib/geniex/libgeniex-affinity-guard.so}"

echo "── geniex data dir ──────────────────────────────────────────"
datadir=${GENIEX_HOST_DATADIR:-/data/geniex}
check_file "data directory" "$datadir"
if [ -f "$datadir/config.json" ]; then
    report PASS "chipset config" "$(tr -d ' \n' < "$datadir/config.json")"
else
    report FAIL "chipset config" "missing $datadir/config.json — expected {\"chipset\":\"qcs8550\"}"
fi

echo "── geniex wrapper ───────────────────────────────────────────"
if [ -x /usr/local/bin/geniex ]; then
    report PASS "wrapper installed" /usr/local/bin/geniex
    if ver=$(geniex --version --skip-update 2>&1); then
        report PASS "wrapper runs" "$(echo "$ver" | tr '\n' ' ')"
    else
        report FAIL "wrapper runs" "$(echo "$ver" | tail -1)"
    fi
else
    report FAIL "wrapper installed" "missing /usr/local/bin/geniex"
fi

echo
if [ "$fails" -eq 0 ]; then
    echo "All checks passed."
else
    echo "$fails check(s) FAILED — see README section 11 (Xử lý sự cố)."
fi
exit "$fails"
