/*
 * 4-step AI connection health check (Reach, Key, Text, Hear + separate Notes check),
 * provider key prefix detection, OpenRouter balance inspection, and user-facing diagnostic messages.
 */

import { JsonCodec, JsonValue, jObjGetArr, jObjGetNum, jObjGetObj, jObjGetStr } from './JsonCodec';
import { Strings } from './Strings';

export enum LingErrorKind {
  NoKey = 'NoKey',
  InvalidKey = 'InvalidKey',
  RateLimited = 'RateLimited',
  Hijacked = 'Hijacked',
  Timeout = 'Timeout',
  Http = 'Http',
  Network = 'Network',
  Parse = 'Parse'
}

export class LingException extends Error {
  readonly kind: LingErrorKind;
  readonly status: number;
  readonly retryAfter: number | null;

  constructor(kind: LingErrorKind, status: number = 0, retryAfter: number | null = null) {
    super(kind === LingErrorKind.Http ? `http${status}` : kind);
    this.name = 'LingException';
    this.kind = kind;
    this.status = status;
    this.retryAfter = retryAfter;
  }
}

export enum StepID {
  Reach = 'reach',
  Key = 'key',
  Text = 'text',
  Hear = 'hear'
}

export enum CheckReason {
  Unreachable = 'unreachable',
  BadAddress = 'badAddress',
  InvalidKey = 'invalidKey',
  MgmtKey = 'mgmtKey',
  NoCredit = 'noCredit',
  NoModel = 'noModel',
  NoJSON = 'noJSON',
  Deaf = 'deaf',
  Busy = 'busy',
  ServerError = 'serverError'
}

export enum StepStateKind {
  Untested = 'untested',
  Running = 'running',
  Ok = 'ok',
  Busy = 'busy',
  Fail = 'fail',
  Skipped = 'skipped'
}

export enum ProxyHint {
  SystemOn = 'systemOn',
  None = 'none'
}

export class StepState {
  readonly kind: StepStateKind;
  readonly seconds: number | null;
  readonly reason: CheckReason | null;
  readonly code: number | null;

  constructor(
    kind: StepStateKind,
    seconds: number | null = null,
    reason: CheckReason | null = null,
    code: number | null = null
  ) {
    this.kind = kind;
    this.seconds = seconds;
    this.reason = reason;
    this.code = code;
  }

  static untested(): StepState { return new StepState(StepStateKind.Untested); }
  static running(): StepState { return new StepState(StepStateKind.Running); }
  static ok(seconds: number | null = null): StepState { return new StepState(StepStateKind.Ok, seconds); }
  static busy(): StepState { return new StepState(StepStateKind.Busy); }
  static skipped(): StepState { return new StepState(StepStateKind.Skipped); }
  static fail(reason: CheckReason, code: number | null = null): StepState {
    return new StepState(StepStateKind.Fail, null, reason, code);
  }
}

export class CheckStep {
  readonly id: StepID;
  readonly state: StepState;

  constructor(id: StepID, state: StepState) {
    this.id = id;
    this.state = state;
  }
}

export class CheckFailure {
  readonly step: StepID;
  readonly reason: CheckReason;
  readonly code: number | null;

  constructor(step: StepID, reason: CheckReason, code: number | null = null) {
    this.step = step;
    this.reason = reason;
    this.code = code;
  }
}

export class TranslateSpeed {
  static readonly SLOW_AFTER = 3.0;
  readonly seconds: number;
  readonly thinks: boolean;

  constructor(seconds: number, thinks: boolean) {
    this.seconds = seconds;
    this.thinks = thinks;
  }

  get slow(): boolean {
    return this.thinks || this.seconds >= TranslateSpeed.SLOW_AFTER;
  }
}

export class NotesCheck {
  readonly running: boolean;
  readonly ok: boolean;
  readonly seconds: number | null;
  readonly reason: CheckReason | null;
  readonly code: number | null;

  constructor(
    running: boolean,
    ok: boolean,
    seconds: number | null = null,
    reason: CheckReason | null = null,
    code: number | null = null
  ) {
    this.running = running;
    this.ok = ok;
    this.seconds = seconds;
    this.reason = reason;
    this.code = code;
  }

  static makeRunning(): NotesCheck { return new NotesCheck(true, false); }
  static makeOk(seconds: number): NotesCheck { return new NotesCheck(false, true, seconds); }
  static makeFail(reason: CheckReason, code: number | null = null): NotesCheck {
    return new NotesCheck(false, false, null, reason, code);
  }
}

export class KeyOwner {
  readonly providerId: string;
  readonly isMgmt: boolean;

