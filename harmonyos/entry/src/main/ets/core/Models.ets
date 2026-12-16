/*
 * Core meeting data models matching upstream Mac/Android session.json byte-for-byte,
 * preserving unknown fields in `extra` for cross-platform interoperability.
 */

import {
  JsonCodec,
  JsonValue,
  jObjGetArr,
  jObjGetBool,
  jObjGetInt,
  jObjGetNum,
  jObjGetObj,
  jObjGetStr
} from './JsonCodec';
import { Iso8601 } from './Support';
import { Strings } from './Strings';

export class LineFix {
  from: string;
  to: string;
  ask: boolean | null;
  off: boolean | null;
  user: boolean | null;

  constructor(
    from: string,
    to: string,
    ask: boolean | null = null,
    off: boolean | null = null,
    user: boolean | null = null
  ) {
    this.from = from;
    this.to = to;
    this.ask = ask;
    this.off = off;
    this.user = user;
  }

  get applied(): boolean {
    return this.ask !== true && this.off !== true;
  }

  copy(): LineFix {
    return new LineFix(this.from, this.to, this.ask, this.off, this.user);
  }

  equals(other: LineFix): boolean {
    return this.from === other.from &&
      this.to === other.to &&
      this.ask === other.ask &&
      this.off === other.off &&
      this.user === other.user;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('from', JsonValue.str(this.from));
    m.set('to', JsonValue.str(this.to));
    if (this.ask !== null) {
      m.set('ask', JsonValue.bool(this.ask));
    }
    if (this.off !== null) {
      m.set('off', JsonValue.bool(this.off));
    }
    if (this.user !== null) {
      m.set('user', JsonValue.bool(this.user));
    }
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): LineFix {
    return new LineFix(
      jObjGetStr(m, 'from') ?? '',
      jObjGetStr(m, 'to') ?? '',
      jObjGetBool(m, 'ask'),
      jObjGetBool(m, 'off'),
      jObjGetBool(m, 'user')
    );
  }
}

export class LineFixApplyHook {
  static applyFn: ((fixes: LineFix[], src: string) => string) | null = null;
}

export class TranscriptLine {
  id: string;
  t: number;
  speaker: string;
  src: string;
  dst: string | null;
  srcLang: string;
  dstLang: string;
  voice: number | null;
  via: string | null;
  fixes: LineFix[] | null;

  constructor(
    id: string = '',
    t: number = 0.0,
    speaker: string = 'them',
    src: string = '',
    dst: string | null = null,
    srcLang: string = '',
    dstLang: string = '',
    voice: number | null = null,
    via: string | null = null,
    fixes: LineFix[] | null = null
  ) {
    this.id = id;
    this.t = t;
    this.speaker = speaker;
    this.src = src;
    this.dst = dst;
    this.srcLang = srcLang;
    this.dstLang = dstLang;
    this.voice = voice;
    this.via = via;
    this.fixes = fixes;
  }

  copy(): TranscriptLine {
    const copiedFixes = this.fixes !== null ? this.fixes.map((f: LineFix) => f.copy()) : null;
    return new TranscriptLine(
      this.id,
      this.t,
      this.speaker,
      this.src,
      this.dst,
      this.srcLang,
      this.dstLang,
      this.voice,
      this.via,
      copiedFixes
    );
  }

  get shown(): string {
    if (this.fixes === null || this.fixes.length === 0) {
      return this.src;
    }
    if (LineFixApplyHook.applyFn !== null) {
      return LineFixApplyHook.applyFn(this.fixes, this.src);
    }
    let text = this.src;
    for (let i = 0; i < this.fixes.length; i++) {
      const f = this.fixes[i];
      if (!f.applied || f.from.length === 0) {
        continue;
      }
      const idx = text.indexOf(f.from);
      if (idx >= 0) {
        text = text.substring(0, idx) + f.to + text.substring(idx + f.from.length);
      }
    }
    return text;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('id', JsonValue.str(this.id));
    m.set('t', JsonValue.num(this.t));
    m.set('speaker', JsonValue.str(this.speaker));
    m.set('src', JsonValue.str(this.src));
    if (this.dst !== null) {
      m.set('dst', JsonValue.str(this.dst));
    }
    m.set('srcLang', JsonValue.str(this.srcLang));
    m.set('dstLang', JsonValue.str(this.dstLang));
    if (this.voice !== null) {
      m.set('voice', JsonValue.num(this.voice));
    }
    if (this.via !== null) {
      m.set('via', JsonValue.str(this.via));
    }
    if (this.fixes !== null) {
      m.set('fixes', JsonValue.arr(this.fixes.map((f: LineFix) => f.toJson())));
    }
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): TranscriptLine {
    const rawFixes = m.get('fixes');
    let fixes: LineFix[] | null = null;
    if (rawFixes !== undefined) {
      const arr = rawFixes.asArray();
      fixes = [];
      for (let i = 0; i < arr.length; i++) {
        const fo = arr[i].asObject();
        if (fo !== null) {
          fixes.push(LineFix.fromJson(fo));
        }
      }
    }
    return new TranscriptLine(
      jObjGetStr(m, 'id') ?? '',
      jObjGetNum(m, 't') ?? 0.0,
      jObjGetStr(m, 'speaker') ?? 'them',
      jObjGetStr(m, 'src') ?? '',
      jObjGetStr(m, 'dst'),
      jObjGetStr(m, 'srcLang') ?? '',
      jObjGetStr(m, 'dstLang') ?? '',
      jObjGetInt(m, 'voice'),
      jObjGetStr(m, 'via'),
      fixes
    );
  }
}

