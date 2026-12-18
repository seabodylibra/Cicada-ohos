/*
 * Application settings matching upstream settings.json schema.
 * Note: API keys are NEVER stored in AppSettings; they live only in system AssetStoreKit.
 */

import {
  JsonCodec,
  JsonValue,
  jObjGetBool,
  jObjGetNum,
  jObjGetObj,
  jObjGetStr
} from './JsonCodec';
import { Languages } from './Support';

export class AppSettings {
  static systemLanguages: () => string[] = (): string[] => ['zh-Hans'];

  target: string = 'system';
  notesLanguage: string = 'system';
  model: string = 'Ling-3.1-flash';
  aiProvider: string = 'ling';
  aiModels: Map<string, string> = new Map<string, string>();
  aiHearModels: Map<string, string> = new Map<string, string>();
  aiVoiceModels: Map<string, string> = new Map<string, string>();
  aiCustomBase: string = '';
  aiCustomVoiceBase: string = '';
  aiCustomVoice: string = '';
  aiCustomHearBase: string = '';
  aiCustomOnly: boolean = false;
  aiCustomNotesOwn: boolean = false;
  aiCustomNotesBase: string = '';
  view: string = 'notes';
  showInCapture: boolean = false;
  onlineAI: boolean = false;
  onboarded: boolean = false;
  uiLanguage: string = 'system';
  source: string = 'mic';
  overlay: boolean = true;
  silenceEnd: string = 'prompt';
  silenceMinutes: number = 10.0;
  speakerVoices: boolean = true;
  recordAudio: boolean = true;
  speakBack: boolean = true;
  speakVoices: Map<string, string> = new Map<string, string>();
  fixMisheard: boolean = true;
  askNames: boolean = true;
  exportOn: boolean = false;
  exportFolder: string = '';
  exportName: string = '';
  exportMode: string = 'download';
  updateLastChecked: number | null = null;
  updateNotified: string | null = null;

  get targetCode(): string {
    return this.target === 'system' ? Languages.myLanguage(AppSettings.systemLanguages()) : this.target;
  }

  get notesCode(): string {
    return this.notesLanguage === 'system' ? this.targetCode : this.notesLanguage;
  }

  targetFor(source: string | null): string {
    if (this.target === 'system') {
      return Languages.followSystemTarget(source, AppSettings.systemLanguages());
    }
    return this.target;
  }

  get customOnly(): boolean {
    return this.aiCustomOnly && this.aiProvider === 'custom';
  }

  toJson(): JsonValue {
    const m = new Map<string, JsonValue>();
    m.set('target', JsonValue.str(this.target));
    m.set('notesLanguage', JsonValue.str(this.notesLanguage));
    m.set('model', JsonValue.str(this.model));
    m.set('view', JsonValue.str(this.view));
    m.set('aiProvider', JsonValue.str(this.aiProvider));
    m.set('aiModels', AppSettings.mapToJson(this.aiModels));
    m.set('aiHearModels', AppSettings.mapToJson(this.aiHearModels));
    m.set('aiVoiceModels', AppSettings.mapToJson(this.aiVoiceModels));
    m.set('aiCustomBase', JsonValue.str(this.aiCustomBase));
    m.set('aiCustomVoiceBase', JsonValue.str(this.aiCustomVoiceBase));
    m.set('aiCustomVoice', JsonValue.str(this.aiCustomVoice));
    m.set('aiCustomHearBase', JsonValue.str(this.aiCustomHearBase));
    m.set('aiCustomOnly', JsonValue.bool(this.aiCustomOnly));
    m.set('aiCustomNotesOwn', JsonValue.bool(this.aiCustomNotesOwn));
    m.set('aiCustomNotesBase', JsonValue.str(this.aiCustomNotesBase));
    m.set('showInCapture', JsonValue.bool(this.showInCapture));
    m.set('onlineAI', JsonValue.bool(this.onlineAI));
    m.set('onboarded', JsonValue.bool(this.onboarded));
    m.set('uiLanguage', JsonValue.str(this.uiLanguage));
    m.set('source', JsonValue.str(this.source));
    m.set('overlay', JsonValue.bool(this.overlay));
    m.set('silenceEnd', JsonValue.str(this.silenceEnd));
    m.set('silenceMinutes', JsonValue.num(this.silenceMinutes));
    m.set('speakerVoices', JsonValue.bool(this.speakerVoices));
    m.set('recordAudio', JsonValue.bool(this.recordAudio));
    m.set('speakBack', JsonValue.bool(this.speakBack));
    m.set('speakVoices', AppSettings.mapToJson(this.speakVoices));
    m.set('fixMisheard', JsonValue.bool(this.fixMisheard));
    m.set('askNames', JsonValue.bool(this.askNames));
    m.set('exportOn', JsonValue.bool(this.exportOn));
    m.set('exportFolder', JsonValue.str(this.exportFolder));
    m.set('exportName', JsonValue.str(this.exportName));
    m.set('exportMode', JsonValue.str(this.exportMode));
    if (this.updateLastChecked !== null) {
      m.set('updateLastChecked', JsonValue.num(this.updateLastChecked));
    }
    if (this.updateNotified !== null) {
      m.set('updateNotified', JsonValue.str(this.updateNotified));
    }
    return JsonValue.obj(m);
  }

