# Antigravity + LiteLLM Enterprise Gateway Sandbox

> [!IMPORTANT]
> Accurate as of 12/18/2026.
>
> **Disclaimer:** I work for Google, but this is a personal open-source repository licensed under [Apache-2.0](LICENSE). This is not an officially supported Google product, and it is provided as-is without warranty.

> [!NOTE]
> For the comprehensive enterprise production architecture (Google Cloud Run + Secret Manager + Workload Identity IAM), see [**BRIEFING.md**](BRIEFING.md).

---

## 📋 Overview

**What this is**
- a self-contained local developer sandbox demonstrating **Google Antigravity (`agy`)** routing all LLM inference through a local **LiteLLM Enterprise Gateway Proxy** on `127.0.0.1:4000`
- a companion briefing document ([`BRIEFING.md`](BRIEFING.md)) synthesizing fleet-scale Google Cloud Run production deployment, Secret Manager configuration mounting, and enterprise governance
- a containerized LiteLLM proxy (`ghcr.io/berriai/litellm-database:v1.108.9`) translating OpenAI chat completion requests (`/v1/chat/completions`) upstream to **Google Cloud Vertex AI**
- an embedded PostgreSQL backend (`cgr.dev/chainguard/postgres:latest`) backing the LiteLLM Admin UI dashboard for spend tracking, virtual API key generation, and rate limiting

**Why this exists**
- enterprise developer workstations in regulated environments face strict network egress controls and deep-packet inspection (DPI) proxies that block direct access to `*.googleapis.com`
- autonomous AI developer agents cannot execute interactive 3-legged browser OAuth flows (`accounts.google.com`) in headless, VDI, or remote dev environments
- security and platform engineering teams require centralized inspection, token budgeting, and attribution preservation before prompts leave the corporate perimeter

**What this is not**
- **Not an official Google product or production gateway**: This sandbox runs locally on loopback for rapid developer prototyping and qualification. For production multi-tenant fleet deployments, use the serverless Cloud Run architecture documented in [`BRIEFING.md`](BRIEFING.md).
- **Not a dynamic model discovery catalog**: On Day 0, Antigravity Gateway Mode model discovery is statically declared via `admin_settings.json` or `AGY_LLM_GATEWAY_MODELS`.

**How it works**
- developer sets `AGY_LLM_GATEWAY_URL` and `AGY_LLM_GATEWAY_API_KEY` (or installs `admin_settings.json`), which automatically suppresses interactive browser OAuth and switches Antigravity to `AuthModeGateway`
- Antigravity sends inference requests to LiteLLM over the OpenAI wire protocol, injecting enterprise attribution headers (`User-Agent: Antigravity/<version> (aidev_client; auth_method=gateway)`)
- LiteLLM terminates the request, translates it to Vertex AI SSE streaming (`:streamGenerateContent?alt=sse`), and authenticates upstream via Google Cloud Application Default Credentials (ADC) or Workload Identity
- LiteLLM tracks token consumption, logs spend to PostgreSQL, and flushes unbuffered SSE chunks back to the client

---

## 🏛️ Architectural Comparison: Cloud Run vs. Local Sandbox

| Dimension | Centralized Cloud Run Gateway ([`BRIEFING.md`](BRIEFING.md)) | Local Developer Sandbox (`docker-compose.yaml`) |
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

## 🌟 Key Capabilities

* **Zero Interactive Browser OAuth:** Suppresses 3-legged Google login on developer workstations; authentication terminates at the proxy via an enterprise API key (`AGY_LLM_GATEWAY_API_KEY`).
* **OpenAI Wire Protocol Translation:** Bridges Antigravity client requests (`/v1/chat/completions`) upstream to **Google Cloud Vertex AI** using Application Default Credentials (ADC).
* **Multi-Model Support:** Configured for `gemini-3.8-flash` (Primary Agent), `gemini-3.1-pro-preview` (Reasoning), `gemini-3.1-flash-lite` (Fast Utility), and `gpt-oss-120b-maas` (open-weight Model Garden MaaS via `global` endpoint; requires enabling the model in Vertex AI Model Garden in your `VERTEX_PROJECT`).
* **Live Attribution:** Preserves client attribution headers (`User-Agent: Antigravity/...`) to draw against governed Gemini Enterprise contracts.
* **Integrated Admin Dashboard:** Bundles a PostgreSQL-backed LiteLLM Web UI at `http://localhost:4000/ui/` for key generation, spend tracking, and model exploration.

