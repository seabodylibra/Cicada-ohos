/*
 * AI service provider catalog (Ling, OpenRouter, ZenMux, OpenAI-compatible Custom),
 * LAN/private address validation, model catalog filtering, and audio payload shaping.
 */

import { JsonCodec, JsonValue, jObjGetArr, jObjGetNum, jObjGetObj, jObjGetStr } from './JsonCodec';
import { AppSettings } from './Settings';
import { Base64Codec } from './Support';

export class ModelInfo {
  readonly id: string;
  readonly note: string;

  constructor(id: string, note: string = '') {
    this.id = id;
    this.note = note;
  }
}

export class CloudVoice {
  readonly id: string;
  readonly gender: string;

  constructor(id: string, gender: string) {
    this.id = id;
    this.gender = gender;
  }
}

export class Provider {
  readonly id: string;
  readonly name: string;
  readonly base: string | null;
  readonly site: string | null;
  readonly textModels: ModelInfo[];
  readonly hearModels: ModelInfo[];
  readonly voiceModels: ModelInfo[];
  readonly voices: CloudVoice[];
  readonly clones: boolean;
  readonly spacing: number;

  constructor(
    id: string,
    name: string,
    base: string | null,
    site: string | null,
    textModels: ModelInfo[] = [],
    hearModels: ModelInfo[] = [],
    voiceModels: ModelInfo[] = [],
    voices: CloudVoice[] = [],
    clones: boolean = false,
    spacing: number = 0.1
  ) {
    this.id = id;
    this.name = name;
    this.base = base;
    this.site = site;
    this.textModels = textModels;
    this.hearModels = hearModels;
    this.voiceModels = voiceModels;
    this.voices = voices;
    this.clones = clones;
    this.spacing = spacing;
  }

  get hasVoices(): boolean {
    return this.voiceModels.length > 0;
  }
}

export class AIConfig {
  readonly provider: Provider;
  readonly base: string | null;
  readonly textModel: string;
  readonly hearModel: string;
  readonly voiceModel: string | null;
  readonly voiceBase: string | null;
  readonly customVoice: string | null;
  readonly hearBase: string | null;
  readonly notesModel: string | null;
  readonly notesBase: string | null;
  readonly notesOwnService: boolean;
  readonly notesBadAddress: boolean;

  constructor(
    provider: Provider,
    base: string | null,
    textModel: string,
    hearModel: string,
    voiceModel: string | null = null,
    voiceBase: string | null = null,
    customVoice: string | null = null,
    hearBase: string | null = base,
    notesModel: string | null = null,
    notesBase: string | null = null,
    notesOwnService: boolean = false,
    notesBadAddress: boolean = false
  ) {
    this.provider = provider;
    this.base = base;
    this.textModel = textModel;
    this.hearModel = hearModel;
    this.voiceModel = voiceModel;
    this.voiceBase = voiceBase;
    this.customVoice = customVoice;
    this.hearBase = hearBase;
    this.notesModel = notesModel;
    this.notesBase = notesBase;
    this.notesOwnService = notesOwnService;
    this.notesBadAddress = notesBadAddress;
  }

  get notesApart(): boolean {
    return this.provider.id === 'custom' &&
      (this.notesModel !== null || this.notesBase !== null || this.notesOwnService);
  }

  get forNotes(): AIConfig {
    if (!this.notesApart) {
      return this;
    }
    return new AIConfig(
      this.provider,
      this.notesBase ?? this.base,
      this.notesModel ?? this.textModel,
      this.hearModel,
      this.voiceModel,
      this.voiceBase,
      this.customVoice,
      this.hearBase,
      this.notesModel,
      this.notesBase,
      this.notesOwnService,
      this.notesBadAddress
    );
  }

  get isLing(): boolean {
    return this.provider.id === 'ling';
  }

  get hasVoices(): boolean {
    return this.voiceModel !== null && this.voiceBase !== null;
  }

  get voices(): CloudVoice[] {
    if (!this.hasVoices || this.isLing) {
      return [];
    }
    if (this.provider.id === 'custom') {
      return this.customVoice !== null ? [new CloudVoice(this.customVoice, '')] : [];
    }
    return this.provider.voices;
  }

  get hearsElsewhere(): boolean {
    return this.hearBase !== this.base;
  }

