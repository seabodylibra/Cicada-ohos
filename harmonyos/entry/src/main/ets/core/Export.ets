/*
 * Official Cicada export formats: Markdown (.md), SubRip (.srt), and Word (.docx)
 * with pure-ArkTS ZIP/CRC32 packaging (zero third-party dependencies).
 */

import { MeetingNotes, Session } from './Models';
import { SessionStore } from './SessionStore';
import { SpeakerLabels } from './Speakers';
import { Strings } from './Strings';
import { Languages, Utf8Codec } from './Support';

class ZipPart {
  readonly name: string;
  readonly data: Uint8Array;

  constructor(name: string, data: Uint8Array) {
    this.name = name;
    this.data = data;
  }
}

export class TranscriptExport {
  static header(s: Session): string {
    const mins = Math.trunc(s.durationSeconds / 60.0);
    const d = new Date(s.startedAtMs);
    const yyyy = d.getFullYear();
    const mo = d.getMonth() + 1;
    const da = d.getDate();
    const hh = String(d.getHours()).padStart(2, '0');
    const mi = String(d.getMinutes()).padStart(2, '0');
    const at = Strings.language === 'zh-Hans'
      ? `${yyyy}年${mo}月${da}日 ${hh}:${mi}`
      : `${yyyy}-${String(mo).padStart(2, '0')}-${String(da).padStart(2, '0')} ${hh}:${mi}`;
    const dur = mins < 1 ? Strings.L('不到 1 分钟') : Strings.LF('%lld 分钟', mins);
    return `${at} · ${dur}`;
  }

  static notesMarkdown(n: MeetingNotes | null): string {
    if (n === null || n.isEmpty) {
      return '';
    }
    const out: string[] = [`## ${Strings.L('纪要')}\n\n${n.summary}\n\n`];
    for (let i = 0; i < n.topics.length; i++) {
      const t = n.topics[i];
      out.push(`### ${Languages.clock(t.start)} ${t.title}\n\n`);
      if (t.summary.length > 0) {
        out.push(`${t.summary}\n\n`);
      }
      for (let pi = 0; pi < t.points.length; pi++) {
        out.push(`- ${t.points[pi]}\n`);
      }
      if (t.fishbone !== null) {
        out.push(`\n**${t.fishbone.question}**\n\n`);
        for (let bi = 0; bi < t.fishbone.branches.length; bi++) {
          const br = t.fishbone.branches[bi];
          out.push(`- ${br.label}：${br.detail}\n`);
        }
      }
      out.push('\n');
    }
    if (n.conclusions.length > 0) {
      out.push(`### ${Strings.L('结论')}\n\n`);
      for (let i = 0; i < n.conclusions.length; i++) {
        out.push(`- ${n.conclusions[i].text}\n`);
      }
      out.push('\n');
    }
    if (n.todos.length > 0) {
      out.push(`### ${Strings.L('待办')}\n\n`);
      for (let i = 0; i < n.todos.length; i++) {
        out.push(`- [ ] ${n.todos[i].withOwner}\n`);
      }
      out.push('\n');
    }
    if (n.terms.length > 0) {
      out.push(`### ${Strings.L('人名和术语')}\n\n`);
      for (let i = 0; i < n.terms.length; i++) {
        out.push(`- **${n.terms[i].name}** ${n.terms[i].note}\n`);
      }
      out.push('\n');
    }
    return out.join('');
  }

  static markdown(s: Session): string {
    const out: string[] = [`# ${SessionStore.displayTitle(s)}\n\n${TranscriptExport.header(s)}\n\n`];
    const notes = TranscriptExport.notesMarkdown(s.notes);
    if (notes.length > 0) {
      out.push(notes);
      out.push(`## ${Strings.L('文字记录')}\n\n`);
    }
    const numbers = SpeakerLabels.numbers(s.lines);
    const names = SpeakerLabels.names(s);
    for (let i = 0; i < s.lines.length; i++) {
      const l = s.lines[i];
      const who = SpeakerLabels.saysWho(s, numbers) ? ' ' + SpeakerLabels.speakerName(l, numbers, names) : '';
      const shown = l.shown;
      out.push(`**[${Languages.clock(l.t)}]${who}**  \n${shown}\n`);
      if (l.dst !== null && l.dst.length > 0 && l.dst !== shown) {
        out.push(`> ${l.dst}\n`);
      }
      out.push('\n');
    }
    return out.join('');
  }

