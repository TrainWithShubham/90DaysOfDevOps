# Day 78: Introduction to Helm and Chart Basics

This document covers my hands-on execution of Day 78 of the #90DaysOfDevOps challenge. Today I installed **Helm (`v4.3.0`)**, spun up a 3-node **Kind** Kubernetes cluster (`v1.35.0`), explored the **AI-BankApp** raw Kubernetes manifests, deployed and customized **Bitnami MySQL** via CLI overrides and a declarative `values.yaml` file, practiced release lifecycle operations (**install, upgrade, history, rollback, uninstall**), and dissected the internal anatomy of a production Helm chart.

---

## Task 1: Understand Helm Concepts

### 1. What is Helm?
* **Package Manager for Kubernetes:** Just as `apt`, `yum`, or `brew` manage OS packages, Helm packages, versions, installs, upgrades, and rolls back Kubernetes applications.
* **Templating Engine:** Uses Go templates (`{{ .Values... }}`) so a single chart blueprint can deploy consistently across `dev`, `staging`, and `prod` using environment-specific configuration files.
* **Client-Only Architecture:** Helm reads the active `~/.kube/config` context directly to communicate with the Kubernetes API server and stores immutable release revision snapshots inside the cluster as Kubernetes Secrets (`type: helm.sh/release.v1`).

### 2. Core Concepts
* **Chart:** A versioned package/directory of files (`Chart.yaml`, `values.yaml`, `templates/`, `charts/`) that defines a related set of Kubernetes resources (e.g., StatefulSet + Services + Secret + PVC + ConfigMap).
* **Release:** A running instance of a chart deployed inside a Kubernetes cluster. The same chart (`bitnami/mysql`) can be installed multiple times in the same cluster under different release names (`bankapp-mysql`, `bankapp-mysql-v2`), each with its own independent revision history.
* **Repository:** A central location (HTTP/HTTPS chart repo with `index.yaml` or OCI registry `oci://`) where packaged charts are stored and shared.
* **Values:** Key-value configuration parameters passed at deploy/upgrade time to customize chart templates without modifying template source files.
  * **Values Precedence (Lowest → Highest):** Default `values.yaml` inside chart → custom `-f values.yaml` file → CLI `--set key=value` flags.

### 3. Why Helm Over Raw Manifests? (AI-BankApp `k8s/` Perspective)
The **AI-BankApp** repository (`feat/gitops` branch) contains **12 separate hardcoded YAML files** inside `k8s/` (`bankapp-deployment.yml`, `cert-manager.yml`, `configmap.yml`, `gateway.yml`, `hpa.yml`, `mysql-deployment.yml`, `namespace.yml`, `ollama-deployment.yml`, `pv.yml`, `pvc.yml`, `secrets.yml`, `service.yml`). Managing raw manifests across environments creates four major problems that Helm solves:

| Challenge with Raw YAML (`kubectl apply`) | How Converting AI-BankApp to a Helm Chart Solves It |
| :--- | :--- |
| **Environment Duplication:** Changing image tags, replicas, resource limits, or DB credentials across `dev`/`staging`/`prod` requires duplicating or manually editing 12 files per environment. | **Single Chart, Multiple Values Files:** One set of templates paired with `values-dev.yaml`, `values-staging.yaml`, and `values-prod.yaml`. |
| **No Atomic Multi-Resource Rollback:** `kubectl rollout undo` only reverts a Deployment/StatefulSet — it does not revert associated ConfigMaps, Secrets, or Services. | **Full Release Rollback:** `helm rollback <release> <rev>` restores the entire application stack atomically to a previous revision snapshot. |
| **Manual Dependency Wiring:** MySQL requires separate Deployment, Secret, PV, PVC, and Service manifests before deploying the banking app. | **Chart Dependencies:** MySQL can be declared as a subchart dependency in `Chart.yaml`, deploying the database and application together cleanly. |
| **Hardcoded & Repeated Metadata:** Labels, namespaces, and credentials are hardcoded across 12 files. | **Reusable Helpers & Schema Validation:** `_helpers.tpl` enforces consistent labels/names across all resources, and `values.schema.json` validates inputs before deployment. |

