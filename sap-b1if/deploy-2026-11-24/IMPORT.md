# B1if: the rep on Hi-Tech's sales order (24 Nov 2026)

Step 2 now looks up the **ERPNext** rep (from the Manna Treads order's remarks,
"... - rep Sirajudheen Kasim") in Hi-Tech's sales employees, and Manna Treads'
own name only as a fallback. Only two atoms of the order-flow package change:
`vBIU.<package>mtpo/atom7.xsl` (sql-mt) and `atom9.xsl` (sql-ht).

## Files here

| File | What |
|---|---|
| `Z.LIVEmannaic (LIVE) - rep.zip` | **The one to import on live.** Today's live export (24 Nov, 15:3x) of `Z.LIVEmannaic`, `Z.LIVEmannaicdt` and `Z.LIVEmannaicpk`, live systems 0010000101 / 0010000103, with only the two atoms changed; the other 36 entries are byte for byte the export. |
| `Z.LIVEmannaic (LIVE) - before.zip` | That export untouched. Import it to undo. |
| `Z.mannaic+Z.mannaicpk (TEST) - rep.zip` | The TEST package (13 Nov export, TEST systems) with the fix. Importing it replaces the TEST `Z.mannaic` / `Z.mannaicpk` only. |
| `vBIU.Z.mannaicmtpo-atom7.xsl`, `-atom9.xsl` | The two patched atoms, for pasting by hand instead of importing. |

There is **no live zip here on purpose.** The live package (`Z.LIVEmannaic`)
was re-pointed at the live SLD systems on the server and may have been edited
in B1if since. A zip built from the old TEST export would put back whatever
it had on 13 Nov. Patch an export of the live package as it runs now:

## Live: export, patch, import

1. B1if console (`http://127.0.0.1:8080` on the SAP server, B1iadmin) →
   **Scenarios → Export** → `Z.LIVEmannaic` (B1if may put `Z.LIVEmannaicpk` in
   the same zip; that's fine, it goes back unchanged). Save the zip.
2. Patch it, on any PC with Python:

   ```powershell
   python sap-b1if\packages\patch_rep_lookup.py "<the exported zip>"
   ```

   It writes `<same name> - rep.zip` and lists the two atoms it patched, plus
   "25 other entries copied unchanged" (or however many the package has). It
   refuses if it cannot find each edit exactly once, or if the package
   already has the fix.
3. **Scenarios → Import** the `- rep.zip`. It replaces the package of the
   same name. Then check **Scenarios → Setup**: the sender is still the live
   Manna Treads system, the steps are still ticked, and the package is active.
   Re-activate it if the import left it inactive.

To undo: import the zip exported in step 1.

## Check

After the next order from ERPNext, Hi-Tech's sales order made by B1if shows the
ERPNext rep as its sales employee (for example Sirajudheen Kasim), not
*Corporate - Sisters Concerns*. A rep missing from Hi-Tech's sales employees
still falls back to that default: add them with the ERPNext spelling.
