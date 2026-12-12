# Frappe Server Script
#   Name            : manna_push_production
#   Script Type     : DocType Event
#   Reference DocType: Sales Order
#   DocType Event   : After Save
#
# Rings the production manager's browser when an order reaches the
# Production Queue (12 Dec 2026, the user: when an order the manager approved
# arrives on Ajith's page, show a notification, every time, with a sound).
#
# An order is on the queue once custom_po_status is "PO Approved - Ready for
# SAP" (client/src/domain/productionQueue.ts, inProductionQueue). Approved
# orders stay drafts, so After Save sees the change; it rings only in the save
# that made it, never for the order sync's later saves of the same status.
#
# Who: every enabled User with custom_is_production_manager whose
# custom_production_company is the order's custom_company - the unit their
# queue opens on (Ajith: Manna Treads). The person who approved is not rung.
# Never a "DEMO - " customer's order.
#
# What it says: the order, the rep and the delivery date, never the customer
# (26 Sep 2026, the user: production sees only the orders and the sales user
# who put them, just like in SAP). A tap opens /production.
#
# Sending goes through the relay in Cloudflare (client/functions/push/send.js),
# as push_new_order.py does. NOTHING here may fail the approval: every step is
# inside one try, and a failure lands in Error Log and Manna Push
# Settings.last_result.
#
# safe_exec: no def calling another def, and a def cannot see `doc`.

APPROVED = "PO Approved - Ready for SAP"
SETTINGS = "Manna Push Settings"

try:
    status = doc.get("custom_po_status") or ""
    changed = doc.has_value_changed("custom_po_status")
    unit = (doc.get("custom_company") or "").strip()
    customer_name = doc.get("customer_name") or doc.get("customer") or ""
    enabled = frappe.utils.cint(frappe.db.get_single_value(SETTINGS, "enabled"))
    url = (frappe.db.get_single_value(SETTINGS, "relay_url") or "").strip()
    secret = (frappe.db.get_single_value(SETTINGS, "relay_secret") or "").strip()

    if (enabled and url and secret and changed and status == APPROVED and unit
            and doc.docstatus != 2 and not customer_name.upper().startswith("DEMO - ")):
        actor = frappe.session.user
        users = frappe.get_all("User", filters={"custom_is_production_manager": 1, "enabled": 1,
                                                "custom_production_company": unit}, pluck="name")
        wanted = [u for u in users if u and u != actor]

        devices = []
        if wanted:
            devices = frappe.get_all("Manna Push Device", filters={"user": ["in", wanted]},
                                     fields=["name", "token"], limit_page_length=0)

        if devices:
            rep = (doc.get("custom_sales_person") or "").strip()
            due = doc.get("delivery_date")
            due_text = frappe.utils.formatdate(due, "dd MMM") if due else ""
            parts = [p for p in [rep, ("deliver by %s" % due_text) if due_text else ""] if p]
            body = {
                "tokens": [d.token for d in devices],
                "title": "New order for production: %s" % doc.name,
                "body": " · ".join(parts) or "Approved by the manager",
                "data": {"kind": "approved_order", "order": doc.name},
                "tag": "approved-%s" % doc.name,
                "channel": "new_orders",
                "link": "/production",
            }
            res = frappe.make_post_request(
                url,
                headers={"Content-Type": "application/json", "X-Manna-Push-Secret": secret},
                data=json.dumps(body),
            )
            if not isinstance(res, dict):
                res = {}
            dead = res.get("dead") or []
            for d in devices:
                if d.token in dead:
                    frappe.delete_doc("Manna Push Device", d.name, ignore_permissions=True, force=True)
            frappe.db.set_value(SETTINGS, SETTINGS, "last_result", "%s %s approved: sent %s, gone %s, failed %s" % (
                frappe.utils.now(), doc.name, res.get("sent", "?"), len(dead), res.get("failed", "?")))
except Exception as e:
    detail = "%s" % e
    resp = frappe.flags.integration_request
    if resp is not None:
        try:
            detail = "%s\n\nRelay said: %s" % (detail, resp.text[:1000])
        except Exception:
            pass
    frappe.log_error(title="manna_push_production %s" % doc.name, message=detail)
