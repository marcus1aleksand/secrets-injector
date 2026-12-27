#!/usr/bin/env bash
# Regression tests for the secrets-injector chart rendering.
#
# These tests pin the rendered output for the cases that used to be broken:
#
#  * ClusterSecretStore is a cluster-scoped resource, so it must not carry a
#    metadata.namespace.
#  * The Azure Key Vault ServicePrincipal authentication used to crash the
#    render with a nil pointer, because values.yaml documented the client id
#    and client secret keys at the wrong level.
#  * The Helm ownership annotations were hardcoded, so they did not match the
#    release the chart was installed with.
#
# Run with: bash scripts/helm-render-test.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHART_DIR="${REPO_ROOT}/chart"

FAILURES=0

pass() { printf '  ok   - %s\n' "$1"; }

fail_case() {
  printf '  FAIL - %s\n' "$1"
  FAILURES=$((FAILURES + 1))
}

assert_contains() {
  local description="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$description"
  else
    fail_case "$description (expected to find '$needle')"
  fi
}

assert_not_contains() {
  local description="$1" haystack="$2" needle="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    pass "$description"
  else
    fail_case "$description (expected NOT to find '$needle')"
  fi
}

assert_render_fails() {
  local description="$1"
  shift
  local output
  if output="$(helm template secrets-injector "$CHART_DIR" "$@" 2>&1)"; then
    fail_case "$description (expected the render to fail, got: $(printf '%s' "$output" | head -1))"
  else
    pass "$description"
  fi
}

render() {
  helm template secrets-injector "$CHART_DIR" "$@" 2>&1
}

store_of() {
  printf '%s' "$1" | sed -n '/kind: ClusterSecretStore/,$p'
}

echo "secrets-injector helm render tests"

default_render="$(render)"
default_store="$(store_of "$default_render")"

# ClusterSecretStore is cluster-scoped: a namespace on it is rejected by the
# API server.
assert_not_contains "ClusterSecretStore has no namespace" "$default_store" "namespace:"

# The default provider stays on Managed Identity.
assert_contains "default provider uses ManagedIdentity" "$default_store" "authType: ManagedIdentity"

# The ServicePrincipal path renders the secret references instead of crashing.
sp_store="$(store_of "$(render \
  --set clustersecretstore.azurekv.authType=ServicePrincipal \
  --set clustersecretstore.azurekv.tenantid=tenant \
  --set clustersecretstore.azurekv.clientid.name=cid-secret \
  --set clustersecretstore.azurekv.clientid.namespace=cid-ns \
  --set clustersecretstore.azurekv.clientid.id=cid-key \
  --set clustersecretstore.azurekv.clientsecret.name=secret-secret \
  --set clustersecretstore.azurekv.clientsecret.namespace=secret-ns \
  --set clustersecretstore.azurekv.clientsecret.id=secret-key)")"
assert_contains "ServicePrincipal provider is rendered" "$sp_store" "authType: ServicePrincipal"
assert_contains "ServicePrincipal client id is referenced" "$sp_store" "cid-secret"
assert_contains "ServicePrincipal client secret is referenced" "$sp_store" "secret-secret"

# An unknown provider type is rejected with a clear message.
assert_render_fails "unknown providerType fails the render" \
  --set clustersecretstore.providerType=gcp

# ServicePrincipal without the secret references is rejected as well.
assert_render_fails "ServicePrincipal without clientid fails the render" \
  --set clustersecretstore.azurekv.authType=ServicePrincipal

# The Helm ownership annotations follow the release they were rendered for.
release_render="$(render --namespace release-ns)"
assert_contains "release name annotation follows the release" "$release_render" \
  'meta.helm.sh/release-name: "secrets-injector"'
assert_contains "release namespace annotation follows the release" "$release_render" \
  'meta.helm.sh/release-namespace: "release-ns"'

if [[ $FAILURES -gt 0 ]]; then
  printf '\n%d check(s) failed\n' "$FAILURES"
  exit 1
fi

printf '\nAll checks passed\n'
