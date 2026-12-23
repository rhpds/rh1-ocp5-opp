#!/bin/bash
# Check the pre-installed lab platform and fill in anything that is missing.
#
# Already provided by the lab catalog, and only checked here:
#   local-cluster, aws-us, RHACM, RHACS, Quay, OpenShift GitOps,
#   Compliance Operator, Trusted Artifact Signer, Zero Trust Workload Identity Manager
#
# Installed or deployed when missing:
#   podman and cosign on this bastion
#   QUAY_USER and QUAY_URL in ~/.bashrc
#   Quay login for podman and cosign, when QUAY_PASSWORD is set
#   Trusted Artifact Signer settings for cosign in ~/.bashrc
#   insecure demo applications on both clusters
#   patient-portal on both clusters, and the Fleet Management application
#   that places it (skupper-patient-demo)
#   Module 2 fixtures on local-cluster (troubleshooting apps, demo logs, demo CPU)
#
# Re-running is safe. Pass --check to report gaps without changing anything.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_ONLY=0
FAILURES=()

DEMO_APPS_REPO="${DEMO_APPS_REPO:-https://github.com/mfosterrox/demo-applications.git}"
DEMO_APPS_REF="${DEMO_APPS_REF:-main}"
DEMO_APPS_DIR="${DEMO_APPS_DIR:-${HOME}/demo-applications}"
COSIGN_VERSION="${COSIGN_VERSION:-v2.6.5}"
QUAY_USER_VALUE="${QUAY_USER_VALUE:-quayadmin}"
CONTEXTS=(local-cluster aws-us)

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log() { echo -e "${GREEN}[setup]${NC} $*"; }
warn() { echo -e "${YELLOW}[setup]${NC} $*"; }
err() { echo -e "${RED}[setup]${NC} $*" >&2; }

fail() {
  FAILURES+=("$1")
  err "$1"
}

usage() {
  echo "Usage: bash setup.sh [--check]"
  echo "  --check   Report what is missing. Do not install or deploy."
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) CHECK_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown option: $1"; usage; exit 2 ;;
  esac
  shift
done

context_exists() {
  oc config get-contexts -o name 2>/dev/null | sed 's|^context/||' | grep -qx "$1"
}

oc_ctx() {
  local ctx="$1"
  shift
  oc --context="$ctx" "$@"
}

require_oc() {
  if ! command -v oc >/dev/null 2>&1; then
    fail "oc is not installed"
    return
  fi
  if ! oc whoami >/dev/null 2>&1; then
    fail "oc is not logged in"
  fi
}

check_contexts() {
  local ctx
  for ctx in "${CONTEXTS[@]}"; do
    if ! context_exists "$ctx"; then
      fail "OpenShift context ${ctx} is missing"
    elif ! oc_ctx "$ctx" whoami >/dev/null 2>&1; then
      fail "OpenShift context ${ctx} is not logged in"
    else
      log "Context ${ctx} is logged in as $(oc_ctx "$ctx" whoami)"
    fi
  done
}

check_platform() {
  local ctx="local-cluster"
  context_exists "$ctx" || return 0

  if oc_ctx "$ctx" get route quay-quay -n quay -o jsonpath='{.spec.host}' >/dev/null 2>&1; then
    log "Quay route is present"
  else
    fail "Quay route quay-quay is missing in namespace quay"
  fi

  if oc_ctx "$ctx" get central -n stackrox -o name >/dev/null 2>&1; then
    log "RHACS Central is present"
  else
    fail "RHACS Central is missing in namespace stackrox"
  fi

  local csvs
  csvs="$(oc_ctx "$ctx" get csv -n openshift-compliance -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}' 2>/dev/null || true)"
  if [[ "$csvs" == *compliance-operator* ]]; then
    log "Compliance Operator is present"
  else
    fail "Compliance Operator is missing in namespace openshift-compliance"
  fi

  local kind url tas_ok=1
  for kind in fulcio rekor tuf; do
    url="$(oc_ctx "$ctx" get "$kind" securesign -n trusted-artifact-signer -o jsonpath='{.status.url}' 2>/dev/null || true)"
    if [[ -z "$url" ]]; then
      tas_ok=0
    fi
  done
  if [[ "$tas_ok" -eq 1 ]]; then
    log "Trusted Artifact Signer is Ready"
  else
    fail "Trusted Artifact Signer is not Ready in namespace trusted-artifact-signer"
  fi

  if oc_ctx "$ctx" get deploy zero-trust-workload-identity-manager-controller-manager \
      -n zero-trust-workload-identity-manager >/dev/null 2>&1; then
    log "Zero Trust Workload Identity Manager is present"
  else
    fail "Zero Trust Workload Identity Manager controller is missing"
  fi

  if oc_ctx "$ctx" get applicationset -n openshift-gitops >/dev/null 2>&1; then
    log "OpenShift GitOps is present"
  else
    fail "OpenShift GitOps is missing in namespace openshift-gitops"
  fi
}

