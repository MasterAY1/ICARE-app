# ICARE Core Banking Platform

An institutional, double-entry microfinance and asset credit financing platform engineered for mathematical ledger accuracy, offline-resilient field collections, and multi-branch operational governance.

![CI/CD](https://github.com/MasterAY1/ICARE-app/actions/workflows/ci.yml/badge.svg)
![Frontend](https://img.shields.io/badge/frontend-Flutter%20Web%20%26%20Android-02569B)
![Backend](https://img.shields.io/badge/backend-FastAPI%20%7C%20Python%203.12-009688)
![Database](https://img.shields.io/badge/database-Supabase%20PostgreSQL-3ECF8E)

---

## Executive Overview

ICARE integrates traditional group working-capital microloans with physical Asset Credit Financing on a unified double-entry ledger. It enforces strict role-based isolation across Head Office executives, regional supervisors, branch managers, and mobile field credit officers.

### Production Endpoints & Distribution

| Component | Target | Details |
| :--- | :--- | :--- |
| **Web Application** | [icare-app-liart.vercel.app](https://icare-app-liart.vercel.app) | Flutter Web release served from `frontend_flutter/build/web` via Vercel |
| **REST API Backend** | [icare-app.onrender.com](https://icare-app.onrender.com) | FastAPI service deployed on Render (health: `/api/health/ready`) |
| **Android Release APK** | [GitHub Releases (`latest-android-apk`)](https://github.com/MasterAY1/ICARE-app/releases/tag/latest-android-apk) | Built automatically by CI/CD and also archived in the `icare-android-apk` Actions artifact |
| **Database Layer** | Supabase PostgreSQL | Atomic RPC postings, Row-Level Security, and double-entry ledger storage |

---

## System Architecture

```mermaid
flowchart LR
    subgraph Clients["Primary Clients (Flutter-First)"]
        Web["Flutter Web\n(Vercel)"]
        APK["Flutter Android APK\n(Field Officers)"]
        Outbox["Offline SQLite\nQueue & Outbox"]
        APK <--> Outbox
    end

    subgraph API["Backend API (Render)"]
        FastAPI["FastAPI REST API\nPython 3.12"]
        RBAC["RBAC Scope &\nAuth Middleware"]
        Proj["Projection Builders\nCO / Master Cashbook"]
        FastAPI --> RBAC
        FastAPI --> Proj
    end

    subgraph Data["Data & Ledger (Supabase)"]
        PG["PostgreSQL"]
        RPC["Atomic Posting RPCs"]
        Ledger["Double-Entry\nFinancial Ledger"]
        PG --> RPC --> Ledger
    end

    subgraph Ops["Automation (GitHub Actions)"]
        CI["CI/CD Pipeline\nTests, Web & APK Builds"]
        Sweep["Nightly Overdue\nFailsafe Sweep"]
    end

    Web --> FastAPI
    APK --> FastAPI
    FastAPI --> RPC
    FastAPI --> PG
    Sweep --> FastAPI
```

- **Flutter-First Architecture**: `frontend_flutter/` is the authoritative production application for Web and Android across all roles. The legacy Streamlit client (`app.py`) is deprecated and retained solely as a read-only historical/formula reference.
- **Offline-Resilient Field Operations**: Credit Officers can record collections and navigate cached state during connectivity interruptions using local SQLite persistence and queued synchronization.
- **Strict Clean UI Governance**: All user-facing screens enforce corporate banking terminology without emojis or internal rule/account identifiers.

---

## Core Financial & Engineering Invariants

1. **Double-Entry Ledger Source of Truth**: Physical branch vault cash positions derive exclusively from posted double-entry ledger journal entries, never from ad-hoc operational aggregates.
2. **Atomic Execution & Immutability**: Operational writes and financial ledger postings execute atomically inside database RPC transactions. Posted ledger entries are immutable and are never deleted or overwritten; corrections require reversing entries.
3. **Monday–Friday Operational Working Week**: Business dates operate strictly Monday through Friday. Weekends and configured public holidays are frozen for cash postings, repayment schedules, and EOD reconciliations.
4. **Repayment Schedule Alignment**: A loan's first scheduled repayment begins on the next valid meeting or collection day after disbursement.
5. **Independent Savings & Repayments**: Savings deposits and loan repayments are tracked and posted independently and are never merged into repayment principal/interest records.
6. **Permanent Audit Ledgers**: Early payoffs and surplus collections are permanently logged in dedicated payoff/excess audit tables, and overdue arrears recoveries are tracked in dedicated recovery records.
7. **Centralized Contingency Remittances**: Only Branch Managers remit branch contingency funds outward to Head Office on the Master Cashbook; Credit Officer cashbooks exclude outward contingency remittances to eliminate double counting.
8. **Fail-Closed Discipline**: Missing metadata, ambiguous branch scope, or invalid operational dates fail closed explicitly without silent fallbacks or simulated placeholder metrics.

---

## Role-Based Access Control (RBAC)

All 9 authoritative roles are enforced server-side in `services/rbac_scope_service.py` and mirrored in the Flutter shell (`co_app_scaffold.dart`):

| Role | Primary Workspace Scope | Navigation Modules |
| :--- | :--- | :--- |
| **CO (Credit Officer)** | Assigned solidarity groups & borrowers | Dashboard, Loan Origination, Collections, Withdrawal Operations, Portfolio, **Client Dossier**, Overdues & Recoveries, CO Cashbook |
| **Branch Manager (BM)** | Single physical branch operations & vault custody | Dashboard, Withdrawal Operations, Portfolio, **Client Dossier**, Overdues & Recoveries, Groups & Members, Stock Inventory, Master Cashbook, User Management, Audit Ledger, Reports & Export |
| **Area Manager (AM)** | Multi-branch regional supervision | Dashboard, Stock Inventory, Portfolio, Overdues & Recoveries, Groups & Members, Master Cashbook, Branch Onboarding, B/F Cutover Workbench, User Management, Audit Ledger, Reports & Export |
| **Account Manager** | Financial reconciliation & reporting | Dashboard, Master Cashbook, Audit Ledger, Stock Inventory, Overdues & Recoveries, Reports & Export |
| **Procurement Officer** | Asset stock & procurement pipeline | Dashboard, Asset & Procurement, Stock Inventory |
| **HR** | Staff directory & workforce logs | Dashboard, User Management, Workforce Logs |
| **Auditor** | Read-only institutional compliance & inspection | Dashboard, Asset & Procurement, Stock Inventory, Overdues & Recoveries, Groups & Members, Master Cashbook, Audit Ledger, Reports & Export |
| **Admin** | System governance, cutover & user administration | Dashboard, System Control, Asset & Procurement, Stock Inventory, Overdues & Recoveries, Groups & Members, Master Cashbook, Branch Onboarding, B/F Cutover Workbench, User Management, Audit Ledger, Reports & Export |
| **Director** | Executive oversight & reporting | Dashboard, Asset & Procurement, Stock Inventory, Overdues & Recoveries, Audit Ledger, Reports & Export |

**Client Dossier Access**: The standalone **Client Dossier** side-menu module is scoped exclusively to **CO** and **Branch Manager**. During loan approvals, **Branch Managers** (all pending loans) and **Area Managers** (high-value loans above ₦300k) can click a borrower's name to open an in-place eligibility popup showing Risk Rating, Collection Compliance, Loans, and Savings without leaving the approval queue (popup-only for AM).

---

## Credit Engines & Savings Pools

### Credit Engines
- **Cash Loans (Product Finance)**: Working-capital microloans supporting **12-Week**, **24-Week**, **Daily**, and **Monthly** repayment cycles.
- **Asset Loans (Asset Program)**: Physical goods and equipment financed on installment credit with structured fee and stock inventory integration.

### Savings Pools
- **Individual Savings**: Borrower-level mandatory and voluntary balances.
- **Group Savings**: Communal solidarity group collateral and savings pools.
- **Internal Savings**: Branch-tracked internal savings accounts.
- **LAPS (Locked Assets / Suspense)**: Dedicated suspense and asset-linked reserve balances.

---

## Repository Structure

```text
ICARE-app/
├── api/                    # FastAPI routes (admin, am, bm, co, shared), schemas, and middleware
├── services/               # Core banking services, projection builders, RBAC, and automation
├── database/               # PostgreSQL migrations, RPC definitions, and repositories
├── domain/                 # Financial domain models and invariants
├── frontend_flutter/       # Primary production Flutter client (Web & Android)
│   ├── lib/core/           # Design tokens, spacing, typography, theme, offline DB, HTTP client
│   ├── lib/features/       # Role modules (co, bm, am, admin, finance, hr, audit, procurement, reports, shared)
│   ├── test/               # Widget, responsive, RBAC, and integration tests
│   └── build/web/          # Compiled Flutter Web release bundle deployed by Vercel
├── tests/                  # Pytest unit, ledger integrity, RBAC, and reporting suites
├── .agents/rules/          # Authoritative architectural, accounting, and business rules
├── .github/workflows/      # CI/CD pipeline (ci.yml) and nightly overdue failsafe workflow
├── docs/                   # Deployment runbook and operational guides
├── GEMINI.md               # Mandatory governance entry point
├── PRODUCT.md              # Product scope, brand commitments, and operating context
├── requirements.txt        # Python backend dependencies
├── vercel.json             # Vercel static hosting and API proxy configuration
└── app.py                  # Deprecated legacy Streamlit app (read-only reference only)
```

---

## Local Development Setup

### Prerequisites
- **Python 3.12+**
- **Flutter SDK** (stable channel; Dart `>=3.3.0 <4.0.0`)
- **Java 21** (required for local Android APK builds)
- A local or staging **Supabase** project (do not point local development at production)

### 1. Environment Configuration

Copy the template and configure local or staging credentials:

```bash
cp .env.example .env
```

Key environment variables (never commit real secrets):

| Variable | Description |
| :--- | :--- |
| `ENVIRONMENT` | `development`, `staging`, `production`, or `test` |
| `SUPABASE_URL` | Supabase project endpoint URL |
| `SUPABASE_SERVICE_ROLE_KEY` | Mandatory in production (fails closed if missing or anon) |
| `SUPABASE_KEY` | Anon key (permitted only for development/testing) |
| `ICARE_AUTH_SECRET` | HMAC JWT signing secret (minimum 32 characters) |
| `ALLOWED_ORIGINS` | Comma-separated CORS allowlist |
| `SENTRY_DSN` | Optional error/APM telemetry DSN |
| `RESEND_API_KEY` | Optional HTTPS transactional email key |

### 2. Run the FastAPI Backend

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
uvicorn api.main:app --reload --host 0.0.0.0 --port 8000
```

Readiness endpoint: `http://127.0.0.1:8000/api/health/ready`

### 3. Run the Flutter Client

```bash
cd frontend_flutter
flutter pub get

# Web (targeting local API)
flutter run -d chrome --dart-define=API_BASE_URL=http://127.0.0.1:8000

# Android emulator (targeting host loopback API)
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8000
```

When `API_BASE_URL` is omitted on mobile builds, the client defaults to `https://icare-app.onrender.com`.

---

## Testing & Quality Assurance

### Backend Pytest Suite (CI Configuration)

Run the hardened backend suite with test environment variables:

```bash
ICARE_AUTH_SECRET=ci-secret-key-for-testing-purposes-minimum-32-chars \
SUPABASE_URL=https://mock-ci-domain.supabase.co \
SUPABASE_SERVICE_ROLE_KEY=<ci-mock-jwt-placeholder> \
ENVIRONMENT=test \
pytest tests/ -v
```

*(See `.github/workflows/ci.yml` for the exact 36-file CI gate.)*

### Flutter Analysis & Tests

```bash
cd frontend_flutter
flutter analyze --no-fatal-infos --no-fatal-warnings
flutter test
```

---

## Build, CI/CD & Release Pipeline

### Local Release Builds

```bash
cd frontend_flutter

# Web release bundle (output committed for Vercel hosting)
flutter build web --release

# Android release APK (gitignored under frontend_flutter/releases/)
flutter build apk --release
```

### Automated GitHub Actions Workflows
- **`.github/workflows/ci.yml`** (`ICARE Core Banking Platform CI/CD`):
  1. **Backend Test Suite (Python 3.12)**: Runs the 36 core banking pytest suites.
  2. **Frontend Flutter Static Analysis & Unit Tests**: Runs `flutter analyze` and `flutter test`.
  3. **Flutter Web Release Compilation**: Compiles and uploads the `flutter-web-build` artifact (14-day retention).
  4. **Flutter Android Release APK Build**: Compiles the release APK, records its SHA-256 checksum, uploads the `icare-android-apk` artifact (30-day retention), and updates the rolling `latest-android-apk` GitHub Release.
  5. **Deploy Backend to Render**: Gated production release requiring both backend and frontend checks to pass.
- **`.github/workflows/nightly_overdue_sweep.yml`**: Scheduled failsafe sweep complementing mandatory Branch Manager End-of-Day closes to keep overdue readings accurate.

Vercel serves `frontend_flutter/build/web` directly (`vercel.json`) and rewrites `/health` and `/api/*` requests to `https://icare-app.onrender.com`.

---

## Governance, Security & Key Documentation

- [GEMINI.md](GEMINI.md) — Mandatory engineering governance and non-negotiable invariants
- [PRODUCT.md](PRODUCT.md) — Product scope, positioning, brand identity, and operating context
- [.agents/rules/00-READ-FIRST.md](.agents/rules/00-READ-FIRST.md) — Authoritative entry point for architecture, accounting, cashbook, client status, and development protocols
- [docs/DEPLOYMENT_RUNBOOK.md](docs/DEPLOYMENT_RUNBOOK.md) — Production deployment and verification runbook

### Security Reminders
- Never commit `.env`, `.streamlit/secrets.toml`, service-role keys, signing secrets, or `.apk` release binaries.
- Production deployments require `SUPABASE_SERVICE_ROLE_KEY` and a 32+ character `ICARE_AUTH_SECRET`.
- All API access is scoped server-side by authenticated role, branch, and area assignments.
