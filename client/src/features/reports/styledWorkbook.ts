/**
 * An Excel file with fonts, fills, borders and merged bands.
 *
 * The `xlsx` package every other export uses reads styles but does not write
 * them (its community build drops them silently), so a coloured sheet needs
 * the workbook's XML written here, and packed by `zip`. It keeps to the parts
 * Excel itself writes, in Excel's order, so an antivirus sees an ordinary
 * workbook.
 *
 * Only what production's order sheet uses is here (26 Dec 2026). Text goes in
 * as shared strings, so a customer's name starting with "=" is never run as a
 * formula.
 */

import type { SheetRow } from './ExportButton';
import { zip } from './zip';

export interface CellStyle {
  font?: string;
  size?: number;
  bold?: boolean;
  /** RRGGBB. */
  color?: string;
  /** RRGGBB. */
  fill?: string;
  align?: 'left' | 'center' | 'right';
  wrap?: boolean;
  border?: boolean;
}

export interface StyledCell {
  value?: string | number | null;
  style?: CellStyle;
}

export interface StyledRow {
  /** Points. Left out, Excel fits the row to its text. */
  height?: number;
  cells: StyledCell[];
  /** One cell across the whole sheet: the first cell's value and style. */
  band?: boolean;
}

export interface StyledSheet {
  name: string;
  /** Column widths, in characters. */
  widths: number[];
  rows: StyledRow[];
  /** Keep the first row on screen, and repeat it on every printed page. */
  headerRow?: boolean;
  /** Print on A4, all columns on one page across. */
  fitWidth?: 'portrait' | 'landscape';
}

const XML = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
const MAIN = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const RELS = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const PKG = 'http://schemas.openxmlformats.org/package/2006';
const MADE_BY = 'Manna Sales Dashboard';

/** XML text: entities escaped, and the control characters XML forbids dropped. */
const esc = (s: string): string =>
  s
    // eslint-disable-next-line no-control-regex
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/g, '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');

/** 0 -> A, 26 -> AA. */
export function columnName(i: number): string {
  let n = i + 1;
  let s = '';
  while (n > 0) {
    s = String.fromCharCode(65 + ((n - 1) % 26)) + s;
    n = Math.floor((n - 1) / 26);
  }
  return s;
}

/** Excel's rules for a tab's name: 31 characters, none of []:*?/\ and no quote at either end. */
const tabName = (s: string): string =>
  s.replace(/[[\]:*?/\\]/g, '-').slice(0, 31).replace(/^'+|'+$/g, '') || 'Sheet';

/** Fonts, fills and cell formats, each written once however many cells share it. */
class Styles {
  private fonts = ['<font><sz val="11"/><name val="Calibri"/><family val="2"/></font>'];
  // Excel reserves the first two fills, whatever they say.
  private fills = ['<fill><patternFill patternType="none"/></fill>', '<fill><patternFill patternType="gray125"/></fill>'];
  private formats = ['<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'];

  private static put(list: string[], xml: string): number {
    const at = list.indexOf(xml);
    return at >= 0 ? at : list.push(xml) - 1;
  }

  id(s: CellStyle | undefined): number {
    if (!s) return 0;
    const font = Styles.put(
      this.fonts,
      `<font>${s.bold ? '<b/>' : ''}<sz val="${s.size ?? 11}"/>${s.color ? `<color rgb="FF${s.color}"/>` : ''}<name val="${esc(s.font ?? 'Calibri')}"/></font>`,
    );
    const fill = s.fill
      ? Styles.put(this.fills, `<fill><patternFill patternType="solid"><fgColor rgb="FF${s.fill}"/><bgColor indexed="64"/></patternFill></fill>`)
      : 0;
    const align = `<alignment${s.align ? ` horizontal="${s.align}"` : ''} vertical="center"${s.wrap ? ' wrapText="1"' : ''}/>`;
    return Styles.put(
      this.formats,
      `<xf numFmtId="0" fontId="${font}" fillId="${fill}" borderId="${s.border ? 1 : 0}" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">${align}</xf>`,
    );
  }

