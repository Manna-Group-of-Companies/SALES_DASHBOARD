# The managers' remarks on the three orders (14 Dec 2026)

The sales manager and the GM already write remarks on an order in the apps:
the sales manager's *Note for GM* and the GM's *Comment to sales manager*.
ERPNext keeps them as **Manna Credit Comment** rows against the order. The
order sync now sends them to SAP, and B1if copies them on. They show on Manna
Treads' sales order, Manna Treads' purchase order and Hi-Tech's sales order,
in the header field **Approval remarks (sales app)** (`U_ApprovalRemarks`),
oldest first:

```
Sales manager (Pareeth Kb): Party will clear the due before delivery
GM (Rajiv): Release the invoice only when the due is collected
```

Nothing changes in either app. `Get-ApprovalRemarksText` in
`sap-order-sync/Sync-SapOrders.ps1` builds the text.

The remarks do **not** go in SAP's Remarks box (`Comments`). B1if step 2 reads
the rep's name out of everything after ` - rep ` there, so anything added would
end up in the rep field on Hi-Tech's order. The box also holds only 254
characters.

Only an order pushed after the new sync is installed gets them. Orders already
in SAP are not updated. If the sync cannot read the comments, it pushes the
order without them and logs a WARN.

## Already done

- `U_ApprovalRemarks`, "Approval remarks (sales app)", long text (db_Memo), on
  marketing-document headers in **MANNA_TREADS_LIVE** (ORDR FieldID 8) and
  **HITECH_PRETREADS_LIVE** (ORDR FieldID 27). SAP adds it to every marketing
  document. It stays blank unless something fills it.

## To do, on the SAP server

1. **Sync**: copy `sap-order-sync/Sync-SapOrders.ps1` over the live one.
2. **B1if**: Scenarios -> Import
   `Z.LIVEmannaic (LIVE) - rolls - sap picks - remarks.zip` (this folder).
   It is the package that runs now (rolls and SAP-made pick lists) with four
   order-flow atoms changed: `vBIU.Z.LIVEmannaicmtpo` atoms 1, 3, 7 and 11.
   The pick-list package is unchanged. Until it is imported, the remarks reach
   Manna Treads' sales order only.

   To undo it, import `../deploy-2026-12-12/Z.LIVEmannaic (LIVE) - rolls - sap picks.zip`.

## Check

Take the next order that has a comment from the sales manager or the GM. Once
it is pushed:

- Manna Treads' sales order (NumAtCard = the ERPNext order) shows the comments
  under the user-defined fields as *Approval remarks (sales app)*. Its Remarks
  box still reads `From ERPNext SAL-ORD-... - rep <name>`.
- The purchase order B1if makes for it (`U_MannaMtSo` = that DocEntry) shows
  the same text.
- Hi-Tech's sales order (`NumAtCard` the same SAL-ORD number) shows it too, and
  its sales employee is still the rep.

An order with no comments has the field empty everywhere, as before. If
`SyncSapOrders.log` shows `remarks not read`, the sync's ERPNext user cannot
read Manna Credit Comment.
