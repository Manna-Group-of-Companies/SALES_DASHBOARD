# B1if: the rep on Hi-Tech's sales order (24 Nov 2026)

Step 2 puts the rep on the Hi-Tech sales order it makes: Manna Treads' sales
employee name first (Siraj-KTM, Amjad KZKD), and when Hi-Tech has no such name,
the ERPNext rep from the Manna order's remarks ("... - rep Sirajudheen Kasim").
Manna's sales team was copied into Hi-Tech the same day, so both companies show
the same rep. Only two atoms of the order-flow package change:
`vBIU.<package>mtpo/atom7.xsl` (sql-mt) and `atom9.xsl` (sql-ht).

The first version (ERPNext rep first) was imported on live at about 15:40 and
turned round the same afternoon; this folder now holds the second.

## Files here

| File | What |
|---|---|
| `Z.LIVEmannaic (LIVE) - rep.zip` | **The one to import on live.** The live packages `Z.LIVEmannaic`, `Z.LIVEmannaicdt`, `Z.LIVEmannaicpk` (live systems 0010000101 / 0010000103) as exported at 15:3x and running since the first import, with atom9 turned to Manna-name first. Atom7 and atom9 are the only entries that differ from the untouched export. |
| `Z.LIVEmannaic (LIVE) - before.zip` | That export untouched, before either version. Import it to undo everything. |
| `Z.mannaic+Z.mannaicpk (TEST) - rep.zip` | The TEST packages (13 Nov export, TEST systems) with the same two atoms. Importing it replaces the TEST `Z.mannaic` / `Z.mannaicpk` only. |
| `vBIU.Z.mannaicmtpo-atom7.xsl`, `-atom9.xsl` | The two atoms, for pasting by hand instead of importing. |

## Live: import

1. B1if console (`http://127.0.0.1:8080` on the SAP server, B1iadmin) →
   **Scenarios → Import** → `Z.LIVEmannaic (LIVE) - rep.zip`. It replaces the
   three packages of the same names; two come back unchanged.
2. **Scenarios → Setup**, each of the three: the sender is still the live
   Manna Treads system, the steps are ticked, the package is active.

If the package has been changed in B1if since the 24 Nov export, export it
again and patch that instead - `python sap-b1if\packages\patch_rep_lookup.py
"<export.zip>"` - which changes only the two atoms and refuses if it cannot
find them, or if the export already has this version.

## Check

After the next order from ERPNext, Hi-Tech's sales order made by B1if shows the
same rep as the Manna Treads order (for example Siraj-KTM), not *Corporate -
Sisters Concerns*. A sales employee added in Manna Treads must be added in
Hi-Tech too, with the same spelling.
