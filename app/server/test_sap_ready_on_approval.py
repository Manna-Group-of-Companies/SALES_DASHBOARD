"""manna_sap_ready_on_approval's rule, against the shared fixture.

Runs the text between '# ---- rule' and '# ---- end rule ----' in
sap_ready_on_approval.py, with nothing else in scope - as a Server Script's
def runs, seeing neither another def nor a name set outside it.

    python app/server/test_sap_ready_on_approval.py
"""

import json
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
FX = json.load(open(os.path.join(HERE, "..", "..", "shared", "fixtures", "sap_ready_on_approval.json"), encoding="utf-8"))


def load_rule(script):
    text = open(os.path.join(HERE, script), encoding="utf-8").read()
    names = {}
    exec(compile(text[text.index("# ---- rule:"):text.index("# ---- end rule ----")], script, "exec"), names)
    return names


R = load_rule("sap_ready_on_approval.py")


class SapReadyOnApproval(unittest.TestCase):
    def test_cases(self):
        for c in FX["cases"]:
            with self.subTest(c["why"]):
                self.assertEqual(R["problems_of"](c["customer_code"], c["lines"]), c["expect"])

    def test_the_rule_needs_nothing_from_outside_its_def(self):
        # The def is all the rule block holds: anything else it defined would be
        # invisible to the def once it runs as a Server Script.
        self.assertEqual(sorted(k for k in R if not k.startswith("__")), ["problems_of"])


if __name__ == "__main__":
    unittest.main()
