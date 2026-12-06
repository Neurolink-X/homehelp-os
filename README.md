# HomeHelp OS

Household-service booking and workforce operations platform for local service businesses. HomeHelp connects customers, verified household professionals and operations teams through a customer Progressive Web App (PWA), a separate Partner PWA and role-based administrative workspaces.

**Production:** [homehelp-os.vercel.app](https://homehelp-os.vercel.app/) · **Source:** [Neurolink-X/homehelp-os](https://github.com/Neurolink-X/homehelp-os)

> **Release status — 2026-12-05:** The frontend is deployed and Vercel reports READY for [PR #20](https://github.com/Neurolink-X/homehelp-os/pull/20), commit `165fad8`. The dedicated Supabase project now reports **ACTIVE_HEALTHY** after the operator's reactivation; read-only SQL connectivity and aggregate counts have been verified. This is a deployed frontend, not an operationally ready household-service business. Authentication, live availability, bookings, staff actions and database-backed payments require a healthy backend and verified launch configuration. No service availability or arrival guarantee is claimed.

## Contents

- [Product status](#product-status)
- [Where features work](#where-features-work)
- [Core business workflows](#core-business-workflows)
- [Architecture](#architecture)
- [Local development](#local-development)
- [Deployment and verification](#deployment-and-verification)
- [Security and data](#security-and-data)
- [Operational readiness and roadmap](#operational-readiness-and-roadmap)

Additional documentation: [Operations runbook](docs/operations-runbook.md) · [Prioritized roadmap](docs/roadmap.md) · [Verification record](docs/verification.md) · [Postal data provenance](docs/postal-data-source.md).

## Product status

Status terms are deliberately distinct:

- **Shipped:** code is present in the verified production frontend release or its source tree.
- **Backend-dependent:** UI and SQL/RPC implementation exist; live operation requires the database and related services. Database connectivity is verified; real end-to-end production execution remains unverified.
- **Partial:** a real workflow exists, but external integration, policy, scope or validation is missing.
- **Pending:** not delivered, or evidence is insufficient to claim completion.

| Capability | Status | Current scope and limitation |
| --- | --- | --- |
| Customer website and PWA | Shipped | Responsive service browsing, install flow, city/PIN header, bottom navigation in installed mode. Actual Android/iOS install and device performance still need testing. |
| Service catalogue | Shipped / backend-dependent | 20 bundled service detail routes, search and filters, local WebP images, dynamic services and prices from live catalogue when available. |
| Location and pricing | Backend-dependent | PIN-based coverage and exact enabled locality tariffs. City planning estimates are not live quotes or booking authorization. No GPS or paid maps API. |
| Bookings and recurring visits | Backend-dependent | Instant, scheduled, daily and weekly requests; cart, address selection, price consent, timeline, cancel/reschedule and recurring controls. Not a paid membership. |
| Accounts and recovery | Backend-dependent | Email/password signup, confirmation/recovery flows, server-controlled staff roles. Production SMTP, email delivery and real role E2E remain unverified. |
| Recruitment and onboarding | Backend-dependent | Self-application, verified-email invitations, review status, manual identity and practical skills approval. Hindi/English recruitment landing and FAQs, not full multilingual dashboards. |
| Private KYC | Backend-dependent | JPG/PNG up to 5 MB, applicant-owned storage paths, Admin/Super Admin document review; PDF and external identity verification not implemented. Actual file transfer E2E pending. |
| Worker availability and dispatch | Backend-dependent | Shifts, locality base, skills, compensation, overlap/attendance checks, voluntary offers, timeout/reallocation and audited staff-assisted assignment. |
| Worker suspension and reactivation | Backend-dependent | Super Admin holds with reason; unstarted assignments withdrawn, active visits must be resolved; reinstatement returns worker to verification. |
| Operations dashboards | Backend-dependent | Order control, enquiries, directories, CRM, support, incidents, recruitment, reports and scoped employee access. All staff APIs require verified roles. |
| City launch | Backend-dependent / partial | Prelaunch staffing and server-side readiness guard exist; batch writes remain sequential, and end-to-end launch activation needs retesting. |
| Customer collections | Backend-dependent / partial | Optional UPI QR/deep link after completed visits, reference submission and staff bank verification, or recorded cash. No gateway/webhook or automated refunds. |
| Professional settlements | Backend-dependent / partial | Earnings and manual incentives, recorded external transfers, unique reference and duplicate protection. No automatic disbursement or bank integration. |
| Notifications | Backend-dependent / partial | In-app events and opt-in worker Web Push queue/Edge Function; actual device delivery and scheduler health require live validation. |
| Expense tracker | Shipped | Local-only monthly ledger, categories, budget, edit/delete, CSV. No login or database; data persists in browser storage within fixed limits. |
| Ratings and testimonials | Backend-dependent | Verified completed-visit reviews, consent and moderation; no fabricated testimonials or seeded review counts. |
| Promotions and reports | Backend-dependent / partial | Coupon/referral rules, in-app notices, manual finance records, contribution estimates and baseline demand forecast. No payable referral wallet or advanced predictive model. |
| Security and reliability | Partial | RLS, role checks, private RPCs, bounded retries, diagnostic events, CI and read-only probes. Independent alerts, load tests, backup restoration and real authenticated tests remain required. |
| Paid membership and billing | Pending | No recurring subscription collection, renewal, entitlement enforcement or paid wallet. |

## Where features work

All routes are on the production origin above. Staff pages are access-controlled; appearing in this documentation does not grant access.

| Page | Route | Purpose |
| --- | --- | --- |
| Home | [`/`](https://homehelp-os.vercel.app/) | Discover services, select area or defer selection, start a visit request. |
| Services | [`/services/`](https://homehelp-os.vercel.app/services/) | Search/filter catalogue; detail routes under `/services/<slug>/`. |
| Service areas | [`/cities/`](https://homehelp-os.vercel.app/cities/) | Check PIN, availability and local pricing. |
| Cart / checkout | `/cart/`, `/book/` | Choose eligible tasks, duration, visit type, address, and confirm price before request. |
| My account | `/account/` | Sign-in, bookings, saved addresses, profile, repeat controls, completed-visit payment and reviews. |
| Monthly expenses | [`/expenses/`](https://homehelp-os.vercel.app/expenses/) | Private-to-device spending and budget tool, accessed from menu/footer. |
| Coverage interest | `/locality/` | Request service coverage; interest is not a booking. |
| Support | `/support/` | Call/email links, tickets; `?assist=1` for assisted service inquiry and `?callback=1` for callback. |
| Help and policies | `/how-it-works/`, `/faq/`, `/privacy/`, `/terms/`, `/cancellation/` | Guidance and draft policies; commercial/legal approval required. |
| Professional registration | [`/professionals/`](https://homehelp-os.vercel.app/professionals/) | Recruitment landing, self-registration or invitation claim. |
| Partner app | [`/worker/`](https://homehelp-os.vercel.app/worker/) | Applicant progress; approved worker offers, visits, shifts, work base, earnings, documents, safety and updates. |
| Admin / employee | `/admin/` | Operational functions available according to stored role and employee scopes. |
| Super Admin | `/super-admin/` | Global operational controls, launch, settlements, pricing, role management and audit. |

The header retains city and PIN, not the full house address; Account is in the menu. The existing footer links to services, support, policies, recruitment, visit planning and the expense tool. The separate Partner manifest is `/worker/manifest.webmanifest`; this is a web app, not a published native Play Store app.

### Role and permission boundaries

| Role | Intended permissions |
| --- | --- |
| Guest | Browse public content, estimates, contact links and local expense tracker; no authenticated booking write. |
| Customer | Own requests, profile, addresses, payment references, feedback, support and coverage interest. |
| Applicant / professional | Own application/documents; job access only after approval and eligibility; own accepted visits and earnings. |
| Employee | Explicit scopes: CRM, incidents, analytics or read-only finance. No legacy unrestricted admin mutation. |
| Admin | Professional applications/document review, order review and consent-based worker assignment, customer records and payment reconciliation, according to existing RPC checks. |
| Super Admin | Global operational controls including city launch, worker suspension/reinstatement, assisted visit transitions, worker settlements, catalogue/pricing, role management and audit. |

UI visibility is not the security boundary. Stored account roles, ownership checks, RLS and server RPC authorization are authoritative. Geographic staff scoping across all endpoints is pending.

## Core business workflows

### 1. Customer request and service fulfilment

1. Browse services without sign-in. Choose a PIN or enter an address containing one. The application can remember city/PIN as an explicit device preference; availability must be rechecked.
2. A published, enabled tariff and enabled locality are needed for online booking. City estimates are informational. If online booking is unavailable, direct the customer to an assisted inquiry or coverage-interest request.
3. Sign in, choose service/tasks, supported duration and visit mode, enter the service address, and consent to the applicable price. The server checks price and booking eligibility.
4. A requested order may be accepted by operations while staffing is pending. Staff acceptance is not worker acceptance.
5. An eligible professional accepts the offer, or authorized staff confirm the assignment after genuine worker consent. The customer can then see the confirmed visit.
6. Assigned visit progresses through travel, work in progress and completion. Customer changes are limited by the current visit state. Completed visits may expose payment and feedback actions.

Automatic offers have a two-minute expiry in the checked-in dispatcher. Scheduler processing and notifications are not guaranteed arrival SLAs. Recurring visits are daily/weekly service requests, subject to pricing and coverage, not prepaid subscription billing.

### 2. Professional onboarding

`/professionals/` → verified account → application → `/worker/` progress screen → identity/safety/skills review → approval → configure work base and availability → eligible offers.

- Staff review pending applications in **Professional approvals** and documents in **Verification & access**.
- Pending applicants can submit private JPG/PNG identity images. Document approval does not by itself approve the professional. Manual identity review is still possible when no document was uploaded.
- A short safety assessment and verified practical skills remain approval requirements; no compulsory paid classroom training is implemented.
- Approved workers may publish availability, review an offer and voluntarily accept or decline. Before approval, new jobs are not exposed.
- Super Admin can suspend a worker with an audit reason. Resolve active visits first; reinstatement requires a fresh onboarding review.

### 3. Locality allocation and missed offers

The server checks enabled coverage, active approval/KYC/safety, verified service skills, configured work-base PIN, registered city, matching shift, compensation, attendance and overlapping visits.

- Same city is required. Cross-PIN matching requires a configured measured distance no greater than the worker preference and the 5,000-metre maximum. Missing work base or cross-PIN distance fails closed.
- Same-PIN matching is a declared locality, not an exact GPS or road-distance measurement. No guarantee that every same-PIN journey is under 5 km.
- Workers who miss an offer can be considered for staff-assisted assignment if otherwise eligible; explicit declines must not be bypassed.
- Admin/Super Admin use **Order control** to inspect the order, obtain genuine worker consent, record a reason and assign. Super Admin may record valid visit transitions on the worker's behalf. These are audited actions, not simulated attendance.
- Worker and customer status views synchronize using foreground polling; opt-in background notifications supplement it.

### 4. City launch and demand capture

Super Admin uses **City Launch Manager**, **Professional approvals**, **Workforce lifecycle**, **Locality pricing** and **Coverage zones**. Start with a small verified cluster, not blanket activation.

1. Inspect existing disabled PINs and incoming requests.
2. Recruit real workers and complete verification.
3. Configure prelaunch work bases and matching shifts, then verify locality distances for cross-PIN coverage.
4. Configure exact local tariffs and compensation. Draft/illustrative prices do not authorize bookings.
5. Check readiness and explicitly enable only the prepared zones. The checked-in server guard requires configured prices, compensation, base and qualifying shifts. Revalidate the entire activation workflow before commercial launch.
6. Keep inquiry and booking queues separate. Monitor actual fulfilment, complaints and capacity before expanding.

The restored database has 18 configured city groups, 784 PINs, 18,816 tariff rows, 20 active catalogue services and zero enabled zones, enabled tariffs, active compensation rules, worker applications, shifts or bookings. Cross-PIN distance records and work bases are also zero. The postal planning dataset is **not** evidence of 784 serviceable locations. See [provenance and limitations](docs/postal-data-source.md).

### 5. Customer payment and worker payout

These are two separate ledgers.

- **Customer:** after a completed payable visit, if authorized collection settings are enabled, the customer can use the configured UPI QR or UPI app and submit a transaction reference. Staff verify the actual bank receipt before marking paid, or record actual cash receipt. A QR scan or a submitted reference is not proof of payment.
- **Professional:** completed-visit earnings and recorded incentives are reconciled separately. Super Admin records an actual completed external payment with its unique reference; the application does not transfer funds.

No payment gateway, automated bank reconciliation, automatic refunds, automated payout or membership billing is implemented. A verified business merchant account, approved commercial policies and payment reconciliation tests are commercial launch gates. Recipient identifiers, signing secrets and private documents must not be published in repository documentation.

### 6. Monthly expense tracker

Open `/expenses/` from the customer menu or footer. Add amount, date, category and optional note; choose month, set budget, inspect totals, edit/delete and export CSV.

The ledger is independent from service payments and admin finance. It uses localStorage on the current browser origin, integer paise, 600 rows maximum, a 65,536-byte serialized cap, up to 24 monthly budgets, 80-character notes and 20 visible history records per page. The module loads on demand; no expense API, analytics upload or database storage is implemented. No automatic deletion at the limit. Export before clearing storage. Other people with access to the same browser may see the records; this is not encrypted or synchronized cross-device. Offline navigation of this route is not guaranteed by the present service worker.

## Architecture

```mermaid
flowchart TD
    U[Customer browser / installed PWA] --> V[Vercel static site]
    W[Partner PWA] --> V
    A[Admin and Super Admin] --> V
    V --> API[Supabase Auth / PostgREST / RPC]
    API --> DB[(PostgreSQL with RLS)]
    API --> S[Private KYC and public service images]
    DB --> C[Database cron and dispatch]
    C --> P[Push delivery queue]
    P --> E[homehelp-push Edge Function]
    E --> W
    U --> L[Local expense ledger]
```

The diagram describes logical implementation, not current runtime health.

| Layer | Checked-in implementation |
| --- | --- |
| Frontend | Native HTML, CSS and JavaScript ES modules; no React/Next.js dependency or separate Node application server. |
| API and identity | `src/api.js`: Supabase Auth, PostgREST, RPC and Storage; public project publishable key only. |
| Database | PostgreSQL migrations in `supabase/migrations/`, private helpers and RLS, transactional RPCs. Dedicated project ref `sapwfzxaflwpxliwixxn`. |
| Jobs | Database cron for dispatch, repeat/recovery processing and push scheduler as defined by migrations. Both booking operations (every minute) and Web Push (every 30 seconds) cron definitions are enabled; successful post-restoration runs still need verification. |
| Notifications | `supabase/functions/homehelp-push/index.ts` uses pinned Web Push package, server-side scheduler authentication and private queue. |
| Delivery | Vercel static `dist/`; generated immutable release directory, manifest and service worker. |
| Verification | GitHub Actions, Node tests, Playwright browser fixtures, rollback-only SQL scripts and read-only production checks. |

### Source map

```text
src/
  app.js, api.js                 Shared routes, UI, identity and API access
  catalog.js, details.js         Bundled service definitions and scope
  location.js, pricing.js       Area and tariff logic
  launch-pricing.js, launch-manager.js  Estimates and launch operations
  partner*.js, workforce-admin.js, approval-queue.js
                                Recruitment, professional lifecycle and KYC
  booking-sync.js, operations-plus.js
                                Visit sync, staff assignment, directories, hubs
  enterprise.js, workspace.js  Operations and account/workforce controls
  customer-payment.js          Customer receipt reconciliation
  expenses.js, expense-store.js  Lazy local expense ledger
assets/                         Original local service/brand images and CSS
services/                       Built-in service detail HTML pages
worker/                         Partner page and independent PWA manifest
supabase/
  migrations/                   Ordered database schema and business rules
  functions/homehelp-push/       Web Push sender
  templates/                    Auth email templates (hosted setup separate)
  tests/                        Rollback-only database test scripts
  proposals/                    Review-only SQL; not automatically deployed
scripts/                        Static build, SEO, release verification and icons
test/                           Unit, browser, load-smoke and production probes
.github/workflows/              CI and availability/performance workflows
vercel.json, sw.js              Deployment/security headers and cache lifecycle
```

## Local development

Requirements: Node.js 22, npm, Python 3 for static serving; Playwright/Chromium only for browser tests.

```bash
git clone https://github.com/Neurolink-X/homehelp-os.git
cd homehelp-os
npm run check
npm test
npm run build
node scripts/verify-release.mjs
python3 -m http.server 8000 --directory dist
```

Open `http://localhost:8000/`. No npm application dependencies are needed for this build. The source API configuration points to the HomeHelp hosted backend, not an isolated local database. Do not create real records or run write tests against production simply because a local frontend is running. Use an isolated test project and reviewed configuration for authenticated development.

For browser CI parity:

```bash
python -m pip install playwright==1.52.0
python -m playwright install chromium
python test/browser_smoke.py
```

See [operations runbook](docs/operations-runbook.md) for database, authentication, scheduler and release procedures.

## Deployment and verification

The Vercel build command is `npm run build`, output is `dist`, install command is `npm --version`. The static build uses the Node filesystem, generates SEO and a SHA-256 fingerprinted UI release, and publishes only approved runtime files. Tiny compatibility entry shims replace duplicate unversioned source trees. No SQL migrations, tests or private documents are included in the deployed website.

GitHub Actions:
- **Source validation:** syntax, unit tests, build and release checks.
- **Browser and static burst verification:** browser fixtures and static HTTP burst smoke.
- **Production availability monitor:** read-only scheduled checks twice hourly; schedule is configured, continuous availability is not guaranteed.
- **Production read-only smoke and lab performance:** manually run after release; public browser/layout and lab timing measurements.

PR #20 evidence: 26 unit tests, 77 browser tests and release verification passed. Vercel reported 106 deployed files, 1,083,348 uncompressed bytes, 28 indexable routes, and production commit `165fad8`. The release verifier enforces a 1,500,000-byte total public build budget. This is not per-page network transfer or an app-start metric. Full authenticated production E2E, real-device performance, transaction concurrency and independent availability evidence are separate gates.

The shared service worker caches only build-known versioned UI paths, retains at most the current and one previous HomeHelp release cache at activation, and does not cache private API responses. Offline navigation displays a reconnect screen. Expense code loads only when needed; private operational modules are not preloaded on the public homepage.

## Security and data

- Authorization is enforced in SQL/RPC, not solely in the client. Customer data, KYC, worker earnings, dispatch records and payment references are restricted by role and ownership.
- Private KYC documents are not stored in GitHub or the public service-image bucket. Do not publish raw IDs, full addresses, phone/email exports, payment references, signing keys, service-role credentials or SMTP credentials.
- Hosted auth settings, email delivery, secret storage and operational data are independent of source control. Having every source file in GitHub does not mean the live database or its records are backed up there.
- API reads have bounded retry and in-flight deduplication; uncertain writes require reconciliation rather than blind retry. Browser errors are sanitized; the local diagnostic buffer is bounded.
- The expense ledger is intentionally device-local and independent of customer identity; shared devices and cleared browser storage require explicit care.
- No paid third-party maps or payment API is integrated in the documented implementation. Hosting/provider quotas and future commercial costs still apply.

Public privacy/terms/cancellation text remains draft. Some existing customer-facing payment-policy statements still say collection is disabled even though manual collection code exists; reconcile these statements with actual configuration and approved policies before paid launch. Do not describe manual review as government-verified KYC or promise staffed emergency response.

## Operational readiness and roadmap

**P0 before commercial bookings:** database restoration and read-only connectivity are verified; reconcile migration version identifiers and verify actual cron execution; verify auth and real role access; recruit and approve genuine professionals; configure one staffed cluster; verify locality distance data and tariffs; test activation, order and payment lifecycle on production with authorized test accounts; finalize legal, refund, privacy and merchant policies.

**P1 after a controlled pilot:** city-scoped staff authorization; atomic batch launch operations; stronger incident alerts and restore drills; real-device performance monitoring and delivery validation; structured worker agreements, leave and retention processes.

**P2 only when business evidence justifies them:** subscription renewals and entitlements, automated collection/payout reconciliation, demand-based pricing with consent and limits, improved forecasting and multilingual coverage. These are proposals, not existing capabilities.

The full [roadmap](docs/roadmap.md) includes acceptance criteria and dependencies. The [verification record](docs/verification.md) distinguishes current observations from historical tests and source-only evidence. The [operations runbook](docs/operations-runbook.md) explains when and where to operate each workflow.

## Maintenance and support

Keep this README a current-state document, not a chronological list of PR claims. Update the verification record on every release, move completed roadmap items only when supported by evidence, and keep migrations append-only. Earlier implementation history remains in Git, including the [README at the previous verified release](https://github.com/Neurolink-X/homehelp-os/blob/165fad83481bea36d133d21114cdf7d5f71e083f/README.md).

For customer/professional support use [the support page](https://homehelp-os.vercel.app/support/). For engineering changes use a reviewed pull request and the existing GitHub workflows. No repository-wide software license file was present in the audited tree; public repository access does not establish an open-source redistribution license. Postal-source attribution is maintained separately.

## Google sign-in setup
Enable Google in this project's Supabase Auth providers with its own Google OAuth credentials. Google callback: `https://sapwfzxaflwpxliwixxn.supabase.co/auth/v1/callback`. Add exact application redirect `https://homehelp-os.vercel.app/account/?auth=google` to Supabase Auth redirect URLs. The customer and professional sign-in control appears only if public Auth settings report Google enabled. PKCE exchanges a one-time code, verifies the user with Auth, preserves the existing role and application/approval workflow, and never creates staff privileges. Verify external Google consent and real production callback before claiming release readiness.
