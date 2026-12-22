# Day 79: Creating a Custom Helm Chart for AI-BankApp

This document covers my hands-on execution of Day 79 of the #90DaysOfDevOps challenge. Today I converted the **12 hardcoded raw Kubernetes YAML files** from the **AI-BankApp** (`TrainWithShubham/AI-BankApp-DevOps`, branch `feat/gitops`) into a single, configurable, reusable **Custom Helm Chart (`bankapp`)** — packaging the Spring Boot banking application, MySQL database, and Ollama AI chatbot into one `helm install` command, validating it with `helm lint` and `helm template`, and deploying it live on a 3-node Kind cluster (`arm64`).

---

## Task 1: Scaffold the Chart and Study the Raw Manifests

Verified the `feat/gitops` branch in `AI-BankApp-DevOps`, inspected all 12 raw Kubernetes YAML files in `k8s/`, scaffolded a new Helm chart with `helm create bankapp`, and removed the boilerplate Nginx `.yaml` templates and `tests/` directory while keeping `_helpers.tpl` and `NOTES.txt`.

### Raw Manifests (`k8s/`) to Custom Helm Chart Mapping

| # | Raw File (`k8s/`) | Purpose | Custom Helm Chart Mapping |
| :--- | :--- | :--- | :--- |
| 1 | `namespace.yml` | Creates `bankapp` namespace | Dynamic via `helm install -n bankapp --create-namespace` (`{{ .Release.Namespace }}`) |
| 2 | `configmap.yml` | Hardcoded MySQL host/port/DB & Ollama URL | `templates/configmap.yaml` |
| 3 | `secrets.yml` | Hardcoded base64 MySQL credentials | `templates/secrets.yaml` (auto-encoded via `b64enc`) |
| 4 | `pv.yml` | AWS EBS CSI `gp3` StorageClass | `templates/storage.yaml` (conditional via `storageClass.create`) |
| 5 | `pvc.yml` | PVCs for MySQL (`5Gi`) & Ollama (`10Gi`) | `templates/storage.yaml` (conditional PVCs) |
| 6 | `bankapp-deployment.yml` | Spring Boot app with Init Containers, probes & `envFrom` | `templates/bankapp-deployment.yaml` |
| 7 | `mysql-deployment.yml` | MySQL 8.0 with `Recreate` strategy, volume mount & probes | `templates/mysql-deployment.yaml` |
| 8 | `ollama-deployment.yml` | Ollama AI with `postStart` model pull & readiness probe | `templates/ollama-deployment.yaml` |
| 9 | `service.yml` | ClusterIP Services for MySQL, Ollama & BankApp (`ClientIP`) | `templates/services.yaml` |
| 10 | `hpa.yml` | HPA for BankApp (`2-4` replicas, `70%` CPU) | `templates/hpa.yaml` |
| 11 | `gateway.yml` | Envoy Gateway + `HTTPRoute` + TLS (EKS) | Optional feature flag in `values.yaml` (`gateway.enabled: false`) |
| 12 | `cert-manager.yml` | Let's Encrypt `ClusterIssuer` (EKS) | Cluster-wide EKS add-on |

**Task 1 Proof (Raw `k8s/` Manifests, Scaffolded Chart Layout & Retained `_helpers.tpl` Defines):**
![Helm Chart Scaffolding and Raw Manifest Exploration](screenshots/task-1-chart-scaffold.png)

---

## Task 2: Define `Chart.yaml` and `values.yaml`

Defined chart metadata in `bankapp/Chart.yaml` (`apiVersion: v2`, `type: application`, `version: 0.1.0`, `appVersion: "1.0.0"`) and extracted every hardcoded value from the raw manifests into `bankapp/values.yaml`.

### Complete `bankapp/values.yaml`

