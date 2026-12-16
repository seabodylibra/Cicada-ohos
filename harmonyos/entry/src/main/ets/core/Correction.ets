/*
 * Terminology & ASR mishearing correction engine: core span extraction,
 * Pinyin homophone matching (backed by upstream pinyin.tsv), Levenshtein distance,
 * user edit diffing, and non-destructive LineFix application.
 */

import { JsonCodec, JsonValue, jObjGetArr, jObjGetNum, jObjGetStr } from './JsonCodec';
import { LineFix, LineFixApplyHook } from './Models';
import { Languages } from './Support';

export class CorrectionEdit {
  readonly from: string;
  readonly to: string;
  readonly confidence: number;

  constructor(from: string, to: string, confidence: number) {
    this.from = from;
    this.to = to;
    this.confidence = confidence;
  }
}

export enum CorrectionVerdict {
  Apply = 'Apply',
  Ask = 'Ask',
  Drop = 'Drop'
}

export class StringPair {
  readonly first: string;
  readonly second: string;

  constructor(first: string, second: string) {
    this.first = first;
    this.second = second;
  }
}

export class ParsedCorrection {
  readonly translation: string;
  readonly edits: CorrectionEdit[];

  constructor(translation: string, edits: CorrectionEdit[]) {
    this.translation = translation;
    this.edits = edits;
  }
}

export class UserEditResult {
  readonly fix: LineFix;
  readonly heard: string;
  readonly swap: boolean;

  constructor(fix: LineFix, heard: string, swap: boolean) {
    this.fix = fix;
    this.heard = heard;
    this.swap = swap;
  }
}

export class IntRange {
  readonly start: number;
  readonly endExclusive: number;

  constructor(start: number, endExclusive: number) {
    this.start = start;
    this.endExclusive = endExclusive;
  }
}

export class AppliedFixes {
  readonly text: string;
  readonly marks: IntRange[];

  constructor(text: string, marks: IntRange[]) {
    this.text = text;
    this.marks = marks;
  }
}

export class PinyinTable {
  private static map: Map<string, string> = new Map<string, string>();

  static loadTsv(tsvText: string): number {
    const m = new Map<string, string>();
    const lines = tsvText.split(/\r\n|\r|\n/);
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      const tab = line.indexOf('\t');
      if (tab > 0) {
        const ch = line.substring(0, tab);
        const py = line.substring(tab + 1).trim().toLowerCase();
        if (ch.length > 0 && py.length > 0) {
          m.set(ch, py);
        }
      }
    }
    PinyinTable.map = m;
    Correction.pinyinOf = (ch: string): string => PinyinTable.lookup(ch);
    return m.size;
  }

  static lookup(ch: string): string {
    return PinyinTable.map.get(ch) ?? '';
  }
}

export class Correction {
  static readonly APPLY_AT = 0.6;
  static readonly SPELLING_AT = 0.8;
  static readonly ASK_AT = 0.8;

  static pinyinOf: (ch: string) => string = (ch: string): string => PinyinTable.lookup(ch);

  private static readonly INITIALS: string[] = [
    'zh', 'ch', 'sh', 'b', 'p', 'm', 'f', 'd', 't', 'n', 'l', 'g', 'k', 'h', 'j', 'q',
    'x', 'r', 'z', 'c', 's', 'y', 'w'
  ];

  private static isAsciiWordChar(ch: string): boolean {
    if (ch.length === 0) return false;
    const c = ch.charCodeAt(0);
    return (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a);
  }

  private static isAsciiLetter(ch: string): boolean {
    if (ch.length === 0) return false;
    const c = ch.charCodeAt(0);
    return (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a);
  }