  static srt(s: Session): string {
    const ts = (t: number): string => {
      const ms = Math.round(Math.max(0.0, t) * 1000);
      const hh = String(Math.floor(ms / 3600000)).padStart(2, '0');
      const mm = String(Math.floor((ms / 60000) % 60)).padStart(2, '0');
      const ss = String(Math.floor((ms / 1000) % 60)).padStart(2, '0');
      const rem = String(ms % 1000).padStart(3, '0');
      return `${hh}:${mm}:${ss},${rem}`;
    };
    const out: string[] = [];
    for (let i = 0; i < s.lines.length; i++) {
      const l = s.lines[i];
      const next = i + 1 < s.lines.length ? s.lines[i + 1].t : l.t + 4;
      const end = Math.max(l.t + 1, Math.min(next, l.t + 8));
      const tag = l.speaker === 'me' ? `[${Strings.L('同传')}] ` : '';
      const shown = l.shown;
      out.push(`${i + 1}\n${ts(l.t)} --> ${ts(end)}\n${tag}${shown}\n`);
      if (l.dst !== null && l.dst.length > 0 && l.dst !== shown) {
        out.push(`${l.dst}\n`);
      }
      out.push('\n');
    }
    return out.join('');
  }

  static docx(s: Session): Uint8Array {
    const body: string[] = [];
    const add = (text: string, size: number, bold: boolean = false, color: string = '000000', after: number = 4.0): void => {
      const esc = text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
      const bTag = bold ? '<w:b/>' : '';
      body.push(
        `<w:p><w:pPr><w:spacing w:after="${Math.trunc(after * 20)}"/></w:pPr><w:r><w:rPr>` +
        `${bTag}<w:color w:val="${color}"/><w:sz w:val="${Math.trunc(size * 2)}"/></w:rPr>` +
        `<w:t xml:space="preserve">${esc}</w:t></w:r></w:p>`
      );
    };

    add(SessionStore.displayTitle(s), 20.0, true, '000000', 6.0);
    add(TranscriptExport.header(s), 10.0, false, '555555', 14.0);
    const n = s.notes;
    if (n !== null && !n.isEmpty) {
      add(Strings.L('纪要'), 15.0, true, '000000', 6.0);
      add(n.summary, 11.0, false, '000000', 10.0);
      for (let i = 0; i < n.topics.length; i++) {
        const t = n.topics[i];
        add(`${Languages.clock(t.start)}  ${t.title}`, 12.0, true, '000000', 3.0);
        if (t.summary.length > 0) add(t.summary, 11.0, false, '555555', 3.0);
        for (let pi = 0; pi < t.points.length; pi++) add(`• ${t.points[pi]}`, 11.0, false, '000000', 2.0);
        if (t.fishbone !== null) {
          add(t.fishbone.question, 11.0, true, '000000', 2.0);
          for (let bi = 0; bi < t.fishbone.branches.length; bi++) {
            const br = t.fishbone.branches[bi];
            add(`  – ${br.label}：${br.detail}`, 11.0, false, '000000', 2.0);
          }
        }
        add('', 6.0, false, '000000', 4.0);
      }
      if (n.conclusions.length > 0) {
        add(Strings.L('结论'), 12.0, true, '000000', 3.0);
        for (let i = 0; i < n.conclusions.length; i++) add(`• ${n.conclusions[i].text}`, 11.0, false, '000000', 2.0);
      }
      if (n.todos.length > 0) {
        add(Strings.L('待办'), 12.0, true, '000000', 3.0);
        for (let i = 0; i < n.todos.length; i++) add(`☐ ${n.todos[i].withOwner}`, 11.0, false, '000000', 2.0);
      }
      add(Strings.L('文字记录'), 15.0, true, '000000', 6.0);
    }
    const numbers = SpeakerLabels.numbers(s.lines);
    const names = SpeakerLabels.names(s);
    for (let i = 0; i < s.lines.length; i++) {
      const l = s.lines[i];
      const who = SpeakerLabels.saysWho(s, numbers) ? ' ' + SpeakerLabels.speakerName(l, numbers, names) : '';
      add(`[${Languages.clock(l.t)}]${who}`, 9.0, true, '555555', 2.0);
      const shown = l.shown;
      add(shown, 11.0, false, '000000', 2.0);
      if (l.dst !== null && l.dst.length > 0 && l.dst !== shown) {
        add(l.dst, 11.0, false, '4D4D4D', 10.0);
      }
    }

    const docXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
      `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>${body.join('')}` +
      '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr></w:body></w:document>';
    const typesXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
      '<Default Extension="xml" ContentType="application/xml"/>' +
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>';
    const relsXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>';

    return TranscriptExport.packZipStore([
      new ZipPart('[Content_Types].xml', Utf8Codec.encode(typesXml)),
      new ZipPart('_rels/.rels', Utf8Codec.encode(relsXml)),
      new ZipPart('word/document.xml', Utf8Codec.encode(docXml))
    ]);
  }