install_package() {
  local bin="$1"
  shift
  if command -v "$bin" >/dev/null 2>&1; then
    log "${bin} is already installed"
    return 0
  fi
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    fail "${bin} is not installed"
    return 0
  fi
  if ! command -v dnf >/dev/null 2>&1; then
    fail "dnf is not available, so ${bin} was not installed"
    return 0
  fi
  log "Installing ${bin}"
  if ! sudo dnf -y install "$@"; then
    fail "Failed to install ${bin}"
  fi
}

install_cosign() {
  if command -v cosign >/dev/null 2>&1 && cosign version >/dev/null 2>&1; then
    log "cosign is already installed ($(command -v cosign))"
    return 0
  fi
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    fail "cosign is not installed"
    return 0
  fi
  local arch goarch tmp
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64) goarch=amd64 ;;
    aarch64|arm64) goarch=arm64 ;;
    *) fail "Unsupported architecture for cosign: ${arch}"; return 0 ;;
  esac
  tmp="$(mktemp)"
  log "Installing cosign ${COSIGN_VERSION}"
  if ! curl -fsSL -o "$tmp" "https://github.com/sigstore/cosign/releases/download/${COSIGN_VERSION}/cosign-linux-${goarch}"; then
    rm -f "$tmp"
    fail "Failed to download cosign ${COSIGN_VERSION}"
    return 0
  fi
  chmod +x "$tmp"
  if ! sudo mv "$tmp" /usr/local/bin/cosign; then
    rm -f "$tmp"
    fail "Failed to install cosign into /usr/local/bin"
    return 0
  fi
  if ! cosign version >/dev/null 2>&1; then
    fail "cosign was installed but does not run"
  fi
}

configure_quay() {
  local ctx="local-cluster" host bashrc
  context_exists "$ctx" || return 0
  host="$(oc_ctx "$ctx" get route quay-quay -n quay -o jsonpath='{.spec.host}' 2>/dev/null || true)"
  host="${host#https://}"
  host="${host#http://}"
  if [[ -z "$host" ]]; then
    fail "Could not read the Quay route, so QUAY_URL was not set"
    return 0
  fi
  log "Quay registry is ${host}"
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    return 0
  fi
  bashrc="${HOME}/.bashrc"
  touch "$bashrc"
  sed -i '/^# rh1-ocp5-opp Quay$/d' "$bashrc"
  sed -i '/^export QUAY_USER=/d' "$bashrc"
  sed -i '/^export QUAY_URL=/d' "$bashrc"
  cat >>"$bashrc" <<EOF

# rh1-ocp5-opp Quay
export QUAY_USER=${QUAY_USER_VALUE}
export QUAY_URL="${host}"
EOF
  export QUAY_USER="${QUAY_USER_VALUE}"
  export QUAY_URL="${host}"
  log "Wrote QUAY_USER and QUAY_URL to ${bashrc}. Run: source ~/.bashrc"
}

