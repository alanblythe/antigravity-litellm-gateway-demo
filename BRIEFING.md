# Antigravity Enterprise Gateway: LiteLLM Cloud Run Architecture & Deployment Briefing

> [!IMPORTANT]
> **Technical Reference & Architectural Briefing**  
> **Source Document:** *Antigravity Enterprise Gateway - Deployment Guide* (Authored by Sebastian Krupa, Cloud Developer Experience / Antigravity Engineering)  
> **Engineering Reference:** Antigravity Proxy Support Architecture  
> **Accurate as of:** 10/16/2026

---

## 1. Executive Summary & Problem Statement

### The Problem: Enterprise Network Egress & Interactive OAuth Roadblocks
Large enterprises operating in regulated industries (financial services, healthcare, telecommunications, and defense) enforce strict perimeter security controls on developer workstations:
1. **Blocked Direct Public Egress:** Workstations cannot make direct outbound HTTPS connections to public endpoints like `*.googleapis.com`. All egress must transit deep-packet inspection (DPI) corporate proxies, custom certificate authorities (CAs), or stay within private VPC boundaries.
2. **Interactive 3-Legged Browser OAuth Incompatibility:** Autonomous AI developer tools—such as the **Antigravity CLI (`agy`)**, **Antigravity Desktop Hub**, and **Antigravity ACP Server**—normally trigger an interactive 3-legged browser OAuth flow (`accounts.google.com`) during startup. On locked-down VDI environments, remote developer VMs (Cloud Workstations, SSH dev boxes), and headless CI/CD runners, browser-based user-interactive login is either technically impossible or strictly forbidden by security policy.
3. **Absence of Centralized Token Governance & DLP:** Direct workstation-to-cloud connections bypass enterprise inspection, making it impossible to enforce team-level rate limits, token spend caps, model allowlists, audit logging, or Data Loss Prevention (DLP) filtering before prompts leave the corporate perimeter.

### The Solution: Antigravity Enterprise Gateway
**Antigravity Enterprise Gateway Support** decouples the developer workstation from direct Google authentication and egress. Workstation clients are configured via OS-level management policies (`admin_settings.json`) or environment variables (`AGY_LLM_GATEWAY_*`) to route all inference traffic through an enterprise-managed reverse proxy:
* **Interactive Login Suppression:** Workstations authenticate to the gateway using an internal API key or mTLS; browser OAuth is fully suppressed.
* **OpenAI Wire Protocol Translation:** The gateway accepts standard OpenAI chat completion payloads (`/v1/chat/completions`) from Antigravity and translates them into upstream **Google Cloud Vertex AI** API requests (`:streamGenerateContent?alt=sse`).
* **Workload Identity Authentication:** The gateway authenticates upstream to Vertex AI using a Google Cloud Service Account with `roles/aiplatform.user`. No service account keys ever reside on developer laptops.
* **Contract Attribution Preservation:** The gateway preserves critical client attribution headers (`User-Agent: Antigravity/<version> (aidev_client; auth_method=gateway)`), ensuring consumption draws against governed enterprise commitments.

---

## 2. Production Architecture: Cloud Run + LiteLLM + Vertex AI

In production enterprise deployments, the gateway runs as a fully managed, auto-scaling serverless service on **Google Cloud Run** running the open-source **LiteLLM Proxy** container (`ghcr.io/berriai/litellm`), integrated with **Google Cloud Secret Manager** and **Cloud SQL PostgreSQL**.

