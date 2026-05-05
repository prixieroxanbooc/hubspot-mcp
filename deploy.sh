#!/usr/bin/env bash
# One-shot deploy: HubSpot MCP server to Google Cloud Run.
#
# Prerequisites (run these once before this script — see README):
#   1. A GCP project with billing enabled.
#   2. A HubSpot Private App access token stored in Secret Manager
#      under the secret name HUBSPOT_ACCESS_TOKEN.
#   3. The required APIs enabled: run, artifactregistry, cloudbuild,
#      secretmanager, iam.
#   4. gcloud authenticated and project configured.
#
# Usage:
#   ./deploy.sh
#
# Override defaults via env vars, e.g.:
#   REGION=us-central1 SERVICE=hubspot-mcp ./deploy.sh
#
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
REGION="${REGION:-asia-southeast1}"
SERVICE="${SERVICE:-hubspot-mcp}"
REPO="${REPO:-mcp-servers}"
SECRET_NAME="${SECRET_NAME:-HUBSPOT_ACCESS_TOKEN}"
ALLOW_UNAUTH="${ALLOW_UNAUTH:-false}"

if [[ -z "${PROJECT_ID}" ]]; then
  echo "ERROR: PROJECT_ID not set and no default gcloud project configured." >&2
  echo "Run: gcloud config set project YOUR_PROJECT_ID" >&2
  exit 1
fi

IMAGE="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPO}/${SERVICE}:latest"
RUNTIME_SA="${SERVICE}-sa@${PROJECT_ID}.iam.gserviceaccount.com"

echo "== Config =="
echo "  PROJECT_ID = ${PROJECT_ID}"
echo "  REGION     = ${REGION}"
echo "  SERVICE    = ${SERVICE}"
echo "  REPO       = ${REPO}"
echo "  IMAGE      = ${IMAGE}"
echo "  SECRET     = ${SECRET_NAME}"
echo "  RUNTIME SA = ${RUNTIME_SA}"
echo "  UNAUTH     = ${ALLOW_UNAUTH}"
echo

echo "== Ensuring Artifact Registry repo exists =="
if ! gcloud artifacts repositories describe "${REPO}" \
    --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud artifacts repositories create "${REPO}" \
    --repository-format=docker \
    --location="${REGION}" \
    --description="MCP server images" \
    --project="${PROJECT_ID}"
else
  echo "  exists."
fi

echo "== Ensuring runtime service account exists =="
if ! gcloud iam service-accounts describe "${RUNTIME_SA}" \
    --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud iam service-accounts create "${SERVICE}-sa" \
    --display-name="HubSpot MCP runtime" \
    --project="${PROJECT_ID}"
else
  echo "  exists."
fi

echo "== Granting runtime SA access to the secret =="
gcloud secrets add-iam-policy-binding "${SECRET_NAME}" \
  --member="serviceAccount:${RUNTIME_SA}" \
  --role="roles/secretmanager.secretAccessor" \
  --project="${PROJECT_ID}" \
  --condition=None >/dev/null

echo "== Building image with Cloud Build =="
gcloud builds submit \
  --tag "${IMAGE}" \
  --project="${PROJECT_ID}"

echo "== Deploying to Cloud Run =="
DEPLOY_FLAGS=(
  --image="${IMAGE}"
  --region="${REGION}"
  --platform=managed
  --service-account="${RUNTIME_SA}"
  --set-secrets="HUBSPOT_ACCESS_TOKEN=${SECRET_NAME}:latest"
  --port=8080
  --cpu=1
  --memory=512Mi
  --min-instances=0
  --max-instances=5
  --timeout=300
  --project="${PROJECT_ID}"
)

if [[ "${ALLOW_UNAUTH}" == "true" ]]; then
  DEPLOY_FLAGS+=(--allow-unauthenticated)
else
  DEPLOY_FLAGS+=(--no-allow-unauthenticated)
fi

gcloud run deploy "${SERVICE}" "${DEPLOY_FLAGS[@]}"

URL="$(gcloud run services describe "${SERVICE}" \
  --region="${REGION}" --project="${PROJECT_ID}" \
  --format='value(status.url)')"

echo
echo "== Deployed =="
echo "  Service URL : ${URL}"
echo "  MCP endpoint: ${URL}/mcp"
echo
if [[ "${ALLOW_UNAUTH}" != "true" ]]; then
  echo "Auth required. To call from a client, add an Authorization header:"
  echo "  Authorization: Bearer \$(gcloud auth print-identity-token)"
fi
