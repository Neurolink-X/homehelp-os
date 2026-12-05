# HomeHelp OS
Independent household-help platform inspired by the service model of Pronto. Original brand, code and assets. GitHub is the only source of truth; no Vercel deployment yet.

## Run
No framework or dependencies in this initial version. Node 22: `npm run check` and `npm test`. Serve repository root using `python3 -m http.server 8000` and open localhost:8000.

## Architecture
Static ES modules + Supabase Auth and PostgREST. The client contains only the project publishable key, never privileged keys. Database project: sapwfzxaflwpxliwixxn. All writes constrained by RLS. Public catalogue and coverage fallback never accepts bookings while unavailable. Use email/password auth until phone OTP provider is configured.

## Implemented
10 public/role pages; 20 services; search/filter; hourly multi-task request; 30–480 minute options; instant/scheduled/daily/weekly request modes; account and request history; worker applications; support tickets; read-only role-gated operations overview; service coverage; PWA shell; CI checks. Two local AI-generated photographic preview crops are included (hero and cleaning); remaining illustrations are placeholders pending full-size original photography.

## Not production-ready
No active zones or real prices; no automatic dispatch, worker assignment, recurrence scheduler, payment, cancellation, rescheduling, ratings, KYC verification workflow, full admin controls, legal policies, or authenticated browser verification. No claimed arrival SLA or fabricated reviews. Admin role assignment must be server-controlled. All applied Supabase migrations are tracked in supabase/migrations. Do not connect other projects' DBs or modify their deployments.

## P0 iteration
Reference-led mobile layout, all twenty service detail routes, session cart, checkout, locality demand, professional slot/job workspace, admin approval/queue/support controls, super-admin rates/zones/audit, booking event timeline and cancellation/reschedule/stop-repeat commands. Cron is configured on the dedicated database. Payment collection and verified supply/pricing are not configured. Images remain provisional; no third-party image URLs. Full authenticated browser and concurrency validation still required. Role grants remain trusted server operations.


### Verification and launch gates
Database role-impersonation transactional QA passed for approval, availability, booking pricing and ownership, outsider read/cancel denial, dispatch, worker status transitions, repeat generation, rescheduling, cancellation and event history. Fixtures rolled back; no enabled zones, live rates, bookings or test users remain. Cron job run history verified. Unassigned requests expire after 30 minutes; duration options are 30, 60, 90, 120 or 180 minutes. These are provisional operating rules, not customer-facing guarantees. Remaining: actual authenticated browser E2E, concurrency/load testing, skill-specific matching, payment and refund integration, verified launch supply/price configuration, complete legal policies and final photography.


## Operational hardening
Verified service skills selected by administrators; dispatcher checks all requested skills, zone coverage, availability and overlapping work. Administrative write authorization reads the actual stored account role. Professional rejection releases unstarted assignments; slots with assigned jobs cannot be removed. Customer can stop future recurring visits and review a completed visit once. Payment gateway remains disabled. Draft privacy, service and cancellation pages require legal/operator approval; no fake prices or coverage. Transactional SQL tests passed (including wrong skill, two overlapping bookings, unauthorized role claims, review and rollback). Images and actual authenticated browser integration remain separate launch gates.


## PR: locality-specific service pricing
Public references checked 2026-12-04: https://www.withpronto.com/services/ ; https://www.withpronto.com/frequently-asked-questions/ ; https://play.google.com/store/apps/details?id=com.company.pronto . Pronto documents 20 services, per-visit prices for task services, hourly packages (30/60/90/120/180 min), and live locality pricing. No authenticated competitor tariff was available. HomeHelp draft hourly examples (₹79/149/219/289/429) are independent illustrative operator inputs, not verified Pronto tariffs. No real price or coverage is automatically enabled. Fixed-task pricing uses one enabled duration/price per zone. Specialist jobs are booked separately; recurring jobs pause generation if price changes pending customer consent. Existing legacy hourly rates are no longer used by the proposed booking trigger. Apply migration only after PR review; populate verified tariffs before accepting requests. Gateway stays disabled.

Locality PIN selection is available on the homepage, service catalogue and detail pages; published rates appear before checkout. Customer price consent is required in the proposed database trigger. No production data is seeded.

### Workspace and images
Workspace RPC migration adds address ownership, customer preferences, manual KYC/practical training gates, basic assessment, recurring pause/resume/skip and compensation ledger. No identity-provider integration or payment settlement. Import original 20 WebP images into assets/services/<service-slug>.webp; existing artwork is retained as fallback until each original image loads. Native crop dimensions ~308×245, not enlarged on detail pages. Full-resolution standalone hero still required. Both pending migrations must be applied before the workspace can be used. No live records have been changed.