```yaml
# BankApp configuration
bankapp:
  replicaCount: 4
  image:
    repository: trainwithshubham/ai-bankapp-eks
    tag: "latest"
    pullPolicy: Always
  resources:
    requests:
      memory: "256Mi"
      cpu: "250m"
    limits:
      memory: "512Mi"
      cpu: "500m"
  service:
    type: ClusterIP
    port: 8080
  autoscaling:
    enabled: true
    minReplicas: 2
    maxReplicas: 4
    targetCPUUtilization: 70

# MySQL configuration
mysql:
  enabled: true
  image:
    repository: mysql
    tag: "8.0"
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

# Ollama AI configuration
ollama:
  enabled: true
  image:
    repository: ollama/ollama
    tag: "latest"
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

# Shared configuration
config:
  mysqlDatabase: bankappdb
  ollamaUrl: ""  # Auto-generated from service name if empty

# Secrets
secrets:
  mysqlRootPassword: "Test@123"
  mysqlUser: root
  mysqlPassword: "Test@123"

# Storage
storageClass:
  create: true
  name: gp3
  provisioner: ebs.csi.aws.com

# Gateway (optional -- for EKS with Envoy Gateway)
gateway:
  enabled: false
  hostname: ""
  tls:
    enabled: false
```

### Configuration Breakdown
* **`bankapp.*`**: Controls the Spring Boot image, `pullPolicy`, CPU/memory requests & limits, ClusterIP service port (`8080`), fallback `replicaCount` (used only when HPA is disabled), and HPA bounds (`2-4` pods at `70%` CPU).
* **`mysql.*`**: Includes an `enabled` toggle (allowing teams to swap in managed Amazon RDS by setting `mysql.enabled=false`), MySQL `8.0` image, resources, and `5Gi` storage class/size.
* **`ollama.*`**: Includes an `enabled` toggle to disable the entire AI chatbot tier with one boolean, plus a parameterized `model` (`tinyllama`) so models can be swapped without editing YAML.
* **`config.*`**: Holds non-sensitive shared values (`bankappdb` and optional external `ollamaUrl`, which defaults dynamically to `http://<fullname>-ollama:11434`).
* **`secrets.*`**: Holds plaintext defaults that are automatically base64-encoded at render time via `b64enc` (and easily overridden in CI/CD or via external secret managers).
* **`storageClass.*` & `gateway.*`**: Enable AWS EKS-specific infrastructure (`gp3` EBS CSI StorageClass and Envoy Gateway) while letting local Kind deployments disable them cleanly via `--set`.

**Task 2 Proof (`Chart.yaml` Metadata & Structured `values.yaml` Sections):**
![Chart.yaml and values.yaml Configuration](screenshots/task-2-chart-values-yaml.png)

---

## Task 3: Write the Core Templates (`configmap.yaml`, `secrets.yaml`, `storage.yaml`)

Converted `k8s/configmap.yml`, `k8s/secrets.yml`, `k8s/pv.yml`, and `k8s/pvc.yml` into dynamic templates, customized `NOTES.txt` for AI-BankApp, and verified conditional rendering with `helm template`.

### Side-by-Side Comparison: Raw Manifests vs Helm Templates

#### 1. `k8s/configmap.yml` vs `bankapp/templates/configmap.yaml`

| Raw `k8s/configmap.yml` (Hardcoded) | Helm `templates/configmap.yaml` (Dynamic) |
| :--- | :--- |
| `name: bankapp-config` / `namespace: bankapp` | `name: {{ include "bankapp.fullname" . }}-config` / `namespace: {{ .Release.Namespace }}` |
| `MYSQL_HOST: mysql-service` | `MYSQL_HOST: {{ include "bankapp.fullname" . }}-mysql` |
| `MYSQL_DATABASE: bankappdb` | `MYSQL_DATABASE: {{ .Values.config.mysqlDatabase \| quote }}` |
| `OLLAMA_URL: http://ollama-service:11434` | `OLLAMA_URL: {{ default (printf "http://%s-ollama:11434" (include "bankapp.fullname" .)) .Values.config.ollamaUrl \| quote }}` |

#### 2. `k8s/secrets.yml` vs `bankapp/templates/secrets.yaml`

| Raw `k8s/secrets.yml` (Hardcoded Base64) | Helm `templates/secrets.yaml` (Auto-Encoded) |
| :--- | :--- |
| `MYSQL_ROOT_PASSWORD: VGVzdEAxMjM=` | `MYSQL_ROOT_PASSWORD: {{ .Values.secrets.mysqlRootPassword \| b64enc \| quote }}` |
| `MYSQL_USER: cm9vdA==` | `MYSQL_USER: {{ .Values.secrets.mysqlUser \| b64enc \| quote }}` |
| `MYSQL_PASSWORD: VGVzdEAxMjM=` | `MYSQL_PASSWORD: {{ .Values.secrets.mysqlPassword \| b64enc \| quote }}` |

