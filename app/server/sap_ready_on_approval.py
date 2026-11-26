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
# System Manager and Administrator are let through, as by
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
UNIT = "Manna Treads"

if not doc.is_new() and doc.docstatus < 2:
    before = doc.get_doc_before_save()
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
            if probs:
                frappe.throw("Not approved - this order would not go to SAP: " + "; ".join(probs)
                             + ". Fix it, then approve again.")
