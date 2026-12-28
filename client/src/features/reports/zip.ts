/**
 * A plain zip file, packed the way Excel packs an .xlsx.
 *
 * The `xlsx` package can zip too, and did until 26 Dec 2026. It dates every
 * entry 1980-00-00, which is no date, and sorts the entries, so the content
 * types come last rather than first. Excel does not mind; that evening the
 * antivirus on production's PC refused the download ("Virus detected").
 */

export interface ZipEntry {
  /** ASCII, with "/" between folders. */
  path: string;
  data: Uint8Array;
}

const CRC_TABLE = Uint32Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c;
});

export function crc32(data: Uint8Array): number {
  let c = 0xffffffff;
  for (const byte of data) c = CRC_TABLE[(c ^ byte) & 0xff]! ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

/** The browser's own compressor; null on one too old to have it. */
async function deflate(data: Uint8Array): Promise<Uint8Array | null> {
  try {
    const stream = new Blob([data as BlobPart]).stream().pipeThrough(new CompressionStream('deflate-raw'));
    return new Uint8Array(await new Response(stream).arrayBuffer());
  } catch {
    return null;
  }
}

/** The entries, in the order given, all dated `when`. */
export async function zip(entries: readonly ZipEntry[], when: Date = new Date()): Promise<Uint8Array> {
  const time = (when.getHours() << 11) | (when.getMinutes() << 5) | (when.getSeconds() >> 1);
  const date = ((when.getFullYear() - 1980) << 9) | ((when.getMonth() + 1) << 5) | when.getDate();

  const files: Uint8Array[] = [];
  const directory: Uint8Array[] = [];
  let offset = 0;
  for (const { path, data } of entries) {
    const name = new TextEncoder().encode(path);
    const packed = await deflate(data);
    const body = packed ?? data;

    // What the file's own header and its line in the directory have in common.
    const facts = new DataView(new ArrayBuffer(26));
    facts.setUint16(0, 20, true); // version needed: 2.0
    facts.setUint16(4, packed ? 8 : 0, true);
    facts.setUint16(6, time, true);
    facts.setUint16(8, date, true);
    facts.setUint32(10, crc32(data), true);
    facts.setUint32(14, body.length, true);
    facts.setUint32(18, data.length, true);
    facts.setUint16(22, name.length, true);
    const common = new Uint8Array(facts.buffer);

    const line = new DataView(new ArrayBuffer(46));
    line.setUint32(0, 0x02014b50, true);
    line.setUint16(4, 20, true); // made by: 2.0
    line.setUint32(42, offset, true);
    const entry = new Uint8Array(line.buffer);
    entry.set(common, 6);

    files.push(Uint8Array.of(0x50, 0x4b, 3, 4), common, name, body);
    directory.push(entry, name);
    offset += 30 + name.length + body.length;
  }

  const size = directory.reduce((n, d) => n + d.length, 0);
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true);
  end.setUint16(8, entries.length, true);
  end.setUint16(10, entries.length, true);
  end.setUint32(12, size, true);
  end.setUint32(16, offset, true);

  const out = new Uint8Array(offset + size + 22);
  let at = 0;
  for (const chunk of [...files, ...directory, new Uint8Array(end.buffer)]) {
    out.set(chunk, at);
    at += chunk.length;
  }
  return out;
}