### Troubleshooting Fix During Task 3 (`NOTES.txt` `nil pointer`)
* **Issue:** Running `helm template` initially failed with `executing "bankapp/templates/NOTES.txt" at <.Values.httpRoute.enabled>: nil pointer evaluating interface {}.enabled` because the default Helm v4 starter `NOTES.txt` referenced keys removed when replacing `values.yaml`.
* **Fix:** Replaced `NOTES.txt` with a custom AI-BankApp release summary template guarded by `{{- if .Values.mysql.enabled }}` and `{{- if .Values.ollama.enabled }}`.

**Task 3 Proof (Core Templates Rendered + Base64 Encoding & Conditional Storage Toggle):**
![Core Templates Rendered with Helm Template](screenshots/task-3-core-templates.png)

---

## Task 4: Write the Deployment Templates

Created `bankapp-deployment.yaml`, `mysql-deployment.yaml`, and `ollama-deployment.yaml` while preserving all production behaviors from the raw manifests:
* **BankApp (`bankapp-deployment.yaml`)**: Dynamically wired Init Containers (`wait-for-mysql` and conditional `wait-for-ollama` using `busybox:1.36` + `nc -z`), `/actuator/health` readiness & liveness probes, `envFrom` referencing templated ConfigMap & Secret, `with`/`toYaml` resource injection, and conditional `replicas` omitted whenever HPA is active.
* **MySQL (`mysql-deployment.yaml`)**: Wrapped in `{{- if .Values.mysql.enabled }}`, preserves `strategy.type: Recreate` (preventing `Multi-Attach` errors on `ReadWriteOnce` PVCs), mounts `my-bankapp-mysql-pvc` at `/var/lib/mysql`, and checks health via `mysqladmin ping`.
* **Ollama (`ollama-deployment.yaml`)**: Wrapped in `{{- if .Values.ollama.enabled }}`, preserves `strategy.type: Recreate`, parameterizes the model name (`{{ .Values.ollama.model }}`) inside both the `lifecycle.postStart` pull hook and `readinessProbe` (`ollama list | grep -q tinyllama`).

#### 3. Side-by-Side Comparison: `k8s/ollama-deployment.yml` vs `bankapp/templates/ollama-deployment.yaml`

| Aspect | Raw `k8s/ollama-deployment.yml` | Helm `templates/ollama-deployment.yaml` |
| :--- | :--- | :--- |
| **Toggleable Deployment** | Always deployed | Wrapped in `{{- if .Values.ollama.enabled }} ... {{- end }}` |
| **Model Name** | Hardcoded `tinyllama` in `postStart` and `readinessProbe` | Parameterized via `{{ .Values.ollama.model }}` |
| **Resources** | Hardcoded CPU/memory lines | Dynamic block via `{{- with .Values.ollama.resources }}` + `toYaml \| nindent 12` |
| **PVC Reference** | Hardcoded claim name | Dynamic `{{ include "bankapp.fullname" . }}-ollama-pvc` |

**Task 4 Proof (3 Deployment Templates, Init Containers & Conditional Toggle Verification):**
![Deployment Templates Verification](screenshots/task-4-deployment-templates.png)

---

## Task 5: Write the Services and HPA Templates

Converted `k8s/service.yml` into `bankapp/templates/services.yaml` (MySQL `3306`, conditional Ollama `11434`, and BankApp `8080` with `sessionAffinity: ClientIP` and `timeoutSeconds: 3600` for sticky banking sessions) and `k8s/hpa.yml` into `bankapp/templates/hpa.yaml` (`autoscaling/v2`, `2-4` replicas, `70%` CPU utilization, fast 30s scaleUp / cautious 300s scaleDown windows).

* **CLI Insight (`-s` / `--show-only`):** Verified that passing `-s templates/hpa.yaml` when `bankapp.autoscaling.enabled=false` returns `could not find template templates/hpa.yaml in chart`, confirming Helm drops empty-rendered conditional templates from the manifest map before applying `--show-only`.

