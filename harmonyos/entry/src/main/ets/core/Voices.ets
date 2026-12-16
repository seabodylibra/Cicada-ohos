/*
 * TTS voice catalog matching upstream Mac/Android voice IDs across Ling (Ming),
 * OpenRouter/ZenMux (Gemini), custom services, and on-device HarmonyOS TTS.
 */

import { AIConfig } from './Providers';

export class VoiceOption {
  readonly id: string;
  readonly name: string;
  readonly tags: string[];

  constructor(id: string, name: string, tags: string[] = []) {
    this.id = id;
    this.name = name;
    this.tags = tags;
  }
}

export class VoiceLangEntry {
  readonly code: string;
  readonly title: string;

  constructor(code: string, title: string) {
    this.code = code;
    this.title = title;
  }
}

export class VoiceCatalog {
  static readonly PHONE = 'phone';
  static readonly CLONE = 'clone';
  static readonly MING = 'ming:';
  static readonly CLOUD = 'cloud:';

  static readonly languages: VoiceLangEntry[] = [
    new VoiceLangEntry('en', 'English'),
    new VoiceLangEntry('zh', '中文'),
    new VoiceLangEntry('ja', '日本語'),
    new VoiceLangEntry('ko', '한국어'),
    new VoiceLangEntry('es', 'Español'),
    new VoiceLangEntry('fr', 'Français'),
    new VoiceLangEntry('de', 'Deutsch'),
    new VoiceLangEntry('pt', 'Português')
  ];

  static readonly phone = new VoiceOption(VoiceCatalog.PHONE, '手机的声音', ['本机']);
  static readonly clone = new VoiceOption(VoiceCatalog.CLONE, '我自己的声音', []);

  static key(code: string): string {
    const head = code.split('-')[0];
    return head.length > 0 ? head : 'en';
  }

  static title(code: string): string {
    const k = VoiceCatalog.key(code);
    for (let i = 0; i < VoiceCatalog.languages.length; i++) {
      if (VoiceCatalog.languages[i].code === k) return VoiceCatalog.languages[i].title;
    }
    return code;
  }

  static mingLanguage(code: string): string | null {
    const k = VoiceCatalog.key(code);
    return (k === 'ja' || k === 'ko' || k === 'de' || k === 'fr' || k === 'es') ? k : null;
  }

  static ming(language: string): VoiceOption[] {
    const k = VoiceCatalog.key(language);
    if (k === 'en') {
      return [
        new VoiceOption(VoiceCatalog.MING + 'US_Emma', 'Emma', ['女', '美式', '自然对话']),
        new VoiceOption(VoiceCatalog.MING + 'UK_George', 'George', ['男', '英式', '稳重']),
        new VoiceOption(VoiceCatalog.MING + 'UK_Charlotte', 'Charlotte', ['女', '英式', '平稳'])
      ];
    }
    if (k === 'zh') {
      return [
        new VoiceOption(VoiceCatalog.MING + '灵小雅', '小雅', ['女', '清亮', '播报']),
        new VoiceOption(VoiceCatalog.MING + '灵小棠', '小棠', ['女', '温和', '沉稳']),
        new VoiceOption(VoiceCatalog.MING + '灵小锋', '小锋', ['男', '温暖', '亲切']),
        new VoiceOption(VoiceCatalog.MING + '灵卓然', '卓然', ['男', '沉着', '清楚'])
      ];
    }
    if (k === 'ja' || k === 'ko' || k === 'de' || k === 'fr' || k === 'es') {
      return [
        new VoiceOption(VoiceCatalog.MING + 'US_Emma', 'Emma', ['女']),
        new VoiceOption(VoiceCatalog.MING + 'UK_George', 'George', ['男'])
      ];
    }
    return [];
  }

  static remote(language: string, config: AIConfig): VoiceOption[] {
    if (!config.hasVoices) return [];
    if (config.isLing) return VoiceCatalog.ming(language);
    return config.voices.map((v) => new VoiceOption(VoiceCatalog.CLOUD + v.id, v.id, v.gender.length > 0 ? [v.gender] : []));
  }

  static options(language: string, config: AIConfig): VoiceOption[] {
    return VoiceCatalog.remote(language, config).concat([VoiceCatalog.phone]);
  }

  static defaultId(language: string, config: AIConfig, speaks: boolean): string {
    if (speaks) {
      const r = VoiceCatalog.remote(language, config);
      if (r.length > 0) return r[0].id;
    }
    return VoiceCatalog.PHONE;
  }

  static chosen(voices: Map<string, string>, language: string, config: AIConfig, speaks: boolean, canClone: boolean = false): string {
    const fallback = VoiceCatalog.defaultId(language, config, speaks);
    const id = voices.get(VoiceCatalog.key(language));
    if (id === undefined) return fallback;
    if (id === VoiceCatalog.PHONE) return id;
    if (id === VoiceCatalog.CLONE) return canClone ? id : fallback;
    if (speaks && VoiceCatalog.remote(language, config).some((v: VoiceOption) => v.id === id)) return id;
    return fallback;
  }

  static sample(language: string): string {
    const k = VoiceCatalog.key(language);
    if (k === 'zh') return '谢谢大家。我们来看一下上线时间表，并确定谁负责麦克风测试。';
    if (k === 'ja') return '皆さん、ありがとうございます。発売スケジュールを確認しましょう。';
    if (k === 'ko') return '감사합니다. 출시 일정을 함께 확인해 보겠습니다.';
    if (k === 'es') return 'Gracias a todos. Revisemos el calendario de lanzamiento.';
    if (k === 'fr') return 'Merci à tous. Regardons ensemble le calendrier de lancement.';
    if (k === 'de') return 'Danke an alle. Schauen wir uns den Zeitplan für den Start an.';
    if (k === 'pt') return 'Obrigado a todos. Vamos ver o cronograma de lançamento.';
    return "Thanks everyone. Let's look at the launch timeline and decide who owns the microphone tests.";
  }
}
