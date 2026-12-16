/*
 * User glossary / misheard term vocabulary (vocabulary.json) with NFKC normalization,
 * recency-sorted prompt lines, and batch `Word = heard1, heard2` import.
 */

import { Correction, StringPair } from './Correction';
import { JsonCodec, JsonValue, jObjGetArr, jObjGetInt, jObjGetStr } from './JsonCodec';
import { Iso8601, Log } from './Support';

export class VocabularyTerm {
  readonly word: string;
  readonly heard: string[];
  readonly source: string;
  readonly fixes: number;
  readonly usedMs: number | null;

  constructor(
    word: string,
    heard: string[] = [],
    source: string = 'user',
    fixes: number = 0,
    usedMs: number | null = null
  ) {
    this.word = word;
    this.heard = heard;
    this.source = source;
    this.fixes = fixes;
    this.usedMs = usedMs;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('word', JsonValue.str(this.word));
    m.set('heard', JsonValue.arr(this.heard.map((h: string) => JsonValue.str(h))));
    m.set('source', JsonValue.str(this.source));
    m.set('fixes', JsonValue.num(this.fixes));
    if (this.usedMs !== null) {
      m.set('used', JsonValue.str(Iso8601.write(this.usedMs)));
    }
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): VocabularyTerm {
    const heard: string[] = [];
    const arr = jObjGetArr(m, 'heard');
    for (let i = 0; i < arr.length; i++) {
      const s = arr[i].asString();
      if (s !== null) heard.push(s);
    }
    return new VocabularyTerm(
      jObjGetStr(m, 'word') ?? '',
      heard,
      jObjGetStr(m, 'source') ?? 'user',
      jObjGetInt(m, 'fixes') ?? 0,
      Iso8601.read(jObjGetStr(m, 'used'))
    );
  }
}

export class VocabularyImportResult {
  added: number = 0;
  updated: number = 0;
  skipped: number[] = [];
}

export class VocabularyEntry {
  readonly line: number;
  readonly word: string;
  readonly heard: string[];

  constructor(line: number, word: string, heard: string[]) {
    this.line = line;
    this.word = word;
    this.heard = heard;
  }
}

export class Vocabulary {
  static readonly LIMIT = 300;

  private list: VocabularyTerm[] = [];
  private readonly saveFn: ((json: string) => void) | null;
  private listeners: (() => void)[] = [];

  constructor(initialJson: string | null = null, saveFn: ((json: string) => void) | null = null) {
    this.saveFn = saveFn;
    if (initialJson !== null) {
      this.loadJson(initialJson);
    }
  }

  loadJson(jsonText: string): void {
    const arr = JsonCodec.parseArray(jsonText);
    if (arr === null) {
      return;
    }
    const out: VocabularyTerm[] = [];
    for (let i = 0; i < arr.length; i++) {
      const o = arr[i].asObject();
      if (o !== null) {
        out.push(VocabularyTerm.fromJson(o));
      }
    }
    this.list = out;
  }

  get terms(): VocabularyTerm[] {
    return this.list.slice();
  }

  onChange(listener: () => void): void {
    this.listeners.push(listener);
  }

  private commit(next: VocabularyTerm[]): void {
    this.list = next;
    if (this.saveFn !== null) {
      try {
        this.saveFn(JsonCodec.write(JsonValue.arr(this.list.map((t: VocabularyTerm) => t.toJson()))));
      } catch (_e) {
        Log.d('vocabulary: save failed');
      }
    }
    const snap = this.listeners.slice();
    for (let i = 0; i < snap.length; i++) {
      snap[i]();
    }
  }

  knows(heard: string, word: string): boolean {
    const h = Vocabulary.key(heard);
    const w = Vocabulary.key(word);
    for (let i = 0; i < this.list.length; i++) {
      const t = this.list[i];
      if (Vocabulary.key(t.word) === w) {
        for (let j = 0; j < t.heard.length; j++) {
          if (Vocabulary.key(t.heard[j]) === h) {
            return true;
          }
        }
      }
    }
    return false;
  }

  confirm(heard: string, word: string, source: string = 'live'): void {
    if (heard.length === 0) {
      const w = word.trim();
      if (w.length > 0) {
        this.addInternal('', w, source);
      }
      return;
    }
    const pair = Vocabulary.learnable(heard, word);
    if (pair === null) {
      return;
    }
    if (source !== 'user' && Correction.translation(pair.first, pair.second)) {
      return;
    }
    this.addInternal(pair.first, pair.second, source);
  }