**Task 5 Proof (Services & HPA Rendered + Disabled Toggle Verification):**
![Services and HPA Templates Verification](screenshots/task-5-services-hpa-templates.png)

---

## Task 6: Validate, Troubleshoot, and Deploy Live on Kind

### 1. Validation (`helm lint` & `helm template` with Overrides)
```bash
$ helm lint bankapp/
==> Linting bankapp/
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
```

#### How `ollama.enabled=false` Removes All Related Resources
Running `helm template` with `--set ollama.enabled=false` cleanly removes **4 separate components** across 4 template files with a single boolean:
1. **`PersistentVolumeClaim` (`my-bankapp-ollama-pvc`)** removed from `storage.yaml`
2. **`Deployment` (`my-bankapp-ollama`)** removed from `ollama-deployment.yaml`
3. **`Service` (`my-bankapp-ollama`)** removed from `services.yaml`
4. **`initContainer` (`wait-for-ollama`)** removed from `bankapp-deployment.yaml` so BankApp starts immediately after MySQL is ready without hanging on `Init:1/2`

```bash
$ helm template my-bankapp bankapp/ -n bankapp \
  --set bankapp.image.tag=abc1234 \
  --set bankapp.replicaCount=2 \
  --set ollama.enabled=false \
  | grep -E "^(kind:|  name:|          image:|        - name: wait-for-)"
kind: Secret
  name: my-bankapp-secret
kind: ConfigMap
  name: my-bankapp-config
kind: StorageClass
  name: gp3
kind: PersistentVolumeClaim
  name: my-bankapp-mysql-pvc
kind: Service
  name: my-bankapp-mysql
kind: Service
  name: my-bankapp-service
kind: Deployment
  name: my-bankapp
        - name: wait-for-mysql
          image: busybox:1.36
          image: "trainwithshubham/ai-bankapp-eks:abc1234"
kind: Deployment
  name: my-bankapp-mysql
          image: "mysql:8.0"
kind: HorizontalPodAutoscaler
  name: my-bankapp-hpa
```

### 2. Real-World Troubleshooting: Fixing `ImagePullBackOff` on Apple Silicon (`arm64`)
* **Symptom:** After running `helm install my-bankapp bankapp/ -n bankapp --create-namespace --set storageClass.create=false --set mysql.persistence.storageClass=standard --set ollama.persistence.storageClass=standard`, `my-bankapp-mysql` (`1/1 Running`) and `my-bankapp-ollama` (`1/1 Running` with `tinyllama` pulled) came up healthy, and both Init Containers passed — but the two `my-bankapp` pods failed with **`ImagePullBackOff`**.
* **Diagnosis:**
  * Inspected `status.containerStatuses[0].state.waiting.message`: `failed to pull and unpack image "docker.io/trainwithshubham/ai-bankapp-eks:latest": no match for platform in manifest: not found`.
  * Ran `docker manifest inspect trainwithshubham/ai-bankapp-eks:1c7cb0e` and `uname -m`: Docker Hub only had a `linux/amd64` image manifest, whereas the local Kind cluster (`tws-cluster`) runs on Apple Silicon (`arm64`).
* **Resolution (Native Build + `kind load` + `helm upgrade`):**
  1. Built a native `arm64` image directly from the repository `Dockerfile`:
     ```bash
     docker build -t trainwithshubham/ai-bankapp-eks:local-arm64 ..
     ```
  2. Loaded the image directly into the Kind cluster nodes:
     ```bash
     kind load docker-image trainwithshubham/ai-bankapp-eks:local-arm64 --name tws-cluster
     ```
  3. Upgraded the Helm release (Revision 1 -> Revision 2) with `pullPolicy=IfNotPresent` so `kubelet` used the locally loaded `containerd` image instead of querying Docker Hub:
     ```bash
     helm upgrade my-bankapp bankapp/ \
       -n bankapp \
       --set storageClass.create=false \
       --set mysql.persistence.storageClass=standard \
       --set ollama.persistence.storageClass=standard \
       --set bankapp.image.tag=local-arm64 \
       --set bankapp.image.pullPolicy=IfNotPresent
     ```