---

## 🚀 Quickstart

### Prerequisites
* Podman (or Docker) with Compose support installed and running.
* Google Cloud CLI (`gcloud`) authenticated with Application Default Credentials:
  ```bash
  gcloud auth application-default login
  ```
  > [!IMPORTANT]
  > Run `gcloud auth application-default login` before launching Podman Compose. If the container runtime starts with a missing host ADC credential file, it auto-creates an empty directory owned by root at that path, breaking future `gcloud` logins until manually removed.

### 1. Configure and Launch the LiteLLM Gateway
```bash
cd local

# Optional: copy .env.example to .env
cp .env.example .env

# Export your active GCP project (or specify explicitly in .env)
export VERTEX_PROJECT="$(gcloud config get-value project)"
export VERTEX_LOCATION="us-central1"

# Spin up the proxy container
podman compose up -d
```

### 2. Verify Gateway Ingress
Run the automated preflight and smoke verification helper:
```bash
./verify_setup.sh
```
`verify_setup.sh` validates host ADC credentials, container health, automatically provisions the developer virtual key (`sk-antigravity-dev-key`, alias `antigravity-dev-key`) in PostgreSQL via `./setup_dev_key.sh`, and fires smoke tests across all configured Gemini models.

Or test an individual model (standard or streaming):
```bash
./test_gateway.sh gemini-3.8-flash
./test_gateway.sh --stream gemini-3.8-flash
./test_gateway.sh gpt-oss-120b-maas  # requires Model Garden MaaS model enabled in VERTEX_PROJECT
```

### 3. Connect Antigravity CLI
Source the environment variables in your current shell:
```bash
source env_overrides.sh

# Run Antigravity - notice it executes immediately without Google OAuth prompts
agy prompt "Explain binary search in Go"
```

### 4. Monitor Proxy Logs
Inspect the live stream of requests, tokens, and latency in real time:
```bash
podman compose logs -f litellm
```

### 5. Access the LiteLLM Admin UI
Navigate to the web dashboard in your browser:
* **URL:** `http://localhost:4000/ui/`
* **Default Credentials:** Username: `admin` | Password: your configured `LITELLM_MASTER_KEY` (`sk-enterprise-demo-key`).
* **Spend & Key Dashboard:** The primary **API Keys** view (`/ui/api-keys`) displays `antigravity-dev-key` with live request counts, token consumption, and dollar spend recorded directly from `verify_setup.sh` and your Antigravity client sessions. Complete per-request audits are available under **Spend Logs**.

---

## ⚙️ Client Configuration & Governance

Antigravity clients discover gateway configuration through two mechanisms. **For local sandbox testing, use `env_overrides.sh`** so your host's system-wide Antigravity settings remain untouched.

### 1. Shell Environment Overrides (Standard for Local Testing)
Source [env_overrides.sh](env_overrides.sh) in your terminal to scope `AGY_LLM_GATEWAY_*` variables strictly to that shell session:
```bash
source env_overrides.sh
```

| Variable | Description |
| :--- | :--- |
| `AGY_LLM_GATEWAY_URL` | Base URL of the gateway (`http://localhost:4000` or Cloud Run URL). Activates Gateway Mode. |
| `AGY_LLM_GATEWAY_WIRE_PROTOCOL` | Wire protocol format (`openai` or `genai`). |
| `AGY_LLM_GATEWAY_API_KEY` | Bearer authentication API key. |
| `AGY_LLM_GATEWAY_HEADERS` | Custom headers as JSON string (`'{"X-Cost-Center":"Core"}'`). |
| `AGY_LLM_GATEWAY_MODELS` | Comma-separated list of model IDs available in the client selector. |
| `AGY_LLM_GATEWAY_CA_CERT` | Path to private corporate CA certificate bundle (fallback: `SSL_CERT_FILE`). |

