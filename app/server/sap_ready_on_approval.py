# Frappe Server Script
#   Name          : manna_sap_ready_on_approval
#   Script Type   : DocType Event
#   Reference Doc : Sales Order
#   DocType Event : Before Save
#
# An approved order must reach SAP at once (the user, 26 Nov 2026: an approved
# order that does not go to SAP is "a huge issue"). The order sync's PASS M
# refuses a WHOLE order for a reason ERPNext can already see, records it in
# custom_mt_sync_error, and never tries that order again until someone clears
# it - so SAL-ORD-2026-00165 sat approved and out of SAP from 18 to 26 Nov, and
# 00168, 00176 and 00179 behind it. This refuses the approval instead, while
# the manager is looking at the order, with the reason.
#
# Checked on the step INTO 'PO Approved - Ready for SAP' or 'Pending Final
# Approval' of a Manna Treads order SAP does not have yet - never on the
# sync's own writes to an order already approved, which must still be able to
# record their refusals. The reasons are PASS M's (Get-MfOrderPlan and the
# customer-code check in sap-order-sync/Sync-SapOrders.ps1):
#   - the customer has no Manna Treads code (Customer.custom_bp_code);
#   - a line with no item, or the same item on two lines;
#   - a line that is not a roll line with no kilos (custom_total_weight;
#     litres for solution), or a roll line with no rolls;
#   - a line with no price;
# and one PASS M learns only from SAP: an 'I-' item. Those are the September
# ERPNext catalogue, which SAP never had (I-14068 / I-14069, the old solution,
# stopped three orders on 26 Nov 2026).
#
# NOT checked, because only SAP knows: that the customer's name equals SAP's
# CardName, that an item exists in Manna Treads SAP under the same name, the
# bill-to state. Those still surface as the sync's error on the order.
#
# An order RAISED already approved is held, not refused (3 Dec 2026, the
# user's choice). Only a lead order's conversion does that, on either app, and
# it makes the customer in the same breath, so the customer is new and has no
# Manna Treads code until the office creates it in SAP and sets the code.
# Refusing would leave that customer behind with no order, and a phone
# replaying the conversion would try again and again. So the order is saved at
# 'Pending Approval', in the Manager's queue, where PASS M does not look; once
# the code is on the customer the Manager approves it and the check above runs
# as for any order. Until 3 Dec inserts were not looked at, which is how a
# conversion could still sit approved and out of SAP as SAL-ORD-2026-00165
# (LO-00011, converted on a phone) did from 18 to 26 Nov.
#
# Since 7 Dec 2026 it also makes the GM's approval the push: a step into
# 'Pending Final Approval' is saved as 'PO Approved - Ready for SAP' and the
# order sync is asked for - see the end of the script.
#
# System Manager and Administrator are let through the check, as by
# manna_payment_commitment_order: IT can still push an order it knows better
# about. shared/fixtures/sap_ready_on_approval.json pins the rule;
# app/server/test_sap_ready_on_approval.py runs this copy of it.

# ---- rule: shared/fixtures/sap_ready_on_approval.json ----