export class VoiceGuess {
  name: string;
  evidence: string;

  constructor(name: string = '', evidence: string = '') {
    this.name = name;
    this.evidence = evidence;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('name', JsonValue.str(this.name));
    m.set('evidence', JsonValue.str(this.evidence));
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): VoiceGuess {
    return new VoiceGuess(jObjGetStr(m, 'name') ?? '', jObjGetStr(m, 'evidence') ?? '');
  }
}

export class FishboneBranch {
  label: string;
  detail: string;
  t: number | null;
  support: number;

  constructor(label: string = '', detail: string = '', t: number | null = null, support: number = 0) {
    this.label = label;
    this.detail = detail;
    this.t = t;
    this.support = support;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('label', JsonValue.str(this.label));
    m.set('detail', JsonValue.str(this.detail));
    if (this.t !== null) {
      m.set('t', JsonValue.num(this.t));
    }
    m.set('support', JsonValue.num(this.support));
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): FishboneBranch {
    return new FishboneBranch(
      jObjGetStr(m, 'label') ?? '',
      jObjGetStr(m, 'detail') ?? '',
      jObjGetNum(m, 't'),
      jObjGetInt(m, 'support') ?? 0
    );
  }
}

export class Fishbone {
  question: string;
  branches: FishboneBranch[];

  constructor(question: string = '', branches: FishboneBranch[] = []) {
    this.question = question;
    this.branches = branches;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('question', JsonValue.str(this.question));
    m.set('branches', JsonValue.arr(this.branches.map((b: FishboneBranch) => b.toJson())));
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): Fishbone {
    const arr = jObjGetArr(m, 'branches');
    const branches: FishboneBranch[] = [];
    for (let i = 0; i < arr.length; i++) {
      const bo = arr[i].asObject();
      if (bo !== null) {
        branches.push(FishboneBranch.fromJson(bo));
      }
    }
    return new Fishbone(jObjGetStr(m, 'question') ?? '', branches);
  }
}

export class NoteTopic {
  start: number;
  title: string;
  summary: string;
  points: string[];
  pointTimes: (number | null)[] | null;
  fishbone: Fishbone | null;

  constructor(
    start: number = 0.0,
    title: string = '',
    summary: string = '',
    points: string[] = [],
    pointTimes: (number | null)[] | null = null,
    fishbone: Fishbone | null = null
  ) {
    this.start = start;
    this.title = title;
    this.summary = summary;
    this.points = points;
    this.pointTimes = pointTimes;
    this.fishbone = fishbone;
  }

  pointTime(i: number): number | null {
    if (this.pointTimes === null || i < 0 || i >= this.pointTimes.length) {
      return null;
    }
    return this.pointTimes[i];
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('start', JsonValue.num(this.start));
    m.set('title', JsonValue.str(this.title));
    m.set('summary', JsonValue.str(this.summary));
    m.set('points', JsonValue.arr(this.points.map((p: string) => JsonValue.str(p))));
    if (this.pointTimes !== null) {
      m.set('pointTimes', JsonValue.arr(this.pointTimes.map((t: number | null) => t !== null ? JsonValue.num(t) : JsonValue.nullVal())));
    }
    if (this.fishbone !== null) {
      m.set('fishbone', this.fishbone.toJson());
    }
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): NoteTopic {
    const points: string[] = [];
    const rawPoints = jObjGetArr(m, 'points');
    for (let i = 0; i < rawPoints.length; i++) {
      const s = rawPoints[i].asString();
      if (s !== null) {
        points.push(s);
      }
    }
    let pointTimes: (number | null)[] | null = null;
    const rawPt = m.get('pointTimes');
    if (rawPt !== undefined) {
      pointTimes = rawPt.asArray().map((v: JsonValue) => v.asNumber());
    }
    const fishObj = jObjGetObj(m, 'fishbone');
    return new NoteTopic(
      jObjGetNum(m, 'start') ?? 0.0,
      jObjGetStr(m, 'title') ?? '',
      jObjGetStr(m, 'summary') ?? '',
      points,
      pointTimes,
      fishObj !== null ? Fishbone.fromJson(fishObj) : null
    );
  }
}