### 2. System-Wide `admin_settings.json` (Optional / MDM Fleet Rollout)
For persistent machine-wide enforcement via MDM (Jamf, Intune, Ansible), copy `local/admin_settings.json.template` to the standard OS path:
* **Linux:** `/etc/antigravity/admin_settings.json`
* **macOS:** `/Library/Application Support/Antigravity/admin_settings.json`
* **Windows:** `%ProgramData%\Antigravity\admin_settings.json`

```json
{
  "gateway": {
    "enabled": true,
    "url": "http://localhost:4000",
    "apiKey": "sk-antigravity-dev-key",
    "wireProtocol": "openai",
    "routeWebFetch": true,
    "customHeaders": {
      "X-Cost-Center": "Software-Architecture-Engineering"
    }
  },
  "models": {
    "defaultModelId": "gemini-4-neon",
    "list": [
      { "modelId": "gemini-4-neon", "displayName": "Gemini 4 Neon (LiteLLM Gateway)", "provider": "google", "supportsThinking": true },
      { "modelId": "gemini-4-carbon", "displayName": "Gemini 4 Carbon (LiteLLM Gateway)", "provider": "google", "supportsThinking": true },
      { "modelId": "gemini-4-hydrogen", "displayName": "Gemini 4 Hydrogen (LiteLLM Gateway)", "provider": "google" },
      { "modelId": "gpt-oss-120b-maas", "maxTokens": 131072 }
    ]
  },
  "agentControls": {
    "permissionPreset": "default",
    "remotePermissionPreset": "auto"
  },
  "browserControls": {
    "browserEnabled": false
  },
  "featureControls": {
    "remoteControlEnabled": false,
    "remoteAgentsEnabled": false
  }
}
```

---

## 🏗️ Terraform Deployment Modes (`standard_gateway` vs. `ssh_enclave`)

For cloud-hosted GCE deployments, the [`terraform/`](terraform/) stack provisions a shielded Ubuntu 24.04 VM with a least-privilege Vertex AI service account (`roles/aiplatform.user`, zero static keys), runs LiteLLM via Podman + `systemd`, and generates ready-to-run workstation MDM install and restore scripts.

Switch modes with a single variable (`deployment_mode`):

| Mode | LiteLLM Bind | Workstation `admin_settings.json` | Remote VM `/etc/antigravity/admin_settings.json` | Use Case |
| :--- | :--- | :--- | :--- | :--- |
| **Local Sandbox** (`local/`) | `127.0.0.1:4000` on laptop | Optional local override | N/A | 2-minute local prototyping and Admin UI testing |
| **`standard_gateway`** (`terraform/`) | `0.0.0.0:4000` on GCE VM (VPC-scoped firewall) | Routes directly to VM `http://<vm_ip>:4000` with governance locks | Not installed | Regulated laptops routing inference to a shared VPC LiteLLM VM |
| **`ssh_enclave`** (`terraform/`, default) | `127.0.0.1:4000` on private-IP GCE VM (IAP SSH only) | Blocks local inference (`http://127.0.0.1:1` + `disableConsumerLogin: true`) while keeping Remote-SSH usable | Installed automatically with loopback LiteLLM + full MDM governance locks | InfoSec-hardened SSH-only workflow where code and inference never execute on the local laptop |

### Key Terraform Variables (`terraform/variables.tf`)

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `deployment_mode` | `"ssh_enclave"` | `"ssh_enclave"` or `"standard_gateway"` |
| `permission_preset` | `"default"` | MDM `agentControls.permissionPreset` ceiling (`"request_review"`, `"default"`, `"auto"`, `"turbo"`) |
| `disable_browser` | `true` | Sets `browserControls.browserEnabled = false` |
| `disable_remote_control` | `true` | Sets `featureControls.remoteControlEnabled = false` |
| `disable_remote_agents` | `true` | Sets `featureControls.remoteAgentsEnabled = false` |
| `route_web_fetch` | `true` | Sets `gateway.routeWebFetch = true` (removes direct web-fetch egress when no forward proxy is configured) |
| `enable_egress_proxy` | `false` | Runs a lightweight Squid forward proxy container on port `3128` (zero TLS MITM / zero custom CA), injects `proxy.address` into `admin_settings.json`, and blocks auto-updater domains at the HTTPS `CONNECT` layer |
| `blocked_egress_domains` | Antigravity Hub & CLI auto-updater hosts | Domains denied (`HTTP 403`) by the Squid proxy when `enable_egress_proxy = true` |
| `allowed_egress_domains` | `[]` | Optional strict allowlist for Squid (empty = denylist mode; non-empty = allow only listed domains) |