  constructor(providerId: string, isMgmt: boolean) {
    this.providerId = providerId;
    this.isMgmt = isMgmt;
  }
}

export class BlockingInfo {
  readonly what: string;
  readonly stops: string;

  constructor(what: string, stops: string) {
    this.what = what;
    this.stops = stops;
  }
}

export class AICheck {
  static readonly LOW_BALANCE = 0.5;
  static readonly DEAF_CODES: number[] = [400, 404, 415, 422];
  static readonly ALL_STEPS: StepID[] = [StepID.Reach, StepID.Key, StepID.Text, StepID.Hear];

  readonly steps: CheckStep[];
  readonly at: number | null;
  readonly passive: boolean;
  readonly proxy: ProxyHint | null;
  readonly balance: number | null;
  readonly translate: TranslateSpeed | null;
  readonly notes: NotesCheck | null;

  constructor(
    steps?: CheckStep[],
    at: number | null = null,
    passive: boolean = false,
    proxy: ProxyHint | null = null,
    balance: number | null = null,
    translate: TranslateSpeed | null = null,
    notes: NotesCheck | null = null
  ) {
    this.steps = steps ?? AICheck.ALL_STEPS.map((id: StepID) => new CheckStep(id, StepState.untested()));
    this.at = at;
    this.passive = passive;
    this.proxy = proxy;
    this.balance = balance;
    this.translate = translate;
    this.notes = notes;
  }

  stepState(id: StepID): StepState {
    for (let i = 0; i < this.steps.length; i++) {
      if (this.steps[i].id === id) {
        return this.steps[i].state;
      }
    }
    return StepState.untested();
  }

  withStep(id: StepID, state: StepState): AICheck {
    const next = this.steps.map((s: CheckStep) => s.id === id ? new CheckStep(id, state) : s);
    return new AICheck(next, this.at, this.passive, this.proxy, this.balance, this.translate, this.notes);
  }

  withMeta(
    at: number | null = this.at,
    passive: boolean = this.passive,
    proxy: ProxyHint | null = this.proxy,
    balance: number | null = this.balance,
    translate: TranslateSpeed | null = this.translate,
    notes: NotesCheck | null = this.notes
  ): AICheck {
    return new AICheck(this.steps, at, passive, proxy, balance, translate, notes);
  }

  get failure(): CheckFailure | null {
    for (let i = 0; i < this.steps.length; i++) {
      const st = this.steps[i].state;
      if (st.kind === StepStateKind.Fail && st.reason !== null) {
        return new CheckFailure(this.steps[i].id, st.reason, st.code);
      }
    }
    return null;
  }

  get running(): boolean {
    for (let i = 0; i < this.steps.length; i++) {
      if (this.steps[i].state.kind === StepStateKind.Running) {
        return true;
      }
    }
    return this.notes !== null && this.notes.running;
  }

  get busy(): boolean {
    for (let i = 0; i < this.steps.length; i++) {
      if (this.steps[i].state.kind === StepStateKind.Busy) {
        return true;
      }
    }
    return false;
  }

  get passed(): boolean {
    return this.at !== null && this.failure === null && !this.running;
  }

  get lowBalance(): boolean {
    return this.balance !== null && this.balance < AICheck.LOW_BALANCE;
  }

  get slow(): boolean {
    return this.textFailure === null && this.translate !== null && this.translate.slow;
  }

  get textFailure(): CheckFailure | null {
    const f = this.failure;
    return f !== null && f.step !== StepID.Hear ? f : null;
  }

  fail(step: StepID, reason: CheckReason, code: number | null = null, reached: boolean = true): AICheck {
    const proves = AICheck.proves(step);
    let after = false;
    const next: CheckStep[] = [];
    for (let i = 0; i < this.steps.length; i++) {
      const s = this.steps[i];
      if (s.id === step) {
        after = true;
        next.push(new CheckStep(s.id, StepState.fail(reason, code)));
      } else if (after) {
        next.push(new CheckStep(s.id, StepState.skipped()));
      } else if (reached && proves.has(s.id) && s.state.kind !== StepStateKind.Ok) {
        next.push(new CheckStep(s.id, StepState.ok()));
      } else if (!proves.has(s.id) && s.state.kind === StepStateKind.Skipped) {
        next.push(new CheckStep(s.id, StepState.untested()));
      } else if (s.state.kind === StepStateKind.Running) {
        next.push(new CheckStep(s.id, StepState.untested()));
      } else {
        next.push(s);
      }
    }
    const nextProxy = reason === CheckReason.Unreachable ? this.proxy : null;
    return new AICheck(next, this.at, this.passive, nextProxy, this.balance, this.translate, this.notes);
  }

