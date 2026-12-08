"""manna_sap_ready_on_approval, against the shared fixture and as a save runs it.

SapReadyOnApproval runs the text between '# ---- rule' and '# ---- end rule
----' in sap_ready_on_approval.py, with nothing else in scope - as a Server
Script's def runs, seeing neither another def nor a name set outside it.

WhenItLooks runs the whole script once per save, against a stand-in for the
order and for frappe: which saves it looks at, what it refuses and what it
holds. It covers the decisions, not Frappe; a live save is still the test of
that.

    python app/server/test_sap_ready_on_approval.py
"""

import json
import os
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
FX = json.load(open(os.path.join(HERE, "..", "..", "shared", "fixtures", "sap_ready_on_approval.json"), encoding="utf-8"))
SCRIPT = open(os.path.join(HERE, "sap_ready_on_approval.py"), encoding="utf-8").read()


def load_rule(script):
    text = open(os.path.join(HERE, script), encoding="utf-8").read()
    names = {}
    exec(compile(text[text.index("# ---- rule:"):text.index("# ---- end rule ----")], script, "exec"), names)
    return names


R = load_rule("sap_ready_on_approval.py")


class Refused(Exception):
    pass


class FakeDoc:
    """A Sales Order as the script reads it: fields by get() and by attribute."""

    def __init__(self, fields, new=False, before=None):
        object.__setattr__(self, "_f", dict(fields))
        object.__setattr__(self, "_new", new)
        object.__setattr__(self, "_before", before)
        self._f.setdefault("docstatus", 0)

    def __getattr__(self, name):
        return self._f.get(name)

    def __setattr__(self, name, value):
        self._f[name] = value

    def get(self, name, default=None):
        return self._f.get(name, default)

    def is_new(self):
        return self._new

    def get_doc_before_save(self):
        return None if self._before is None else FakeDoc(self._before)


class FakeFrappe:
    def __init__(self, user, system_manager, codes):
        self.session = types.SimpleNamespace(user=user)
        self.db = types.SimpleNamespace(get_value=self._get_value)
        self.lookups = []
        self.messages = []
        self._system_manager = system_manager
        self._codes = codes
        # The order sync's flag, as the script raises it.
        self.sync_down = False
        self.logged = []
        self.control = types.SimpleNamespace(sync_requested=0, sync_requested_by="", saved=0)
        self.control.save = lambda ignore_permissions=False: setattr(self.control, "saved", self.control.saved + 1)

    def get_all(self, doctype, filters=None, limit=None):
        assert doctype == "Has Role", doctype
        return [{"name": "row"}] if self._system_manager and filters.get("role") == "System Manager" else []

    def _get_value(self, doctype, name, field):
        self.lookups.append((doctype, name, field))
        return self._codes.get(name, "")

    def get_doc(self, name):
        assert name == "SAP Order Sync Control", name
        if self.sync_down:
            raise RuntimeError("the control could not be read")
        return self.control

    def log_error(self, title=None):
        self.logged.append(title)

    def throw(self, msg):
        raise Refused(msg)

    def msgprint(self, msg):
        self.messages.append(msg)


APPROVED = "PO Approved - Ready for SAP"
FINAL = "Pending Final Approval"
WAITING = "Pending Approval"
NO_CODE = "the customer has no Manna Treads SAP code (the office sets it on the customer)"

# A line PASS M takes (LO-00012's second line): one roll of hot rubber, 30 kg.
ROLL = {"item_code": "HMD001160", "item_name": "HOT MANNA DOUBLE BLUE 40 15 (BLACK PEARL)",
        "custom_product_category": "CTR", "custom_rolls": 1, "custom_loose_belts": 0, "qty": 1,
        "custom_total_weight": 30, "custom_rate_per_kg": 313, "rate": 9390, "amount": 9390}


def order(**fields):
    base = {"name": "SAL-ORD-2026-00191", "customer": "Sunrise Tyres", "custom_company": "Manna Treads",
            "custom_po_status": APPROVED, "items": [dict(ROLL)]}
    base.update(fields)
    return base


def save(fields, new=False, before=None, user="pareeth@mannarubber.com", system_manager=False, codes=None,
         sync_down=False):
    doc = FakeDoc(fields, new=new, before=before)
    fr = FakeFrappe(user, system_manager, codes or {})
    fr.sync_down = sync_down
    exec(compile(SCRIPT, "sap_ready_on_approval.py", "exec"), {"doc": doc, "frappe": fr})
    return doc, fr