> [!NOTE]
> **Enterprise Gateway `permissionPreset` behavior:** In Enterprise Gateway sessions (`gateway.enabled: true`), any MDM `permissionPreset` ceiling below `"turbo"` (`"default"`, `"request_review"`, or `"auto"`) currently enforces review/sandbox prompts (`Request Review`) and disables both `Turbo` and `Auto` mode. Leaving `permissionPreset` unset or setting `"turbo"` allows `Auto` mode, but does not cap `Turbo`.

### Quickstart (`terraform/`)

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# Edit project_id (and optionally deployment_mode / permission_preset)

terraform init
terraform apply
```

`terraform apply` generates gitignored workstation helper files under `terraform/generated/`:
* `terraform/generated/workstation_admin_settings.json` (mode-appropriate MDM policy)
* `terraform/generated/install_workstation_mdm.sh` (backs up existing `admin_settings.json` and installs the generated policy on macOS or Linux)
* `terraform/generated/restore_workstation_mdm.sh` (restores your prior `admin_settings.json` backup)
* `terraform/generated/ssh_config_snippet` (ready-to-append `~/.ssh/config` IAP tunnel entry)

### Verified `ssh_enclave` End-to-End Behavior

**1. Local laptop execution blocked (zero Google OAuth fallback, Desktop Remote-SSH launcher stays usable):**

![Local workstation blocked by MDM gateway policy](docs/images/local-workstation-blocked.png)

**2. Remote-SSH session to the enclave VM routes through LiteLLM (`Gemini 4 Neon`) with permissions locked (`Request Review`, `Turbo` disabled):**

![Remote-SSH enclave session routing through LiteLLM with locked permissions](docs/images/remote-ssh-enclave-locked.png)

---

## 📂 Repository Layout

```
.
├── AGENTS.md                             # Agent workspace instructions
├── BRIEFING.md                           # Comprehensive Cloud Run architecture & deployment guide
├── LICENSE                               # Apache-2.0 license
├── README.md                             # Sandbox quickstart, Terraform modes, and governance reference
├── docs/
│   └── images/                           # End-to-end SSH enclave verification screenshots
├── local/                                # Local Podman/Docker Compose sandbox
│   ├── docker-compose.yaml               # LiteLLM + PostgreSQL stack
│   ├── litellm_config.yaml               # LiteLLM model routing definitions to Vertex AI (Gemini 4)
│   ├── admin_settings.json.template      # Reference template for system-wide admin_settings.json
│   ├── .env.example                      # Environment configuration template
│   ├── env_overrides.sh                  # Shell script exporting AGY_LLM_GATEWAY_* variables
│   ├── setup_dev_key.sh                  # Idempotent developer virtual key provisioner
│   ├── test_gateway.sh                   # Ingress smoke test script (curl standard & streaming)
│   └── verify_setup.sh                   # Comprehensive automated preflight verification script
└── terraform/                            # Dual-mode GCE IaC (ssh_enclave vs. standard_gateway)
    ├── main.tf                           # VM, least-privilege SA, IAP firewall, and generated MDM scripts
    ├── variables.tf                      # Mode, governance, and model fleet variables
    ├── outputs.tf                        # Generated script paths and next-step commands
    ├── versions.tf                       # Provider and Terraform version constraints
    ├── terraform.tfvars.example          # Sample variable configuration
    └── templates/                        # VM startup and workstation MDM install/restore templates
```

---

## 🛑 Tear Down
```bash
cd local && podman compose down
```
