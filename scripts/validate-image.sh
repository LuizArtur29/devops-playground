
#!/usr/bin/env bash

set -Eeuo pipefail

IMAGE="${1:-helpdesk-api:wolfi-amd64}"

EXPECTED_USER="65532"
EXPECTED_JAVA="/usr/lib/jvm/java-21-openjdk/bin/java"
EXPECTED_JAR="/app/app.jar"

CONTAINER_ID=""
FILESYSTEM_LIST=""

cleanup() {
    if [[ -n "$CONTAINER_ID" ]]; then
        docker rm -f "$CONTAINER_ID" >/dev/null 2>&1 || true
    fi

    if [[ -n "$FILESYSTEM_LIST" ]]; then
        rm -f "$FILESYSTEM_LIST"
    fi
}

trap cleanup EXIT

echo "==> Checking image: $IMAGE"

docker image inspect "$IMAGE" >/dev/null

echo "==> Validating non-root user"

IMAGE_USER="$(docker image inspect "$IMAGE" \
    --format '{{.Config.User}}')"

if [[ "$IMAGE_USER" != "$EXPECTED_USER" ]]; then
    echo "FAIL: Expected UID $EXPECTED_USER, got $IMAGE_USER" >&2
    exit 1
fi

echo "==> Validating entrypoint"

ENTRYPOINT="$(docker image inspect "$IMAGE" \
    --format '{{json .Config.Entrypoint}}')"

if [[ "$ENTRYPOINT" != "[\"$EXPECTED_JAVA\"]" ]]; then
    echo "FAIL: Unexpected entrypoint: $ENTRYPOINT" >&2
    exit 1
fi

echo "==> Validating command"

IMAGE_CMD="$(docker image inspect "$IMAGE" \
    --format '{{json .Config.Cmd}}')"

if [[ "$IMAGE_CMD" != "[\"-jar\",\"$EXPECTED_JAR\"]" ]]; then
    echo "FAIL: Unexpected command: $IMAGE_CMD" >&2
    exit 1
fi

echo "==> Validating Java 21"

JAVA_OUTPUT="$(docker run --rm \
    --entrypoint "$EXPECTED_JAVA" \
    "$IMAGE" \
    -version 2>&1)"

echo "$JAVA_OUTPUT"

if ! grep -q 'openjdk version "21\.' <<< "$JAVA_OUTPUT"; then
    echo "FAIL: Expected OpenJDK 21" >&2
    exit 1
fi

echo "==> Inspecting runtime filesystem"

CONTAINER_ID="$(docker create "$IMAGE")"
FILESYSTEM_LIST="$(mktemp)"

docker export "$CONTAINER_ID" | tar -tf - > "$FILESYSTEM_LIST"

check_absent() {
    local path="$1"
    local normalized="${path#/}"

    if grep -Fxq "$normalized" "$FILESYSTEM_LIST" ||
       grep -Fxq "./$normalized" "$FILESYSTEM_LIST"; then
        echo "FAIL: Unexpected file found: $path" >&2
        exit 1
    fi
}

check_present() {
    local path="$1"
    local normalized="${path#/}"

    if ! grep -Fxq "$normalized" "$FILESYSTEM_LIST" &&
       ! grep -Fxq "./$normalized" "$FILESYSTEM_LIST"; then
        echo "FAIL: Required file not found: $path" >&2
        exit 1
    fi
}

echo "==> Validating application JAR"
check_present "$EXPECTED_JAR"

echo "==> Validating Java binary"
check_present "$EXPECTED_JAVA"

echo "==> Validating shell absence"
check_absent "/bin/sh"

echo "==> Validating APK package manager absence"
check_absent "/sbin/apk"

echo "==> Runtime validation passed"