```
┌────────────────────────────────────────────────────────────────────────┐
│                        Enterprise Workstation                          │
│                                                                        │
│   ┌──────────────────────┐         ┌───────────────────────────────┐   │
│   │ Antigravity CLI/Hub  │         │  admin_settings.json / Env    │   │
│   │                      │◄────────│  - gateway.enabled: true      │   │
│   │  Wire: "openai"      │         │  - url: https://gateway...    │   │
│   │  Auth: Bearer Key    │         │  - apiKey: sk-enterprise-...  │   │
│   └──────────┬───────────┘         └───────────────────────────────┘   │
└──────────────┼─────────────────────────────────────────────────────────┘
               │ HTTPS POST /v1/chat/completions (SSE Stream)
               │ Header: User-Agent: Antigravity/1.2.13 (aidev_client; auth_method=gateway)
               │ Header: Authorization: Bearer sk-enterprise-...
               ▼
┌────────────────────────────────────────────────────────────────────────┐
│               Enterprise VPC / Cloud Run Gateway Tier                  │
│                                                                        │
│   ┌────────────────────────────────────────────────────────────────┐   │
│   │ Google Cloud Run: litellm-gateway                              │   │
│   │ Container: ghcr.io/berriai/litellm-database:v1.108.9           │   │
│   │                                                                │   │
│   │ ┌─────────────────────────┐     ┌────────────────────────────┐ │   │
│   │ │ Secret Manager Mount    │     │ Cloud SQL (PostgreSQL 16)  │ │   │
│   │ │ - litellm_config.yaml   │     │ - Spend tracking & audits  │ │   │
│   │ │ - master_key            │     │ - Virtual API keys & limits│ │   │
│   │ └─────────────────────────┘     └────────────────────────────┘ │   │
│   │                                                                │   │
│   │ Identity: gateway-sa@<project>.iam.gserviceaccount.com         │   │
│   │ Roles: roles/aiplatform.user                                   │   │
│   └──────────────────────────────┬─────────────────────────────────┘   │
└──────────────────────────────────┼─────────────────────────────────────┘
                                   │ Google Cloud IAM / OAuth2 ADC
                                   │ HTTPS POST :streamGenerateContent?alt=sse
                                   │ Header: callerSuppliedUserAgent: Antigravity/...
                                   ▼
┌────────────────────────────────────────────────────────────────────────┐
│                      Google Cloud Vertex AI                            │
│                                                                        │
│   ┌────────────────────────┐  ┌────────────────────────────────────┐   │
│   │ gemini-3.8-flash       │  │ gemini-3.1-pro-preview             │   │
│   │ (Primary Agent Model)  │  │ (High-Reasoning & Verification)    │   │
│   └────────────────────────┘  └────────────────────────────────────┘   │
└────────────────────────────────────────────────────────────────────────┘
```

### Component Breakdown

1. **LiteLLM Gateway Engine (`ghcr.io/berriai/litellm`):**
   * Acts as the protocol bridge, receiving OpenAI-formatted requests (`POST /v1/chat/completions`) and converting them to Vertex AI Gemini API calls (`POST /v1/projects/{project}/locations/{location}/publishers/google/models/{model}:streamGenerateContent?alt=sse`).
   * Configured with `drop_params: true` in `litellm_settings` to ensure Antigravity parameters not supported by Vertex AI are safely stripped rather than causing validation rejections.
   * Flushes Server-Sent Events (`text/event-stream`) immediately to prevent client token streaming timeouts.

2. **Secret Manager Configuration Loading:**
   * Production gateway configuration (`litellm_config.yaml`) is stored in **Google Cloud Secret Manager** and mounted directly into the Cloud Run container at `/app/config.yaml`.
   * Prevents baking project IDs, region endpoints, or master credentials into container images.

3. **Cloud Run IAM Workload Identity:**
   * Cloud Run runs under a dedicated service account: `gateway-sa@<PROJECT_ID>.iam.gserviceaccount.com`.
   * The service account is granted `roles/aiplatform.user` on the Vertex AI host project.
   * The container runtime obtains short-lived Google Cloud OAuth2 access tokens via the local instance metadata server (`http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token`). Developer machines need zero GCP IAM permissions.

4. **Internal Telemetry Interception:**
   * Antigravity clients periodically emit client health and metrics payloads (`POST /v1internal:recordCodeAssistMetrics` and `POST /v1internal:recordInteraction`).
   * In Gateway Mode, the proxy must intercept these routes and return `200 OK` (`{}`), or asynchronously funnel them to an internal SIEM or BigQuery audit dataset.

---

## 3. Production Deployment Guide: Cloud Run & Secret Manager

### Step 1: Provision Google Cloud IAM & Service Account

```bash
export PROJECT_ID="your-enterprise-project-id"
export REGION="us-central1"
export GATEWAY_SA="gateway-sa@${PROJECT_ID}.iam.gserviceaccount.com"

# 1. Enable required Google Cloud APIs
gcloud services enable \
  run.googleapis.com \
  aiplatform.googleapis.com \
  secretmanager.googleapis.com \
  sqladmin.googleapis.com \
  --project="${PROJECT_ID}"

# 2. Create the Cloud Run service account
gcloud iam service-accounts create gateway-sa \
  --display-name="Antigravity Enterprise Gateway Service Account" \
  --project="${PROJECT_ID}"

# 3. Grant Vertex AI User role to the service account
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${GATEWAY_SA}" \
  --role="roles/aiplatform.user"
```

