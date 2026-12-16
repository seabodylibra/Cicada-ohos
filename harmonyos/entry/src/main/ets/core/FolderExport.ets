/*
 * Obsidian-compatible Markdown folder export formatter (YAML frontmatter + safe filenames)
 * matching upstream Tests/fixtures/folder-export/ byte-for-byte.
 */

import { TranscriptExport } from './Export';
import { JsonCodec, JsonValue, jObjGetArr, jObjGetObj, jObjGetStr } from './JsonCodec';
import { Session } from './Models';
import { Iso8601, Utf8Codec } from './Support';

class ShiftedDateInfo {
  readonly d: Date;
  readonly offsetMin: number;

  constructor(d: Date, offsetMin: number) {
    this.d = d;
    this.offsetMin = offsetMin;
  }
}

export class FolderExportFormat {
  private static readonly BANNED_CHARS = '/\\:*?"<>|#^[]';

  static sessionName(s: Session): string {
    const isRenamed = s.renamed !== null ? s.renamed : !s.title.startsWith('会议 ');
    if (isRenamed) {
      return s.title;
    }
    if (s.notes !== null && s.notes.title !== null && s.notes.title.length > 0) {
      return s.notes.title;
    }
    if (s.sourceFile !== null) {
      const dot = s.sourceFile.lastIndexOf('.');
      return dot > 0 ? s.sourceFile.substring(0, dot) : s.sourceFile;
    }
    return '';
  }

  static safeName(name: string): string {
    const spaced: string[] = [];
    for (let i = 0; i < name.length; i++) {
      const cp = name.codePointAt(i);
      if (cp === undefined) continue;
      const ch = cp > 0xffff ? name.substring(i, i + 2) : name.charAt(i);
      if (cp > 0xffff) i++;
      if (cp < 0x20 || (ch.length === 1 && FolderExportFormat.BANNED_CHARS.includes(ch))) {
        spaced.push(' ');
      } else {
        spaced.push(ch);
      }
    }
    let out = FolderExportFormat.trimEdges(spaced.join('').split(/[\s\u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]+/).filter((x: string) => x.length > 0).join(' '));
    if (Utf8Codec.encode(out).length > 120) {
      const cut: string[] = [];
      let bytes = 0;
      for (let i = 0; i < out.length; i++) {
        const cp = out.codePointAt(i);
        if (cp === undefined) continue;
        const ch = cp > 0xffff ? out.substring(i, i + 2) : out.charAt(i);
        if (cp > 0xffff) i++;
        const len = Utf8Codec.encode(ch).length;
        if (bytes + len > 120) break;
        bytes += len;
        cut.push(ch);
      }
      out = FolderExportFormat.trimEdges(cut.join(''));
    }
    return out;
  }

  private static trimEdges(s: string): string {
    return s.replace(/^[ .]+|[ .]+$/g, '');
  }

  static stem(s: Session, tzOffsetMinutes: number | null = null): string {
    const date = FolderExportFormat.formatDateCompact(s.startedAtMs, tzOffsetMinutes);
    const safe = FolderExportFormat.safeName(FolderExportFormat.sessionName(s));
    return safe.length === 0 ? date : `${date} ${safe}`;
  }

  static fileName(stem: string, taken: (name: string) => boolean): string {
    let n = 1;
    while (true) {
      const candidate = n === 1 ? `${stem}.md` : `${stem} ${n}.md`;
      if (!taken(candidate)) {
        return candidate;
      }
      n++;
    }
  }

  static quote(s: string): string {
    const out: string[] = ['"'];
    for (let i = 0; i < s.length; i++) {
      const cp = s.codePointAt(i);
      if (cp === undefined) continue;
      const ch = cp > 0xffff ? s.substring(i, i + 2) : s.charAt(i);
      if (cp > 0xffff) i++;
      if (cp === 0x5c) out.push('\\\\');
      else if (cp === 0x22) out.push('\\"');
      else if (cp === 0x0a) out.push('\\n');
      else if (cp === 0x0d) out.push('\\r');
      else if (cp === 0x09) out.push('\\t');
      else if (cp < 0x20) out.push('\\u' + cp.toString(16).padStart(4, '0'));
      else out.push(ch);
    }
    out.push('"');
    return out.join('');
  }

  static frontmatter(s: Session, tzOffsetMinutes: number | null = null): string {
    const ended = s.endedAtMs ?? s.startedAtMs;
    const langSet = new Set<string>();
    for (let i = 0; i < s.lines.length; i++) {
      langSet.add(s.lines[i].srcLang);
    }
    const languages: string[] = [];
    langSet.forEach((l: string) => languages.push(l));
    languages.sort((a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0));

    const notesStatus = s.notes === null ? 'none' : (s.notes.isEmpty ? 'none' : (s.notes.final ? 'final' : 'draft'));
    const minutes = Math.max(0, Math.floor((ended - s.startedAtMs) / 60000));
    return '---\n' +
      'cicada: 1\n' +
      `id: ${FolderExportFormat.quote(s.id)}\n` +
      `title: ${FolderExportFormat.quote(FolderExportFormat.sessionName(s))}\n` +
      `started: ${FolderExportFormat.quote(FolderExportFormat.formatIsoLocal(s.startedAtMs, tzOffsetMinutes))}\n` +
      `ended: ${FolderExportFormat.quote(FolderExportFormat.formatIsoLocal(ended, tzOffsetMinutes))}\n` +
      `minutes: ${minutes}\n` +
      `languages: [${languages.map((l: string) => FolderExportFormat.quote(l)).join(', ')}]\n` +
      `source: ${FolderExportFormat.quote(s.sourceFile === null ? 'meeting' : 'file')}\n` +
      `notes: ${FolderExportFormat.quote(notesStatus)}\n` +
      'tags: ["cicada"]\n' +
      '---\n';
  }

