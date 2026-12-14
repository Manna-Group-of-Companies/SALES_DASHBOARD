<?xml version="1.0" encoding="UTF-8"?>
<!--
  Step 3, atom "sql-ht" (atom1): which pick list this run works on, read from
  Hi-Tech with every line, the sales order line each one is on, and what the
  decision needs from Hi-Tech's side - its settings in @MANNA_IC and whether
  the item is batch-managed. Run by atom2, Call SQL on Hi-Tech's SysId.

  Stage 4 (5 Nov 2026): the order sync's PASS K makes these pick lists from
  ERPNext's, with Remarks "ERPNext PICK-00012 - order SAL-ORD-...". The step
  is TIMER-triggered, not by an event: SAP sends no B1 event when a pick list
  is added (TEST, 5 Nov 2026 - pick list 3 made at 14:48:33, no object 156
  event in any status). So each run looks for the work itself:

    waiting  a pick list not closed, whose Remarks carry an ERPNext name,
             CONFIRMED in SAP (U_Confirmed = 'Y'), and no live Hi-Tech invoice
             carries that name in NumAtCard yet. The invoice is the last thing
             that can be missing - B1if makes the three documents in one run,
             all or none.

  Made in SAP (12 Dec 2026, the user's decision): a pick list keyed in
  Hi-Tech's SAP is waiting too, when a line of it is on a Hi-Tech sales
  order B1if made (U_MannaMtPo set, so an order from ERPNext). It has no
  ERPNext name, so its name - the reference on all three documents, and what
  marks it done - is "HT PICK <AbsEntry>". Every rule below applies to it as
  to an ERPNext one. A list on a hand-made order still gets no name and is
  left alone. packages/patch_sap_picks.py makes the same edit in a live
  export.

  Confirmed (9 Nov 2026, the user's decision): nobody approves a pick list in
  ERPNext any more - PASS K sends every submitted one - so the check before
  anything is invoiced is Hi-Tech's store ticking "Confirmed" on the SAP pick
  list once it is picked. Until then the list only reserves stock.

  Kg = the PICKED kilos when the store entered any on the list (Picked
  column, PKL1.PickQtty): what was weighed is what is invoiced, received and
  delivered, and a line picked as 0 is left off all three - that product was
  not sent. When the store entered none, the released kilos (what ERPNext
  asked for), as before.

  Actual kg (16 Nov 2026): a roll's weight is an average, and SAP will not
  let Picked go above Released, so a heavier roll could not be invoiced at
  its weight. The store types what it weighed into the line's Actual kg
  (PKL1.U_ActualKg), over or under; where it is filled it is the line's Kg,
  and a line with neither Actual kg nor Picked on a list that has some is
  left off, as a line picked 0 is. Released goes out too, so the decision
  can refuse a figure too far over it (OVER_PCT in @MANNA_IC). The company
  needs the field before this query runs: it names it.
    which    one per run, in turn by the minute of the clock, so a list that
             is refused every time (no batch stock, say) cannot hold up the
             lists behind it.

  One statement starting SELECT, no WITH: the Call SQL atom picks how to run
  a statement by its first keyword.

  Always at least one row: with nothing waiting, PickEntry is empty and the
  row carries only the settings, so the decision says "nothing waiting" and
  its B1 Object atoms read a business partner by key, which needs the key.
-->
<xsl:stylesheet version="1.0"
	xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
	xmlns:vpf="urn:com.sap.b1i.vplatform:entity"
	xmlns:bfa="urn:com.sap.b1i.bizprocessor:bizatoms"
	bfa:force=""
	exclude-result-prefixes="vpf bfa">
	<xsl:output method="xml"/>
	<xsl:param name="atom"/>

	<xsl:template match="/">
		<vpf:Msg>
			<xsl:copy-of select="/vpf:Msg/@*"/>
			<xsl:copy-of select="/vpf:Msg/vpf:Header"/>
			<vpf:Body>
				<xsl:copy-of select="/vpf:Msg/vpf:Body/*"/>
				<vpf:Payload Role="X" id="{$atom}">
					<xsl:call-template name="transform"/>
				</vpf:Payload>
			</vpf:Body>
		</vpf:Msg>
	</xsl:template>

	<xsl:template name="transform">
		<Sql xmlns="">
			<Statement>
SELECT
	ISNULL(CAST(P.AbsEntry AS nvarchar(11)), '') AS PickEntry, ISNULL(P.PickName, '') AS PickName, ISNULL(P.N, 0) AS Waiting,
	L.PickEntry AS PickLine, L.BaseObject, L.OrderEntry, L.OrderLine,
	CASE WHEN ISNULL(L.U_ActualKg, 0) &gt; 0 THEN L.U_ActualKg WHEN PQ.AnyPicked = 1 THEN L.PickQtty ELSE L.RelQtty END AS Kg,
	L.RelQtty AS Released,
	ISNULL(O.DocNum, 0) AS SoNum, ISNULL(O.CANCELED, '') AS SoCancelled, ISNULL(O.CardCode, '') AS SoCard,
	ISNULL(O.U_MannaMtPo, '') AS MtPo, ISNULL(O.NumAtCard, '') AS OrderName,
	ISNULL(R.ItemCode, '') AS ItemCode, ISNULL(R.LineStatus, '') AS SoLineStatus, ISNULL(R.WhsCode, '') AS WhsCode,
	ISNULL(I.ManBtchNum, 'N') AS Batch,
	S.Enabled, S.Customer, S.InvSeries, S.OverPct,
	CONVERT(char(10), GETDATE(), 23) AS Today
FROM (
	SELECT
		MAX(CASE WHEN Code = 'ENABLED'    THEN U_Value END) AS Enabled,
		MAX(CASE WHEN Code = 'CUSTOMER'   THEN U_Value END) AS Customer,
		MAX(CASE WHEN Code = 'INV_SERIES' THEN U_Value END) AS InvSeries,
		MAX(CASE WHEN Code = 'OVER_PCT'   THEN U_Value END) AS OverPct
	FROM [@MANNA_IC]
) S
LEFT JOIN (
	SELECT W.AbsEntry, W.PickName, W.N
	FROM (
		SELECT K.AbsEntry, X.PickName,
			ROW_NUMBER() OVER (ORDER BY K.AbsEntry) AS Rn, COUNT(*) OVER () AS N
		FROM OPKL K
		CROSS APPLY (
			SELECT CASE WHEN CAST(K.Remarks AS nvarchar(254)) LIKE 'ERPNext % - %'
				THEN SUBSTRING(CAST(K.Remarks AS nvarchar(254)), 9, CHARINDEX(' - ', CAST(K.Remarks AS nvarchar(254))) - 9)
				WHEN EXISTS (SELECT 1 FROM PKL1 Y JOIN ORDR Q ON Q.DocEntry = Y.OrderEntry
					WHERE Y.AbsEntry = K.AbsEntry AND Y.BaseObject = 17 AND ISNULL(Q.U_MannaMtPo, '') &lt;&gt; '')
					THEN N'HT PICK ' + CAST(K.AbsEntry AS nvarchar(11))
				ELSE '' END AS PickName
		) X
		WHERE K.Status &lt;&gt; 'C' AND X.PickName &lt;&gt; '' AND ISNULL(K.U_Confirmed, 'N') = 'Y'
			AND NOT EXISTS (SELECT 1 FROM OINV V WHERE V.NumAtCard = X.PickName AND V.CANCELED = 'N')
	) W
	WHERE W.Rn = DATEDIFF(MINUTE, '20260101', GETDATE()) % W.N + 1
) P ON 1 = 1
OUTER APPLY (SELECT CASE WHEN EXISTS (SELECT 1 FROM PKL1 Z WHERE Z.AbsEntry = P.AbsEntry AND (Z.PickQtty &gt; 0 OR ISNULL(Z.U_ActualKg, 0) &gt; 0)) THEN 1 ELSE 0 END AS AnyPicked) PQ
LEFT JOIN PKL1 L ON L.AbsEntry = P.AbsEntry AND (PQ.AnyPicked = 0 OR L.PickQtty &gt; 0 OR ISNULL(L.U_ActualKg, 0) &gt; 0)
LEFT JOIN ORDR O ON O.DocEntry = L.OrderEntry AND L.BaseObject = 17
LEFT JOIN RDR1 R ON R.DocEntry = L.OrderEntry AND R.LineNum = L.OrderLine AND L.BaseObject = 17
LEFT JOIN OITM I ON I.ItemCode = R.ItemCode
ORDER BY L.PickEntry
</Statement>
		</Sql>
	</xsl:template>
</xsl:stylesheet>
