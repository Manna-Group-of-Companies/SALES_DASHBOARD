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
