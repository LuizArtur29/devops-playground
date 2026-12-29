
#!/usr/bin/env sh

set -eu

# ============================================================
# Paths and configuration
# ============================================================

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
BACKEND_DIR="$ROOT_DIR/backend"

HOST_UID="$(id -u)"
HOST_GID="$(id -g)"

BUILDER_IMAGE="helpdesk-builder:wolfi"
RUNTIME_IMAGE="helpdesk-api:wolfi"
FINAL_IMAGE="${RUNTIME_IMAGE}-amd64"

APKO_LOCK_MODE="${APKO_LOCK_MODE:-existing}"

# ============================================================
# Pinned tool images
# ============================================================

WOLFI_IMAGE="cgr.dev/chainguard/wolfi-base@sha256:d59fd2d1d21e913b12a8d56064e9aaf61f818289bd18b17132a0c4fde2358cea"

MELANGE_IMAGE="cgr.dev/chainguard/melange@sha256:3285b57ff3d6f241993f181c1cb154a590ec3ade8c3f6d987686b42693d27afe"

APKO_IMAGE="cgr.dev/chainguard/apko@sha256:f6dbda3021cc40d9b2fef4f9a8a884218221dab549aed51a5e94193cbaf5a083" # v1.5.21

BUILDER_CONTAINER=""

# ============================================================
# Cleanup
# ============================================================

cleanup() {
    if [ -n "$BUILDER_CONTAINER" ]; then
        docker rm -f "$BUILDER_CONTAINER" >/dev/null 2>&1 || true
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ============================================================
# Validate environment
# ============================================================

echo "==> Validating build environment"

for command in docker id; do
    if ! command -v "$command" >/dev/null 2>&1; then
        echo "ERROR: Required command not found: $command" >&2
        exit 1
    fi
done

if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker daemon is unavailable" >&2
    exit 1
fi

case "$APKO_LOCK_MODE" in
    existing|regenerate)
        ;;
    *)
        echo "ERROR: Invalid APKO_LOCK_MODE: $APKO_LOCK_MODE" >&2
        echo "Allowed values: existing, regenerate" >&2
        exit 1
        ;;
esac

echo "==> Validating required files"

for file in \
    "$BACKEND_DIR/Dockerfile" \
    "$BACKEND_DIR/melange.yaml" \
    "$BACKEND_DIR/apko.yaml" \
    "$BACKEND_DIR/melange.rsa" \
    "$BACKEND_DIR/melange.rsa.pub"
do
    if [ ! -f "$file" ]; then
        echo "ERROR: Required file not found: $file" >&2
        exit 1
    fi
done

if [ "$APKO_LOCK_MODE" = "existing" ] &&
   [ ! -f "$BACKEND_DIR/apko.lock.json" ]; then
    echo "ERROR: apko.lock.json not found" >&2
    exit 1
fi

# ============================================================
# Build application
# ============================================================

echo "==> Building application with Wolfi builder"

docker build \
    --target builder \
    -t "$BUILDER_IMAGE" \
    "$BACKEND_DIR"

# ============================================================
# Extract JAR
# ============================================================

echo "==> Extracting application JAR"

mkdir -p "$BACKEND_DIR/target"

BUILDER_CONTAINER="$(docker create "$BUILDER_IMAGE")"

docker cp \
    "$BUILDER_CONTAINER:/workspace/target/backend-0.0.1-SNAPSHOT.jar" \
    "$BACKEND_DIR/target/backend-0.0.1-SNAPSHOT.jar"

docker rm "$BUILDER_CONTAINER" >/dev/null
BUILDER_CONTAINER=""

# ============================================================
# Clean previous artifacts
# ============================================================

echo "==> Removing previous generated artifacts"

docker run --rm \
    -v "$BACKEND_DIR:/work" \
    "$WOLFI_IMAGE" \
    sh -c 'rm -rf /work/packages /work/helpdesk-api.tar'

# ============================================================
# Melange - Build signed APK
# ============================================================

echo "==> Building signed APK with Melange"

docker run --rm \
    --privileged \
    -v "$BACKEND_DIR:/work" \
    -w /work \
    "$MELANGE_IMAGE" \
    build melange.yaml \
    --signing-key melange.rsa \
    --arch x86_64

echo "==> Fixing Melange artifact ownership"

docker run --rm \
    -v "$BACKEND_DIR:/work" \
    "$WOLFI_IMAGE" \
    chown -R "$HOST_UID:$HOST_GID" /work/packages

# ============================================================
# apko - Lockfile management
# ============================================================

if [ "$APKO_LOCK_MODE" = "regenerate" ]; then
    echo "==> Generating apko lockfile"

    docker run --rm \
        -v "$BACKEND_DIR:/work" \
        -w /work \
        "$APKO_IMAGE" \
        lock apko.yaml

    echo "==> Fixing apko lockfile ownership"

    docker run --rm \
        -v "$BACKEND_DIR:/work" \
        "$WOLFI_IMAGE" \
        chown "$HOST_UID:$HOST_GID" /work/apko.lock.json
else
    echo "==> Using existing apko lockfile"
fi

# ============================================================
# apko - Build OCI image
# ============================================================

echo "==> Building OCI image with apko"

docker run --rm \
    -v "$BACKEND_DIR:/work" \
    -w /work \
    "$APKO_IMAGE" \
    build apko.yaml \
    "$RUNTIME_IMAGE" \
    helpdesk-api.tar \
    --lockfile apko.lock.json

echo "==> Fixing apko artifact ownership"

docker run --rm \
    -v "$BACKEND_DIR:/work" \
    "$WOLFI_IMAGE" \
    chown "$HOST_UID:$HOST_GID" /work/helpdesk-api.tar

# ============================================================
# Load OCI image
# ============================================================

echo "==> Loading OCI image into Docker"

docker load \
    -i "$BACKEND_DIR/helpdesk-api.tar"

if [ -n "${BUILD_INPUTS_FILE:-}" ]; then
    jq -n \
        --arg lockMode "$APKO_LOCK_MODE" \
        --arg architecture "${FINAL_IMAGE##*-}" \
        --arg wolfi "$WOLFI_IMAGE" \
        --arg melange "$MELANGE_IMAGE" \
        --arg apko "$APKO_IMAGE" \
        '{lockMode: $lockMode, architecture: $architecture, toolImages: [$wolfi, $melange, $apko]}' \
        > "$BUILD_INPUTS_FILE"
fi

# ============================================================
# Build summary
# ============================================================

echo ""
echo "============================================"
echo "  Wolfi Image Build Completed Successfully"
echo "============================================"
echo ""
echo "Builder image: $BUILDER_IMAGE"
echo "Runtime image: $FINAL_IMAGE"
echo "Lockfile mode: $APKO_LOCK_MODE"
echo ""
echo "Run runtime validation:"
echo "  ./scripts/validate-image.sh $FINAL_IMAGE"
echo ""