### Step 2: Store `litellm_config.yaml` in Secret Manager

Create the production `litellm_config.yaml`:

```yaml
model_list:
  # Primary Agent Model
  - model_name: gemini-3.8-flash
    litellm_params:
      model: vertex_ai/gemini-2.5-flash
      vertex_project: "your-enterprise-project-id"
      vertex_location: "us-central1"
      timeout: 120

  # High-Reasoning & Architecture Model
  - model_name: gemini-3.1-pro-preview
    litellm_params:
      model: vertex_ai/gemini-2.5-pro
      vertex_project: "your-enterprise-project-id"
      vertex_location: "us-central1"
      timeout: 180

  # Fast Utility & Subagent Model
  - model_name: gemini-3.1-flash-lite
    litellm_params:
      model: vertex_ai/gemini-2.5-flash
      vertex_project: "your-enterprise-project-id"
      vertex_location: "us-central1"
      timeout: 60

litellm_settings:
  drop_params: true
  set_verbose: false

general_settings:
  master_key: "os.environ/LITELLM_MASTER_KEY"
```

Create and populate the Secret Manager secret:

```bash
# Create the secret in Secret Manager
gcloud secrets create litellm-config \
  --data-file=litellm_config.yaml \
  --project="${PROJECT_ID}"

# Grant Secret Accessor permissions to the gateway service account
gcloud secrets add-iam-policy-binding litellm-config \
  --member="serviceAccount:${GATEWAY_SA}" \
  --role="roles/secretmanager.secretAccessor" \
  --project="${PROJECT_ID}"
```

### Step 3: Deploy LiteLLM Proxy to Cloud Run

```bash
gcloud run deploy antigravity-gateway \
  --image="ghcr.io/berriai/litellm:v1.108.9" \
  --project="${PROJECT_ID}" \
  --region="${REGION}" \
  --platform="managed" \
  --service-account="${GATEWAY_SA}" \
  --set-env-vars="LITELLM_MASTER_KEY=sk-enterprise-prod-key-xyz123" \
  --set-secrets="/app/config.yaml=litellm-config:latest" \
  --args="--config","/app/config.yaml","--port","8080" \
  --port=8080 \
  --cpu=2 \
  --memory=2Gi \
  --min-instances=1 \
  --max-instances=10 \
  --concurrency=80 \
  --timeout=300s \
  --no-allow-unauthenticated
```

> [!NOTE]
> If developer workstations access Cloud Run through an internal enterprise ingress (such as an Internal Application Load Balancer with Private Google Access), configure `--ingress=internal-and-cloud-load-balancing`.

---

## 4. Client Configuration & System Governance

Antigravity supports two configuration mechanisms: MDM-deployed **Admin Settings** (`admin_settings.json`) and runtime **Environment Variables**.

### Mechanism A: System-Wide `admin_settings.json` (Recommended for Enterprise MDM)

Enterprise IT manages workstation settings by deploying `admin_settings.json` to the standard OS path via fleet management software (Jamf, Microsoft Intune, SaltStack, Puppet, Ansible).

#### OS Path Locations
* **Linux:** `/etc/antigravity/admin_settings.json`
* **macOS:** `/Library/Application Support/Antigravity/admin_settings.json`
* **Windows:** `%ProgramData%\Antigravity\admin_settings.json` (defaults to `C:\ProgramData\Antigravity\admin_settings.json`)

#### Production Schema Specification

```json
{
  "gateway": {
    "enabled": true,
    "url": "https://antigravity-gateway-xyz-uc.a.run.app",
    "apiKey": "sk-enterprise-prod-key-xyz123",
    "wireProtocol": "openai",
    "customHeaders": {
      "X-Cost-Center": "Software-Architecture-Engineering",
      "X-Enterprise-Tenant": "US-Commercial"
    },
    "routeWebFetch": false
  },
  "models": {
    "defaultModelId": "gemini-3.8-flash",
    "list": [
      {
        "modelId": "gemini-3.8-flash",
        "displayName": "Gemini 3.8 Flash (Enterprise Default)",
        "description": "Standard agent task model with high throughput and tool calling",
        "provider": "google",
        "maxTokens": 1048576,
        "maxOutputTokens": 8192,
        "supportsThinking": true,
        "thinkingBudget": 4096
      },
      {
        "modelId": "gemini-3.1-pro-preview",
        "displayName": "Gemini 3.1 Pro (Reasoning)",
        "description": "Deep reasoning model for architecture reviews and complex refactoring",
        "provider": "google",
        "maxTokens": 1048576,
        "maxOutputTokens": 8192,
        "supportsThinking": true,
        "thinkingBudget": 8192
      },
      {
        "modelId": "gemini-3.1-flash-lite",
        "displayName": "Gemini 3.1 Flash-Lite (Utility)",
        "description": "Ultra-fast utility model for commit drafting and summarization",
        "provider": "google",
        "maxTokens": 1048576,
        "maxOutputTokens": 4096
      }
    ],
    "tiers": {
      "flash": ["gemini-3.8-flash"],
      "pro": ["gemini-3.1-pro-preview"],
      "flashLite": ["gemini-3.1-flash-lite"]
    }
  },
  "caCertPath": "/etc/ssl/certs/enterprise-root-ca.pem"
}
```