All 20 individual original photographs and replacement professional portrait are now committed under assets/services/ and assets/professional.webp, respectively (355,684 bytes total). Service cards and detail pages use direct local paths, lazy card loading and native-size detail rendering. These are ~308×245 native crops, not full-resolution photography; no artificial upscaling or external hotlinks.

## Applied database release — 2026-12-04
PR #1 merged; pricing and workspace migrations applied to the dedicated HomeHelp project. Migration filenames match remote history. Transactional QA repeated against the applied schema; fixtures rolled back. All 20 service images plus portrait are present. No production tariffs, zones, worker compensation, or real professional approvals have been seeded. Gateway remains inactive. Browser checks use HTTP fixtures; real authenticated browser E2E and final legal approval are still required.

Checkout now lets customers explicitly apply their saved address, booking mode and supported duration; an unavailable saved area cannot silently replace the current locality. Browser fixture covers this workflow.

## Production release build
`npm run build` generates an allowlisted `dist/` containing only public routes, static images/styles, runtime ES modules, manifest and service worker. Internal SQL migrations, CI, tests and README remain GitHub-only (the repository itself is public). CI verifies all 20 service routes and WebP signatures and enforces a 1.5 MB total uncompressed public build budget. Deployment still requires verified local coverage and operational prices before bookings can be accepted.

## Enterprise operations PR
Responsive sidebar and role-scoped modules, polled exact overview counts, paginated booking/CRM/incident/attendance/role/campaign/notice tables, internal CRM notes, audited incident resolution, manual attendance, recorded expenses and contribution estimate, supported catalogue editing with bundled image selection, verified-account admin role changes, IST peak pricing, in-app announcements, sanitized authenticated error events, 28-day demand report and baseline forecast/CSV. No external notification delivery, automated attendance, online payments, full arbitrary product/image upload, or infrastructure-wide monitoring. Coupons are one-time per customer (cancelled/expired requests release eligibility), with exact server-side quote validation; recurring visits are excluded. One active referral program supports personal invitation codes, first-booking attribution and reward recording on completed visit. Rewards are not paid or spendable yet. These remain separate launch gates. Transaction tests use rollback-only fixtures. Apply enterprise migration before releasing the matching frontend.

### Pending workflow closure
Admin-managed shifts now use the same overlap guard as professional-created shifts; removal refuses assigned visits, and dispatch excludes marked leave/absence. Finance includes qualified referral liabilities in estimated contribution and uses completed-event timestamps. Coupon redemption and referral qualification are integrated; no cash payout or gateway. Network error metadata is recorded without personal data. Remaining: new service route/image uploads, finer-grained permissions, external notifications, real production observability and authenticated live E2E.

Mobile homepage uses compact locality selection, separate instant/scheduled entry cards, recurring visits, existing local service photography and truthful onboarding requirements. No competitor branding, fabricated ratings, guaranteed arrival times or unapproved pass pricing. Fixed a duplicated network exception handler detected by CI.

Enterprise health now reads actual database and dispatch cron status, recent failed runs, overdue requests and sanitized browser errors. Forecast adds a seven-day weekday baseline using the last eight complete weeks. Full hosting/network monitoring, granular permissions, arbitrary image uploads and external notification delivery remain outstanding.

### Dynamic catalog management
Super-admin can create custom standalone services, edit listing details and publish/unpublish. Custom routes resolve via `/services/?service=custom-name`; checkout reads live active services. Original bundled photos remain in GitHub. Newly uploaded operational photos go to the dedicated Supabase Storage bucket (WebP, 256 KB, super-admin insert only, immutable keys). Dynamic services require configured locality tariffs, compensation and verified skills. Actual HTTP upload testing remains required.

Financial reporting supports an inclusive custom IST date range up to 366 days, daily completed-visit revenue, earnings, expenses, referral obligations, estimated contribution and CSV export. Reports are accrual estimates, not tax or cash-settlement statements. Regression fixtures cover date bounds and unauthorized reads.

Scoped employee access uses a distinct stored role with CRM, incidents, analytics and read-only financial permissions. Existing administrator/super-administrator privileges remain unchanged. Employees cannot invoke legacy admin mutations; access revocation checks the current stored role rather than a stale JWT. Re-login refreshes the menu after role changes. No unrestricted employee role grants.