  static document(s: Session, tzOffsetMinutes: number | null = null): string {
    return FolderExportFormat.frontmatter(s, tzOffsetMinutes) + TranscriptExport.markdown(s);
  }

  private static shiftedDate(epochMs: number, tzOffsetMinutes: number | null): ShiftedDateInfo {
    const offsetMin = tzOffsetMinutes !== null ? tzOffsetMinutes : -new Date(epochMs).getTimezoneOffset();
    return new ShiftedDateInfo(new Date(epochMs + offsetMin * 60000), offsetMin);
  }

  private static formatDateCompact(epochMs: number, tzOffsetMinutes: number | null): string {
    const info = FolderExportFormat.shiftedDate(epochMs, tzOffsetMinutes);
    const d = info.d;
    const yyyy = String(d.getUTCFullYear()).padStart(4, '0');
    const mm = String(d.getUTCMonth() + 1).padStart(2, '0');
    const dd = String(d.getUTCDate()).padStart(2, '0');
    const hh = String(d.getUTCHours()).padStart(2, '0');
    const mi = String(d.getUTCMinutes()).padStart(2, '0');
    return `${yyyy}-${mm}-${dd} ${hh}${mi}`;
  }

  private static formatIsoLocal(epochMs: number, tzOffsetMinutes: number | null): string {
    const info = FolderExportFormat.shiftedDate(epochMs, tzOffsetMinutes);
    const d = info.d;
    const yyyy = String(d.getUTCFullYear()).padStart(4, '0');
    const mm = String(d.getUTCMonth() + 1).padStart(2, '0');
    const dd = String(d.getUTCDate()).padStart(2, '0');
    const hh = String(d.getUTCHours()).padStart(2, '0');
    const mi = String(d.getUTCMinutes()).padStart(2, '0');
    const ss = String(d.getUTCSeconds()).padStart(2, '0');
    const sign = info.offsetMin >= 0 ? '+' : '-';
    const abs = Math.abs(info.offsetMin);
    const oh = String(Math.floor(abs / 60)).padStart(2, '0');
    const om = String(abs % 60).padStart(2, '0');
    return `${yyyy}-${mm}-${dd}T${hh}:${mi}:${ss}${sign}${oh}:${om}`;
  }
}

export class FolderExportIndex {
  folder: string;
  files: Map<string, string>;
  uris: Map<string, string>;
  pending: string[];
  lastFile: string | null;
  lastAtMs: number | null;

  constructor(
    folder: string = '',
    files: Map<string, string> = new Map<string, string>(),
    uris: Map<string, string> = new Map<string, string>(),
    pending: string[] = [],
    lastFile: string | null = null,
    lastAtMs: number | null = null
  ) {
    this.folder = folder;
    this.files = files;
    this.uris = uris;
    this.pending = pending;
    this.lastFile = lastFile;
    this.lastAtMs = lastAtMs;
  }

  toJsonText(): string {
    const m = new Map<string, JsonValue>();
    m.set('folder', JsonValue.str(this.folder));
    const fm = new Map<string, JsonValue>();
    this.files.forEach((v: string, k: string) => fm.set(k, JsonValue.str(v)));
    m.set('files', JsonValue.obj(fm));
    const um = new Map<string, JsonValue>();
    this.uris.forEach((v: string, k: string) => um.set(k, JsonValue.str(v)));
    m.set('uris', JsonValue.obj(um));
    m.set('pending', JsonValue.arr(this.pending.map((p: string) => JsonValue.str(p))));
    if (this.lastFile !== null) m.set('lastFile', JsonValue.str(this.lastFile));
    if (this.lastAtMs !== null) m.set('lastAt', JsonValue.str(Iso8601.write(this.lastAtMs)));
    return JsonCodec.writeObj(m, true, false);
  }

  static fromJsonText(text: string): FolderExportIndex {
    const o = JsonCodec.parseObject(text);
    if (o === null) return new FolderExportIndex();
    const readMap = (obj: Map<string, JsonValue> | null): Map<string, string> => {
      const res = new Map<string, string>();
      if (obj !== null) {
        obj.forEach((v: JsonValue, k: string) => {
          const s = v.asString();
          if (s !== null) res.set(k, s);
        });
      }
      return res;
    };
    const pending: string[] = [];
    const rawP = jObjGetArr(o, 'pending');
    for (let i = 0; i < rawP.length; i++) {
      const s = rawP[i].asString();
      if (s !== null) pending.push(s);
    }
    return new FolderExportIndex(
      jObjGetStr(o, 'folder') ?? '',
      readMap(jObjGetObj(o, 'files')),
      readMap(jObjGetObj(o, 'uris')),
      pending,
      jObjGetStr(o, 'lastFile'),
      Iso8601.read(jObjGetStr(o, 'lastAt'))
    );
  }
}
