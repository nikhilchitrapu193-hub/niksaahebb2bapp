# 0028 — A delivery hold is a trigger on orders; the Knowledge Base is guarded at the host
**Status:** Accepted (14 Dec 2026)

**Context.** Two requests on one day. (1) The owner wants to stop deliveries to one customer location until it pays,
choosing between "no new orders", "no dispatch" or both, and to release it again. Orders are created by five paths
(`place_order`, `place_order_for`, standing orders, quotes, bulk order) through `place_order_core`, and leave by
`dispatch_trip` or `set_order_status`. (2) The generated Knowledge Base was readable by anyone with its URL: it is a
folder of static files, and the admin permission only hid the menu.

**Decision.**
1. **The hold lives on the outlet and is enforced by one trigger on `orders`** (`orders_enforce_outlet_hold`): it fires
   when an order gets its outlet (insert, or the update that stamps `outlet_id`) and when its status becomes
   `out_for_delivery`. No order path is edited, so a future path meets the rule without knowing about it. Only a super
   admin sets it (`set_outlet_hold`), and a reason is required because the customer is shown it.
2. **The Knowledge Base is guarded where it is served.** A Cloudflare Pages Function in front of `/appatlas/` asks the
   database `has_permission('knowledge_base', 'view')` with the caller's own session token. The screen fetches the
   files with that token and gives the iframe a `blob:` URL. No secret is stored at the host.

**Consequences.** A hold blocks staff ordering on the customer's behalf too; that is intended (release the hold first).
The guard depends on the host: a static host without Functions must not publish `appatlas/out/` at all. Options
rejected: a hold flag checked inside each order function (five edits, easy to miss one); Cloudflare Access for the
atlas (a second login, and it needs the domain's DNS on Cloudflare).

**Addendum, same day (migration 029).** The delivery code moved off the order row for the same reason the atlas got a
guard: a rule that only the screen enforced. A driver may read the order rows assigned to them, so `orders.pod_otp` was
readable by the one person it is meant to check. It now sits in `order_delivery_codes` with its own policy (the
customer's account and order staff), and `complete_delivery()` compares what the driver typed. A column grant was not
an option: every screen loads orders with `select *`, which fails outright when one column is withheld.
