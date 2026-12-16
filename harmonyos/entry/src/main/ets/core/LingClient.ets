/*
 * Central AI HTTP client with priority StartGate (Speak > Translate > Notes),
 * Retry-After / exponential backoff, thinking-disabled shaping, JSON 400 fallback,
 * hijack response filtering, 4-step health diagnostics, and TTS speech streaming.
 */

import {
  AICheck,
  CheckFailure,
  CheckReason,
  LingErrorKind,
  LingException,
  NotesCheck,
  ProxyHint,
  StepID,
  StepState,
  StepStateKind,
  TranslateSpeed
} from './AICheck';
import { Wav } from './Audio';
import { JsonCodec, JsonValue, jObjGetArr, jObjGetObj, jObjGetStr } from './JsonCodec';
import { AIConfig, Provider, Providers } from './Providers';
import { AppSettings } from './Settings';
import { Strings } from './Strings';
import { Base64Codec, Log, Utf8Codec } from './Support';

export enum Priority {
  Speak = 0,
  Translate = 1,
  Notes = 2
}

export enum KeyState {
  None = 'none',
  Unchecked = 'unchecked',
  Checking = 'checking',
  Ok = 'ok',
  Invalid = 'invalid',
  Unreachable = 'unreachable'
}

export function keepsSavedKey(typed: string, saved: string | null, state: KeyState): boolean {
  return saved !== null && state !== KeyState.Invalid && (typed.length === 0 || typed === saved);
}

export interface SecretKeyStore {
  read(service: string): string | null;
  save(service: string, key: string): boolean;
  remove(service: string): void;
  reload(): void;
}

export class MemoryKeyStore implements SecretKeyStore {
  private map: Map<string, string> = new Map<string, string>();

  read(service: string): string | null {
    const v = this.map.get(service);
    return v !== undefined && v.trim().length > 0 ? v.trim() : null;
  }

  save(service: string, key: string): boolean {
    const k = key.trim();
    if (k.length === 0) {
      return false;
    }
    this.map.set(service, k);
    return true;
  }

  remove(service: string): void {
    this.map.delete(service);
  }

  reload(): void {}
}

export class HttpResponse {
  readonly status: number;
  readonly body: string;
  readonly bodyBytes: Uint8Array | null;
  readonly contentType: string;
  readonly retryAfter: string | null;

  constructor(
    status: number,
    body: string,
    retryAfter: string | null = null,
    contentType: string = 'application/json',
    bodyBytes: Uint8Array | null = null
  ) {
    this.status = status;
    this.body = body;
    this.retryAfter = retryAfter;
    this.contentType = contentType;
    this.bodyBytes = bodyBytes;
  }
}

export interface HttpTransport {
  send(
    url: string,
    method: string,
    body: string | null,
    headers: Map<string, string>,
    timeoutMs: number,
    expectBinary?: boolean
  ): Promise<HttpResponse>;
}

export class ChatOptions {
  json: boolean = false;
  maxTokens: number = 1024;
  timeout: number = 30.0;
  model: string | null = null;
  audio: Uint8Array | null = null;
  audioType: string = 'audio/wav';
  patient: boolean = false;
  jsonFallback: boolean = true;
  onReply: ((root: Map<string, JsonValue>) => void) | null = null;
}

export class VoiceReferencePair {
  readonly audioBase64: string;
  readonly text: string;

  constructor(audioBase64: string, text: string) {
    this.audioBase64 = audioBase64;
    this.text = text;
  }
}

class GateTicket {
  readonly priority: Priority;
  readonly seq: number;
  readonly resolve: () => void;

  constructor(priority: Priority, seq: number, resolve: () => void) {
    this.priority = priority;
    this.seq = seq;
    this.resolve = resolve;
  }
}

class StartGate {
  waiting: GateTicket[] = [];
  lastStart: number = -1e12;
  pausedUntil: number = 0;
  timerActive: boolean = false;
}

export class LingClient {
  static readonly NOTES_KEY = 'custom-notes';
  static readonly DEFAULT_MODEL = Providers.LING.textModels[0].id;
  static readonly AUDIO_MODEL = Providers.LING.hearModels[0].id;
  static readonly MAX_PAUSE = 30.0;
  static readonly TTS_RATE = 24000;
  static readonly MODEL_REASONS: Set<CheckReason> = new Set<CheckReason>([
    CheckReason.Busy,
    CheckReason.Deaf,
    CheckReason.NoModel,
    CheckReason.NoJSON
  ]);
  private static readonly HIJACK_PREFIXES: string[] = [
    '根据现有检索证据',
    '暂未找到足够可靠的信息',
    '根据检索',
    '作为一个人工智能语言模型'
  ];

  static spacingOverride: number | null = null;

  private readonly keys: SecretKeyStore;
  private readonly transport: HttpTransport;
  readonly configProvider: () => AIConfig;
  private readonly gates: Map<string, StartGate> = new Map<string, StartGate>();
  private seq: number = 0;
  private checkingCount: number = 0;
  private noTemplateKwargs: Set<string> = new Set<string>();
  private hearListed: Set<string> | null = null;
  private listeners: (() => void)[] = [];