configure_supply_chain() {
  local ctx="local-cluster" bashrc issuer fulcio rekor tuf token login_payload old_umask
  context_exists "$ctx" || return 0
  bashrc="${HOME}/.bashrc"

  if [[ -z "${QUAY_URL:-}" || -z "${QUAY_USER:-}" ]]; then
    fail "QUAY_URL is not set, so cosign was not pointed at Trusted Artifact Signer"
    return 0
  fi
  if [[ -z "${QUAY_PASSWORD:-}" ]]; then
    fail "QUAY_PASSWORD is not set, so Quay login and cosign were not configured"
    return 0
  fi
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    return 0
  fi

  issuer="$(oc_ctx "$ctx" get fulcio securesign -n trusted-artifact-signer -o jsonpath='{.spec.config.oidcIssuers[0].issuer}' 2>/dev/null || true)"
  if [[ -z "$issuer" ]]; then
    issuer="$(oc_ctx "$ctx" get fulcio securesign -n trusted-artifact-signer -o jsonpath='{.spec.config.OIDCIssuers[0].Issuer}' 2>/dev/null || true)"
  fi
  if [[ -z "$issuer" ]]; then
    local kk_host
    kk_host="$(oc_ctx "$ctx" get route keycloak -n keycloak -o jsonpath='{.spec.host}' 2>/dev/null || true)"
    if [[ -n "$kk_host" ]]; then
      issuer="https://${kk_host}/realms/keycloak"
    fi
  fi
  fulcio="$(oc_ctx "$ctx" get fulcio securesign -n trusted-artifact-signer -o jsonpath='{.status.url}' 2>/dev/null || true)"
  rekor="$(oc_ctx "$ctx" get rekor securesign -n trusted-artifact-signer -o jsonpath='{.status.url}' 2>/dev/null || true)"
  tuf="$(oc_ctx "$ctx" get tuf securesign -n trusted-artifact-signer -o jsonpath='{.status.url}' 2>/dev/null || true)"
  if [[ -z "$issuer" || -z "$fulcio" || -z "$rekor" || -z "$tuf" ]]; then
    fail "Trusted Artifact Signer URLs are incomplete, so cosign was not configured"
    return 0
  fi

  touch "$bashrc"
  sed -i '/^# rh1-ocp5-opp supply chain$/,/^# rh1-ocp5-opp supply chain end$/d' "$bashrc"
  {
    echo
    echo "# rh1-ocp5-opp supply chain"
    printf 'export TUF_URL=%q\n' "$tuf"
    printf 'export OIDC_ISSUER_URL=%q\n' "$issuer"
    printf 'export COSIGN_FULCIO_URL=%q\n' "$fulcio"
    printf 'export COSIGN_REKOR_URL=%q\n' "$rekor"
    printf 'export COSIGN_MIRROR=%q\n' "$tuf"
    printf 'export COSIGN_ROOT=%q\n' "${tuf}/root.json"
    printf 'export COSIGN_OIDC_CLIENT_ID=%q\n' "trusted-artifact-signer"
    printf 'export COSIGN_OIDC_ISSUER=%q\n' "$issuer"
    printf 'export COSIGN_CERTIFICATE_OIDC_ISSUER=%q\n' "$issuer"
    printf 'export COSIGN_YES=%q\n' "true"
    printf 'export RHTAS_ROOT_PEM=%q\n' "${HOME}/rhtas/fulcio-root.pem"
    echo "# rh1-ocp5-opp supply chain end"
  } >>"$bashrc"
  log "Wrote Trusted Artifact Signer settings to ${bashrc}"

  if ! printf '%s' "$QUAY_PASSWORD" | podman login "https://${QUAY_URL}" -u "$QUAY_USER" --password-stdin >/dev/null; then
    fail "podman login to Quay failed"
  else
    log "podman is logged in to Quay"
  fi
  if ! printf '%s' "$QUAY_PASSWORD" | cosign login "$QUAY_URL" -u "$QUAY_USER" --password-stdin >/dev/null; then
    fail "cosign login to Quay failed"
  else
    log "cosign is logged in to Quay"
  fi

  if ! env \
    TUF_URL="$tuf" \
    OIDC_ISSUER_URL="$issuer" \
    COSIGN_FULCIO_URL="$fulcio" \
    COSIGN_REKOR_URL="$rekor" \
    COSIGN_MIRROR="$tuf" \
    COSIGN_ROOT="${tuf}/root.json" \
    COSIGN_OIDC_CLIENT_ID="trusted-artifact-signer" \
    COSIGN_OIDC_ISSUER="$issuer" \
    COSIGN_CERTIFICATE_OIDC_ISSUER="$issuer" \
    COSIGN_YES="true" \
    cosign initialize >/dev/null; then
    fail "cosign initialize failed"
  else
    log "cosign is initialized for Trusted Artifact Signer"
  fi

  install -d -m 755 "${HOME}/rhtas"
  if ! curl -fsSL "${fulcio}/api/v1/rootCertificate" -o "${HOME}/rhtas/fulcio-root.pem"; then
    fail "Could not download the Fulcio root certificate"
  else
    log "Saved the Fulcio root certificate to ${HOME}/rhtas/fulcio-root.pem"
  fi

  login_payload="$(QUAY_USER="$QUAY_USER" QUAY_PASSWORD="$QUAY_PASSWORD" python3 -c 'import json,os; print(json.dumps({"username":os.environ["QUAY_USER"],"password":os.environ["QUAY_PASSWORD"]}))')"
  token="$(curl -sk -X POST "https://${QUAY_URL}/api/v1/user/login" -H 'Content-Type: application/json' -d "$login_payload" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("token",""))')"
  if [[ -z "$token" ]]; then
    fail "Quay API login failed, so the repository cannot be made public later"
  else
    install -d -m 700 "${HOME}/.config/quay"
    old_umask="$(umask)"
    umask 077
    printf '%s' "$token" > "${HOME}/.config/quay/token"
    umask "$old_umask"
    log "Saved a Quay API token to ${HOME}/.config/quay/token"
  fi

  if oc_ctx "$ctx" get ns patient-portal >/dev/null 2>&1; then
    if oc_ctx "$ctx" create secret docker-registry patient-portal-quay -n patient-portal \
      --docker-server="$QUAY_URL" \
      --docker-username="$QUAY_USER" \
      --docker-password="$QUAY_PASSWORD" \
      --dry-run=client -o yaml | oc_ctx "$ctx" apply -f - >/dev/null; then
      oc_ctx "$ctx" patch serviceaccount default -n patient-portal --type=merge \
        -p '{"imagePullSecrets":[{"name":"patient-portal-quay"}]}' >/dev/null
      log "patient-portal can pull from Quay"
    else
      fail "Could not create the patient-portal Quay pull secret"
    fi
  else
    fail "Namespace patient-portal is missing, so the Quay pull secret was not created"
  fi
}

