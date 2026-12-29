#!/usr/bin/env bash
set -euo pipefail

build_inputs=${1:?Pass the build inputs JSON file}
evidence_dir=${2:?Pass the build evidence directory}

repository="${GITHUB_SERVER_URL:?}/${GITHUB_REPOSITORY:?}"
workflow="${GITHUB_WORKFLOW_REF#"$GITHUB_REPOSITORY/"}"
profile="$repository/blob/dev/docs/docker/container-image-supply-chain.md"
invocation="$repository/actions/runs/${GITHUB_RUN_ID:?}/attempts/${GITHUB_RUN_ATTEMPT:?}"
commit="$(git rev-parse HEAD)"

if [[ "$commit" != "${GITHUB_SHA:?}" ]]; then
    echo "Checked-out commit does not match GITHUB_SHA" >&2
    exit 1
fi

sha256_file() {
    local checksum
    checksum="$(sha256sum < "$1")"
    printf '%s\n' "${checksum%% *}"
}

archive_sha="$(sha256_file backend/helpdesk-api.tar)"
lock_sha="$(sha256_file "$evidence_dir/apko.lock.json")"
image_sbom_sha="$(sha256_file "$evidence_dir/sbom/sbom-x86_64.spdx.json")"
index_sbom_sha="$(sha256_file "$evidence_dir/sbom/sbom-index.spdx.json")"

jq -en \
    --slurpfile inputs "$build_inputs" \
    --arg repository "$repository" \
    --arg ref "${GITHUB_REF:?}" \
    --arg event "${GITHUB_EVENT_NAME:?}" \
    --arg commit "$commit" \
    --arg workflow "$workflow" \
    --arg workflowSha "${GITHUB_WORKFLOW_SHA:?}" \
    --arg profile "$profile" \
    --arg invocation "$invocation" \
    --arg archiveSha "$archive_sha" \
    --arg lockSha "$lock_sha" \
    --arg imageSbomSha "$image_sbom_sha" \
    --arg indexSbomSha "$index_sbom_sha" '
    def tool_dependency:
        if test("^.+@sha256:[0-9a-f]{64}$") then
            {uri: ("oci://" + .), digest: {sha256: split("@sha256:")[1]}}
        else
            error("Build tool image must be pinned by SHA-256")
        end;
    def byproduct($name; $sha): {name: $name, digest: {sha256: $sha}};

    $inputs[0] as $build
    | {
        buildDefinition: {
            buildType: ($profile + "#tipo-de-build-wolfi"),
            externalParameters: {repository: $repository, ref: $ref, event: $event},
            internalParameters: {
                workflow: $workflow, workflowSha: $workflowSha,
                architecture: $build.architecture, apkoLockMode: $build.lockMode
            },
            resolvedDependencies: (
                [{uri: ("git+" + $repository + "@" + $ref), digest: {gitCommit: $commit}}]
                + ($build.toolImages | map(tool_dependency))
            )
        },
        runDetails: {
            builder: {id: ($profile + "#builder-github-actions")},
            metadata: {invocationId: $invocation},
            byproducts: [
                byproduct("helpdesk-api.tar"; $archiveSha),
                byproduct("apko.lock.json"; $lockSha),
                byproduct("sbom/sbom-x86_64.spdx.json"; $imageSbomSha),
                byproduct("sbom/sbom-index.spdx.json"; $indexSbomSha)
            ]
        }
    }'
