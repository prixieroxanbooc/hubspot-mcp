# HubSpot MCP on GCP Cloud Run (Multi-tenant OAuth)

A remote **Model Context Protocol (MCP)** server for the HubSpot CRM. It runs
on **Google Cloud Run** and authenticates via HubSpot's standard **OAuth 2.0**
flow, so any HubSpot account can install it independently and receive a
server-issued API key for use with MCP clients (Claude Desktop, Claude Code,
ChatGPT, etc.).

## Architecture

```
   ┌── Browser ──► /oauth/install ──► HubSpot consent screen
   │                                          │
   │                                          ▼ redirect with ?code
   │                                   /oauth/callback
   │                                          │
   │                                          ▼ exchange + persist
   │                                   ┌─────────────────┐
   │                                   │   Firestore     │
   │                                   │ refresh_token,  │
   │                                   │ api_key_hash    │
   │                                   │ per portal      │
   │                                   └─────────────────┘
   │
   └── MCP client ── Authorization: Bearer hsmcp_… ── /mcp ─►
                                                       │
                                                       ▼
                                              auth middleware
                                              looks up portal
                                                       │
                                                       ▼
                                              FastMCP tools
                                              ─► access_token
                                                  (refreshed
                                                   on demand)
                                                       │
                                                       ▼
                                              HubSpot REST API
```

- **Cloud Run** — serverless container, scales to zero.
- **Artifact Registry** — image storage.
- **Secret Manager** — `HUBSPOT_CLIENT_ID`, `HUBSPOT_CLIENT_SECRET`, `OAUTH_STATE_SECRET`.
- **Firestore (Native mode)** — per-portal refresh-token + API key hash.
- **Dedicated runtime service account** — only this SA can read the secrets and Firestore.

## Tools exposed (16)

Contacts, companies, deals: `search_*`, `get_*`, `create_*`, `update_*`.
Plus `list_associations`, `create_note`, `list_owners`, `list_pipelines`.

> Ticket tools are not exposed by default because the legacy ``tickets``
> scope and the granular ``crm.objects.tickets.*`` scopes are not
> available on every HubSpot tier (typically requires Service Hub). To
> add them: re-introduce the tools in ``hubspot_tools.py`` and add the
> appropriate ticket scope to ``oauth.py``'s ``SCOPES`` list.

---

## End-to-end deployment

### 1. Set project + region

```bash
export PROJECT_ID=YOUR_PROJECT_ID
export REGION=asia-southeast1     # Singapore — pinakamalapit sa PH
gcloud config set project "$PROJECT_ID"
```

### 2. Enable APIs

```bash
gcloud services enable \
  run.googleapis.com \
  artifactregistry.googleapis.com \
  cloudbuild.googleapis.com \
  secretmanager.googleapis.com \
  firestore.googleapis.com \
  iam.googleapis.com
```

### 3. Create Firestore database (one-time, Native mode)

```bash
gcloud firestore databases create \
  --location="$REGION" \
  --type=firestore-native
```

> Kung nag-error na "already exists", okay lang — meron na.

### 4. Create the HubSpot **Public App**

Sa HubSpot UI:

1. Go to **Settings** ⚙️ → **Integrations → Apps** → **Create app**.
2. **Auth** tab:
   - **Scopes** — i-tick lahat ng kailangan:
     - `oauth`
     - `crm.objects.contacts.read` / `.write`
     - `crm.objects.companies.read` / `.write`
     - `crm.objects.deals.read` / `.write`
     - `crm.objects.owners.read`
     - `crm.schemas.contacts.read`, `.companies.read`, `.deals.read`
   - **Redirect URL** — pwedeng-pwede mong i-leave muna na placeholder
     (e.g. `http://localhost:8080/oauth/callback`). Babalikan natin pag may
     totoong Cloud Run URL ka na sa Step 9.
3. Save → kunin mo ang **Client ID** at **Client secret** sa "Auth" tab.

### 5. Store secrets in Secret Manager

Palitan mo ng totoong values mo:

```bash
# HubSpot OAuth credentials
printf '%s' 'YOUR_HUBSPOT_CLIENT_ID' | \
  gcloud secrets create HUBSPOT_CLIENT_ID --data-file=- --replication-policy=automatic

printf '%s' 'YOUR_HUBSPOT_CLIENT_SECRET' | \
  gcloud secrets create HUBSPOT_CLIENT_SECRET --data-file=- --replication-policy=automatic

# Random secret used to sign OAuth state (CSRF protection)
openssl rand -base64 48 | \
  gcloud secrets create OAUTH_STATE_SECRET --data-file=- --replication-policy=automatic
```

> Mag-update ng existing secret value:
> ```bash
> printf '%s' 'NEW_VALUE' | gcloud secrets versions add HUBSPOT_CLIENT_ID --data-file=-
> ```

### 6. Get the source into Cloud Shell

```bash
git clone https://github.com/<your-org>/hubspot-mcp.git
cd hubspot-mcp
```

### 7. Run the deploy script

```bash
REGION="$REGION" ./deploy.sh
```

Gagawa siya ng:

- Artifact Registry repo (`mcp-servers`)
- Runtime service account (`hubspot-mcp-sa`)
- IAM bindings: `secretmanager.secretAccessor` × 3 secrets, `datastore.user`
- Container image build (Cloud Build)
- Cloud Run service (`hubspot-mcp`) with secrets mounted as env vars
- `--allow-unauthenticated` (kailangan para mag-redirect HubSpot sa `/oauth/callback`).
  Wala itong open MCP — `/mcp` is gated by per-portal API key.

