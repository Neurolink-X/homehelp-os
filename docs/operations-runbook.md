# HomeHelp operations runbook

Audience: authorized engineering, operations and Super Admin personnel. The backend was inactive at the initial 2026-12-05 audit; following operator reactivation, it reports ACTIVE_HEALTHY and read-only SQL queries succeed. The following operational workflows still require authenticated end-to-end verification. Do not use real customer data in test fixtures.

## Environments and configuration

- Production frontend: https://homehelp-os.vercel.app/
- Git source: Neurolink-X/homehelp-os, main branch.
- Dedicated Supabase project: sapwfzxaflwpxliwixxn. Do not restore, pause, migrate or reuse another application's database.
- Vercel: static dist output; no backend migration happens merely because a frontend deploy succeeds.
- Secrets: use authorized provider secret stores/Vault and hosted configuration; never copy privileged keys, SMTP credentials, private UPI recipient data, identity files or raw production exports into Git.

### Restore backend availability (future outage procedure)

1. Confirm project identity and management status. Obtain operator approval before reactivation or any configuration change.
2. Restore only the dedicated project using authorized Supabase controls. Wait for healthy status and verify read-only connectivity.
3. Review actual migration ledger, tables, constraints, policies, RPC signatures and cron. Compare to checked-in migrations in order; the current ten version differences are documented in [verification.md](verification.md). Never reapply a migration solely because a file exists.
4. Verify private storage bucket access, public service images, Auth redirects, email delivery, push Edge Function and scheduler. Keep coverage disabled until readiness is established.
5. Record results in [verification.md](verification.md). If a read or write fails, report the actual blocker; do not mark operational solely from deployment status.

## Release checklist

| Stage | Action |
| --- | --- |
| Before PR | Preserve existing functionality, review changed files and dependencies, run syntax/unit/build and relevant regression tests. |
| Database change | Test additive migration in isolation, review authorization and compatibility, plan backup and restoration, apply only to intended project and reconcile ledger. Proposals are not migrations. |
| PR review | Require successful Source validation and Browser and static burst verification for the current head. Check known test gaps. |
| Merge and deploy | Merge reviewed branch; verify Vercel READY, production alias and Git SHA. No claim of live changes from merge alone. |
| Post-deploy | Run production health and read-only smoke; execute authorized authenticated E2E and device checks for affected features. |
| Sign-off | Capture evidence and open blockers in verification/roadmap; commercial launch is a separate operator decision. |

A frontend rollback to an earlier compatible Vercel deployment can mitigate a frontend regression. Confirm database compatibility before rollback; do not reverse schema or delete rows automatically. Restore data into an isolated environment first and verify integrity and access.

## Hosted authentication

Use verified email/password identity and current server-side role grants. Existing code validates new passwords at a minimum eight characters and a maximum 72 UTF-8 bytes; confirm the actual hosted Auth password settings separately.

