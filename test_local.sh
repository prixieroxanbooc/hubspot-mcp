#!/usr/bin/env bash
# Quick local smoke-test of the deployed (or local) MCP server.
#
# Usage:
#   # Local (after `python server.py` in another terminal):
#   ./test_local.sh
#
#   # Against deployed Cloud Run service (auth required):
#   URL=https://hubspot-mcp-xxxx.a.run.app \
#     AUTH="Bearer $(gcloud auth print-identity-token)" \
#     ./test_local.sh
set -euo pipefail

URL="${URL:-http://localhost:8080}"
ENDPOINT="${URL%/}/mcp"
AUTH_HEADER=()
if [[ -n "${AUTH:-}" ]]; then
  AUTH_HEADER=(-H "Authorization: ${AUTH}")
fi

echo "== POST initialize -> ${ENDPOINT} =="
curl -sS -X POST "${ENDPOINT}" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2025-06-18' \
  "${AUTH_HEADER[@]}" \
  -d '{
    "jsonrpc": "2.0",
    "id": 1,
    "method": "initialize",
    "params": {
      "protocolVersion": "2025-06-18",
      "capabilities": {},
      "clientInfo": {"name": "smoke-test", "version": "0.1"}
    }
  }'
echo
echo

echo "== POST tools/list =="
curl -sS -X POST "${ENDPOINT}" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2025-06-18' \
  "${AUTH_HEADER[@]}" \
  -d '{
    "jsonrpc": "2.0",
    "id": 2,
    "method": "tools/list"
  }'
echo