  xml(): string {
    const side = (n: string) => `<${n} style="thin"><color indexed="64"/></${n}>`;
    return (
      `${XML}<styleSheet xmlns="${MAIN}">` +
      `<fonts count="${this.fonts.length}">${this.fonts.join('')}</fonts>` +
      `<fills count="${this.fills.length}">${this.fills.join('')}</fills>` +
      '<borders count="2"><border><left/><right/><top/><bottom/><diagonal/></border>' +
      `<border>${['left', 'right', 'top', 'bottom'].map(side).join('')}<diagonal/></border></borders>` +
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>' +
      `<cellXfs count="${this.formats.length}">${this.formats.join('')}</cellXfs>` +
      '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>'
    );
  }
}

/** Every text in the workbook once; a cell holds its number. */
class SharedStrings {
  private readonly at = new Map<string, number>();
  private uses = 0;

  id(s: string): number {
    this.uses++;
    if (!this.at.has(s)) this.at.set(s, this.at.size);
    return this.at.get(s)!;
  }

  xml(): string {
    const items = [...this.at.keys()].map((s) => `<si><t xml:space="preserve">${esc(s)}</t></si>`);
    return `${XML}<sst xmlns="${MAIN}" count="${this.uses}" uniqueCount="${items.length}">${items.join('')}</sst>`;
  }
}

function sheetXml(sheet: StyledSheet, styles: Styles, strings: SharedStrings, first: boolean): string {
  const columns = sheet.widths.length;
  const merges: string[] = [];

  const rows = sheet.rows.map((row, r) => {
    const cells = Array.from({ length: row.band ? columns : row.cells.length }, (_, c): string => {
      const cell = row.band ? { value: c === 0 ? row.cells[0]?.value : null, style: row.cells[0]?.style } : row.cells[c]!;
      const at = `r="${columnName(c)}${r + 1}" s="${styles.id(cell.style)}"`;
      const v = cell.value;
      if (typeof v === 'number' && Number.isFinite(v)) return `<c ${at}><v>${v}</v></c>`;
      if (typeof v === 'string' && v !== '') return `<c ${at} t="s"><v>${strings.id(v)}</v></c>`;
      return `<c ${at}/>`;
    });
    if (row.band && columns > 1) merges.push(`A${r + 1}:${columnName(columns - 1)}${r + 1}`);
    return `<row r="${r + 1}"${row.height ? ` ht="${row.height}" customHeight="1"` : ''}>${cells.join('')}</row>`;
  });

  // The order of these elements is fixed by the format; Excel "repairs" a file that breaks it.
  return (
    `${XML}<worksheet xmlns="${MAIN}">` +
    (sheet.fitWidth ? '<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>' : '') +
    `<sheetViews><sheetView${first ? ' tabSelected="1"' : ''} workbookViewId="0">` +
    (sheet.headerRow ? '<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>' : '') +
    '</sheetView></sheetViews><sheetFormatPr defaultRowHeight="14.4"/>' +
    `<cols>${sheet.widths.map((w, i) => `<col min="${i + 1}" max="${i + 1}" width="${w}" customWidth="1"/>`).join('')}</cols>` +
    `<sheetData>${rows.join('')}</sheetData>` +
    (merges.length ? `<mergeCells count="${merges.length}">${merges.map((m) => `<mergeCell ref="${m}"/>`).join('')}</mergeCells>` : '') +
    '<pageMargins left="0.4" right="0.4" top="0.5" bottom="0.5" header="0.3" footer="0.3"/>' +
    (sheet.fitWidth ? `<pageSetup paperSize="9" orientation="${sheet.fitWidth}" fitToWidth="1" fitToHeight="0"/>` : '') +
    '</worksheet>'
  );
}

