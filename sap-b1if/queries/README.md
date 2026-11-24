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
  employee. Hi-Tech's sales employees are named exactly as in ERPNext (Amjad
  Pr, Sirajudheen Kasim, Jaimon D, Prashanth); Manna Treads' are not (Amjad
  KZKD, Siraj-KTM, Jaimon). Until 24 Nov B1if step 2 matched Manna's name, found
  nothing, and left every order on the customer's default *Corporate - Sisters
  Concerns*. Step 2 now matches the ERPNext rep first, read from the "- rep
  <name>" the sync writes at the end of the Manna order's remarks
  (`step2-ht-so/sql-mt.xsl` `ErpRep`, `sql-ht.xsl`), and Manna's name second.
  A new rep must exist in Hi-Tech's sales employees with the ERPNext spelling.

## Changing them

The `.sql` files here are what was saved. SAP keeps line breaks as CR, and a
query must start with `DECLARE`/`SELECT` - a leading `--` comment makes the
menu item do nothing. The final statement selects from a table variable,
which the client can describe; a final SELECT with a grouped subquery gave
*Internal error (-1) [131-183]*. Save over the query in Query Manager, or PATCH
`UserQueries(InternalKey=…,QueryCategory=…)` with `QueryType` `uqtWizard`.
