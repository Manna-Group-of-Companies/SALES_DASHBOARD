# Addendum — everything that changed after `DASHBOARD_UI_SPEC.md`

Written 8 Aug 2026. **Read this alongside the other three documents, and where
it contradicts them, this one wins.**

| Document | Still valid? |
|---|---|
| `PWA_HANDOFF.md` | Yes — foundations, unchanged |
| `PWA_HANDOFF_MANAGERS.md` | Mostly — §3.7, §5.5, §11 are superseded below |
| `DASHBOARD_UI_SPEC.md` | Mostly — A2 Block 4a/4b, A3, B2 are superseded below |
| **This file** | Current |

The approval flows are the part that must match the mobile app exactly. They are
set out again in full in §7 so you do not have to reconcile three documents.

---

## 1. New and changed ERPNext schema

Everything below already exists on the live site.

### `Manna Minimum Stock Item` — new fields

| Field | Type | Meaning |
|---|---|---|
| `custom_in_production_qty` | Float | On a production run to refill this pool |
| `custom_in_production_belts` | Int | Same, loose belts |
| `custom_in_production_updated_on` | Datetime | When that figure was set (read-only) |
| `custom_in_production_updated_by` | Data | Who set it (read-only) |
| `custom_reserved_in_production_qty` | Float | Of the run, how much reps have claimed |
| `custom_reserved_in_production_belts` | Int | Same, belts |
| `custom_production_run_stage` | Data | Stage the run is on |

### `Manna Stock Reservation` — new field

| Field | Type | Values |
|---|---|---|
| `custom_source` | Select | `Shelf` (default) · `Production Run` |

### `Sales Order Item` — new field

| Field | Type | Meaning |
|---|---|---|
| `custom_stock_stage` | Data | Stage of the portion served **off the shelf**. `custom_production_stage` is the stage of the portion being **made**. |

`custom_production_stage` now has `allow_on_submit = 1`. It did not, which meant
the floor could not move a stage on any submitted order.

### `Lead Order Item` — new fields

| Field | Type | Meaning |
|---|---|---|
| `custom_price_list_rate` | Currency | The rate the rep quoted, before discount |
| `custom_discount_percentage` | Percent | Discount the sales manager gave |

These mirror the **standard** `price_list_rate` and `discount_percentage` on
`Sales Order Item`, which is what a customer order uses. `Lead Order Item` is
our own child table and has no standard pricing fields, so it needed its own
pair. See §11.

### `custom_fulfilment_mode` — a third value

On **both** `Sales Order` and `Sales Order Item`:

```
(blank)
From Minimum Stock
From Production Run     ← new
New Production
```

---

## 2. The big change: an order can exceed the pool

**Superseded: nothing refuses an order for being larger than the minimum stock.**

An order for 15 rolls against a pool of 10 is an order for 15. Ten come off the
shelf, five are made. Previously this was refused and the rep was told to reduce
the quantity, which was backwards — a customer wanting more than the pool is a
customer worth having.

**The rule:** place the order in full, and cap only the *reservation* at what the
pool can cover.

```
reserved = min(ordered, availableInPool)
toMake   = ordered - reserved
```

A line with nothing left to draw on reserves nothing and is made to order. It
must not fail the order.

**Show the split before it is sent.** The rep sees:

> ⑂ Split: 10 rolls from minimum stock, 5 rolls made to order.

When nothing comes from the pool, say *"This whole line will be made to order"* —
calling that a split would have somebody telling a customer half of it is in
stock.

### The split must be visible to everyone

This was a real bug worth not repeating. `SAL-ORD-2026-00106` is 8 rolls + 2
belts with 4 rolls + 2 belts reserved. The sales manager was shown only
*"booked by this order: 4 rolls + 2 belts"* — nothing said the order was for
eight or that four more had to be made. Production's line said "8 rolls" while
four sat in the plant, so a run raised off that screen would have been for
double.

**Sales manager line must read:**

```
Minimum stock held      10 rolls
Ordered                 8 rolls + 2 belts
Of that, from stock     4 rolls + 2 belts
To be made              4 rolls
Free for anyone else    0 rolls
```

**Production line must read:**

```
⑂ To make: 4  ·  8 ordered, 4 already in stock
```

### How to compute the split

The order line does not carry it — the reservation is a separate record. For
each order, query:

```
Manna Stock Reservation
  where sales_order = <name> and status = "Active"
```

Sum `qty` and `loose_belts` per `item_code`, then per line:
`toMake = custom_rolls - reservedQty`.

If that lookup fails, **show no split** rather than losing the order.

---

## 3. Production: two stage tracks per line

**Supersedes `DASHBOARD_UI_SPEC.md` §B2.**

A split line is two pieces of work finished separately. The shelf half only has
to be picked and packed; the made half runs the full family cycle. Showing the
shelf half against Curing and Extrusion described work nobody was doing.

Render **one track per half**, each with its own quantity, stage and dropdown:

| Half | Shown when | Sequence | Stage field |
|---|---|---|---|
| **From minimum stock** | `reserved > 0` | `Not Started → Packed → Dispatched` | `custom_stock_stage` |
| **To be made** | `toMake > 0` | the family's full cycle | `custom_production_stage` |
| *Progress* (fallback) | split unknown | `stagesForItem` as before | `custom_production_stage` |

Titles carry the quantity, e.g. *"From minimum stock · 4 + 2 belts"*, *"To be
made · 4"*.

