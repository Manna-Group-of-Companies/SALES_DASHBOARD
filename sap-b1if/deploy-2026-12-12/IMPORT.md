# Rolls beside the kilos on the three orders (12 Dec 2026)

SAP holds treads in kilos (rolls x the item's weight per roll). The rep orders
rolls. The three orders of the chain now show both: a **Rolls (sales app)**
column (`U_Rolls`) on the lines, filled only on tread lines (PCTR, CTR).

| Document | Company | Who writes the rolls |
|---|---|---|
| Sales order to the customer | Manna Treads | the order sync (PASS M) |
| Purchase order to Hi-Tech | Manna Treads | B1if step 1 |
| Sales order to Manna Treads | Hi-Tech Pretreads | B1if step 2 |

**No other document carries rolls** (the user's decision, 12 Dec 2026): not the
pick list, nor the invoice, goods receipt and delivery B1if step 3 makes. The
field exists on every marketing document's lines - SAP adds a row field to all
of them at once - but it stays empty everywhere else, and hidden until someone
adds it in Form Settings.

The rolls are the app's quantity: loose belts show as a fraction of a roll
(5 rolls + 4 loose belts, 6 to a roll, is 5.667). Orders sent before this
change show no rolls.

## Already done

The field was created on live on 12 Dec 2026 through the Service Layer:
"Rolls (sales app)", Float / Quantity, under **Marketing Documents → Rows**,
in both companies. Nothing else needs adding in SAP.

## To do, on the SAP server

1. **The order sync.** Copy `sap-order-sync/Sync-SapOrders.ps1` over the
   running copy. From its next run, new Manna Treads sales orders carry the
   rolls.
2. **B1if.** Console (`http://127.0.0.1:8080`, B1iadmin) → **Scenarios →
   Import** → `Z.LIVEmannaic (LIVE) - rolls.zip`. It replaces the three
   order-flow packages; only the order package (`Z.LIVEmannaic`) differs, the
   pick and dates packages come back unchanged. Then **Scenarios → Setup**,
   each of the three: the sender is still the live Manna Treads system, the
   steps are ticked, the package is active.

The zip is the 24 Nov live export (`../deploy-2026-11-24/`, rep name first)
with four atoms patched: step 1's query and purchase order, step 2's query and
Hi-Tech order. **If anything was changed in B1if since 24 Nov**, export the
packages again and patch that instead:

    python sap-b1if\packages\patch_rolls.py "<export.zip>"

It writes `<export> - rolls.zip`, changes only those four atoms, and refuses
if it cannot find each one or the package already has the change. To undo,
import `../deploy-2026-11-24/Z.LIVEmannaic (LIVE) - rep.zip`.

Either order of 1 and 2 is safe: a line without rolls gets no `U_Rolls`.

## Check

After the next ERPNext order with a tread line, open Manna Treads' sales order,
its purchase order and Hi-Tech's sales order, and add **Rolls (sales app)** to
the rows with Form Settings (once per user, per document). The column shows
the rolls ordered beside the kilos.

---

# Pick lists made in Hi-Tech's SAP continue too (12 Dec 2026)

Until now B1if's step 3 (pick list → Hi-Tech's invoice to Manna Treads,
Manna Treads' goods receipt and its delivery to the customer) took only the
pick lists the app sends, recognised by Remarks "ERPNext PICK-… - order …".
A pick list keyed in Hi-Tech's SAP was ignored.

Now one made in SAP is taken as well, when it is on a Hi-Tech sales order
B1if made (an order that came from ERPNext). Its reference on all three
documents is **`HT PICK <pick list number>`**, e.g. `HT PICK 14`, in the
place of the ERPNext pick list name. It is also what stops the three being
made twice.

The rules are the same for both kinds of pick list:

- The store ticks **Confirmed** on it once picked; until then nothing happens.
- All its lines on **one** sales order, still open there.
- Batches enough for the kilos; kilos not more than `OVER_PCT` (15%) over
  the released quantity; picked or Actual kg used as before.
- All three documents, or none.

Left alone, as before: a pick list on a Hi-Tech order keyed by hand, and one
whose lines were already invoiced by hand (they are closed).

ERPNext follows the goods by SAP's own document links, so the order's
delivered and invoiced kilos, status and the WhatsApp dispatch message come
through as they do for the app's pick lists. ERPNext has no pick list record
for one made in SAP, so the app's pick list screen does not count what it
picked.

**Before the store starts doing this:** B1if makes Manna Treads' delivery to
the customer. Accounts must then invoice the customer **from that delivery**,
not straight from the sales order as today.

## Import

B1if console → **Scenarios → Import** → `Z.LIVEmannaic (LIVE) - rolls - sap picks.zip`.
It is the rolls zip with one atom changed: the pick package's Hi-Tech query
(`vBIU.Z.LIVEmannaicpick/atom1.xsl`). Only `Z.LIVEmannaicpk` should be ticked
for import. Then **Scenarios → Setup**: `Z.LIVEmannaicpk` active, sender the
live Manna Treads system.

If B1if was changed since, export again and patch that:

    python sap-b1if\packages\patch_sap_picks.py "<export.zip>"

To undo, import `Z.LIVEmannaic (LIVE) - rolls.zip` again.

The query was checked offline (182 transform tests) but has not run on SQL
Server yet: after the import, **Monitoring → Message Log** for
`Z.LIVEmannaicpick` should show runs ending "skip: no ERPNext pick list
waiting in Hi-Tech", not a SQL error.

## Check

In Hi-Tech, make a pick list from a Hi-Tech sales order that B1if made
(Customer Ref. No. SAL-ORD-…), enter the picked kilos, tick Confirmed. Within
a minute or two: a Hi-Tech invoice with Customer Ref. No. `HT PICK <number>`,
and in Manna Treads a goods receipt and a delivery with the same reference.