#### Field Schema Semantics
* `gateway.enabled` (`boolean`, required): When `true`, switches Antigravity from standard OAuth to `AuthModeGateway`. Suppresses interactive Google browser login.
* `gateway.url` (`string`, required): Fully qualified base URL of the gateway (must include `http://` or `https://`).
* `gateway.wireProtocol` (`string`, required): Transport serialization protocol. Must be `"openai"` (for LiteLLM / Portkey) or `"genai"` (for direct Vertex AI reverse proxies).
* `gateway.apiKey` (`string`, optional): Bearer token passed in the `Authorization: Bearer <key>` header on all requests.
* `gateway.customHeaders` (`object`, optional): Key-value pairs injected into every outbound HTTP request (used for tenant routing and cost center tracking).
* `models.list` (`array`, optional): Static model catalog available in the Antigravity selector. Exposes `modelId`, `displayName`, `description`, `maxTokens`, `maxOutputTokens`, and thinking controls.
* `models.tiers` (`object`, optional): Maps functional agent execution tiers (`flash`, `pro`, `flashLite`) to specific model IDs.
* `caCertPath` (`string`, optional): Path to a PEM-encoded custom corporate root CA bundle for decrypting corporate TLS proxies.

---

### Mechanism B: Dynamic Environment Variable Overrides

For developer sandboxes, containerized runners, and ad-hoc testing, all gateway settings can be configured via environment variables:

| Environment Variable | Equivalent JSON Field | Description |
| :--- | :--- | :--- |
| `AGY_LLM_GATEWAY_URL` | `gateway.url` | Gateway endpoint URL. Setting this automatically activates Gateway Mode. |
| `AGY_LLM_GATEWAY_WIRE_PROTOCOL` | `gateway.wireProtocol` | Wire protocol format (`openai` or `genai`). |
| `AGY_LLM_GATEWAY_API_KEY` | `gateway.apiKey` | Bearer authentication API key for gateway requests. |
| `AGY_LLM_GATEWAY_HEADERS` | `gateway.customHeaders` | Custom headers as JSON string (`'{"X-Team":"DevOps"}'`) or newline-delimited pairs. |
| `AGY_LLM_GATEWAY_MODELS` | `models.list` | Comma-separated list of allowed model IDs (e.g. `gemini-3.8-flash,gemini-3.1-pro-preview`). |
| `AGY_LLM_GATEWAY_TIER_FLASH` | `models.tiers.flash` | Overrides the model ID for the primary agent tier. |
| `AGY_LLM_GATEWAY_TIER_PRO` | `models.tiers.pro` | Overrides the model ID for the reasoning tier. |
| `AGY_LLM_GATEWAY_TIER_FLASH_LITE` | `models.tiers.flashLite` | Overrides the model ID for the fast utility tier. |
| `AGY_LLM_GATEWAY_CA_CERT` | `caCertPath` | Path to private corporate CA certificate bundle (fallback: `SSL_CERT_FILE`). |
| `AGY_LLM_GATEWAY_PROXY_URL` | N/A | Forward proxy URL (e.g., `http://proxy.corp:8080`) for egress tunneling. |

