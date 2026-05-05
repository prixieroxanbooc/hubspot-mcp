# HubSpot MCP on GCP Cloud Run

A remote MCP (Model Context Protocol) server that wraps the HubSpot CRM API.
It runs as a serverless container on **Google Cloud Run**, with the HubSpot
private-app token kept in **Secret Manager**, and exposes the standard
**Streamable HTTP** MCP endpoint at `/mcp` so any MCP-compatible client
(Claude Desktop, Claude Code, ChatGPT, custom apps, etc.) can connect to it.

## Tools exposed

- Contacts: `search_contacts`, `get_contact`, `create_contact`, `update_contact`
- Companies: `search_companies`, `get_company`, `create_company`, `update_company`
- Deals: `search_deals`, `get_deal`, `create_deal`, `update_deal`
- Tickets: `search_tickets`, `create_ticket`
- Associations: `list_associations`
- Notes: `create_note` (with contact / company / deal associations)
- Read-only context: `list_owners`, `list_pipelines`

---

## Architecture

```
   MCP client  ──HTTPS──▶  Cloud Run (hubspot-mcp)  ──HTTPS──▶  HubSpot REST API
                                  │
                                  └── reads HUBSPOT_ACCESS_TOKEN from Secret Manager
```

- **Cloud Run** — scales to zero, pay-per-request.
- **Artifact Registry** — stores the container image.
- **Secret Manager** — holds the HubSpot Private App token.
- **Dedicated runtime service account** — only this SA can read the secret.

---

## What you (the user) need to provide

Sasabihin ko sa iyo kung kelan kelangan ito. Para overview lang:

1. **GCP project ID** with billing enabled.
2. **HubSpot Private App access token** — gagawa ka ng Private App sa HubSpot
   at icocopy mo ang access token.
3. Access sa **Cloud Shell** (or local `gcloud`).

---

## End-to-end deployment (run lahat ng ito sa Cloud Shell)

> Palitan mo lang ang `YOUR_PROJECT_ID` at `YOUR_HUBSPOT_TOKEN` sa baba.
> Lahat ng iba ay defaults na pwede mong baguhin sa env vars.

### 1. Set project and region

```bash
export PROJECT_ID=YOUR_PROJECT_ID
export REGION=asia-southeast1   # Singapore — pinakamalapit sa PH
gcloud config set project "$PROJECT_ID"
```

### 2. Enable required APIs

```bash
gcloud services enable \
  run.googleapis.com \
  artifactregistry.googleapis.com \
  cloudbuild.googleapis.com \
  secretmanager.googleapis.com \
  iam.googleapis.com
```

### 3. Create the HubSpot Private App (sa HubSpot UI)

1. HubSpot → **Settings** (gear icon) → **Integrations → Private Apps** → **Create a private app**.
2. **Scopes** tab — i-tick mo ang mga ito (CRM read + write):
   - `crm.objects.contacts.read` / `.write`
   - `crm.objects.companies.read` / `.write`
   - `crm.objects.deals.read` / `.write`
   - `crm.objects.tickets.read` / `.write`
   - `crm.objects.owners.read`
   - `crm.schemas.contacts.read`, `crm.schemas.companies.read`, `crm.schemas.deals.read`
3. **Create app** → kopyahin ang **Access token**.

### 4. Store the token in Secret Manager

```bash
# Palitan mo ng totoong token mo. Ang `printf` (without -n alt) below ay
# sinisiguro na walang trailing newline sa secret.
printf '%s' 'YOUR_HUBSPOT_TOKEN' | \
  gcloud secrets create HUBSPOT_ACCESS_TOKEN \
    --data-file=- \
    --replication-policy=automatic
```

> Para mag-update ng existing secret value:
> ```bash
> printf '%s' 'NEW_TOKEN' | gcloud secrets versions add HUBSPOT_ACCESS_TOKEN --data-file=-
> ```

### 5. Get the source code into Cloud Shell

