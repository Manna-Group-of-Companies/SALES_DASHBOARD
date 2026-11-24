# Puts the rep on Hi-Tech's sales order: patches B1if step 2's two SQL atoms inside an exported order-flow
# package (Z.mannaic, Z.LIVEmannaic, ...) and changes nothing else (24 Nov 2026).
#
#     python patch_rep_lookup.py <exported package.zip> [...]
#     -> writes "<same name> - rep.zip" beside each, to import back over the same package
#
# Why. Step 2 matched the Manna Treads sales employee's name in Hi-Tech, whose sales employees were then
# named as in ERPNext (Amjad Pr) while Manna's are not (Amjad KZKD); it found nothing and every Hi-Tech order
# fell back to the customer's default, Corporate - Sisters Concerns. Manna's sales team was then copied into
# Hi-Tech as it is, the ERPNext-named entries kept. After the patch:
#   sql-mt (the atom whose query ends "AS MtSoNum,")  also returns ErpRep: the text after " - rep " in the
#           Manna Treads sales order's remarks, which the order sync writes as "From ERPNext <order> - rep <name>"
#   sql-ht (the atom that looks up "AS SlpCode")       looks Manna Treads' name up first, ErpRep second
# Same change as ../step2-ht-so/sql-mt.xsl and sql-ht.xsl; tests/Test-B1ifXsl.ps1 holds both to it.
#
# Takes a package without the change, or one from the first version of it (ERPNext rep first, imported on
# live 24 Nov 2026 and turned round the same day); either comes out Manna-name first.
#
# Patch an export of the package AS IT RUNS NOW (Scenarios -> Export), not an old one: every other entry is
# copied byte for byte - names, dates, compression - so whatever the live package has (its SysIds, its
# names, edits made in B1if since) goes back unchanged. B1if rejects a zip whose entry names were "fixed"
# (5 Nov 2026), so they are not touched either.
#
# It refuses rather than guess: each edit must find its text exactly once in exactly one atom, and a
# package that already has the change is reported, not patched twice.
import re, sys, zipfile

ERP = ("\tISNULL(LTRIM(RTRIM(CASE WHEN CHARINDEX(N&apos; - rep &apos;, CAST(SO.Comments AS nvarchar(254))) &gt; 0\n"
       "\t\tTHEN SUBSTRING(CAST(SO.Comments AS nvarchar(254)), CHARINDEX(N&apos; - rep &apos;, CAST(SO.Comments AS nvarchar(254))) + 7, 254) END)), &apos;&apos;) AS ErpRep,\n")
# One name lookup, as B1if stores it (quotes as &apos;) or as the repository has it (plain quotes).
Q = r"(?:&apos;|')"
LOOKUP = (r"\(SELECT MIN\(SlpCode\) FROM OSLP WHERE SlpName = N" + Q +
          r"<xsl:call-template name=\"quote\"><xsl:with-param name=\"s\" select=\"normalize-space\(\$h/\*\[local-name\(\)=" + Q +
          r"(SlpName|ErpRep)" + Q + r"\]\)\"(?:/>|></xsl:with-param>)</xsl:call-template>" + Q +
          r" AND SlpName &lt;&gt; (?:&apos;&apos;|'')\)")
ONE = re.compile(r"\t" + LOOKUP + r" AS SlpCode")                                   # before the change
TWO = re.compile(r"\tISNULL\(" + LOOKUP + r",\r?\n\t\t" + LOOKUP + r"\) AS SlpCode")  # after either version


def patch_mt(text):
	"""(new text or None, problem or None, already)"""
	if "AS ErpRep" in text:
		return None, None, True
	n = text.count("AS MtSoNum,\n") + text.count("AS MtSoNum,\r\n")
	if n != 1:
		return None, "'AS MtSoNum,' found %d times" % n, False
	eol = "\r\n" if "AS MtSoNum,\r\n" in text else "\n"
	return text.replace("AS MtSoNum," + eol, "AS MtSoNum," + eol + ERP.replace("\n", eol), 1), None, False


def patch_ht(text):
	two = list(TWO.finditer(text))
	if two:
		if len(two) != 1:
			return None, "the two-name lookup found %d times" % len(two), False
		m = two[0]
		if (m.group(1), m.group(2)) == ("SlpName", "ErpRep"):
			return None, None, True
		if (m.group(1), m.group(2)) != ("ErpRep", "SlpName"):
			return None, "the two-name lookup looks up %s and %s" % (m.group(1), m.group(2)), False
		whole = m.group(0)
		inner = whole[len("\tISNULL("):-len(") AS SlpCode")]
		sep = re.search(r",\r?\n\t\t", inner)
		first, second = inner[:sep.start()], inner[sep.end():]
		return text.replace(whole, "\tISNULL(" + second + sep.group(0) + first + ") AS SlpCode", 1), None, False
	one = list(ONE.finditer(text))
	if len(one) != 1 or one[0].group(1) != "SlpName":
		return None, "the SlpCode lookup found %d times" % len(one), False
	old = one[0].group(0)
	manna = old[1:-len(" AS SlpCode")]
	erp = re.sub(r"=(&apos;|')SlpName(&apos;|')\]", r"=\1ErpRep\2]", manna, count=1)
	if erp == manna:
		return None, "could not place ErpRep in the lookup", False
	return text.replace(old, "\tISNULL(" + manna + ",\n\t\t" + erp + ") AS SlpCode", 1), None, False


def main(paths):
	if not paths:
		sys.exit("usage: python patch_rep_lookup.py <exported package.zip> [...]")
	for src in paths:
		if src.endswith(" - rep.zip"):
			sys.exit("%s is already a patched zip" % src)
		zin = zipfile.ZipFile(src)
		changed, problems, found = {}, [], {"mt": [], "ht": []}
		for info in zin.infolist():
			if not info.filename.lower().endswith(".xsl"):
				continue
			text = zin.read(info).decode("utf-8")
			if "AS MtSoNum," in text:
				new, why, already = patch_mt(text)
				found["mt"].append(info.filename)
				if why:
					problems.append("%s: %s" % (info.filename, why))
				elif new:
					changed[info.filename] = new
			if "AS SlpCode" in text and "FROM OSLP" in text:
				new, why, already = patch_ht(changed.get(info.filename, text))
				found["ht"].append(info.filename)
				if why:
					problems.append("%s: %s" % (info.filename, why))
				elif new:
					changed[info.filename] = new
				elif already:
					problems.append("%s: already looks up Manna Treads' name first, then ErpRep - nothing to do" % info.filename)
		if problems or len(found["mt"]) != 1 or len(found["ht"]) != 1:
			print("REFUSED %s" % src)
			for p in problems:
				print("   ", p)
			print("    sql-mt atoms: %s; sql-ht atoms: %s (want one of each)" % (found["mt"], found["ht"]))
			sys.exit(1)
		out = src[:-4] + " - rep.zip"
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