Responsive release: responsive layouts, interactive four-stage mobile booking guide with pause/reduced-motion handling, private operations links removed from the public footer, truthful coverage empty state, installable PWA with 192/512 PNG icons, same-session in-flight GET deduplication, and opt-in moderated testimonials. No fake reviews, prices or areas. Install button invokes the browser install dialog when available, otherwise provides browser-specific instructions. No native Play Store listing.

Customer review comments remain private until the customer consents to anonymous publication and a super admin approves the exact comment. The publication RPC validates booking ownership and completed status; the public table contains no customer name, email, address or user ID. Customers may withdraw publication consent. No testimonials are seeded.

Private workspace links are available from the signed-in account only. Customer publication consent and withdrawal are accessible from completed bookings. Browser regression includes static service detail routes at 320, 390, 768, 1024 and 1440 CSS pixels, plus super-admin tab widths. Production build injects the backend preconnect hint on all HTML pages.

### Migration ledger synchronization
Migration filenames match the actual Supabase-applied versions, including enterprise controls (20261204180348) and moderated testimonials (20261204213811). The checked-in SQL is exported from the applied migration ledger. Do not replay these already-applied migrations on production. No schema or user data changes are required for this reconciliation.

### Live read-only release verification
Run the `Production read-only smoke and lab performance` workflow manually after release. It also runs when its test files change in a PR. Fresh Chromium contexts at 390px and 1440px exercise the actual deployed public homepage, services, city coverage, booking and how-it-works routes without API mocks or data writes. It checks layout overflow, browser exceptions, failing public backend HTTP responses, hidden public staff links and the booking walkthrough. Logs report navigation timing, observed FCP/LCP, layout-shift sum and same-origin transferred bytes. These are short unthrottled lab observations, not Lighthouse scores, INP or field Core Web Vitals. No paid service or separate deployment is required.

### Versioned UI delivery
Production HTML uses a single SHA-256 fingerprinted CSS/ES module directory for every route, not legacy unversioned CSS/JS URLs. The PWA no longer intercepts legacy styles/scripts and removes old homehelp-static caches; immutable versioned assets can be cached safely. Browser tests run against dist and assert computed styles, mobile phone order, guide steps, install controls and stale stylesheet avoidance, in addition to route and role coverage. Offline navigation shows an explicit reconnect screen rather than old HTML with mixed assets.

### JavaScript loading budget
Public pages no longer eagerly load enterprise/workforce modules. Authenticated dashboards load their own code on demand; announcements and referrals are separated into a small customer module. Service worker install precaches only the offline page and stylesheet, not unused JavaScript; versioned scripts cache when requested. Native ES modules, CSS layouts/animation and HTML controls are retained without adding a framework. Browser tests assert that public routes never request the staff or private customer modules.

### Approved photographic hero
The approved generated professional portrait is stored locally as a 640×800 AVIF (13,537 bytes), with the previous bundled WebP as a compatibility fallback. Responsive CSS displays a large portrait in both desktop and narrow mobile/PWA layouts; the homepage preloads only the selected modern photo. Booking actions and locality checks remain unchanged. Added browser checks for actual portrait decoding/dimensions and active service-worker cleanup/offline behavior.

After merge and deployment, manually dispatch the production smoke workflow with `require_versioned_ui=true` (default) to verify the live domain actually serves the versioned stylesheet/module graph, approved portrait, styled phone walkthrough, and no eagerly loaded private dashboard modules. Pull-request checks against an already-live older deployment do not prove the new release is live.

### Allocation and resilience (proposed PR #9)
GPS-free base-PIN ranking with manually verified locality distances, worker response/timeout/reassignment and private allocation history. Same PIN is a locality category, not measured physical distance. Recovery isolates individual failed allocation/timeout updates, records SQLSTATE only, retries with 1–15 minute bounded backoff and allows authorized staff to queue the next cron retry. All qualification, availability, pay, coverage and concurrency checks remain in effect. Public and customer errors use allowlisted messages; GET retries once on transient failure (not 429); writes are not blindly retried; checkout reconciles by customer and request key; transient auth refresh failure preserves session. Sanitized authenticated diagnostic events are buffered in memory up to ten and retried on focus/reconnect; no guaranteed delivery during a total outage. Customer timeline hides internal worker-decline/timeout event labels. Rollback-only SQL regression covers a forced allocation failure, unrelated successful booking, backoff, unauthorized retry and successful recovery. Production migration, timeout/load testing and authenticated live E2E remain release gates. No external monitoring or automatic code repair is claimed.


