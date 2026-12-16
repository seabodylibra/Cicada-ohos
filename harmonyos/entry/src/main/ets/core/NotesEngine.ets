/*
 * Live & final AI meeting notes engine with verbatim upstream Mac/Android prompts,
 * frozen earlier topics during live updates, 100+ minute long-meeting split/merge
 * (essential for 90-120 min lectures), evidence timestamping, and Fishbone parsing.
 */

import { LingErrorKind, LingException } from './AICheck';
import { JsonCodec, JsonValue, jObjGetArr, jObjGetNum, jObjGetObj, jObjGetStr } from './JsonCodec';
import { ChatOptions, LingClient, Priority } from './LingClient';
import { Fishbone, FishboneBranch, MeetingNotes, NoteItem, NoteTerm, NoteTopic, TranscriptLine } from './Models';
import { SessionStore } from './SessionStore';
import { SpeakerLabels } from './Speakers';
import { Languages, Log } from './Support';

export enum NotesState {
  Idle = 'Idle',
  Updating = 'Updating',
  NoKey = 'NoKey',
  InvalidKey = 'InvalidKey',
  RateLimited = 'RateLimited',
  Failed = 'Failed'
}

export class PartRange {
  readonly start: number;
  readonly endExclusive: number;

  constructor(start: number, endExclusive: number) {
    this.start = start;
    this.endExclusive = endExclusive;
  }
}

export class NotesEngine {
  static readonly INTERVAL = 45.0;
  static readonly LIVE_BATCH = 60;
  static readonly MAX_TOPICS = 8;
  static readonly LIVE_MAX_TOPICS = 12;
  static readonly TOPIC_SUMMARY_LIMIT = 160;
  static readonly EDITABLE_TOPICS = 2;
  static readonly SPLIT_MINUTES = 100.0;
  static readonly PART_MINUTES = 60.0;

  private readonly ling: LingClient;
  private readonly store: SessionStore;
  private tickHandle: number | null = null;
  private sessionId: string | null = null;
  private inFlight: boolean = false;
  private pendingFinal: string | null = null;
  private finalId: string | null = null;
  private lastAttempt: number = 0;
  private failures: number = 0;
  private listeners: (() => void)[] = [];

  notes: MeetingNotes = new MeetingNotes();
  status: NotesState = NotesState.Idle;
  shownId: string | null = null;
  generating: string | null = null;
  finalDone: ((id: string) => void) | null = null;
  language: () => string = (): string => 'Simplified Chinese';

  constructor(ling: LingClient, store: SessionStore) {
    this.ling = ling;
    this.store = store;
  }

