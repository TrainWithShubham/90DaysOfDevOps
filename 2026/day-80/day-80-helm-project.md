# Day 80: Production-Grade Helm Chart, Multi-Env Deployment & GitOps CI/CD (AI-BankApp)

**Project Repository:** [rashid-khan681/AI-BankApp-DevOps](https://github.com/rashid-khan681/AI-BankApp-DevOps)  
**Chart Version:** `0.2.0` | **App Version:** `2.0.0` | **Stack:** 6 Microservices (Spring Boot 3.4, FastAPI Fraud Shield, FastAPI Notification Engine, Redis 7, MySQL 8.0, Ollama TinyLlama)

---

## 1. Multi-Environment Values Files & Comparison

| Configuration | `values-dev.yaml` (Local Kind) | `values-staging.yaml` (Pre-Prod) | `values-prod.yaml` (Production) |
| :--- | :--- | :--- | :--- |
| **Target Cluster** | Local Kind (`ARM64`) | Staging Kubernetes / EKS | Production Kubernetes / EKS |
| **Replicas / HPA** | Fixed `1` replica (HPA disabled) | HPA enabled (`2–3` replicas) | HPA enabled (`2–4` replicas) |
| **Images** | Local ARM64 builds (`v3-arm64`, `local-arm64`) | Staging registry tags | Pinned immutable release tags |
| **StorageClass & PVCs** | Kind `standard` | `gp3` (`5Gi` / `10Gi`) | `gp3` (`20Gi` MySQL / `10Gi` Ollama) |
| **ResourceQuota** | Disabled (previewed via `helm diff`) | Enabled | Enabled |
| **Gateway / Access** | `kubectl port-forward` | Internal ingress | Envoy Gateway enabled |
| **Security Context & NetPol** | Non-root (`UID 999` Redis), `CAP_DROP: ALL`, `NetworkPolicy` | Zero-Trust enabled | Zero-Trust enabled |
| **Secrets** | Dev defaults (tested runtime override via `--set`) | Staging credentials | Injected via CI / External Secrets Manager |

### `values-dev.yaml`
```yaml
bankapp:
  replicaCount: 1
  image:
    repository: trainwithshubham/ai-bankapp-eks
    tag: "v3-arm64"
    pullPolicy: IfNotPresent
  resources:
    requests:
      memory: "256Mi"
      cpu: "100m"
    limits:
      memory: "512Mi"
      cpu: "500m"
  autoscaling:
    enabled: false

fraudService:
  enabled: true
  image:
    repository: bankapp-fraud
    tag: "local-arm64"
    pullPolicy: IfNotPresent

notificationService:
  enabled: true
  image:
    repository: bankapp-notify
    tag: "local-arm64"
    pullPolicy: IfNotPresent

redis:
  enabled: true

mysql:
  enabled: true
  resources:
    requests:
      memory: "256Mi"
      cpu: "100m"
    limits:
      memory: "512Mi"
      cpu: "350m"
  persistence:
    size: 2Gi
    storageClass: standard

ollama:
  enabled: true
  model: tinyllama
  resources:
    requests:
      memory: "512Mi"
      cpu: "300m"
    limits:
      memory: "1.5Gi"
      cpu: "1000m"
  persistence:
    size: 5Gi
    storageClass: standard

storageClass:
  create: false

security:
  networkPolicy:
    enabled: true

resourceQuota:
  enabled: false
```

### `values-staging.yaml`
```yaml
bankapp:
  replicaCount: 2
  image:
    repository: trainwithshubham/ai-bankapp-eks
    tag: "v2.0.0"
    pullPolicy: IfNotPresent
  resources:
    requests:
      memory: "256Mi"
      cpu: "250m"
    limits:
      memory: "512Mi"
      cpu: "500m"
  autoscaling:
    enabled: true
    minReplicas: 2
    maxReplicas: 3
    targetCPUUtilization: 75

fraudService:
  enabled: true
  image:
    repository: bankapp-fraud
    tag: "v1.1.0"
    pullPolicy: IfNotPresent

notificationService:
  enabled: true
  image:
    repository: bankapp-notify
    tag: "v1.0.0"
    pullPolicy: IfNotPresent

redis:
  enabled: true

mysql:
  enabled: true
  resources:
    requests:
      memory: "256Mi"
      cpu: "250m"
    limits:
      memory: "512Mi"
      cpu: "500m"
  persistence:
    size: 5Gi
    storageClass: gp3

ollama:
  enabled: true
  model: tinyllama
  resources:
    requests:
      memory: "1Gi"
      cpu: "500m"
    limits:
      memory: "2Gi"
      cpu: "1000m"
  persistence:
    size: 10Gi
    storageClass: gp3

secrets:
  mysqlRootPassword: "StagingPass@456"
  mysqlUser: root
  mysqlPassword: "StagingPass@456"

storageClass:
  create: true

resourceQuota:
  enabled: true
  hard:
    requestsCpu: "4"
    requestsMemory: "4Gi"
    limitsCpu: "6"
    limitsMemory: "8Gi"
```

### `values-prod.yaml`
```yaml
bankapp:
  replicaCount: 4
  image:
    repository: trainwithshubham/ai-bankapp-eks
    tag: "v2.0.0"
    pullPolicy: IfNotPresent
  resources:
    requests:
      memory: "256Mi"
      cpu: "250m"
    limits:
      memory: "512Mi"
      cpu: "500m"
  autoscaling:
    enabled: true
    minReplicas: 2
    maxReplicas: 4
    targetCPUUtilization: 70

fraudService:
  enabled: true
  image:
    repository: bankapp-fraud
    tag: "v1.1.0"
    pullPolicy: IfNotPresent

notificationService:
  enabled: true
  image:
    repository: bankapp-notify
    tag: "v1.0.0"
    pullPolicy: IfNotPresent

redis:
  enabled: true

mysql:
  enabled: true
  resources:
    requests:
      memory: "512Mi"
      cpu: "500m"
    limits:
      memory: "1Gi"
      cpu: "1000m"
  persistence:
    size: 20Gi
    storageClass: gp3

ollama:
  enabled: true
  model: tinyllama
  resources:
    requests:
      memory: "2Gi"
      cpu: "900m"
    limits:
      memory: "2.5Gi"
      cpu: "1500m"
  persistence:
    size: 10Gi
    storageClass: gp3

secrets:
  mysqlRootPassword: "ProdSecure@789"
  mysqlUser: root
  mysqlPassword: "ProdSecure@789"

storageClass:
  create: true

resourceQuota:
  enabled: true
  hard:
    requestsCpu: "6"
    requestsMemory: "8Gi"
    limitsCpu: "10"
    limitsMemory: "12Gi"

gateway:
  enabled: true
```

---

## 2. Helm Hook Template & Annotations Explained

Template: `helm-chart/bankapp/templates/pre-install-job.yaml`

```yaml
{{- if .Values.mysql.enabled }}
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ include "bankapp.fullname" . }}-db-ready
  namespace: {{ .Release.Namespace }}
  labels:
    {{- include "bankapp.labels" . | nindent 4 }}
  annotations:
    # post-install avoids fresh-install deadlock with in-chart MySQL;
    # for external DBs (e.g. AWS RDS), use pre-install,pre-upgrade.
    "helm.sh/hook": post-install,post-upgrade
    "helm.sh/hook-weight": "0"
    "helm.sh/hook-delete-policy": before-hook-creation
spec:
  activeDeadlineSeconds: 120
  backoffLimit: 10
  template:
    metadata:
      labels:
        app: {{ include "bankapp.fullname" . }}-db-check
    spec:
      restartPolicy: Never
      containers:
        - name: db-check
          image: busybox:1.36
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
          command:
            - /bin/sh
            - -c
            - |
              echo "Waiting for MySQL ({{ include "bankapp.fullname" . }}-mysql:3306)..."
              until nc -z {{ include "bankapp.fullname" . }}-mysql 3306; do
                echo "MySQL not ready, retrying in 3s..."
                sleep 3
              done
              echo "MySQL is ready and accepting connections!"
          resources:
            requests:
              memory: "32Mi"
              cpu: "50m"
            limits:
              memory: "64Mi"
              cpu: "100m"
{{- end }}
```

### Annotations Breakdown
- **`"helm.sh/hook": post-install,post-upgrade`**: Triggers the `db-ready` Job immediately after Helm creates or updates release resources. Because MySQL is packaged inside the same chart, running on `post-install` prevents a fresh-install deadlock (a `pre-install` hook would block forever waiting for a MySQL Service that does not exist yet). For an external managed DB like AWS RDS, this changes to `pre-install,pre-upgrade`.
- **`"helm.sh/hook-weight": "0"`**: Controls execution order across multiple hooks in the same phase (lower numeric values run first).
- **`"helm.sh/hook-delete-policy": before-hook-creation`**: Deletes any previous `bankapp-dev-db-ready` Job before creating the new one on upgrades, preventing `jobs.batch already exists` failures while preserving the latest completed Job logs for inspection.
- **Zero-Trust `NetworkPolicy` Alignment**: The hook pod uses label `app: bankapp-dev-db-check`, which is explicitly allowed on TCP `3306` in `networkpolicy.yaml`.

---

## 3. Live Deployment (`helm list -A`) & App UI

![Helm List Output](screenshots/helm-list.png)

```text
NAME            NAMESPACE       REVISION        UPDATED                                 STATUS          CHART           APP VERSION
bankapp-dev     dev             10              2026-12-21 23:09:52 +0530 IST           deployed        bankapp-0.2.0   2.0.0
```

- Verified versioned `.tgz` packaging (`bankapp-0.2.0.tgz`), `index.yaml` SHA-256 digest generation, live rollback drill (`Revision 5: 0.2.0` -> `Revision 6: Rollback to 4 (0.1.0)` -> `Revision 7: 0.2.0`), idempotent `helm upgrade --install --wait` (`Revision 10`), and `helm diff` change preview for `ResourceQuota` (`4 CPU / 4Gi` requests, `8 CPU / 8Gi` limits).

![NovaBank AI Dashboard](screenshots/dashboard.png)
![NovaBank AI Copilot](screenshots/ai-chatbot.png)

---

## 4. Multi-Service `helm test` Output (`dev`)

Command:
```bash
helm test bankapp-dev -n dev --logs
```

Output:
```text
NAME: bankapp-dev
LAST DEPLOYED: Mon Dec 21 01:17:06 2026
NAMESPACE: dev
STATUS: deployed
REVISION: 5
DESCRIPTION: Upgrade complete
TEST SUITE:     bankapp-dev-test
Last Started:   Mon Dec 21 01:17:11 2026
Last Completed: Mon Dec 21 01:17:14 2026
Phase:          Succeeded

POD LOGS: bankapp-dev-test (test-microservices)
=== 1. Core Banking Health ===
{"status":"UP","groups":["liveness","readiness"]}
=== 2. Fraud Shield Health ===
{"status":"UP","service":"fraud-shield","redis":"connected"}
=== 3. Notification Engine Health ===
{"status":"UP","service":"notification-engine","redis":"connected"}
ALL MICROSERVICES PASSED HELM TEST!
```

---

## 5. GitOps CI/CD Pipeline Integration with Helm

```text
Git Push (helm-chart/**)
   │
   ▼
GitHub Actions (.github/workflows/helm-ci.yaml)
   ├── 1. helm lint helm-chart/bankapp
   ├── 2. helm template render validation (values-dev, values-staging, values-prod)
   ├── 3. helm package -> helm-chart/charts-repo/bankapp-0.2.0.tgz
   ├── 4. helm repo index -> updates index.yaml with SHA-256 digest
   └── 5. Uploads versioned chart artifact
   │
   ▼
ArgoCD GitOps Controller (gitops/)
   ├── gitops/argocd-app-dev.yaml  -> tracks main + values-dev.yaml (automated prune + selfHeal)
   └── gitops/argocd-app-prod.yaml -> tracks main + values-prod.yaml (manual approval sync)
```

- **CI vs CD Separation:** GitHub Actions validates syntax, multi-env rendering, and immutable `.tgz` packaging without holding cluster admin kubeconfigs. ArgoCD runs inside the cluster, pulls desired state from Git, auto-heals drift in `dev`, and gates `prod` behind human approval.
- **Pre-Apply & Post-Deploy Gates:** `helm diff upgrade` previews exact manifest changes (such as enabling `ResourceQuota`) before rollout, and `helm test` verifies all live microservices post-deploy.

---

## 6. Comparison: Helm vs Raw Manifests vs Kustomize (AI-BankApp)

| Criteria | Raw Kubernetes Manifests | Kustomize | Helm (`bankapp` v0.2.0) |
| :--- | :--- | :--- | :--- |
| **6 Microservices x 3 Envs** | 45+ duplicated YAML files across `dev`/`staging`/`prod`; high drift risk | Clean `base/` + `overlays/` strategic patches without Go templates | Single template set + 3 concise `values-*.yaml` files |
| **Feature Toggles** | Manual copy/remove per environment | Separate patch/component folders required | Native `{{- if .Values.hpa.enabled }}` / `resourceQuota` / `gateway` toggles |
| **Hooks & Smoke Tests** | External shell scripts required | Overlay-only; no lifecycle hooks or test runner | Built-in `post-install`/`post-upgrade` DB readiness hook + `helm test` |
| **Release History & Rollback** | No release ledger; manual `kubectl rollout undo` per resource | Relies on Git history + ArgoCD syncs | Atomic release ledger (`helm history`, `helm rollback bankapp-dev 4`) |
| **Artifact Distribution** | Loose YAML files | Git directories / OCI | Versioned `.tgz` package + `index.yaml` with SHA-256 digest |
| **Best Fit for AI-BankApp** | Quick one-off learning only | Good when patching third-party YAML without templating | **Best fit** for 6 interdependent services needing unified versioning, hooks, tests, and multi-env parity |

---

## 7. Production Secrets Management

Runtime secret override was validated without committing credentials via:
```bash
helm upgrade --install bankapp-dev charts-repo/bankapp-0.2.0.tgz \
  -f bankapp/values-dev.yaml -n dev \
  --set secrets.mysqlPassword="InjectedFromCISecret" --dry-run=client
```

For real production Kubernetes clusters (EKS / GKE), I would replace static values with:
1. **External Secrets Operator (ESO) + AWS Secrets Manager / HashiCorp Vault (Primary):** Store MySQL credentials, JWT keys, and API tokens in AWS Secrets Manager with automatic rotation. Include an `ExternalSecret` resource in the Helm chart so ESO syncs values into Kubernetes Secrets via IRSA (IAM Roles for Service Accounts) with zero secrets in Git.
2. **Encrypted GitOps Secrets (Alternative):** Use **Bitnami Sealed Secrets** or **Mozilla SOPS + AWS KMS** (`helm-secrets`) if encrypted secret manifests must live alongside ArgoCD configs in Git.
3. **Cluster Hardening:** Enable KMS encryption at rest for `etcd` (`EncryptionConfiguration`), restrict `Secret` RBAC permissions, and inject CI secrets via OIDC rather than shell-history CLI flags.