### The roll-up now weighs both halves

```
for each line:
    if it has a reserved part:
        weigh(shortCycle,  custom_stock_stage)
        if it also has a made part:
            weigh(familyCycle, custom_production_stage)
    else:
        weigh(stagesForItem(line), custom_production_stage)   # unchanged

allDispatched            → "Dispatched"
all Packed-or-past       → "Ready"
any past Not Started     → "In Production"
otherwise                → "Not Started"
```

Unchanged and still load-bearing: **Ready and Dispatched are decided by the
slowest, started by the fastest, and an unrecognised stage counts as rank 0.**
Errors round **down**.

The case to get right: four rolls dispatched off the shelf while four are still
being made **is not a finished order**.

---

## 4. The minimum-stock pool, and production runs

### 4.1 Production manager's minimum stock screen

A list of every pool, ordered by how badly it needs a run — not by stock age,
which is the rep's ordering.

**Two alarms, and they do not fire together:**

- **Below minimum** — `shelfQty < minimumQty`. A run is owed.
- **Fully booked** — nothing left to promise. This fires *at exactly the
  minimum*, while the quantity still looks right, and it is the one turning
  reps away right now.

Urgency: both (3) → fully booked (2) → below minimum (1) → healthy (0). Within a
band, biggest shortfall first.

**Filters**, each with a live count: **Below minimum** (the default), **Fully
booked**, **Needs a run** (the union), **All**. Plus search, plus quality and
pattern (§4.2).

Per row: minimum to hold, on the shelf, booked by reps, left to sell, then a
movement line (last sold, oldest stock age).

**The shortfall is measured against the shelf, never against what is left to
sell.** Ten on the shelf with eight booked leaves two to sell, but all ten exist
and are waiting to go out — ordering eight more builds the same goods twice.

**No booking attribution.** Production is never told which customer an order is
for and a booking names its Sales Order, so show counts only.

### 4.2 Quality and pattern

Neither is recorded anywhere. There is no quality field, no pattern field,
`brand` is null on all 1,092 items and no Brand records exist. They live only in
the item name:

```
TREAD RUBBER PRECURED  BLACK PEARL  130  VK  90
└─ prefix ───────────┘ └ quality ─┘ └w┘ └p┘
```

**Parse rule:** uppercase, replace anything outside `[A-Z0-9 .'"/-]` with a
space (some names carry mojibake such as `93Â€`), strip the longest matching
prefix from `TREAD RUBBER PRECURED `, `TREAD RUBBER HOT `, `TREAD RUBBER `,
`PRECURED `, `PCTR `. Then find the **first standalone number** — that is the
width. Everything before it is the quality; the token straight after it is the
pattern.

Verified on the whole master: all 164 pools parse; the only 16 misses are
Bonding Gum and Compounded Rubber, which have no pattern.

On the minimum-stock list this yields 35 patterns (VK 20, RTS 19, PM 14, AJAX 12,
SL 10, SR 9, TVS 6, MSR 6, MG 6 …) and two qualities: `BLACK PEARL` (151) and
`BLACK PEARL B` (13), kept distinct.

Hide a dropdown that would offer only one value. A name that does not parse keeps
its row and loses only its place in the dropdown — never filter it out.

### 4.3 Recording a production run

The run is raised in **SAP**, which neither app can see. The production manager
records it here so everyone else knows stock is coming.

Writes `custom_in_production_qty` / `_belts`, stamps `_updated_on` (server clock)
and `_updated_by`. Setting 0 clears it.

**It is intent, not stock.** It never counts towards availability. The shortfall
nets it off, so a pool 20 short with 20 on order stops asking to be ordered
twice: *"Covers the shortfall"* or *"Still 5 rolls short after this run"*.

**Reps see it** — on the minimum-stock detail *and* on the product row inside an
order, which is the screen they are on when a customer asks:

> 🏭 23 rolls being made — not on the shelf yet

Keep it on its own line, never folded in beside "6 available". Two numbers in one
sentence, one sellable and one not, is how a rep promises stock nobody has made.

### 4.4 Claiming out of a run

A rep can claim against the run. **It is a second pool with its own counter and
its own compare-and-swap** — the same protocol as the shelf (see `PWA_HANDOFF.md`
§4), against `custom_reserved_in_production_qty`.

```
availableOnRun = custom_in_production_qty - custom_reserved_in_production_qty
```

**Never add the two pools together.** An empty shelf with a full run still sells
nothing off the shelf. This is the property to guard hardest.

No roll-cutting on a run — nothing has been made, so there is no roll to open.

A claimed line is stamped `custom_fulfilment_mode = "From Production Run"` by the
rep, and its reservation carries `custom_source = "Production Run"`.

### 4.5 The run's stage, and receiving it

**One batch is being made, not one job per order.** The stage lives on the run
(`custom_production_run_stage`); moving it writes that stage down onto
`custom_production_stage` of every order line claimed against it, and re-rolls
each order's status. That keeps every other screen working unchanged.

**"Run received"** when the goods land: in one conditional write, move the
claimed quantities onto the shelf counters, zero the run counters and the run
stage; then re-label those reservations `custom_source = "Shelf"`.

It does **not** create the batch. Receiving stock is a Desk job, and inventing a
batch would put rubber on the shelf nobody counted.

---

## 5. The fulfilment toggle is gone

**Supersedes `DASHBOARD_UI_SPEC.md` §A2 Blocks 4a and 4b entirely.**

