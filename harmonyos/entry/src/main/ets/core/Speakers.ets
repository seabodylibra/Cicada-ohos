/*
 * On-device speaker voiceprint clustering (WeSpeaker ResNet34-LM 256-dim cosine similarity),
 * speaker label thresholds (SHOWN_AFTER=5), and LLM-assisted speaker naming with evidence checks.
 */

import { JsonCodec, JsonValue, jObjGetArr, jObjGetStr } from './JsonCodec';
import { ChatOptions, LingClient, Priority } from './LingClient';
import { MeetingNotes, Session, TranscriptLine, VoiceGuess } from './Models';
import { SessionStore } from './SessionStore';
import { Strings } from './Strings';
import { Languages, Log } from './Support';

export interface Voiceprinter {
  embed(samples: Int16Array): Promise<Float32Array | null>;
}

export class VoiceClusterer {
  static readonly NEW_SECONDS = 2.0;
  static readonly JOIN = 0.5;
  static readonly START_NEW = 0.5;

  private sums: Float32Array[] = [];

  merge(from: number, into: number): void {
    if (from < 0 || from >= this.sums.length || into < 0 || into >= this.sums.length || from === into) {
      return;
    }
    const a = this.sums[into];
    const b = this.sums[from];
    for (let i = 0; i < a.length; i++) {
      a[i] += b[i];
      b[i] = 0;
    }
  }

  label(v: Float32Array, seconds: number): number | null {
    let best = -1;
    let bestSim = -1.0;
    for (let i = 0; i < this.sums.length; i++) {
      const s = this.sums[i];
      let dot = 0.0;
      let sq = 0.0;
      for (let k = 0; k < s.length; k++) {
        dot += v[k] * s[k];
        sq += s[k] * s[k];
      }
      const sim = dot / Math.max(Math.sqrt(sq), 1.1920929e-7);
      if (sim > bestSim) {
        bestSim = sim;
        best = i;
      }
    }
    if (best >= 0 && bestSim >= VoiceClusterer.JOIN) {
      const s = this.sums[best];
      for (let k = 0; k < s.length; k++) {
        s[k] += v[k];
      }
      return best;
    }
    if (seconds >= VoiceClusterer.NEW_SECONDS && (this.sums.length === 0 || bestSim < VoiceClusterer.START_NEW)) {
      this.sums.push(new Float32Array(v));
      return this.sums.length - 1;
    }
    return null;
  }
}

export class SpeakerTagger {
  static readonly MIN_SECONDS = 0.5;

  private readonly voiceprints: Voiceprinter | null;
  private clusterer: VoiceClusterer = new VoiceClusterer();

  constructor(voiceprints: Voiceprinter | null) {
    this.voiceprints = voiceprints;
  }

  get available(): boolean {
    return this.voiceprints !== null;
  }

  reset(): void {
    this.clusterer = new VoiceClusterer();
  }

  merge(from: number, into: number): void {
    this.clusterer.merge(from, into);
  }

  async embed(samples: Int16Array): Promise<Float32Array | null> {
    if (this.voiceprints === null || samples.length < SpeakerTagger.MIN_SECONDS * 16000) {
      return null;
    }
    return await this.voiceprints.embed(samples);
  }

  label(vector: Float32Array | null, seconds: number): number | null {
    if (vector === null) {
      return null;
    }
    return this.clusterer.label(vector, seconds);
  }
}

export class SpeakerLabels {
  static readonly SHOWN_AFTER = 5;
  static voicesEnabled = true;

  static substantive(text: string): boolean {
    const words = text.split(/\s+/).filter((w: string) => {
      for (let i = 0; i < w.length; i++) {
        const cp = w.codePointAt(i);
        if (cp !== undefined && Languages.isLetter(cp)) return true;
        if (cp !== undefined && cp > 0xffff) i++;
      }
      return false;
    });
    if (words.length >= 3) {
      return true;
    }
    let cjkCount = 0;
    for (let i = 0; i < text.length; i++) {
      const cp = text.codePointAt(i);
      if (cp === undefined) continue;
      if (cp > 0xffff) i++;
      if (Languages.isIdeographic(cp) || (cp >= 0x3040 && cp <= 0x30ff) || (cp >= 0xac00 && cp <= 0xd7a3)) {
        cjkCount++;
      }
    }
    return cjkCount >= 4;
  }