  pass(step: StepID, seconds: number | null): AICheck {
    const proves = AICheck.proves(step);
    const next: CheckStep[] = [];
    for (let i = 0; i < this.steps.length; i++) {
      const s = this.steps[i];
      if (s.id === step) {
        next.push(new CheckStep(s.id, StepState.ok(seconds)));
      } else if (proves.has(s.id)) {
        next.push(s.state.kind === StepStateKind.Ok ? s : new CheckStep(s.id, StepState.ok()));
      } else if (s.state.kind === StepStateKind.Skipped) {
        next.push(new CheckStep(s.id, StepState.untested()));
      } else {
        next.push(s);
      }
    }
    return new AICheck(next, this.at, this.passive, null, this.balance, this.translate, this.notes);
  }

  message(service: string, host: string, model: string, hearModel: string): string | null {
    const f = this.failure;
    if (f === null) {
      return this.busy ? Strings.LF('%@ 现在很忙，key 没问题。开会时会自动重试。', service) : null;
    }
    if (f.reason === CheckReason.Unreachable) {
      return Strings.LF('这台手机访问不到 %@。', host);
    }
    if (f.reason === CheckReason.BadAddress) {
      return Strings.L('地址要用 https；这台手机和局域网里的服务可以用 http。');
    }
    if (f.reason === CheckReason.InvalidKey) {
      return Strings.LF('%@ 说这个 key 无效，可能没复制全，或已删除。', service);
    }
    if (f.reason === CheckReason.MgmtKey) {
      return Strings.L('这是 ZenMux 的管理 key，不能用来调用模型。请粘贴 sk-payg 开头的 key。');
    }
    if (f.reason === CheckReason.NoCredit) {
      return Strings.LF('%@ 账户余额不足。', service);
    }
    if (f.reason === CheckReason.NoModel) {
      return Strings.LF('%@ 上找不到 %@ 这个模型。', service, model);
    }
    if (f.reason === CheckReason.NoJSON) {
      return Strings.L('这个服务不支持 JSON，纪要写不了；翻译照常。');
    }
    if (f.reason === CheckReason.Deaf) {
      return Strings.LF('%@ 听不了声音。', hearModel);
    }
    if (f.reason === CheckReason.Busy) {
      return Strings.LF('%@ 现在很忙，key 没问题。开会时会自动重试。', service);
    }
    return Strings.LF('%@ 暂时出错（HTTP %lld），稍后再试。', service, f.code ?? 0);
  }

  blocking(service: string, textModel: string, hearModel: string): BlockingInfo | null {
    const f = this.failure;
    if (f === null) {
      return null;
    }
    const stops = Strings.L('修好之前听不了');
    const notesStop = Strings.L('字幕照常，纪要先停下');
    if (f.reason === CheckReason.InvalidKey || f.reason === CheckReason.MgmtKey) {
      return new BlockingInfo(Strings.LF('%@ 的 key 用不了', service), stops);
    }
    if (f.reason === CheckReason.NoCredit) {
      return new BlockingInfo(Strings.LF('%@ 账户余额不足。', service), stops);
    }
    if (f.reason === CheckReason.NoModel) {
      const shortModel = textModel.includes('/') ? textModel.substring(textModel.lastIndexOf('/') + 1) : textModel;
      return new BlockingInfo(Strings.LF('%@ 上找不到 %@ 这个模型。', service, shortModel), notesStop);
    }
    if (f.reason === CheckReason.Deaf) {
      const shortHear = hearModel.includes('/') ? hearModel.substring(hearModel.lastIndexOf('/') + 1) : hearModel;
      return new BlockingInfo(Strings.LF('%@ 听不了声音。', shortHear), stops);
    }
    if (f.reason === CheckReason.BadAddress) {
      return new BlockingInfo(Strings.L('AI 服务的设置要改一下'), stops);
    }
    if (f.reason === CheckReason.NoJSON) {
      return new BlockingInfo(Strings.L('AI 服务的设置要改一下'), notesStop);
    }
    return null;
  }

  balanceLine(service: string): string | null {
    if (this.balance === null || !this.lowBalance) {
      return null;
    }
    return Strings.LF('%@ 余额快用完了（还剩 $%@）', service, Math.max(0, this.balance).toFixed(2));
  }

  get summary(): string {
    const parts: string[] = [];
    for (let i = 0; i < this.steps.length; i++) {
      const s = this.steps[i];
      let v = s.state.kind as string;
      if (s.state.kind === StepStateKind.Ok && s.state.seconds !== null) {
        v = `ok(${s.state.seconds.toFixed(1)}s)`;
      } else if (s.state.kind === StepStateKind.Fail && s.state.reason !== null) {
        v = `fail(${s.state.reason}${s.state.code !== null ? ' ' + String(s.state.code) : ''})`;
      }
      parts.push(`${s.id}=${v}`);
    }
    return parts.join(' ');
  }

