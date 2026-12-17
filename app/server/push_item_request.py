# Frappe Server Script
#   Name            : manna_push_item_request
#   Script Type     : DocType Event
#   Reference DocType: Manna Item Request
#   DocType Event   : After Save
#
# Rings whoever an item request now waits on, through Firebase (12 Dec 2026,
# the user):
#   Pending Manager -> the rep's team manager (the GM when the rep has no
#                      team), on the phone;
#   Pending         -> the accounts staff (User.custom_is_accounts_staff),
#                      on the dashboard in their browser and on any phone;
#   With Plant      -> Manna Treads' production manager, the plant
#                      (17 Dec 2026, Share to Plant);
#   Plant Done      -> the accounts staff again: the plant shared it back;
#   Done            -> the rep who asked, with the new SAP item code and
#                      description, and the sales manager who approved it
#                      (17 Dec 2026, the user: the reply goes to the sales
#                      manager, or to the rep with the description);
#   Rejected        -> the rep who asked, with the reason - whether the
#                      manager or accounts rejected it.
# After Save runs on insert too, so a new request rings its manager. Nothing
# rings unless the status changed in this save, and the person who made the
# change is never rung for it.
#
# The team's managers are found as push_new_order.py finds them: Users whose
# custom_managed_team is the team, and the user of a Sales Person in that
# team whose name starts with the team token. The Demo team never rings the
# GM.
#
# Sending goes through the relay in Cloudflare (client/functions/push/send.js),
# as push_new_order.py does; Manna Push Settings holds its address and secret.
# The relay answers with the tokens Firebase says are gone; those rows are
# deleted.
#
# NOTHING here may fail the request: every step is inside one try, and a
# failure lands in Error Log and Manna Push Settings.last_result.
#
# safe_exec: no def calling another def, and a def cannot see `doc`.

SETTINGS = "Manna Push Settings"

try:
    status = doc.get("status") or ""
    changed = doc.has_value_changed("status")
    enabled = frappe.utils.cint(frappe.db.get_single_value(SETTINGS, "enabled"))
    url = (frappe.db.get_single_value(SETTINGS, "relay_url") or "").strip()
    secret = (frappe.db.get_single_value(SETTINGS, "relay_secret") or "").strip()

    if enabled and url and secret and changed and status in ("Pending Manager", "Pending", "With Plant", "Plant Done", "Done", "Rejected"):
        actor = frappe.session.user
        rep = (doc.get("sales_person") or "").strip()
        team = (doc.get("team") or "").strip()
        rep_user = (doc.get("requested_by") or "").strip()
        if not rep_user and rep:
            rep_user = (frappe.db.get_value("Sales Person", rep, "custom_user") or "").strip()

        what = " ".join([p for p in [doc.get("product_line"), doc.get("pattern"), doc.get("size")] if p]) \
            or (doc.get("note") or "")[:80] or doc.name
        rep_name = rep or rep_user

        users = []
        title = ""
        text = ""
        screen = "mine"
        if status == "Pending Manager":
            screen = "approve"
            if team:
                users += frappe.get_all("User", filters={"custom_managed_team": team, "enabled": 1}, pluck="name")
                for sp in frappe.get_all("Sales Person", filters={"custom_team_manager": team, "is_group": 0},
                                         fields=["name", "custom_user"], limit_page_length=0):
                    if sp.custom_user and (sp.name or "").strip().lower().startswith(team.lower()):
                        users.append(sp.custom_user)
            else:
                users += frappe.get_all("User", filters={"custom_is_general_manager": 1, "enabled": 1}, pluck="name")
            title = "Item request from %s" % rep_name
            text = "%s - waiting for your approval" % what
        elif status == "Pending":
            screen = "accounts"
            users += frappe.get_all("User", filters={"custom_is_accounts_staff": 1, "enabled": 1}, pluck="name")
            approver = frappe.db.get_value("User", doc.get("approved_by") or actor, "full_name") or ""
            title = "Item request to create"
            text = "%s, for %s%s" % (what, rep_name, (" - approved by %s" % approver) if approver else "")
        elif status == "With Plant":
            screen = "plant"
            # Manna Treads' plant only, as manna_item_request's is_plant; no demo login.
            users += [u for u in frappe.get_all("User", filters={
                "custom_is_production_manager": 1, "custom_production_company": "Manna Treads", "enabled": 1},
                pluck="name") if not u.startswith("demo.")]
            title = "Item request for the plant"
            text = "%s, for %s - fill in the item form and share it back" % (what, rep_name)
        elif status == "Plant Done":
            screen = "accounts"
            users += frappe.get_all("User", filters={"custom_is_accounts_staff": 1, "enabled": 1}, pluck="name")
            title = "Plant shared back: %s" % doc.name
            text = "%s - create the item in SAP" % (doc.get("plant_item_description") or what)
        elif status == "Done":
            users.append(rep_user)
            users.append((doc.get("approved_by") or "").strip())
            title = "Item created: %s" % (doc.get("item_code") or "")
            text = "%s is in SAP as %s%s - you can order it now" % (
                what, doc.get("item_code") or "",
                (" (%s)" % doc.get("item_description")) if doc.get("item_description") else "")
        else:
            users.append(rep_user)
            title = "Item request rejected"
            text = "%s - %s" % (what, doc.get("reply") or doc.get("manager_note") or "no reason given")

        wanted = []
        for u in users:
            if u and u != actor and u not in wanted:
                wanted.append(u)

        devices = []
        if wanted:
            devices = frappe.get_all("Manna Push Device", filters={"user": ["in", wanted]},
                                     fields=["name", "token"], limit_page_length=0)

        if devices:
            body = {
                "tokens": [d.token for d in devices],
                "title": title,
                "body": text,
                "data": {"kind": "item_request", "request": doc.name, "status": status, "screen": screen},
                "tag": "%s-%s" % (doc.name, status),
                "channel": "item_requests",
                "link": "/item-requests",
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
            frappe.db.set_value(SETTINGS, SETTINGS, "last_result", "%s %s %s: sent %s, gone %s, failed %s" % (
                frappe.utils.now(), doc.name, status, res.get("sent", "?"), len(dead), res.get("failed", "?")))
except Exception as e:
    detail = "%s" % e
    resp = frappe.flags.integration_request
    if resp is not None:
        try:
            detail = "%s\n\nRelay said: %s" % (detail, resp.text[:1000])
        except Exception:
            pass
    frappe.log_error(title="manna_push_item_request %s" % doc.name, message=detail)