Review Site URL (https://homehelp-os.vercel.app) and the intended exact verification, recovery and invitation redirects (/account/?auth=verify, /account/?auth=reset and /account/?auth=invite) against the frontend routes; actual hosted configuration still requires verification. The email templates are in `supabase/templates/`; repository presence does not install them. Configure a verified sender and production-suitable email service, test real delivery and links using controlled accounts, and verify role denial/revocation. Do not grant staff privileges through signup metadata. Staff MFA/CAPTCHA should be independently configured and tested if adopted; no enforcement is claimed here.

## Prepare and open a service cluster

**Where:** Super Admin → City Launch Manager, Professional approvals, Workforce lifecycle, Locality pricing, Coverage zones.

1. Use the configured postal snapshot as planning data. Confirm city/PIN boundaries locally. Do not use arbitrary distances or simulated workers.
2. Review service inquiries; recruit and verify real applicants. Confirm identity, safety and practical skills.
3. Save each approved worker's prelaunch base PIN in the registered city. Configure matching shifts through Workforce lifecycle. Use verified distances for cross-PIN work; 5 km cap applies to measured mappings, not a same-PIN GPS guarantee.
4. Publish approved local tariffs and compensation only for services/durations the cluster can staff. Keep guide estimates clearly separate.
5. Inspect readiness, fix blockers and perform explicit activation. Server-side readiness checks exist; repeat the full prelaunch activation test before real launch. Batch changes are sequential; review individual outcomes and reconcile uncertain writes.
6. Accept controlled real requests only after end-to-end checks pass. Measure capacity, cancelled requests, safety incidents, response times and completed visits before extending coverage.

If an area cannot be served, keep online booking unavailable and use **Order control → Service inquiries** or the support/coverage queues. A service inquiry is not a confirmed booking.

## Daily operations

| Responsibility | Workspace and action |
| --- | --- |
| Recruitment | Professional approvals / Recruitment desk: inspect pending applications, create verified-email invite when needed; review docs separately in Verification & access. |
| Workforce | Workforce lifecycle / Attendance / Hub management: maintain actual worker availability and skills; inspect assigned visits before changing shifts. |
| Incoming orders | Order control / Booking desk: search booking ID, service, customer, contact, city/PIN or address; distinguish accepted for allocation from confirmed assignment. |
| Missed offer | Order control / Live allocation: inspect eligible professionals; call and record actual consent/reason; assign only if still eligible. Never override explicit decline or locality/skill/shift constraints. |
| Visit recovery | Super Admin assisted visit actions: confirm actual state, record reason; release unstarted visit if required. |
| Support | Support queue / Disputes & incidents: handle real customer and worker requests, callback and safety review. No staffed emergency SLA is guaranteed. |
| Worker holds | Super Admin Verification & access: resolve active visits, suspend with reason, reinstate through fresh verification. |
| Customer collection | Customer payments: compare claimed UPI reference and amount with actual authorized bank receipt, verify or reject, or record actual cash. No automatic payment. |
| Worker payout | Worker settlements: reconcile completed earnings and incentives with real external transfer, record unique reference once. No fund transfer initiated by the platform. |
| Reports | Reports & forecast / Finance & expenses: review actual operational data and accrual estimates; not statutory accounts or bank balances. |
| Oversight | Platform errors / Audit trail: review sanitized diagnostics, queue/backlog and scheduler status; check incident evidence before retry. |

## Incident response

| Incident | Immediate mitigation | Recovery check |
| --- | --- | --- |
| Database/API inaccessible | Preserve safe static browsing, block unverified booking/price and privileged writes; check dedicated provider status. | Healthy connection, role/auth and migration checks; reconcile any uncertain requests by customer/request key. |
| Scheduler failure or allocation backlog | Check actual cron runs, recovery records, eligible supply and published shifts; do not create duplicate jobs. | Successful runs, controlled offers/assignment, no duplicate or overlapping visits. |
| Notification failures | Inspect queue, permissions, expired offers, function status and scheduler; use foreground/manual operations fallback. | Test authorized device subscription, delivery, click handling and unsubscribe. |
| Payment discrepancy | Do not verify a reference without actual funds; prevent double collection and record the review outcome. | Compare the amount/reference to bank evidence and the correct visit; separate worker settlement. |
| KYC/security incident | Restrict affected access, protect audit evidence, revoke sessions/credentials when authorized. | Verify ownership and role denial; follow approved retention/incident process. |
| Release regression | Identify affected release and use a compatible rollback if required. | Check alias/SHA, repeat affected role/browser tests and production read-only smoke. |
| Data loss | Use authorized backup/PITR capabilities if available; restore into isolation first. | Validate record integrity, RLS, functional workflows and operator approval before cutover. |

Existing diagnostic/cron and read-only probes are not a guaranteed always-on incident response service. Do not claim backup recovery, monitoring SLA or automatic repair without a recorded test.

## Performance and storage

The release verifier limits total public output to 1.5 MB; PR #20 output was about 1.08 MB. Cache only approved immutable UI assets, not private responses. Keep private dashboards and the expense tool lazy. Do not introduce arbitrary polling, huge unpaginated lists or heavy framework dependencies without measured need.

The expense tool uses one bounded localStorage ledger. Clearing site data can permanently remove it; export CSV first. Do not confuse this local ledger with server financial reports. Never clear all browser data as a generic optimization or force logout to fix a UI cache.

After any change, compare cold/warm navigation, transferred bytes and responsiveness on representative devices. Vercel deployment duration is not evidence of actual app startup, field Core Web Vitals or RAM usage.
