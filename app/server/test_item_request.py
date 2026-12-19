"""The manna_item_request Server Script's stage rule, against the shared fixture.

The script runs inside Frappe's safe_exec and cannot be imported, so this
runs the text between its '# ---- rule' and '# ---- end rule ----' markers -
next_status, plant_answer_problem and done_problem - on every transition and
form case in shared/fixtures/item_request_flow.json.

    python app/server/test_item_request.py
"""

import json
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join(HERE, "..", "..", "shared", "fixtures", "item_request_flow.json")
SCRIPT = os.path.join(HERE, "item_request.py")


def load_rule():
    text = open(SCRIPT, encoding="utf-8").read()
    start = text.index("# ---- rule:")
    end = text.index("# ---- end rule ----")
    names = {}
    exec(compile(text[start:end], SCRIPT, "exec"), names)
    return names


RULE = load_rule()
FX = json.load(open(FIXTURE, encoding="utf-8"))


class ItemRequestRule(unittest.TestCase):
    def test_transitions(self):
        for c in FX["transitions"]:
            with self.subTest(c["why"]):
                got = RULE["next_status"](c["action"], c["from"], c["actor"])
                self.assertEqual(got or "REFUSED", c["expect"])

    def test_every_stage_the_apps_name_is_one_the_rule_knows(self):
        known = {"Pending Manager", "Pending", "With Plant", "Plant Done", "Done", "Rejected"}
        named = {c["status"] for c in FX["cases"] if c["label"] != "With manager" or c["status"] == "Pending Manager"}
        self.assertEqual(named, known)

    def test_the_plant_is_offered_exactly_what_it_may_answer(self):
        for c in FX["cases"]:
            with self.subTest(c["status"]):
                self.assertEqual(bool(RULE["next_status"]("plant_reply", c["status"], "plant")), c["plant_answers"])

    def test_the_plant_form(self):
        for c in FX["plant_answer"]:
            with self.subTest(c["why"]):
                got = RULE["plant_answer_problem"](c["item_description"], c["uom"], c["hsn"], c["tax_rate"],
                                                   c["price"], c["weight_std"], c["companies"])
                self.assertEqual(got == "", c["ok"], got)

    def test_the_accounts_form(self):
        for c in FX["done_answer"]:
            with self.subTest(c["why"]):
                got = RULE["done_problem"](c["item_code"], c["item_description"], c["brochure_updated"],
                                           c["via_plant"])
                self.assertEqual(got == "", c["ok"], got)


if __name__ == "__main__":
    unittest.main()