  shape(body: Map<string, JsonValue>, maxTokens: number, templateKwargs: boolean = true): void {
    body.set('max_tokens', JsonValue.num(maxTokens));
    body.set('temperature', JsonValue.num(0.2));
    if (this.isLing) {
      const th = new Map<string, JsonValue>();
      th.set('type', JsonValue.str('disabled'));
      body.set('thinking', JsonValue.obj(th));
    } else if (this.provider.id === 'openrouter' || this.provider.id === 'zenmux') {
      const r = new Map<string, JsonValue>();
      r.set('enabled', JsonValue.bool(false));
      body.set('reasoning', JsonValue.obj(r));
    } else if (this.provider.id === 'custom' && templateKwargs) {
      const kw = new Map<string, JsonValue>();
      kw.set('enable_thinking', JsonValue.bool(false));
      body.set('chat_template_kwargs', JsonValue.obj(kw));
    }
  }

  static thought(root: Map<string, JsonValue>): boolean {
    const choices = jObjGetArr(root, 'choices');
    const msg = choices.length > 0 ? jObjGetObj(choices[0].asObject(), 'message') : null;
    if (msg !== null) {
      const rc = jObjGetStr(msg, 'reasoning_content');
      if (rc !== null && rc.trim().length > 0) {
        return true;
      }
      const r = jObjGetStr(msg, 'reasoning');
      if (r !== null && r.trim().length > 0) {
        return true;
      }
      const content = jObjGetStr(msg, 'content');
      if (content !== null && content.includes('<think>')) {
        return true;
      }
    }
    const usage = jObjGetObj(root, 'usage');
    const details = jObjGetObj(usage, 'completion_tokens_details');
    const rt = jObjGetNum(details, 'reasoning_tokens');
    return rt !== null && rt > 0;
  }

  audioPart(audio: Uint8Array, model: string, mimeType: string = 'audio/wav'): JsonValue {
    const b64 = Base64Codec.encode(audio);
    if (this.isLing) {
      const urlObj = new Map<string, JsonValue>();
      urlObj.set('url', JsonValue.str(`data:${mimeType};base64,${b64}`));
      const part = new Map<string, JsonValue>();
      part.set('type', JsonValue.str('audio_url'));
      part.set('audio_url', JsonValue.obj(urlObj));
      return JsonValue.obj(part);
    }
    const slash = model.lastIndexOf('/');
    const shortName = slash >= 0 ? model.substring(slash + 1) : model;
    const data = shortName.startsWith('qwen') ? `data:audio/wav;base64,${b64}` : b64;
    const inputObj = new Map<string, JsonValue>();
    inputObj.set('data', JsonValue.str(data));
    inputObj.set('format', JsonValue.str('wav'));
    const part = new Map<string, JsonValue>();
    part.set('type', JsonValue.str('input_audio'));
    part.set('input_audio', JsonValue.obj(inputObj));
    return JsonValue.obj(part);
  }
}

export class Providers {
  static readonly NOTES_MODEL = 'custom.notes';

  static readonly GEMINI_VOICES: CloudVoice[] = [
    new CloudVoice('Kore', '女'),
    new CloudVoice('Aoede', '女'),
    new CloudVoice('Charon', '男'),
    new CloudVoice('Puck', '男')
  ];

  static readonly LING: Provider = new Provider(
    'ling',
    'Ling',
    'https://api.ant-ling.com/v1/',
    'https://chat.ant-ling.com/platform/api',
    [new ModelInfo('Ling-3.1-flash', '更准'), new ModelInfo('Ling-3.0-flash', '更快、更省')],
    [new ModelInfo('Ming-3.0-audio-flash')],
    [new ModelInfo('Ming-3.0-tts-0.5B')],
    [],
    true,
    0.6
  );

  static readonly OPENROUTER: Provider = new Provider(
    'openrouter',
    'OpenRouter',
    'https://openrouter.ai/api/v1/',
    'https://openrouter.ai/settings/keys',
    [new ModelInfo('inclusionai/ling-3.1-flash', '和 Ling 同款'), new ModelInfo('qwen/qwen3.8-flash', '中文好')],
    [
      new ModelInfo('qwen/qwen3.8-omni-flash', '没人说话时不乱写'),
      new ModelInfo('google/gemini-3.1-flash-lite', '最快，偶尔把杂音写成字')
    ],
    [
      new ModelInfo('google/gemini-3.8-flash-tts', '效果和价格最均衡'),
      new ModelInfo('google/gemini-3.8-flash-lite-tts', '更省')
    ],
    Providers.GEMINI_VOICES,
    false,
    0.1
  );

