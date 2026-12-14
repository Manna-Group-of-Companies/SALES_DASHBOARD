# Carries the managers' approval remarks from Manna Treads' sales order on to the two orders B1if makes
# (14 Dec 2026). The order sync writes U_ApprovalRemarks (long text) on Manna Treads' sales order - the
# sales manager's and the GM's comments on the order, from ERPNext's Manna Credit Comment thread (see
# Get-ApprovalRemarksText) - and this patch makes B1if copy it:
#
#   step 1  SO -> PO          sql reads T0.U_ApprovalRemarks;   final writes U_ApprovalRemarks on the PO
#   step 2  PO -> Hi-Tech SO  sql-mt reads P.U_ApprovalRemarks; final writes U_ApprovalRemarks on Hi-Tech's SO
#
# The same three documents carry rolls. Not in Comments: step 2 reads the rep's name out of Manna Treads'
# Comments, and every Comments B1if writes is its own fixed text. An order with no remarks gets no field.
# The field was created on live on 14 Dec 2026: "Approval remarks (sales app)", Marketing Documents
# header, db_Memo, in both companies.
#
#     python patch_remarks.py <exported package.zip> [...]   -> "<same name> - remarks.zip" beside each
#     python patch_remarks.py --repo                          -> edits ../step1-mt-po, ../step2-ht-so
#
# As patch_rolls.py: patch an export of the package AS IT RUNS NOW (Scenarios -> Export) holding the
# order-flow packages; every other entry is copied byte for byte. Each edit must find its text the
# expected number of times, and a package that already has U_ApprovalRemarks is refused, not patched twice.
import os, re, sys, zipfile

Q = r"(?:'|&apos;)"
CLOSE = r"(?P<close>/>|></xsl:value-of>)"


def _remarks_line(m, eol):
	q = "&apos;" if "&apos;" in m.group(0) else "'"
	return ('%s<xsl:if test="normalize-space($h/*[local-name()=%sApprovalRemarks%s]) != %s%s"><U_ApprovalRemarks>'
	        '<xsl:value-of select="$h/*[local-name()=%sApprovalRemarks%s]"%s</U_ApprovalRemarks></xsl:if>%s'
	        % (m.group("ind"), q, q, q, q, q, q, m.group("close"), eol))


def _udf_line(field, col):
	return re.compile(r"(?P<ind>[\t ]*)<" + field + r"><xsl:value-of select=\"normalize-space\(\$h/\*\[local-name\(\)=" + Q + col + Q +
	                  r"\]\)\"" + CLOSE + r"</" + field + r">(?P<eol>\r?\n)")


def _sql(m, alias):
	return m.group(0) + " ISNULL(CAST(%s.U_ApprovalRemarks AS nvarchar(max)), N%s) AS ApprovalRemarks," % (alias, m.group("q"))


# (what, pattern, replacement, how many times in the whole package)
EDITS = [
	("step 1 sql: the sales order's remarks",
	 re.compile(r"LEFT\(ISNULL\(CAST\(T0\.Comments AS nvarchar\(254\)\), (?P<q>''|&apos;&apos;)\), 254\) AS Remarks,"),
	 lambda m: _sql(m, "T0"), 1),
	("step 2 sql-mt: the purchase order's remarks",
	 re.compile(r"ISNULL\(P\.NumAtCard, (?:''|&apos;&apos;)\) AS NumAtCard, ISNULL\(P\.U_MannaMtSo, (?P<q>''|&apos;&apos;)\) AS MtSo,"),
	 lambda m: _sql(m, "P"), 1),
	("step 1 final: U_ApprovalRemarks on the purchase order", _udf_line("U_MannaMtSo", "DocEntry"),
	 lambda m: m.group(0) + _remarks_line(m, m.group("eol")), 1),
	("step 2 final: U_ApprovalRemarks on Hi-Tech's order", _udf_line("U_MannaMtSoNo", "MtSoNum"),
	 lambda m: m.group(0) + _remarks_line(m, m.group("eol")), 1),
]


def patch_all(texts):
	"""texts: {name: xsl text}. Returns ({name: new text}, [problems])."""
	problems = [n + ": already has U_ApprovalRemarks - nothing to do" for n, t in texts.items() if "U_ApprovalRemarks" in t]
	if problems:
		return {}, problems
	out = dict(texts)
	for what, rx, fn, want in EDITS:
		hits = 0
		for n in out:
			new, k = rx.subn(fn, out[n])
			hits += k
			out[n] = new
		if hits != want:
			problems.append("%s: found %d time(s), want %d" % (what, hits, want))
	return {n: t for n, t in out.items() if t != texts[n]}, problems


def main(args):
	if args == ["--repo"]:
		root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
		names = [os.path.join(root, d, f) for d, fs in (("step1-mt-po", ("sql.xsl", "final.xsl")),
		         ("step2-ht-so", ("sql-mt.xsl", "final.xsl"))) for f in fs]
		texts = {n: open(n, encoding="utf-8", newline="").read() for n in names}
		changed, problems = patch_all(texts)
		if problems:
			sys.exit("REFUSED\n    " + "\n    ".join(problems))
		for n, t in changed.items():
			open(n, "w", encoding="utf-8", newline="").write(t)
			print("patched", os.path.relpath(n, root))
		return
	if not args:
		sys.exit("usage: python patch_remarks.py <exported package.zip> [...]   or   python patch_remarks.py --repo")
	for src in args:
		if src.endswith(" - remarks.zip"):
			sys.exit("%s is already a patched zip" % src)
		zin = zipfile.ZipFile(src)
		texts = {i.filename: zin.read(i).decode("utf-8") for i in zin.infolist() if i.filename.lower().endswith(".xsl")}
		changed, problems = patch_all(texts)
		if problems:
			print("REFUSED %s" % src)
			for p in problems:
				print("   ", p)
			sys.exit(1)
		out = src[:-4] + " - remarks.zip"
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
