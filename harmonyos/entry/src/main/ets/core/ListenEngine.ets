/*
 * Core live listening, classroom long-recording resilience (offline segment recovery queue),
 * hold-to-speak face-to-face interpreting, ordered delivery, speaker tagging, and live fixes wiring.
 */

import { LingErrorKind, LingException } from './AICheck';
import { AudioSource, Clip, SAMPLE_RATE, Wav } from './Audio';
import { LingClient } from './LingClient';
import { LiveFixes } from './LiveFixes';
import { Session, TranscriptLine } from './Models';
import { NotesEngine } from './NotesEngine';
import { PressSpeech, Segment, Segmenter, VoiceGate } from './Segmenter';
import { SessionStore } from './SessionStore';
import { AppSettings } from './Settings';
import { SpeakerTagger } from './Speakers';
import { Strings } from './Strings';
import { Languages, Log } from './Support';
import { Heard, TranslateKind, Translator } from './Translator';

export class ProblemInfo {
  readonly kind: string | null;
  readonly text: string | null;

  constructor(kind: string | null, text: string | null) {
    this.kind = kind;
    this.text = text;
  }
}

type VoiceTask = () => Promise<Float32Array | null>;

class QueuedOfflineSegment {
  readonly segment: Segment;
  readonly sessionId: string;
  readonly voice: VoiceTask | null;
  attempts: number = 0;

  constructor(segment: Segment, sessionId: string, voice: VoiceTask | null) {
    this.segment = segment;
    this.sessionId = sessionId;
    this.voice = voice;
  }
}

export class ListeningStats {
  requests: number = 0;
  replays: number = 0;
  failures: number = 0;
  empty: number = 0;
  deferred: number = 0;
  rejected: number = 0;
  asrMs: number = 0;
  voiceprints: number = 0;
  voiceMs: number = 0;
}

export class ListenEngine {
  static readonly SERVER_ERRORS_SHOWN = 3;
  static readonly MAX_OFFLINE_QUEUE = 40; /* Bounded (~5 min of speech) for 90-120 min memory stability */

  private readonly ling: LingClient;
  private readonly translator: Translator;
  private readonly store: SessionStore;
  private readonly notes: NotesEngine;
  private readonly settings: AppSettings;

  private source: AudioSource | null = null;
  private segmenter: Segmenter | null = null;
  private done: Map<number, Heard | null> = new Map<number, Heard | null>();
  private segments: Map<number, Segment> = new Map<number, Segment>();
  private voiceTasks: Map<number, VoiceTask> = new Map<number, VoiceTask>();
  private inFlightPromises: Set<Promise<void>> = new Set<Promise<void>>();
  private offlineQueue: QueuedOfflineSegment[] = [];
  private flushingOffline: boolean = false;
  networkOnline: boolean = true;
  stats: ListeningStats = new ListeningStats();
  private retryAt: number = 0;
  private retryDelayMs: number = 30000;

  private nextToDeliver: number = 1;
  private lineCount: number = 0;
  private lastLine: TranscriptLine | null = null;
  private lastEnd: number = 0.0;
  private hint: string | null = null;
  private candidate: string | null = null;
  private candidateVotes: number = 0;
  private serverErrors: number = 0;
  deferVoiceprints: boolean = false;
  meterVisible: boolean = true;
  private silence: Int16Array = new Int16Array(0);
  private generation: number = 0;
  private delivery: Promise<void> = Promise.resolve();
  private voicesWaiting: number = 0;
  private listeners: (() => void)[] = [];

  private mineChunks: Int16Array[] = [];
  private holdStart: number = 0.0;
  private saidCount: number = 0;

  speakers: SpeakerTagger | null = null;
  fixes: LiveFixes | null = null;
  onVoice: ((sessionId: string) => void) | null = null;
  onWords: (() => void) | null = null;
  onSaid: ((text: string, lang: string) => void) | null = null;
  tap: ((pcm: Int16Array) => void) | null = null;
  encoder: ((pcm: Int16Array) => Promise<Clip | null>) | null = null;

  listening: boolean = false;
  sessionId: string | null = null;
  sourceKind: string | null = null;
  problem: string | null = null;
  problemKind: string | null = null;
  level: number = 0.0;
  heardSeconds: number = 0.0;
  peak: number = 0.0;
  holding: boolean = false;
  saying: boolean = false;
  muted: boolean = false;
  sayProblem: string | null = null;

