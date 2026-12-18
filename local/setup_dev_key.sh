#!/usr/bin/env bash
# ==============================================================================
# Antigravity Developer Virtual Key Provisioner
# Idempotently registers the developer virtual key with the LiteLLM gateway.
# ==============================================================================
set -euo pipefail

GATEWAY_URL="${AGY_LLM_GATEWAY_URL:-http://localhost:4000}"
DEV_KEY="${AGY_LLM_GATEWAY_API_KEY:-sk-antigravity-dev-key}"
KEY_ALIAS="${AGY_KEY_ALIAS:-antigravity-dev-key}"
MASTER_KEY="${LITELLM_MASTER_KEY:-}"

# Check for .env file if master key is not passed in the shell environment
if [[ -z "${MASTER_KEY}" ]] && [[ -f .env ]]; then
  MASTER_KEY=$(grep -E '^LITELLM_MASTER_KEY=' .env 2>/dev/null | cut -d '=' -f2- | tr -d ' "' || true)
fi
MASTER_KEY="${MASTER_KEY:-sk-enterprise-demo-key}"

# 1. Verify Gateway connectivity
if ! curl -s -f -o /dev/null --connect-timeout 5 --max-time 10 "${GATEWAY_URL}/health/liveliness" 2>/dev/null && \
   ! curl -s -f -o /dev/null --connect-timeout 5 --max-time 10 "${GATEWAY_URL}/health" 2>/dev/null; then
  echo "  [FAIL] Gateway is not reachable on ${GATEWAY_URL}" >&2
  echo "         Start the gateway first: podman compose up -d (or podman-compose up -d)" >&2
  exit 1
fi

# 2. Check if developer virtual key is already active and authorized
HTTP_AUTH=$(curl -s -o /dev/null -w "%{http_code}" \
  --connect-timeout 5 --max-time 10 \
  -H "Authorization: Bearer ${DEV_KEY}" \
  "${GATEWAY_URL}/v1/models" 2>/dev/null || echo "000")

if [[ "${HTTP_AUTH}" == "200" ]]; then
  echo "  [PASS] Developer virtual key already active (alias: ${KEY_ALIAS})"
  exit 0
fi

# 3. Provision developer virtual key via LiteLLM Key Management API
TMP_RESP=$(mktemp)
trap 'rm -f "${TMP_RESP}"' EXIT

HTTP_GEN=$(curl -s -w "%{http_code}" \
  --connect-timeout 5 --max-time 15 \
  -o "${TMP_RESP}" \
  -X POST "${GATEWAY_URL}/key/generate" \
  -H "Authorization: Bearer ${MASTER_KEY}" \
  -H "Content-Type: application/json" \
  -d "{
    \"key\": \"${DEV_KEY}\",
    \"key_alias\": \"${KEY_ALIAS}\",
    \"models\": [\"gemini-3.8-flash\", \"gemini-3.1-pro-preview\", \"gemini-3.1-flash-lite\", \"gpt-oss-120b-maas\"]
  }" 2>/dev/null || echo "000")

if [[ "${HTTP_GEN}" == "200" ]]; then
  echo "  [PASS] Generated developer virtual key: ${DEV_KEY} (alias: ${KEY_ALIAS})"
  exit 0
elif grep -qi "already exists" "${TMP_RESP}" 2>/dev/null; then
  echo "  [PASS] Developer virtual key already registered (alias: ${KEY_ALIAS})"
  exit 0
else
  echo "  [FAIL] Failed to generate developer virtual key (HTTP ${HTTP_GEN})" >&2
  if [[ -s "${TMP_RESP}" ]]; then
    sed 's/^/         /' "${TMP_RESP}" | head -n 5 >&2
  fi
  exit 1
fi
