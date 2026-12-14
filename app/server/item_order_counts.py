# Frappe Server Script
#   Name          : manna_item_order_counts
#   Script Type   : API
#   API Method    : manna_item_order_counts
#   Args (GET)    : none
#
# How often each item has been ordered, for the search boxes to list the
# most-ordered first (14 Dec 2026, the user: "pm" should bring up PCTR MANNA
# BLUE PM 210 130 first - most ordered first). app/lib/core/product_search.dart
# and client/src/domain/productSearch.ts sort a search's matches by this, held
# to shared/fixtures/product_search.json.
#
# Item codes and line counts only: no customer, rep, rate or amount, so any
# signed-in login may read it, a rep included (a rep's own Sales Order list
# would count only their own orders). Orders raised in the last 180 days,
# less cancelled documents and Rejected orders.
#
# safe_exec: frappe.db.sql is read-only here, which is all this needs.

user = frappe.session.user
if not user or user == "Guest":
    frappe.throw("Sign in first.")

since = frappe.utils.add_days(frappe.utils.nowdate(), -180)
rows = frappe.db.sql(
    """
    select soi.item_code, count(*) as n
    from `tabSales Order Item` soi
    join `tabSales Order` so on so.name = soi.parent
    where so.transaction_date >= %s
      and so.docstatus != 2
      and ifnull(so.custom_po_status, '') != 'Rejected'
      and ifnull(soi.item_code, '') != ''
    group by soi.item_code
    """,
    (since,),
    as_dict=True,
)
frappe.response["message"] = {"since": since, "counts": {r.item_code: int(r.n) for r in rows}}