#### Precedence Hierarchy
1. **Developer Environment Variables (`AGY_LLM_GATEWAY_*`)**: Highest precedence for local overrides. (Exception: If `admin_settings.json` defines a model list via `models.list`, the admin's model catalog cannot be replaced by `AGY_LLM_GATEWAY_MODELS`).
2. **System Admin File (`admin_settings.json`)**: Enforces corporate policy across all users on the device.
3. **User Settings (`~/.antigravity/settings.json`)**: User-level configuration.
4. **Built-in Product Defaults**: Standard default endpoints and models.

---

### Preserving Client Attribution & Gemini Enterprise Licensing

To ensure that inference traffic flowing through the gateway is properly recognized and attributed to the enterprise's **Gemini Enterprise** licensing terms, the gateway **must preserve inbound client headers**:

1. **`User-Agent` Header Preservation:**
   * Antigravity clients emit a structured user-agent string:
     ```http
     User-Agent: Antigravity/1.2.13 (aidev_client; auth_method=gateway)
     ```
   * The proxy must forward this header intact to Vertex AI. Google Cloud Logging records this in `protoPayload.requestMetadata.callerSuppliedUserAgent`. Stripping this header can cause requests to fall back to generic unassigned API billing.
2. **`X-Goog-Api-Client` & `X-Goog-User-Project`:**
   * If provided by the client, these headers indicate client library versions and attribution targets; proxies must forward them unmodified.

---

## 5. Architectural Comparison: Centralized Cloud Run vs. Local Sandbox

| Dimension | Centralized Cloud Run Gateway | Local Developer Sandbox (Podman/Docker) |
| :--- | :--- | :--- |
| **Primary Use Case** | Production fleet-wide deployment for thousands of developers | Rapid local prototyping, configuration testing, offline dev |
| **Security Boundary** | VPC Perimeter / Cloud Run IAM Service Account | Host loopback (`127.0.0.1:4000`) |
| **GCP Credentials** | Workload Identity (`roles/aiplatform.user`); zero keys on client | Host Application Default Credentials (`~/.config/gcloud/...`) |
| **Egress Model** | Centralized egress through enterprise NAT / Cloud Interconnect | Direct egress from each developer laptop |
| **Corporate Proxy / DPI** | Handled centrally at Cloud Run / VPC egress layer | Each laptop must configure `caCertPath` or `SSL_CERT_FILE` |
| **Spend Governance** | Centralized PostgreSQL (Cloud SQL) with hard budget caps | Local ephemeral PostgreSQL container (`litellm-db`) |
| **Model Catalog Updates** | Updated once in Secret Manager; instantly active for all users | Each developer must pull/update local `litellm_config.yaml` |
| **Client Requirements** | Zero container runtimes; `admin_settings.json` deployed via MDM | Podman / Docker Compose installed on developer workstation |
| **Setup Overhead** | Initial Terraform / Cloud Run infrastructure setup | 1 command: `podman compose up -d` |

---

## 6. Observability, Spend Governance & Quota Management

### Observability in Google Cloud Logging
Enterprise administrators can verify attribution, monitor error rates, and track model distribution directly in Google Cloud Logs Explorer:

```sql
resource.type="aiplatform.googleapis.com/Endpoint" OR
protoPayload.serviceName="aiplatform.googleapis.com"
```

To isolate Antigravity Gateway traffic:
```sql
protoPayload.requestMetadata.callerSuppliedUserAgent=~"Antigravity.*auth_method=gateway"
```

To extract token consumption and latency metrics:
```sql
resource.type="cloud_run_revision"
resource.labels.service_name="antigravity-gateway"
jsonPayload.model=~"gemini.*"
```

### LiteLLM Virtual Keys & Spend Tracking
When paired with PostgreSQL, LiteLLM provides a full enterprise governance control plane:
* **Virtual API Keys:** Issue unique virtual keys per department (e.g., `sk-eng-frontend`, `sk-data-science`) mapped to specific budgets.
* **Hard Spend Limits:** Automatically return `429 Too Many Requests` when a team reaches its monthly dollar or token limit.
* **TPM / RPM Rate Limiting:** Enforce requests-per-minute limits to prevent a runaway agent loop from starving organization-wide quotas.
* **Web UI Dashboard:** Access the administrative UI at `/ui/` to review real-time spend analytics, audit prompt latency, and manage team keys.

### Resilience & Regional Fallbacks
Enterprise deployments can mitigate regional capacity constraints by configuring multi-region fallbacks in `litellm_config.yaml`:

```yaml
model_list:
  - model_name: gemini-3.8-flash
    litellm_params:
      model: vertex_ai/gemini-2.5-flash
      vertex_project: "your-enterprise-project-id"
      vertex_location: "us-central1"
  - model_name: gemini-3.8-flash
    litellm_params:
      model: vertex_ai/gemini-2.5-flash
      vertex_project: "your-enterprise-project-id"
      vertex_location: "us-east4"

router_settings:
  routing_strategy: "latency-based-routing"
  num_retries: 3
  timeout: 60
```

---

## 7. Verification & Troubleshooting Runbook

### Step-by-Step Verification

#### 1. Direct Gateway Ingress Smoke Test (`curl`)
Test that the gateway endpoint is alive and properly forwarding to Vertex AI:

```bash
# Standard completion test
curl -s -X POST "https://<GATEWAY_URL>/v1/chat/completions" \
  -H "Authorization: Bearer <GATEWAY_API_KEY>" \
  -H "Content-Type: application/json" \
  -H "User-Agent: Antigravity/1.2.13 (aidev_client; auth_method=gateway)" \
  -d '{
    "model": "gemini-3.8-flash",
    "messages": [{"role": "user", "content": "Reply with PONG"}]
  }'

# SSE Streaming test
curl -N -X POST "https://<GATEWAY_URL>/v1/chat/completions" \
  -H "Authorization: Bearer <GATEWAY_API_KEY>" \
  -H "Content-Type: application/json" \
  -H "User-Agent: Antigravity/1.2.13 (aidev_client; auth_method=gateway)" \
  -d '{
    "model": "gemini-3.8-flash",
    "stream": true,
    "messages": [{"role": "user", "content": "Count from 1 to 5"}]
  }'
```

#### 2. Antigravity CLI Verification
Execute an end-to-end prompt using the CLI:

```bash
export AGY_LLM_GATEWAY_URL="https://<GATEWAY_URL>"
export AGY_LLM_GATEWAY_API_KEY="<GATEWAY_API_KEY>"
export AGY_LLM_GATEWAY_WIRE_PROTOCOL="openai"

# Verify CLI executes without OAuth prompt
agy prompt "Explain binary search in Go"
```

---

### Troubleshooting Matrix

| Symptom / Error | Root Cause | Deterministic Resolution |
| :--- | :--- | :--- |
| **`x509: certificate signed by unknown authority`** | The workstation or proxy is intercepted by a corporate TLS inspection proxy without the root CA trusted. | Set `caCertPath` in `admin_settings.json` or export `AGY_LLM_GATEWAY_CA_CERT=/path/to/enterprise-root-ca.pem`. |
| **`401 Unauthorized` / `403 Forbidden` at Gateway** | The client's Bearer token does not match LiteLLM's `LITELLM_MASTER_KEY` or virtual key database. | Verify `AGY_LLM_GATEWAY_API_KEY` matches the master key or generate a valid virtual key in the LiteLLM UI. |
| **`403 Forbidden: Caller does not have required permission` from Vertex AI** | The Cloud Run Service Account lacks Vertex AI IAM permissions on the destination GCP project. | Run: `gcloud projects add-iam-policy-binding $PROJECT_ID --member="serviceAccount:$GATEWAY_SA" --role="roles/aiplatform.user"`. |
| **Streaming responses hang or time out** | Cloud Run or corporate reverse proxy is buffering SSE event stream chunks. | Ensure the proxy sets `Cache-Control: no-cache`, `X-Accel-Buffering: no`, and flushes `text/event-stream` chunks immediately. |
| **Client still opens browser for Google OAuth** | Gateway Mode is not detected at client startup. | Confirm `admin_settings.json` is located in the exact OS directory with `"gateway": {"enabled": true}`, or verify `AGY_LLM_GATEWAY_URL` is exported in the active shell. |
| **Models not appearing in Antigravity selector** | Client model discovery is static in Gateway Mode. | Populate `models.list` in `admin_settings.json` or export comma-separated models via `AGY_LLM_GATEWAY_MODELS`. |
| **Attribution missing from Gemini Enterprise bill** | Gateway is stripping client `User-Agent`. | Ensure LiteLLM / reverse proxy does not overwrite `User-Agent: Antigravity/... (auth_method=gateway)`. |

---

## 8. Summary & Next Steps

The Antigravity Enterprise Gateway architecture bridges the gap between sovereign enterprise security requirements and autonomous AI developer workflows:
* **Zero Workstation Credentials:** Cloud Run IAM Service Accounts isolate GCP credentials entirely from developer laptops.
* **Frictionless Developer Experience:** Eliminates disruptive 3-legged browser logins and headless terminal roadblocks.
* **Full Financial & Security Governance:** Enables fine-grained spend limits, audit trails, and multi-region resilience while preserving contract attribution.

To test this architecture locally on a developer workstation before Cloud Run deployment, refer to the local sandbox implementation in [`README.md`](README.md).