---

## Task 2: Install Helm and Explore the AI-BankApp

Cloned `TrainWithShubham/AI-BankApp-DevOps` (`feat/gitops` branch), created a 3-node Kind cluster (`1 control-plane + 2 workers`) using `setup-k8s/kind-config.yml`, installed Helm via Homebrew, verified cluster connectivity, and listed all 12 raw manifests in `k8s/`.

### Verification Output
```bash
$ helm version && kubectl get nodes && helm list && ls k8s/
version.BuildInfo{Version:"v4.3.0", GitCommit:"bec5b06ed841fe5269972d864d5177944fd5970f", GitTreeState:"clean", GoVersion:"go1.27.1", KubeClientVersion:"v1.37"}
NAME                        STATUS   ROLES           AGE     VERSION
tws-cluster-control-plane   Ready    control-plane   6m50s   v1.35.0
tws-cluster-worker          Ready    <none>          6m36s   v1.35.0
tws-cluster-worker2         Ready    <none>          6m36s   v1.35.0
NAME    NAMESPACE       REVISION        UPDATED STATUS  CHART   APP VERSION
bankapp-deployment.yml  configmap.yml           hpa.yml                 namespace.yml           pv.yml                  secrets.yml
cert-manager.yml        gateway.yml             mysql-deployment.yml    ollama-deployment.yml   pvc.yml                 service.yml
```

**Task 2 Proof (Helm Installed, 3-Node Kind Cluster Ready & 12 Raw Manifests Verified):**
![Helm Install and Kind Cluster Setup](screenshots/task-2-helm-cluster-setup.png)

---

## Task 3: Deploy MySQL Using a Helm Chart

Added and updated the Bitnami chart repository (`https://charts.bitnami.com/bitnami`) and deployed `bitnami/mysql` (`CHART: mysql-14.0.3`, `APP VERSION: 9.4.0`) as release `bankapp-mysql` with `bankappdb`, resource requests/limits, and a `5Gi` PVC.

### Real-World Troubleshooting: Fixing `Init:ImagePullBackOff` (Bitnami Image Policy Change)
* **Issue:** On the initial `helm install`, `pod/bankapp-mysql-0` entered **`Init:ImagePullBackOff`** even though the release reported `STATUS: deployed` and the 5Gi PVC bound cleanly.
* **Diagnosis:** Running `kubectl get pod bankapp-mysql-0 -o jsonpath=...` and `kubectl describe pod bankapp-mysql-0` revealed that both the init container (`preserve-logs-symlinks`) and main container (`mysql`) failed to pull `docker.io/bitnami/mysql:9.4.0-debian-12-r1` (`rpc error: code = NotFound ... not found`) due to Bitnami's August 28, 2025 free image catalog change moving versioned images to `docker.io/bitnamilegacy/*`.
* **Resolution:** Uninstalled the failed release, deleted the residual StatefulSet PVC (`data-bankapp-mysql-0`) so Revision 1 would remain healthy for future rollbacks, and reinstalled with Helm value overrides:
  ```bash
  helm install bankapp-mysql bitnami/mysql \
    --set global.security.allowInsecureImages=true \
    --set image.repository=bitnamilegacy/mysql \
    --set auth.rootPassword='Test@123' \
    --set auth.database=bankappdb \
    --set primary.resources.requests.memory=256Mi \
    --set primary.resources.requests.cpu=250m \
    --set primary.resources.limits.memory=512Mi \
    --set primary.resources.limits.cpu=500m \
    --set primary.persistence.size=5Gi
  ```