  private addInternal(heard: string, word: string, source: string): void {
    const next = this.list.slice();
    const wk = Vocabulary.key(word);
    let idx = -1;
    for (let i = 0; i < next.length; i++) {
      if (Vocabulary.key(next[i].word) === wk) {
        idx = i;
        break;
      }
    }
    if (idx >= 0) {
      if (heard.length > 0) {
        const hk = Vocabulary.key(heard);
        let exists = false;
        for (let j = 0; j < next[idx].heard.length; j++) {
          if (Vocabulary.key(next[idx].heard[j]) === hk) {
            exists = true;
            break;
          }
        }
        if (!exists) {
          const cur = next[idx];
          next[idx] = new VocabularyTerm(cur.word, cur.heard.concat([heard]), cur.source, cur.fixes, cur.usedMs);
          this.commit(next);
        }
      }
    } else {
      next.push(new VocabularyTerm(word, heard.length === 0 ? [] : [heard], source));
      this.commit(next);
    }
  }

  forget(heard: string, word: string): void {
    const next = this.list.slice();
    const wk = Vocabulary.key(word);
    const hk = Vocabulary.key(heard);
    for (let i = 0; i < next.length; i++) {
      if (Vocabulary.key(next[i].word) === wk) {
        const cur = next[i];
        const filtered = cur.heard.filter((h: string) => Vocabulary.key(h) !== hk);
        if (filtered.length !== cur.heard.length) {
          next[i] = new VocabularyTerm(cur.word, filtered, cur.source, cur.fixes, cur.usedMs);
          this.commit(next);
        }
        break;
      }
    }
  }

  rename(word: string, newWord: string): void {
    const n = newWord.trim();
    if (n.length === 0 || n.length > 40) {
      return;
    }
    const next = this.list.slice();
    const wk = Vocabulary.key(word);
    const nk = Vocabulary.key(n);
    let i = -1;
    let j = -1;
    for (let idx = 0; idx < next.length; idx++) {
      const k = Vocabulary.key(next[idx].word);
      if (k === wk) i = idx;
      if (k === nk) j = idx;
    }
    if (i < 0) return;
    if (j >= 0 && j !== i) {
      const target = next[j];
      const mergedHeard = target.heard.slice();
      for (let h = 0; h < next[i].heard.length; h++) {
        const cand = next[i].heard[h];
        if (!mergedHeard.some((x: string) => Vocabulary.key(x) === Vocabulary.key(cand))) {
          mergedHeard.push(cand);
        }
      }
      next[j] = new VocabularyTerm(target.word, mergedHeard, target.source, target.fixes, target.usedMs);
      next.splice(i, 1);
    } else {
      const cur = next[i];
      next[i] = new VocabularyTerm(n, cur.heard, cur.source, cur.fixes, cur.usedMs);
    }
    this.commit(next);
  }

  owners(heard: string, exceptWord: string | null = null): string[] {
    const hk = Vocabulary.key(heard);
    const ek = exceptWord !== null ? Vocabulary.key(exceptWord) : '';
    const out: string[] = [];
    for (let i = 0; i < this.list.length; i++) {
      const t = this.list[i];
      if (Vocabulary.key(t.word) !== ek && t.heard.some((x: string) => Vocabulary.key(x) === hk)) {
        out.push(t.word);
      }
    }
    return out;
  }

  restore(saved: VocabularyTerm[]): void {
    this.commit(saved.slice());
  }

  remove(word: string): void {
    const wk = Vocabulary.key(word);
    const next = this.list.filter((t: VocabularyTerm) => Vocabulary.key(t.word) !== wk);
    if (next.length !== this.list.length) {
      this.commit(next);
    }
  }

  used(word: string, atMs: number = Date.now()): void {
    const wk = Vocabulary.key(word);
    const next = this.list.slice();
    for (let i = 0; i < next.length; i++) {
      if (Vocabulary.key(next[i].word) === wk) {
        const cur = next[i];
        next[i] = new VocabularyTerm(cur.word, cur.heard, cur.source, cur.fixes + 1, atMs);
        this.commit(next);
        return;
      }
    }
  }

