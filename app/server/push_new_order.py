# Frappe Server Script
#   Name            : manna_push_new_order
#   Script Type     : DocType Event
#   Reference DocType: Sales Order
#   DocType Event   : After Insert
#
# Rings the phones of the rep's sales manager and of the GM when a rep raises
# an order (2 Dec 2026, the user: "the manager and GM, when an order comes,
# show a notification through Firebase").
#
# The order's rep (custom_sales_person) gives the team (Sales Person
# .custom_team_manager). That team's managers are the Users whose
# custom_managed_team is that team, and - as everywhere else in this app - the
# user of a Sales Person in that team whose name starts with the team token.
# The GM is every enabled User with custom_is_general_manager. The person who
# raised the order is not rung for it.
#
# A Demo-team order (the demo logins on the live site), or one for a
# "DEMO - " customer, rings its own team's manager only, never the GM.
#
# Sending goes through the relay in Cloudflare (client/functions/push/send.js),
# because signing the Google token FCM needs is out of reach of safe_exec. The
# relay answers with the tokens Firebase says are gone; those rows are deleted.
#
# NOTHING here may fail the order: every step is inside one try, and a failure
# lands in Error Log and Manna Push Settings.last_result.
#
# safe_exec: no def calling another def, and a def cannot see `doc`.

WAITING = ["Pending Approval", "PO Uploaded - Pending Approval", "Pending Rate Approval", "Pending GM Approval"]
SETTINGS = "Manna Push Settings"

try:
    rep = (doc.get("custom_sales_person") or "").strip()
    status = doc.get("custom_po_status") or ""
    enabled = frappe.utils.cint(frappe.db.get_single_value(SETTINGS, "enabled"))
    url = (frappe.db.get_single_value(SETTINGS, "relay_url") or "").strip()
    secret = (frappe.db.get_single_value(SETTINGS, "relay_secret") or "").strip()

    if enabled and url and secret and rep and status in WAITING and doc.docstatus == 0:
        raiser = frappe.session.user
        team = (frappe.db.get_value("Sales Person", rep, "custom_team_manager") or "").strip()
        customer_name = doc.get("customer_name") or doc.get("customer") or ""
        demo = team.lower() == "demo" or customer_name.upper().startswith("DEMO - ")

        users = []
        if team:
            users += frappe.get_all("User", filters={"custom_managed_team": team, "enabled": 1}, pluck="name")
            for sp in frappe.get_all("Sales Person", filters={"custom_team_manager": team, "is_group": 0},
                                     fields=["name", "custom_user"], limit_page_length=0):
                if sp.custom_user and (sp.name or "").strip().lower().startswith(team.lower()):
                    users.append(sp.custom_user)
        if not demo:
            users += frappe.get_all("User", filters={"custom_is_general_manager": 1, "enabled": 1}, pluck="name")

        wanted = []
        for u in users:
            if u and u != raiser and u not in wanted:
                wanted.append(u)

        devices = []
        if wanted:
            devices = frappe.get_all("Manna Push Device", filters={"user": ["in", wanted]},
                                     fields=["name", "token"], limit_page_length=0)

        if devices:
            try:
                amount = frappe.utils.fmt_money(doc.get("rounded_total") or doc.get("grand_total") or 0,
                                                precision=0, currency="INR")
            except Exception:
                amount = "Rs %s" % frappe.utils.flt(doc.get("grand_total"), 0)
            body = {
                "tokens": [d.token for d in devices],
                "title": "New order %s" % doc.name,
                "body": "%s · %s · %s" % (customer_name, amount, rep),
                "data": {"kind": "new_order", "order": doc.name},
                "tag": doc.name,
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
            frappe.db.set_value(SETTINGS, SETTINGS, "last_result", "%s %s: sent %s, gone %s, failed %s" % (
                frappe.utils.now(), doc.name, res.get("sent", "?"), len(dead), res.get("failed", "?")))
except Exception as e:
    detail = "%s" % e
    resp = frappe.flags.integration_request
    if resp is not None:
        try:
            detail = "%s\n\nRelay said: %s" % (detail, resp.text[:1000])
        except Exception:
            pass
    frappe.log_error(title="manna_push_new_order %s" % doc.name, message=detail)