  static core(from: string, to: string): StringPair {
    const a = from;
    const b = to;
    let i = 0;
    while (i < Math.min(a.length, b.length) && a.charAt(i) === b.charAt(i)) {
      i++;
    }
    let j = 0;
    while (j < Math.min(a.length, b.length) - i && a.charAt(a.length - 1 - j) === b.charAt(b.length - 1 - j)) {
      j++;
    }
    if ((i < a.length && Correction.isAsciiWordChar(a.charAt(i))) || (i < b.length && Correction.isAsciiWordChar(b.charAt(i)))) {
      while (i > 0 && Correction.isAsciiWordChar(a.charAt(i - 1))) {
        i--;
      }
    }
    if (
      (a.length - j - 1 >= 0 && Correction.isAsciiWordChar(a.charAt(a.length - j - 1))) ||
      (b.length - j - 1 >= 0 && Correction.isAsciiWordChar(b.charAt(b.length - j - 1)))
    ) {
      while (j > 0 && Correction.isAsciiWordChar(a.charAt(a.length - j))) {
        j--;
      }
    }
    while (a.length - j - i < 2 || b.length - j - i < 2) {
      if (j > 0 && !Correction.isAsciiWordChar(a.charAt(a.length - j))) {
        j--;
      } else if (i > 0 && !Correction.isAsciiWordChar(a.charAt(i - 1))) {
        i--;
      } else {
        break;
      }
    }
    return new StringPair(a.substring(i, Math.max(i, a.length - j)), b.substring(i, Math.max(i, b.length - j)));
  }

  static label(f: LineFix): StringPair {
    const c = Correction.core(f.from, f.to);
    return c.first.length === 0 || c.second.length === 0 ? new StringPair(f.from, f.to) : c;
  }

  static decide(
    e: CorrectionEdit,
    known: (a: string, b: string) => boolean,
    rejected: (a: string, b: string) => boolean
  ): CorrectionVerdict {
    const c = Correction.core(e.from, e.to);
    const cf = c.first;
    const ct = c.second;
    if (cf.length === 0 || ct.length === 0 || cf.toLowerCase() === ct.toLowerCase() || rejected(e.from, e.to) || rejected(cf, ct)) {
      return CorrectionVerdict.Drop;
    }
    if (known(e.from, e.to) || known(cf, ct)) {
      return CorrectionVerdict.Apply;
    }
    if (e.confidence < Correction.APPLY_AT) {
      return CorrectionVerdict.Drop;
    }
    const latinFrom = Correction.hasAsciiLetter(cf);
    const latinTo = Correction.hasAsciiLetter(ct);
    if (!latinFrom && !latinTo && Correction.han(cf) && Correction.han(ct) && Correction.soundsAlike(cf, ct)) {
      return CorrectionVerdict.Apply;
    }
    if (
      latinFrom &&
      latinTo &&
      Correction.allAscii(cf) &&
      Correction.allAscii(ct) &&
      e.confidence >= Correction.SPELLING_AT &&
      Correction.distance(cf.toLowerCase(), ct.toLowerCase()) <= 2
    ) {
      return CorrectionVerdict.Apply;
    }
    if (latinTo && e.confidence >= Correction.ASK_AT && Correction.nameShaped(ct)) {
      return CorrectionVerdict.Ask;
    }
    return CorrectionVerdict.Drop;
  }

  private static hasAsciiLetter(s: string): boolean {
    for (let i = 0; i < s.length; i++) {
      if (Correction.isAsciiLetter(s.charAt(i))) return true;
    }
    return false;
  }

  private static allAscii(s: string): boolean {
    for (let i = 0; i < s.length; i++) {
      if (s.charCodeAt(i) >= 128) return false;
    }
    return true;
  }

