#!/usr/bin/env bash
# Installs single-node k3s on the e2-micro VM *air-gapped* (the VM has no internet,
# only Private Google Access), creates a namespace-scoped deployer identity, and
# stores its kubeconfig as the GitHub secret K3S_KUBECONFIG_B64 (never printed).
# Usage: k3s-install.sh            full install
#        k3s-install.sh --creds-only   only (re)generate the GitHub secret
set -euo pipefail
source "$(dirname "$0")/config.env"
K3S_VERSION="${K3S_VERSION:-v1.37.3+k3s1}"
BUNDLE="$(cd "$(dirname "$0")/.." && pwd)/.k3s-bundle"
IAP=(--zone "$ZONE" --project "$PROJECT_ID" --tunnel-through-iap --quiet)

if [[ "${1:-}" != "--creds-only" ]]; then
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
# --- Low-memory tuning for the 1 GB e2-micro ---
# zram (compressed RAM swap, high priority) + small disk swapfile as overflow.
cat > /etc/systemd/system/zram-swap.service <<'UNIT'
[Unit]
Description=Compressed RAM swap (zram)
Before=k3s.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'modprobe zram num_devices=1 && echo zstd > /sys/block/zram0/comp_algorithm && echo 768M > /sys/block/zram0/disksize && mkswap /dev/zram0 && swapon -p 100 /dev/zram0'
ExecStop=/bin/sh -c 'swapoff /dev/zram0; echo 1 > /sys/block/zram0/reset'
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload && systemctl enable --now zram-swap.service
if ! grep -q /swapfile /proc/swaps; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon -p -2 /swapfile
  echo '/swapfile none swap sw,pri=-2 0 0' >> /etc/fstab
fi
cat > /etc/sysctl.d/90-lowmem.conf <<'SYS'
vm.swappiness=150
vm.page-cluster=0
vm.vfs_cache_pressure=200
SYS
sysctl -q --system
# k3s config: drop unused components (saves ~70 MB), keep NetworkPolicy + CoreDNS.
mkdir -p /etc/rancher/k3s
cat > /etc/rancher/k3s/config.yaml <<'CFG'
disable: [traefik, servicelb, metrics-server, local-storage]
disable-helm-controller: true
disable-cloud-controller: true
secrets-encryption: true
write-kubeconfig-mode: "0600"
kubelet-arg:
  - fail-swap-on=false
  - image-gc-high-threshold=70
  - image-gc-low-threshold=50
kube-apiserver-arg:
  - max-requests-inflight=100
  - max-mutating-requests-inflight=50
CFG
install -m 0755 /tmp/k3s /usr/local/bin/k3s
mkdir -p /var/lib/rancher/k3s/agent/images
cp /tmp/k3s-airgap-images-amd64.tar.zst /var/lib/rancher/k3s/agent/images/
INSTALL_K3S_SKIP_DOWNLOAD=true INSTALL_K3S_SKIP_START=true INSTALL_K3S_EXEC="server" sh /tmp/install.sh
# Cap the Go heap so k3s-server stays around 350 MB instead of 450+ MB.
grep -q GOMEMLIMIT /etc/systemd/system/k3s.service.env || printf 'GOMEMLIMIT=260MiB\nGOGC=50\n' >> /etc/systemd/system/k3s.service.env
systemctl daemon-reload && systemctl enable --now k3s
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

fi

echo "==> Building deployer kubeconfig and storing it as a GitHub secret"
for attempt in 1 2 3 4 5; do
  creds=$(gcloud compute ssh "$VM_NAME" "${IAP[@]}" --command \
    "sudo k3s kubectl -n ${K8S_NAMESPACE} get secret deployer-token --request-timeout=30s -o jsonpath='{.data.ca\.crt} {.data.token}'" 2>/dev/null || true)
  ca=${creds%% *}; token=$(echo "${creds##* }" | base64 -d 2>/dev/null || true)
  # Validate before storing: CA must parse as a certificate and token must look like a JWT.
  if echo "$ca" | base64 -d 2>/dev/null | openssl x509 -noout 2>/dev/null && [[ "$token" == ey*.*.* ]]; then break; fi
  echo "   credentials not ready (attempt ${attempt}), retrying..."; ca=""; sleep 10
done
[[ -n "$ca" ]] || { echo "Could not read deployer credentials from the VM"; exit 1; }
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