  settling(id: string): boolean {
    return this.sessionId === id || this.finalId === id || this.pendingFinal === id || this.generating === id;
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

  glossary(): string[] {
    return this.notes.terms.slice(0, 30).map((it: NoteTerm) =>
      it.heard.length === 0 ? `${it.name} (${it.note})` : `${it.name} (${it.note}; misheard as ${it.heard.join(', ')})`
    );
  }

  begin(id: string): void {
    this.sessionId = id;
    this.shownId = id;
    this.notes = this.store.get(id)?.notes ?? new MeetingNotes();
    this.status = this.ling.hasKey ? NotesState.Idle : NotesState.NoKey;
    this.lastAttempt = Date.now();
    this.failures = 0;
    this.stopTimer();
    this.tickHandle = setInterval(() => {
      this.tick();
    }, 5000) as number;
    this.changed();
  }

  async finish(): Promise<void> {
    this.stopTimer();
    const id = this.sessionId;
    this.sessionId = null;
    if (id === null) return;
    await this.update(id, true);
  }

  show(id: string): void {
    this.shownId = id;
    this.notes = this.store.get(id)?.notes ?? new MeetingNotes();
    this.changed();
  }

  async generate(id: string): Promise<void> {
    if (this.generating === id) return;
    this.generating = id;
    this.changed();
    try {
      await this.update(id, true);
    } finally {
      this.generating = null;
      this.changed();
    }
  }

  private stopTimer(): void {
    if (this.tickHandle !== null) {
      clearInterval(this.tickHandle);
      this.tickHandle = null;
    }
  }

  private tick(): void {
    if ((this.status === NotesState.NoKey || this.status === NotesState.InvalidKey) && this.ling.usable) {
      this.status = NotesState.Idle;
      this.changed();
    }
    const id = this.sessionId;
    if (id === null || this.inFlight) return;
    const s = this.store.get(id);
    if (s === null || s.lines.length <= this.notes.covered) return;
    const since = (Date.now() - this.lastAttempt) / 1000.0;
    const due = this.failures > 0
      ? since >= NotesEngine.retryAfter(this.failures)
      : (this.notes.isEmpty ? (s.lines.length >= 3 || since > 20.0) : since >= NotesEngine.INTERVAL);
    if (!due) return;
    this.update(id, false).catch(() => {});
  }

  private async update(id: string, isFinal: boolean): Promise<void> {
    if (this.inFlight) {
      if (isFinal) this.pendingFinal = id;
      return;
    }
    const session = this.store.get(id);
    if (session === null || session.lines.length === 0) {
      if (isFinal && this.finalDone !== null) this.finalDone(id);
      return;
    }
    if (!this.ling.hasKey) {
      this.status = NotesState.NoKey;
      this.changed();
      if (isFinal && this.finalDone !== null) this.finalDone(id);
      return;
    }

    this.inFlight = true;
    if (isFinal) this.finalId = id;
    this.lastAttempt = Date.now();
    this.status = NotesState.Updating;
    const base = isFinal ? new MeetingNotes() : (id === this.shownId ? this.notes : (session.notes ?? new MeetingNotes()));
    const prior = (id === this.shownId ? this.notes : session.notes)?.terms ?? [];
    this.changed();

    try {
      const all = this.store.lines(id);
      const lines = isFinal ? all : all.slice(0, NotesEngine.liveEnd(base.covered, all.length));
      const from = isFinal ? 0 : Math.min(base.covered, lines.length);
      const lang = this.language();
      const frozen = isFinal ? 0 : Math.max(0, base.topics.length - NotesEngine.EDITABLE_TOPICS);
      const numbers = SpeakerLabels.numbers(lines);
      const names = SpeakerLabels.names(session);
      const prompt = NotesEngine.prompt(base, lines, from, lang, isFinal, frozen, null, numbers, names);
      const startedAt = lines.length > 0 ? lines[0].t : 0.0;

      let next: MeetingNotes | null = isFinal ? await this.longFinal(lines, numbers, names, lang, startedAt) : null;
      const maxAttempts = isFinal ? 2 : 1;
      for (let attempt = 1; attempt <= maxAttempts && next === null; attempt++) {
        const opts = new ChatOptions();
        opts.json = true;
        opts.maxTokens = 6000;
        opts.timeout = 90.0;
        opts.patient = isFinal;
        const raw = await this.ling.chat(prompt, `Update the notes. Write them in ${lang}.`, Priority.Notes, opts);
        const parsed = NotesEngine.parse(raw, lines.map((l: TranscriptLine) => l.t), startedAt);
        if (parsed === null) break;
        if (NotesEngine.written(parsed, lang)) {
          next = parsed;
          break;
        }
        Log.d(`notes: reply not in ${lang} (attempt ${attempt}), dropped`);
      }

      if (next === null) {
        if (!isFinal) this.failures++;
        this.status = NotesState.Failed;
        return;
      }

      if (!isFinal) {
        next.topics = NotesEngine.merge(base.topics, frozen, next.topics);
      }
      next.terms = NoteTerm.keepingOrder(prior, next.terms);
      next.terms = NotesEngine.heardAsSaid(next.terms, lines);
      NotesEngine.carryTimes(base, next);
      next.title = next.title ?? base.title ?? session.notes?.title ?? null;
      next.covered = lines.length;
      next.updatedAtMs = Date.now();
      next.final = isFinal;

      if (id === this.shownId) this.notes = next;
      if (!isFinal) this.failures = 0;
      this.store.setNotes(id, next);
      this.status = NotesState.Idle;
      Log.d(`notes: ${isFinal ? 'final' : 'live'} update -> ${next.topics.length} topics, ${next.terms.length} terms`);
    } catch (err) {
      if (err instanceof LingException) {
        if (err.kind === LingErrorKind.InvalidKey) this.status = NotesState.InvalidKey;
        else if (err.kind === LingErrorKind.RateLimited) this.status = NotesState.RateLimited;
        else if (err.kind === LingErrorKind.NoKey) this.status = NotesState.NoKey;
        else this.status = NotesState.Failed;
      } else {
        this.status = NotesState.Failed;
      }
      if (!isFinal && this.status === NotesState.Failed) this.failures++;
      Log.d(`notes: update failed ${err instanceof Error ? err.message : 'err'}`);
    } finally {
      this.inFlight = false;
      if (isFinal) this.finalId = null;
      const queued = this.pendingFinal;
      this.pendingFinal = null;
      this.changed();
      if (isFinal && this.finalDone !== null) this.finalDone(id);
      if (queued !== null) {
        await this.update(queued, true);
      }
    }
  }

  private async longFinal(
    lines: TranscriptLine[],
    numbers: Map<string, number>,
    names: Map<number, string>,
    lang: string,
    startedAt: number
  ): Promise<MeetingNotes | null> {
    const partList = NotesEngine.parts(lines);
    if (partList.length <= 1) return null;
    const times = lines.map((l: TranscriptLine) => l.t);
    const promises: Promise<string | null>[] = [];
    for (let i = 0; i < partList.length; i++) {
      const range = partList[i];
      const p = NotesEngine.prompt(
        new MeetingNotes(),
        lines.slice(0, range.endExclusive),
        range.start,
        lang,
        true,
        0,
        [i + 1, partList.length],
        numbers,
        names
      );
      const opts = new ChatOptions();
      opts.json = true;
      opts.maxTokens = 6000;
      opts.timeout = 90.0;
      promises.push(this.ling.chat(p, `Write the notes for this part. Write them in ${lang}.`, Priority.Notes, opts).catch(() => null));
    }
    const replies = await Promise.all(promises);
    const noteParts: string[] = [];
    let topics: NoteTopic[] = [];
    for (let i = 0; i < replies.length; i++) {
      const raw = replies[i];
      const parsed = raw !== null ? NotesEngine.parse(raw, times, startedAt) : null;
      const a = raw !== null ? raw.indexOf('{') : -1;
      const b = raw !== null ? raw.lastIndexOf('}') : -1;
      const obj = parsed !== null && parsed.topics.length > 0 && a >= 0 && b > a
        ? JsonCodec.parseObject(raw!.substring(a, b + 1))
        : null;
      if (obj === null || parsed === null) {
        return null;
      }
      const slim = new Map<string, JsonValue>(obj);
      slim.delete('topics');
      noteParts.push(JsonCodec.writeObj(slim, false));
      const endT = lines[partList[i].endExclusive - 1].t;
      topics = topics.concat(NotesEngine.thinned(parsed.topics, NotesEngine.partTopics(partList.length), endT));
    }
    const mp = NotesEngine.mergePrompt(noteParts, lines, lang);
    for (let attempt = 1; attempt <= 2; attempt++) {
      const opts = new ChatOptions();
      opts.json = true;
      opts.maxTokens = 6000;
      opts.timeout = 90.0;
      let raw: string;
      try {
        raw = await this.ling.chat(mp, `Merge the notes. Write them in ${lang}.`, Priority.Notes, opts);
      } catch (_e) {
        break;
      }
      const merged = NotesEngine.parse(raw, times, startedAt);
      if (merged === null) break;
      merged.topics = topics;
      if (NotesEngine.written(merged, lang)) {
        return merged;
      }
    }
    return null;
  }

  static retryAfter(failures: number): number {
    const exp = Math.max(0, Math.min(3, failures - 1));
    return NotesEngine.INTERVAL * (1 << exp);
  }

  static liveEnd(covered: number, count: number): number {
    return Math.min(count, Math.min(covered, count) + NotesEngine.LIVE_BATCH);
  }

  static merge(oldTopics: NoteTopic[], frozen: number, returned: NoteTopic[]): NoteTopic[] {
    const kept = oldTopics.slice(0, frozen);
    const fixed = new Set<string>(kept.map((t: NoteTopic) => t.title));
    const own = returned.filter((t: NoteTopic) => !fixed.has(t.title));
    let tail = kept.length === 0 ? own : own.slice(Math.max(0, own.length - (oldTopics.length - kept.length + 1)));
    if (tail.length === 0) return oldTopics;
    for (let i = 0; i < tail.length; i++) {
      tail[i].summary = NotesEngine.shortened(tail[i].summary);
    }
    tail = NotesEngine.capped(tail, NotesEngine.LIVE_MAX_TOPICS - Math.min(kept.length, 1));
    while (kept.length + tail.length > NotesEngine.LIVE_MAX_TOPICS && kept.length >= 2) {
      const ends: number[] = kept.slice(1).map((t: NoteTopic) => t.start).concat([tail[0].start]);
      let best = 0;
      let bestSpan = ends[1] - kept[0].start;
      for (let i = 1; i < kept.length - 1; i++) {
        const span = ends[i + 1] - kept[i].start;
        if (span < bestSpan) {
          bestSpan = span;
          best = i;
        }
      }
      kept[best] = NotesEngine.joined(kept[best], kept[best + 1]);
      kept.splice(best + 1, 1);
    }
    return NotesEngine.capped(kept.concat(tail), NotesEngine.LIVE_MAX_TOPICS);
  }

  static joined(a: NoteTopic, b: NoteTopic): NoteTopic {
    const fromA = Math.min(a.points.length, Math.max(2, 4 - b.points.length));
    const fromB = Math.min(b.points.length, 4 - fromA);
    const times: (number | null)[] = [];
    for (let i = 0; i < fromA; i++) times.push(a.pointTime(i));
    for (let i = 0; i < fromB; i++) times.push(b.pointTime(i));
    const lastCh = a.summary.length > 0 ? a.summary.charAt(a.summary.length - 1) : '';
    const gap = a.summary.length === 0 || '。！？；'.includes(lastCh) ? '' : ' ';
    return new NoteTopic(
      a.start,
      `${a.title} / ${b.title}`,
      a.summary + gap + b.summary,
      a.points.slice(0, fromA).concat(b.points.slice(0, fromB)),
      times.some((t: number | null) => t !== null) ? times : null,
      a.fishbone ?? b.fishbone
    );
  }

  static capped(topics: NoteTopic[], count: number): NoteTopic[] {
    const out = topics.slice();
    const limit = Math.max(1, count);
    while (out.length > limit) {
      const extra = out.pop()!;
      const last = out.pop()!;
      const times: (number | null)[] = [];
      for (let i = 0; i < last.points.length; i++) times.push(last.pointTime(i));
      for (let i = 0; i < extra.points.length; i++) times.push(extra.pointTime(i));
      out.push(new NoteTopic(
        last.start,
        last.title,
        last.summary,
        last.points.concat(extra.points),
        times.some((t: number | null) => t !== null) ? times : null,
        last.fishbone
      ));
    }
    return out;
  }

  static heardAsSaid(terms: NoteTerm[], lines: TranscriptLine[]): NoteTerm[] {
    return terms.map((t: NoteTerm) => {
      const heard = t.heard.filter((h: string) => {
        const hl = h.toLowerCase();
        return lines.some((l: TranscriptLine) => l.src.toLowerCase().includes(hl));
      });
      return new NoteTerm(t.name, t.note, heard);
    });
  }

  static shortened(summary: string): string {
    if (summary.length <= NotesEngine.TOPIC_SUMMARY_LIMIT) return summary;
    const head = summary.substring(0, NotesEngine.TOPIC_SUMMARY_LIMIT);
    let end = -1;
    for (let i = 10; i < head.length; i++) {
      if ('。！？；.!?;'.includes(head.charAt(i))) {
        end = i;
        break;
      }
    }
    return end >= 0 ? head.substring(0, end + 1) : head.trimEnd() + '…';
  }

  static carryTimes(oldNotes: MeetingNotes, next: MeetingNotes): void {
    const known = new Map<string, number>();
    for (let ti = 0; ti < oldNotes.topics.length; ti++) {
      const t = oldNotes.topics[ti];
      for (let i = 0; i < t.points.length; i++) {
        const pt = t.pointTime(i);
        if (pt !== null && !known.has(t.points[i])) {
          known.set(t.points[i], pt);
        }
      }
    }
    for (let ti = 0; ti < next.topics.length; ti++) {
      const t = next.topics[ti];
      const times: (number | null)[] = [];
      let minT: number | null = null;
      for (let i = 0; i < t.points.length; i++) {
        const cand = NotesEngine.minOpt(t.pointTime(i), known.get(t.points[i]) ?? null);
        times.push(cand);
        if (cand !== null && (minT === null || cand < minT)) {
          minT = cand;
        }
      }
      t.pointTimes = times.some((x: number | null) => x !== null) ? times : null;
      if (minT !== null && minT < t.start) {
        t.start = minT;
      }
    }
    const items = new Map<string, number>();
    const oldItems = oldNotes.conclusions.concat(oldNotes.todos);
    for (let i = 0; i < oldItems.length; i++) {
      const t = oldItems[i].t;
      if (t !== null && !items.has(oldItems[i].text)) {
        items.set(oldItems[i].text, t);
      }
    }
    const nextItems = next.conclusions.concat(next.todos);
    for (let i = 0; i < nextItems.length; i++) {
      nextItems[i].t = NotesEngine.minOpt(nextItems[i].t, items.get(nextItems[i].text) ?? null);
    }
  }

  private static minOpt(a: number | null, b: number | null): number | null {
    if (a === null) return b;
    if (b === null) return a;
    return Math.min(a, b);
  }

  static written(notes: MeetingNotes, language: string): boolean {
    const sample = notes.summary + notes.topics.map((t: NoteTopic) => t.title).join('');
    return Languages.writtenIn(sample, language);
  }

  static parts(lines: TranscriptLine[]): PartRange[] {
    if (lines.length === 0) return [];
    const first = lines[0].t;
    const last = lines[lines.length - 1].t;
    const minutes = (last - first) / 60.0;
    if (minutes <= NotesEngine.SPLIT_MINUTES) {
      return [new PartRange(0, lines.length)];
    }
    const count = Math.ceil(minutes / NotesEngine.PART_MINUTES);
    const length = (last - first) / count;
    const bounds: number[] = [0];
    for (let k = 1; k < count; k++) {
      const at = first + length * k;
      let idx = -1;
      for (let i = 0; i < lines.length; i++) {
        if (lines[i].t >= at) {
          idx = i;
          break;
        }
      }
      if (idx > bounds[bounds.length - 1]) {
        bounds.push(idx);
      }
    }
    bounds.push(lines.length);
    const out: PartRange[] = [];
    for (let i = 0; i < bounds.length - 1; i++) {
      out.push(new PartRange(bounds[i], bounds[i + 1]));
    }
    return out;
  }

  static partTopics(partCount: number): number {
    return Math.max(2, Math.trunc(NotesEngine.MAX_TOPICS / Math.max(1, partCount)));
  }

  static thinned(topics: NoteTopic[], count: number, end: number): NoteTopic[] {
    const list = topics.slice();
    const limit = Math.max(1, count);
    while (list.length > limit) {
      let sameIdx = -1;
      for (let i = 0; i < list.length - 1; i++) {
        if (NotesEngine.subject(list[i].title) === NotesEngine.subject(list[i + 1].title)) {
          sameIdx = i;
          break;
        }
      }
      let at = sameIdx;
      if (at < 0) {
        at = 0;
        let minSpan = (2 < list.length ? list[2].start : end) - list[0].start;
        for (let i = 1; i < list.length - 1; i++) {
          const sp = (i + 2 < list.length ? list[i + 2].start : end) - list[i].start;
          if (sp < minSpan) {
            minSpan = sp;
            at = i;
          }
        }
      }
      const one = NotesEngine.joined(list[at], list[at + 1]);
      if (sameIdx >= 0) {
        one.title = list[at].title;
        one.summary = list[at].summary;
      }
      list[at] = one;
      list.splice(at + 1, 1);
    }
    return list;
  }

  static subject(title: string): string {
    const t = title.trim();
    if (t.length === 0) return t;
    const last = t.charAt(t.length - 1);
    if (last !== '）' && last !== ')') return t;
    const open = Math.max(t.lastIndexOf('（'), t.lastIndexOf('('));
    return open > 0 ? t.substring(0, open).trim() : t;
  }

  static prompt(
    notes: MeetingNotes,
    lines: TranscriptLine[],
    from: number,
    language: string,
    isFinal: boolean,
    frozen: number = 0,
    part: number[] | null = null,
    numbers: Map<string, number> = new Map<string, number>(),
    names: Map<number, string> = new Map<number, string>()
  ): string {
    const fmtLine = (i: number): string => {
      const l = lines[i];
      const n = numbers.get(l.id);
      const who = l.speaker === 'me'
        ? '你'
        : (n !== undefined ? (names.get(n) ?? `说话人${n}`) : (numbers.size === 0 ? '对方' : '未识别'));
      return `[L${i + 1} ${Languages.clock(l.t)} ${who}] ${l.shown}`;
    };

    const current = notes.isEmpty ? '{}' : NotesEngine.compactJson(notes, frozen);
    const context = Math.max(0, from - 2);
    const task = part !== null
      ? `that has just ended. It was long, so it is noted in parts: write the notes for part ${part[0]} of ${part[1]} only, from the lines below`
      : (isFinal ? 'that has just ended. Rewrite them from the whole transcript' : 'that is still going on. Update them with the new lines');
    let p = `You keep notes for a meeting ${task}.\nWrite the notes in ${language}. Return JSON only.\n`;

    if (!isFinal) {
      if (frozen > 0) {
        const earlier = notes.topics.slice(0, frozen).map((t: NoteTopic) => `- ${Languages.clock(t.start)} ${t.title}: ${t.summary}`).join('\n');
        p += `Earlier topics (settled: kept as they are, do not return them):\n${earlier}\n\n`;
      }
      p += `Current notes (JSON${frozen > 0 ? ', latest topics only' : ''}):\n${current}\n\n`;
    }
    if (context < from) {
      const ctxLines: string[] = [];
      for (let i = context; i < from; i++) ctxLines.push(fmtLine(i));
      p += `Already covered (context only):\n${ctxLines.join('\n')}\n\n`;
    }
    p += `${isFinal ? 'Transcript' : 'New lines'} (id, mm:ss, speaker 对方=the other side / 你=me / a name or 说话人N=one person on the other side, told apart by voice and possibly wrong / 未识别=someone on the other side not identified, text). Speech recognition makes mistakes, often in names: correct them from context, and write a public figure's name as the news spells it.\n`;
    const bodyLines: string[] = [];
    for (let i = from; i < lines.length; i++) bodyLines.push(fmtLine(i));
    p += bodyLines.join('\n');

    if (isFinal && from < lines.length) {
      const span = lines[lines.length - 1].t - lines[from].t;
      const maxCap = part !== null ? NotesEngine.partTopics(part[1]) : NotesEngine.MAX_TOPICS;
      const most = Math.max(1, Math.min(maxCap, Math.trunc(span / 180.0) + 1));
      p += `\n\nThis ${part === null ? 'meeting' : 'part'} ran ${Languages.clock(span)}: use at most ${most} topic${most === 1 ? '' : 's'}.`;
    } else if (!isFinal && notes.topics.length > 0 && lines.length > 0 && lines[lines.length - 1].t - notes.topics[notes.topics.length - 1].start < 120) {
      const topic = notes.topics[notes.topics.length - 1];
      p += `\n\nThe current topic "${topic.title}" started at ${Languages.clock(topic.start)}, under 2 minutes ago: do not start a new topic in this update; add the new lines to it.`;
    } else if (!isFinal && notes.topics.length === 0) {
      p += '\n\nThese are the first lines: make one topic.';
    }
    return p + '\n\n' + NotesEngine.formatRules(language, isFinal, frozen);
  }

  static mergePrompt(partsJson: string[], lines: TranscriptLine[], language: string): string {
    let p = 'You keep notes for a meeting that has just ended. It was long, so each part was noted on its own; below are those notes, in time order (JSON; evidence ids are transcript lines, L1 the first). Merge them into the notes for the whole meeting.\n' +
      `Write the notes in ${language}. Return JSON only.\n\n`;
    for (let i = 0; i < partsJson.length; i++) {
      p += `Part ${i + 1} of ${partsJson.length}:\n${partsJson[i]}\n\n`;
    }
    if (lines.length > 0) {
      p += `This meeting ran ${Languages.clock(lines[lines.length - 1].t - lines[0].t)}. Return "topics": []: the parts' topics are kept as they are. Name and summarise the whole meeting, every part of it; keep each conclusion, to-do and term once, with the evidence ids it had (joined when you merge two).\n\n`;
    }
    return p + NotesEngine.formatRules(language, true, 0);
  }

  private static formatRules(language: string, isFinal: boolean, frozen: number): string {
    return 'Return the full notes as one JSON object with exactly these keys:\n' +
      '{"title": "the meeting\'s name: what it is about, a few words",\n' +
      ' "summary": "2-3 sentences on the whole meeting so far",\n' +
      ' "topics": [{"start": seconds, "title": "short title", "summary": "one sentence on the whole topic", "points": [{"text": "key point", "evidence": ["L4"]}], "evidence": ["L3"],\n' +
      '             "fishbone": null or {"question": "the problem or question", "branches": [{"label": "2-6 words", "detail": "one short line", "t": seconds, "evidence": ["L5"]}]}}],\n' +
      ' "conclusions": [{"text": "...", "evidence": ["L7", "L8"]}],\n' +
      ' "todos": [{"text": "...", "owner": "对方" or "你" or null, "evidence": ["L9"]}],\n' +
      ' "terms": [{"name": "correct spelling", "note": "who or what, a few words", "heard": ["how it was misrecognised"]}]}\n' +
      'Rules (be brief: these notes are read at a glance during the meeting):\n' +
      '- title: a name for the whole meeting, like a calendar entry (at most 12 Chinese characters or 6 words; no date, no quotes, not "会议" alone). Keep the current title unless the meeting\'s subject has clearly changed.\n' +
      '- summary: at most 3 short sentences.\n' +
      `- Topics in time order, ${frozen > 0 ? 'returning only the topics in the current notes and at most one new one after them' : `at most ${NotesEngine.MAX_TOPICS} in total`}. A topic is a stretch of the meeting, usually 3-10 minutes, not a single remark: start a new one only when the subject clearly changes and the current topic started at least 2 minutes before the newest line${isFinal ? '' : '; add at most one new topic per update'}. Otherwise add to the current one, and merge small neighbouring topics. Keep earlier topics as they are unless new lines correct them. The last topic is the one being discussed now.\n` +
      '- A topic\'s summary is one sentence on the whole topic, at most 40 Chinese characters or 25 words: as the topic grows, rewrite it; never append to it or narrate what came next ("最新", "又", "补充", "then", "later").\n' +
      '- At most 4 points per topic, each one short phrase. Merge rather than repeat.\n' +
      '- At most 5 conclusions and only real to-dos (often none).\n' +
      '- Add a fishbone only to a topic that discusses causes, reasons or factors (3-5 branches); otherwise null.\n' +
      '- Every topic, point, branch, conclusion and to-do needs evidence: the ids of the lines that say it. Never state anything the transcript does not say.\n' +
      '- terms: at most 10 in total, replacing less useful ones rather than adding: first names the transcript misspells (heard), then the people, places and jargon a reader would not know. Leave out what everyone knows (a famous company, index or politician) unless it was misheard. name is the correct spelling in the transcript\'s language (no translation in brackets); heard lists only the wrong forms the transcript used, and only of that same thing: a name said again and again in one spelling that context doesn\'t tie to a known one ("我们 twoty", "our platform") is a thing of its own, its own term with that spelling, not a mishearing of a similar name; note is a few words.\n' +
      `- Write the meeting title and every summary, title, point, branch, conclusion and to-do in ${language}, even when the transcript is in another language. Only term names keep the transcript's spelling.\n` +
      '- Write about what was said, never about the transcript or recognition quality.\n' +
      '- Use empty arrays when there is nothing. No markdown, no text outside the JSON.';
  }

  private static compactJson(n: MeetingNotes, from: number = 0): string {
    const o = new Map<string, JsonValue>();
    if (n.title !== null) o.set('title', JsonValue.str(n.title));
    o.set('summary', JsonValue.str(n.summary));
    o.set('topics', JsonValue.arr(n.topics.slice(from).map((t: NoteTopic) => {
      const m = new Map<string, JsonValue>();
      m.set('start', JsonValue.num(t.start));
      m.set('title', JsonValue.str(t.title));
      m.set('summary', JsonValue.str(t.summary));
      m.set('points', JsonValue.arr(t.points.map((p: string) => JsonValue.str(p))));
      if (t.fishbone !== null) m.set('fishbone', t.fishbone.toJson());
      return JsonValue.obj(m);
    })));
    o.set('conclusions', JsonValue.arr(n.conclusions.map((c: NoteItem) => JsonValue.str(c.text))));
    o.set('todos', JsonValue.arr(n.todos.map((t: NoteItem) => JsonValue.str(t.text))));
    o.set('terms', JsonValue.arr(n.terms.map((t: NoteTerm) => t.toJson())));
    return JsonCodec.writeObj(o, false);
  }

  static parse(raw: string, times: number[], startedAt: number): MeetingNotes | null {
    const a = raw.indexOf('{');
    const b = raw.lastIndexOf('}');
    if (a < 0 || b <= a) return null;
    const root = JsonCodec.parseObject(raw.substring(a, b + 1));
    if (root === null) return null;

    const strVal = (v: JsonValue | undefined | null): string => {
      const s = v !== undefined && v !== null ? v.asString() : null;
      return s !== null ? s.trim() : '';
    };
    const lineNums = (v: JsonValue | undefined): number[] => {
      if (v === undefined) return [];
      const set = new Set<number>();
      const arr = v.asArray();
      for (let i = 0; i < arr.length; i++) {
        const m = /\d+/.exec(strVal(arr[i]));
        if (m !== null) {
          const num = parseInt(m[0], 10);
          if (num >= 1 && num <= times.length) set.add(num);
        }
      }
      const out: number[] = [];
      set.forEach((n: number) => out.push(n));
      return out;
    };
    const support = (v: JsonValue | undefined): number => lineNums(v).length;
    const minTime = (v: JsonValue | undefined): number | null => {
      const nums = lineNums(v);
      if (nums.length === 0) return null;
      let m = nums[0];
      for (let i = 1; i < nums.length; i++) {
        if (nums[i] < m) m = nums[i];
      }
      return times[m - 1];
    };

    const n = new MeetingNotes();
    n.summary = strVal(root.get('summary'));
    const rawTitle = strVal(root.get('title')).replace(/^["“”「」《》]+|["“”「」《》]+$/g, '');
    n.title = rawTitle.length > 0 ? rawTitle : null;

    const rawTopics = jObjGetArr(root, 'topics');
    for (let i = 0; i < rawTopics.length; i++) {
      const t = rawTopics[i].asObject();
      if (t === null) continue;
      const topicTitle = strVal(t.get('title'));
      if (topicTitle.length === 0) continue;

      let fish: Fishbone | null = null;
      const fo = jObjGetObj(t, 'fishbone');
      if (fo !== null) {
        const branches: FishboneBranch[] = [];
        const rawBr = jObjGetArr(fo, 'branches');
        for (let bi = 0; bi < rawBr.length; bi++) {
          const bo = rawBr[bi].asObject();
          if (bo === null) continue;
          const label = strVal(bo.get('label'));
          if (label.length === 0) continue;
          branches.push(new FishboneBranch(
            label,
            strVal(bo.get('detail')),
            minTime(bo.get('evidence')) ?? jObjGetNum(bo, 't'),
            support(bo.get('evidence'))
          ));
        }
        if (branches.length >= 2) {
          fish = new Fishbone(strVal(fo.get('question')), branches);
        }
      }

      const points: string[] = [];
      const pointTimes: (number | null)[] = [];
      const rawPts = jObjGetArr(t, 'points');
      for (let pi = 0; pi < rawPts.length; pi++) {
        const po = rawPts[pi].asObject();
        const text = po !== null ? strVal(po.get('text')) : strVal(rawPts[pi]);
        if (text.length === 0) continue;
        points.push(text);
        pointTimes.push(po !== null ? minTime(po.get('evidence')) : null);
      }

      let said = minTime(t.get('evidence'));
      for (let pi = 0; pi < pointTimes.length; pi++) {
        const pt = pointTimes[pi];
        if (pt !== null && (said === null || pt < said)) said = pt;
      }
      n.topics.push(new NoteTopic(
        said ?? jObjGetNum(t, 'start') ?? startedAt,
        topicTitle,
        strVal(t.get('summary')),
        points,
        pointTimes.some((pt: number | null) => pt !== null) ? pointTimes : null,
        fish
      ));
    }

    const parseItems = (key: string): NoteItem[] => {
      const out: NoteItem[] = [];
      const arr = jObjGetArr(root, key);
      for (let i = 0; i < arr.length; i++) {
        const o = arr[i].asObject();
        if (o === null) continue;
        const text = strVal(o.get('text'));
        if (text.length === 0) continue;
        const owner = strVal(o.get('owner'));
        out.push(new NoteItem(text, owner.length > 0 ? owner : null, support(o.get('evidence')), minTime(o.get('evidence'))));
      }
      return out;
    };

    n.conclusions = parseItems('conclusions');
    n.todos = parseItems('todos');

    const rawTerms = jObjGetArr(root, 'terms');
    for (let i = 0; i < rawTerms.length; i++) {
      const o = rawTerms[i].asObject();
      if (o === null) continue;
      const name = strVal(o.get('name'));
      if (name.length === 0) continue;
      const heard: string[] = [];
      const rawH = jObjGetArr(o, 'heard');
      for (let hi = 0; hi < rawH.length; hi++) {
        const hs = strVal(rawH[hi]);
        if (hs.length > 0 && hs !== name) heard.push(hs);
      }
      n.terms.push(new NoteTerm(name, strVal(o.get('note')), heard));
    }
    if (n.terms.length > 20) {
      n.terms = NoteTerm.ordered(n.terms).slice(0, 20);
    }
    return n.isEmpty ? null : n;
  }
}