  keyState: KeyState = KeyState.None;
  rateLimitedAt: number | null = null;
  aiCheck: AICheck = new AICheck();
  lastVoiceOk: boolean | null = null;
  textCatalog: string[] = [];
  hearCatalog: string[] = [];
  notesCatalog: string[] = [];
  proxyHint: (() => ProxyHint) | null = null;

  constructor(
    keys: SecretKeyStore,
    transport: HttpTransport,
    configProvider: () => AIConfig = (): AIConfig => Providers.configFrom(new AppSettings())
  ) {
    this.keys = keys;
    this.transport = transport;
    this.configProvider = configProvider;
    this.keyState = this.currentKey() === null ? KeyState.None : KeyState.Unchecked;
  }

  static masked(key: string): string {
    if (key.length <= 8) {
      return 'sk-…';
    }
    return key.substring(0, 3) + '••••••••••••' + key.substring(key.length - 4);
  }

  static answersJSON(text: string | null): boolean {
    if (text === null) {
      return false;
    }
    const a = text.indexOf('{');
    const z = text.lastIndexOf('}');
    return a >= 0 && z > a && JsonCodec.parseObject(text.substring(a, z + 1)) !== null;
  }

  static retryWaits(priority: Priority, audio: boolean = false, patient: boolean = false): number[] {
    if (priority === Priority.Notes) {
      return patient ? [1.0, 2.0, 4.0, 8.0, 16.0, 30.0] : [1.0, 2.0, 4.0];
    }
    if (audio) {
      return priority === Priority.Translate ? [1.0, 2.0, 4.0, 8.0] : [1.0];
    }
    return [];
  }

  static retryAfterSeconds(value: string | null, nowMs: number = Date.now()): number | null {
    if (!value) {
      return null;
    }
    const v = value.trim();
    if (v.length === 0) {
      return null;
    }
    const num = Number(v);
    if (!Number.isNaN(num)) {
      return Math.max(0.0, num);
    }
    const parsed = Date.parse(v);
    if (!Number.isNaN(parsed)) {
      return Math.max(0.0, (parsed - nowMs) / 1000.0);
    }
    return null;
  }