Do not build a minimum-stock / new-production chooser. It was the wrong question
to put to a sales manager: two orders wanting more of a product than the pool
holds cannot both be served from it however anybody chooses — the stock belongs
to whoever booked first, because that booking is already holding it. Offering the
choice invited a manager to "switch" a line and quietly take stock off a rep.

**The line now reports what happened**, one read-only row:

| `custom_fulfilment_mode` | Shown as | Colour |
|---|---|---|
| `From Minimum Stock` | Served from minimum stock | blue |
| `From Production Run` | Claimed from a production run — not made yet | `#1A56A8` |
| anything else | Made to order | deep purple |

First booking takes the shelf, a claim takes the run, the rest is made.

---

## 6. Location capture no longer needs a photo or an approval

**Supersedes `DASHBOARD_UI_SPEC.md` §A3 and `PWA_HANDOFF_MANAGERS.md` §3.7.**

Capturing a customer's or a lead's location is **GPS only** and **verifies
itself**. One write:

```json
{ "custom_latitude": <lat>, "custom_longitude": <lng>,
  "custom_verified_latitude": <lat>, "custom_verified_longitude": <lng>,
  "custom_location_status": "Verified",
  "custom_location_captured_by": "<Sales Person>" }
```

**This applies to sales managers only.**

| Who captures | Photo | Status written | Verified coordinates |
|---|---|---|---|
| Sales manager | not asked | `Verified` | written immediately |
| Sales rep | **required** | `Pending Verification` | written by the manager on approval |

A rep's capture still goes to the manager's queue, because the photograph is the
only evidence the coordinates belong to the shop rather than to wherever the
phone happened to be, and it is a manager who says so. Only a manager's own
capture skips both — routing it into their own inbox would ask them to approve
themselves, and the photo exists solely for that check.

Decide this from the role, in one place, so no screen can forget it and quietly
let a rep self-verify.

**The approvals inbox therefore holds four queues:** proforma release, sites,
customer locations, lead locations. Approve writes `Verified` plus the verified
coordinate pair; reject writes `Not Captured` so the rep captures again.

Records still at `Pending Verification` are legacy. Treat them as captured.

**Sites are unchanged** — still a photo, still a manager approval. A site is
somebody asserting new premises exist, not a pin on a shop already on the books.

**The approvals inbox now holds one queue only: sites.** The proforma credit
release went on 26 Sep 2026. A proforma held on credit unlocks when the GM
approves the order (`shared/fixtures/proforma_release.json`), so there is
nothing left for a sales manager to release.

---

## 7. Approvals, stated in full

This is the part that must not differ between the two applications.

### 7.1 Where each decision lives

| Decision | Where | Never |
|---|---|---|
| Order approval (Sales Order) | **Team Orders only** | not the inbox |
| Lead order approval | **Team Orders only** | not the inbox |
| Proforma held on credit | **released by the GM's approval of the order** (`proforma_release.json`) | no separate release, since 26 Sep 2026 |
| Site verification | Approvals inbox | |
| Over-credit-limit orders | **GM queue** | |
| Customer / lead location | **nowhere — self-verifying** | |

### 7.2 Sales manager approving an order

`custom_po_status` values, unchanged:

```
No PO Yet · Pending Approval · Pending Rate Approval ·
PO Uploaded - Pending Approval · Pending GM Approval ·
PO Approved - Ready for SAP · Rejected
```

Show the rep-facing label, never the stored string (mapping in
`DASHBOARD_UI_SPEC.md` §A1).

**Approve** writes:

```json
{ "custom_po_status": "PO Approved - Ready for SAP", "custom_rate_approved": 1 }
```

**and stamps `custom_rate_approved = 1` on every line.** The per-line stamp is the
only way to tell an approved price from one added afterwards.

**Reject:** `{ "custom_po_status": "Rejected", "custom_rate_approved": 0 }`

### 7.3 Escalation is on the customer's credit limit

**Supersedes `PWA_HANDOFF_MANAGERS.md` §3.4.** The rep-outstanding trigger is
removed — different question, and it was dormant anyway.

```
projected = custom_outstanding_balance + orderTotal
escalates = custom_credit_limit > 0 && projected > custom_credit_limit
```

When it escalates, the sales manager's **Approve** becomes **Send to GM**. The
sales manager may **not** approve an over-limit order to SAP — refused in both
apps' API calls, not only hidden — and once it is `Pending GM Approval` they no
longer decide it at all.

Sending to GM writes `{ "custom_po_status": "Pending GM Approval" }`
(Lead Order: `{ "status": "Pending GM Approval" }`).

**A lead never escalates.** No limit, no trading history — a GM would be deciding
on nothing.

**The rep's commitment — from 24 Sep 2026.** When an order will escalate, the
phone asks the rep what the customer has committed to before it may be sent, and
writes it to `Sales Order.custom_credit_commitment` (optional date:
`custom_credit_commitment_due`). The sales manager and the GM see it on the
order and may comment on it (`Manna Credit Comment`, one document per comment).
When the GM approves, the commitment becomes the rep's `Manna Credit Condition`
— the GM may reword it, not drop it — and it shows on the rep's My Conditions
with the comments beside it. **The whole rule, with cases, is
`shared/fixtures/credit_commitment.json`**; both apps' test suites read it.

