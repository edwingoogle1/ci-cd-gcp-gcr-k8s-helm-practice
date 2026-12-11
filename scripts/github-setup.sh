#!/usr/bin/env bash
# Configures the GitHub repo: Actions variables, 'production' environment,
# permission for Actions to open PRs, and branch protection on main
# (CI must pass + 1 code-owner approval, admins included, no force pushes).
set -euo pipefail
source "$(dirname "$0")/config.env"
R="$GITHUB_REPO"
PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')

echo "==> Repository variables"
gh variable set GCP_PROJECT_ID   --repo "$R" --body "$PROJECT_ID"
gh variable set GCP_WIF_PROVIDER --repo "$R" --body "projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/providers/${WIF_PROVIDER}"
gh variable set GCP_DEPLOY_SA    --repo "$R" --body "${DEPLOY_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
gh variable set GCE_VM_NAME      --repo "$R" --body "$VM_NAME"
gh variable set GCE_ZONE         --repo "$R" --body "$ZONE"
gh variable set IMAGE_REPO       --repo "$R" --body "gcr.io/${PROJECT_ID}/${IMAGE_NAME}"

echo "==> Let GITHUB_TOKEN open PRs (read-only by default otherwise)"
gh api -X PUT "repos/$R/actions/permissions/workflow" \
  -f default_workflow_permissions=read -F can_approve_pull_request_reviews=true

echo "==> 'production' environment (deployments only from main)"
gh api -X PUT "repos/$R/environments/production" --input - <<JSON >/dev/null
{"deployment_branch_policy": {"protected_branches": true, "custom_branch_policies": false}}
JSON

echo "==> Branch protection on main"
if ! gh api -X PUT "repos/$R/branches/main/protection" --input - <<'JSON' >/dev/null; then
{
  "required_status_checks": { "strict": true, "contexts": ["CI passed"] },
  "enforce_admins": true,
  "required_pull_request_reviews": {
    "required_approving_review_count": 1,
    "require_code_owner_reviews": true,
    "dismiss_stale_reviews": true
  },
  "restrictions": null,
  "required_conversation_resolution": true,
  "allow_force_pushes": false,
  "allow_deletions": false
}
JSON
  echo "!! Branch protection failed. On the GitHub Free plan it only works on PUBLIC repos"
  echo "   (or upgrade to GitHub Pro). Without it, human-approved merges are not enforced."
  exit 1
fi
echo "Done."