def problems_of(customer_code, lines):
    # Why PASS M would refuse this order, in line order; [] when it would not.
    # Self-contained: in a Server Script a def sees neither another def nor a
    # name set outside it, so every text is written here.
    out = []
    if not str(customer_code or "").strip():
        out.append("the customer has no Manna Treads SAP code (the office sets it on the customer)")
    seen = {}
    n = 0
    for it in lines or []:
        n = n + 1
        code = str(it.get("item_code") or "").strip()
        if not code:
            out.append("line " + str(n) + " has no item")
            continue
        key = code.upper()
        if key in seen:
            out.append(code + " is on more than one line - put it on one")
            continue
        seen[key] = 1
        if key.startswith("I-"):
            out.append(code + " (" + str(it.get("item_name") or "").strip() + ") is an old item SAP does not have - use the SAP item instead")
            continue
        cat = str(it.get("custom_product_category") or "").strip().upper()
        rolls = float(it.get("custom_rolls") or 0)
        belts = float(it.get("custom_loose_belts") or 0)
        qty = float(it.get("qty") or 0)
        kg = float(it.get("custom_total_weight") or 0)
        # Test-MfRollLine: a PCTR/CTR line is in rolls, unless it is a tread
        # sold by the kilo (no rolls, no belts, qty = kilos).
        roll_line = cat in ("PCTR", "CTR") and not (rolls <= 0 and belts <= 0 and qty > 0 and abs(qty - kg) < 0.0005)
        if roll_line and qty <= 0:
            out.append(code + " has no rolls")
            continue
        if not roll_line and kg <= 0:
            out.append(code + " has no weight (kilos, or litres for solution)")
            continue
        if float(it.get("amount") or 0) <= 0 and float(it.get("custom_rate_per_kg") or 0) <= 0 and float(it.get("rate") or 0) <= 0:
            out.append(code + " has no price")
    return out

# ---- end rule ----


APPROVED = "PO Approved - Ready for SAP"
FINAL = "Pending Final Approval"
HELD = "Pending Approval"
UNIT = "Manna Treads"

if doc.docstatus < 2:
    # An insert has no saved copy, so its status counts as a step from nothing.
    before = None if doc.is_new() else doc.get_doc_before_save()
    old = ((before.get("custom_po_status") if before else "") or "").strip()
    new = (doc.get("custom_po_status") or "").strip()
    if new != old and new in (APPROVED, FINAL) and (doc.get("custom_company") or "").strip() == UNIT \
            and not str(doc.get("custom_mt_sales_order") or "").strip():
        user = frappe.session.user
        is_sys = user == "Administrator" or bool(frappe.get_all(
            "Has Role", filters={"parent": user, "parenttype": "User", "role": "System Manager"}, limit=1))
        if not is_sys:
            code = frappe.db.get_value("Customer", doc.customer, "custom_bp_code") if doc.customer else ""
            probs = problems_of(code, doc.get("items"))
            if probs and doc.is_new():
                # Held, not refused - see the header. The apps read the saved
                # status back and say so; Desk shows this.
                doc.custom_po_status = HELD
                frappe.msgprint("Raised, but not approved - this order would not go to SAP: " + "; ".join(probs)
                                + ". It waits for approval; approve it once that is fixed.")
            elif probs:
                frappe.throw("Not approved - this order would not go to SAP: " + "; ".join(probs)
                             + ". Fix it, then approve again.")

    # The GM's approval IS the push (7 Dec 2026, the user: "once the GM or the
    # Manager has approved it must go to SAP, whatever happens").
    # SAL-ORD-2026-00195 was approved by the GM on 3 Dec with the button that
    # handed it back to the Manager, and sat at 'Pending Final Approval' and
    # out of SAP for four days until the Manager pushed it. Both apps now send
    # the GM's approval as approved; this is for the builds still on phones
    # that offer the old button, and for anything else that writes the status.
    # Whatever steps into 'Pending Final Approval' is saved approved instead,
    # its rates locked as the push locks them, and the order sync is asked for
    # - an old build does not ask. Any unit: PASS A's gate is the same status.
    # After the check above, so an order SAP would refuse is still refused (or
    # held, and then it is no longer at this status).
    if new != old and (doc.get("custom_po_status") or "").strip() == FINAL:
        doc.custom_po_status = APPROVED
        doc.custom_rate_approved = 1
        for it in doc.get("items") or []:
            it.update({"custom_rate_approved": 1})
        # The approval must stand whether or not the flag lands, so a failure
        # is logged, not raised; the order then waits for a press of Sync.
        try:
            ctl = frappe.get_doc("SAP Order Sync Control")
            ctl.sync_requested = 1
            ctl.sync_requested_by = frappe.session.user
            ctl.save(ignore_permissions=True)
        except Exception:
            frappe.log_error(title="manna_sap_ready_on_approval: could not ask for the order sync")