**The GM does not push to SAP.** The GM's approval writes
`{ "custom_po_status": "Pending Final Approval", "custom_gm_approved_by": "…",
"custom_gm_approved_on": "…" }` — shown as **Approved by GM** — and locks
nothing. The order is back in the sales manager's queue, whose **Push to SAP**
is the approval in §7.2 (status, `custom_rate_approved`, every line), at the
rates the GM approved. The sales manager cannot reject a GM-approved order; the
GM can withdraw the approval by rejecting until it is pushed. **Nobody may
change a GM-approved order** (26 Sep 2026, `shared/fixtures/order_locked_after_approval.json`
`by_role`): the sales manager pushes it as approved, or the GM withdraws by
rejecting. While an order is at `Pending GM Approval` only the GM may change it;
the rep and the sales manager are locked out from the escalation onwards.

### 7.4 The GM queue

Everything at `Pending GM Approval`. Each card shows the credit picture, which is
the whole reason it arrived:

```
Owes now        ₹1,20,000
This order      ₹  45,000
Would owe       ₹1,65,000
Credit limit    ₹1,50,000
Over by ₹15,000
```

…and the rep's commitment under it. **"Review & decide"** opens the GM's own
review (`/gm/orders/:id` on the dashboard), not the sales manager's: the credit
picture, the commitment and its comments, the lines (editable), and a decision
that approves the credit on the condition — back to the sales manager, not to
SAP. Orders the GM has approved and the sales manager has not yet pushed are
listed under the queue. Until 24 Sep 2026 it opened the sales
manager's review, which offered the GM "Send to GM" on an order already
escalated to them.

The GM's dashboard is this queue and **Follow-up** — no Customers, Team Orders
or Stock (asked for 24 Sep 2026).

**Follow-up (25 Sep 2026)** is where an order goes once the GM has approved it:
every order with `custom_gm_approved_by` set, plus any a condition points at,
sorted rep-has-answered → overdue → waiting for the push → open → closed. Each
shows SAP's order number once pushed, SAP's status, the invoice, the lines, the
condition (close / send back), and one thread: the commitment, the managers'
comments, the approval, the condition, and every answer the rep has given —
the phone writes each answer to `Manna Credit Comment` with `author_role:
"Sales Rep"` as well as to the condition. The sidebar badge counts conditions
at Awaiting Review.

### 7.5 What the GM may do that nobody else may

Two exemptions, both because the GM is who the other rules escalate *to*. An
escalation arriving with no power to change anything is a rubber stamp.

| Rule | Everyone else | GM |
|---|---|---|
| ~~1 pm edit deadline~~ — dropped for everyone 11 Oct 2026; approval alone ends editing | — | — |
| Only the rep or their manager may edit | binding | exempt |
| Rate locked once approved | binding | **exempt** |

So the GM can change lines, quantities, the delivery date, **and the rate** on an
order that is still undecided or with them. Never once it is approved — by the
sales manager to SAP, or by the GM themselves (26 Sep 2026, `by_role`).

A sales manager must **not** inherit either exemption — they are the one whose
approval set the lock.

### 7.6 Lead order approval — restated 3 Dec 2026

Three steps, all required. `shared/fixtures/lead_conversion.json` pins what
each one sends:

1. Convert the Lead to a Customer — unless one exists already: first the
   customer made from this same lead (`Customer.lead_name`), then one with the
   lead's GSTIN. Mark the Lead `Converted`.
2. Raise a Sales Order from its lines, **asking for approved** — the manager
   making this decision would make the same one on a Sales Order; sending it
   back to their own queue asks them to approve it twice. It carries the unit
   (`custom_company`: the rep's, else the approver's; with neither, nothing is
   converted), its company, every line's breakdown, and a delivery date not
   before today. The server (`manna_sap_ready_on_approval`) saves it at
   `Pending Approval` instead when SAP would refuse it — always, for a
   customer this conversion has just made, until the office sets its Manna
   Treads code. Read the saved status back: ask SAP to pick it up only when
   it stayed approved, otherwise tell the manager it waits for approval.
3. Write back: `{ "status": "Approved", "sales_order": "…", "approval_remarks": "…" }`
   (the dashboard writes `Converted`; both read either as approved — see
   `shared/DIVERGENCES.md`).

Blocked until the lead has `custom_address` **and** `custom_sales_route`.
Re-check live at the moment of approval, and refuse a lead order already
approved: a second approval raises a second Sales Order.

**The GST number is optional since 3 Dec 2026** (the user). Unregistered
shops have none and are invoiced B2C; requiring one stranded their orders.
When a lead has no GSTIN, do not look for an existing customer by GSTIN — a
blank filter matches every unregistered customer.

Never show a credit verdict for a lead — order total only.

### 7.7 Route is mandatory before an order

An order cannot be *started* for a customer or lead with no `custom_sales_route`.
Checked before the order screen opens and again at creation. Treat `''`, `'   '`,
`null` and the string `'null'` as no route.

**258 of 620 customers currently have no route.**

---

## 11. Per-line discounts at approval

The sales manager can take a percentage off **any line** of an order they are
reviewing. This must behave identically in the web dashboard — a discount is a
price decision, and the two must not disagree about what a customer is charged.

### Where the numbers live

| | Customer order | Lead order |
|---|---|---|
| Rate before discount | `price_list_rate` | `custom_price_list_rate` |
| Discount | `discount_percentage` | `custom_discount_percentage` |
| Net rate charged | `rate` | `rate` |
| Line value | `amount` | `amount` |