  static readonly ZENMUX: Provider = new Provider(
    'zenmux',
    'ZenMux',
    'https://zenmux.ai/api/v1/',
    'https://zenmux.ai/settings/keys',
    [new ModelInfo('inclusionai/ling-3.0-flash', '和 Ling 同款'), new ModelInfo('qwen/qwen3.8-flash', '中文好')],
    [
      new ModelInfo('qwen/qwen3.8-omni-flash', '没人说话时不乱写'),
      new ModelInfo('bytedance/doubao-seed-2.0-mini', '更快'),
      new ModelInfo('google/gemini-3.1-flash-lite', '最快，偶尔把杂音写成字')
    ],
    [
      new ModelInfo('google/gemini-3.8-flash-tts', '效果和价格最均衡'),
      new ModelInfo('google/gemini-3.8-flash-lite-tts', '更省')
    ],
    Providers.GEMINI_VOICES,
    false,
    0.1
  );

  static readonly CUSTOM: Provider = new Provider('custom', '其他（兼容 OpenAI）', null, null);

  static readonly ALL: Provider[] = [Providers.LING, Providers.OPENROUTER, Providers.ZENMUX, Providers.CUSTOM];

  private static readonly NOT_CHAT = /(embed|whisper|tts|transcribe|dall-e|image|moderation|realtime|sora|search|video|seedance|wan\d)/i;

  static named(raw: string | null): Provider {
    for (let i = 0; i < Providers.ALL.length; i++) {
      if (Providers.ALL[i].id === raw) {
        return Providers.ALL[i];
      }
    }
    return Providers.LING;
  }

  static extractHost(hostOrUrl: string): string {
    const s = hostOrUrl.trim();
    const withoutScheme = s.includes('://') ? s.substring(s.indexOf('://') + 3) : s;
    const slashIdx = withoutScheme.indexOf('/');
    const authority = slashIdx >= 0 ? withoutScheme.substring(0, slashIdx) : withoutScheme;
    const atIdx = authority.lastIndexOf('@');
    const hostPort = atIdx >= 0 ? authority.substring(atIdx + 1) : authority;
    if (hostPort.startsWith('[')) {
      const close = hostPort.indexOf(']');
      return close > 0 ? hostPort.substring(1, close).toLowerCase() : hostPort.toLowerCase();
    }
    const colon = hostPort.indexOf(':');
    return (colon >= 0 ? hostPort.substring(0, colon) : hostPort).toLowerCase();
  }

  static isLocal(hostOrUrl: string): boolean {
    const h = Providers.extractHost(hostOrUrl);
    return h === 'localhost' || h === '127.0.0.1' || h === '::1';
  }

  static isNearby(hostOrUrl: string): boolean {
    const h = Providers.extractHost(hostOrUrl);
    if (Providers.isLocal(h) || h.endsWith('.local')) {
      return true;
    }
    const labels = h.split('.');
    if (labels.length === 4) {
      let valid = true;
      const parts: number[] = [];
      for (let i = 0; i < 4; i++) {
        if (!/^\d+$/.test(labels[i])) {
          valid = false;
          break;
        }
        const n = parseInt(labels[i], 10);
        if (n < 0 || n > 255) {
          valid = false;
          break;
        }
        parts.push(n);
      }
      if (valid) {
        const a = parts[0];
        const b = parts[1];
        return a === 10 ||
          (a === 192 && b === 168) ||
          (a === 169 && b === 254) ||
          (a === 172 && b >= 16 && b <= 31) ||
          (a === 100 && b >= 64 && b <= 127);
      }
    }
    if (h.includes(':')) {
      return h.startsWith('fc') || h.startsWith('fd') || h.startsWith('fe80');
    }
    return false;
  }

  static customBase(raw: string | null): string | null {
    if (!raw) {
      return null;
    }
    let s = raw.trim();
    if (s.length === 0) {
      return null;
    }
    if (!s.includes('://')) {
      s = (Providers.isNearby(s) ? 'http://' : 'https://') + s;
    }
    if (!s.endsWith('/')) {
      s += '/';
    }
    const schemeEnd = s.indexOf('://');
    const scheme = s.substring(0, schemeEnd).toLowerCase();
    const h = Providers.extractHost(s);
    if (h.length === 0) {
      return null;
    }
    if (scheme === 'https') {
      return s;
    }
    if (scheme === 'http') {
      return Providers.isNearby(h) ? s : null;
    }
    return null;
  }