export class NoteItem {
  text: string;
  owner: string | null;
  support: number;
  t: number | null;

  constructor(text: string = '', owner: string | null = null, support: number = 0, t: number | null = null) {
    this.text = text;
    this.owner = owner;
    this.support = support;
    this.t = t;
  }

  get ownerShown(): string | null {
    const o = this.owner;
    if (o === null) {
      return null;
    }
    if (o === '你' || o === '对方' || o === '未识别') {
      return Strings.L(o);
    }
    if (o.startsWith('说话人')) {
      const num = parseInt(o.substring(3).trim(), 10);
      if (!Number.isNaN(num)) {
        return Strings.LF('说话人 %lld', num);
      }
    }
    return o;
  }

  get withOwner(): string {
    const shown = this.ownerShown;
    if (shown === null) {
      return this.text;
    }
    const suffix = Strings.LF('待办的负责人 %@', shown);
    if (suffix === `待办的负责人 ${shown}`) {
      return `${this.text}（${shown}）`;
    }
    return this.text + suffix;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('text', JsonValue.str(this.text));
    if (this.owner !== null) {
      m.set('owner', JsonValue.str(this.owner));
    }
    m.set('support', JsonValue.num(this.support));
    if (this.t !== null) {
      m.set('t', JsonValue.num(this.t));
    }
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): NoteItem {
    return new NoteItem(
      jObjGetStr(m, 'text') ?? '',
      jObjGetStr(m, 'owner'),
      jObjGetInt(m, 'support') ?? 0,
      jObjGetNum(m, 't')
    );
  }
}

export class NoteTerm {
  name: string;
  note: string;
  heard: string[];

  constructor(name: string = '', note: string = '', heard: string[] = []) {
    this.name = name;
    this.note = note;
    this.heard = heard;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('name', JsonValue.str(this.name));
    m.set('note', JsonValue.str(this.note));
    m.set('heard', JsonValue.arr(this.heard.map((h: string) => JsonValue.str(h))));
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): NoteTerm {
    const heard: string[] = [];
    const arr = jObjGetArr(m, 'heard');
    for (let i = 0; i < arr.length; i++) {
      const s = arr[i].asString();
      if (s !== null) {
        heard.push(s);
      }
    }
    return new NoteTerm(jObjGetStr(m, 'name') ?? '', jObjGetStr(m, 'note') ?? '', heard);
  }

  static ordered(terms: NoteTerm[]): NoteTerm[] {
    const withHeard: NoteTerm[] = [];
    const withoutHeard: NoteTerm[] = [];
    for (let i = 0; i < terms.length; i++) {
      if (terms[i].heard.length > 0) {
        withHeard.push(terms[i]);
      } else {
        withoutHeard.push(terms[i]);
      }
    }
    return withHeard.concat(withoutHeard);
  }

  static keepingOrder(oldTerms: NoteTerm[], newTerms: NoteTerm[]): NoteTerm[] {
    const rank = new Map<string, number>();
    for (let i = 0; i < oldTerms.length; i++) {
      if (!rank.has(oldTerms[i].name)) {
        rank.set(oldTerms[i].name, i);
      }
    }
    const indexed: number[] = [];
    for (let i = 0; i < newTerms.length; i++) {
      indexed.push(i);
    }
    indexed.sort((a: number, b: number) => {
      const ra = rank.get(newTerms[a].name) ?? (oldTerms.length + a);
      const rb = rank.get(newTerms[b].name) ?? (oldTerms.length + b);
      if (ra !== rb) {
        return ra - rb;
      }
      return a - b;
    });
    return indexed.map((idx: number) => newTerms[idx]);
  }
}

export class MeetingNotes {
  title: string | null;
  summary: string;
  topics: NoteTopic[];
  conclusions: NoteItem[];
  todos: NoteItem[];
  terms: NoteTerm[];
  covered: number;
  final: boolean;
  updatedAtMs: number | null;