### Authentication and production release gate
The public customer/professional account uses email/password with a minimum 12-character new password and manual email verification fallback. Staff use a verified account with separately granted roles; never accept a privileged role from signup metadata. Current identity is refreshed before staff access. Recovery verifies an OTP/token hash, updates the password and attempts global sign-out. No password, token, or raw backend error is stored in telemetry.

Hosted Supabase configuration is a distinct release step: set Site URL to https://homehelp-os.vercel.app (no trailing slash), allow only the exact production /account/?auth=verify, /account/?auth=reset and /account/?auth=invite redirect URLs, enable email confirmations, and configure the three templates in supabase/templates. Set server-side minimum password length to 12 and an appropriate OTP expiry and rate limit. A verified custom SMTP sender is required for public email delivery; default SMTP is unsuitable. Do not insert SMTP credentials or management tokens into GitHub. Verify delivery to controlled external test inboxes and test actual customer registration, duplicate signup, invalid/expired token, resend, reset, old password rejection, worker approval, revoked staff access and both admin roles. Staff MFA and CAPTCHA require a separately configured, tested enforcement flow; never claim them enabled based only on UI.

### Audit follow-up
Production advisor identified 17 missing FK indexes and 3 multiple permissive SELECT policies. The proposed dispatch migration adds covering indexes and preserves the same access predicates with one authenticated read policy per affected table. Private tables with RLS but no direct client policies are intentional deny-by-default; unused indexes are retained until real workload metrics justify removing them. Rollback SQL verifies the updated migration, dispatch recovery, accepted assignment retention and instant timeout reassignment. Actual concurrent load, scheduled timeout, email delivery and live authenticated tests remain required. Before release, apply the reviewed migration only to the dedicated HomeHelp database, reconcile the migration ledger, review GitHub checks and deploy a matching frontend. Do not enable a locality, publish tariffs, seed staff credentials or approve workers without verified operator inputs.


### Preventive reliability audit
- Dispatch batch selection rotates previously scanned unfilled requests; a transaction-level advisory lock prevents parallel dispatcher invocations, and eligibility is rechecked after worker selection. Unanswered offers are rechecked under booking lock. Acknowledgement is attached to the current attempt and is required before marking travel for new allocations (legacy assignments are retained).
- Customer booking history is restricted by RLS and actor identifiers are not granted to browser clients; administrators retain the private allocation history and operational recovery queue. This changes the timeline REST contract: select named public columns rather than select=*.
- Session generation guards prevent a late refresh from restoring a signed-out session or overwriting a replacement session; storage write failures no longer break the API session in memory.
- Rollback tests cover 102 requests (101 without supply and one eligible), failed request isolation, instant timeout, customer role privacy, and mandatory acknowledgement. These are deterministic database regression scenarios, not a production concurrency or throughput benchmark.

### Incident response and release checklist
| Incident | Immediate mitigation | Verification |
| --- | --- | --- |
| Scheduler stops | Check existing cron job and last-run status in Platform errors; restore the reviewed job, not a duplicate | Inspect next successful run and aged bookings |
| Allocation backlog | Inspect recovery queue, qualified workers, published shifts and compensation; retry eligible failures | Confirm assignment, acceptance and no duplicate bookings |
| Database/API outage | Preserve safe static browsing; block unverified prices and booking writes; do not replay ambiguous writes | Reconcile by customer/request key and check data consistency |
| Email outage | Check verified sender, redirect allowlist and auth rate limits; preserve account verification | Test confirmation and recovery with controlled inboxes |
| Release regression | Roll back frontend to a known compatible deployment; review migration compatibility before any DB rollback | Repeat browser smoke and authenticated role tests |
| Data loss | Use authorized backups/PITR if available; restore to isolated environment first | Verify counts, integrity, authorization and application workflows |
| Security incident | Restrict affected access, revoke sessions/keys where authorized, preserve sanitized audit evidence | Verify access denial and rotate affected credentials |

Before production release: verify latest CI, apply migration to HomeHelp only, confirm migration ledger, deploy compatible UI, check scheduler health, actual SMTP, approved local supply and pricing, real role access, concurrent load, and backup restoration. Do not claim an SLA or automatic infrastructure repair from local regression tests. MFA, CAPTCHA, independent monitoring, backup retention and real supply require separate provider/operator setup.
