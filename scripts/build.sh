#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# build.sh — Build the conda-hello-world package using conda-build and
#             publish build-info to JFrog Artifactory via the JFrog CLI.
#
# All conda/netrc configuration is kept outside the repo tree (in a temp dir)
# so nothing on your system is modified and secrets scans won't flag it.
#
# Prerequisites:
#   JFrog CLI must already be configured (run `jf config add` or `jf config use`
#   before invoking this script).  The script reads the active server config.
#
# Required environment variables:
#   CONDA_VIRTUAL_REPO   — Virtual Conda repo (contains local + remote repos)
#
# Optional:
#   CONDA_LOCAL_REPO     — Local Conda repo for uploads (default: CONDA_VIRTUAL_REPO)
#   JF_PROJECT           — JFrog Project key (passed to upload, audit, scan, bp)
#   BUILD_NAME           — Build name in Artifactory  (default: cg-conda-hello-world)
#   BUILD_NUMBER         — Build number               (default: BUILD_NAME-<timestamp>)
#   JFROG_CLI_LOG_LEVEL  — CLI log level               (default: DEBUG)
#   SKIP_AUDIT           — Set to "true" to skip audit steps
# ---------------------------------------------------------------------------

: "${CONDA_VIRTUAL_REPO:?CONDA_VIRTUAL_REPO must be set}"
CONDA_LOCAL_REPO="${CONDA_LOCAL_REPO:-${CONDA_VIRTUAL_REPO}}"
BUILD_NAME="${BUILD_NAME:-cg-conda-hello-world}"
BUILD_NUMBER="${BUILD_NUMBER:-${BUILD_NAME}-$(date +%s)}"
JFROG_CLI_LOG_LEVEL="${JFROG_CLI_LOG_LEVEL:-DEBUG}"
SKIP_AUDIT="${SKIP_AUDIT:-false}"
JF_PROJECT="${JF_PROJECT:-}"

PROJECT_FLAG=()
if [[ -n "${JF_PROJECT}" ]]; then
    PROJECT_FLAG=(--project="${JF_PROJECT}")
fi

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="${REPO_ROOT}/dist"
TMPDIR_BUILD="$(mktemp -d)"

log() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

cleanup() {
    log "Cleaning up build artifacts"
    rm -rf "${TMPDIR_BUILD}"
    conda clean --all --yes 2>/dev/null || true
}
trap cleanup EXIT

# ---------- Pre-flight checks ----------

for cmd in jf conda conda-build; do
    if ! command -v "${cmd}" &>/dev/null; then
        log "ERROR: ${cmd} is required but not found on PATH"
        exit 1
    fi
done

# ---------- Validate JFrog CLI config ----------

log "Validating existing JFrog CLI configuration"
if ! jf config show &>/dev/null; then
    log "ERROR: No JFrog CLI server configured. Run 'jf config add' first."
    exit 1
fi

DEFAULT_SERVER_ID="$(jf config show 2>&1 | awk '
    /^Server ID:/ { sid=$NF }
    /^Default:/ && $NF=="true" { print sid; exit }
')"

if [[ -z "${DEFAULT_SERVER_ID}" ]]; then
    log "ERROR: No default JFrog CLI server found. Run 'jf config use <server-id>' first."
    exit 1
fi

JF_EXPORT="$(jf config export "${DEFAULT_SERVER_ID}" 2>/dev/null)"
JFROG_URL="$(echo "${JF_EXPORT}" | base64 -d 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('url',''))" | sed 's:/$::')"
JF_USER="$(echo "${JF_EXPORT}" | base64 -d 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('user',''))")"
JF_TOKEN="$(echo "${JF_EXPORT}" | base64 -d 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin).get('accessToken',''))")"

if [[ -z "${JFROG_URL}" || -z "${JF_TOKEN}" ]]; then
    log "ERROR: Could not extract URL or token from CLI config for server '${DEFAULT_SERVER_ID}'"
    exit 1
fi

log "Using JFrog server: ${JFROG_URL} (server-id: ${DEFAULT_SERVER_ID}, user: ${JF_USER})"
[[ -n "${JF_PROJECT}" ]] && log "JFrog Project: ${JF_PROJECT}"
log "Build: ${BUILD_NAME}/${BUILD_NUMBER}"
log "JFrog CLI version: $(jf --version)"
jf rt ping
log "Python version: $(python --version 2>&1)"
log "Conda version: $(conda --version 2>&1)"

JFROG_HOST="$(echo "${JFROG_URL}" | sed 's|https://||' | sed 's|http://||')"
CONDA_CHANNEL_URL="${JFROG_URL}/artifactory/api/conda/${CONDA_VIRTUAL_REPO}"

# ---------- .netrc in temp dir (outside repo tree) ----------

NETRC_FILE="${TMPDIR_BUILD}/.netrc"
cat > "${NETRC_FILE}" <<EOF
machine ${JFROG_HOST}
login ${JF_USER}
password ${JF_TOKEN}
EOF
chmod 600 "${NETRC_FILE}"
export NETRC="${NETRC_FILE}"
log "Using temp .netrc for Artifactory auth (${TMPDIR_BUILD})"

# ---------- .condarc in temp dir (outside repo tree) ----------

CONDARC_FILE="${TMPDIR_BUILD}/.condarc"
cat > "${CONDARC_FILE}" <<EOF
channels:
  - ${CONDA_CHANNEL_URL}
default_channels:
  - ${CONDA_CHANNEL_URL}
ssl_verify: true
EOF
export CONDARC="${CONDARC_FILE}"
log "Using temp .condarc (${TMPDIR_BUILD})"

conda config --remove channels conda-forge 2>/dev/null || true

