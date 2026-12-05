# Roadmap and launch gates

This is a prioritized engineering/operations backlog, not a promise of delivery dates or evidence of completed features. Source baseline: merged PR #20 on 2026-12-05. See [verification](verification.md) for environment status and [runbook](operations-runbook.md) for execution.

## P0 — Required for a controlled commercial launch

| Work | Current evidence / status | Acceptance criteria |
| --- | --- | --- |
| Restore dedicated database access | **Verified:** ACTIVE_HEALTHY and aggregate SQL succeeds | Maintain access; all 26 names match ledger, ten version differences documented; reconcile SQL content/schema before further migrations. Backup integrity remains untested. |
| Auth and role verification | UI/RPC present; hosted configuration and external delivery unverified | Real verified customer/worker/admin accounts; duplicate signup, expired token, recovery, wrong-role and revoked-role denial; production email templates and sender verified. |
| Real supply and locality configuration | Fresh snapshot: zero enabled zones, tariffs, approved workers, shifts and locality distances | Real approved workers, safety and skills, base PIN, verified locality distances, matching shifts, published tariffs and compensation for a pilot cluster. |
| Prelaunch and activation workflow | Guard/RPC/UI implemented; full activation E2E not freshly proven | Empty or incomplete zones cannot open; prepared cluster opens; all published durations have qualified capacity; incorrect city and distance over limit denied. |
| Booking correctness | Source and fixture coverage; actual production role E2E pending | Customer request → staff review → worker consent → assignment → travel → work → completion; missed/declined offers, retry, cancellation and recurring controls; no duplicate assignment or cross-account reads under concurrency. |
| KYC/security | Private storage and review code; actual transfer and retention validation pending | Real authorized image upload, view, rejection and approval; deny outsider read/upload; suspension/review/reinstatement; approved retention/deletion policy. |
| Payments and finance | Manual UPI/cash and worker settlement code; no automatic provider integration | Authorized merchant recipient verified; actual controlled receipt reconciliation, duplicate/incorrect reference denial, no self-confirmation, refund rules and separate payout reconciliation. |
| Legal and operational support | Draft legal pages and support queue | Approved contracting entity, privacy/retention, cancellation/refunds, professional agreement, safety escalation and customer-facing payment copy consistent with configuration. No unsupported promises. |
| Notifications and scheduler | Edge Function listed ACTIVE; both cron definitions enabled; actual runs and device delivery unverified | Check cron and retry health after DB restore; verified opt-in push on actual Android/iOS-supported environments, expiry, signout/device disable and safe lock-screen content. |
| Reliability and security review | CI and read-only monitors exist; independent production validation pending | Isolated restore drill, concurrency/throughput tests, current advisors, authorized incident response and real-device low-end performance baseline. |

## P1 — Stabilize a pilot before expanding

| Work | Current gap | Acceptance criteria |
| --- | --- | --- |
| Geographic staff permissions | Global Admin/Super Admin operations and scoped employee roles exist; city/hub isolation incomplete | Server-side city/hub authorization on every relevant read/write, RPC, export and storage access; outsider-city regression tests. |
| Atomic launch administration | Current batch operations sequential with per-PIN outcomes | Transactional batch semantics or documented idempotent recovery; concurrent activation and tariff changes cannot bypass readiness. |
| Worker operations | Shifts, attendance, hubs, safety and holds exist | Formal leave/correction process, versioned agreements, expiry/re-review of identity/skills, audited access and capacity review. |
| Distance quality | Declared same PIN is not measured distance; cross-PIN requires verified mapping | Document source, method, update time and operator approval for every mapped distance; reject stale/ambiguous data; optional consent-based exact coordinates only if needed. |
| Monitoring and recovery | Scheduled read-only GitHub probes and internal diagnostics exist | Independent outage detection and actionable alerts; defined incident owners; queue/backlog alerts and tested recovery runbooks. |
| Data lifecycle | Browser local ledger bounded; operational record lifecycle policy unfinished | KYC retention/deletion, data requests, controlled exports, account deletion and backup retention with verified authorization. |
| Mobile performance | Small static build, cache and lazy modules implemented | Measure real cold/warm launch, response, memory, LCP/INP/CLS and network on representative phones; fix regressions with evidence. |
| UI consistency and localization | Recruitment Hindi/English; dashboard remains mostly English | Clear multilingual onboarding, accessible controls, actual device layout tests, approved original illustrations/photos where useful. |
| Expense tracker refinement | Local ledger, CSV export and limits shipped | Consider portable backup/import, accessible language options and safe multi-tab edits if real usage warrants; retain no database sync by default. |
| Demand and supply reporting | Coverage interest and baseline reports implemented | Complete paginated/aggregated demand metrics, supply capacity and fulfilment evidence, pilot feedback loop. |

## P2 — Conditional expansion, after business validation

| Work | Dependency and success condition |
| --- | --- |
| Paid memberships / renewals | Only after repeat-visit demand and unit economics; billing, refunds, renewal lifecycle and server-enforced entitlements. |
| Automated collection and disbursement | Business merchant onboarding and justified provider cost; signed webhooks, idempotent settlements, refunds and reconciliation. Manual workflow remains the initial model. |
| Dynamic demand pricing | Operator-approved constraints, transparent quote and customer consent, protection from unintended price changes; audit and regression tests. |
| More cities and hubs | Verified local supply, rates, distance data and actual service performance before opening a cluster; no automatic blanket expansion. |
| Forecasting and route optimization | Sufficient verified data; evaluated accuracy and operational value; avoid false predictions and expensive APIs by default. |
| Native application or additional channels | Only if PWA limits are demonstrated by pilot feedback; maintain same authorization and backend contracts. |

## Change discipline

Keep P0 closure ahead of new features. A task is done only when implementation, database integration where applicable, security tests, relevant browser/device verification, operational configuration and documentation are complete. Track blocked or partial items explicitly. Priorities may change based on measured demand, incidents and operator decisions. No cost, revenue, worker-count or launch-date forecasts are assumed.