  promptLines(): string[] {
    const sorted = this.list.slice().sort((a: VocabularyTerm, b: VocabularyTerm) => (b.usedMs ?? 0) - (a.usedMs ?? 0));
    const slice = sorted.slice(0, Vocabulary.LIMIT);
    return slice.map((t: VocabularyTerm) => t.heard.length === 0 ? t.word : `${t.word} (heard as ${t.heard.join(', ')})`);
  }

  preview(text: string): VocabularyImportResult {
    const r = new VocabularyImportResult();
    const seen = new Set<string>();
    const entries = Vocabulary.parse(text);
    for (let i = 0; i < entries.length; i++) {
      const e = entries[i];
      if (e.word.length === 0) {
        r.skipped.push(e.line);
        continue;
      }
      const k = Vocabulary.key(e.word);
      const exists = this.list.some((t: VocabularyTerm) => Vocabulary.key(t.word) === k) || seen.has(k);
      if (exists) r.updated++;
      else r.added++;
      seen.add(k);
    }
    return r;
  }

  importText(text: string): VocabularyImportResult {
    const r = new VocabularyImportResult();
    const next = this.list.slice();
    const entries = Vocabulary.parse(text);
    for (let idx = 0; idx < entries.length; idx++) {
      const e = entries[idx];
      if (e.word.length === 0) {
        r.skipped.push(e.line);
        continue;
      }
      const ek = Vocabulary.key(e.word);
      let existing = -1;
      for (let i = 0; i < next.length; i++) {
        if (Vocabulary.key(next[i].word) === ek) {
          existing = i;
          break;
        }
      }
      if (existing >= 0) {
        const cur = next[existing];
        const merged = cur.heard.slice();
        for (let h = 0; h < e.heard.length; h++) {
          if (!merged.some((x: string) => Vocabulary.key(x) === Vocabulary.key(e.heard[h]))) {
            merged.push(e.heard[h]);
          }
        }
        next[existing] = new VocabularyTerm(cur.word, merged, cur.source, cur.fixes, cur.usedMs);
        r.updated++;
      } else {
        next.push(new VocabularyTerm(e.word, e.heard, 'user'));
        r.added++;
      }
    }
    this.commit(next);
    return r;
  }

  static learnable(heard: string, word: string): StringPair | null {
    const h = Vocabulary.trimEdges(heard);
    const w = Vocabulary.trimEdges(word);
    if (h.length === 0 || w.length === 0 || Array.from(h).length > 20 || Array.from(w).length > 40 || Vocabulary.key(h) === Vocabulary.key(w)) {
      return null;
    }
    if (w.includes(h) || h.includes(w)) {
      return null;
    }
    if (/[.,;:!?'"()\[\]{}<>、。，；：！？“”‘’（）【】《》—\-_]/.test(h)) {
      return null;
    }
    if (/[,;:!?'"()\[\]{}<>、。，；：！？“”‘’（）【】《》—_]/.test(w)) {
      return null;
    }
    return new StringPair(h, w);
  }

  private static trimEdges(s: string): string {
    return s.replace(/^[\s.,;:!?'"()\[\]{}<>、。，；：！？“”‘’（）【】《》—\-_]+|[\s.,;:!?'"()\[\]{}<>、。，；：！？“”‘’（）【】《》—\-_]+$/g, '');
  }

  static key(s: string): string {
    return s.normalize('NFKC').toLowerCase().trim().split(/\s+/).filter((x: string) => x.length > 0).join(' ');
  }

  static parse(text: string): VocabularyEntry[] {
    const lines = text.split(/\r\n|\r|\n/);
    const out: VocabularyEntry[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      if (line.length === 0) {
        continue;
      }
      const eq = line.indexOf('=');
      const word = (eq >= 0 ? line.substring(0, eq) : line).trim();
      const heard = eq >= 0
        ? line.substring(eq + 1).split(/[、,，;；]/).map((x: string) => x.trim()).filter((x: string) => x.length > 0)
        : [];
      let hasControl = false;
      for (let c = 0; c < word.length; c++) {
        if (word.charCodeAt(c) < 0x20) {
          hasControl = true;
          break;
        }
      }
      if (word.length === 0 || Array.from(word).length > 40 || hasControl) {
        out.push(new VocabularyEntry(i + 1, '', []));
      } else {
        out.push(new VocabularyEntry(i + 1, word, heard));
      }
    }
    return out;
  }
}