  static voiceNumbers(lines: TranscriptLine[]): Map<number, number> {
    const count = new Map<number, number>();
    const reached = new Map<number, number>();
    for (let i = 0; i < lines.length; i++) {
      const l = lines[i];
      if (l.speaker !== 'them' || l.voice === null || !SpeakerLabels.substantive(l.src)) {
        continue;
      }
      const nextCount = (count.get(l.voice) ?? 0) + 1;
      count.set(l.voice, nextCount);
      if (nextCount === SpeakerLabels.SHOWN_AFTER) {
        reached.set(l.voice, i);
      }
    }
    const keys: number[] = [];
    reached.forEach((_pos: number, v: number) => keys.push(v));
    keys.sort((a: number, b: number) => (reached.get(a) ?? 0) - (reached.get(b) ?? 0));
    if (keys.length < 2) {
      return new Map<number, number>();
    }
    const out = new Map<number, number>();
    for (let i = 0; i < keys.length; i++) {
      out.set(keys[i], i + 1);
    }
    return out;
  }

  static numbers(lines: TranscriptLine[]): Map<string, number> {
    if (!SpeakerLabels.voicesEnabled) {
      return new Map<string, number>();
    }
    const vn = SpeakerLabels.voiceNumbers(lines);
    const out = new Map<string, number>();
    for (let i = 0; i < lines.length; i++) {
      const l = lines[i];
      if (l.speaker === 'them' && l.voice !== null) {
        const n = vn.get(l.voice);
        if (n !== undefined) {
          out.set(l.id, n);
        }
      }
    }
    return out;
  }

  static names(s: Session): Map<number, string> {
    if (s.voiceNames === null && s.voiceGuesses === null) {
      return new Map<number, string>();
    }
    const out = new Map<number, string>();
    SpeakerLabels.voiceNumbers(s.lines).forEach((num: number, v: number) => {
      const k = String(v);
      const mine = s.voiceNames?.get(k);
      if (mine !== undefined) {
        if (mine.length > 0) {
          out.set(num, mine);
        }
      } else {
        const g = s.voiceGuesses?.get(k);
        if (g !== undefined && g.name.length > 0) {
          out.set(num, g.name);
        }
      }
    });
    return out;
  }

  static voiceOf(lines: TranscriptLine[], num: number): number | null {
    let found: number | null = null;
    SpeakerLabels.voiceNumbers(lines).forEach((n: number, v: number) => {
      if (n === num && found === null) {
        found = v;
      }
    });
    return found;
  }

  static label(num: number, names: Map<number, string>): string {
    return names.get(num) ?? Strings.LF('说话人 %lld', num);
  }

  static named(notes: MeetingNotes, names: Map<number, string>): MeetingNotes {
    const clonedObj = notes.toJson().asObject();
    const n = clonedObj !== null ? MeetingNotes.fromJson(clonedObj) : new MeetingNotes();
    if (names.size === 0) {
      return n;
    }
    const entries: number[] = [];
    names.forEach((_val: string, k: number) => entries.push(k));
    entries.sort((a: number, b: number) => b - a);
    const swap = (text: string): string => {
      if (!text.includes('说话人') && !text.includes('Speaker')) {
        return text;
      }
      let out = text;
      for (let i = 0; i < entries.length; i++) {
        const k = entries[i];
        const nm = names.get(k) ?? '';
        out = out.split(`说话人 ${k}`).join(nm);
        out = out.split(`说话人${k}`).join(nm);
        out = out.split(`Speaker ${k}`).join(nm);
      }
      return out;
    };
    n.summary = swap(n.summary);
    for (let i = 0; i < n.topics.length; i++) {
      n.topics[i].title = swap(n.topics[i].title);
      n.topics[i].summary = swap(n.topics[i].summary);
      n.topics[i].points = n.topics[i].points.map((p: string) => swap(p));
    }
    for (let i = 0; i < n.conclusions.length; i++) {
      n.conclusions[i].text = swap(n.conclusions[i].text);
      if (n.conclusions[i].owner !== null) n.conclusions[i].owner = swap(n.conclusions[i].owner!);
    }
    for (let i = 0; i < n.todos.length; i++) {
      n.todos[i].text = swap(n.todos[i].text);
      if (n.todos[i].owner !== null) n.todos[i].owner = swap(n.todos[i].owner!);
    }
    return n;
  }

