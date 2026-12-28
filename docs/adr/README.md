# Architecture Decision Records

Short notes on *why* we chose something. Add a new numbered file for each significant decision; never rewrite history — supersede instead.

| # | Decision |
|---|---|
| [0001](0001-supabase-postgres.md) | Supabase Postgres instead of a JSON file or Sheets |
| [0002](0002-no-custom-api-server.md) | No custom API server; SQL functions + RLS |
| [0003](0003-no-framework-no-build.md) | Plain HTML/CSS/ES modules, no build step |
| [0004](0004-vendored-supabase-js.md) | Vendor supabase-js into the repo |
| [0005](0005-single-login-role-redirect.md) | One login page with role-based redirect |
| [0006](0006-google-login-roadmap.md) | Google sign-in deferred to roadmap |
| [0007](0007-inventory-ledger.md) | Stock is a movement ledger, not an editable number |
| [0008](0008-separate-login-areas.md) | Separate login areas per role (supersedes 0005) |
| [0009](0009-cities-warehouses-per-warehouse-stock.md) | Cities, warehouses and stock per warehouse from day one |
| [0010](0010-team-roles-permission-matrix-scope.md) | Team roles, permission matrix and city / warehouse scope |
| [0011](0011-sectors-and-trading-terms.md) | Sectors (customer types) carry the trading terms |
| [0012](0012-audit-log-by-trigger.md) | Audit log written by a database trigger |
| [0013](0013-pricing-engine-rules-and-board.md) | Prices come from a formula in the database, mirrored in the browser |
| [0014](0014-variants-as-products-price-lists-as-a-layer.md) | Pack sizes are products; price lists are a layer over the published price |
| [0015](0015-procurement-po-grn-buying-list.md) | One receipt path (GRN), purchase orders as the plan, buying list planned forward |
| [0016](0016-fulfilment-batches-trips-pod.md) | Batches are an expiry overlay, trips carry the POD, cash is tracked per driver |
| [0017](0017-order-edit-slots-credit-notes.md) | One order core for place / edit / on-behalf; slots gate ordering; issues raise credit notes |
| [0018](0018-launch-control-lite-mode.md) | Launch control: lite mode is three switches over one codebase, not a second app |
| [0019](0019-open-item-receivables.md) | Receivables are open items computed from receipts and allocations; every paid order has a receipt |
| [0020](0020-customer-access-never-stuck.md) | A sign-up never dead-ends on an email: self-service resend plus staff-side backups |
| [0021](0021-customer-edit-window.md) | A short, per-sector window for customer self-edit and cancel |
| [0022](0022-no-framework-for-phase-2.md) | Phase 2 stays with no framework and no build step (ADR 0003 revisited) |
| [0023](0023-notification-outbox-and-providers.md) | Notifications are an outbox behind one provider interface; no phone-OTP login |
| [0024](0024-reports-computed-not-stored.md) | Reports are computed on request, not stored as aggregates |
| [0025](0025-customer-organisation.md) | One account, many outlets and members; approval as an order flag, not a status |
| [0026](0026-appatlas-deterministic-knowledge-base.md) | AppAtlas: a deterministic knowledge base built from the code; AI only once, offline, for draft annotations |
| [0027](0027-sign-up-metadata-is-untrusted.md) | Sign-up metadata is untrusted input; visitors read listed columns only |
| [0028](0028-delivery-hold-and-private-atlas.md) | A delivery hold is a trigger on orders; the Knowledge Base is guarded at the host |
| [0029](0029-two-step-login.md) | Two-step login enforced in the database; no recovery codes |
| [0030](0030-security-monitoring-in-the-database.md) | Alerts are worked out by the database, and the safeguards check themselves |
| [0031](0031-content-security-policy.md) | An enforced content security policy, with one hashed exception |
| [0032](0032-order-safeguards.md) | One tap one order, no silent overwrite, the invoice as issued; a fresh container per screen visit |
| [0033](0033-privacy-tools.md) | Privacy tools: built, and switched off until the words are right |
| [0034](0034-record-of-views-and-exports.md) | A record of who looked and who exported, kept by the app itself; what it cannot see |
| [0035](0035-alert-emails-and-the-database-scheduler.md) | Alert emails through the existing outbox; the database is the scheduler; no person handles its secret |
| [0036](0036-delivery-photo-retention.md) | Delivery photos are removed when their job is done; the database decides, the worker deletes |
| [0037](0037-files-backup-and-staging.md) | A backup of uploaded files, and a staging copy that cannot reach production |
| [0038](0038-delivery-code-lookups-and-driver-calls.md) | A delivery code is looked up and recorded, not listed; a driver asks for the customer's number at the tap |
| [0039](0039-deleting-old-records.md) | Old records are deleted by a super admin through one tool, with floors the database enforces; never orders, money or the change log |
| [0040](0040-copies-of-the-app.md) | Copies of the app: crawler rules, an ownership notice, a record of addresses and tripwires; what cannot be prevented |
| [0041](0041-daily-summary-email.md) | A daily summary email, so that silence means something |
| [0042](0042-removing-someone-elses-two-step-login.md) | One super admin can remove another person's two-step login, signed in with their own code; never recovery codes |
| [0043](0043-delivery-code-lock-and-trusted-address.md) | A delivery code of six digits that locks after five wrong tries, which are answered and not raised; one trusted header for a caller's address |
