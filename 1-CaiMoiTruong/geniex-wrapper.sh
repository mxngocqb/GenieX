#!/bin/sh
# GenieX Docker wrapper for Qualcomm QCS8550 (Kalama).
# Install on the DEVICE as /usr/local/bin/geniex  (chmod +x).
#
# Runs the GenieX CLI inside the qualcomm/geniex container while bind-mounting the
# host's Qualcomm userspace so NPU (Hexagon HTP) / GPU (Adreno) acceleration works.
set -eu

docker_bin=${GENIEX_DOCKER_BIN:-docker}
image=${GENIEX_IMAGE:-qualcomm/geniex:latest}
host_datadir=${GENIEX_HOST_DATADIR:-/data/geniex}
qcom_libdir=${GENIEX_QCOM_LIBDIR:-/usr/lib}
qti_root=${GENIEX_QTI_ROOT:-/opt/qti}
adreno_opencl=${GENIEX_ADRENO_OPENCL:-$qti_root/usr/lib/libOpenCL.so.adreno}
affinity_guard=${GENIEX_AFFINITY_GUARD:-/usr/local/lib/geniex/libgeniex-affinity-guard.so}
geniex_log=${GENIEX_LOG:-warn}
affinity_guard_log=${GENIEX_AFFINITY_GUARD_LOG:-0}

if ! command -v "$docker_bin" >/dev/null 2>&1; then
    printf '%s\n' \
        "level=ERROR component=geniex-wrapper event=missing_dependency dependency=$docker_bin" >&2
    exit 127
fi

# Mount sources must be absolute and free of characters that would break --volume/--mount parsing.
for required_dir in "$host_datadir" "$qcom_libdir" "$qti_root" "$qti_root/usr/lib"; do
    case "$required_dir" in
        /*) ;;
        *)
            printf '%s\n' \
                "level=ERROR component=geniex-wrapper event=invalid_path path=$required_dir" >&2
            exit 64
            ;;
    esac
    case "$required_dir" in
        *:*|*,*)
            printf '%s\n' \
                "level=ERROR component=geniex-wrapper event=invalid_mount_path path=$required_dir" >&2
            exit 64
            ;;
    esac
    if [ ! -d "$required_dir" ]; then
        printf '%s\n' \
            "level=ERROR component=geniex-wrapper event=missing_directory path=$required_dir" >&2
        exit 66
    fi
done

for required_file in "$adreno_opencl" "$affinity_guard"; do
    case "$required_file" in
        /*) ;;
        *)
            printf '%s\n' \
                "level=ERROR component=geniex-wrapper event=invalid_path path=$required_file" >&2
            exit 64
            ;;
    esac
    case "$required_file" in
        *:*|*,*)
            printf '%s\n' \
                "level=ERROR component=geniex-wrapper event=invalid_mount_path path=$required_file" >&2
            exit 64
            ;;
    esac
    if [ ! -f "$required_file" ]; then
        printf '%s\n' \
            "level=ERROR component=geniex-wrapper event=missing_file path=$required_file" >&2
        exit 66
    fi
done

container_ld_path="/opt/geniex:/opt/qcom-lib:$qti_root/usr/lib"

# --privileged is required for /dev/adsprpc-smd* (FastRPC to the cDSP) and /dev/dma_heap.
# LD_PRELOAD of the affinity guard neutralises CPU-pinning calls the Android kernel rejects.
exec "$docker_bin" run --rm -i --privileged \
    --volume "$host_datadir:/data" \
    --volume "$qcom_libdir:/opt/qcom-lib:ro" \
    --volume "$qti_root:$qti_root:ro" \
    --mount "type=bind,src=$adreno_opencl,dst=/opt/geniex/libOpenCL.so.1,readonly" \
    --mount "type=bind,src=$affinity_guard,dst=/opt/geniex/libgeniex-affinity-guard.so,readonly" \
    --env GENIEX_DATADIR=/data \
    --env "LD_LIBRARY_PATH=$container_ld_path" \
    --env LD_PRELOAD=/opt/geniex/libgeniex-affinity-guard.so \
    --env "GENIEX_LOG=$geniex_log" \
    --env "GENIEX_AFFINITY_GUARD_LOG=$affinity_guard_log" \
    "$image" \
    geniex "$@"