/** The workbook's files, by their path inside the .xlsx, in the order Excel packs them. */
export function workbookParts(sheets: StyledSheet[], when: Date = new Date()): Record<string, string> {
  const styles = new Styles();
  const strings = new SharedStrings();
  const names = sheets.map((s) => tabName(s.name));
  const pages = sheets.map((s, i) => sheetXml(s, styles, strings, i === 0));

  const titles = sheets
    .map((s, i) =>
      s.headerRow
        ? `<definedName name="_xlnm.Print_Titles" localSheetId="${i}">'${esc(names[i]!.replace(/'/g, "''"))}'!$1:$1</definedName>`
        : '',
    )
    .join('');
  const type = 'application/vnd.openxmlformats-officedocument.spreadsheetml';
  const props = 'application/vnd.openxmlformats-';
  const rel = (id: number, kind: string, target: string) => `<Relationship Id="rId${id}" Type="${kind}" Target="${target}"/>`;
  const rels = (list: string[]) => `${XML}<Relationships xmlns="${PKG}/relationships">${list.join('')}</Relationships>`;
  const part = (path: string, contentType: string) => `<Override PartName="/${path}" ContentType="${contentType}+xml"/>`;

  const parts: Record<string, string> = {
    '[Content_Types].xml':
      `${XML}<Types xmlns="${PKG}/content-types">` +
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
      '<Default Extension="xml" ContentType="application/xml"/>' +
      part('xl/workbook.xml', `${type}.sheet.main`) +
      pages.map((_, i) => part(`xl/worksheets/sheet${i + 1}.xml`, `${type}.worksheet`)).join('') +
      part('xl/styles.xml', `${type}.styles`) +
      part('xl/sharedStrings.xml', `${type}.sharedStrings`) +
      part('docProps/core.xml', `${props}package.core-properties`) +
      part('docProps/app.xml', `${props}officedocument.extended-properties`) +
      '</Types>',
    '_rels/.rels': rels([
      rel(1, `${RELS}/officeDocument`, 'xl/workbook.xml'),
      rel(2, `${PKG}/relationships/metadata/core-properties`, 'docProps/core.xml'),
      rel(3, `${RELS}/extended-properties`, 'docProps/app.xml'),
    ]),
    'xl/workbook.xml':
      `${XML}<workbook xmlns="${MAIN}" xmlns:r="${RELS}"><bookViews><workbookView/></bookViews><sheets>` +
      names.map((n, i) => `<sheet name="${esc(n)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('') +
      `</sheets>${titles ? `<definedNames>${titles}</definedNames>` : ''}</workbook>`,
    'xl/_rels/workbook.xml.rels': rels([
      ...pages.map((_, i) => rel(i + 1, `${RELS}/worksheet`, `worksheets/sheet${i + 1}.xml`)),
      rel(pages.length + 1, `${RELS}/styles`, 'styles.xml'),
      rel(pages.length + 2, `${RELS}/sharedStrings`, 'sharedStrings.xml'),
    ]),
  };
  pages.forEach((xml, i) => {
    parts[`xl/worksheets/sheet${i + 1}.xml`] = xml;
  });
  parts['xl/styles.xml'] = styles.xml();
  parts['xl/sharedStrings.xml'] = strings.xml();
  parts['docProps/core.xml'] =
    `${XML}<cp:coreProperties xmlns:cp="${PKG}/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"` +
    ' xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">' +
    `<dc:creator>${MADE_BY}</dc:creator>` +
    `<dcterms:created xsi:type="dcterms:W3CDTF">${when.toISOString().slice(0, 19)}Z</dcterms:created></cp:coreProperties>`;
  parts['docProps/app.xml'] =
    `${XML}<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties">` +
    `<Application>${MADE_BY}</Application></Properties>`;
  return parts;
}

/** The .xlsx file's bytes. */
export async function buildWorkbook(sheets: StyledSheet[], when: Date = new Date()): Promise<Uint8Array> {
  const utf8 = new TextEncoder();
  const parts = Object.entries(workbookParts(sheets, when));
  return zip(
    parts.map(([path, xml]) => ({ path, data: utf8.encode(xml) })),
    when,
  );
}

/** Hand the file to the browser as a download. */
export async function downloadWorkbook(sheets: StyledSheet[], filename: string): Promise<void> {
  const bytes = await buildWorkbook(sheets);
  const url = URL.createObjectURL(
    new Blob([bytes as BlobPart], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }),
  );
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
}

/** One row per record with its keys as the header: the plain sheet the other exports make. */
export function plainSheet(name: string, rows: SheetRow[]): StyledSheet {
  const headers = [...new Set(rows.flatMap((r) => Object.keys(r)))];
  return {
    name,
    headerRow: true,
    widths: headers.map((h) => Math.min(40, Math.max(h.length, ...rows.map((r) => String(r[h] ?? '').length)) + 2)),
    rows: [
      { cells: headers.map((h) => ({ value: h, style: { bold: true } })) },
      ...rows.map((r) => ({ cells: headers.map((h) => ({ value: r[h] })) })),
    ],
  };
}