clone_demo_apps() {
  if [[ -d "${DEMO_APPS_DIR}/.git" ]]; then
    log "demo-applications is already at ${DEMO_APPS_DIR}"
    if [[ "$CHECK_ONLY" -eq 0 ]]; then
      git -C "$DEMO_APPS_DIR" pull --ff-only >/dev/null 2>&1 || warn "Could not fast-forward ${DEMO_APPS_DIR}; using the copy already there"
    fi
    return 0
  fi
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    fail "demo-applications is not cloned at ${DEMO_APPS_DIR}"
    return 0
  fi
  log "Cloning demo-applications"
  if ! git clone --branch "$DEMO_APPS_REF" "$DEMO_APPS_REPO" "$DEMO_APPS_DIR"; then
    fail "Failed to clone ${DEMO_APPS_REPO}"
  fi
}

deploy_insecure_apps() {
  local manifest_root="${DEMO_APPS_DIR}/k8s-deployment-manifests"
  local ctx file applied=0 failed_files=0
  if [[ ! -d "$manifest_root" ]]; then
    if [[ "$CHECK_ONLY" -eq 0 ]]; then
      fail "Insecure application manifests are missing at ${manifest_root}"
    fi
    return 0
  fi
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    for ctx in "${CONTEXTS[@]}"; do
      context_exists "$ctx" || continue
      if oc_ctx "$ctx" get ns juice-shop >/dev/null 2>&1; then
        log "Insecure applications are already on ${ctx}"
      else
        fail "Insecure applications are not deployed on ${ctx}"
      fi
    done
    return 0
  fi
  # Namespace manifests live in -namespaces/. A C-locale sort would apply
  # that directory first because of the leading hyphen. The bastion locale
  # ignores punctuation, so workloads were applied before their namespaces
  # existed and oc returned "namespaces ... not found".
  apply_files() {
    local file ctx
    while IFS= read -r file; do
      [[ -n "$file" ]] || continue
      for ctx in "${CONTEXTS[@]}"; do
        context_exists "$ctx" || continue
        if oc_ctx "$ctx" apply -f "$file" >/dev/null; then
          applied=$((applied + 1))
        else
          failed_files=$((failed_files + 1))
          warn "Apply failed on ${ctx}: ${file#${manifest_root}/}"
        fi
      done
    done
  }

  if [[ -d "${manifest_root}/-namespaces" ]]; then
    apply_files < <(find "${manifest_root}/-namespaces" \( -name '*.yaml' -o -name '*.yml' \) -type f \
      ! -name '* copy.yaml' \
      ! -name '* copy.yml' \
      | LC_ALL=C sort)
  fi
  apply_files < <(find "$manifest_root" \( -name '*.yaml' -o -name '*.yml' \) -type f \
    ! -path '*/-namespaces/*' \
    ! -path '*/emojivoto/*' \
    ! -name '*emojivoto*' \
    ! -name '* copy.yaml' \
    ! -name '* copy.yml' \
    | LC_ALL=C sort)
  log "Applied insecure application manifests (${applied} succeeded, ${failed_files} failed)"
  for ctx in "${CONTEXTS[@]}"; do
    context_exists "$ctx" || continue
    if ! oc_ctx "$ctx" get ns juice-shop >/dev/null 2>&1; then
      fail "juice-shop was not created on ${ctx}"
    fi
  done
}