`rate` is **always** the net rate the customer pays, and `amount` is
`qty × rate`. On a customer order also write `discount_amount`
(`price_list_rate − rate`) so ERPNext's own recalculation lands on the same net
rate rather than a rounding step away from it.

### The rules

1. **The discount always comes off the rep's original rate**, never off an
   already-discounted one. Read `price_list_rate` first and fall back to `rate`
   only when it is absent. Discounting the discounted rate turns 10% given
   twice into 19%, and once saved the rep's quoted rate is gone for good.
2. **Write all four fields together.** There are no Server Scripts on this
   site and `Lead Order Item` is a custom table nothing calculates, so nothing
   will reconcile them for you.
3. **Round to paise at every step**, not once at the end, or the lines will not
   add up to the total shown beneath them.
4. **Cap: 50%.** Not a costing limit — a guard against a typo, since `100` in a
   percentage box is an order given away. Above that is a GM conversation.
5. **Once the order is approved, no discount can change** — not by the sales
   manager, not by the GM. `custom_rate_approved = 1`, or
   `custom_po_status = "PO Approved - Ready for SAP"` (customer orders), or
   `status ∈ {Approved, PO Approved - Ready for SAP}` (lead orders). Note a
   lead order has **no** `custom_po_status`: checking only that field reads
   every lead order as still open and would let a discount move after approval
   on exactly the orders that then become real ones.
6. **A rep re-editing a pending order must not silently lose the discount.**
   The child table is replaced, not merged, and the rep's editor rebuilds each
   line from the rate per kg they typed. Re-apply the stored *percentage* to
   the incoming line — not the old net rate, which would be a number nobody
   chose if the rep has changed what they quoted.
7. **Converting an approved lead order carries the discount across**, changing
   fields on the way (custom pair → standard pair). Dropped, the customer is
   invoiced the full rate at the exact moment the discount starts to mean
   money.

### What to show

Both totals, never one: **before discount**, **discount**, **after discount**.
The manager is deciding two things at once — whether the customer can carry
this, and what the business is giving away to win it — and a single figure
answers only the first. Keep the full price visible beside the discounted one
on each line too.

**The credit limit is checked against the discounted total**, since that is
what the customer will actually owe. Escalating on the full price would send
orders to the GM over a figure nobody is going to be billed.

Arithmetic and its tests: `lib/core/discount.dart`, `test/discount_test.dart`.

---

## 8. Completion, unchanged

`complete ⟺ custom_production_status == "Dispatched"`. Derived, never stored.
Name the state rather than only ticking it — "Ready" and "In Production" are both
"not complete" and someone chasing an order needs to know which.

---

## 9. Known-wrong, current

- **Dispatch is not built.** Batch quantities change only by hand in Desk, so
  every shelf figure is as fresh as the last manual edit.
- **99 of 164 pools read below minimum**, and 19 read zero on the shelf. Correct
  as to what ERPNext says; whether ERPNext is right is a separate question.
- **`BLACK PEARL 160 RTS 99`** batch `MSB-00030` reads 0 — known bad.
- **Production stage lists are still placeholders.** Hold them as data.
- **Credit limits and outstanding balances are all zero** on all 620 customers,
  so nothing will escalate to the GM until those are populated. Nothing in
  either app writes them.
- `Combined Order.status` is never advanced past `Draft` by the mobile app.
- Team Orders still lists grouped orders individually rather than collapsing
  them the way the rep's list does.

---

## 10. Source of truth

| Concern | File |
|---|---|
| Split arithmetic, order placing | `lib/screens/orders/order_screen.dart` (`_poolShare`) |
| Split display to the rep | `lib/screens/orders/product_row.dart` |
| Pool + run arithmetic | `lib/models/min_stock.dart` |
| Booking, claiming, receiving a run | `lib/services/stock_service.dart` |
| Stage sequences and roll-up | `lib/core/production_stages.dart`, `Api.rollUpStage` |
| Quality/pattern parsing | `lib/core/item_naming.dart` |
| GM exemptions, sign-off checks | `lib/core/order_rules.dart` |
| Per-line discounts | `lib/core/discount.dart`, `Api.setLineDiscount` |
| Production stock screen | `lib/screens/production/production_stock_screen.dart` |
| Two-track stages | `lib/screens/production/production_order_detail_screen.dart` |

The tests state the rules more plainly than the code:
`test/production_run_claim_test.dart`, `test/production_stock_test.dart`,
`test/item_naming_test.dart`, `test/gm_rules_test.dart`,
`test/production_stages_test.dart`, `test/widget_test.dart`,
`test/discount_test.dart`.

---

## 11. Shop locations: capturing, correcting, and the punch-in radius

Added 7 September 2026, after S.N Agencies Karunagapally was found carrying a
verified pin **15.8 km** from the shop. The rep standing at the counter was
refused every visit, and there was no way back — see below.

**The radius is 2 km, not 100 m.** Several comments and two pieces of screen
text said 100 m; they were wrong and have been corrected. The figure lives in
`app/lib/core/proximity.dart` (`kPunchInRadiusMetres`).

**`Customer Site` fields are NOT `custom_`-prefixed.** Customer and Lead are
standard doctypes carrying custom additions, so theirs are. `Customer Site` is
a custom doctype of our own and its fields are named plainly: `latitude`,
`verified_latitude`, `location_status`, `captured_by`, `banner_photo`. The
dashboard was writing the prefixed names when approving a site, which wrote
fields that do not exist — the approval landed nowhere and the site never
became punchable. Use `CUSTOMER_SITE_FIELD`.

