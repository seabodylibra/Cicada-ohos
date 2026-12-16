/*
 * Live terminology & misheard word correction workflow with pending-name confirmation,
 * revert tracking, whole-session user edit propagation, and 20-step undo stack.
 */

import { Correction, CorrectionEdit, CorrectionVerdict } from './Correction';
import { LineFix, TranscriptLine } from './Models';
import { SessionStore } from './SessionStore';
import { AppSettings } from './Settings';
import { Strings } from './Strings';
import { Log } from './Support';
import { Vocabulary, VocabularyTerm } from './Vocabulary';

export class FixToast {
  readonly text: string;
  readonly at: number;

  constructor(text: string, at: number = Date.now()) {
    this.text = text;
    this.at = at;
  }
}

export class FixContext {
  readonly topic: string | null;
  readonly words: string[];
  readonly recent: string[];
  readonly following: string[];
  readonly summary: string | null;

  constructor(
    topic: string | null,
    words: string[],
    recent: string[],
    following: string[] = [],
    summary: string | null = null
  ) {
    this.topic = topic;
    this.words = words;
    this.recent = recent;
    this.following = following;
    this.summary = summary;
  }
}

export class WaitingFix {
  readonly line: TranscriptLine;
  readonly fix: LineFix;

  constructor(line: TranscriptLine, fix: LineFix) {
    this.line = line;
    this.fix = fix;
  }
}

export class AskingFix {
  readonly line: TranscriptLine;
  readonly fix: LineFix;
  readonly of: number;

  constructor(line: TranscriptLine, fix: LineFix, of: number) {
    this.line = line;
    this.fix = fix;
    this.of = of;
  }
}

export class SameHeardInfo {
  readonly heard: string;
  readonly count: number;
  readonly swap: boolean;

  constructor(heard: string, count: number, swap: boolean) {
    this.heard = heard;
    this.count = count;
    this.swap = swap;
  }
}

class UndoStep {
  readonly sessionId: string;
  readonly lines: Map<string, LineFix[]>;
  readonly words: VocabularyTerm[];
  readonly refused: Set<string>;
  readonly deferred: Set<string>;

  constructor(
    sessionId: string,
    lines: Map<string, LineFix[]>,
    words: VocabularyTerm[],
    refused: Set<string>,
    deferred: Set<string>
  ) {
    this.sessionId = sessionId;
    this.lines = lines;
    this.words = words;
    this.refused = refused;
    this.deferred = deferred;
  }
}

export class LiveFixes {
  static readonly ASK_AT_ONCE = 3;
  static readonly TOAST_MS = 6000;

  readonly store: SessionStore;
  readonly vocabulary: Vocabulary;
  private readonly settings: AppSettings;

  toast: FixToast | null = null;
  private refused: Set<string> = new Set<string>();
  private refusals: Map<string, number> = new Map<string, number>();
  private deferred: Set<string> = new Set<string>();
  private undoStack: UndoStep[] = [];
  private listeners: (() => void)[] = [];

  constructor(store: SessionStore, vocabulary: Vocabulary, settings: AppSettings) {
    this.store = store;
    this.vocabulary = vocabulary;
    this.settings = settings;
  }

  onChange(listener: () => void): void {
    this.listeners.push(listener);
  }

  private changed(): void {
    const snap = this.listeners.slice();
    for (let i = 0; i < snap.length; i++) {
      snap[i]();
    }
  }

  meetingStarted(): void {
    this.refused.clear();
    this.deferred.clear();
    this.undoStack = [];
  }

  private pairKey(a: string, b: string): string {
    return a + '\u001F' + b;
  }

  private fixKey(f: LineFix): string {
    const c = Correction.core(f.from, f.to);
    return this.pairKey(c.first, c.second);
  }