### 3. Live Deployment Verification & Cleanup Output
```bash
$ helm list -n bankapp && kubectl get pods,svc,hpa,pvc -n bankapp
NAME            NAMESPACE       REVISION        UPDATED                                 STATUS          CHART           APP VERSION
my-bankapp      bankapp         2               2026-12-16 12:39:27.66466 +0530 IST     deployed        bankapp-0.1.0   1.0.0

NAME                                     READY   STATUS    RESTARTS   AGE
pod/my-bankapp-5594bc87c7-8m2vp          1/1     Running   0          9m6s
pod/my-bankapp-5594bc87c7-fqhs7          1/1     Running   0          8m30s
pod/my-bankapp-mysql-6788576b64-zpfnw    1/1     Running   0          11h
pod/my-bankapp-ollama-55bb44df54-hpp4h   1/1     Running   0          11h

NAME                         TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)     AGE
service/my-bankapp-mysql     ClusterIP   10.96.94.221    <none>        3306/TCP    11h
service/my-bankapp-ollama    ClusterIP   10.96.11.19     <none>        11434/TCP   11h
service/my-bankapp-service   ClusterIP   10.96.195.226   <none>        8080/TCP    11h

NAME                                                 REFERENCE               TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/my-bankapp-hpa   Deployment/my-bankapp   cpu: <unknown>/70%   2         4         2          11h

NAME                                          STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   AGE
persistentvolumeclaim/my-bankapp-mysql-pvc    Bound    pvc-1bf1f863-afb2-4f76-af5b-cd8c1400fd80   5Gi        RWO            standard       11h
persistentvolumeclaim/my-bankapp-ollama-pvc   Bound    pvc-2eefe788-5e0d-467c-8065-4057d52fa99a   10Gi       RWO            standard       11h
```

Accessed the live application via `kubectl port-forward svc/my-bankapp-service -n bankapp 8080:8080` at `http://localhost:8080`, then cleaned up cleanly with `helm uninstall my-bankapp -n bankapp`.

**Task 6 Proof 1 (`helm lint`, `helm list`, and All Running Pods, Services, HPA, PVCs, ConfigMap & Secrets):**
![Helm Lint and Live Kind Cluster Deployment](screenshots/task-6-helm-lint-deploy.png)

**Task 6 Proof 2 (AI-BankApp Running Live on `http://localhost:8080` via Custom Helm Chart):**
![AI-BankApp Running via Helm on Kind](screenshots/task-6-bankapp-running-ui.png)

---

## Go Template Syntax Cheat Sheet (Helm)

| Syntax / Function | Purpose | Example from `bankapp` Chart |
| :--- | :--- | :--- |
| `{{ .Values.<path> }}` | Reads configuration from `values.yaml` (or `-f`/`--set` overrides) | `{{ .Values.ollama.model }}` |
| `{{ .Release.<field> }}` | Built-in release metadata (`Name`, `Namespace`, `Revision`) | `namespace: {{ .Release.Namespace }}` |
| `{{- if ... }} ... {{- end }}` | Conditional rendering; leading `-` trims preceding whitespace | `{{- if .Values.ollama.enabled }}` |
| `{{- range ... }} ... {{- end }}` | Loops over lists or maps in `values.yaml` | `{{- range .Values.imagePullSecrets }}` |
| `{{- with ... }} ... {{- end }}` | Scopes dot (`.`) to a subsection; skips block if empty/nil | `{{- with .Values.bankapp.resources }}` |
| `include "<name>" .` | Calls a `_helpers.tpl` named template and returns a pipeable string | `{{ include "bankapp.fullname" . }}-mysql` |
| `toYaml` | Serializes a Go map/slice from `values.yaml` into valid YAML | `{{- toYaml . \| nindent 12 }}` |
| `nindent N` | Prepends a newline and indents every line by `N` spaces | `{{- include "bankapp.labels" . \| nindent 4 }}` |
| `b64enc` | Base64-encodes strings automatically for Kubernetes Secrets | `{{ .Values.secrets.mysqlPassword \| b64enc \| quote }}` |
| `default <fallback> <val>` | Uses `<fallback>` when `<val>` is empty or unset | `{{ default (printf "http://%s-ollama:11434" ...) .Values.config.ollamaUrl \| quote }}` |