**A self-verifying capture may correct a pin but may not relocate one.** Any
capture that writes the verified pair with nobody checking it — a manager on
the phone, anything on the dashboard — is refused if it would move an existing
pin further than the punch-in radius. Below that nothing breaks; above it the
shop stops being punchable from where it actually stands.

Pinned by `shared/fixtures/capture.json`, implemented in
`app/lib/core/capture_rules.dart` and `client/src/domain/capture.ts`. **Change
the fixture and both files together.**

**A rep's capture is never refused on distance.** It lands as
`Pending Verification` and a human sees it before it counts. Refusing it is
exactly what made the original bug permanent: the rep's capture button is
disabled once a location is on record, and the manager's queue only lists
captures already awaiting a decision, so a `Verified` record with a wrong pin
appeared to nobody and could be corrected by no one. The phone now offers
"Location wrong? Re-capture" on the customer and lead screens and inside the
"too far to punch in" dialog; it clears the stale verified pair, without which
the correction would change nothing.

## Credit-period requests (16 Nov 2026)

A customer asks, through their rep, for a different credit period: the SAP
payment term on their Manna Treads account (`OCRD.GroupNum`). The rep asks
on the customer's screen on the phone; the decision is on both the phone and
the dashboard (`/credit-periods`).

- **Up to 30 days:** the rep's team manager approves or rejects it, then
  pushes it to SAP. No GM.
- **31 to 40 days:** the manager may only escalate it to the GM (or reject
  it). The GM approves or rejects it, and pushes it.
- **Over 40 days:** not offered, and refused by the server.
- The GM may decide any open request and is the manager of a rep with no team.

"Push" marks the request `Sending to SAP` and raises the credit sync's flag;
the sync changes the term in SAP and the request becomes `In SAP` by itself,
or goes back to `Approved` with SAP's error. The payment term only, never the
credit limit. The terms offered are SAP's own, copied by the credit sync.

Enforced by the `manna_credit_period_request` Server Script
(`app/server/credit_period_request.py`); pinned by
`shared/fixtures/credit_period_request.json`, implemented for the buttons in
`app/lib/core/credit_period_request.dart` and
`client/src/domain/creditPeriodRequest.ts`. **Change the fixture and every
implementation together** — the script, both apps and the sync's
`Get-TermPushPlan` all test against it.

## Temporary credit extensions (16 Nov 2026)

A separate workflow beside order approval, which is unchanged. On an order
waiting for approval that takes its customer past the SAP credit limit, a rep
or manager asks; the manager approves a temporary additional credit within
their authority (Manna Credit Extension Settings) with a payment commitment of
at most 10 days, which pushes it to SAP; SAP payments decide Paid or Payment
Commitment Overdue, which goes to the GM. Dashboard `/credit-extensions`,
phone "Temporary Credit". Enforced by `manna_credit_extension`
(`app/server/credit_extension.py`); pinned by
`shared/fixtures/credit_extension.json`; the SAP job is
`sap-credit-sync/Sync-CreditExtensions.ps1`. Full account and report:
`docs/TEMPORARY_CREDIT_EXTENSION.md`.


### Added 17 Nov 2026

- **Manager cap.** A manager may approve at most 2 extensions for one customer
  in any 90 days (Settings `manager_cap_count` / `manager_cap_days`); past
  that the request goes to the GM, and an approval asked before the cap
  filled is refused after it. GM approvals do not count.
