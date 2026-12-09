#!/bin/bash
# Checks of the docker image: build, contents and the entrypoint startup without a device.
# IMAGE overrides the tag of the tested image (it is built when missing, REBUILD=true builds it anyway),
# PLATFORM its platform: linux/amd64 (the adb of platform-tools) or linux/arm64 (the adb of Alpine).
source "$(dirname "$0")/lib.sh"
cd "$REPO" || exit 1

IMAGE="${IMAGE:-mcloud-android-connector:test}"
PLATFORM="${PLATFORM:-linux/amd64}"

PREFIX="mcloud-android-connector-test-$$"

require_cmd docker
docker info > /dev/null 2>&1 || skip "requires a running docker daemon"

# cleanup: removes the containers of the adb server, stop and peer filter checks and the network of the latter
# called by the EXIT trap of lib.sh
# shellcheck disable=SC2329
cleanup() {
  docker rm --force "${PREFIX}-server" "${PREFIX}-stop" "${PREFIX}-filter" "${PREFIX}-peer" "${PREFIX}-other" > /dev/null 2>&1
  docker network rm "${PREFIX}-net" > /dev/null 2>&1
}

# in_image <command...>: runs the command in a new container of the image instead of the entrypoint
in_image() {
  docker run --rm --platform "$PLATFORM" --entrypoint "$1" "$IMAGE" "${@:2}" 2>&1
}

# run_image <docker run options...>: the output of the entrypoint in $OUT, its exit status in $STATUS
run_image() {
  OUT="$(docker run --rm --platform "$PLATFORM" "$@" "$IMAGE" 2>&1)"
  STATUS=$?
}

section "build"
if [[ "${REBUILD:-false}" != "true" ]] && docker image inspect "$IMAGE" > /dev/null 2>&1; then
  skip_check "image builds" "$IMAGE exists, REBUILD=true builds it again"
elif docker build --progress=plain --platform "$PLATFORM" --provenance=false --tag "$IMAGE" . > "${WORK}/build.log" 2>&1; then
  pass "image builds"
else
  fail "image builds" "docker build failed" "$(tail -100 "${WORK}/build.log")"
  finish
fi

section "contents"
ARCH="${PLATFORM#linux/}"
if [[ "$ARCH" == "amd64" ]]; then
  check_contains "adb of platform-tools works" "Version 37.0.1" "$(in_image adb version)"
else
  check_contains "adb of Alpine works" "Version 37.0.0p1" "$(in_image adb version)"
fi
check_contains "the adb protocol of the adb servers of the hosts" "Android Debug Bridge version 1.0.41" "$(in_image adb version)"
check "the image is built for PLATFORM" "$ARCH" "$(docker image inspect "$IMAGE" --format '{{.Architecture}}')"
for file in /opt/zebrunner/entrypoint.sh /opt/zebrunner/util/logger.sh /opt/zebrunner/util/debug.sh /opt/zebrunner/util/peerfilter.sh \
  /usr/local/bin/adb /usr/local/bin/usbreset /usr/sbin/iptables /usr/sbin/ip6tables; do
  if in_image test -x "$file" > /dev/null; then
    pass "${file} is executable"
  else
    fail "${file} is executable" "not executable" "$(in_image ls -l "$file")"
  fi
done
if [[ "$ARCH" == "amd64" ]]; then
  check_contains "libc++ of adb is next to it" "/usr/local/bin/libc++.so" "$(in_image ls /usr/local/bin/libc++.so)"
fi
check_contains "usbreset works" "Usage:" "$(in_image usbreset)"
check_contains "usbreset is the build of tools/usbreset (its strategies)" "[-i|-u|-a]" "$(in_image usbreset --help 2>&1)"
check "usbreset fails for a missing device" "1" "$(in_image sh -c 'usbreset /dev/bus/usb/001/999 > /dev/null 2>&1; echo $?')"
# -w: a number of milliseconds from 0 to 60000, checked before the device
for value in abc 5s -1 60001 4294968; do
  output="$(in_image sh -c "usbreset -w ${value} /dev/bus/usb/001/999 2>&1; echo \"exit \$?\"")"
  check_contains "usbreset -w ${value} is refused" "-w: '${value}' is not a number of milliseconds from 0 to 60000" "$output"
  check_contains "usbreset -w ${value} exits with 1" "exit 1" "$output"
