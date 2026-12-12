# Carries the rep's rolls down the order chain beside SAP's kilos (12 Dec 2026). SAP holds treads in kilos;
# the rep orders rolls. The order sync now writes the rolls on Manna Treads' sales order lines (RDR1.U_Rolls),
# and this patch makes B1if copy them on to the two orders it makes:
#
#   step 1  SO -> PO          sql reads T1.U_Rolls AS Rolls;   final writes U_Rolls on each purchase order line
#   step 2  PO -> Hi-Tech SO  sql-mt reads L.U_Rolls AS Rolls; final writes U_Rolls on each Hi-Tech order line
#
# Only those three documents carry rolls (the user's decision, 12 Dec 2026): not the pick list, nor the
# invoice, goods receipt and delivery step 3 makes. Step 3 is left exactly as it is.
#
# A line with no rolls (not a tread, or an order from before) gets no U_Rolls, so nothing else changes.
# The field was created on live on 12 Dec 2026: "Rolls (sales app)", Marketing Documents rows, in both
# companies.
#
#     python patch_rolls.py <exported package.zip> [...]   -> "<same name> - rolls.zip" beside each
#     python patch_rolls.py --repo                          -> edits ../step1-mt-po, ../step2-ht-so
#
# As patch_rep_lookup.py: patch an export of the package AS IT RUNS NOW (Scenarios -> Export) holding the
# order-flow packages; every other entry is copied byte for byte. Each edit must find its text the
# expected number of times, and a package that already has U_Rolls is refused, not patched twice.
import os, re, sys, zipfile

Q = r"(?:'|&apos;)"
CLOSE = r"(?P<close>/>|></xsl:value-of>)"


def _rolls_line(m, eol):
	q = "&apos;" if "&apos;" in m.group(0) else "'"
	return ('%s<xsl:if test="number(*[local-name()=%sRolls%s]) &gt; 0"><U_Rolls><xsl:value-of select='
	        '"format-number(number(*[local-name()=%sRolls%s]), %s0.###%s)"%s</U_Rolls></xsl:if>%s'
	        % (m.group("ind"), q, q, q, q, q, q, m.group("close"), eol))


def _qty_line(field, fmt):
	return re.compile(r"(?P<ind>[\t ]*)<Quantity><xsl:value-of select=\"format-number\(number\(\*\[local-name\(\)=" + Q + field + Q +
	                  r"\]\), " + Q + re.escape(fmt) + Q + r"\)\"" + CLOSE + r"</Quantity>(?P<eol>\r?\n)")


# (what, pattern, replacement, how many times in the whole package)
EDITS = [
	("step 1 sql: the sales order line's rolls", re.compile(r"T1\.DiscPrcnt AS LineDisc,"),
	 lambda m: m.group(0) + " ISNULL(T1.U_Rolls, 0) AS Rolls,", 1),
	("step 2 sql-mt: the purchase order line's rolls", re.compile(r"L\.Quantity, L\.Price,"),
	 lambda m: m.group(0) + " ISNULL(L.U_Rolls, 0) AS Rolls,", 1),
	("steps 1 and 2 final: U_Rolls on each order line", _qty_line("Quantity", "0.######"),
	 lambda m: m.group(0) + _rolls_line(m, m.group("eol")), 2),
]


def patch_all(texts):
	"""texts: {name: xsl text}. Returns ({name: new text}, [problems])."""
	problems = [n + ": already has U_Rolls - nothing to do" for n, t in texts.items() if "U_Rolls" in t]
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
		sys.exit("usage: python patch_rolls.py <exported package.zip> [...]   or   python patch_rolls.py --repo")
	for src in args:
		if src.endswith(" - rolls.zip"):
			sys.exit("%s is already a patched zip" % src)
		zin = zipfile.ZipFile(src)
		texts = {i.filename: zin.read(i).decode("utf-8") for i in zin.infolist() if i.filename.lower().endswith(".xsl")}
		changed, problems = patch_all(texts)
		if problems:
			print("REFUSED %s" % src)
			for p in problems:
				print("   ", p)
			sys.exit(1)
		out = src[:-4] + " - rolls.zip"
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
