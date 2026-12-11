#!/usr/bin/env bash
# Creates the $0 GCP footprint for the demo:
#  - gcr.io repository on Artifact Registry (0.5 GB free) with a cleanup policy
#  - e2-micro VM (Always Free) with NO external IP, 30 GB pd-standard disk
#  - Private Google Access + IAP-only firewall rules (no internet exposure)
#  - Service account + Workload Identity Federation for GitHub Actions (no keys)
#  - Optional $1 budget alert
set -euo pipefail
source "$(dirname "$0")/config.env"
[[ "$PROJECT_ID" == "CHANGE_ME" ]] && { echo "Set PROJECT_ID (env var or scripts/config.env)"; exit 1; }

gcloud config set project "$PROJECT_ID" >/dev/null
PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')
DEPLOY_SA="${DEPLOY_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

echo "==> Enabling APIs"
gcloud services enable compute.googleapis.com artifactregistry.googleapis.com iam.googleapis.com \
  iamcredentials.googleapis.com sts.googleapis.com iap.googleapis.com cloudresourcemanager.googleapis.com

echo "==> Artifact Registry repo '${AR_REPO}' (serves gcr.io/${PROJECT_ID}/...)"
if ! gcloud artifacts repositories describe "$AR_REPO" --location "$AR_LOCATION" >/dev/null 2>&1; then
  gcloud artifacts repositories create "$AR_REPO" --repository-format=docker --location "$AR_LOCATION" \
    --description="Demo images (gcr.io domain)"
fi
# Stay well under the 0.5 GB free storage: keep the 3 newest images, delete untagged.
cat > /tmp/ar-cleanup.json <<JSON
[
  {"name": "keep-latest-3", "action": {"type": "Keep"}, "mostRecentVersions": {"keepCount": 3}},
  {"name": "delete-untagged", "action": {"type": "Delete"}, "condition": {"tagState": "UNTAGGED"}},
  {"name": "delete-older", "action": {"type": "Delete"}, "condition": {"tagState": "ANY", "olderThan": "1d"}}
]
JSON
gcloud artifacts repositories set-cleanup-policies "$AR_REPO" --location "$AR_LOCATION" \
  --policy=/tmp/ar-cleanup.json --no-dry-run --quiet

echo "==> Network: Private Google Access + IAP-only firewall"
if ! gcloud compute networks describe default >/dev/null 2>&1; then
  gcloud compute networks create default --subnet-mode=auto
fi
gcloud compute networks subnets update default --region "$REGION" --enable-private-ip-google-access
if ! gcloud compute firewall-rules describe allow-iap-k3s >/dev/null 2>&1; then
  # 35.235.240.0/20 is Google's IAP TCP-forwarding range; nothing else can reach the VM.
  gcloud compute firewall-rules create allow-iap-k3s --network default --direction INGRESS \
    --source-ranges 35.235.240.0/20 --target-tags k3s --allow tcp:22,tcp:6443,tcp:30080
fi

echo "==> e2-micro VM '${VM_NAME}' (Always Free, no public IP)"
if ! gcloud compute instances describe "$VM_NAME" --zone "$ZONE" >/dev/null 2>&1; then
  gcloud compute instances create "$VM_NAME" --zone "$ZONE" \
    --machine-type e2-micro --no-address --tags k3s \
    --image-family debian-12 --image-project debian-cloud \
    --boot-disk-type pd-standard --boot-disk-size 30GB \
    --no-service-account --no-scopes \
    --shielded-secure-boot --shielded-vtpm --shielded-integrity-monitoring \
    --metadata enable-oslogin=TRUE,block-project-ssh-keys=TRUE
fi

echo "==> Deployer service account + IAM"
gcloud iam service-accounts describe "$DEPLOY_SA" >/dev/null 2>&1 || \
  gcloud iam service-accounts create "$DEPLOY_SA_NAME" --display-name "GitHub Actions deployer"
gcloud artifacts repositories add-iam-policy-binding "$AR_REPO" --location "$AR_LOCATION" \
  --member "serviceAccount:${DEPLOY_SA}" --role roles/artifactregistry.writer --condition=None >/dev/null
for role in roles/iap.tunnelResourceAccessor roles/compute.viewer; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" --member "serviceAccount:${DEPLOY_SA}" \
    --role "$role" --condition=None >/dev/null
done

echo "==> Workload Identity Federation (GitHub OIDC, main branch of ${GITHUB_REPO} only)"
gcloud iam workload-identity-pools describe "$WIF_POOL" --location global >/dev/null 2>&1 || \
  gcloud iam workload-identity-pools create "$WIF_POOL" --location global --display-name "GitHub Actions"
gcloud iam workload-identity-pools providers describe "$WIF_PROVIDER" --location global \
  --workload-identity-pool "$WIF_POOL" >/dev/null 2>&1 || \
  gcloud iam workload-identity-pools providers create-oidc "$WIF_PROVIDER" --location global \
    --workload-identity-pool "$WIF_POOL" --issuer-uri "https://token.actions.githubusercontent.com" \
    --attribute-mapping "google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.ref=assertion.ref" \
    --attribute-condition "assertion.repository=='${GITHUB_REPO}' && assertion.ref=='refs/heads/main'"
gcloud iam service-accounts add-iam-policy-binding "$DEPLOY_SA" --role roles/iam.workloadIdentityUser \
  --member "principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/attribute.repository/${GITHUB_REPO}" >/dev/null

if [[ -n "$BILLING_ACCOUNT" ]]; then
  echo "==> Budget alert (1 unit of billing currency)"
  gcloud services enable billingbudgets.googleapis.com
  # Budget must be in the billing account's own currency (e.g. USD, MYR, SGD).
  CURRENCY=$(gcloud billing accounts describe "$BILLING_ACCOUNT" --format='value(currencyCode)')
  gcloud billing budgets create --billing-account "$BILLING_ACCOUNT" --display-name "${PROJECT_ID}-free-tier-guard" \
    --budget-amount "1${CURRENCY}" --filter-projects "projects/${PROJECT_NUMBER}" \
    --threshold-rule percent=0.1 --threshold-rule percent=0.5 --threshold-rule percent=1.0 || true
fi

cat <<OUT

Done. GitHub repository variables for ${GITHUB_REPO}:
  GCP_PROJECT_ID   = ${PROJECT_ID}
  GCP_WIF_PROVIDER = projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/providers/${WIF_PROVIDER}
  GCP_DEPLOY_SA    = ${DEPLOY_SA}
  GCE_VM_NAME      = ${VM_NAME}
  GCE_ZONE         = ${ZONE}
  IMAGE_REPO       = gcr.io/${PROJECT_ID}/${IMAGE_NAME}
Next: scripts/k3s-install.sh, then scripts/github-setup.sh
OUT
