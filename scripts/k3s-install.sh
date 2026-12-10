#!/usr/bin/env bash
# Installs single-node k3s on the e2-micro VM *air-gapped* (the VM has no internet,
# only Private Google Access), creates a namespace-scoped deployer identity, and
# stores its kubeconfig as the GitHub secret K3S_KUBECONFIG_B64 (never printed).
set -euo pipefail
source "$(dirname "$0")/config.env"
K3S_VERSION="${K3S_VERSION:-v1.37.3+k3s1}"
BUNDLE="$(cd "$(dirname "$0")/.." && pwd)/.k3s-bundle"
IAP=(--zone "$ZONE" --project "$PROJECT_ID" --tunnel-through-iap)

echo "==> Downloading k3s ${K3S_VERSION} bundle locally and verifying checksums"
mkdir -p "$BUNDLE" && cd "$BUNDLE"
base="https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION//+/%2B}"
for f in k3s k3s-airgap-images-amd64.tar.zst sha256sum-amd64.txt; do
  [[ -f "$f" ]] || curl -fsSL -o "$f" "$base/$f"
done
grep -E " (k3s|k3s-airgap-images-amd64.tar.zst)$" sha256sum-amd64.txt | sha256sum -c -
[[ -f install.sh ]] || curl -fsSL -o install.sh https://get.k3s.io

echo "==> Copying bundle to ${VM_NAME} over IAP"
gcloud compute scp "${IAP[@]}" k3s k3s-airgap-images-amd64.tar.zst install.sh "${VM_NAME}:/tmp/"

echo "==> Installing k3s on the VM"
gcloud compute ssh "$VM_NAME" "${IAP[@]}" --command "sudo bash -s" <<REMOTE
set -euo pipefail
# 1 GB swap so k3s + one JVM fit in the e2-micro's 1 GB RAM.
if ! grep -q /swapfile /proc/swaps; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
install -m 0755 /tmp/k3s /usr/local/bin/k3s
mkdir -p /var/lib/rancher/k3s/agent/images
cp /tmp/k3s-airgap-images-amd64.tar.zst /var/lib/rancher/k3s/agent/images/
INSTALL_K3S_SKIP_DOWNLOAD=true \
INSTALL_K3S_EXEC="server --disable traefik --disable servicelb --disable metrics-server --secrets-encryption --write-kubeconfig-mode 600 --kubelet-arg=fail-swap-on=false" \
  sh /tmp/install.sh
for i in \$(seq 1 60); do grep -q ' Ready' <<< "\$(k3s kubectl get nodes 2>/dev/null)" && break; sleep 5; done
k3s kubectl get nodes

# Namespace-scoped deployer for CI (admin of '${K8S_NAMESPACE}' only, not cluster-admin)
k3s kubectl apply -f - <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: ${K8S_NAMESPACE}
  labels:
    pod-security.kubernetes.io/enforce: restricted
---
apiVersion: v1
kind: ServiceAccount
metadata: { name: deployer, namespace: ${K8S_NAMESPACE} }
---
apiVersion: v1
kind: Secret
metadata:
  name: deployer-token
  namespace: ${K8S_NAMESPACE}
  annotations: { kubernetes.io/service-account.name: deployer }
type: kubernetes.io/service-account-token
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: { name: deployer-admin, namespace: ${K8S_NAMESPACE} }
roleRef: { apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: admin }
subjects:
  - { kind: ServiceAccount, name: deployer, namespace: ${K8S_NAMESPACE} }
YAML
rm -f /tmp/k3s /tmp/k3s-airgap-images-amd64.tar.zst /tmp/install.sh
REMOTE

echo "==> Building deployer kubeconfig and storing it as a GitHub secret"
creds=$(gcloud compute ssh "$VM_NAME" "${IAP[@]}" --command \
  "sudo k3s kubectl -n ${K8S_NAMESPACE} get secret deployer-token -o jsonpath='{.data.ca\.crt} {.data.token}'")
ca=${creds%% *}; token=$(echo "${creds##* }" | base64 -d)
kubeconfig=$(cat <<KCFG
apiVersion: v1
kind: Config
clusters:
  - name: k3s
    cluster: { server: "https://127.0.0.1:6443", certificate-authority-data: "${ca}" }
users:
  - name: deployer
    user: { token: "${token}" }
contexts:
  - name: k3s-deployer
    context: { cluster: k3s, user: deployer, namespace: ${K8S_NAMESPACE} }
current-context: k3s-deployer
KCFG
)
printf '%s' "$kubeconfig" | base64 -w0 | gh secret set K3S_KUBECONFIG_B64 --repo "$GITHUB_REPO"
echo "Secret K3S_KUBECONFIG_B64 set on ${GITHUB_REPO}."