  constructor(
    title: string | null = null,
    summary: string = '',
    topics: NoteTopic[] = [],
    conclusions: NoteItem[] = [],
    todos: NoteItem[] = [],
    terms: NoteTerm[] = [],
    covered: number = 0,
    finalFlag: boolean = false,
    updatedAtMs: number | null = null
  ) {
    this.title = title;
    this.summary = summary;
    this.topics = topics;
    this.conclusions = conclusions;
    this.todos = todos;
    this.terms = terms;
    this.covered = covered;
    this.final = finalFlag;
    this.updatedAtMs = updatedAtMs;
  }

  get isEmpty(): boolean {
    return this.summary.length === 0 && this.topics.length === 0;
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    if (this.title !== null) {
      m.set('title', JsonValue.str(this.title));
    }
    m.set('summary', JsonValue.str(this.summary));
    m.set('topics', JsonValue.arr(this.topics.map((t: NoteTopic) => t.toJson())));
    m.set('conclusions', JsonValue.arr(this.conclusions.map((c: NoteItem) => c.toJson())));
    m.set('todos', JsonValue.arr(this.todos.map((t: NoteItem) => t.toJson())));
    m.set('terms', JsonValue.arr(this.terms.map((t: NoteTerm) => t.toJson())));
    m.set('covered', JsonValue.num(this.covered));
    m.set('final', JsonValue.bool(this.final));
    if (this.updatedAtMs !== null) {
      m.set('updatedAt', JsonValue.str(Iso8601.write(this.updatedAtMs)));
    }
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): MeetingNotes {
    const topics: NoteTopic[] = [];
    const rawTopics = jObjGetArr(m, 'topics');
    for (let i = 0; i < rawTopics.length; i++) {
      const o = rawTopics[i].asObject();
      if (o !== null) {
        topics.push(NoteTopic.fromJson(o));
      }
    }
    const conclusions: NoteItem[] = [];
    const rawConc = jObjGetArr(m, 'conclusions');
    for (let i = 0; i < rawConc.length; i++) {
      const o = rawConc[i].asObject();
      if (o !== null) {
        conclusions.push(NoteItem.fromJson(o));
      }
    }
    const todos: NoteItem[] = [];
    const rawTodos = jObjGetArr(m, 'todos');
    for (let i = 0; i < rawTodos.length; i++) {
      const o = rawTodos[i].asObject();
      if (o !== null) {
        todos.push(NoteItem.fromJson(o));
      }
    }
    const terms: NoteTerm[] = [];
    const rawTerms = jObjGetArr(m, 'terms');
    for (let i = 0; i < rawTerms.length; i++) {
      const o = rawTerms[i].asObject();
      if (o !== null) {
        terms.push(NoteTerm.fromJson(o));
      }
    }
    return new MeetingNotes(
      jObjGetStr(m, 'title'),
      jObjGetStr(m, 'summary') ?? '',
      topics,
      conclusions,
      todos,
      terms,
      jObjGetInt(m, 'covered') ?? 0,
      jObjGetBool(m, 'final') ?? false,
      Iso8601.read(jObjGetStr(m, 'updatedAt'))
    );
  }
}

export class Session {
  private static readonly KNOWN_KEYS: Set<string> = new Set<string>([
    'id', 'title', 'startedAt', 'endedAt', 'lines', 'hasAudio', 'notes', 'renamed',
    'voiceNames', 'voiceGuesses', 'sourceFile', 'sourcePath', 'importing', 'room'
  ]);

  id: string;
  title: string;
  startedAtMs: number;
  endedAtMs: number | null;
  lines: TranscriptLine[];
  hasAudio: boolean;
  notes: MeetingNotes | null;
  renamed: boolean | null;
  voiceNames: Map<string, string> | null;
  voiceGuesses: Map<string, VoiceGuess> | null;
  sourceFile: string | null;
  sourcePath: string | null;
  importing: boolean | null;
  room: boolean | null;
  extra: Map<string, JsonValue>;

  constructor(
    id: string = '',
    title: string = '',
    startedAtMs: number = Date.now(),
    endedAtMs: number | null = null,
    lines: TranscriptLine[] = [],
    hasAudio: boolean = false,
    notes: MeetingNotes | null = null,
    renamed: boolean | null = null,
    voiceNames: Map<string, string> | null = null,
    voiceGuesses: Map<string, VoiceGuess> | null = null,
    sourceFile: string | null = null,
    sourcePath: string | null = null,
    importing: boolean | null = null,
    room: boolean | null = null,
    extra: Map<string, JsonValue> = new Map<string, JsonValue>()
  ) {
    this.id = id;
    this.title = title;
    this.startedAtMs = startedAtMs;
    this.endedAtMs = endedAtMs;
    this.lines = lines;
    this.hasAudio = hasAudio;
    this.notes = notes;
    this.renamed = renamed;
    this.voiceNames = voiceNames;
    this.voiceGuesses = voiceGuesses;
    this.sourceFile = sourceFile;
    this.sourcePath = sourcePath;
    this.importing = importing;
    this.room = room;
    this.extra = extra;
  }