  static configFrom(s: AppSettings): AIConfig {
    const p = Providers.named(s.aiProvider);
    if (p.id === 'ling') {
      let text = p.textModels[0].id;
      for (let i = 0; i < p.textModels.length; i++) {
        if (p.textModels[i].id === s.model) {
          text = s.model;
          break;
        }
      }
      return new AIConfig(p, p.base, text, p.hearModels[0].id, p.voiceModels[0].id, p.base);
    }
    if (p.id === 'custom') {
      const base = Providers.customBase(s.aiCustomBase);
      const voice = (s.aiVoiceModels.get('custom') ?? '').trim();
      const voiceBase = s.aiCustomVoiceBase.trim().length > 0 ? Providers.customBase(s.aiCustomVoiceBase) : base;
      const customVoice = s.aiCustomVoice.trim();
      const hearBase = s.aiCustomHearBase.trim().length > 0 ? Providers.customBase(s.aiCustomHearBase) : base;
      const textModel = (s.aiModels.get('custom') ?? '').trim();
      const hearModel = (s.aiHearModels.get('custom') ?? '').trim();
      const notesModel = (s.aiModels.get(Providers.NOTES_MODEL) ?? '').trim();
      const notesAddress = s.aiCustomNotesOwn ? s.aiCustomNotesBase.trim() : '';
      const notesBase = notesAddress.length === 0 ? null : Providers.customBase(notesAddress);
      return new AIConfig(
        p,
        base,
        textModel,
        hearModel,
        voice.length > 0 ? voice : null,
        voice.length > 0 ? voiceBase : null,
        customVoice.length > 0 ? customVoice : null,
        hearBase,
        notesModel.length > 0 && notesModel !== textModel ? notesModel : null,
        notesBase !== base ? notesBase : null,
        s.aiCustomNotesOwn,
        notesAddress.length > 0 && notesBase === null
      );
    }
    const textSaved = (s.aiModels.get(p.id) ?? '').trim();
    const hearSaved = (s.aiHearModels.get(p.id) ?? '').trim();
    const voiceSaved = (s.aiVoiceModels.get(p.id) ?? '').trim();
    return new AIConfig(
      p,
      p.base,
      textSaved.length > 0 ? textSaved : p.textModels[0].id,
      hearSaved.length > 0 ? hearSaved : p.hearModels[0].id,
      voiceSaved.length > 0 ? voiceSaved : p.voiceModels[0].id,
      p.base
    );
  }

  static catalog(body: string, recommended: string[], hears: boolean): string[] {
    const root = JsonCodec.parseObject(body);
    if (root === null) {
      return recommended.slice();
    }
    const ids: string[] = [];
    const data = jObjGetArr(root, 'data');
    for (let i = 0; i < data.length; i++) {
      const m = data[i].asObject();
      if (m === null) {
        continue;
      }
      const id = jObjGetStr(m, 'id');
      if (id === null || id.length === 0 || id.endsWith(':batch')) {
        continue;
      }
      const arch = jObjGetObj(m, 'architecture');
      const insArr = m.get('input_modalities') ?? (arch !== null ? arch.get('input_modalities') : undefined);
      const outsArr = m.get('output_modalities') ?? (arch !== null ? arch.get('output_modalities') : undefined);
      const ins: string[] = insArr !== undefined ? insArr.asArray().map((v: JsonValue) => v.asString() ?? '').filter((x: string) => x.length > 0) : [];
      const outs: string[] = outsArr !== undefined ? outsArr.asArray().map((v: JsonValue) => v.asString() ?? '').filter((x: string) => x.length > 0) : [];
      if (outs.length > 0 && !outs.includes('text')) {
        continue;
      }
      if (ins.length === 1 && ins[0] === 'audio') {
        continue;
      }
      if (hears && !ins.includes('audio')) {
        continue;
      }
      if (outs.length === 0 && Providers.NOT_CHAT.test(id)) {
        continue;
      }
      ids.push(id);
    }
    const recSet = new Set<string>(recommended);
    const extraSet = new Set<string>();
    const extras: string[] = [];
    for (let i = 0; i < ids.length; i++) {
      if (!recSet.has(ids[i]) && !extraSet.has(ids[i])) {
        extraSet.add(ids[i]);
        extras.push(ids[i]);
      }
    }
    extras.sort();
    return recommended.concat(extras);
  }
}
