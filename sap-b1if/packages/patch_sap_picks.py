# B1if step 3 continues from pick lists made in Hi-Tech's SAP, too (12 Dec 2026).
#
# Before: step 3 took only the pick lists the order sync's PASS K made, recognised by their Remarks
# ("ERPNext PICK-00012 - order SAL-ORD-..."), and used that ERPNext name as the reference on the three
# documents it makes - Hi-Tech's invoice, Manna Treads' goods receipt and delivery - which is also how it
# knows a list is done (an invoice carrying the name) and never makes them twice.
#
# After: a pick list keyed in Hi-Tech's SAP is taken as well, when at least one of its lines is on a
# Hi-Tech sales order B1if made (U_MannaMtPo set - an order that came from ERPNext). Its reference is
# "HT PICK <its number>", e.g. HT PICK 14. Everything else is unchanged and applies to both kinds: the
# store must tick Confirmed, the list must not be closed, every line on one sales order, open lines,
# batches, the OVER_PCT limit, all three documents or none. A list on a hand-made Hi-Tech order is still
# left alone (the query gives it no name), and so is one on an order already invoiced by hand (its lines
# are closed, which the decision refuses).
#
# One edit, in step 3's Hi-Tech query (sql-ht, live atom1): a second WHEN in the CASE that names the list.
#
#     python patch_sap_picks.py <exported package.zip> [...]   -> "<same name> - sap picks.zip" beside each
#     python patch_sap_picks.py --repo                          -> edits ../step3-pick/sql-ht.xsl
#
# As patch_rolls.py: patch an export of the packages AS THEY RUN NOW; every other entry is copied byte for
# byte; the edit must find its text exactly once; a package that already has it is refused.
import os, re, sys, zipfile

MARK = "HT PICK "
# The ELSE of the CASE that names the list, as the repository has it ('') or as B1if stores it (&apos;&apos;).
ANCHOR = re.compile(r"(?P<ind>[\t ]*)ELSE (?P<q>''|&apos;&apos;) END AS PickName")


def _when(m):
	q = "'" if m.group("q") == "''" else "&apos;"
	ind = m.group("ind")
	return ("%sWHEN EXISTS (SELECT 1 FROM PKL1 Y JOIN ORDR Q ON Q.DocEntry = Y.OrderEntry\n"
	        "%s\tWHERE Y.AbsEntry = K.AbsEntry AND Y.BaseObject = 17 AND ISNULL(Q.U_MannaMtPo, %s%s) &lt;&gt; %s%s)\n"
	        "%s\tTHEN N%s%s%s + CAST(K.AbsEntry AS nvarchar(11))\n"
	        % (ind, ind, q, q, q, q, ind, q, MARK, q)) + m.group(0)


def patch_all(texts):
	"""texts: {name: xsl text}. Returns ({name: new text}, [problems])."""
	done = [n for n, t in texts.items() if MARK in t]
	if done:
		return {}, ["%s: already takes pick lists made in SAP - nothing to do" % n for n in done]
	out, hits = {}, []
	for n, t in texts.items():
		eol = "\r\n" if "\r\n" in t else "\n"
		new, k = ANCHOR.subn(lambda m: _when(m).replace("\n", eol), t)
		if k:
			hits.append((n, k))
			out[n] = new
	if sum(k for _, k in hits) != 1:
		return {}, ["the CASE that names the pick list found %d time(s) in %s, want once" % (sum(k for _, k in hits), [n for n, _ in hits] or "no atom")]
	return out, []


def main(args):
	if args == ["--repo"]:
		f = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "step3-pick", "sql-ht.xsl")
		changed, problems = patch_all({f: open(f, encoding="utf-8", newline="").read()})
		if problems:
			sys.exit("REFUSED\n    " + "\n    ".join(problems))
		open(f, "w", encoding="utf-8", newline="").write(changed[f])
		print("patched", f)
		return
	if not args:
		sys.exit("usage: python patch_sap_picks.py <exported package.zip> [...]   or   python patch_sap_picks.py --repo")
	for src in args:
		if src.endswith(" - sap picks.zip"):
			sys.exit("%s is already a patched zip" % src)
		zin = zipfile.ZipFile(src)
		texts = {i.filename: zin.read(i).decode("utf-8") for i in zin.infolist() if i.filename.lower().endswith(".xsl")}
		changed, problems = patch_all(texts)
		if problems:
			print("REFUSED %s" % src)
			for p in problems:
				print("   ", p)
			sys.exit(1)
		out = src[:-4] + " - sap picks.zip"
		with zipfile.ZipFile(out, "w") as zout:
			for info in zin.infolist():
				data = changed[info.filename].encode("utf-8") if info.filename in changed else zin.read(info)
				zout.writestr(info, data, compress_type=info.compress_type)
		print("%s\n -> %s" % (src, out))
		for n in sorted(changed):
			print("    patched %s" % n)
		print("    %d other entries copied unchanged" % (len(zin.infolist()) - len(changed)))


if __name__ == "__main__":
	main(sys.argv[1:])
