/**
 * The printout of an item request (17 Dec 2026, the user: Nikhil must be able
 * to print what was created). One A4 page: what the rep asked for, who
 * approved it, what the plant filled in, and the item accounts created in
 * SAP, with places to sign. Opened in its own window so its A4 page rule
 * touches no other print on the dashboard.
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

function rows(pairs: [string, string][]): string {
  const kept = pairs.filter(([, v]) => v.trim() !== '');
  if (kept.length === 0) return '<p class="none">—</p>';
  return `<table>${kept.map(([k, v]) => `<tr><th>${esc(k)}</th><td>${esc(v)}</td></tr>`).join('')}</table>`;
}

/** The whole printable page, as HTML. Every value is escaped. */
export function itemRequestPrintHtml(r: ItemRequest, printedOn: Date = new Date()): string {
  const qty = r.quantity > 0 ? `${num(r.quantity)} ${r.unit}`.trim() : '';
  const printed = `${String(printedOn.getDate()).padStart(2, '0')} ${MONTHS[printedOn.getMonth()]} ${printedOn.getFullYear()}`;
  return `<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>${esc(r.name)} - Item request</title>
<style>
@page { size: A4; margin: 14mm; }
* { box-sizing: border-box; }
body { font: 12px/1.45 system-ui, -apple-system, "Segoe UI", Roboto, Arial, sans-serif; color: #111; margin: 0; }
header { display: flex; justify-content: space-between; align-items: flex-end; border-bottom: 2px solid #111; padding-bottom: 8px; margin-bottom: 14px; }
h1 { font-size: 18px; margin: 0; }
.sub { color: #555; font-size: 11px; }
.code { font: 600 22px/1.2 ui-monospace, Consolas, monospace; }
h2 { font-size: 12px; text-transform: uppercase; letter-spacing: .06em; color: #444; margin: 16px 0 6px; border-bottom: 1px solid #ccc; padding-bottom: 3px; }
table { width: 100%; border-collapse: collapse; }
th { text-align: left; font-weight: 500; color: #555; width: 34%; padding: 3px 8px 3px 0; vertical-align: top; }
td { padding: 3px 0; vertical-align: top; white-space: pre-wrap; }
.none { color: #888; margin: 0; }
.signs { display: grid; grid-template-columns: repeat(3, 1fr); gap: 24px; margin-top: 48px; }
.signs div { border-top: 1px solid #111; padding-top: 4px; font-size: 11px; color: #444; }
footer { margin-top: 24px; font-size: 10px; color: #777; }
</style></head>
<body>
<header>
  <div><h1>New item request</h1><div class="sub">${esc(r.name)} · ${esc(itemRequestLabel(r.status))}</div></div>
  <div style="text-align:right">${r.itemCode ? `<div class="code">${esc(r.itemCode)}</div>` : ''}${
    r.itemDescription ? `<div>${esc(r.itemDescription)}</div>` : ''
  }</div>
</header>
<h2>Requested</h2>
${rows([
  ['Requested on', printDate(r.requestedOn, true)],
  ['Rep', r.salesPerson],
  ['Customer', r.customerName],
  ['Product line', r.productLine],
  ['Type', r.itemType],
  ['Pattern', r.pattern],
  ['Size', r.size],
  ['Expected quantity', qty],
  ['Note', r.note],
])}
<h2>Approved</h2>
${rows([
  ['Approved by', r.approvedBy],
  ['Approved on', printDate(r.approvedOn, true)],
  ["Manager's note", r.managerNote],
])}
<h2>Plant</h2>
${rows([
  ['Shared to plant on', printDate(r.plantSharedOn, true)],
  ['Note to the plant', r.plantNote],
  ['BOM', r.plantBom],
  ['Roll weight', r.plantRollWeight > 0 ? `${num(r.plantRollWeight)} kg` : ''],
  ['Size', r.plantSize],
  ['Remarks', r.plantRemarks],
  ['Answered by', r.plantBy],
  ['Answered on', printDate(r.plantOn, true)],
])}
<h2>Item created in SAP</h2>
${rows([
  ['Item code', r.itemCode],
  ['Description', r.itemDescription],
  ['Created by', r.decidedBy],
  ['On', printDate(r.decidedOn, true)],
  ['Reply to the rep', r.reply],
])}
<div class="signs"><div>Accounts</div><div>Plant</div><div>Approved by</div></div>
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