  static fileName(s: Session, ext: string): string {
    return SessionStore.displayTitle(s).replace(/[\\/:*?"<>|]/g, '-') + '.' + ext;
  }

  private static crcTable: Uint32Array | null = null;

  private static crc32(data: Uint8Array): number {
    if (TranscriptExport.crcTable === null) {
      const t = new Uint32Array(256);
      for (let i = 0; i < 256; i++) {
        let c = i;
        for (let k = 0; k < 8; k++) {
          c = (c & 1) !== 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
        }
        t[i] = c >>> 0;
      }
      TranscriptExport.crcTable = t;
    }
    const table = TranscriptExport.crcTable;
    let crc = 0xffffffff;
    for (let i = 0; i < data.length; i++) {
      crc = table[(crc ^ data[i]) & 0xff] ^ (crc >>> 8);
    }
    return (crc ^ 0xffffffff) >>> 0;
  }

  private static packZipStore(parts: ZipPart[]): Uint8Array {
    const localChunks: Uint8Array[] = [];
    const centralChunks: Uint8Array[] = [];
    let offset = 0;

    for (let i = 0; i < parts.length; i++) {
      const nameBytes = Utf8Codec.encode(parts[i].name);
      const data = parts[i].data;
      const crc = TranscriptExport.crc32(data);

      const local = new Uint8Array(30 + nameBytes.length + data.length);
      const lv = new DataView(local.buffer);
      lv.setUint32(0, 0x04034b50, true);
      lv.setUint16(4, 20, true);
      lv.setUint16(6, 0x0800, true);
      lv.setUint16(8, 0, true);
      lv.setUint16(10, 0, true);
      lv.setUint16(12, 0, true);
      lv.setUint32(14, crc, true);
      lv.setUint32(18, data.length, true);
      lv.setUint32(22, data.length, true);
      lv.setUint16(26, nameBytes.length, true);
      lv.setUint16(28, 0, true);
      local.set(nameBytes, 30);
      local.set(data, 30 + nameBytes.length);
      localChunks.push(local);

      const central = new Uint8Array(46 + nameBytes.length);
      const cv = new DataView(central.buffer);
      cv.setUint32(0, 0x02014b50, true);
      cv.setUint16(4, 20, true);
      cv.setUint16(6, 20, true);
      cv.setUint16(8, 0x0800, true);
      cv.setUint16(10, 0, true);
      cv.setUint16(12, 0, true);
      cv.setUint16(14, 0, true);
      cv.setUint32(16, crc, true);
      cv.setUint32(20, data.length, true);
      cv.setUint32(24, data.length, true);
      cv.setUint16(28, nameBytes.length, true);
      cv.setUint16(30, 0, true);
      cv.setUint16(32, 0, true);
      cv.setUint16(34, 0, true);
      cv.setUint16(36, 0, true);
      cv.setUint32(38, 0, true);
      cv.setUint32(42, offset, true);
      central.set(nameBytes, 46);
      centralChunks.push(central);

      offset += local.length;
    }

    let centralSize = 0;
    for (let i = 0; i < centralChunks.length; i++) centralSize += centralChunks[i].length;

    const eocd = new Uint8Array(22);
    const ev = new DataView(eocd.buffer);
    ev.setUint32(0, 0x06054b50, true);
    ev.setUint16(4, 0, true);
    ev.setUint16(6, 0, true);
    ev.setUint16(8, parts.length, true);
    ev.setUint16(10, parts.length, true);
    ev.setUint32(12, centralSize, true);
    ev.setUint32(16, offset, true);
    ev.setUint16(20, 0, true);

    const out = new Uint8Array(offset + centralSize + 22);
    let pos = 0;
    for (let i = 0; i < localChunks.length; i++) {
      out.set(localChunks[i], pos);
      pos += localChunks[i].length;
    }
    for (let i = 0; i < centralChunks.length; i++) {
      out.set(centralChunks[i], pos);
      pos += centralChunks[i].length;
    }
    out.set(eocd, pos);
    return out;
  }
}
