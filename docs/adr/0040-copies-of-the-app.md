# ADR 0040 — Copies of the app: discourage, claim, notice; and what cannot be prevented

**Date:** 24 December 2026 · **Status:** accepted · **Migration:** 041 (and static files)

## Context
The owner asked that the app cannot be cloned, by a person or by an AI assistant. Two facts set the limits:

* **The pages are public.** A website's HTML, CSS and JavaScript are sent to every visitor. Anyone can save them.
  No setting changes that. Until the GitHub repository is made private, the whole source is public as well.
* **The database is not.** Prices, customers, orders and every rule that matters live in Supabase behind row
  security. A copy of the pages without the database is an empty shell.

So "cannot be cloned" is not achievable for the pages. What is achievable: make copying unwelcome and legally
clear, keep the valuable part out of reach, and find out when a copy is in use against us.

## Decision
**1. Tell crawlers no.** `web/robots.txt` names 214 AI crawlers and assistants and turns them away from the whole
site, and carries Cloudflare's content signals (`search=yes, ai-input=no, ai-train=no`). The list comes from the
`ai-robots-txt` project (MIT), pinned to its 19 December 2026 state; `npm run robots:update` refreshes it. The apps
and the Knowledge Base stay closed to every crawler. *robots.txt is a request.* Well-behaved crawlers obey it; it
is not a lock. Refusing crawlers at the door needs the domain's DNS on Cloudflare (`docs/deployment.md`).

**2. Say whose it is.** `LICENSE` (all rights reserved, no use for AI training), `"license": "UNLICENSED"` in
`package.json`, a rights line in the footer of the public pages, and an "Ownership and copying" section in the
Terms page. `AGENTS.md` and `CLAUDE.md` tell any AI assistant working in the repository not to reproduce it
elsewhere. These deter and give grounds for a takedown; they do not prevent.

**3. Notice a copy talking to our database.** Browsers send the address of the page that makes a request. The
database writes down each address it is opened from (`note_site_address()`, table `site_addresses`): once per
browser tab when a page loads, at every sign-in attempt and with every error report. Addresses on the owner's list (`company_settings.site_hosts`)
are noted quietly. Any other raises a serious alert: *The app was opened from an address that is not yours*.
This catches the dangerous case: a copy of the pages, on another address, pointed at our database to collect
passwords. Changing the list needs the authenticator code. The list is capped and rate-limited so it cannot be
flooded.

**4. Tripwires.** Table `service_credentials` holds decoy keys from canarytokens.org: keys that do nothing except
email the owner when somebody tries them. Nobody signed in can read the table. If the database, or a backup of it,
is ever copied and searched for keys, the thief announces it. Removing one needs the authenticator code and raises
an alert. **Nothing stored in the database says what the table is for**: no comment, no telling name, no word in a
function body (a test checks). Real secrets never go there; they live in Edge Function secrets and Vault.

## What this cannot do
* Stop someone saving the public pages, or stop a person or an AI rebuilding a similar app from scratch.
* See a copy that runs on its own database. It never calls ours, so nothing here hears of it.
* Bind a crawler that ignores robots.txt, or a program that sends a false address. A real customer's browser
  always sends the true one, which is the case that matters.
* Hide the tripwires from someone who studies the app itself. The Security screen has to explain them, and the
  pages are public. They are aimed at the usual route: a stolen dump or backup is searched for keys by a
  program, and the keys are tried.
* Whether Supabase passes the browser's address through to the database was not confirmed before release. The
  first real visit after migration 041 shows it: the Security screen lists the app's own address.

## Consequence
The list includes `Claude-User`, `Claude-Code` and `ChatGPT-User`: readers that fetch a page because a person
asked their assistant to. With this robots.txt live, the AI assistant used to build this project can no longer
load the live site to check it. That is the request working. To allow one again, add its name to `KEEP_OUT` in
`scripts/update-ai-robots.js` and run `npm run robots:update`.

## Tests
SQL suite T87a–c, T88a–b; `tests/static.test.js` (robots, sitemap and address list agree; licence; nothing stored
names the tripwire table); `tests/unit.test.js` (`parseHosts`, `hostIsOurs`, crawler-list tool).