  static nameShaped(s: string): boolean {
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      if ((c >= 0x41 && c <= 0x5a) || (c >= 0x30 && c <= 0x39)) {
        return true;
      }
    }
    return false;
  }

  static translation(heard: string, word: string): boolean {
    return Correction.han(heard) && Correction.hasAsciiLetter(word) && Correction.allAscii(word) && !Correction.nameShaped(word);
  }

  static pinyin(s: string): string[] {
    const out: string[] = [];
    for (let i = 0; i < s.length; i++) {
      out.push(Correction.pinyinOf(s.charAt(i)).trim().toLowerCase());
    }
    return out;
  }

  private static splitSyllable(syl: string): StringPair {
    for (let i = 0; i < Correction.INITIALS.length; i++) {
      const init = Correction.INITIALS[i];
      if (syl.startsWith(init)) {
        return new StringPair(init, syl.substring(init.length));
      }
    }
    return new StringPair('', syl);
  }

  static soundsAlike(a: string, b: string): boolean {
    const x = Correction.pinyin(a);
    const y = Correction.pinyin(b);
    if (x.length !== y.length || x.length === 0) {
      return false;
    }
    for (let i = 0; i < x.length; i++) {
      if (x[i].length === 0 || y[i].length === 0) {
        return false;
      }
    }
    let score = 0.0;
    for (let i = 0; i < x.length; i++) {
      const p = x[i];
      const q = y[i];
      if (p === q) {
        score += 1.0;
        continue;
      }
      const sp1 = Correction.splitSyllable(p);
      const sp2 = Correction.splitSyllable(q);
      if (sp1.first === sp2.first || sp1.second === sp2.second || sp1.second.replace(/ng/g, 'n') === sp2.second.replace(/ng/g, 'n')) {
        score += 0.5;
      }
    }
    return score / x.length >= 0.75;
  }

  static han(s: string): boolean {
    if (s.length === 0) {
      return false;
    }
    for (let i = 0; i < s.length; i++) {
      const cp = s.codePointAt(i);
      if (cp === undefined || !Languages.isIdeographic(cp)) {
        return false;
      }
      if (cp > 0xffff) i++;
    }
    return true;
  }

  static distance(a: string, b: string): number {
    const row: number[] = [];
    for (let j = 0; j <= b.length; j++) {
      row.push(j);
    }
    for (let i = 0; i < a.length; i++) {
      let prev = row[0];
      row[0] = i + 1;
      for (let j = 0; j < b.length; j++) {
        const cur = row[j + 1];
        const cost = a.charAt(i) === b.charAt(j) ? 0 : 1;
        row[j + 1] = Math.min(row[j + 1] + 1, row[j] + 1, prev + cost);
        prev = cur;
      }
    }
    return row[b.length];
  }

  static parse(reply: string, subtitle: string): ParsedCorrection | null {
    const open = reply.indexOf('{');
    const close = reply.lastIndexOf('}');
    if (open < 0 || close <= open) {
      return null;
    }
    const o = JsonCodec.parseObject(reply.substring(open, close + 1));
    if (o === null) {
      return null;
    }
    const translation = jObjGetStr(o, 'translation');
    if (translation === null) {
      return null;
    }
    const edits: CorrectionEdit[] = [];
    const arr = jObjGetArr(o, 'fixes');
    for (let i = 0; i < arr.length; i++) {
      const m = arr[i].asObject();
      if (m === null) continue;
      const from = jObjGetStr(m, 'from');
      const to = jObjGetStr(m, 'to');
      if (from === null || to === null || from.length === 0 || from === to || !subtitle.includes(from)) {
        continue;
      }
      edits.push(new CorrectionEdit(from, to, jObjGetNum(m, 'confidence') ?? 0.0));
    }
    return new ParsedCorrection(translation.trim(), edits);
  }

  static merge(oldFixes: LineFix[], newFixes: LineFix[]): LineFix[] {
    const kept: LineFix[] = [];
    for (let i = 0; i < oldFixes.length; i++) {
      if (oldFixes[i].off === true || oldFixes[i].user === true) {
        kept.push(oldFixes[i]);
      }
    }
    const out: LineFix[] = kept.slice();
    for (let i = 0; i < newFixes.length; i++) {
      const n = newFixes[i];
      const c = Correction.core(n.from, n.to).first;
      let dup = false;
      for (let j = 0; j < kept.length; j++) {
        if (kept[j].from === n.from || Correction.core(kept[j].from, kept[j].to).first === c) {
          dup = true;
          break;
        }
      }
      if (!dup) {
        out.push(n);
      }
    }
    return out;
  }

  static userEdit(shown: string, edited: string, src: string, fixes: LineFix[]): UserEditResult | null {
    const next = edited.trim();
    if (next.length === 0 || next === shown) {
      return null;
    }
    const a = Array.from(shown);
    const b = Array.from(next);
    let p = 0;
    while (p < Math.min(a.length, b.length) && a[p] === b[p]) p++;
    let q = 0;
    while (q < Math.min(a.length, b.length) - p && a[a.length - 1 - q] === b[b.length - 1 - q]) q++;
    const swap = a.length - p - q > 0 && b.length - p - q > 0;

    const tokens: IntRange[] = [];
    let k = 0;
    while (k < a.length) {
      let e = k + 1;
      if (Correction.isAsciiWordChar(a[k])) {
        while (e < a.length && Correction.isAsciiWordChar(a[e])) e++;
      }
      tokens.push(new IntRange(k, e));
      k = e;
    }

    let start = p;
    let end = a.length - q;
    for (let t = 0; t < tokens.length; t++) {
      if (start >= tokens[t].start && start < tokens[t].endExclusive) {
        start = tokens[t].start;
        break;
      }
    }
    if (end > start) {
      for (let t = 0; t < tokens.length; t++) {
        if (end - 1 >= tokens[t].start && end - 1 < tokens[t].endExclusive) {
          end = tokens[t].endExclusive;
          break;
        }
      }
    }

    const spanStr = (): string => a.slice(start, end).join('');
    const replStr = (): string => b.slice(start, b.length - (a.length - end)).join('');
    const countOcc = (x: string): number => {
      if (x.length === 0) return 0;
      let n = 0;
      let at = shown.indexOf(x);
      while (at >= 0) {
        n++;
        at = shown.indexOf(x, at + x.length);
      }
      return n;
    };
    const hasLetterOrDigit = (s: string): boolean => {
      for (let idx = 0; idx < s.length; idx++) {
        const cp = s.codePointAt(idx);
        if (cp !== undefined && Languages.isLetterOrDigit(cp)) return true;
        if (cp !== undefined && cp > 0xffff) idx++;
      }
      return false;
    };

    while (!hasLetterOrDigit(spanStr()) || countOcc(spanStr()) !== 1 || replStr().length === 0) {
      let before: IntRange | null = null;
      for (let t = tokens.length - 1; t >= 0; t--) {
        if (tokens[t].endExclusive <= start) {
          before = tokens[t];
          break;
        }
      }
      let after: IntRange | null = null;
      for (let t = 0; t < tokens.length; t++) {
        if (tokens[t].start >= end) {
          after = tokens[t];
          break;
        }
      }
      if (before !== null) {
        start = before.start;
      } else if (after !== null) {
        end = after.endExclusive;
      } else {
        break;
      }
    }

    const from = spanStr();
    const to = replStr();
    if (from.length === 0 || from === to) {
      return null;
    }
    let heard = from;
    if (!src.includes(from)) {
      for (let i = 0; i < fixes.length; i++) {
        if (fixes[i].applied && from.includes(fixes[i].to)) {
          heard = Correction.core(fixes[i].from, fixes[i].to).first;
          break;
        }
      }
    }
    return new UserEditResult(new LineFix(from, to, null, null, true), heard, swap);
  }

  static word(s: string, text: string): number | null {
    if (s.length === 0) {
      return null;
    }
    let from = 0;
    while (from < text.length) {
      const at = text.indexOf(s, from);
      if (at < 0) {
        return null;
      }
      const end = at + s.length;
      const before = at > 0 && Correction.isAsciiWordChar(text.charAt(at - 1));
      const after = end < text.length && Correction.isAsciiWordChar(text.charAt(end));
      if (!(Correction.isAsciiWordChar(s.charAt(0)) && before) && !(Correction.isAsciiWordChar(s.charAt(s.length - 1)) && after)) {
        return at;
      }
      from = at + 1;
    }
    return null;
  }

  static apply(fixes: LineFix[], src: string): AppliedFixes {
    let text = src;
    const spanWords: string[] = [];
    const spanOffsets: number[] = [];
    const ordered: LineFix[] = [];
    for (let i = 0; i < fixes.length; i++) {
      if (fixes[i].user !== true) ordered.push(fixes[i]);
    }
    for (let i = 0; i < fixes.length; i++) {
      if (fixes[i].user === true) ordered.push(fixes[i]);
    }
    for (let i = 0; i < ordered.length; i++) {
      const f = ordered[i];
      if (!f.applied || f.from.length === 0) {
        continue;
      }
      const wordIdx = Correction.word(f.from, text);
      const start = wordIdx !== null ? wordIdx : text.indexOf(f.from);
      if (start < 0) {
        continue;
      }
      const delta = f.to.length - f.from.length;
      for (let k = 0; k < spanOffsets.length; k++) {
        if (spanOffsets[k] > start) {
          spanOffsets[k] += delta;
        }
      }
      text = text.substring(0, start) + f.to + text.substring(start + f.from.length);
      spanWords.push(f.to);
      spanOffsets.push(start);
    }
    const marks: IntRange[] = [];
    for (let k = 0; k < spanWords.length; k++) {
      const w = spanWords[k];
      const o = spanOffsets[k];
      if (w.length > 0 && o + w.length <= text.length) {
        marks.push(new IntRange(o, o + w.length));
      }
    }
    marks.sort((a: IntRange, b: IntRange) => a.start - b.start);
    return new AppliedFixes(text, marks);
  }
}

LineFixApplyHook.applyFn = (fixes: LineFix[], src: string): string => Correction.apply(fixes, src).text;