### Verification Output (`1/1 Running` + `bankappdb` Created)
```bash
$ helm list && kubectl get pods,svc,pvc -l app.kubernetes.io/instance=bankapp-mysql && kubectl exec bankapp-mysql-0 -- mysql -uroot -p'Test@123' -e "SHOW DATABASES;"
NAME            NAMESPACE       REVISION        UPDATED                                 STATUS          CHART           APP VERSION
bankapp-mysql   default         1               2026-12-08 01:22:08.411248 +0530 IST    deployed        mysql-14.0.3    9.4.0
NAME                  READY   STATUS    RESTARTS   AGE
pod/bankapp-mysql-0   1/1     Running   0          2m27s

NAME                             TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)    AGE
service/bankapp-mysql            ClusterIP   10.96.194.167   <none>        3306/TCP   2m27s
service/bankapp-mysql-headless   ClusterIP   None            <none>        3306/TCP   2m27s

NAME                                         STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
persistentvolumeclaim/data-bankapp-mysql-0   Bound    pvc-7078a750-9c63-4d50-b383-ad0667274354   5Gi        RWO            standard       <unset>                 2m27s

Database
bankappdb
information_schema
mysql
performance_schema
sys
```

**Task 3 Proof (Bitnami MySQL Deployed via Helm & `bankappdb` Verified):**
![Bitnami MySQL Helm Deployment and Database Verification](screenshots/task-3-helm-mysql-deploy.png)

---

## Task 4: Customize a Deployment with Values Files

Inspected available chart defaults via `helm show values bitnami/mysql`, created a declarative `mysql-values.yaml` file enabling the Prometheus MySQL metrics sidecar (`mysqld-exporter`), deployed a second independent release (`bankapp-mysql-v2`) alongside `bankapp-mysql`, verified both releases running side by side, and cleaned up `bankapp-mysql-v2` + its PVC.

### `mysql-values.yaml`
```yaml
global:
  security:
    allowInsecureImages: true

image:
  repository: bitnamilegacy/mysql

auth:
  rootPassword: "Test@123"
  database: bankappdb

primary:
  resources:
    limits:
      cpu: 500m
      memory: 512Mi
    requests:
      cpu: 250m
      memory: 256Mi
  persistence:
    size: 5Gi
    storageClass: ""

metrics:
  enabled: true
  image:
    repository: bitnamilegacy/mysqld-exporter
  serviceMonitor:
    enabled: false
```

### Field-by-Field Explanation
* **`global.security.allowInsecureImages: true`**: Bypasses Bitnami's built-in image origin check so overridden `bitnamilegacy/*` images are accepted.
* **`image.repository: bitnamilegacy/mysql`**: Points both the primary MySQL container and init container to the working archive image (`9.4.0-debian-12-r1`).
* **`auth.rootPassword` & `auth.database`**: Sets the root password (stored in a Helm-managed Kubernetes Secret) and initializes `bankappdb` on startup.
* **`primary.resources.requests` / `limits`**: Guarantees minimum scheduling resources (`250m` CPU, `256Mi` RAM) and enforces hard ceilings (`500m` CPU, `512Mi` RAM).
* **`primary.persistence.size: 5Gi` & `storageClass: ""`**: Provisions a `5Gi` PersistentVolumeClaim using the cluster's default StorageClass (`standard` in Kind).
* **`metrics.enabled: true`**: Injects a Prometheus `mysqld-exporter` sidecar container into the MySQL pod (turning `1/1` into `2/2` containers) and creates a ClusterIP metrics service on port `9104/TCP`.
* **`metrics.image.repository: bitnamilegacy/mysqld-exporter`**: Overrides the exporter image repository (`0.17.2-debian-12-r16`) to avoid `ImagePullBackOff`.
* **`metrics.serviceMonitor.enabled: false`**: Prevents creating a Prometheus Operator `ServiceMonitor` CRD since Prometheus Operator is not installed in this Kind cluster.

### Verification Output (`helm list` Showing Both Releases)
```bash
$ helm list && kubectl get pods -l app.kubernetes.io/name=mysql
NAME                    NAMESPACE       REVISION        UPDATED                                 STATUS          CHART           APP VERSION
bankapp-mysql           default         1               2026-12-08 01:22:08.411248 +0530 IST    deployed        mysql-14.0.3    9.4.0
bankapp-mysql-v2        default         1               2026-12-08 02:03:48.071438 +0530 IST    deployed        mysql-14.0.3    9.4.0
NAME                 READY   STATUS    RESTARTS   AGE
bankapp-mysql-0      1/1     Running   0          44m
bankapp-mysql-v2-0   2/2     Running   0          2m36s
```