deploy_patient_portal() {
  local ctx workload_dir="${REPO_ROOT}/setup/workloads/patient-portal"
  if [[ ! -d "$workload_dir" ]]; then
    fail "patient-portal manifests are missing at ${workload_dir}"
    return 0
  fi
  for ctx in "${CONTEXTS[@]}"; do
    context_exists "$ctx" || continue
    if oc_ctx "$ctx" get deploy frontend -n patient-portal >/dev/null 2>&1; then
      log "patient-portal frontend is already on ${ctx}"
      continue
    fi
    if [[ "$CHECK_ONLY" -eq 1 ]]; then
      fail "patient-portal is not deployed on ${ctx}"
      continue
    fi
    log "Deploying patient-portal on ${ctx}"
    if ! oc_ctx "$ctx" apply -f "$workload_dir"; then
      fail "Failed to deploy patient-portal on ${ctx}"
    fi
  done
}

install_perses() {
  local manifest="${REPO_ROOT}/gitops/coo-subscription.yaml"
  local ctx="local-cluster"
  local phase=""
  local attempt
  if [[ ! -f "$manifest" ]]; then
    fail "Cluster Observability Operator manifest is missing at ${manifest}"
    return 0
  fi
  context_exists "$ctx" || return 0
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    phase="$(oc_ctx "$ctx" get csv -n openshift-cluster-observability-operator -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' 2>/dev/null | awk '/^cluster-observability-operator/ {print $2; exit}')"
    if [[ "$phase" == "Succeeded" ]]; then
      log "Cluster Observability Operator is installed on ${ctx}"
    else
      fail "Cluster Observability Operator is not ready on ${ctx}"
    fi
    return 0
  fi
  log "Installing the Cluster Observability Operator on ${ctx}"
  if ! oc_ctx "$ctx" apply -f "$manifest"; then
    fail "Failed to apply the Cluster Observability Operator subscription on ${ctx}"
    return 0
  fi
  for attempt in $(seq 1 30); do
    phase="$(oc_ctx "$ctx" get csv -n openshift-cluster-observability-operator -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' 2>/dev/null | awk '/^cluster-observability-operator/ {print $2; exit}')"
    if [[ "$phase" == "Succeeded" ]]; then
      log "Cluster Observability Operator is ready on ${ctx}"
      if ! oc_ctx "$ctx" apply -f "${REPO_ROOT}/gitops/coo-uiplugin.yaml"; then
        fail "Failed to enable the Perses monitoring plugin on ${ctx}"
      fi
      return 0
    fi
    sleep 10
  done
  fail "Cluster Observability Operator did not become ready on ${ctx}"
}

