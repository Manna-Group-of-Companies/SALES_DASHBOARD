/**
 * The printout of an item request (17 Dec 2026, the user: Nikhil must be able
 * to print what was created). One A4 page laid out as the user's own New Item
 * Addition Request Form - E Brochure: 1. item request details (the plant's),
 * 2. approval workflow (the manager's approval), 3. brochure inclusion and
 * item code creation (accounts'). Nikhil prints it once the plant has shared
 * it back, the approval is signed on paper, then the item is made in SAP
 * (17 Dec 2026, the user). Opened in its own window so its A4 page
 * rule touches no other print on the dashboard.
 */
import { itemRequestLabel, type ItemRequest } from '@/api/itemRequests';

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** "17 Dec 2026", or "17 Dec 2026 14:05" with the time when there is one. */
export function printDate(v: string, withTime = false): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2}))?/.exec(v);
  if (!m) return '';
  const d = `${m[3]} ${MONTHS[Number(m[2]) - 1]} ${m[1]}`;
  return withTime && m[4] ? `${d} ${m[4]}:${m[5]}` : d;
}

const esc = (v: string) =>
  v.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');

const num = (n: number) => String(Math.round(n * 100) / 100);

/** The whole printable page, as HTML: the user's New Item Addition Request Form - E Brochure. Every value is escaped. */
export function itemRequestPrintHtml(r: ItemRequest, printedOn: Date = new Date()): string {
  const qty = r.quantity > 0 ? `${num(r.quantity)} ${r.unit}`.trim() : '';
  const printed = `${String(printedOn.getDate()).padStart(2, '0')} ${MONTHS[printedOn.getMonth()]} ${printedOn.getFullYear()}`;
  const asked = [r.productLine, r.itemType, r.pattern, r.size, qty].filter(Boolean).join(' · ');
  const L = (v: string) => `<td class="l">${esc(v)}</td>`;
  const V = (v: string, span = 1) => `<td class="v"${span > 1 ? ` colspan="${span}"` : ''}>${esc(v)}</td>`;
  const head = (v: string) => `<tr><td class="h" colspan="6">${esc(v)}</td></tr>`;
  const approved = [r.approvedByName, printDate(r.approvedOn)].filter(Boolean).join(' / ');
  return `<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>${esc(r.name)} - New item addition request</title>
<style>
@page { size: A4; margin: 12mm; }
* { box-sizing: border-box; }
body { font: 11.5px/1.35 Calibri, "Segoe UI", Arial, sans-serif; color: #111; margin: 0; }
.title { background: #1f4e79; color: #fff; text-align: center; font-weight: 700; font-size: 16px; padding: 8px; margin-bottom: 10px; }
.ref { display: flex; justify-content: space-between; font-size: 10.5px; color: #444; margin-bottom: 6px; }
table { width: 100%; border-collapse: collapse; table-layout: fixed; }
td { border: 1px solid #9a9a9a; padding: 6px 5px; vertical-align: middle; word-wrap: break-word; white-space: pre-wrap; }
td.h { background: #4472c4; color: #fff; font-weight: 700; font-size: 12.5px; }
td.l { background: #ddebf7; font-weight: 600; }
td.v { text-align: center; }
td.v.left { text-align: left; }
td.sign { height: 22mm; vertical-align: top; position: relative; }
td.sign .sig { position: absolute; left: 45%; bottom: 6px; color: #666; }
.gap td { border: 0; padding: 4px; }
.note { margin-top: 10px; background: #fce4e4; color: #c00000; font-weight: 700; font-size: 10.5px; padding: 8px; border: 1px solid #9a9a9a; }
footer { margin-top: 8px; font-size: 9.5px; color: #777; }
</style></head>
<body>
<div class="title">NEW ITEM ADDITION REQUEST FORM - E BROCHURE</div>
<div class="ref"><span>${esc(r.name)}${asked ? ` · ${esc(asked)}` : ''}</span><span>${esc(itemRequestLabel(r.status))}</span></div>
<table>
<colgroup><col style="width:19%"><col style="width:16%"><col style="width:15%"><col style="width:17%"><col style="width:15%"><col style="width:18%"></colgroup>
${head('1. ITEM REQUEST DETAILS')}
<tr>${L('Item Description')}${V(r.plantItemDescription || r.itemDescription, 2)}${L('Customer')}${V(r.customerName, 2)}</tr>
<tr>${L('Unit of Measurement (UoM)')}${V(r.plantUom)}${L('HSN')}${V(r.plantHsn)}${L('Tax rate')}${V(r.plantOn ? num(r.plantTaxRate) : '')}</tr>
<tr>${L('Price (incl. GST)')}<td class="v left" colspan="5">${esc(
    r.plantPrice > 0 ? `₹ ${num(r.plantPrice)} per ${r.plantUom || 'unit'}` : '',
  )}</td></tr>
<tr>${L('Weight & packing std')}${V(r.plantWeightStd > 0 ? num(r.plantWeightStd) : '')}${L('Width')}${V(r.plantWidth)}${L('Base thickness')}${V(r.plantBaseThickness)}</tr>
<tr>${L('Item to be created in')}<td class="v left" colspan="5">${esc(r.plantCompanies)}</td></tr>
<tr>${L('Requested by - Name')}${V(r.salesPerson)}${L('Date of request')}${V(printDate(r.requestedOn), 3)}</tr>
${r.plantRemarks ? `<tr>${L('Plant remarks')}<td class="v left" colspan="5">${esc(r.plantRemarks)}</td></tr>` : ''}
<tr class="gap"><td colspan="6"></td></tr>
${head('2. APPROVAL WORKFLOW')}
<tr>${L('Marketing Manager – Recommendation / Comments including tyre size')}<td class="v left" colspan="5">${esc(
    [r.managerNote, asked && `Requested: ${asked}`, r.note].filter(Boolean).join('\n'),
  )}</td></tr>
<tr>${L('Marketing Manager – Name / Signature / Date')}<td class="v left sign" colspan="5">${esc(approved)}<span class="sig">Signature:</span></td></tr>
<tr class="gap"><td colspan="6"></td></tr>
${head('3. BROCHURE INCLUSION & ITEM CODE CREATION')}
<tr>${L('Brochure Updated? (Yes / No)')}${V(r.brochureUpdated)}${L('Brochure Reference / Page No.')}${V(r.brochureRef, 3)}</tr>
<tr>${L('Item Code Created By')}${V(r.status === 'Done' ? r.decidedByName : '')}${L('Item Code')}${V(r.itemCode, 3)}</tr>
<tr>${L('Date of Item Code Creation')}${V(r.status === 'Done' ? printDate(r.decidedOn) : '')}${L('System Entry / Remarks')}${V(
    [r.itemDescription, r.systemRemarks].filter(Boolean).join('\n'),
    3,
  )}</tr>
</table>
<div class="note">IMPORTANT: The requesting person / department must obtain approval from the Marketing Manager. The item must be officially added to the approved product brochure after MM approval. The item code may be created only after these steps are completed. Submit a separate form for each item.</div>
<footer>Printed ${esc(printed)}</footer>
<script>window.onload = function () { window.focus(); window.print(); };</script>
</body></html>`;
}

/** Opens the printout in a new window and the browser's print dialog (Save as PDF works there). */
export function printItemRequest(r: ItemRequest): boolean {
  const w = window.open('', '_blank');
  if (!w) return false;
  w.document.open();
  w.document.write(itemRequestPrintHtml(r));
  w.document.close();
  return true;
}