class SapReadyOnApproval(unittest.TestCase):
    def test_cases(self):
        for c in FX["cases"]:
            with self.subTest(c["why"]):
                self.assertEqual(R["problems_of"](c["customer_code"], c["lines"]), c["expect"])

    def test_the_rule_needs_nothing_from_outside_its_def(self):
        # The def is all the rule block holds: anything else it defined would be
        # invisible to the def once it runs as a Server Script.
        self.assertEqual(sorted(k for k in R if not k.startswith("__")), ["problems_of"])


class WhenItLooks(unittest.TestCase):
    # ---- raised already approved: a lead order's conversion, on either app ----

    def test_a_converted_lead_whose_new_customer_has_no_sap_code_waits_in_the_managers_queue(self):
        # LO-00011 became SAL-ORD-2026-00165 this way on 18 Nov and sat approved
        # and out of SAP for eight days. Held, it is saved and stays out of SAP.
        doc, fr = save(order(), new=True)
        self.assertEqual(doc.custom_po_status, WAITING)
        self.assertEqual(len(fr.messages), 1)
        self.assertIn(NO_CODE, fr.messages[0])

    def test_a_held_order_is_not_refused_so_the_conversion_is_never_left_half_done(self):
        # A refusal here would leave the customer the conversion has just made
        # with no order behind it, and a phone replaying it would try again.
        try:
            save(order(), new=True)
        except Refused as e:  # pragma: no cover - the failure being guarded
            self.fail("refused instead of held: %s" % e)

    def test_a_held_order_names_every_reason_at_once_customer_first(self):
        gum = {"item_code": "BG000025", "custom_product_category": "Bonding Gum", "qty": 25,
               "custom_total_weight": 0, "amount": 6250}
        doc, fr = save(order(items=[dict(ROLL), gum]), new=True)
        self.assertEqual(doc.custom_po_status, WAITING)
        self.assertIn(NO_CODE + "; BG000025 has no weight", fr.messages[0])

    def test_a_converted_lead_sap_would_take_stays_approved(self):
        # A lead order whose shop is already a coded customer (the phone reuses
        # one with the same GSTIN) goes to SAP as approved, untouched.
        doc, fr = save(order(), new=True, codes={"Sunrise Tyres": "C-1801"})
        self.assertEqual(doc.custom_po_status, APPROVED)
        self.assertEqual(fr.messages, [])

    def test_an_order_raised_at_final_approval_that_sap_would_refuse_is_held_too(self):
        old_solution = {"item_code": "I-14068", "item_name": "RUBBER VULCANISING SOLUTION 30LTR",
                        "custom_product_category": "Vulcanizing Solution", "qty": 1,
                        "custom_total_weight": 30, "amount": 5430}
        doc, fr = save(order(custom_po_status=FINAL, items=[old_solution]), new=True,
                       codes={"Sunrise Tyres": "C-1801"})
        self.assertEqual(doc.custom_po_status, WAITING)
        self.assertIn("I-14068 (RUBBER VULCANISING SOLUTION 30LTR) is an old item", fr.messages[0])

    def test_an_order_raised_for_approval_is_not_looked_at(self):
        # Every rep's order is raised this way; nothing is asked of SAP yet.
        doc, fr = save(order(custom_po_status=WAITING), new=True)
        self.assertEqual(doc.custom_po_status, WAITING)
        self.assertEqual((fr.lookups, fr.messages), ([], []))

    def test_it_may_still_raise_an_order_it_knows_better_about(self):
        for user, sm in (("integration@mannarubber.com", True), ("Administrator", False)):
            with self.subTest(user):
                doc, fr = save(order(), new=True, user=user, system_manager=sm)
                self.assertEqual(doc.custom_po_status, APPROVED)
                self.assertEqual(fr.lookups, [])

    # ---- the step into approval of an order already saved ----

    def test_approving_an_order_sap_would_turn_away_is_refused_with_the_reason(self):
        with self.assertRaises(Refused) as e:
            save(order(), before={"custom_po_status": WAITING})
        self.assertEqual(str(e.exception), "Not approved - this order would not go to SAP: " + NO_CODE
                         + ". Fix it, then approve again.")

    def test_approving_a_held_order_once_the_office_has_set_the_code_goes_through(self):
        doc, fr = save(order(), before={"custom_po_status": WAITING}, codes={"Sunrise Tyres": "C-1801"})
        self.assertEqual(doc.custom_po_status, APPROVED)
        self.assertEqual(fr.messages, [])

    def test_the_gms_approval_of_an_order_sap_would_turn_away_is_refused_too(self):
        with self.assertRaises(Refused):
            save(order(custom_po_status=FINAL), before={"custom_po_status": "Pending GM Approval"})

    def test_the_syncs_own_writes_to_an_approved_order_are_never_refused(self):
        # PASS M records its refusals on orders already approved; those saves
        # must land, or the refusal is lost.
        doc, fr = save(order(custom_mt_sync_error="The customer has no Manna Treads customer code"),
                       before={"custom_po_status": APPROVED})
        self.assertEqual(doc.custom_po_status, APPROVED)
        self.assertEqual(fr.lookups, [])

    # ---- the GM's approval is the push (7 Dec 2026) ----

    def test_the_gms_approval_is_saved_approved_with_its_rates_locked_and_sap_is_asked(self):
        # SAL-ORD-2026-00195: approved by the GM on 3 Dec, it sat at Pending
        # Final Approval and out of SAP until the Manager pushed it on 7 Dec.
        doc, fr = save(order(custom_po_status=FINAL), before={"custom_po_status": "Pending GM Approval"},
                       user="gm@mannarubber.com", codes={"Sunrise Tyres": "C-1801"})
        self.assertEqual(doc.custom_po_status, APPROVED)
        self.assertEqual(doc.custom_rate_approved, 1)
        self.assertEqual([it["custom_rate_approved"] for it in doc.items], [1])
        self.assertEqual((fr.control.sync_requested, fr.control.sync_requested_by, fr.control.saved),
                         (1, "gm@mannarubber.com", 1))

    def test_the_gms_approval_stands_when_sap_could_not_be_asked(self):
        doc, fr = save(order(custom_po_status=FINAL), before={"custom_po_status": "Pending GM Approval"},
                       codes={"Sunrise Tyres": "C-1801"}, sync_down=True)
        self.assertEqual(doc.custom_po_status, APPROVED)
        self.assertEqual(len(fr.logged), 1)

    def test_another_units_gm_approval_is_the_push_too(self):
        # PASS A takes the same status; no unit's order waits for a second push.
        doc, fr = save(order(custom_company="Manna Tyre Retreads", custom_po_status=FINAL),
                       before={"custom_po_status": "Pending GM Approval"})
        self.assertEqual(doc.custom_po_status, APPROVED)
        self.assertEqual(fr.control.sync_requested, 1)

    def test_a_gm_approval_sap_would_refuse_asks_for_nothing(self):
        doc = FakeDoc(order(custom_po_status=FINAL), before={"custom_po_status": "Pending GM Approval"})
        fr = FakeFrappe("gm@mannarubber.com", False, {})
        with self.assertRaises(Refused):
            exec(compile(SCRIPT, "sap_ready_on_approval.py", "exec"), {"doc": doc, "frappe": fr})
        self.assertEqual((doc.custom_po_status, fr.control.saved), (FINAL, 0))

    def test_a_save_of_an_order_already_waiting_for_the_push_changes_nothing(self):
        # Orders approved before this stay the Manager's to push; a sync's or
        # an edit's save must not approve them by itself.
        doc, fr = save(order(custom_po_status=FINAL), before={"custom_po_status": FINAL})
        self.assertEqual((doc.custom_po_status, fr.control.saved), (FINAL, 0))

    def test_the_managers_approval_is_left_to_the_app_to_ask_sap_for(self):
        doc, fr = save(order(), before={"custom_po_status": WAITING}, codes={"Sunrise Tyres": "C-1801"})
        self.assertEqual((doc.custom_po_status, fr.control.saved), (APPROVED, 0))

    # ---- orders this is not about ----

    def test_an_order_sap_already_has_is_left_alone(self):
        doc, fr = save(order(custom_mt_sales_order="615"), new=True)
        self.assertEqual(doc.custom_po_status, APPROVED)
        self.assertEqual(fr.lookups, [])

    def test_another_units_order_is_not_looked_at(self):
        # Only Manna Treads orders go through PASS M, so only they are its to
        # judge; the same goes for an order with no unit at all.
        for unit in ("Manna Tyre Retreads", "", None):
            with self.subTest(repr(unit)):
                doc, fr = save(order(custom_company=unit), new=True)
                self.assertEqual(doc.custom_po_status, APPROVED)
                self.assertEqual(fr.lookups, [])

    def test_a_cancelled_order_is_not_looked_at(self):
        doc, fr = save(order(docstatus=2), before={"custom_po_status": WAITING})
        self.assertEqual(fr.lookups, [])


if __name__ == "__main__":
    unittest.main()
