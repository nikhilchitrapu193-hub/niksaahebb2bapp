# 0027 — Sign-up metadata is untrusted input; visitors read listed columns only
**Status:** Accepted (14 Dec 2026, after the security audit of that date)

**Context.** Migration 020 let the `customer-users` Edge Function attach an invited login to a customer account by
putting `customer_user_of` / `customer_role` in the invite's user metadata; the sign-up trigger (`handle_new_user`)
read it and wrote the `customer_users` row. But `raw_user_meta_data` is also whatever a public sign-up sends. Anyone
who knew an account's id (a driver, any staff login, a past member) could sign up as an approver on it: see its
orders and payments and order on its credit. The same audit found that a visitor could read `products.stock_qty` and
the sectors' credit terms, that any driver could read every delivery photo, and that the older
`admin_set_user_role()` skipped the super-admin guard.

**Options considered.**
1. Keep the trigger branch and move the fields to `raw_app_meta_data` (server-only).
2. Remove the branch; the Edge Function writes the member row with the service role after the invite.
3. Public views for the catalogue instead of column grants.

**Decision.**
1. **Option 2.** One writer for membership, in the function that already checks who may invite. The trigger creates a
   profile and, for a normal sign-up, the account. Nothing the person signing up sends decides which account they join.
2. **Column grants for `anon`** on `products` and `sectors` (not views: no second object to keep in step, and rule 16
   forbids a second price surface). The public pages use `listPublicProducts()` / `listPublicSectors()`; a test
   compares their column lists with the grants. A new column is hidden from visitors until someone lists it.
3. **Photos follow the uploader.** File names carry no order id, so `owner_id` is the link to a driver. Staff read by
   `fulfilment:view`; catalogue photos need `products:edit`.
4. **`admin_set_user_role()` is uncallable**, not dropped, so earlier migrations still describe the schema.
5. **`invite-staff` checks `team:edit`**, the same rule as `admin_set_team_member()`.

**Consequences.** `select('*')` on `products` or `sectors` fails for a visitor: public pages must use the public
helpers. The market price and benchmark label stay public on purpose (the home page shows the saving). The Edge
Functions, the web files and the migration must go live together: with the new trigger and the old `customer-users`,
an invited member would get a login with no account; with the new grants and the old home page, the catalogue is empty.