done
check_contains "usbreset -w 60000 is accepted" "/dev/bus/usb/001/999: open:" \
  "$(in_image sh -c 'usbreset -w 60000 /dev/bus/usb/001/999 2>&1')"
check_not_contains "the downloads are removed" "platform-tools" "$(in_image ls /tmp)"

section "pinned versions"
# the packages of the 'apk add' command of the stage of the platform (base-<arch>) are name=version
installed="$(in_image apk list --installed)"
packages="$(awk -v stage="AS base-${ARCH}" '/^FROM / { in_stage = index($0, stage) > 0 } in_stage' Dockerfile |
  awk '/apk add --no-cache/ { found = 1 } found { print } found && !/\\$/ { exit }' |
  grep -oE '[a-z0-9][a-z0-9.+_-]*=[^ \\]+')"
for package in $packages; do
  check_contains "${package%%=*} ${package#*=} is installed" "${package%%=*}-${package#*=} " "$installed"
done

section "configuration"
config="$(docker image inspect "$IMAGE" --format '{{json .Config}}')"
check_contains "entrypoint" '"Entrypoint":["/opt/zebrunner/entrypoint.sh"]' "$config"
# the literal text of the image configuration
# shellcheck disable=SC2016
check_contains "healthcheck checks the device state on ADB_PORT" 'adb -P \"${ADB_PORT}\" get-state' "$config"
check_contains "healthcheck every minute, every 10 s while the container starts" '"Interval":60000000000,"Timeout":5000000000,"StartPeriod":120000000000,"StartInterval":10000000000' "$config"
for env in ANDROID_DEVICE= DEVICE_BUS= ADB_PORT=5037 ADB_POLLING_SEC=5 LOGGER_LEVEL=INFO DEBUG=false DEBUG_TIMEOUT=3600 VERBOSE=false \
  ADB_TRANSPORT_SERVER= ADB_TRANSPORT_SERIAL= ADB_TRANSPORT_PORT=5555 CONNECTOR_PEERS= PEER_FILTER_INTERVAL=2; do
  check_contains "default ${env}" "\"${env}\"" "$config"
done

section "startup"
# the unreachable remote device is retried 10 times, then the entrypoint asks for a restart
run_image --env ANDROID_DEVICE=127.0.0.1:1 --env ADB_POLLING_SEC=0 --env ADB_PORT=5038
check_contains "banner" $'\xe2\x94\x81\xe2\x94\x81 mcloud-android-connector ' "$OUT"
check_contains "the adb server answers on ADB_PORT" "failed to connect to" "$OUT"
check_not_contains "the adb clients do not start another server" "daemon not running" "$OUT"
check_contains "unreachable remote device is reported" "Device 127.0.0.1:1 is not connected!" "$OUT"
check "unreachable remote device exits with 1" "1" "$STATUS"

# without a USB device the boot wait ends after its retries
run_image --env ADB_POLLING_SEC=0
check_contains "missing USB device is reported" "Potentially device is not fully booted yet!" "$OUT"
check "missing USB device exits with 1" "1" "$STATUS"

# the adb clients would start a server without remote access, so a stopped adb server ends the entrypoint
docker run --detach --name "${PREFIX}-server" --platform "$PLATFORM" --env ANDROID_DEVICE=127.0.0.1:1 \
  --env ADB_POLLING_SEC=3 "$IMAGE" > /dev/null
sleep 5
docker exec "${PREFIX}-server" pkill -f 'server nodaemon'
STATUS="$(docker wait "${PREFIX}-server")"
OUT="$(docker logs "${PREFIX}-server" 2>&1)"
check_contains "stopped adb server is reported" "Adb server is not running. Restarting!" "$OUT"
check_not_contains "stopped adb server ends the connect retries" "is not connected!" "$OUT"
check "stopped adb server exits with 1" "1" "$STATUS"