  constructor(
    ling: LingClient,
    translator: Translator,
    store: SessionStore,
    notes: NotesEngine,
    settings: AppSettings
  ) {
    this.ling = ling;
    this.translator = translator;
    this.store = store;
    this.notes = notes;
    this.settings = settings;
    this.translator.glossary = (): string[] => this.notes.glossary();
    this.notes.language = (): string => Languages.englishName(this.settings.notesCode);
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

  get spoken(): string | null {
    return this.hint;
  }

  get pending(): number {
    return this.segments.size;
  }

  get offlinePendingCount(): number {
    return this.offlineQueue.length;
  }

  get target(): string {
    return this.settings.targetCode;
  }

  localOnly: boolean = false;
  private missing: number = 0;
  private firstMissing: number = Infinity;
  private lastMissing: number = 0;

  get gapSummary(): string {
    if (this.missing === 0) return '';
    return String(this.missing) + ' · ' + Languages.clock(this.firstMissing) + ' – ' + Languages.clock(this.lastMissing);
  }

  private markMissing(seg: Segment): void {
    this.missing++;
    this.firstMissing = Math.min(this.firstMissing, seg.start);
    this.lastMissing = Math.max(this.lastMissing, seg.start + seg.seconds);
  }

  get canSay(): boolean {
    return !this.localOnly && this.listening && this.sourceKind === 'mic';
  }

  get theirLanguage(): string {
    const me = this.target;
    const heard = this.spoken;
    if (heard !== null && !Languages.same(heard, me)) {
      return heard;
    }
    return me.startsWith('en') ? 'zh-CN' : 'en';
  }

  private get voicesOn(): boolean {
    return this.settings.speakerVoices && this.speakers !== null && this.speakers.available;
  }

  async start(
    from: AudioSource,
    kind: string,
    existingSessionId: string | null = null,
    onTap: ((pcm: Int16Array) => void) | null = null,
    localOnly: boolean = false
  ): Promise<string> {
    if (this.listening && this.sessionId !== null) {
      return this.sessionId;
    }
    const createdNew = existingSessionId === null || this.store.get(existingSessionId) === null;
    const session = existingSessionId !== null
      ? (this.store.get(existingSessionId) ?? this.store.begin())
      : this.store.begin();
    this.localOnly = localOnly;
    this.missing = 0;
    this.firstMissing = Infinity;
    this.lastMissing = 0;
    this.generation++;
    this.flushingOffline = false;
    this.stats = new ListeningStats();
    this.retryAt = 0;
    this.retryDelayMs = 30000;
    this.delivery = Promise.resolve();
    this.sessionId = session.id;
    this.sourceKind = kind;
    this.done.clear();
    this.segments.clear();
    this.voiceTasks.clear();
    this.inFlightPromises.clear();
    this.offlineQueue = [];
    this.nextToDeliver = 1;
    this.lineCount = session.lines.length;
    this.lastLine = null;
    this.lastEnd = 0.0;
    this.hint = null;
    this.candidate = null;
    this.candidateVotes = 0;
    this.problem = null;
    this.problemKind = null;
    this.serverErrors = 0;
    this.holding = false;
    this.saying = false;
    this.muted = false;
    this.sayProblem = null;
    this.saidCount = 0;
    this.heardSeconds = 0.0;
    this.level = 0.0;
    this.peak = 0.0;
    this.mineChunks = [];
    if (onTap !== null) {
      this.tap = onTap;
    }

    if (this.speakers !== null) this.speakers.reset();
    if (this.fixes !== null) this.fixes.meetingStarted();

    this.segmenter = localOnly ? null : new Segmenter(kind === 'mic' ? new VoiceGate() : null);
    if (this.segmenter !== null) {
      this.segmenter.onSegment = (s: Segment): void => this.sendSegment(s);
    }
    this.source = from;
    from.onSamples = (pcm: Int16Array): void => {
      this.onAudioChunk(pcm);
    };
    this.listening = true;
    try {
      await from.start();
    } catch (err) {
      this.listening = false;
      from.onSamples = null;
      this.source = null;
      this.segmenter = null;
      this.tap = null;
      this.sessionId = null;
      this.sourceKind = null;
      if (createdNew) {
        this.store.end(session.id);
      }
      this.changed();
      throw (err instanceof Error ? err : new Error('audio_start_failed'));
    }
    if (!localOnly) this.notes.begin(session.id);
    Log.d(`listen: started ${session.id} source=${kind} target=${this.target}`);
    this.changed();
    return session.id;
  }

  private onAudioChunk(pcm: Int16Array): void {
    if (!this.listening) return;
    if (this.tap !== null) {
      this.tap(pcm);
    }
    if (this.holding) {
      this.mineChunks.push(new Int16Array(pcm));
    }
    const muted = this.holding || this.muted;
    if (this.segmenter !== null) {
      if (muted && this.silence.length !== pcm.length) this.silence = new Int16Array(pcm.length);
      this.segmenter.feed(muted ? this.silence : pcm);
    }
    if (this.meterVisible) {
      this.level = muted || this.segmenter === null ? Wav.rms(pcm) : this.segmenter.level;
      this.peak = Math.max(this.peak * 0.995, this.level);
    }
    this.heardSeconds += pcm.length / SAMPLE_RATE;
  }

  async stop(endedAtMs: number | null = null, savedAudio: Promise<boolean> | null = null): Promise<void> {
    if (!this.listening) return;
    const id = this.sessionId;
    this.listening = false;
    if (this.source !== null) {
      this.source.onSamples = null;
      await this.source.stop();
      this.source = null;
    }
    if (this.segmenter !== null) {
      this.segmenter.flush();
      this.stats.rejected = this.segmenter.rejected;
      this.segmenter = null;
    }
    /* Wait briefly for in-flight segments (up to 10s) */
    if (this.inFlightPromises.size > 0) {
      const all: Promise<void>[] = [];
      this.inFlightPromises.forEach((p: Promise<void>) => all.push(p));
      await Promise.race([
        Promise.all(all),
        new Promise<void>((resolve: () => void) => setTimeout(resolve, 10000))
      ]);
    }
    if (id !== null) {
      if (savedAudio !== null && await savedAudio) {
        this.store.update(id, (session: Session) => {
          session.hasAudio = true;
        });
      }
      this.generation++;
      this.segments.forEach((seg: Segment, index: number) => {
        if (!this.done.has(index) || this.done.get(index) !== null) this.markMissing(seg);
      });
      this.offlineQueue.forEach((item: QueuedOfflineSegment) => this.markMissing(item.segment));
      this.offlineQueue = [];
      this.segments.clear();
      this.voiceTasks.clear();
      if (this.missing > 0) this.store.saveGaps(id, this.gapSummary);
      this.store.end(id, endedAtMs);
      const s = this.stats;
      Log.d(`listen: stats rejected=${s.rejected} deferred=${s.deferred} requests=${s.requests} replays=${s.replays} empty=${s.empty} failures=${s.failures} missing=${this.missing} asrMs=${s.asrMs} voiceprints=${s.voiceprints} voiceMs=${s.voiceMs}`);
      Log.d(`listen: stopped ${id}, ${this.lineCount} lines`);
    }
    this.changed();
    if (!this.localOnly) this.notes.finish().catch(() => {});
  }

  hold(): void {
    if (!this.canSay || this.holding) return;
    this.holding = true;
    this.sayProblem = null;
    this.mineChunks = [];
    this.holdStart = this.heardSeconds;
    this.changed();
  }

  release(): void {
    if (!this.holding) return;
    this.holding = false;
    this.changed();
    this.finishSaying();
  }

  sayFailed(why: string): void {
    this.sayProblem = why;
    this.changed();
  }

  injectPcm(pcm: Int16Array): void {
    let i = 0;
    while (i < pcm.length) {
      const end = Math.min(pcm.length, i + 1600);
      this.onAudioChunk(pcm.slice(i, end));
      i = end;
    }
  }

  async debugHeard(text: string, lang: string | null = null): Promise<void> {
    const id = this.sessionId;
    if (!this.listening || id === null) return;
    const s = this.store.get(id);
    const at = s !== null ? (Date.now() - s.startedAtMs) / 1000.0 : 0.0;
    const seg = new Segment(0, Math.round(at * 10) / 10.0, new Int16Array(0));
    await this.recordLine(seg, new Heard(lang ?? this.spoken ?? 'zh-CN', text, null), null);
    this.changed();
  }

  retryDue(now: number): boolean {
    return this.networkOnline && !this.flushingOffline && this.offlineQueue.length > 0 && now >= this.retryAt;
  }

  private enqueueOffline(seg: Segment, id: string): void {
    if (this.offlineQueue.length === 0) this.retryAt = Date.now() + 30000;
    if (this.offlineQueue.length >= ListenEngine.MAX_OFFLINE_QUEUE) {
      this.markMissing(this.offlineQueue[0].segment);
      this.offlineQueue.shift();
    }
    this.offlineQueue.push(new QueuedOfflineSegment(seg, id, this.voiceTasks.get(seg.index) ?? null));
    if (this.offlineQueue.length === ListenEngine.MAX_OFFLINE_QUEUE / 2) {
      this.retryAt = Math.min(this.retryAt, Date.now() + 30000);
    }
  }

  private async recognize(clip: Clip, target: string, hint: string | null, seconds: number, replay: boolean): Promise<Heard | null> {
    const stats = this.stats;
    const started = Date.now();
    stats.requests++;
    if (replay) stats.replays++;
    try {
      const heard = await this.translator.hear(clip, target, hint, seconds);
      if (heard === null) stats.empty++;
      return heard;
    } catch (err) {
      stats.failures++;
      throw err as Error;
    } finally {
      stats.asrMs += Math.max(0, Date.now() - started);
    }
  }

  async onNetworkRecovered(): Promise<void> {
    if (this.flushingOffline || this.offlineQueue.length === 0) return;
    this.flushingOffline = true;
    const generation = this.generation;
    Log.d(`listen: network recovered, replaying ${this.offlineQueue.length} offline segments`);
    try {
      while (this.networkOnline && this.offlineQueue.length > 0) {
        const item = this.offlineQueue[0];
        const hint = this.hint;
        const target = this.settings.targetFor(hint);
        try {
          const clip = await this.encodeClip(item.segment.samples);
          if (generation !== this.generation) return;
          if (this.offlineQueue[0] !== item) continue;
          const heard = await this.recognize(clip, target, hint, item.segment.seconds, true);
          if (generation !== this.generation) return;
          if (this.offlineQueue[0] !== item) continue;
          this.retryDelayMs = 30000;
          this.retryAt = 0;
          this.problem = null;
          this.problemKind = null;
          if (heard !== null) {
            const voice = await this.resolveVoice(item.voice, item.segment, heard, generation);
            if (generation !== this.generation) return;
            if (this.offlineQueue[0] !== item) continue;
            await this.recordLine(item.segment, heard, voice, item.sessionId);
          }
          if (generation !== this.generation) return;
          if (this.offlineQueue[0] === item) this.offlineQueue.shift();
          this.changed();
        } catch (err) {
          if (generation !== this.generation) return;
          if (this.offlineQueue[0] !== item) continue;
          item.attempts++;
          const busy = this.offlineQueue.length >= ListenEngine.MAX_OFFLINE_QUEUE / 2;
          this.retryAt = Date.now() + (busy ? 30000 : this.retryDelayMs);
          this.retryDelayMs = Math.min(120000, this.retryDelayMs * 2);
          if (err instanceof LingException && (err.kind === LingErrorKind.Network || err.kind === LingErrorKind.Timeout)) {
            break;
          }
          if (item.attempts >= 3) {
            this.markMissing(item.segment);
            this.offlineQueue.shift();
            this.changed();
          } else {
            break;
          }
        }
      }
    } finally {
      if (generation === this.generation) this.flushingOffline = false;
      this.changed();
    }
  }

  private finishSaying(): void {
    let total = 0;
    for (let i = 0; i < this.mineChunks.length; i++) total += this.mineChunks[i].length;
    const pcm = new Int16Array(total);
    let offset = 0;
    for (let i = 0; i < this.mineChunks.length; i++) {
      pcm.set(this.mineChunks[i], offset);
      offset += this.mineChunks[i].length;
    }
    this.mineChunks = [];

    if (pcm.length < SAMPLE_RATE / 2 || !PressSpeech.spoken(pcm)) {
      this.sayProblem = pcm.length < SAMPLE_RATE / 2
        ? Strings.L('按住说完再松开')
        : Strings.L('没听到声音，靠近手机再说');
      this.changed();
      return;
    }
    this.saying = true;
    this.changed();
    const t = Math.round(this.holdStart * 1000) / 1000.0;
    this.sayAsync(pcm, t).catch(() => {});
  }

  private async sayAsync(pcm: Int16Array, t: number): Promise<void> {
    const id = this.sessionId;
    if (id === null) {
      this.saying = false;
      this.changed();
      return;
    }
    const their = this.theirLanguage;
    const me = this.target;
    try {
      const heard = await this.translator.hear(await this.encodeClip(pcm), their, me, pcm.length / SAMPLE_RATE);
      if (heard === null) {
        this.sayProblem = Strings.L('没听清，再说一次');
        return;
      }
      if (PressSpeech.filler(heard.original)) {
        Log.d('listen: only filler heard, not spoken');
        return;
      }
      let dst = heard.translation;
      if (dst === null && !Languages.same(heard.lang, their)) {
        dst = await this.translator.translate(heard.original, heard.lang, their, TranslateKind.Speak);
      }
      const sameLang = Languages.same(heard.lang, their);
      const probe = new TranscriptLine('', t, 'me', heard.original, dst, heard.lang, their);
      const text = ListenEngine.speakable(probe);
      if (text === null && !sameLang) {
        this.sayProblem = Strings.L('这句没翻译成 · 没有说出去');
        return;
      }
      const n = ++this.saidCount;
      const line = new TranscriptLine(`m${n}`, t, 'me', heard.original, dst, heard.lang, their);
      this.lastLine = null;
      this.store.append(id, line.copy());
      if (this.onWords !== null) this.onWords();
      if (text !== null) {
        if (this.onSaid !== null) this.onSaid(text, their);
      } else {
        this.sayProblem = Strings.L('这句已经是对方的语言');
      }
    } catch (err) {
      const name = this.ling.hearName;
      if (err instanceof LingException) {
        if (err.kind === LingErrorKind.Http && (err.status === 400 || err.status === 404) && name !== 'Ling') {
          this.sayProblem = Strings.L('这个模型听不了声音，换一个支持音频输入的');
        } else if (err.kind === LingErrorKind.NoKey || err.kind === LingErrorKind.InvalidKey) {
          this.sayProblem = name === 'Ling' ? Strings.L('Ling key 无效') : Strings.LF('%@ 的 key 无效', Strings.L(name));
        } else if (err.kind === LingErrorKind.Network || err.kind === LingErrorKind.Timeout) {
          this.sayProblem = Strings.LF('这句没说出去 · 连不上 %@', Strings.L(name));
        } else {
          this.sayProblem = Strings.L('没听清，再说一次');
        }
      } else {
        this.sayProblem = Strings.L('没听清，再说一次');
      }
    } finally {
      this.saying = false;
      this.changed();
    }
  }

  private async encodeClip(pcm: Int16Array): Promise<Clip> {
    if (this.ling.config.isLing && this.encoder !== null) {
      try {
        const encoded = await this.encoder(pcm);
        if (encoded !== null && encoded.bytes.length > 0) return encoded;
      } catch (_e) {
        Log.d('listen: custom encoder failed, falling back to WAV');
      }
    }
    return Clip.wav(pcm);
  }

  private async embedVoice(seg: Segment): Promise<Float32Array | null> {
    if (!this.voicesOn || this.speakers === null || this.voicesWaiting >= 2) return null;
    this.voicesWaiting++;
    const stats = this.stats;
    const started = Date.now();
    stats.voiceprints++;
    try {
      return await this.speakers.embed(seg.samples);
    } catch (_e) {
      return null;
    } finally {
      this.voicesWaiting--;
      stats.voiceMs += Math.max(0, Date.now() - started);
    }
  }

  private sendSegment(seg: Segment): void {
    const activeSessionId = this.sessionId;
    if (activeSessionId === null) return;
    const generation = this.generation;
    if (this.voicesOn) {
      if (this.deferVoiceprints || !this.networkOnline) {
        this.voiceTasks.set(seg.index, () => this.embedVoice(seg));
      } else {
        const pending = this.embedVoice(seg);
        this.voiceTasks.set(seg.index, () => pending);
      }
    }

    const langHint = this.hint;
    this.segments.set(seg.index, seg);
    this.changed();

    const p: Promise<void> = (async (): Promise<void> => {
      let heard: Heard | null = null;
      try {
        if (!this.networkOnline) {
          this.stats.deferred++;
          this.enqueueOffline(seg, activeSessionId);
          this.changed();
        } else {
          const clip = await this.encodeClip(seg.samples);
          if (generation !== this.generation) return;
          const asked = this.settings.targetFor(langHint);
          const rawHeard = await this.recognize(clip, asked, langHint, seg.seconds, false);
          if (generation !== this.generation) return;
          if (rawHeard !== null) {
            heard = this.settings.targetFor(rawHeard.lang) === asked ? rawHeard : rawHeard.withoutTranslation();
          }
          this.serverErrors = 0;
          this.problem = null;
          this.problemKind = null;
        }
      } catch (err) {
        if (generation !== this.generation) return;
        if (err instanceof LingException) {
          const isServer = ListenEngine.serverError(err);
          this.serverErrors = isServer ? this.serverErrors + 1 : 0;
          if (!isServer || this.serverErrors >= ListenEngine.SERVER_ERRORS_SHOWN) {
            const info = ListenEngine.classifyProblem(err, this.ling.hearName);
            this.problemKind = info.kind;
            this.problem = info.text;
          }
          if (err.kind === LingErrorKind.Network || err.kind === LingErrorKind.Timeout) {
            this.enqueueOffline(seg, activeSessionId);
          } else {
            this.markMissing(seg);
          }
          this.changed();
          Log.d(`listen: segment ${seg.index} failed ${err.message}`);
        } else {
          this.markMissing(seg);
          this.changed();
        }
      }
      this.done.set(seg.index, heard);
      const delivery = this.delivery.then(() => this.deliverReady(generation));
      this.delivery = delivery.catch(() => {});
      await delivery;
    })().finally(() => {
      this.inFlightPromises.delete(p);
    });
    this.inFlightPromises.add(p);
  }

  private async deliverReady(generation: number): Promise<void> {
    let deliveredAny = false;
    while (generation === this.generation && this.done.has(this.nextToDeliver)) {
      const idx = this.nextToDeliver;
      const heard = this.done.get(idx) ?? null;
      const seg = this.segments.get(idx);
      this.done.delete(idx);
      this.nextToDeliver++;
      const vp = this.voiceTasks.get(idx) ?? null;
      this.voiceTasks.delete(idx);
      if (seg !== undefined && heard !== null) {
        const voice = await this.resolveVoice(vp, seg, heard, generation);
        if (generation !== this.generation) return;
        await this.recordLine(seg, heard, voice);
        deliveredAny = true;
      }
      if (generation === this.generation) this.segments.delete(idx);
    }
    if (deliveredAny) {
      this.changed();
    }
  }

  private async resolveVoice(vp: VoiceTask | null, seg: Segment, heard: Heard, generation: number): Promise<number | null> {
    if (vp === null || !this.voicesOn || this.speakers === null) return null;
    let letterCount = 0;
    for (let i = 0; i < heard.original.length; i++) {
      const cp = heard.original.codePointAt(i);
      if (cp !== undefined && Languages.isLetter(cp)) letterCount++;
      if (cp !== undefined && cp > 0xffff) i++;
    }
    if (letterCount < 2) return null;
    const vec = await vp();
    if (vec === null || generation !== this.generation || !this.voicesOn) return null;
    return this.speakers.label(vec, seg.seconds);
  }

  private async recordLine(seg: Segment, heard: Heard, voice: number | null, overrideSessionId: string | null = null): Promise<void> {
    const id = overrideSessionId ?? this.sessionId;
    if (id === null) return;
    const target = this.settings.targetFor(heard.lang);

    if (this.hint === null) {
      this.hint = heard.lang;
    } else if (heard.lang !== this.hint) {
      if (this.candidate === heard.lang) this.candidateVotes++;
      else { this.candidate = heard.lang; this.candidateVotes = 1; }
      if (this.candidateVotes >= 2) {
        this.hint = this.candidate;
        this.candidate = null;
        this.candidateVotes = 0;
      }
    } else {
      this.candidate = null;
      this.candidateVotes = 0;
    }

    let line: TranscriptLine;
    let joined = false;
    const prev = this.lastLine;
    if (
      prev !== null &&
      overrideSessionId === null &&
      ListenEngine.continues(prev, seg.start - this.lastEnd, heard) &&
      (voice === null || prev.voice === null || voice === prev.voice)
    ) {
      prev.src = ListenEngine.join(prev.src, heard.original, heard.lang);
      prev.dst = (prev.dst === null || heard.translation === null) ? null : ListenEngine.join(prev.dst, heard.translation, target);
      line = prev;
      joined = true;
    } else {
      line = new TranscriptLine(
        `h${++this.lineCount}-${seg.index}`,
        seg.start,
        'them',
        heard.original,
        heard.translation,
        heard.lang,
        target,
        voice
      );
      if (overrideSessionId === null) {
        this.lastLine = line;
      }
    }
    if (overrideSessionId === null) {
      this.lastEnd = seg.start + seg.seconds;
    }

    const copy = line.copy();
    if (!joined && heard.translation !== null) {
      this.translator.sentencesUntranslated = false;
    }
    if (joined) this.store.replace(id, copy);
    else this.store.append(id, copy);

    if (this.fixes !== null) this.fixes.applyKnown(copy.id, id);
    if (voice !== null && this.onVoice !== null) this.onVoice(id);
    if (this.onWords !== null) this.onWords();

    if (!joined && line.dst !== null && line.srcLang !== target && this.fixes !== null) {
      const src = line.src;
      const fixTask = this.translator.fixLine(src, line.srcLang, target).then((dst: string | null) => {
        if (dst === null || line.src !== src) return;
        line.dst = dst;
        this.store.replace(id, line.copy());
        this.changed();
      }).catch(() => {});
      this.inFlightPromises.add(fixTask);
      fixTask.finally(() => this.inFlightPromises.delete(fixTask));
    }

    if ((joined || line.dst === null) && line.srcLang !== target) {
      const src = line.src;
      this.translator.translate(src, line.srcLang, target, TranslateKind.Sentence).then((dst: string | null) => {
        if (dst === null || line.src !== src) {
          this.changed();
          return;
        }
        line.dst = dst;
        this.store.replace(id, line.copy());
        this.changed();
      }).catch(() => {});
    }
  }

  static serverError(e: LingException): boolean {
    return e.kind === LingErrorKind.Http && e.status >= 500;
  }

  static classifyProblem(e: LingException, service: string): ProblemInfo {
    const isLing = service === 'Ling';
    if (e.kind === LingErrorKind.Http && (e.status === 400 || e.status === 404) && !isLing) {
      return new ProblemInfo('key', Strings.L('这个模型听不了声音，换一个支持音频输入的'));
    }
    if (ListenEngine.serverError(e)) {
      return new ProblemInfo('busy', Strings.LF('%@ 暂时出错（HTTP %lld），稍后再试。', Strings.L(service), e.status));
    }
    const name = Strings.L(service);
    if (e.kind === LingErrorKind.NoKey) {
      return new ProblemInfo('key', isLing ? Strings.L('需要 Ling key 才能听') : Strings.LF('需要 %@ 的 key 才能听', name));
    }
    if (e.kind === LingErrorKind.InvalidKey) {
      return new ProblemInfo('key', isLing ? Strings.L('Ling key 无效') : Strings.LF('%@ 的 key 无效', name));
    }
    if (e.kind === LingErrorKind.RateLimited) {
      return new ProblemInfo('busy', isLing ? Strings.L('Ling 太忙，稍后再试') : Strings.LF('%@ 太忙，稍后再试', name));
    }
    if (e.kind === LingErrorKind.Network || e.kind === LingErrorKind.Timeout) {
      return new ProblemInfo('network', Strings.LF('字幕和纪要等 %@ 恢复 · 连上后自动继续', name));
    }
    return new ProblemInfo(null, null);
  }

  static speakable(line: TranscriptLine): string | null {
    const dst = line.dst?.trim() ?? null;
    if (dst === null || line.speaker !== 'me' || dst.length === 0 || Languages.same(line.srcLang, line.dstLang) || dst === line.src.trim()) {
      return null;
    }
    return dst;
  }

  static continues(last: TranscriptLine, gap: number, next: Heard): boolean {
    if (gap > 0.8 || last.srcLang !== next.lang) return false;
    const text = last.src.trimEnd();
    if (text.length === 0 || '.!?。！？…'.includes(text.charAt(text.length - 1))) return false;
    const cjk = Languages.isCjkLanguage(next.lang);
    const size = cjk
      ? text.length + next.original.length
      : `${text} ${next.original}`.split(' ').filter((w: string) => w.length > 0).length;
    return size <= (cjk ? 80 : 45);
  }

  static join(a: string, b: string, lang: string): string {
    const cjk = lang.startsWith('zh') || lang.startsWith('ja');
    return cjk ? a.trimEnd() + b.trimStart() : a.trimEnd() + ' ' + b.trimStart();
  }
}
