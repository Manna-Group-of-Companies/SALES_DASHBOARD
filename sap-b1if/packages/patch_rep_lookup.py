# Puts the ERPNext rep on Hi-Tech's sales order: patches B1if step 2's two SQL atoms inside an exported
# order-flow package (Z.mannaic, Z.LIVEmannaic, ...) and changes nothing else (24 Nov 2026).
#
#     python patch_rep_lookup.py <exported package.zip> [...]
#     -> writes "<same name> - rep.zip" beside each, to import back over the same package
#
# Why. Hi-Tech's sales employees carry the ERPNext spelling (Amjad Pr, Sirajudheen Kasim); Manna Treads'
# do not (Amjad KZKD, Siraj-KTM). Step 2 matched Manna's name, found nothing, and every Hi-Tech order fell
# back to the customer's default, Corporate - Sisters Concerns. After the patch:
#   sql-mt (the atom whose query ends "AS MtSoNum,")  also returns ErpRep: the text after " - rep " in the
#           Manna Treads sales order's remarks, which the order sync writes as "From ERPNext <order> - rep <name>"
#   sql-ht (the atom that looks up "AS SlpCode")       looks ErpRep up first, Manna Treads' name second
# Same change as ../step2-ht-so/sql-mt.xsl and sql-ht.xsl; tests/Test-B1ifXsl.ps1 holds both to it.
#
# Patch an export of the package AS IT RUNS NOW (Scenarios -> Export), not an old one: every other entry is
# copied byte for byte - names, dates, compression - so whatever the live package has (its SysIds, its
# names, edits made in B1if since) goes back unchanged. B1if rejects a zip whose entry names were "fixed"
# (5 Nov 2026), so they are not touched either.
#
# It refuses rather than guess: each of the two edits must find its text exactly once in exactly one atom,
# and a package that already has ErpRep is reported, not patched twice.
import os, re, sys, zipfile

ERP = ("\tISNULL(LTRIM(RTRIM(CASE WHEN CHARINDEX(N&apos; - rep &apos;, CAST(SO.Comments AS nvarchar(254))) &gt; 0\n"
       "\t\tTHEN SUBSTRING(CAST(SO.Comments AS nvarchar(254)), CHARINDEX(N&apos; - rep &apos;, CAST(SO.Comments AS nvarchar(254))) + 7, 254) END)), &apos;&apos;) AS ErpRep,\n")
# The lookup as B1if stores it (quotes as &apos;) and as the repository has it (plain quotes).
SLP = re.compile(r"\t\(SELECT MIN\(SlpCode\) FROM OSLP WHERE SlpName = N(&apos;|')(<xsl:call-template name=\"quote\"><xsl:with-param name=\"s\" "
                 r"select=\"normalize-space\(\$h/\*\[local-name\(\)=(?:&apos;|')SlpName(?:&apos;|')\]\)\"(?:/>|></xsl:with-param>)</xsl:call-template>)"
                 r"(?:&apos;|') AND SlpName &lt;&gt; (?:&apos;&apos;|'')\) AS SlpCode")


def patch_mt(text):
	if "AS ErpRep" in text:
		return None, "already has ErpRep"
	n = text.count("AS MtSoNum,\n") + text.count("AS MtSoNum,\r\n")
	if n != 1:
		return None, "'AS MtSoNum,' found %d times" % n
	eol = "\r\n" if "AS MtSoNum,\r\n" in text else "\n"
	return text.replace("AS MtSoNum," + eol, "AS MtSoNum," + eol + ERP.replace("\n", eol), 1), None


def patch_ht(text):
	if "&apos;ErpRep&apos;" in text or "'ErpRep'" in text:
		return None, "already looks up ErpRep"
	found = SLP.findall(text)
	if len(found) != 1:
		return None, "the SlpCode lookup found %d times" % len(found)
	m = SLP.search(text)
	old = m.group(0)
	q = m.group(1)
	# the same subquery twice: on ErpRep, then on SlpName
	first = old.replace(" AS SlpCode", "").lstrip("\t")
	first = first.replace("=" + q + "SlpName" + q + "]", "=" + q + "ErpRep" + q + "]", 1)
	second = old.replace(" AS SlpCode", "").lstrip("\t")
	new = "\tISNULL(" + first + ",\n\t\t" + second + ") AS SlpCode"
	if "ErpRep" not in new:
		return None, "could not place ErpRep in the lookup"
	return text.replace(old, new, 1), None


def main(paths):
	if not paths:
		sys.exit(__doc__ or "usage: python patch_rep_lookup.py <package.zip> [...]")
	for src in paths:
		if src.endswith(" - rep.zip"):
			sys.exit("%s is already a patched zip" % src)
		zin = zipfile.ZipFile(src)
		out = src[:-4] + " - rep.zip"
		changed = {}
		problems = []
		for info in zin.infolist():
			if not info.filename.lower().endswith(".xsl"):
				continue
			raw = zin.read(info)
			text = raw.decode("utf-8")
			if "AS MtSoNum," in text:
				new, why = patch_mt(text)
				(problems.append("%s: %s" % (info.filename, why)) if why else changed.__setitem__(info.filename, new))
			if re.search(r"\) AS SlpCode", text) and "FROM OSLP" in text:
				base = changed.get(info.filename, text)
				new, why = patch_ht(base)
				(problems.append("%s: %s" % (info.filename, why)) if why else changed.__setitem__(info.filename, new))
		kinds = {"mt": [n for n, t in changed.items() if "AS ErpRep" in t],
		         "ht": [n for n, t in changed.items() if "ErpRep" in t and "AS ErpRep" not in t]}
		if problems or len(kinds["mt"]) != 1 or len(kinds["ht"]) != 1:
			print("REFUSED %s" % src)
			for p in problems:
				print("   ", p)
			print("    sql-mt atoms patched: %s; sql-ht atoms patched: %s (want one of each)" % (kinds["mt"], kinds["ht"]))
			sys.exit(1)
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