  static silenceWav(seconds: number = 0.5): Uint8Array {
    return Wav.bytes(new Int16Array(Math.trunc(16000 * seconds)));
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

  get config(): AIConfig {
    return this.configProvider();
  }

  get provider(): Provider {
    return this.config.provider;
  }

  currentKey(): string | null {
    const c = this.config;
    const k = this.keys.read(c.provider.id);
    if (k === null && c.provider.id === 'custom' && c.base !== null && Providers.isNearby(c.base)) {
      return '';
    }
    return k;
  }

  get hasKey(): boolean {
    return this.currentKey() !== null;
  }

  notesKey(): string | null {
    if (this.config.notesOwnService) {
      const own = this.keys.read(LingClient.NOTES_KEY);
      if (own !== null) {
        return own;
      }
    }
    return this.currentKey();
  }

  get notesHasOwnKey(): boolean {
    return this.config.notesOwnService && this.keys.read(LingClient.NOTES_KEY) !== null;
  }

  saveKey(service: string, raw: string): boolean {
    const ok = this.keys.save(service, raw);
    if (ok) {
      this.keyChanged();
    }
    return ok;
  }

  removeKey(service: string): void {
    this.keys.remove(service);
    this.keyChanged();
  }

  readStoredKey(service: string): string | null {
    return this.keys.read(service);
  }

  get usable(): boolean {
    return this.hasKey && this.keyState !== KeyState.Invalid;
  }

  get speaks(): boolean {
    return this.usable && this.config.hasVoices;
  }

  get clones(): boolean {
    return this.speaks && this.config.provider.clones;
  }

  get hears(): boolean | null {
    const st = this.aiCheck.stepState(StepID.Hear);
    if (st.kind === StepStateKind.Ok || st.kind === StepStateKind.Busy) {
      return true;
    }
    if (st.kind === StepStateKind.Fail && st.reason === CheckReason.Deaf) {
      return false;
    }
    return this.config.isLing ? true : null;
  }

  get canHear(): boolean {
    const c = this.config;
    return this.usable && this.hears !== false && c.hearModel.length > 0 && c.hearBase !== null;
  }

  get serviceName(): string {
    return this.provider.id === 'custom' ? Strings.L('这个服务') : this.provider.name;
  }

  get serviceHost(): string {
    const b = this.config.base ?? this.provider.base;
    return b !== null ? Providers.extractHost(b) : '';
  }

  get serviceLabel(): string {
    return this.provider.id === 'custom' && this.serviceHost.length > 0 ? this.serviceHost : this.serviceName;
  }

  get hearHost(): string {
    const c = this.config;
    return c.hearsElsewhere && c.hearBase !== null ? Providers.extractHost(c.hearBase) : this.serviceHost;
  }

  get hearName(): string {
    if (this.provider.id === 'custom') {
      return this.hearHost.length > 0 ? this.hearHost : this.provider.name;
    }
    return this.provider.name;
  }

  checkMessage(): string | null {
    const c = this.config;
    const f = this.aiCheck.failure;
    const host = f !== null && f.step === StepID.Hear ? this.hearHost : this.serviceHost;
    return this.aiCheck.message(this.serviceLabel, host, c.textModel, c.hearModel);
  }

  get blocking(): string | null {
    if (!this.hasKey) {
      return null;
    }
    const c = this.config;
    const b = this.aiCheck.blocking(this.serviceLabel, c.textModel, c.hearModel);
    if (b === null) {
      return null;
    }
    return b.what.replace(/[。.]$/, '') + ' · ' + b.stops;
  }

  keyChanged(): void {
    this.keys.reload();
    this.noTemplateKwargs.clear();
    this.notesCatalog = [];
    this.keyState = this.currentKey() === null ? KeyState.None : KeyState.Unchecked;
    this.aiCheck = new AICheck();
    this.lastVoiceOk = null;
    this.textCatalog = [];
    this.hearCatalog = [];
    this.changed();
  }

  async networkChanged(): Promise<void> {
    const f = this.aiCheck.failure;
    if (!this.hasKey || f === null || f.reason !== CheckReason.Unreachable || this.aiCheck.running) {
      return;
    }
    Log.d('ai: network changed while unreachable, checking again');
    await this.check();
  }

  async check(): Promise<KeyState> {
    this.checkingCount++;
    try {
      return await this.runCheck();
    } finally {
      this.checkingCount--;
    }
  }

  private async runCheck(): Promise<KeyState> {
    const c = this.config;
    const k = this.currentKey();
    if (k === null) {
      this.keyState = KeyState.None;
      this.aiCheck = new AICheck();
      this.changed();
      return this.keyState;
    }
    this.keyState = KeyState.Checking;
    let r = new AICheck().withStep(StepID.Reach, StepState.running());
    this.aiCheck = r;
    this.changed();

    if (c.provider.id === 'custom' && c.base === null) {
      return this.finishCheck(r.fail(StepID.Reach, CheckReason.BadAddress, null, false), c);
    }
    const own = AICheck.owner(k);
    if (own !== null && own.isMgmt) {
      return this.finishCheck(r.fail(StepID.Key, CheckReason.MgmtKey, null, false), c);
    }

    let step = StepID.Text;
    try {
      let started = Date.now();
      if (c.isLing) {
        const opts = new ChatOptions();
        opts.maxTokens = 5;
        opts.timeout = 10.0;
        opts.model = 'Ling-3.0-tiny';
        await this.chat('Reply with OK.', 'Reply.', Priority.Speak, opts);
        r = r.pass(StepID.Text, (Date.now() - started) / 1000.0).pass(StepID.Hear, null);
      } else {
        if (c.textModel.length === 0) {
          throw new LingException(LingErrorKind.Http, 404);
        }
        if (c.provider.id === 'custom') {
          let thinks = false;
          let answered = false;
          const opts = new ChatOptions();
          opts.maxTokens = 120;
          opts.timeout = 30.0;
          opts.onReply = (root: Map<string, JsonValue>): void => {
            answered = true;
            thinks = AIConfig.thought(root);
          };
          try {
            await this.chat(
              'Translate the text into Simplified Chinese. Reply with the translation only.\n\nWe will ship the new version on Friday after the design review.',
              'Translate.',
              Priority.Speak,
              opts
            );
          } catch (err) {
            const le = err instanceof LingException ? err : null;
            if (!answered || le === null || (le.kind !== LingErrorKind.Parse && le.kind !== LingErrorKind.Hijacked)) {
              throw (err instanceof Error ? err : new LingException(LingErrorKind.Network));
            }
          }
          const secs = (Date.now() - started) / 1000.0;
          r = r.pass(StepID.Text, secs).withMeta(r.at, r.passive, r.proxy, r.balance, new TranslateSpeed(secs, thinks), r.notes);
        } else {
          const opts = new ChatOptions();
          opts.maxTokens = 5;
          opts.timeout = 20.0;
          await this.chat('Reply with OK.', 'Reply.', Priority.Speak, opts);
          r = r.pass(StepID.Text, (Date.now() - started) / 1000.0);
        }

        if (c.provider.id === 'openrouter') {
          const bal = await this.openRouterBalance(c, k);
          r = r.withMeta(r.at, r.passive, r.proxy, bal, r.translate, r.notes);
        }

        if (c.notesApart) {
          r = r.withMeta(r.at, r.passive, r.proxy, r.balance, r.translate, NotesCheck.makeRunning());
          this.aiCheck = r;
          this.changed();
          const nres = await this.checkNotes(c);
          r = r.withMeta(r.at, r.passive, r.proxy, r.balance, r.translate, nres);
        } else if (c.provider.id === 'custom') {
          const ask = 'Reply with the JSON object {"ok": true}.';
          const jOpts = new ChatOptions();
          jOpts.json = true;
          jOpts.maxTokens = 20;
          jOpts.timeout = 30.0;
          jOpts.jsonFallback = false;
          try {
            await this.chat(ask, 'Reply.', Priority.Speak, jOpts);
          } catch (err) {
            if (!(err instanceof LingException) || err.kind !== LingErrorKind.Http) {
              throw (err instanceof Error ? err : new LingException(LingErrorKind.Network));
            }
            const pOpts = new ChatOptions();
            pOpts.maxTokens = 20;
            pOpts.timeout = 30.0;
            let said: string | null = null;
            try {
              said = await this.chat(ask, 'Reply.', Priority.Speak, pOpts);
            } catch (_e2) {
              said = null;
            }
            if (!LingClient.answersJSON(said)) {
              r = r.fail(StepID.Text, CheckReason.NoJSON, err.status);
            }
          }
        }

        if (r.failure === null) {
          step = StepID.Hear;
          started = Date.now();
          if (c.hearModel.length === 0) {
            throw new LingException(LingErrorKind.Http, 404);
          }
          if (c.hearBase === null) {
            return this.finishCheck(r.fail(StepID.Hear, CheckReason.BadAddress, null, false), c);
          }
          const hOpts = new ChatOptions();
          hOpts.maxTokens = 10;
          hOpts.timeout = 20.0;
          hOpts.model = c.hearModel;
          hOpts.audio = LingClient.silenceWav();
          try {
            await this.chat('Transcribe the audio.', 'Reply with what is said, or NONE.', Priority.Speak, hOpts);
          } catch (err) {
            const le = err instanceof LingException ? err : null;
            if (le === null || (le.kind !== LingErrorKind.Hijacked && le.kind !== LingErrorKind.Parse)) {
              throw (err instanceof Error ? err : new LingException(LingErrorKind.Network));
            }
          }
          r = r.pass(StepID.Hear, (Date.now() - started) / 1000.0);
        }
      }
    } catch (err) {
      if (err instanceof LingException) {
        const f = this.classify(err, step, c);
        if (f !== null) {
          r = f.reason === CheckReason.Busy
            ? r.pass(f.step, null).withStep(f.step, StepState.busy())
            : r.fail(f.step, f.reason, f.code);
        } else if (err.kind === LingErrorKind.Hijacked || err.kind === LingErrorKind.Parse) {
          r = r.pass(step, null);
        }
      } else {
        r = r.fail(StepID.Reach, CheckReason.Unreachable);
      }
    }

    if (r.failure === null && !c.isLing) {
      const catalog = await this.fetchCatalog();
      if (catalog !== null) {
        const hearing = c.hearsElsewhere ? this.hearListed : catalog.hearing;
        const proven = c.provider.id === 'custom' && r.stepState(StepID.Text).kind === StepStateKind.Ok;
        if (!proven && !catalog.listed.has(c.textModel)) {
          r = r.fail(StepID.Text, CheckReason.NoModel);
        } else if (hearing !== null && !hearing.has(c.hearModel)) {
          r = r.fail(StepID.Hear, CheckReason.Deaf);
        }
      }
    }
    return this.finishCheck(r, c);
  }

  private async checkNotes(config: AIConfig): Promise<NotesCheck> {
    if (config.notesBadAddress) {
      return NotesCheck.makeFail(CheckReason.BadAddress);
    }
    const c = config.forNotes;
    const k = this.notesKey();
    const base = c.base;
    if (k === null || base === null) {
      return NotesCheck.makeFail(CheckReason.InvalidKey);
    }
    const url = base + 'chat/completions';
    const sysMsg = new Map<string, JsonValue>();
    sysMsg.set('role', JsonValue.str('system'));
    sysMsg.set('content', JsonValue.str('Reply with the JSON object {"ok": true}.'));
    const usrMsg = new Map<string, JsonValue>();
    usrMsg.set('role', JsonValue.str('user'));
    usrMsg.set('content', JsonValue.str('Reply.'));

    const body = new Map<string, JsonValue>();
    body.set('model', JsonValue.str(c.textModel));
    body.set('messages', JsonValue.arr([JsonValue.obj(sysMsg), JsonValue.obj(usrMsg)]));
    c.shape(body, 20, !this.noTemplateKwargs.has(Providers.extractHost(base)));
    const rf = new Map<string, JsonValue>();
    rf.set('type', JsonValue.str('json_object'));
    body.set('response_format', JsonValue.obj(rf));

    const started = Date.now();
    try {
      await this.postChat(url, body, k, 60.0, true);
      return NotesCheck.makeOk((Date.now() - started) / 1000.0);
    } catch (err) {
      if (err instanceof LingException) {
        if (err.kind === LingErrorKind.Http && (err.status === 400 || err.status === 422)) {
          body.delete('response_format');
          let said: string | null = null;
          try {
            const root = await this.postChat(url, body, k, 60.0, true);
            const choices = jObjGetArr(root, 'choices');
            said = choices.length > 0 ? jObjGetStr(jObjGetObj(choices[0].asObject(), 'message'), 'content') : null;
          } catch (_e2) {
            said = null;
          }
          return LingClient.answersJSON(said)
            ? NotesCheck.makeOk((Date.now() - started) / 1000.0)
            : NotesCheck.makeFail(CheckReason.NoJSON, err.status);
        }
        const f = AICheck.classify(err, StepID.Text);
        return NotesCheck.makeFail(f !== null ? f.reason : CheckReason.ServerError, f !== null ? f.code : null);
      }
      return NotesCheck.makeFail(CheckReason.Unreachable);
    }
  }

  private async openRouterBalance(c: AIConfig, k: string): Promise<number | null> {
    if (c.base === null) {
      return null;
    }
    const getObj = async (path: string): Promise<Map<string, JsonValue> | null> => {
      try {
        const res = await this.transport.send(c.base! + path, 'GET', null, this.headers(k), 10000);
        return res.status === 200 ? JsonCodec.parseObject(res.body) : null;
      } catch (_e) {
        return null;
      }
    };
    const keyObj = await getObj('key');
    const creditsObj = await getObj('credits');
    return AICheck.balance(keyObj, creditsObj);
  }

  private finishCheck(result: AICheck, c: AIConfig): KeyState {
    let r = result;
    if (r.failure !== null && r.failure.reason === CheckReason.Unreachable && r.proxy === null && this.proxyHint !== null) {
      r = r.withMeta(r.at, r.passive, this.proxyHint(), r.balance, r.translate, r.notes);
    }
    r = r.withMeta(Date.now(), r.passive, r.proxy, r.balance, r.translate, r.notes);
    this.aiCheck = r;
    this.syncKeyState();
    Log.d(`ai ${c.provider.id}: check -> ${r.summary}`);
    this.changed();
    return this.keyState;
  }

  private syncKeyState(): void {
    if (!this.hasKey) {
      this.keyState = KeyState.None;
      return;
    }
    const f = this.aiCheck.failure;
    if (f !== null && (f.reason === CheckReason.InvalidKey || f.reason === CheckReason.MgmtKey)) {
      this.keyState = KeyState.Invalid;
    } else if (f !== null && !LingClient.MODEL_REASONS.has(f.reason)) {
      this.keyState = KeyState.Unreachable;
    } else if (this.aiCheck.running) {
      this.keyState = KeyState.Checking;
    } else {
      this.keyState = KeyState.Ok;
    }
  }

  private classify(e: LingException, step: StepID, c: AIConfig): CheckFailure | null {
    const f = AICheck.classify(e, step);
    if (f === null) {
      return null;
    }
    if (step === StepID.Hear && c.hearsElsewhere && f.reason === CheckReason.Unreachable) {
      return new CheckFailure(StepID.Hear, CheckReason.Unreachable, null);
    }
    return f;
  }

  private observe(failure: LingException | null, seconds: number = 0.0, audio: boolean = false, notes: boolean = false): void {
    if (!this.hasKey || this.aiCheck.running || this.checkingCount > 0) {
      return;
    }
    if (notes) {
      let nextNotes: NotesCheck;
      if (failure !== null) {
        const f = AICheck.classify(failure, StepID.Text);
        if (f === null || f.reason === CheckReason.ServerError) {
          return;
        }
        nextNotes = NotesCheck.makeFail(f.reason, f.code);
      } else {
        nextNotes = NotesCheck.makeOk(seconds);
      }
      if (this.aiCheck.notes !== null && this.aiCheck.notes.ok && nextNotes.ok) {
        return;
      }
      this.aiCheck = this.aiCheck.withMeta(this.aiCheck.at, this.aiCheck.passive, this.aiCheck.proxy, this.aiCheck.balance, this.aiCheck.translate, nextNotes);
      this.changed();
      return;
    }
    const step = audio ? StepID.Hear : StepID.Text;
    let r = this.aiCheck;
    if (failure !== null) {
      const f = this.classify(failure, step, this.config);
      if (f === null || f.reason === CheckReason.ServerError) {
        return;
      }
      r = f.reason === CheckReason.Busy
        ? r.pass(StepID.Key, null).withStep(f.step, StepState.busy())
        : r.fail(f.step, f.reason, f.code);
    } else {
      r = r.pass(step, seconds);
    }
    const nextProxy = r.failure !== null && r.failure.reason === CheckReason.Unreachable ? r.proxy : null;
    r = r.withMeta(Date.now(), true, nextProxy, r.balance, r.translate, r.notes);
    this.aiCheck = r;
    this.syncKeyState();
    this.changed();
  }

  async fetchCatalog(): Promise<CatalogResult | null> {
    const c = this.config;
    const k = this.currentKey();
    if (k === null || c.isLing || c.base === null) {
      return null;
    }
    this.hearListed = null;
    if (c.hearsElsewhere && c.hearBase !== null) {
      const hearBody = await this.fetchModels(c.hearBase, k);
      if (hearBody !== null) {
        this.hearCatalog = Providers.catalog(hearBody, c.provider.hearModels.map((m) => m.id), true);
        this.hearListed = AICheck.listedHearing(hearBody);
      }
    }
    const body = await this.fetchModels(c.base, k);
    if (body === null) {
      return null;
    }
    this.textCatalog = Providers.catalog(body, c.provider.textModels.map((m) => m.id), false);
    if (!c.hearsElsewhere) {
      this.hearCatalog = Providers.catalog(body, c.provider.hearModels.map((m) => m.id), true);
    }
    Log.d(`ai ${c.provider.id}: ${this.textCatalog.length} models, ${this.hearCatalog.length} hear`);
    this.changed();
    const listed = AICheck.listedModels(body);
    return listed !== null ? new CatalogResult(listed, AICheck.listedHearing(body)) : null;
  }

  private async fetchModels(base: string, k: string): Promise<string | null> {
    try {
      const res = await this.transport.send(base + 'models', 'GET', null, this.headers(k), 20000);
      return res.status === 200 ? res.body : null;
    } catch (_e) {
      return null;
    }
  }

  async chat(
    content: string,
    instruction: string,
    priority: Priority,
    options: ChatOptions = new ChatOptions()
  ): Promise<string> {
    const all = this.config;
    const notesSide = priority === Priority.Notes && options.audio === null && all.notesApart;
    if (notesSide && all.notesBadAddress) {
      throw new LingException(LingErrorKind.NoKey);
    }
    const c = notesSide ? all.forNotes : all;
    const k = notesSide ? this.notesKey() : this.currentKey();
    if (k === null) {
      throw new LingException(LingErrorKind.NoKey);
    }
    if (notesSide ? (this.aiCheck.notes !== null && this.aiCheck.notes.reason === CheckReason.InvalidKey) : this.keyState === KeyState.Invalid) {
      throw new LingException(LingErrorKind.InvalidKey);
    }
    const base = options.audio !== null ? c.hearBase : c.base;
    if (base === null) {
      throw new LingException(LingErrorKind.NoKey);
    }
    const gate = this.getGate(base);
    const modelName = options.model ?? c.textModel;

    const sysMsg = new Map<string, JsonValue>();
    sysMsg.set('role', JsonValue.str('system'));
    sysMsg.set('content', JsonValue.str(content));

    const usrMsg = new Map<string, JsonValue>();
    usrMsg.set('role', JsonValue.str('user'));
    if (options.audio === null) {
      usrMsg.set('content', JsonValue.str(instruction));
    } else {
      const textPart = new Map<string, JsonValue>();
      textPart.set('type', JsonValue.str('text'));
      textPart.set('text', JsonValue.str(instruction));
      usrMsg.set('content', JsonValue.arr([c.audioPart(options.audio, modelName, options.audioType), JsonValue.obj(textPart)]));
    }

    const body = new Map<string, JsonValue>();
    body.set('model', JsonValue.str(modelName));
    body.set('messages', JsonValue.arr([JsonValue.obj(sysMsg), JsonValue.obj(usrMsg)]));
    body.set('stream', JsonValue.bool(false));
    c.shape(body, options.maxTokens, !this.noTemplateKwargs.has(Providers.extractHost(base)));
    if (options.json) {
      const rf = new Map<string, JsonValue>();
      rf.set('type', JsonValue.str('json_object'));
      body.set('response_format', JsonValue.obj(rf));
    }

    const waits = LingClient.retryWaits(priority, options.audio !== null, options.patient);
    let attempt = 1;
    let ticketSeq: number | null = null;

    while (true) {
      ticketSeq = await this.acquire(priority, c.provider.spacing, gate, ticketSeq, waits.length === 0);
      const started = Date.now();
      try {
        let root: Map<string, JsonValue>;
        try {
          root = await this.postChat(base + 'chat/completions', body, k, options.timeout, notesSide);
        } catch (err) {
          if (
            !options.jsonFallback ||
            !(err instanceof LingException) ||
            err.kind !== LingErrorKind.Http ||
            err.status !== 400 ||
            !body.has('response_format')
          ) {
            throw (err instanceof Error ? err : new LingException(LingErrorKind.Network));
          }
          body.delete('response_format');
          Log.d(`ling: ${priority} JSON mode refused (400), retrying without response_format`);
          root = await this.postChat(base + 'chat/completions', body, k, options.timeout, notesSide);
        }
        if (options.onReply !== null) {
          options.onReply(root);
        }
        const choices = jObjGetArr(root, 'choices');
        const choice = choices.length > 0 ? choices[0].asObject() : null;
        const text = jObjGetStr(jObjGetObj(choice, 'message'), 'content');
        if (text === null) {
          throw new LingException(LingErrorKind.Parse);
        }
        const finish = jObjGetStr(choice, 'finish_reason');
        const trimmed = text.trim();
        let hijacked = finish === null && c.isLing;
        for (let h = 0; h < LingClient.HIJACK_PREFIXES.length && !hijacked; h++) {
          if (trimmed.startsWith(LingClient.HIJACK_PREFIXES[h])) {
            hijacked = true;
          }
        }
        if (hijacked) {
          Log.d(`ling: ${priority} search-style reply dropped`);
          throw new LingException(LingErrorKind.Hijacked);
        }
        const elapsedMs = Date.now() - started;
        Log.d(`ai ${c.provider.id}: p=${priority} ok ${elapsedMs}ms`);
        if (this.rateLimitedAt !== null) {
          this.rateLimitedAt = null;
          this.changed();
        }
        this.observe(null, elapsedMs / 1000.0, options.audio !== null, notesSide);
        return trimmed;
      } catch (err) {
        const le = err instanceof LingException ? err : new LingException(LingErrorKind.Network);
        this.observe(le.kind !== LingErrorKind.Hijacked ? le : null, 0.0, options.audio !== null, notesSide);
        if (le.kind !== LingErrorKind.RateLimited) {
          throw le;
        }
        const backoff = waits.length === 0 ? 1.0 : waits[Math.min(attempt, waits.length) - 1];
        const waitSec = this.markRateLimited(backoff, le.retryAfter, gate);
        if (attempt > waits.length || waitSec === null) {
          this.rateLimitedAt = Date.now();
          this.changed();
          throw le;
        }
        Log.d(`ling: p=${priority} 429, retry in ${waitSec.toFixed(1)}s`);
        attempt++;
      }
    }
  }

  async speech(
    text: string,
    voice: string | null = null,
    language: string | null = null,
    timeout: number = 20.0,
    reference: VoiceReferencePair | null = null
  ): Promise<Uint8Array> {
    const k = this.currentKey();
    if (k === null) {
      throw new LingException(LingErrorKind.NoKey);
    }
    const c = this.config;
    const voiceBase = c.voiceBase;
    if (!c.hasVoices || voiceBase === null) {
      throw new LingException(LingErrorKind.NoKey);
    }
    if (reference !== null && !c.provider.clones) {
      throw new LingException(LingErrorKind.NoKey);
    }

    const body = new Map<string, JsonValue>();
    body.set('model', JsonValue.str(c.voiceModel!));
    body.set('input', JsonValue.str(text));
    body.set('response_format', JsonValue.str('pcm'));

    if (c.isLing) {
      body.set('sample_rate', JsonValue.num(LingClient.TTS_RATE));
      body.set('stream', JsonValue.bool(true));
      body.set('stream_format', JsonValue.str('sse'));
      if (reference !== null) {
        const refObj = new Map<string, JsonValue>();
        refObj.set('audio', JsonValue.str(reference.audioBase64));
        refObj.set('text', JsonValue.str(reference.text));
        body.set('references', JsonValue.arr([JsonValue.obj(refObj)]));
      } else {
        body.set('voice', JsonValue.str(voice ?? 'UK_Charlotte'));
      }
      if (language !== null) {
        body.set('language_id', JsonValue.str(language));
      }
    } else {
      const ids = c.voices.map((v) => v.id);
      const chosen = voice !== null && ids.includes(voice)
        ? voice
        : (ids.length > 0 ? ids[0] : (c.customVoice ?? 'Kore'));
      body.set('voice', JsonValue.str(chosen));
    }

    await this.acquire(Priority.Speak, c.provider.spacing, this.getGate(voiceBase), null, false);
    const effectiveTimeout = reference !== null ? Math.max(timeout, 30.0) : timeout;
    try {
      const res = await this.transport.send(
        voiceBase + 'audio/speech',
        'POST',
        JsonCodec.writeObj(body, false),
        this.headers(k),
        Math.trunc(effectiveTimeout * 1000),
        true
      );
      if (res.status === 401 || res.status === 403) {
        this.keyState = KeyState.Invalid;
        this.changed();
        throw new LingException(LingErrorKind.InvalidKey);
      }
      if (res.status === 429) {
        throw new LingException(LingErrorKind.RateLimited);
      }
      if (res.status !== 200) {
        throw new LingException(LingErrorKind.Http, res.status);
      }
      const ct = res.contentType.toLowerCase();
      let pcm: Uint8Array;
      if (ct.includes('event-stream')) {
        const rawText = res.bodyBytes !== null ? Utf8Codec.decode(res.bodyBytes) : res.body;
        const chunks: Uint8Array[] = [];
        let totalLen = 0;
        const lines = rawText.split('\n');
        for (let i = 0; i < lines.length; i++) {
          const line = lines[i].trim();
          if (!line.startsWith('data:')) {
            continue;
          }
          const o = JsonCodec.parseObject(line.substring(5).trim());
          if (o === null) {
            continue;
          }
          if (jObjGetStr(o, 'type') === 'speech.audio.done') {
            break;
          }
          const audioB64 = jObjGetStr(o, 'audio');
          if (audioB64 !== null && audioB64.length > 0) {
            const decoded = Base64Codec.decode(audioB64);
            chunks.push(decoded);
            totalLen += decoded.length;
          }
        }
        pcm = new Uint8Array(totalLen);
        let offset = 0;
        for (let i = 0; i < chunks.length; i++) {
          pcm.set(chunks[i], offset);
          offset += chunks[i].length;
        }
      } else if (ct.includes('json')) {
        const rawText = res.bodyBytes !== null ? Utf8Codec.decode(res.bodyBytes) : res.body;
        const o = JsonCodec.parseObject(rawText);
        const audioB64 = jObjGetStr(o, 'audio');
        if (audioB64 === null) {
          throw new LingException(LingErrorKind.Parse);
        }
        pcm = Wav.pcmFromWav(Base64Codec.decode(audioB64));
      } else {
        pcm = res.bodyBytes !== null ? Wav.pcmFromWav(res.bodyBytes) : new Uint8Array(0);
      }
      this.lastVoiceOk = true;
      this.changed();
      return pcm;
    } catch (err) {
      this.lastVoiceOk = false;
      this.changed();
      if (err instanceof LingException) {
        throw err;
      }
      throw new LingException(LingErrorKind.Network);
    }
  }

  private headers(k: string): Map<string, string> {
    const h = new Map<string, string>();
    h.set('Content-Type', 'application/json');
    h.set('User-Agent', 'Cicada-HarmonyOS/1.11');
    if (k.length > 0) {
      h.set('Authorization', `Bearer ${k}`);
    }
    return h;
  }

  private async postChat(
    url: string,
    body: Map<string, JsonValue>,
    k: string,
    timeout: number,
    notes: boolean
  ): Promise<Map<string, JsonValue>> {
    try {
      return await this.post(url, JsonCodec.writeObj(body, false), k, timeout, notes);
    } catch (err) {
      if (
        !(err instanceof LingException) ||
        err.kind !== LingErrorKind.Http ||
        (err.status !== 400 && err.status !== 422) ||
        !body.has('chat_template_kwargs')
      ) {
        throw (err instanceof Error ? err : new LingException(LingErrorKind.Network));
      }
      const plain = new Map<string, JsonValue>(body);
      plain.delete('chat_template_kwargs');
      const root = await this.post(url, JsonCodec.writeObj(plain, false), k, timeout, notes);
      const h = Providers.extractHost(url);
      if (!this.noTemplateKwargs.has(h)) {
        Log.d(`ai custom: chat_template_kwargs refused by ${h} (HTTP ${err.status}), disabled for host`);
        this.noTemplateKwargs.add(h);
      }
      return root;
    }
  }

  private async post(
    url: string,
    payload: string,
    k: string,
    timeout: number,
    notes: boolean
  ): Promise<Map<string, JsonValue>> {
    let res: HttpResponse;
    try {
      res = await this.transport.send(url, 'POST', payload, this.headers(k), Math.trunc(timeout * 1000));
    } catch (err) {
      const msg = err instanceof Error ? err.message.toLowerCase() : '';
      if (msg.includes('timeout') || msg.includes('timed out')) {
        throw new LingException(LingErrorKind.Timeout);
      }
      Log.d(`ling: network error`);
      throw new LingException(LingErrorKind.Network);
    }
    if (res.status === 401 || res.status === 403) {
      if (!notes && this.keyState !== KeyState.Invalid) {
        this.keyState = KeyState.Invalid;
        this.changed();
      }
      throw new LingException(LingErrorKind.InvalidKey);
    }
    if (res.status === 429) {
      throw new LingException(LingErrorKind.RateLimited, 429, LingClient.retryAfterSeconds(res.retryAfter));
    }
    if (res.status !== 200) {
      Log.d(`ling: HTTP ${res.status}`);
      throw new LingException(LingErrorKind.Http, res.status);
    }
    const parsed = JsonCodec.parseObject(res.body);
    if (parsed === null) {
      throw new LingException(LingErrorKind.Parse);
    }
    return parsed;
  }

  private getGate(base: string): StartGate {
    const h = Providers.extractHost(base);
    let g = this.gates.get(h);
    if (g === undefined) {
      g = new StartGate();
      this.gates.set(h, g);
    }
    return g;
  }

  private async acquire(
    priority: Priority,
    serviceSpacing: number,
    g: StartGate,
    existingSeq: number | null,
    failIfPaused: boolean
  ): Promise<number> {
    const now = Date.now();
    if (failIfPaused && g.pausedUntil > now) {
      throw new LingException(LingErrorKind.RateLimited);
    }
    const mySeq = existingSeq !== null ? existingSeq : ++this.seq;
    const spacingMs = Math.trunc((LingClient.spacingOverride !== null ? LingClient.spacingOverride : serviceSpacing) * 1000);

    await new Promise<void>((resolve: () => void) => {
      g.waiting.push(new GateTicket(priority, mySeq, resolve));
      this.pumpGate(g, spacingMs);
    });
    return mySeq;
  }

  private pumpGate(g: StartGate, spacingMs: number): void {
    if (g.waiting.length === 0) {
      return;
    }
    g.waiting.sort((a: GateTicket, b: GateTicket) => {
      if (a.priority !== b.priority) {
        return a.priority - b.priority;
      }
      return a.seq - b.seq;
    });
    const now = Date.now();
    const waitMs = Math.max(spacingMs - (now - g.lastStart), g.pausedUntil - now);
    if (waitMs <= 0) {
      const next = g.waiting.shift();
      if (next !== undefined) {
        g.lastStart = now;
        next.resolve();
      }
      if (g.waiting.length > 0) {
        this.pumpGate(g, spacingMs);
      }
    } else if (!g.timerActive) {
      g.timerActive = true;
      setTimeout(() => {
        g.timerActive = false;
        this.pumpGate(g, spacingMs);
      }, Math.max(10, waitMs));
    }
  }

  private markRateLimited(backoff: number, retryAfter: number | null, g: StartGate): number | null {
    const wait = Math.max(backoff, retryAfter ?? 0.0) + Math.random() * 0.5;
    const capped = Math.min(wait, LingClient.MAX_PAUSE);
    g.pausedUntil = Math.max(g.pausedUntil, Date.now() + Math.trunc(capped * 1000));
    return wait <= LingClient.MAX_PAUSE ? wait : null;
  }
}

export class CatalogResult {
  readonly listed: Set<string>;
  readonly hearing: Set<string> | null;

  constructor(listed: Set<string>, hearing: Set<string> | null) {
    this.listed = listed;
    this.hearing = hearing;
  }
}