# docker stop: the entrypoint is PID 1, it stops at once in a wait (the boot wait without a device)
docker run --detach --name "${PREFIX}-stop" --platform "$PLATFORM" --env ADB_POLLING_SEC=60 "$IMAGE" > /dev/null
sleep 5
started="$SECONDS"
docker stop --time 30 "${PREFIX}-stop" > /dev/null
check "docker stop ends the entrypoint at once, without SIGKILL" "true" \
  "$([[ $((SECONDS - started)) -lt 10 ]] && echo true || echo false)"
check "docker stop exits with 0" "0" "$(docker inspect "${PREFIX}-stop" --format '{{.State.ExitCode}}')"
check_contains "the stop is logged" "Stopped. Exiting!" "$(docker logs "${PREFIX}-stop" 2>&1)"

section "peer filter"
# the connector of a device with the peer filter of CONNECTOR_PEERS: the peer connects to the adb server, another
# container of the network does not
docker network create "${PREFIX}-net" > /dev/null
for name in peer other; do
  docker run --detach --name "${PREFIX}-${name}" --net "${PREFIX}-net" --platform "$PLATFORM" --entrypoint sleep "$IMAGE" 300 > /dev/null
done
docker run --detach --name "${PREFIX}-filter" --net "${PREFIX}-net" --platform "$PLATFORM" --cap-add NET_ADMIN \
  --env ANDROID_DEVICE=127.0.0.1:1 --env ADB_POLLING_SEC=30 --env CONNECTOR_PEERS="${PREFIX}-peer" "$IMAGE" > /dev/null
sleep 8
check_contains "the filter accepts the peer and drops the others" "-j ACCEPT
-A MCLOUD_PEERS -j DROP" "$(docker exec "${PREFIX}-filter" iptables -S MCLOUD_PEERS 2>&1)"
check "the peer reaches the adb server" "OKAY" \
  "$(docker exec "${PREFIX}-peer" sh -c "printf '000chost:version' | nc -w 5 ${PREFIX}-filter 5037 | head -c 4" 2>&1)"
check "another container does not" "" \
  "$(docker exec "${PREFIX}-other" sh -c "printf '000chost:version' | nc -w 5 ${PREFIX}-filter 5037 | head -c 4" 2>&1)"
check "the healthcheck and the adb clients of the container use the loopback" "OKAY" \
  "$(docker exec "${PREFIX}-filter" sh -c "printf '000chost:version' | nc -w 5 127.0.0.1 5037 | head -c 4" 2>&1)"
check_contains "the peers are logged" "Peer filter: ${PREFIX}-peer (" "$(docker logs "${PREFIX}-filter" 2>&1)"
docker rm --force "${PREFIX}-filter" > /dev/null 2>&1
run_image --env ANDROID_DEVICE=127.0.0.1:1 --env CONNECTOR_PEERS="${PREFIX}-peer"
check_contains "without NET_ADMIN the filter is a configuration error" "The peer filter of CONNECTOR_PEERS can not be installed" "$OUT"
check "without NET_ADMIN the connector exits with 0" "0" "$STATUS"
check_not_contains "without NET_ADMIN no adb server" "Connecting to:" "$OUT"

section "configuration validation"
run_image --env ADB_PORT=abc
check_contains "invalid ADB_PORT is reported" "ADB_PORT must be a non-negative integer, but it is 'abc'." "$OUT"
check_contains "invalid configuration ends the entrypoint" "Invalid configuration. Exiting!" "$OUT"
run_image --env ADB_TRANSPORT_SERVER=host.docker.internal
check_contains "invalid ADB_TRANSPORT_SERVER is reported" "ADB_TRANSPORT_SERVER must be <host>:<port>" "$OUT"
check "invalid configuration exits with 0" "0" "$STATUS"

finish
