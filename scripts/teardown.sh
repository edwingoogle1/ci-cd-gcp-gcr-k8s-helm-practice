#!/usr/bin/env bash
# Deletes everything gcp-bootstrap.sh created.
set -euo pipefail
source "$(dirname "$0")/config.env"
gcloud config set project "$PROJECT_ID" >/dev/null
read -r -p "Delete VM, firewall rule, gcr.io repo, WIF pool and SA in ${PROJECT_ID}? [y/N] " ok
[[ "$ok" == "y" ]] || exit 0
gcloud compute instances delete "$VM_NAME" --zone "$ZONE" --quiet || true
gcloud compute firewall-rules delete allow-iap-k3s --quiet || true
gcloud artifacts repositories delete "$AR_REPO" --location "$AR_LOCATION" --quiet || true
gcloud iam workload-identity-pools delete "$WIF_POOL" --location global --quiet || true
gcloud iam service-accounts delete "${DEPLOY_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com" --quiet || true
echo "Teardown complete."