  static fromJsonText(text: string): AppSettings {
    const s = new AppSettings();
    const o = JsonCodec.parseObject(text);
    if (o === null) {
      return s;
    }
    s.target = jObjGetStr(o, 'target') ?? s.target;
    s.notesLanguage = jObjGetStr(o, 'notesLanguage') ?? s.notesLanguage;
    s.model = jObjGetStr(o, 'model') ?? s.model;
    s.view = jObjGetStr(o, 'view') ?? s.view;
    s.aiProvider = jObjGetStr(o, 'aiProvider') ?? s.aiProvider;
    s.aiModels = AppSettings.jsonToMap(jObjGetObj(o, 'aiModels'));
    s.aiHearModels = AppSettings.jsonToMap(jObjGetObj(o, 'aiHearModels'));
    s.aiVoiceModels = AppSettings.jsonToMap(jObjGetObj(o, 'aiVoiceModels'));
    s.aiCustomBase = jObjGetStr(o, 'aiCustomBase') ?? '';
    s.aiCustomVoiceBase = jObjGetStr(o, 'aiCustomVoiceBase') ?? '';
    s.aiCustomVoice = jObjGetStr(o, 'aiCustomVoice') ?? '';
    s.aiCustomHearBase = jObjGetStr(o, 'aiCustomHearBase') ?? '';
    s.aiCustomOnly = jObjGetBool(o, 'aiCustomOnly') ?? false;
    s.aiCustomNotesOwn = jObjGetBool(o, 'aiCustomNotesOwn') ?? false;
    s.aiCustomNotesBase = jObjGetStr(o, 'aiCustomNotesBase') ?? '';
    s.showInCapture = jObjGetBool(o, 'showInCapture') ?? false;
    s.onlineAI = jObjGetBool(o, 'onlineAI') ?? false;
    s.onboarded = jObjGetBool(o, 'onboarded') ?? false;
    s.uiLanguage = jObjGetStr(o, 'uiLanguage') ?? s.uiLanguage;
    s.source = jObjGetStr(o, 'source') ?? s.source;
    s.overlay = jObjGetBool(o, 'overlay') ?? true;
    s.silenceEnd = jObjGetStr(o, 'silenceEnd') ?? s.silenceEnd;
    s.silenceMinutes = jObjGetNum(o, 'silenceMinutes') ?? s.silenceMinutes;
    s.speakerVoices = jObjGetBool(o, 'speakerVoices') ?? true;
    s.recordAudio = jObjGetBool(o, 'recordAudio') ?? true;
    s.speakBack = jObjGetBool(o, 'speakBack') ?? true;
    s.speakVoices = AppSettings.jsonToMap(jObjGetObj(o, 'speakVoices'));
    s.fixMisheard = jObjGetBool(o, 'fixMisheard') ?? true;
    s.askNames = jObjGetBool(o, 'askNames') ?? true;
    s.exportOn = jObjGetBool(o, 'exportOn') ?? false;
    s.exportFolder = jObjGetStr(o, 'exportFolder') ?? '';
    s.exportName = jObjGetStr(o, 'exportName') ?? '';
    s.exportMode = jObjGetStr(o, 'exportMode') ?? 'download';
    s.updateLastChecked = jObjGetNum(o, 'updateLastChecked');
    s.updateNotified = jObjGetStr(o, 'updateNotified');
    return s;
  }

  private static mapToJson(map: Map<string, string>): JsonValue {
    const out = new Map<string, JsonValue>();
    map.forEach((v: string, k: string) => {
      out.set(k, JsonValue.str(v));
    });
    return JsonValue.obj(out);
  }

  private static jsonToMap(obj: Map<string, JsonValue> | null): Map<string, string> {
    const out = new Map<string, string>();
    if (obj !== null) {
      obj.forEach((v: JsonValue, k: string) => {
        const s = v.asString();
        if (s !== null) {
          out.set(k, s);
        }
      });
    }
    return out;
  }
}