  static proves(step: StepID): Set<StepID> {
    if (step === StepID.Reach) {
      return new Set<StepID>([StepID.Reach]);
    }
    if (step === StepID.Key) {
      return new Set<StepID>([StepID.Reach, StepID.Key]);
    }
    if (step === StepID.Text) {
      return new Set<StepID>([StepID.Reach, StepID.Key, StepID.Text]);
    }
    return new Set<StepID>([StepID.Reach, StepID.Key, StepID.Hear]);
  }

  static title(id: StepID, host: string): string {
    if (id === StepID.Reach) {
      return Strings.LF('连上 %@', host);
    }
    if (id === StepID.Key) {
      return Strings.L('key 可以用');
    }
    if (id === StepID.Text) {
      return Strings.L('纪要和翻译');
    }
    return Strings.L('听对方');
  }

  static classify(e: LingException, step: StepID): CheckFailure | null {
    if (e.kind === LingErrorKind.Network || e.kind === LingErrorKind.Timeout) {
      return new CheckFailure(StepID.Reach, CheckReason.Unreachable, null);
    }
    if (e.kind === LingErrorKind.InvalidKey) {
      return new CheckFailure(StepID.Key, CheckReason.InvalidKey, null);
    }
    if (e.kind === LingErrorKind.RateLimited) {
      return new CheckFailure(step, CheckReason.Busy, null);
    }
    if (e.kind === LingErrorKind.Http) {
      if (e.status === 402) {
        return new CheckFailure(StepID.Key, CheckReason.NoCredit, 402);
      }
      if (step === StepID.Hear && AICheck.DEAF_CODES.includes(e.status)) {
        return new CheckFailure(StepID.Hear, CheckReason.Deaf, e.status);
      }
      if (e.status === 400 || e.status === 404) {
        if (step === StepID.Key) {
          return new CheckFailure(StepID.Key, CheckReason.ServerError, e.status);
        }
        return new CheckFailure(StepID.Text, CheckReason.NoModel, e.status);
      }
      return new CheckFailure(step, CheckReason.ServerError, e.status);
    }
    return null;
  }

  static owner(key: string): KeyOwner | null {
    const k = key.trim();
    if (k.startsWith('sk-or-')) {
      return new KeyOwner('openrouter', false);
    }
    if (k.startsWith('sk-payg')) {
      return new KeyOwner('zenmux', false);
    }
    if (k.startsWith('sk-mgmt')) {
      return new KeyOwner('zenmux', true);
    }
    return null;
  }

  static listedModels(body: string): Set<string> | null {
    const root = JsonCodec.parseObject(body);
    if (root === null) {
      return null;
    }
    const set = new Set<string>();
    const arr = jObjGetArr(root, 'data');
    for (let i = 0; i < arr.length; i++) {
      const id = jObjGetStr(arr[i].asObject(), 'id');
      if (id !== null && id.length > 0) {
        set.add(id);
      }
    }
    return set.size === 0 ? null : set;
  }

  static listedHearing(body: string): Set<string> | null {
    const root = JsonCodec.parseObject(body);
    if (root === null) {
      return null;
    }
    let told = false;
    const set = new Set<string>();
    const arr = jObjGetArr(root, 'data');
    for (let i = 0; i < arr.length; i++) {
      const m = arr[i].asObject();
      if (m === null) {
        continue;
      }
      const id = jObjGetStr(m, 'id');
      if (id === null || id.length === 0) {
        continue;
      }
      const arch = jObjGetObj(m, 'architecture');
      const ins = m.get('input_modalities') ?? (arch !== null ? arch.get('input_modalities') : undefined);
      if (ins === undefined) {
        continue;
      }
      told = true;
      const list = ins.asArray();
      for (let j = 0; j < list.length; j++) {
        if (list[j].asString() === 'audio') {
          set.add(id);
          break;
        }
      }
    }
    return told ? set : null;
  }

  static balance(keyObj: Map<string, JsonValue> | null, creditsObj: Map<string, JsonValue> | null): number | null {
    const k = jObjGetNum(jObjGetObj(keyObj, 'data'), 'limit_remaining');
    const d = jObjGetObj(creditsObj, 'data');
    const total = jObjGetNum(d, 'total_credits');
    const used = jObjGetNum(d, 'total_usage');
    const c = total !== null && used !== null ? total - used : null;
    if (k !== null && c !== null) {
      return Math.min(k, c);
    }
    return k !== null ? k : c;
  }
}
