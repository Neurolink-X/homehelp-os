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

### Locality launch pricing (2026-12-05)
18 planned cities, 784 mapped district-level PINs and 18,816 disabled draft tariff rows (20 services per PIN, five hourly durations). District-level mapping includes some outlying areas; individual locality coverage requires operational verification before activation. HomeHelp planning prices, not exact competitor quotes. Public estimates never authorize booking; active zone tariffs override them. No existing rate is overwritten. Before enabling a zone, validate local workforce availability, worker compensation, travel, taxes and unit economics. Sources: https://www.withpronto.com/frequently-asked-questions/ ; https://economictimes.indiatimes.com/tech/technology/instant-househelp-startups-burn-16-17-million-in-june-as-battle-for-customers-intensifies/articleshow/132288490.cms (July 10 2026 packs ₹25/30 min, ₹49/hour); https://timesofindia.indiatimes.com/business/india-business/pronto-raises-25-million-as-daily-bookings-climb-18x-in-seven-months/articleshow/128986194.cms (March 3 2026 normal rates ₹200–300/hour); https://www.snabbit.com/house-help (from ₹99/hour). Estimates remain separate from promotional discounts.

Postal lookup is a bundled local snapshot, not a paid or live external API. Noida and Greater Noida share the Gautam Buddha Nagar estimate tier. An overlapping PIN with multiple target district groups is excluded from automatic mapping; manual city estimate remains available. Unknown PINs never activate bookings. Exact PIN search is available in the rate dashboard. See `docs/postal-data-source.md`.

### Assisted service requests and support
Public support channels: +91 9889305803 and neurolinkx1@gmail.com. Guests can call/email without an account. Signed-in users can submit a structured assisted visit inquiry via the existing authenticated `support_tickets` API; it records service, timing preference, city, PIN, callback consent and contact number, without creating a confirmed booking or collecting payment. The existing admin support queue handles inquiries and customers can view their own ticket history. Manual support staffing, response and actual booking confirmation are operational responsibilities. Workers are assigned only after approved KYC/training/skills, matching zone/shift, attendance and compensation checks; no GPS/acceptance or guaranteed arrival is implied.

### Voluntary allocation workflow
Pronto's partner terms section 3.1 confirms the worker's right to accept/refuse work (https://partner.withpronto.com/tnc/). HomeHelp uses its own 120-second offer window, one pending offer per worker and booking, minute-based dispatch and 15-second foreground worker refresh. Customer remains requested until acceptance; worker sees locality, tasks, duration and expected earnings, not exact address before acceptance. Reject/timeout skips that worker for that request/time, and release of an accepted unstarted visit returns it to the queue. No penalty is applied for declining. Eligibility, pay and conflict checks are repeated on acceptance; operations can inspect offer history. GPS, route ETA, background push and SMS/WhatsApp delivery remain unconfigured; no claim of nearest-by-distance allocation or guaranteed arrival. Existing previously assigned bookings are preserved.

### Technical search visibility
Build-time HTML supplies unique titles, descriptions, canonical URLs, social metadata, truthful Organization/WebSite/Service/BreadcrumbList JSON-LD and useful static content on 28 public routes (including 20 service detail pages). robots.txt and sitemap.xml are generated from the same route registry. Account, worker/admin workspaces, booking/cart and unapproved policy drafts are noindex; authorization remains independent of indexing. Offline page is noindex. No fake reviews, live-area claims, Product/Offer markup or mass PIN-code doorway pages. Search Console ownership, sitemap submission, URL Inspection and actual index coverage must be verified on the production domain. The canonical origin is the existing Vercel production domain; update it when adopting a custom domain.

### Foreground visit updates
Customer account displays current booking confirmation/visit progress and refreshes status every 20 seconds while visible. Professional offer panel announces new offers in-app. No background push, external message delivery or live GPS claim is made. These changes retain the existing authorization and booking history; customers can use manual Refresh or contact support if network access fails.
