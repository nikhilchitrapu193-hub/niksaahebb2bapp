# ADR 0033 — Privacy tools: built, and switched off until the words are right

**Date:** 23 December 2026 · **Status:** accepted · **Migration:** 035

## Context
India's Digital Personal Data Protection Act applies to this app: it is B2B, but it holds personal data of
individuals — contact people, staff, drivers, delivery photos, addresses, and now sign-in addresses.
Some of what the Act asks for is software; most is wording, process and judgement.

## Decision
Build the software parts now; leave on, by default, only those that need no legal decision.

| Part | State |
|---|---|
| A copy of your own data (👤 → Download my data) | **On.** A person can always have what is held about them |
| Ask for a correction or deletion (👤) | **On.** Opens a support ticket for customers, raises an alert, is logged. **Deletes nothing by itself** |
| Offers consent, separate from service messages | **On**, default off. Nothing sends offers today; the choice is recorded for when something does |
| The notice people accept before using the app | **Built, OFF.** Settings → Security & privacy switches it on |
| Grievance contact in the website footer | **Built, blank.** Shown once filled in; never invented |
| Housekeeping | **On.** Deletes only the new technical tables on a schedule |

* **Consent is a history, not a flag** (`consents`): one row per agreement or change, with the notice
  version, the time and the address. Nothing is updated, so what was agreed and when stays provable.
  Changing the version in Settings asks everyone again.
* **Deletion is a request, not a button.** Invoices and tax records must be kept for a period the law
  sets; what can be erased and what must be retained is a decision for a person, with advice.
* **Housekeeping touches only what there is no reason to keep**: rate-limit counters (1 day) and order
  submission keys (7 days). Sign-in history and browser error reports are *logs*, and the DPDP Rules 2025
  (rule 8(3), and the security safeguards) ask for logs to be kept **at least one year** — so they are kept
  400 days, then deleted. The first draft of this migration said 90 days; that was shorter than the rules
  allow and was corrected before anything was applied. Orders, invoices, payments, the change log and
  consent records are not touched; how long those are kept is in `docs/data-protection.md` as a proposal
  for whoever advises you.

## What this is not
Legal advice, or the policy text. The notice in the app is two sentences that point at your privacy
policy; whether that policy says the right things is a lawyer's call. That is why the switch is off.