**Task 4 Proof (`helm list` Showing Both `bankapp-mysql` and `bankapp-mysql-v2` Releases):**
![Helm List Showing Deployed Releases](screenshots/task-4-helm-list-releases.png)

---

## Task 5: Manage Releases — Upgrade, History & Rollback

Upgraded `bankapp-mysql` from **Revision 1** to **Revision 2** using `helm upgrade bankapp-mysql bitnami/mysql -f mysql-values.yaml` (passing the full declarative values file avoids resetting previous `--set` overrides like `image.repository` or immutable `5Gi` StatefulSet `volumeClaimTemplates`), verified the rolling update added the `mysqld-exporter` sidecar (`2/2 Running`) and `service/bankapp-mysql-metrics` (`9104/TCP`), and then executed `helm rollback bankapp-mysql 1`.

* Rolling back created **Revision 3 (`Rollback to 1`)**, restored `pod/bankapp-mysql-0` to `1/1 Running`, and automatically removed the extra `service/bankapp-mysql-metrics` service.
* Confirmed all three immutable release snapshots stored in Kubernetes Secrets (`sh.helm.release.v1.bankapp-mysql.v1`, `.v2`, `.v3`).

### Verification Output
```bash
$ helm history bankapp-mysql && kubectl get pods,svc -l app.kubernetes.io/instance=bankapp-mysql && kubectl get secrets -l owner=helm,name=bankapp-mysql
REVISION        UPDATED                         STATUS          CHART           APP VERSION     DESCRIPTION
1               Tue Dec  8 01:22:08 2026        superseded      mysql-14.0.3    9.4.0           Install complete
2               Tue Dec  8 02:25:34 2026        superseded      mysql-14.0.3    9.4.0           Upgrade complete
3               Tue Dec  8 02:27:57 2026        deployed        mysql-14.0.3    9.4.0           Rollback to 1
NAME                  READY   STATUS    RESTARTS   AGE
pod/bankapp-mysql-0   1/1     Running   0          2m54s

NAME                             TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)    AGE
service/bankapp-mysql            ClusterIP   10.96.194.167   <none>        3306/TCP   68m
service/bankapp-mysql-headless   ClusterIP   None            <none>        3306/TCP   68m
NAME                                  TYPE                 DATA   AGE
sh.helm.release.v1.bankapp-mysql.v1   helm.sh/release.v1   1      68m
sh.helm.release.v1.bankapp-mysql.v2   helm.sh/release.v1   1      5m19s
sh.helm.release.v1.bankapp-mysql.v3   helm.sh/release.v1   1      2m55s
```

**Task 5 Proof (`helm history` Showing Upgrade & Rollback Revisions + Helm Release Secrets):**
![Helm History Upgrade and Rollback Revisions](screenshots/task-5-helm-upgrade-rollback.png)

---

## Task 6: Explore a Chart's Structure

Pulled and extracted the `bitnami/mysql` chart locally (`helm pull bitnami/mysql --untar`), inspected `Chart.yaml`, `templates/primary/statefulset.yaml`, and `templates/_helpers.tpl`, tested offline rendering with `helm template`, and cleaned up all lab releases and temporary files.