deploy_module2_fixtures() {
  local manifest="${REPO_ROOT}/setup/module-02/fixtures.yaml"
  local ctx="local-cluster"
  if [[ ! -f "$manifest" ]]; then
    fail "Module 2 fixtures are missing at ${manifest}"
    return 0
  fi
  context_exists "$ctx" || return 0
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    if oc_ctx "$ctx" get deploy frontend -n service-mesh >/dev/null 2>&1 \
      && oc_ctx "$ctx" get pod failing-pod -n mcp-demo-logs >/dev/null 2>&1 \
      && oc_ctx "$ctx" get deploy app-api -n mcp-demo-production >/dev/null 2>&1; then
      log "Module 2 fixtures are present on ${ctx}"
    else
      fail "Module 2 fixtures are not deployed on ${ctx}"
    fi
    return 0
  fi
  log "Deploying Module 2 fixtures on ${ctx}"
  if ! oc_ctx "$ctx" get namespace payments-lab >/dev/null 2>&1; then
    if ! oc_ctx "$ctx" create namespace payments-lab; then
      fail "Failed to create namespace payments-lab on ${ctx}"
      return 0
    fi
  fi
  oc_ctx "$ctx" label namespace payments-lab app.kubernetes.io/part-of=module-02 app.kubernetes.io/name=payments-lab --overwrite >/dev/null
  if ! oc_ctx "$ctx" apply -f "$manifest"; then
    fail "Failed to deploy Module 2 fixtures on ${ctx}"
    return 0
  fi
  if ! oc_ctx "$ctx" get deploy frontend -n service-mesh >/dev/null 2>&1; then
    fail "service-mesh frontend was not created on ${ctx}"
    return 0
  fi
  # Pods created during a node reboot keep NetworkNotReady and FailedMount
  # for about an hour. Lightspeed reports those warnings instead of the fixture.
  log "Restarting service-mesh after the nodes are Ready"
  if ! oc_ctx "$ctx" wait --for=condition=Ready nodes --all --timeout=180s; then
    warn "Nodes were not all Ready. service-mesh events may still mention startup."
  fi
  if ! oc_ctx "$ctx" rollout restart deployment/frontend deployment/backend -n service-mesh; then
    fail "Failed to restart service-mesh deployments on ${ctx}"
    return 0
  fi
  if ! oc_ctx "$ctx" rollout status deployment/frontend deployment/backend -n service-mesh --timeout=180s; then
    fail "service-mesh deployments did not become ready on ${ctx}"
  fi
  local ns
  for ns in service-mesh inventory catalog-service user-imports mcp-demo-logs mcp-demo-production payments-lab; do
    oc_ctx "$ctx" delete events -n "$ns" --field-selector reason=NetworkNotReady --ignore-not-found >/dev/null 2>&1 || true
    oc_ctx "$ctx" delete events -n "$ns" --field-selector reason=FailedMount --ignore-not-found >/dev/null 2>&1 || true
  done
}

place_patient_portal() {
  local gitops="${REPO_ROOT}/setup/gitops/patient-portal.yaml"
  if [[ ! -f "$gitops" ]]; then
    fail "GitOps placement manifest is missing at ${gitops}"
    return 0
  fi
  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    if context_exists local-cluster && oc_ctx local-cluster get applicationset skupper-patient-demo -n openshift-gitops >/dev/null 2>&1; then
      log "Fleet Management application skupper-patient-demo is present"
    else
      fail "Fleet Management application skupper-patient-demo is missing"
    fi
    return 0
  fi
  context_exists local-cluster || return 0
  log "Placing skupper-patient-demo through OpenShift GitOps"
  if ! oc_ctx local-cluster apply -f "$gitops"; then
    fail "Failed to create the skupper-patient-demo placement"
  fi
}

main() {
  log "Checking the lab platform"
  require_oc
  check_contexts
  check_platform
  install_package podman podman
  install_cosign
  configure_quay
  clone_demo_apps
  deploy_insecure_apps
  deploy_patient_portal
  configure_supply_chain
  place_patient_portal
  install_perses
  deploy_module2_fixtures

  echo
  if [[ ${#FAILURES[@]} -eq 0 ]]; then
    log "Lab setup is complete."
    exit 0
  fi
  err "${#FAILURES[@]} problem(s) need attention:"
  local item
  for item in "${FAILURES[@]}"; do
    err "  - ${item}"
  done
  exit 1
}

main
