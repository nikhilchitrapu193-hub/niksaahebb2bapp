# ADR 0042 — One super admin can remove another person's two-step login

**Date:** 25 December 2026 · **Status:** accepted · **Migration:** 043

## Context
Someone who loses the phone with their authenticator app cannot get past the code screen. The ways back were a
spare phone, or the Supabase dashboard (ADR 0029). The dashboard is outside the app and open only to members of
the Supabase project, so one super admin could do nothing for the other from inside the app. A forgotten
password, a switched-off account and a wrong role could already be put right from the Team screen; the
authenticator was the gap. The owner asked for it on 25 December 2026.

## Decision
`remove_two_step_for(p_user_id)` and a **Remove two-step** button on the Team screen.

* **A super admin only, signed in with their own authenticator code.** This is stricter than the usual gate
  (`require_two_step()`, which lets an account with no authenticator through): an account with no authenticator of
  its own is refused outright. Otherwise the password of the one super admin without two-step would be enough to
  remove it from every other account, set their password (already possible) and sign in as them. With the rule,
  taking over an account still needs a password and a phone.
* **The helper must have an authenticator now, and a live session.** A sign-in token is honoured for up to an hour
  after it is issued. So the function also checks that the caller still has a verified factor (an account whose
  own was just removed cannot turn round and remove the remover's) and that the session named in the token still
  exists (**End session** stops this action at once, not within the hour).
* **Never on yourself.** Removing your own stays in Settings → Two-step login and asks for your own code.
* **Everything of theirs goes:** every factor, finished or half set up, and every session.
* **Loud:** one line in the change log (`two_step`, `removed`, `by_other`, whose it was, who did it) and a serious
  alert, *A super admin removed someone else's two-step login*, which is emailed when alert emails are on.
* **Five an hour.**

The person then signs in with their password alone and sets two-step login up again.

## Why not
* **Printed recovery codes:** rejected in ADR 0029 and still rejected. A recovery code is a way past the second
  step using only something typed.
* **An Edge Function with the admin key:** not needed. The database owner may delete from `auth.mfa_factors` and
  `auth.sessions`, as `end_session()` already does for sessions. One transaction, one change-log line, nothing new
  to deploy and no key to hold.
* **A waiting period** (removed after 24 hours unless cancelled): stronger against a taken-over helper, but the case
  this is for is the owner locked out on a working morning. The alert and the change-log line are the check.
  Worth revisiting with more than two super admins.
* **Asking for the helper's code again at the moment of removal:** no action in the app asks for a code per
  action (owner's decision, 18 December 2026). The session-level check is the same as for every guarded action.

## Consequences
* **A super admin who has not set up two-step login can rescue nobody.** With two super admins, each must enrol
  before either can help the other. Until then the dashboard route is the only one.
* If both lose their phones at once, the dashboard route remains (`docs/runbook.md`).
* Until the person enrols again, their password alone opens their account. If the phone may be in someone else's
  hands, **Set password** comes first: a phone often has the password saved.
* What a device already holds runs out within the hour, as with **End session**.
* A super admin whose session already passed the code can strip another's second step, and two acting together
  always could. That is why it alerts, and why the alert says to treat both accounts as taken over if it was not
  agreed.
* The function reaches into Supabase's own `auth` tables, which are Supabase's to change. Test T90 runs against
  a stand-in for them; the check after each apply is on the live ones. Checked live on 25 December 2026: the only
  tables that reference `auth.mfa_factors` are its challenges and recovery sets, both removed with it.
