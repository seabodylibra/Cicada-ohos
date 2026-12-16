/*
 * Term-aware bilingual transcript search and non-overlapping highlight range calculation.
 */

import { IntRange } from './Correction';
import { NoteTerm, TranscriptLine } from './Models';

export class TranscriptSearch {
  static terms(query: string, notes: NoteTerm[]): string[] {
    const q = query.trim();
    if (q.length === 0) return [];
    const ql = q.toLowerCase();
    const out: string[] = [q];
    for (let i = 0; i < notes.length; i++) {
      const forms: string[] = [notes[i].name].concat(notes[i].heard);
      const hit = forms.some((f: string) => f.length > 0 && (f.toLowerCase().includes(ql) || ql.includes(f.toLowerCase())));
      if (hit) {
        for (let j = 0; j < forms.length; j++) {
          if (forms[j].length > 0 && !out.includes(forms[j])) {
            out.push(forms[j]);
          }
        }
      }
    }
    return out;
  }

  static matchesLine(l: TranscriptLine, terms: string[]): boolean {
    const shownLower = l.shown.toLowerCase();
    const dstLower = (l.dst ?? '').toLowerCase();
    for (let i = 0; i < terms.length; i++) {
      const tl = terms[i].toLowerCase();
      if (shownLower.includes(tl) || dstLower.includes(tl)) {
        return true;
      }
    }
    return false;
  }

  static matches(lines: TranscriptLine[], terms: string[]): string[] {
    if (terms.length === 0) return [];
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      if (TranscriptSearch.matchesLine(lines[i], terms)) {
        out.push(lines[i].id);
      }
    }
    return out;
  }

  static ranges(text: string, terms: string[]): IntRange[] {
    const lower = text.toLowerCase();
    const found: IntRange[] = [];
    for (let t = 0; t < terms.length; t++) {
      const term = terms[t].toLowerCase();
      if (term.length === 0) continue;
      let from = 0;
      while (true) {
        const i = lower.indexOf(term, from);
        if (i < 0) break;
        const end = i + term.length;
        const overlaps = found.some((r: IntRange) => r.start < end && i < r.endExclusive);
        if (!overlaps) {
          found.push(new IntRange(i, end));
        }
        from = end;
      }
    }
    found.sort((a: IntRange, b: IntRange) => a.start - b.start);
    return found;
  }
}