- **Each manager's authority.** The Settings' `authorities` table holds a
  figure per manager; a manager without a row has `manager_max_amount`. A
  row of 0 means none. The GM sets both on the dashboard ("Approval
  authority" on `/credit-extensions`); the phone only shows them. Every
  change is in the Settings' version history.
- **Escalation no longer waits on the SAP job.** The Scheduler Server Script
  `manna_credit_extension_watch` (`app/server/credit_extension_watch.py`,
  09:00 daily) takes any `Active` extension past its commitment date to
  `Payment Commitment Overdue`, marked `overdue_unchecked`, and notifies the
  manager and the GM. The job's next payment count settles it: Paid after
  all, or the commitment missed. It also tells the GM when the job has not
  run for six hours while extensions wait on it.
- **Notifications are shown.** Both apps list this login's extension
  notifications (`action: alerts`, `seen`) — they were written to Frappe's
  Notification Log, which neither app read.
- **On the order.** The order page in both apps shows any extension asked on
  that order (`action: list, sales_order`).

## Payment commitments: the 10-day ladder (17 Nov 2026)

Overdue more than 30 days past terms, or over the credit limit, now needs a
**payment commitment of up to 10 days** with the approval. The Manager gives it
within their authority; otherwise the GM decides. Overdue 1–30 days is an
ordinary approval. A missed commitment sends the customer's orders to the GM
until the overdue is cleared. The server decides the route (`action: route`),
and both apps pass `overLimit = route === 'gm'` to `orderActions`.
`manna_payment_commitment_order` refuses an approval without its commitment.
This replaces the temporary credit extension's request flow, and SAP credit
limits are no longer changed. Team Orders shows the new stages in both apps,
and `/payment-commitments` holds the history. Rule:
`shared/fixtures/payment_commitment.json`. Full account:
`docs/PAYMENT_COMMITMENT.md`.

### Only the GM may decide it: straight to the GM (17 Nov 2026)

An order whose route is `gm` (over the limit beyond the team Manager's
authority, the Manager's cap of commitments reached, or a missed commitment
not cleared) goes straight to 'Pending GM Approval' when it is raised. The
Sales Order backstop does it, so both apps get it without a change of their
own, and the Manager and the GM are notified ("Sent to GM: ..."). The
Manager still sees the order, with the reason and the figures, and writes a
**Note for GM** (a comment on the order's thread: the dashboard's own box
under the alert, the phone's thread box relabelled). Orders already waiting
on the Manager before this keep Send to GM.

### The GM may approve and push in one step (17 Nov 2026)

The user changed the 24 Sep 2026 rule ("the GM approves, the sales manager
pushes"). `orderActions` gains `gmPush` (`credit_commitment.json`,
`gm_push`): wherever the GM may decide an order, including one they already
approved, they may also **Approve & Push to SAP**. That writes 'PO Approved -
Ready for SAP', locks the rates, stamps the GM's approval and asks for the
order sync, the same as the Manager's push. The GM's plain Approve still
hands the order back to the Manager. Both apps; decision `gmPush` on the
dashboard, `push: true` on the phone's `gm_approve` outbox kind.

### With the GM, but no longer the GM's: the Manager may approve (2 Dec 2026)

An order at 'Pending GM Approval' whose route is no longer `gm` (SAP's
figures cleared since, or an old build escalated it on the pre-17-Nov rule)
gives the Manager **Approve & Push to SAP** again, with a commitment when the
route is `manager_commitment`. Only approve: rejecting what was escalated
stays the GM's. Until the route has answered, an order with the GM stays the
GM's. `credit_commitment.json` pins it; the Sales Order backstop already
allowed it (it judges the route, not the status). Both apps. SAL-ORD-2026-00189
(Rollex) was escalated at 12:51 while within the limit and 26 days past terms.

## Vulcanizing solution: litres as the line's weight (20 Nov 2026)

`custom_total_weight` is a line's quantity in SAP's unit: kilos for tread
rubber and gum, **litres for solution** (cans x tin size). The dashboard has
written litres on a line it edits since `orderLineValues`; the phone wrote 0,
so the order sync refused every solution order the phone took
(SAL-ORD-2026-00162, 6 x 30 L). The phone now writes the litres too.

Solution is still priced by the can: its `custom_rate_per_kg` is a rate per
can, qty is the cans, and amount is cans x rate. Three readers that took the
field for kilos now say so for solution (`client/src/domain/solutionLine.ts`):

- the dashboard's approval keeps a solution line's rate per can, where the
  tread formula `ratePerKg x weight / qty` would multiply it by the tin size;
- the GM's and Manager's rate-edit previews total it as cans x rate;
- screens label its weight `L`, not `kg`.

The phone writes the category as 'Vulcanizing Solution', not 'VS'. Both
proformas now read either as solution (`isSolutionCategory`, both apps;
`shared/fixtures/proforma_columns.json` pins the phone's label at 180 L).

Not changed: the `manna_sales_targets` Server Script counts a Tonnes target as
`custom_total_weight` / 1000, so invoiced solution litres now count as kilos
there (dashboard-edited lines already did). Pick lists: the
`manna_pick_list_submit` Server Script still gives a solution line 0 kg, which
the sync refuses.

## Vulcanizing solution takes SAP's price, per can (20 Nov 2026)

Manna Treads' SAP has priced solution since 14 Nov 2026 (Price List 01, per
LITRE, GST-inclusive: 181/L for the 30 L packs, 191/L for the 10 L), and
`manna_customer_rates` returns it like any other item. The phone priced only
per-kg items from SAP, so solution stayed typed by hand. Now (the user,
20 Nov 2026) a solution line takes SAP's rate x the tin size as its price per
can - Manna 30 is 5,430 a can at list - in a locked box, as tread rubber is;
a dealer's own SAP price wins where there is one (`sapRateFactor`,
`SapRate.scaled`). A kept draft does the same when it is sent (`'k'` in
`sapPending`). A solution item SAP has no price for is hidden from a Treads
order screen, as tread rubber is, which takes the old I-14068/I-14069 off it
(`shared/fixtures/sap_catalogue_visibility.json`).

The six SAP solution codes (SM/SR/SV 010001 and 030001) were added to ERPNext
that day. The dashboard does not take SAP prices at all, so nothing changes
there.

## Sent to SAP, who approved it, and SAP's numbers (26 Nov 2026)

The user asked that every Sales Order, once approved and pushed, always say
so wherever it is listed or opened, on the phone and the dashboard: **Sent to
SAP**, **GM Approved** or **Manager Approved**, and SAP's order number. One
rule, `sapSent` (`client/src/domain/sapSent.ts`, `app/lib/core/sap_sent.dart`),
pinned by `shared/fixtures/sap_sent.json`:

- **Sent to SAP** only once SAP has written a number back:
  `custom_mt_sales_order` (Manna Treads, PASS M) or `custom_sap_sales_order`
  (Hi-Tech). An approved order with neither reads **Waiting for SAP** — the
  push button only asks the order sync, it does not prove SAP got it.
- **GM Approved** when an approved order carries `custom_gm_approved_by`
  (the GM's approve or approve-and-push stamps it, the manager's push keeps
  it); otherwise **Manager Approved**. No other status claims an approver —
  an order the sync sent early was approved by nobody.
- Both numbers when both companies hold the order: "Manna Treads SO 591 ·
  Hi-Tech SO 599".

No new ERPNext field: all three already existed. Drawn by `SapSentLine`
(dashboard: Team Orders, the order page, the GM's order and follow-up pages)
and `SapSentChips` (phone: My Orders, the order page, Team Orders, the
manager's review). The phone's My Orders and Team Orders queries now also
fetch `custom_mt_sales_order` and `custom_gm_approved_by`.

### Telling the managers and the GM (26 Nov 2026)

The user then asked for a notification when an order reaches SAP — **for now
the sales managers and the GM only; reps are not told.** There was no push
service then (no Firebase, no notification plugin on the phone) and the
dashboard's bell reads a `Sales Notification` doctype that does not exist on
the site, so each device works the news out itself, like `stage_watch`:
`sapSentNews` (fixture `news` in `sap_sent.json`) compares the orders changed
in the last week with the ones this device has already seen in SAP. The first
look on a device only takes the baseline.

- **Dashboard** (`useSapSentWatch`, mounted in `AppShell`): every minute while
  a tab is open, for the GM (every order) and anyone who opens Team Orders
  (their team). News goes into the bell (kept in localStorage per user, ids
  `local:`), as a toast, and as a desktop notification once the user turns
  that on from the bell.
- **Phone** (`SapSentNewsCard` on home, managers and the GM): a green card
  listing the orders sent since the last look, until cleared. In-app only.
  Push to a closed phone exists since 2 Dec 2026 for a new order
  (`docs/PUSH_NOTIFICATIONS.md`: Firebase on the phone, the Cloudflare relay,
  `Manna Push Device`); nothing sends this news through it yet.

## Correcting a rate at review: on the phone too (3 Dec 2026)

The dashboard lets the sales manager and the GM correct a line's rate on the
order they are deciding (`rateEditable`, `decideSalesOrder`): any line whose
rate is not yet approved, and for the GM any line (§7.5), typed as the rate
per kg (per can for solution) and saved with the decision. Since 3 Dec 2026
the phone's order review does the same, on the user's instruction that both
may correct any line's rate there, SAP-priced lines included
(`lineRateEditable` and `applyRateEdits` in `lib/core/order_rules.dart`,
pinned in `order_rules_test.dart`):

- The unit rate is the rate per kg × weight ÷ qty for tread rubber, and the
  rate itself for solution (per can); the amount is qty × unit rate.
- Corrections are applied to the lines as stored when the decision is sent,
  and only to lines the deciding role may still change.
- Only an approval stamps `custom_rate_approved = 1` on the lines. The GM's
  approval back to the manager writes the corrected rates without the stamp;
  a sales manager pushing an order the GM already approved goes at the GM's
  figures, not their own.

The rep's order form is unchanged: SAP's price stays locked for the rep.
Nothing about who may approve what changed.


## The GM's approval is the push to SAP (7 Dec 2026)

The user, after SAL-ORD-2026-00195 was approved by the GM on 3 Dec and sat
out of SAP until the Manager pushed it on 7 Dec: once the GM or the Manager
has approved, the order goes to SAP whatever happens. This replaces "the GM
approves, the sales manager pushes" (24 Sep) and the two-button choice of
17 Nov above.

- `orderActions` never offers `gmApprove` (`credit_commitment.json`,
  `gm_approve` false everywhere); the GM's one approval is `gmPush`:
  `PO Approved - Ready for SAP`, rates locked, the order sync asked for.
- The dashboard's `decideOrder` takes a `gmApprove` as `gmPush`; the phone's
  `gm_approve` outbox kind always pushes, with or without `push: true`, so a
  write a phone kept before this goes to SAP too.
- The Server Script `manna_sap_ready_on_approval` saves any step into
  `Pending Final Approval` as `PO Approved - Ready for SAP`, locks the rates
  and raises the order sync flag. That is what covers a build still offering
  "Approve (back to the manager)".
- An order already at `Pending Final Approval` is unchanged: the Manager's
  Push to SAP, the GM's Push to SAP, or the GM's Withdraw.

## Product search: one rule, every search box (12 Dec 2026)

The user: whatever product is searched, however it is typed, it must come
up. Until now only the phone's order screen had a forgiving search; the
dashboard and the phone's stock and product-sales lists matched what was
typed as one piece, so "bp", "silver ajax", "platnum" or "polygold" (the
items are spelt POLYCOLD) found nothing.

- **The rule is shared** and held by `shared/fixtures/product_search.json`:
  `app/lib/core/product_search.dart` and `client/src/domain/productSearch.ts`
  both run its cases. Five levels, strictest first, and a list shows only
  what the strictest level found: exact words and whole numbers, then parts
  of them, then the search with its spaces dropped, then one or two letters
  wrong. Numbers are never guessed at — 34*14 is not 34*12.
- **Used by** the phone's order screen, Add products, stock list and the
  GM's product sales; the dashboard's item picker, Take order, Products and
  Stock.
- **Past the filters.** On the order screen, the item picker and Take
  order, a search that the category or stock filter leaves empty searches
  everything instead and says so. Never past the SAP catalogue rule
  (`sap_catalogue_visibility.json`): an item that hides cannot be ordered.
  The stock lists keep their filters, as a filter there is the question.
- A new short form goes in the fixture's `short_forms` and both copies.