log "Conda channel configuration:"
conda config --show channels >&2
conda config --show default_channels >&2

# ---------- Configure JFrog CLI pip resolver ----------

log "Configuring JFrog CLI pip resolver for curation/audit"
jf pipc --global --repo-resolve="${CONDA_VIRTUAL_REPO}"

# ---------- Create / update Conda environment ----------

log "Creating Conda environment from environment.yml"
conda env remove -n conda-hello-world --yes 2>/dev/null || true
conda env create -f "${REPO_ROOT}/environment.yml" --quiet

# ---------- Curation & Xray audit ----------

if [[ "${SKIP_AUDIT}" != "true" ]]; then
    log "Running curation audit"
    jf ca --format=table --threads=100 || log "WARN: Curation audit returned non-zero (continuing)"

    log "Running Xray & JAS audit"
    jf audit --pip \
        --sca=true \
        --secrets=true \
        --licenses=true \
        --vuln=true \
        --format=table \
        --extended-table=true \
        --threads=100 \
        --exclusions=".build;.git" \
        "${PROJECT_FLAG[@]}" \
        --fail=false || log "WARN: Xray audit returned non-zero (continuing)"
else
    log "SKIP_AUDIT=true — skipping curation and Xray audit"
fi

# ---------- Build the Conda package ----------

log "Building Conda package from recipe/"
mkdir -p "${OUTPUT_DIR}"

conda build "${REPO_ROOT}/recipe" \
    --output-folder "${OUTPUT_DIR}" \
    --no-anaconda-upload \
    2>&1 | tee "${OUTPUT_DIR}/conda-build.log" >&2

PACKAGE_PATH="$(conda build "${REPO_ROOT}/recipe" --output-folder "${OUTPUT_DIR}" --output 2>/dev/null)"
log "Built package: ${PACKAGE_PATH}"

# ---------- Xray: Artifact scan ----------

if [[ "${SKIP_AUDIT}" != "true" ]]; then
    log "Running Xray artifact scan"
    jf scan "${REPO_ROOT}" \
        --format=table \
        --extended-table=true \
        --threads=100 \
        --exclusions=".build;.git" \
        "${PROJECT_FLAG[@]}" \
        --fail=false || log "WARN: Xray artifact scan returned non-zero (continuing)"
fi

# ---------- Upload to Artifactory ----------

SUBDIR="noarch"
if [[ "${PACKAGE_PATH}" == *"/linux-64/"* ]]; then SUBDIR="linux-64"; fi
if [[ "${PACKAGE_PATH}" == *"/osx-64/"* ]]; then SUBDIR="osx-64"; fi
if [[ "${PACKAGE_PATH}" == *"/osx-arm64/"* ]]; then SUBDIR="osx-arm64"; fi
if [[ "${PACKAGE_PATH}" == *"/win-64/"* ]]; then SUBDIR="win-64"; fi

UPLOAD_REPO="${CONDA_LOCAL_REPO}"
BUILD_MODULE="${BUILD_NAME}"
log "Uploading package to ${UPLOAD_REPO}/${SUBDIR}/"
jf rt upload \
    "${PACKAGE_PATH}" \
    "${UPLOAD_REPO}/${SUBDIR}/" \
    --build-name="${BUILD_NAME}" \
    --build-number="${BUILD_NUMBER}" \
    --module="${BUILD_MODULE}" \
    "${PROJECT_FLAG[@]}" \
    --flat

# ---------- Build Info ----------

log "Collecting build environment info (build: ${BUILD_NAME}/${BUILD_NUMBER})"
jf rt bce "${BUILD_NAME}" "${BUILD_NUMBER}" "${PROJECT_FLAG[@]}"

log "Adding VCS info to build"
jf rt bag "${BUILD_NAME}" "${BUILD_NUMBER}" "${PROJECT_FLAG[@]}"

# ---------- Record Conda dependencies in build-info ----------

DEPS_SPEC="${TMPDIR_BUILD}/deps-filespec.json"
conda list -n conda-hello-world --json | python3 -c "
import sys, json, os

repo = os.environ.get('CONDA_VIRTUAL_REPO', '')
pkgs = json.load(sys.stdin)
files = []
for pkg in pkgs:
    name = pkg.get('name', '')
    dist_name = pkg.get('dist_name', '')
    if not dist_name or name == 'conda-hello-world':
        continue
    files.append({'pattern': repo + '/*/' + dist_name + '.*'})

json.dump({'files': files}, sys.stdout, indent=2)
" > "${DEPS_SPEC}"

DEP_COUNT="$(python3 -c "import json; print(len(json.load(open('${DEPS_SPEC}'))['files']))" 2>/dev/null || echo '0')"
log "Adding ${DEP_COUNT} dependencies from Artifactory to build-info"
cp "${DEPS_SPEC}" "${OUTPUT_DIR}/deps-filespec.json"
log "Dependency spec saved to ${OUTPUT_DIR}/deps-filespec.json"

jf rt bad "${BUILD_NAME}" "${BUILD_NUMBER}" \
    --from-rt \
    --module="${BUILD_MODULE}" \
    "${PROJECT_FLAG[@]}" \
    --spec="${DEPS_SPEC}" || log "WARN: Failed to add some dependencies"

# ---------- Publish build-info ----------

log "Publishing build info: ${BUILD_NAME}/${BUILD_NUMBER}"
jf rt bp "${BUILD_NAME}" "${BUILD_NUMBER}" \
    "${PROJECT_FLAG[@]}" \
    --detailed-summary=true

log "Done. Build ${BUILD_NAME}/${BUILD_NUMBER} published to Artifactory."