### Chart Directory Structure & Explanation
```text
mysql/
├── .helmignore                       # Patterns ignored when packaging the chart
├── Chart.yaml                        # Chart metadata (apiVersion, name, version, appVersion, dependencies)
├── Chart.lock                        # Exact locked versions of subchart dependencies (bitnami/common)
├── README.md                         # Auto-generated chart parameter documentation
├── values.yaml                       # Default configuration values (75 KB of configurable knobs)
├── values.schema.json                # JSON Schema for validating user-supplied values
├── charts/                           # Subchart dependencies (common library chart)
└── templates/                        # Go-templated Kubernetes manifests
    ├── _helpers.tpl                  # Reusable Go template functions (naming, image assembly)
    ├── NOTES.txt                     # Post-install/upgrade instructions rendered to terminal
    ├── secrets.yaml                  # Credential Secret template
    ├── metrics-svc.yaml              # Conditional Service for mysqld-exporter (port 9104)
    ├── networkpolicy.yaml            # Optional NetworkPolicy template
    ├── servicemonitor.yaml           # Optional Prometheus Operator CRD template
    ├── primary/
    │   ├── statefulset.yaml          # Primary MySQL StatefulSet with Go templating & config checksum
    │   ├── svc.yaml                  # ClusterIP Service (3306)
    │   ├── svc-headless.yaml         # Headless Service for StatefulSet DNS
    │   ├── configmap.yaml            # MySQL configuration file (my.cnf)
    │   └── pdb.yaml                  # PodDisruptionBudget template
    └── secondary/                    # Read-replica templates (used in replication architecture)
```

### `version` vs `appVersion` in `Chart.yaml`
From `mysql/Chart.yaml`:
```yaml
apiVersion: v2
name: mysql
version: 14.0.3
appVersion: 9.4.0
```
* **`version` (`14.0.3`) — Chart Version:** Follows strict Semantic Versioning (SemVer 2) and tracks changes to the **Helm chart packaging itself** (templates, `values.yaml`, helper macros, subchart dependencies). It increments whenever chart templates change — even if the underlying MySQL version stays the same.
* **`appVersion` (`9.4.0`) — Application Version:** Informational metadata tracking the version of the **actual software running inside the container** (MySQL `9.4.0`). It is not required to follow SemVer and is displayed in the `APP VERSION` column of `helm list` and `helm search repo`.

### Comparison: Raw Kubernetes Manifests vs Helm Chart (MySQL)

| Aspect | AI-BankApp `k8s/mysql-deployment.yml` (Raw YAML) | Bitnami MySQL Helm Chart (`14.0.3`) |
| :--- | :--- | :--- |
| **Workload Controller** | Hardcoded `Deployment` | Production `StatefulSet` with stable pod identity (`-0`) |
| **Secrets** | Hardcoded base64 strings in separate `secrets.yml` | Generated and managed via `templates/secrets.yaml` and `auth.*` values |
| **Storage** | Manual `pv.yml` + `pvc.yml` files | Dynamic PVC configured via `primary.persistence.size` |
| **Replicas & Resources** | Hardcoded in YAML | Parameterized via `values.yaml` (`resources`, `architecture`) |
| **Metrics** | Not included | Single toggle (`metrics.enabled: true`) adds sidecar + Service |
| **Rollback** | Manual (`git revert` + `kubectl apply`) | Built-in atomic `helm rollback <release> <revision>` |

### Offline Template Rendering & Final Cleanup Verification
```bash
$ helm template bankapp-mysql ./mysql -f mysql-values.yaml | grep -A 8 "kind: StatefulSet"
kind: StatefulSet
metadata:
  name: bankapp-mysql
  namespace: "default"
  labels:
    app.kubernetes.io/instance: bankapp-mysql
    app.kubernetes.io/managed-by: Helm
    app.kubernetes.io/name: mysql
    app.kubernetes.io/version: 9.4.0

$ helm uninstall bankapp-mysql && kubectl delete pvc data-bankapp-mysql-0 && rm -rf mysql/
release "bankapp-mysql" uninstalled
persistentvolumeclaim "data-bankapp-mysql-0" deleted from default namespace

$ helm list && kubectl get pods,pvc
NAME    NAMESPACE       REVISION        UPDATED STATUS  CHART   APP VERSION
No resources found in default namespace.
```

**Task 6 Proof (Pulled Chart Structure, `Chart.yaml` Metadata & Go Template Syntax):**
![Bitnami MySQL Helm Chart Structure and Go Templates](screenshots/task-6-helm-chart-structure.png)