# Frappe Server Script
#   Name          : manna_push_register
#   Script Type   : API
#   API Method    : manna_push_register
#   Args (POST)   : action  register | unregister
#                   token   the phone's Firebase Cloud Messaging token
#                   platform, app_version (register only, both optional)
#
# The phone tells ERPNext where to ring it (2 Dec 2026). The app registers
# a sales manager, the GM and, from 12 Dec 2026, a rep who can ask for items
# (lib/services/push_service.dart); the dashboard registers the accounts
# staff's browser (platform "web", client/src/push/webPush.ts). Both
# unregister on sign-out, so a handed-on phone stops ringing for its old
# owner. A token belongs to one phone: registering it again under another
# login moves it there.
#
# Needs push_doctypes.json. safe_exec: no frappe.get_roles / parse_json /
# hasattr, and no def calling another def.

DT = "Manna Push Device"
user = frappe.session.user
if not user or user == "Guest":
    frappe.throw("Sign in first.")

action = (frappe.form_dict.get("action") or "register").strip()
token = (frappe.form_dict.get("token") or "").strip()
if len(token) < 20 or len(token) > 512:
    frappe.throw("That is not a Firebase token.")

rows = frappe.get_all(DT, filters={"token": token}, fields=["name", "user"],
                      order_by="modified desc", limit_page_length=0)

if action == "unregister":
    # Only this login's own row: a stale sign-out must not take the phone off
    # someone who has since signed in on it.
    for r in rows:
        if r.user == user:
            frappe.delete_doc(DT, r.name, ignore_permissions=True, force=True)
    frappe.response["message"] = {"ok": True}

elif action == "register":
    platform = (frappe.form_dict.get("platform") or "")[:40]
    version = (frappe.form_dict.get("app_version") or "")[:40]
    now = frappe.utils.now_datetime()
    if rows:
        frappe.db.set_value(DT, rows[0].name, {
            "user": user, "platform": platform, "app_version": version,
            "last_seen": now, "last_error": "",
        }, update_modified=True)
        for r in rows[1:]:
            frappe.delete_doc(DT, r.name, ignore_permissions=True, force=True)
    else:
        frappe.get_doc({
            "doctype": DT, "user": user, "token": token, "platform": platform,
            "app_version": version, "last_seen": now,
        }).insert(ignore_permissions=True)
    frappe.response["message"] = {"ok": True}

else:
    frappe.throw("Unknown action.")
