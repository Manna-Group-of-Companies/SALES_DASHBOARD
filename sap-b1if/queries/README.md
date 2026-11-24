# Open orders by representative (24 Nov 2026)

Nothing tells Manna Treads' purchasing or Hi-Tech Pretreads' production that a
new order has come in, so they look. These two saved queries are how: a date
period and a sales executive, and every open order in it.

| Company | Query (Query Manager) | Category | Keys |
|---|---|---|---|
| Manna Treads (`MANNA_TREADS_LIVE`) | Open Purchase order by representative | Sales Follow-up (19) | InternalKey 330 |
| Hi-Tech Pretreads (`HITECH_PRETREADS_LIVE`) | Open sale orders by representative | Sales Follow-up (20) | InternalKey 358 |

In SAP: **Tools → Queries → User Queries → Sales Follow-up**. The categories
are open to every authorisation group. The two date boxes are both labelled
*Posting Date*: the first is from, the second is to (empty = no end).

## Each query reads only its own company

SAP B1 10 runs a user's query as that company's own SQL login
(`B1_<company>_RW`), which cannot open the other company's database:
*"The server principal ... is not able to access the database
HITECH_PRETREADS_LIVE"*. So neither query may name the other database, even
though B1if's queries (`alert.sql`) can - B1if has its own login.

## Where the representative comes from

- **Manna Treads.** The purchase order to Hi-Tech has no sales employee. The
  query reads the rep from the Manna sales order the PO was raised for,
  `OPOR.U_MannaMtSo` → `ORDR.SlpCode`.
- **Hi-Tech Pretreads.** The rep is Hi-Tech's own sales order's sales
  employee, and it is the same name as on the Manna order (Siraj-KTM, Amjad
  KZKD), so the two queries agree. Hi-Tech's sales employees were named as in
  ERPNext (Amjad Pr, Sirajudheen Kasim); Manna Treads' are not, so B1if step 2
  found nothing and left every order on the customer's default *Corporate -
  Sisters Concerns*. On 24 Nov Manna's sales team was copied into Hi-Tech as it
  is (codes 16-32; PRASHANTH is Hi-Tech's existing Prashanth, 14), the
  ERPNext-named entries kept. Step 2 now matches Manna's name first and the
  ERPNext rep second, read from the "- rep <name>" the sync writes at the end of
  the Manna order's remarks (`step2-ht-so/sql-mt.xsl` `ErpRep`, `sql-ht.xsl`).
  **A sales employee added in Manna Treads must be added in Hi-Tech too, with
  the same spelling.**

## Changing them

The `.sql` files here are what was saved. SAP keeps line breaks as CR, and a
query must start with `DECLARE`/`SELECT` - a leading `--` comment makes the
menu item do nothing. The final statement selects from a table variable,
which the client can describe; a final SELECT with a grouped subquery gave
*Internal error (-1) [131-183]*. Save over the query in Query Manager, or PATCH
`UserQueries(InternalKey=…,QueryCategory=…)` with `QueryType` `uqtWizard`.
