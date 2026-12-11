# ci-cd-gcp-gcr-k8s-helm-practice

Practice Kubernetes on GCP: a small Spring Boot app built and secured by a GitHub Actions DevSecOps
pipeline, pushed to **GCR** (`gcr.io`, hosted on Artifact Registry) and deployed with a **Helm chart**
to Kubernetes. Running it costs **$0** because it stays inside GCP's Always Free tier.

## Flow

A diagram of the full flow is in [`docs/cicd-flow.html`](docs/cicd-flow.html). Download it and open it in a browser.

```
 feature branch push
        │
        ▼
┌──────────────────────── CI (.github/workflows/ci.yml) ────────────────────────┐
│ Lint: Checkstyle · Hadolint · helm lint · actionlint                          │
│ Test: JUnit + JaCoCo (≥80% line coverage)                                     │
│ SAST: SpotBugs + FindSecBugs · CodeQL (public repos)                          │
│ Secrets: Gitleaks (full history)                                              │
│ SCA/IaC: Trivy fs (pom.xml deps) · Trivy config (Dockerfile, Helm)            │
│ Image: docker build + Trivy image scan                                        │
│ ──► "CI passed" gate ──► auto-open PR to main (only if everything is green)   │
└───────────────────────────────────────────────────────────────────────────────┘
        │  human code-owner approval required (branch protection)
        ▼
 merge to main
        │
        ▼
┌──────────────────────── CD (.github/workflows/cd.yml) ────────────────────────┐
│ OIDC → Workload Identity Federation (no service-account keys)                 │
│ build → Trivy gate → push gcr.io/<project>/demo-app:<sha> → SBOM (CycloneDX)  │
│ IAP tunnel → helm upgrade --install --atomic → smoke test (version check)     │
└───────────────────────────────────────────────────────────────────────────────┘
        ▼
 k3s on an Always Free e2-micro VM (no public IP; Private Google Access to gcr.io)
```

## Why k3s on e2-micro instead of GKE?

GKE's free tier waives only the cluster management fee. Worker nodes are always billed. A single
**e2-micro** VM in `us-central1`, `us-west1` or `us-east1` with a 30 GB pd-standard disk is
Always Free, and single-node **k3s** on it is a CNCF-conformant Kubernetes that Helm treats like any
other cluster. The same chart deploys unchanged to GKE later: change the deploy job to use
`google-github-actions/get-gke-credentials` and set `service.type=LoadBalancer` or an Ingress.

| Resource | Free-tier limit | This project |
|---|---|---|
| Compute Engine | 1 e2-micro, 30 GB pd-standard, US regions | 1 e2-micro, 30 GB pd-standard, us-central1 |
| External IPv4 | billed hourly | **none**; access goes through IAP (free) |
| Artifact Registry (gcr.io) | 0.5 GB storage | cleanup policy keeps the 3 newest images (~100 MB each) |
| Egress | 1 GB/month | ~0 (Private Google Access) |
| IAP TCP forwarding, WIF, IAM | free | used |
| GitHub Actions | free on public repos (2,000 min/month private) | ~10 min per CI run |

A billing account is still required. Set `BILLING_ACCOUNT` before running the bootstrap to create
a **$1 budget alert**.

## Repository layout

```
src/                     Spring Boot app (GET /, GET /api/hello?name=, /actuator/health)
config/checkstyle.xml    lint rules
Dockerfile               multi-stage, distroless, non-root
helm/demo-app/           Helm chart (restricted PodSecurity, read-only rootfs, NetworkPolicy)
.github/workflows/       ci.yml (DevSecOps + auto PR), cd.yml (GCR + Helm deploy)
.github/CODEOWNERS       human approver for every change
scripts/                 gcp-bootstrap.sh, k3s-install.sh, github-setup.sh, teardown.sh
```

## Setup (one time)

Prerequisites: `gcloud`, `gh`, a GCP project with billing linked.

```bash
gcloud auth login
export PROJECT_ID=cicd-k3s-gcr-practice BILLING_ACCOUNT=<optional-billing-account-id>

scripts/gcp-bootstrap.sh   # APIs, gcr.io repo, e2-micro VM, IAP firewall, WIF, deployer SA
scripts/k3s-install.sh     # air-gapped k3s install, namespace-scoped deployer → GitHub secret
scripts/github-setup.sh    # repo variables, production environment, branch protection
```

> **GitHub Free plan:** branch protection (required approvals and checks) and CodeQL are only
> available on **public** repositories. On a private repo, upgrade to GitHub Pro or make the repo
> public. No secrets are stored in the repo; GCP access uses OIDC.

## Day-to-day

```bash
git switch -c feature/my-change
# ...edit, commit...
git push -u origin feature/my-change      # CI runs; when green, a PR is opened automatically
# Review and approve the PR in GitHub, then merge → CD deploys to k3s
```

Reach the app (the VM has no public IP):

```bash
gcloud compute start-iap-tunnel k3s-free 30080 --local-host-port=localhost:8080 --zone us-central1-a
curl "http://localhost:8080/api/hello?name=k3s"
```

## Run locally

```bash
mvn verify spotbugs:check          # lint, tests, coverage, SAST
docker build -t demo-app . && docker run -p 8080:8080 demo-app
helm lint helm/demo-app --strict
```

## Notes and limitations

- The image pull secret holds a 1-hour access token that CD refreshes on every deploy. Images are
  cached on the node (`IfNotPresent`), so pod restarts are fine. A brand-new image needs a deploy.
- The e2-micro has 1 GB RAM, and stock k3s alone thrashed it (load 5, ~88% iowait). `k3s-install.sh`
  therefore disables unused components (Traefik, ServiceLB, metrics-server, local-storage, Helm and
  cloud controllers), caps the k3s Go heap (`GOMEMLIMIT=260MiB`), and adds zstd **zram** swap ahead
  of a disk swapfile. Measured result: load ~1, memory pressure under 10%. Keep `replicaCount: 1`.
- Rotate the CI deploy credentials with `scripts/k3s-install.sh --creds-only`.
- The budget alert is created in the billing account's currency (e.g. 1 MYR / 1 USD).
- Third-party actions are pinned to commit SHAs. Dependabot keeps them, Maven deps and the base
  image current.
- Tear everything down with `scripts/teardown.sh`.