```bash
git clone https://github.com/<your-org>/hubspot-mcp.git
cd hubspot-mcp
```

(O kaya, kung lokal mo gagawin: i-push mo muna ang repo sa GitHub, then clone.)

### 6. Run the deploy script

```bash
REGION="$REGION" ./deploy.sh
```

Ito ang gagawin nito automatically:

- Gagawa ng Artifact Registry repo (`mcp-servers`) kung wala pa.
- Gagawa ng dedicated runtime service account (`hubspot-mcp-sa`).
- Bibigyan ng `secretmanager.secretAccessor` access ang SA na yan sa secret.
- Bubuo ng container image gamit ang Cloud Build.
- I-deploy sa Cloud Run, mounted ang secret bilang `HUBSPOT_ACCESS_TOKEN` env var.

Sa dulo ipi-print ang **Service URL**. Ang MCP endpoint mo ay:

```
https://hubspot-mcp-xxxxxxxx-as.a.run.app/mcp
```

### 7. Smoke-test the deployment

By default, naka-`--no-allow-unauthenticated` ang service (private). I-test mo gamit ang identity token mo:

```bash
URL="https://hubspot-mcp-xxxxxxxx-as.a.run.app"
AUTH="Bearer $(gcloud auth print-identity-token)" \
  URL="$URL" ./test_local.sh
```

Dapat makakita ka ng:
- `initialize` response with server info
- `tools/list` response na may listahan ng HubSpot tools

---

## Connecting an MCP client

### Claude Desktop / Claude Code (remote MCP via mcp-remote)

Cloud Run requires an `Authorization: Bearer <id-token>` header. Use
`mcp-remote` (npx) bilang adapter:

```jsonc
// ~/.config/claude-desktop/claude_desktop_config.json (or Claude Code MCP config)
{
  "mcpServers": {
    "hubspot": {
      "command": "npx",
      "args": [
        "-y",
        "mcp-remote@latest",
        "https://hubspot-mcp-xxxxxxxx-as.a.run.app/mcp",
        "--header",
        "Authorization: Bearer ${GCP_ID_TOKEN}"
      ],
      "env": {
        "GCP_ID_TOKEN": "paste-your-current-id-token-here"
      }
    }
  }
}
```

> ID tokens expire after 1 hour. For long-lived setups, consider:
> - Allowing unauthenticated access (`ALLOW_UNAUTH=true ./deploy.sh`) and
>   enforcing auth via your own bearer token check inside the server, OR
> - Putting the service behind an Identity-Aware Proxy / API Gateway.

### Calling raw with curl

```bash
curl -sS -X POST "https://hubspot-mcp-xxxxxxxx-as.a.run.app/mcp" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2025-06-18' \
  -H "Authorization: Bearer $(gcloud auth print-identity-token)" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

---

## Local development

```bash
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
export HUBSPOT_ACCESS_TOKEN=...   # your private app token
python server.py
# in another terminal:
./test_local.sh
```

---

## Updating the server

Edit `server.py` (e.g. add a new tool), then re-run:

```bash
./deploy.sh
```

Cloud Build rebuilds the image and Cloud Run rolls out the new revision with
zero downtime.

---

## Cost notes

Cloud Run with `--min-instances=0` charges **only while requests are being
handled**. For a low-traffic internal MCP, expect a few cents to a few dollars
per month. The container is small (~80 MB) and starts in <2s.

---

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `403` on `/mcp` | Service is private — add `Authorization: Bearer <id-token>` header. |
| `RuntimeError: HUBSPOT_ACCESS_TOKEN is not set` | Secret not mounted — check `--set-secrets` flag and SA IAM binding. |
| HubSpot returns `401` | Token expired/rotated, or scope missing. Re-issue Private App token and `gcloud secrets versions add` a new version, then redeploy (or wait for next cold start). |
| HubSpot returns `403 MISSING_SCOPES` | Add the missing scope sa Private App, regenerate, update secret. |