Sa dulo ipi-print ang **Service URL**, e.g.:
```
https://hubspot-mcp-abc123-as.a.run.app
```

### 8. Register the OAuth callback URL sa HubSpot

Bumalik ka sa HubSpot Public App (Step 4) → **Auth** tab → **Redirect URL** →
ilagay ang:

```
https://hubspot-mcp-abc123-as.a.run.app/oauth/callback
```

Save.

### 9. Install the app on your HubSpot account

Buksan sa browser:

```
https://hubspot-mcp-abc123-as.a.run.app/oauth/install
```

→ HubSpot consent screen → click **Choose Account** → **Connect app**.

Babalik sa `/oauth/callback` at magpapakita ng:

- ✅ Installed
- HubSpot **Portal ID**
- **API key** (starts with `hsmcp_…`) — **kopyahin mo agad**, isang beses lang ito ipi-print.
- Ready-to-paste MCP client config

> **Re-install** ng same portal generates a new API key and **invalidates the old one**.

### 10. Smoke-test

```bash
URL="https://hubspot-mcp-abc123-as.a.run.app"
API_KEY="hsmcp_paste_yours_here"
URL="$URL" API_KEY="$API_KEY" ./test_local.sh
```

Dapat:
- `/healthz` → `{"ok": true}`
- `initialize` → server info (name `hubspot`)
- `tools/list` → 18 HubSpot tools

---

## Connecting an MCP client

### Claude Desktop / Claude Code

Use the JSON config printed sa install success page, or paste manually:

```json
{
  "mcpServers": {
    "hubspot": {
      "command": "npx",
      "args": [
        "-y",
        "mcp-remote@latest",
        "https://hubspot-mcp-abc123-as.a.run.app/mcp",
        "--header",
        "Authorization: Bearer hsmcp_xxxxxxxxxxxxxxxxxxxx"
      ]
    }
  }
}
```

> Walang ID-token expiry hassle (unlike a private Cloud Run setup) — ang
> `hsmcp_…` API key ay long-lived hangga't di mo i-revoke (re-install para
> mag-rotate).

### Native HTTP MCP client

```bash
curl -sS -X POST "https://hubspot-mcp-abc123-as.a.run.app/mcp" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'MCP-Protocol-Version: 2025-06-18' \
  -H 'Authorization: Bearer hsmcp_xxxxxxxx' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

---

## Multi-tenant: multiple HubSpot accounts

Each HubSpot account na bibisita sa `/oauth/install`:
- Authorizes once
- Gets its own portal record sa Firestore
- Gets its own API key

Walang shared state across portals — the server resolves which HubSpot
account a request belongs to **purely** from the API key in the
`Authorization` header.

---

## Local development

```bash
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt

# Use Application Default Credentials (Firestore needs this)
gcloud auth application-default login

export GOOGLE_CLOUD_PROJECT="$PROJECT_ID"
export HUBSPOT_CLIENT_ID=...
export HUBSPOT_CLIENT_SECRET=...
export OAUTH_STATE_SECRET="$(openssl rand -base64 48)"
export OAUTH_REDIRECT_URI="http://localhost:8080/oauth/callback"   # for HubSpot to allow it

python server.py
```

Then visit http://localhost:8080/oauth/install (kailangan na-register ang
`http://localhost:8080/oauth/callback` sa HubSpot Public App's redirect
URLs).

---

## Updating the server

Edit code → `./deploy.sh` ulit. Cloud Build rebuilds the image, Cloud Run
rolls out a new revision with zero downtime. Existing API keys at refresh
tokens sa Firestore — preserved.

---

## Cost notes

- Cloud Run: scales to zero. Mga ilang centavos ~ piso lang per month sa
  low-traffic internal MCP.
- Firestore: free tier (50k reads/day, 20k writes/day) more than enough.
- Cloud Build: 120 free build-mins/day.

---

## Security notes

- Refresh tokens are stored sa Firestore na automatic encrypted-at-rest sa
  GCP-managed keys. For a stronger posture, layer **Cloud KMS** envelope
  encryption around them (TODO sa `tokens.py`).
- API keys are stored as SHA-256 hashes only — leak ng Firestore record ay
  hindi nagbibigay ng usable key.
- `OAUTH_STATE_SECRET` is HMAC-signed timestamp+nonce for CSRF on the
  callback. State expires after 10 minutes.
- Service is `--allow-unauthenticated` to let HubSpot's redirect reach
  `/oauth/callback`. The `/mcp` endpoint is gated at the application layer
  by Bearer API key.
- For higher-volume / abuse-prone deployments, add **Cloud Armor** rate
  limits in front of Cloud Run.

---

## Troubleshooting

| Symptom | Cause |
|---|---|
| `401 missing_authorization` | MCP client missing `Authorization: Bearer ...` |
| `401 invalid_api_key` | API key revoked (someone re-installed for that portal) — re-install at `/oauth/install` |
| `Invalid or expired state` on callback | `OAUTH_STATE_SECRET` rotated mid-flow, or >10 min between install click & callback |
| `Token exchange failed: 400 redirect_uri mismatch` | Redirect URL sa HubSpot Public App ≠ `https://<service>/oauth/callback` |
| HubSpot returns `403 MISSING_SCOPES` | Add scope sa Public App, save, re-install (the existing refresh_token doesn't gain new scopes) |
| Server boot error: "OAUTH_STATE_SECRET" / "HUBSPOT_CLIENT_ID" | Secret not mounted — confirm `--set-secrets` flag and SA IAM bindings |