  static saysWho(s: Session, numbers: Map<string, number>): boolean {
    return s.sourceFile === null || numbers.size > 0;
  }

  static speakerName(l: TranscriptLine, numbers: Map<string, number>, names: Map<number, string>): string {
    if (l.speaker === 'me') {
      return Strings.L('你 · 同传');
    }
    const n = numbers.get(l.id);
    if (n !== undefined) {
      return SpeakerLabels.label(n, names);
    }
    return numbers.size === 0 ? Strings.L('对方') : Strings.L('未识别');
  }
}

export class SpeakerGuessResult {
  readonly found: Map<number, VoiceGuess>;
  readonly refuted: Map<number, string>;

  constructor(found: Map<number, VoiceGuess>, refuted: Map<number, string>) {
    this.found = found;
    this.refuted = refuted;
  }
}

export class SpeakerNamer {
  static readonly INSTRUCTION =
    'Who are the people labelled 说话人N? Name one only when the transcript makes it clear: they ' +
    'introduce themselves on a line labelled with their own 说话人N; someone addresses them by name just ' +
    'before or after they speak ("Thanks, George" right after 说话人1\'s answer: 说话人1 is George); ' +
    'or others name them as they speak. A name on a 对方 line, or far from any line of 说话人N (an advert, ' +
    'a clip, people introducing themselves on another show), is not theirs. Speech recognition writes ' +
    'names by ear and often misspells them: for a public figure (an official, an executive, a presenter) ' +
    'recognisable from the name and what is said, write the name as the news spells it ("Jensen Hwang" ' +
    '→ "Jensen Huang"); otherwise as written. Leave out anyone ' +
    'you are unsure of. Reply as JSON: {"speakers": [{"speaker": 2, "name": "George", "evidence": "L12"}]}, ' +
    'the evidence being the line with the name; an empty list if none. Check each name\'s spelling before replying.';

  static readonly EVIDENCE_REACH = 2;

  private readonly ling: LingClient;
  private readonly store: SessionStore;
  private busy: Set<string> = new Set<string>();
  private asked: Map<string, number> = new Map<string, number>();

  constructor(ling: LingClient, store: SessionStore) {
    this.ling = ling;
    this.store = store;
  }

  guess(sessionId: string, force: boolean = false): void {
    const s = this.store.get(sessionId);
    if (s === null || !this.ling.hasKey) return;
    const lines = this.store.lines(sessionId);
    if (this.busy.has(sessionId) || !(force || lines.length >= (this.asked.get(sessionId) ?? -1000) + 20)) {
      return;
    }
    const text = SpeakerNamer.content(lines);
    if (text === null) return;
    const numbers = SpeakerLabels.voiceNumbers(lines);
    let allNamed = true;
    numbers.forEach((_n: number, v: number) => {
      if (s.voiceNames?.get(String(v)) === undefined) {
        allNamed = false;
      }
    });
    if (allNamed) return;

    this.busy.add(sessionId);
    this.asked.set(sessionId, lines.length);

    const opts = new ChatOptions();
    opts.json = true;
    opts.maxTokens = 300;
    this.ling.chat(text, SpeakerNamer.INSTRUCTION, Priority.Notes, opts).then((reply: string) => {
      const res = SpeakerNamer.read(reply, lines);
      if (s.voiceGuesses !== null) {
        s.voiceGuesses.forEach((g: VoiceGuess, key: string) => {
          const v = parseInt(key, 10);
          if (!Number.isNaN(v) && !res.found.has(v) && !SpeakerNamer.holds(g, v, lines)) {
            res.refuted.set(v, g.name);
          }
        });
      }
      this.store.setVoiceGuesses(sessionId, res.found, res.refuted);
      Log.d(`speakers: names ${res.found.size} found, ${res.refuted.size} refuted`);
    }).catch(() => {
      Log.d('speakers: naming failed');
    }).finally(() => {
      this.busy.delete(sessionId);
    });
  }