  get durationSeconds(): number {
    const end = this.endedAtMs !== null ? this.endedAtMs : Date.now();
    return Math.max(0, (end - this.startedAtMs) / 1000.0);
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    this.extra.forEach((val: JsonValue, key: string) => {
      m.set(key, val);
    });
    m.set('id', JsonValue.str(this.id));
    m.set('title', JsonValue.str(this.title));
    m.set('startedAt', JsonValue.str(Iso8601.write(this.startedAtMs)));
    if (this.endedAtMs !== null) {
      m.set('endedAt', JsonValue.str(Iso8601.write(this.endedAtMs)));
    }
    m.set('lines', JsonValue.arr(this.lines.map((l: TranscriptLine) => l.toJson())));
    m.set('hasAudio', JsonValue.bool(this.hasAudio));
    if (this.notes !== null) {
      m.set('notes', this.notes.toJson());
    }
    if (this.renamed !== null) {
      m.set('renamed', JsonValue.bool(this.renamed));
    }
    if (this.voiceNames !== null) {
      const vn = new Map<string, JsonValue>();
      this.voiceNames.forEach((v: string, k: string) => {
        vn.set(k, JsonValue.str(v));
      });
      m.set('voiceNames', JsonValue.obj(vn));
    }
    if (this.voiceGuesses !== null) {
      const vg = new Map<string, JsonValue>();
      this.voiceGuesses.forEach((v: VoiceGuess, k: string) => {
        vg.set(k, v.toJson());
      });
      m.set('voiceGuesses', JsonValue.obj(vg));
    }
    if (this.sourceFile !== null) {
      m.set('sourceFile', JsonValue.str(this.sourceFile));
    }
    if (this.sourcePath !== null) {
      m.set('sourcePath', JsonValue.str(this.sourcePath));
    }
    if (this.importing !== null) {
      m.set('importing', JsonValue.bool(this.importing));
    }
    if (this.room !== null) {
      m.set('room', JsonValue.bool(this.room));
    }
    return JsonValue.obj(m);
  }

  static fromJson(m: Map<string, JsonValue>): Session {
    const lines: TranscriptLine[] = [];
    const rawLines = jObjGetArr(m, 'lines');
    for (let i = 0; i < rawLines.length; i++) {
      const lo = rawLines[i].asObject();
      if (lo !== null) {
        lines.push(TranscriptLine.fromJson(lo));
      }
    }
    const notesObj = jObjGetObj(m, 'notes');
    const vnObj = jObjGetObj(m, 'voiceNames');
    let voiceNames: Map<string, string> | null = null;
    if (vnObj !== null) {
      voiceNames = new Map<string, string>();
      vnObj.forEach((val: JsonValue, k: string) => {
        voiceNames!.set(k, val.asString() ?? '');
      });
    }
    const vgObj = jObjGetObj(m, 'voiceGuesses');
    let voiceGuesses: Map<string, VoiceGuess> | null = null;
    if (vgObj !== null) {
      voiceGuesses = new Map<string, VoiceGuess>();
      vgObj.forEach((val: JsonValue, k: string) => {
        const go = val.asObject();
        voiceGuesses!.set(k, go !== null ? VoiceGuess.fromJson(go) : new VoiceGuess());
      });
    }
    const extra = new Map<string, JsonValue>();
    m.forEach((val: JsonValue, k: string) => {
      if (!Session.KNOWN_KEYS.has(k)) {
        extra.set(k, val);
      }
    });
    return new Session(
      jObjGetStr(m, 'id') ?? '',
      jObjGetStr(m, 'title') ?? '',
      Iso8601.read(jObjGetStr(m, 'startedAt')) ?? 0,
      Iso8601.read(jObjGetStr(m, 'endedAt')),
      lines,
      jObjGetBool(m, 'hasAudio') ?? false,
      notesObj !== null ? MeetingNotes.fromJson(notesObj) : null,
      jObjGetBool(m, 'renamed'),
      voiceNames,
      voiceGuesses,
      jObjGetStr(m, 'sourceFile'),
      jObjGetStr(m, 'sourcePath'),
      jObjGetBool(m, 'importing'),
      jObjGetBool(m, 'room'),
      extra
    );
  }

  static read(text: string): Session | null {
    const obj = JsonCodec.parseObject(text);
    return obj !== null ? Session.fromJson(obj) : null;
  }
}