  context(text: string): FixContext | null {
    if (!this.settings.fixMisheard) {
      return null;
    }
    const words = this.vocabulary.promptLines();
    const found = this.store.lineHeard(text);
    if (found === null) {
      return new FixContext(null, words, []);
    }
    const s = this.store.get(found.sessionId);
    if (s === null) {
      return new FixContext(null, words, []);
    }
    const lines = this.store.lines(found.sessionId);
    let idx = -1;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].id === found.line.id) {
        idx = i;
        break;
      }
    }
    const recent = idx < 0 ? [] : lines.slice(Math.max(0, idx - 3), idx).map((l: TranscriptLine) => l.shown);
    const following = idx < 0 ? [] : lines.slice(idx + 1, Math.min(lines.length, idx + 4)).map((l: TranscriptLine) => l.shown);
    const topic = s.notes?.title ?? (s.renamed === true ? s.title : null);
    const summary = s.notes !== null && s.notes.summary.length > 0 ? s.notes.summary : null;
    return new FixContext(topic, words, recent, following, summary);
  }

  received(text: string, edits: CorrectionEdit[]): void {
    if (!this.settings.fixMisheard) {
      return;
    }
    const found = this.store.lineHeard(text);
    if (found === null) {
      return;
    }
    const fresh: LineFix[] = [];
    for (let i = 0; i < edits.length; i++) {
      const e = edits[i];
      const verdict = Correction.decide(
        e,
        (a: string, b: string): boolean => this.vocabulary.knows(a, b),
        (a: string, b: string): boolean => this.refused.has(this.pairKey(a, b))
      );
      Log.d(`fix ${verdict} c=${e.confidence.toFixed(2)} line=${found.line.id}`);
      if (verdict === CorrectionVerdict.Apply) {
        fresh.push(new LineFix(e.from, e.to));
        this.vocabulary.used(Correction.core(e.from, e.to).second);
      } else if (verdict === CorrectionVerdict.Ask && this.settings.askNames) {
        fresh.push(new LineFix(e.from, e.to, true));
      }
    }
    const before = found.line.fixes ?? [];
    const fixes = this.knownFixes(found.line.src, Correction.merge(before, fresh));
    this.setLineFixes(fixes, found.line.id, found.sessionId);
  }

  applyKnown(lineId: string, sessionId: string): void {
    if (!this.settings.fixMisheard) {
      return;
    }
    const l = this.store.line(sessionId, lineId);
    if (l === null) {
      return;
    }
    this.setLineFixes(this.knownFixes(l.src, l.fixes ?? []), lineId, sessionId);
  }

  private knownFixes(src: string, fixes: LineFix[]): LineFix[] {
    const out = fixes.slice();
    const terms = this.vocabulary.terms;
    for (let i = 0; i < terms.length; i++) {
      const t = terms[i];
      for (let j = 0; j < t.heard.length; j++) {
        const h = t.heard[j];
        if (t.source !== 'user' && Correction.translation(h, t.word)) continue;
        if (h.length < 2 || Correction.word(h, src) === null) continue;
        if (this.refused.has(this.pairKey(h, t.word)) || this.vocabulary.owners(h, t.word).length > 0) continue;
        const already = out.some((f: LineFix) => f.from === h || (f.applied && f.from.includes(h)) || (f.off === true && f.from === h));
        if (already) continue;
        out.push(new LineFix(h, t.word));
      }
    }
    return out;
  }

  private setLineFixes(fixes: LineFix[], lineId: string, sessionId: string): void {
    this.store.setFixes(sessionId, lineId, fixes);
    this.changed();
  }

  pending(sessionId: string): WaitingFix[] {
    const seen = new Set<string>();
    const out: WaitingFix[] = [];
    const lines = this.store.lines(sessionId);
    for (let i = 0; i < lines.length; i++) {
      const l = lines[i];
      const fs = l.fixes ?? [];
      for (let j = 0; j < fs.length; j++) {
        const f = fs[j];
        if (f.ask === true) {
          const k = this.fixKey(f);
          if (!seen.has(k)) {
            seen.add(k);
            out.push(new WaitingFix(l, f));
          }
        }
      }
    }
    return out;
  }

  asking(sessionId: string): AskingFix | null {
    const open = this.pending(sessionId).filter((w: WaitingFix) => !this.deferred.has(this.fixKey(w.fix)));
    if (open.length === 0) {
      return null;
    }
    return new AskingFix(open[0].line, open[0].fix, Math.min(open.length, LiveFixes.ASK_AT_ONCE));
  }

  later(fix: LineFix, sessionId: string): void {
    this.remember(sessionId, []);
    this.deferred.add(this.fixKey(fix));
    this.say(Strings.L('已收进人名和术语，稍后再看'));
  }

  answer(fix: LineFix, yes: boolean, sessionId: string): void {
    const c = Correction.core(fix.from, fix.to);
    const lines = this.store.lines(sessionId);
    const touched: TranscriptLine[] = [];
    for (let i = 0; i < lines.length; i++) {
      const fs = lines[i].fixes ?? [];
      if (fs.some((f: LineFix) => f.ask === true && Correction.core(f.from, f.to).first === c.first && Correction.core(f.from, f.to).second === c.second)) {
        touched.push(lines[i]);
      }
    }
    const touchedIds = new Set<string>(touched.map((l: TranscriptLine) => l.id));
    const others = yes ? lines.filter((l: TranscriptLine) => l.src.includes(c.first) && !touchedIds.has(l.id)) : [];
    this.remember(sessionId, touched.concat(others).map((l: TranscriptLine) => l.id));

    for (let i = 0; i < touched.length; i++) {
      const l = touched[i];
      const updated = (l.fixes ?? []).map((f: LineFix) => {
        const fc = Correction.core(f.from, f.to);
        if (f.ask === true && fc.first === c.first && fc.second === c.second) {
          return new LineFix(f.from, f.to, null, yes ? f.off : true, yes ? true : f.user);
        }
        return f;
      });
      this.setLineFixes(updated, l.id, sessionId);
    }
    if (yes) {
      this.vocabulary.confirm(c.first, c.second);
      for (let i = 0; i < others.length; i++) {
        this.applyKnown(others[i].id, sessionId);
      }
    } else {
      this.refused.add(this.pairKey(c.first, c.second));
    }
    this.say(yes ? Strings.LF('已改 %@ → %@，记进词表', c.first, c.second) : Strings.LF('这场不再问 %@', c.first));
  }

  revert(fix: LineFix, lineId: string, sessionId: string): void {
    const l = this.store.line(sessionId, lineId);
    if (l === null || l.fixes === null) return;
    let k = -1;
    for (let i = 0; i < l.fixes.length; i++) {
      if (l.fixes[i].from === fix.from && l.fixes[i].to === fix.to && l.fixes[i].applied) {
        k = i;
        break;
      }
    }
    if (k < 0) {
      for (let i = 0; i < l.fixes.length; i++) {
        if (l.fixes[i].from === fix.from && l.fixes[i].to === fix.to) {
          k = i;
          break;
        }
      }
    }
    if (k < 0) return;
    this.remember(sessionId, [lineId]);
    const next = l.fixes.map((f: LineFix, idx: number) => idx === k ? new LineFix(f.from, f.to, null, true, null) : f);
    this.setLineFixes(next, lineId, sessionId);
    const c = Correction.core(fix.from, fix.to);
    const pk = this.pairKey(c.first, c.second);
    this.refused.add(pk);
    this.refused.add(this.pairKey(fix.from, fix.to));
    const n = (this.refusals.get(pk) ?? 0) + 1;
    this.refusals.set(pk, n);
    if (n >= 2) {
      this.vocabulary.forget(c.first, c.second);
    }
    this.say(Strings.LF('已改回 %@，这场不再改', Correction.label(fix).first));
  }

  sameHeard(lineId: string, sessionId: string, edited: string): SameHeardInfo | null {
    const lines = this.store.lines(sessionId);
    let l: TranscriptLine | null = null;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].id === lineId) {
        l = lines[i];
        break;
      }
    }
    if (l === null) return null;
    const e = Correction.userEdit(l.shown, edited, l.src, l.fixes ?? []);
    if (e === null) return null;
    let count = 1;
    if (e.swap) {
      count = 0;
      for (let i = 0; i < lines.length; i++) {
        if (lines[i].shown.includes(e.fix.from)) count++;
      }
    }
    return new SameHeardInfo(e.heard, Math.max(1, count), e.swap);
  }

  edit(lineId: string, sessionId: string, edited: string, everywhere: boolean, keep: boolean): number {
    const lines = this.store.lines(sessionId);
    let l: TranscriptLine | null = null;
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].id === lineId) {
        l = lines[i];
        break;
      }
    }
    if (l === null) return 0;
    const e = Correction.userEdit(l.shown, edited, l.src, l.fixes ?? []);
    if (e === null) return 0;
    const applyAll = everywhere && e.swap;
    const targets = applyAll ? lines.filter((x: TranscriptLine) => x.shown.includes(e.fix.from)) : [l];
    this.remember(sessionId, targets.map((t: TranscriptLine) => t.id));
    for (let i = 0; i < targets.length; i++) {
      const t = targets[i];
      const existing = (t.fixes ?? []).filter((f: LineFix) => !(f.from === e.fix.from && f.to === e.fix.to)).map((f: LineFix) => {
        if (f.ask === true && (f.from.includes(e.heard) || e.heard.includes(f.from))) {
          return new LineFix(f.from, f.to, null, true, f.user);
        }
        return f;
      });
      existing.push(e.fix);
      this.setLineFixes(existing, t.id, sessionId);
    }
    const word = Correction.core(e.fix.from, e.fix.to).second.trim();
    const learned = keep && applyAll && Vocabulary.learnable(e.heard, word) !== null;
    if (learned) {
      this.vocabulary.confirm(e.heard, word, 'user');
    }
    const a = e.swap ? e.heard : e.fix.from;
    const b = e.swap ? word : e.fix.to;
    this.say(learned ? Strings.LF('已改 %lld 处：%@ → %@，记进词表', targets.length, a, b) : Strings.LF('已改 %lld 处：%@ → %@', targets.length, a, b));
    return targets.length;
  }

  private remember(sessionId: string, lineIds: string[]): void {
    const all = this.store.lines(sessionId);
    const byId = new Map<string, LineFix[]>();
    for (let i = 0; i < lineIds.length; i++) {
      const lid = lineIds[i];
      let found: LineFix[] = [];
      for (let j = 0; j < all.length; j++) {
        if (all[j].id === lid && all[j].fixes !== null) {
          found = all[j].fixes!.map((f: LineFix) => f.copy());
          break;
        }
      }
      byId.set(lid, found);
    }
    this.undoStack.push(new UndoStep(sessionId, byId, this.vocabulary.terms, new Set<string>(this.refused), new Set<string>(this.deferred)));
    if (this.undoStack.length > 20) {
      this.undoStack.shift();
    }
  }

  get canUndo(): boolean {
    return this.undoStack.length > 0;
  }

  undo(): void {
    const step = this.undoStack.pop();
    if (step === undefined) return;
    step.lines.forEach((fixes: LineFix[], lid: string) => {
      this.store.setFixes(step.sessionId, lid, fixes);
    });
    this.vocabulary.restore(step.words);
    this.refused = new Set<string>(step.refused);
    this.deferred = new Set<string>(step.deferred);
    this.toast = null;
    this.changed();
  }

  toastNow(nowMs: number = Date.now()): FixToast | null {
    if (this.toast === null) return null;
    return nowMs - this.toast.at < LiveFixes.TOAST_MS ? this.toast : null;
  }

  private say(text: string): void {
    this.toast = new FixToast(text);
    this.changed();
  }
}