  static content(lines: TranscriptLine[]): string | null {
    const numbers = SpeakerLabels.voiceNumbers(lines);
    if (numbers.size === 0) return null;
    const sb: string[] = [
      'Meeting transcript. Speakers: 你 = the user; 说话人N = one person on the other side, told apart by voice; ' +
      '对方 = someone on the other side, not identified.\n'
    ];
    const recent = lines.slice(Math.max(0, lines.length - 400));
    for (let i = 0; i < recent.length; i++) {
      const l = recent[i];
      const n = l.speaker === 'them' && l.voice !== null ? numbers.get(l.voice) : undefined;
      const who = l.speaker === 'me' ? '你' : (n !== undefined ? `说话人${n}` : '对方');
      sb.push(`[L${i + 1} ${Languages.clock(l.t)} ${who}] ${l.shown}\n`);
    }
    return sb.join('');
  }

  static read(reply: string, all: TranscriptLine[]): SpeakerGuessResult {
    const found = new Map<number, VoiceGuess>();
    const refuted = new Map<number, string>();
    const a = reply.indexOf('{');
    const z = reply.lastIndexOf('}');
    const root = a >= 0 && z > a ? JsonCodec.parseObject(reply.substring(a, z + 1)) : null;
    const list = jObjGetArr(root, 'speakers');
    if (list.length === 0) {
      return new SpeakerGuessResult(found, refuted);
    }
    const voiceOf = new Map<number, number>();
    SpeakerLabels.voiceNumbers(all).forEach((n: number, v: number) => voiceOf.set(n, v));
    const lines = all.slice(Math.max(0, all.length - 400));
    const countVoice = (v: number): number => {
      let c = 0;
      for (let i = 0; i < all.length; i++) {
        if (all[i].voice === v) c++;
      }
      return c;
    };

    for (let idx = 0; idx < list.length; idx++) {
      const o = list[idx].asObject();
      if (o === null) continue;
      const spVal = o.get('speaker');
      const n = spVal !== undefined ? (spVal.asInt() ?? parseInt(spVal.asString() ?? '', 10)) : NaN;
      if (Number.isNaN(n)) continue;
      const v = voiceOf.get(n);
      if (v === undefined) continue;
      const name = (jObjGetStr(o, 'name') ?? '').trim();
      if (name.length === 0 || name.length > 40) continue;
      const ev = jObjGetStr(o, 'evidence') ?? '';
      const m = /\d+/.exec(ev);
      const lineIdx = (m !== null ? parseInt(m[0], 10) : 0) - 1;
      const near = lineIdx >= 0 && lineIdx < lines.length
        ? lines.slice(Math.max(0, lineIdx - SpeakerNamer.EVIDENCE_REACH), Math.min(lines.length, lineIdx + SpeakerNamer.EVIDENCE_REACH + 1))
        : [];
      const hasVoiceNear = near.some((l: TranscriptLine) => l.speaker === 'them' && l.voice === v);
      if (!hasVoiceNear) {
        refuted.set(v, name);
        continue;
      }
      let otherVoice: number | null = null;
      found.forEach((g: VoiceGuess, keyV: number) => {
        if (g.name === name) otherVoice = keyV;
      });
      if (otherVoice !== null) {
        if (countVoice(otherVoice) >= countVoice(v)) continue;
        found.delete(otherVoice);
      }
      const l = lines[lineIdx];
      const quote = l.shown.length > 60 ? l.shown.substring(0, 60) + '…' : l.shown;
      found.set(v, new VoiceGuess(name, `${Languages.clock(l.t)} “${quote}”`));
    }
    return new SpeakerGuessResult(found, refuted);
  }

  static holds(g: VoiceGuess, v: number, lines: TranscriptLine[]): boolean {
    if (!g.evidence.includes('“')) return true;
    const parts = g.evidence.split('“');
    const at = parts[0].trim();
    const quote = parts[1].replace(/”$/, '').split('…')[0];
    for (let i = 0; i < lines.length; i++) {
      if (Languages.clock(lines[i].t) === at && lines[i].shown.startsWith(quote)) {
        const near = lines.slice(Math.max(0, i - SpeakerNamer.EVIDENCE_REACH), Math.min(lines.length, i + SpeakerNamer.EVIDENCE_REACH + 1));
        return near.some((l: TranscriptLine) => l.speaker === 'them' && l.voice === v);
      }
    }
    return true;
  }
}
