#!/bin/sh
# Start the GenieX OpenAI-compatible server on the DEVICE with the port published.
#
# The plain `geniex` wrapper does not publish ports, so the server would only be
# reachable inside the container. This script runs the same container with -p.
#
#   ./geniex-serve.sh              # start on 0.0.0.0:18181, NPU
#   ./geniex-serve.sh stop         # stop
#   ./geniex-serve.sh logs         # follow logs
set -eu

image=${GENIEX_IMAGE:-qualcomm/geniex:latest}
host_datadir=${GENIEX_HOST_DATADIR:-/data/geniex}
qcom_libdir=${GENIEX_QCOM_LIBDIR:-/usr/lib}
qti_root=${GENIEX_QTI_ROOT:-/opt/qti}
adreno_opencl=${GENIEX_ADRENO_OPENCL:-$qti_root/usr/lib/libOpenCL.so.adreno}
affinity_guard=${GENIEX_AFFINITY_GUARD:-/usr/local/lib/geniex/libgeniex-affinity-guard.so}
container_name=${GENIEX_CONTAINER:-geniex-server}
port=${GENIEX_PORT:-18181}
compute=${GENIEX_COMPUTE:-npu}
keepalive=${GENIEX_KEEPALIVE:-300}

case "${1:-start}" in
    stop)
        exec docker stop "$container_name"
        ;;
    logs)
        exec docker logs -f "$container_name"
        ;;
    start) ;;
    *)
        printf 'usage: %s [start|stop|logs]\n' "$0" >&2
        exit 64
        ;;
esac

docker rm -f "$container_name" >/dev/null 2>&1 || true

docker run --rm -d --name "$container_name" --privileged \
    --publish "$port:$port" \
    --volume "$host_datadir:/data" \
    --volume "$qcom_libdir:/opt/qcom-lib:ro" \
    --volume "$qti_root:$qti_root:ro" \
    --mount "type=bind,src=$adreno_opencl,dst=/opt/geniex/libOpenCL.so.1,readonly" \
    --mount "type=bind,src=$affinity_guard,dst=/opt/geniex/libgeniex-affinity-guard.so,readonly" \
    --env GENIEX_DATADIR=/data \
    --env "LD_LIBRARY_PATH=/opt/geniex:/opt/qcom-lib:$qti_root/usr/lib" \
    --env LD_PRELOAD=/opt/geniex/libgeniex-affinity-guard.so \
    --env "GENIEX_LOG=${GENIEX_LOG:-info}" \
    "$image" \
    geniex serve --host "0.0.0.0:$port" -c "$compute" --keepalive "$keepalive"

printf 'geniex-server listening on 0.0.0.0:%s (compute=%s)\n' "$port" "$compute"
printf 'test:  curl http://127.0.0.1:%s/v1/models\n' "$port"
