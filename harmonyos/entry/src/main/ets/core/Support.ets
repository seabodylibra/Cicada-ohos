/*
 * Core language utilities, ISO-8601 formatter, UTF-8/Base64 pure-ArkTS codecs,
 * and secret-scrubbing log ring buffer.
 */

export class Lang {
  readonly name: string;
  readonly code: string;

  constructor(name: string, code: string) {
    this.name = name;
    this.code = code;
  }
}

export class Iso8601 {
  static write(epochMs: number): string {
    const d = new Date(Math.floor(epochMs / 1000) * 1000);
    const yyyy = String(d.getUTCFullYear()).padStart(4, '0');
    const mm = String(d.getUTCMonth() + 1).padStart(2, '0');
    const dd = String(d.getUTCDate()).padStart(2, '0');
    const hh = String(d.getUTCHours()).padStart(2, '0');
    const mi = String(d.getUTCMinutes()).padStart(2, '0');
    const ss = String(d.getUTCSeconds()).padStart(2, '0');
    return `${yyyy}-${mm}-${dd}T${hh}:${mi}:${ss}Z`;
  }

  static read(text: string | null): number | null {
    if (!text || text.trim().length === 0) {
      return null;
    }
    const ms = Date.parse(text.trim());
    return Number.isNaN(ms) ? null : ms;
  }
}

export class Log {
  private static readonly MAX_ENTRIES = 500;
  private static entries: string[] = [];
  static sink: ((line: string) => void) | null = null;

  static d(message: string): void {
    const scrubbed = Log.scrub(message);
    const now = new Date();
    const hh = String(now.getHours()).padStart(2, '0');
    const mm = String(now.getMinutes()).padStart(2, '0');
    const ss = String(now.getSeconds()).padStart(2, '0');
    const ms = String(now.getMilliseconds()).padStart(3, '0');
    const line = `${hh}:${mm}:${ss}.${ms} ${scrubbed}`;
    Log.entries.push(line);
    if (Log.entries.length > Log.MAX_ENTRIES) {
      Log.entries.shift();
    }
    if (Log.sink) {
      Log.sink(line);
    }
  }

  static recent(limit: number = 100): string[] {
    if (Log.entries.length <= limit) {
      return Log.entries.slice();
    }
    return Log.entries.slice(Log.entries.length - limit);
  }

  static clear(): void {
    Log.entries = [];
  }

  static scrub(text: string): string {
    return text
      .replace(/Bearer\s+[A-Za-z0-9._\-]+/gi, 'Bearer [REDACTED]')
      .replace(/sk-[A-Za-z0-9._\-]{6,}/g, 'sk-[REDACTED]');
  }
}

export class Utf8Codec {
  static encode(str: string): Uint8Array {
    const bytes: number[] = [];
    for (let i = 0; i < str.length; i++) {
      let cp = str.charCodeAt(i);
      if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < str.length) {
        const lo = str.charCodeAt(i + 1);
        if (lo >= 0xdc00 && lo <= 0xdfff) {
          cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
          i++;
        }
      }
      if (cp < 0x80) {
        bytes.push(cp);
      } else if (cp < 0x800) {
        bytes.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f));
      } else if (cp < 0x10000) {
        bytes.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      } else {
        bytes.push(
          0xf0 | (cp >> 18),
          0x80 | ((cp >> 12) & 0x3f),
          0x80 | ((cp >> 6) & 0x3f),
          0x80 | (cp & 0x3f)
        );
      }
    }
    return new Uint8Array(bytes);
  }

  static decode(bytes: Uint8Array): string {
    const out: string[] = [];
    let i = 0;
    while (i < bytes.length) {
      const b0 = bytes[i++];
      if (b0 < 0x80) {
        out.push(String.fromCharCode(b0));
      } else if ((b0 & 0xe0) === 0xc0 && i < bytes.length) {
        const b1 = bytes[i++];
        const cp = ((b0 & 0x1f) << 6) | (b1 & 0x3f);
        out.push(String.fromCharCode(cp));
      } else if ((b0 & 0xf0) === 0xe0 && i + 1 < bytes.length) {
        const b1 = bytes[i++];
        const b2 = bytes[i++];
        const cp = ((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f);
        out.push(String.fromCharCode(cp));
      } else if ((b0 & 0xf8) === 0xf0 && i + 2 < bytes.length) {
        const b1 = bytes[i++];
        const b2 = bytes[i++];
        const b3 = bytes[i++];
        let cp = ((b0 & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
        cp -= 0x10000;
        out.push(String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff)));
      }
    }
    return out.join('');
  }
}

export class Base64Codec {
  private static readonly CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

  static platformEncode: ((bytes: Uint8Array) => string) | null = null;

  static encode(bytes: Uint8Array): string {
    if (bytes.length >= 1024 && Base64Codec.platformEncode !== null) {
      try {
        return Base64Codec.platformEncode(bytes);
      } catch (_e) {}
    }
    const out: string[] = [];
    const len = bytes.length;
    for (let i = 0; i < len; i += 3) {
      const b0 = bytes[i];
      const b1 = i + 1 < len ? bytes[i + 1] : 0;
      const b2 = i + 2 < len ? bytes[i + 2] : 0;
      const triple = (b0 << 16) | (b1 << 8) | b2;
      out.push(Base64Codec.CHARS.charAt((triple >> 18) & 0x3f));
      out.push(Base64Codec.CHARS.charAt((triple >> 12) & 0x3f));
      out.push(i + 1 < len ? Base64Codec.CHARS.charAt((triple >> 6) & 0x3f) : '=');
      out.push(i + 2 < len ? Base64Codec.CHARS.charAt(triple & 0x3f) : '=');
    }
    return out.join('');
  }

  static decode(b64: string): Uint8Array {
    const clean = b64.replace(/[^A-Za-z0-9+/=]/g, '');
    const out: number[] = [];
    for (let i = 0; i < clean.length; i += 4) {
      const c0 = Base64Codec.CHARS.indexOf(clean.charAt(i));
      const c1 = Base64Codec.CHARS.indexOf(clean.charAt(i + 1));
      const ch2 = clean.charAt(i + 2);
      const ch3 = clean.charAt(i + 3);
      const c2 = ch2 === '=' || ch2 === '' ? -1 : Base64Codec.CHARS.indexOf(ch2);
      const c3 = ch3 === '=' || ch3 === '' ? -1 : Base64Codec.CHARS.indexOf(ch3);
      if (c0 < 0 || c1 < 0) {
        break;
      }
      out.push((c0 << 2) | (c1 >> 4));
      if (c2 >= 0) {
        out.push(((c1 & 0x0f) << 4) | (c2 >> 2));
      }
      if (c2 >= 0 && c3 >= 0) {
        out.push(((c2 & 0x03) << 6) | c3);
      }
    }
    return new Uint8Array(out);
  }
}

export class Languages {
  static readonly sources: Lang[] = [
    new Lang('English', 'en'),
    new Lang('日本語', 'ja'),
    new Lang('中文', 'zh-CN'),
    new Lang('한국어', 'ko'),
    new Lang('Español', 'es'),
    new Lang('Français', 'fr'),
    new Lang('Deutsch', 'de'),
    new Lang('Português', 'pt')
  ];

  static readonly targets: Lang[] = [
    new Lang('简体中文', 'zh-CN'),
    new Lang('繁體中文', 'zh-TW'),
    new Lang('English', 'en'),
    new Lang('日本語', 'ja'),
    new Lang('한국어', 'ko'),
    new Lang('Español', 'es'),
    new Lang('Français', 'fr'),
    new Lang('Deutsch', 'de'),
    new Lang('Português', 'pt')
  ];

  private static readonly ENGLISH_NAMES: Map<string, string> = new Map<string, string>([
    ['zh-CN', 'Simplified Chinese'],
    ['zh-TW', 'Traditional Chinese'],
    ['zh', 'Chinese'],
    ['en', 'English'],
    ['ja', 'Japanese'],
    ['ko', 'Korean'],
    ['es', 'Spanish'],
    ['fr', 'French'],
    ['de', 'German'],
    ['pt', 'Portuguese'],
    ['ru', 'Russian'],
    ['it', 'Italian'],
    ['ar', 'Arabic'],
    ['hi', 'Hindi'],
    ['vi', 'Vietnamese'],
    ['th', 'Thai']
  ]);

  static englishName(code: string): string {
    const direct = Languages.ENGLISH_NAMES.get(code);
    if (direct !== undefined) {
      return direct;
    }
    const head = code.split('-')[0].toLowerCase();
    const byHead = Languages.ENGLISH_NAMES.get(head);
    return byHead !== undefined ? byHead : code;
  }

  static targetDisplayName(code: string): string {
    for (let i = 0; i < Languages.targets.length; i++) {
      if (Languages.targets[i].code === code) {
        return Languages.targets[i].name;
      }
    }
    return Languages.englishName(code);
  }

  static fromSystem(tag: string): string {
    const parts = tag.split(/[-_]/);
    if (parts.length === 0 || parts[0].toLowerCase() !== 'zh') {
      return parts.length > 0 && parts[0].length > 0 ? parts[0].toLowerCase() : 'zh-CN';
    }
    for (let i = 1; i < parts.length; i++) {
      if (parts[i] === 'Hant') {
        return 'zh-TW';
      }
      if (parts[i] === 'Hans') {
        return 'zh-CN';
      }
    }
    for (let i = 1; i < parts.length; i++) {
      const p = parts[i].toUpperCase();
      if (p === 'TW' || p === 'HK' || p === 'MO') {
        return 'zh-TW';
      }
    }
    return 'zh-CN';
  }

  static myLanguage(prefs: string[]): string {
    for (let i = 0; i < prefs.length; i++) {
      if (prefs[i].toLowerCase().startsWith('zh')) {
        return Languages.fromSystem(prefs[i]);
      }
    }
    return Languages.fromSystem(prefs.length > 0 ? prefs[0] : 'zh-Hans');
  }

  static followSystemTarget(source: string | null, prefs: string[]): string {
    const mine = Languages.myLanguage(prefs);
    if (source === null || source !== mine) {
      return mine;
    }
    for (let i = 0; i < prefs.length; i++) {
      const c = Languages.fromSystem(prefs[i]);
      if (c !== mine) {
        return c;
      }
    }
    return mine.startsWith('zh') ? 'en' : 'zh-CN';
  }

  static normalize(reported: string | null, fallback: string): string {
    if (!reported || reported.trim().length === 0) {
      return fallback;
    }
    const r = reported.trim().replace(/^[.`"]+|[.`"]+$/g, '');
    const head = r.split(/[-_]/)[0].toLowerCase();
    if (head === 'zh' || head === 'cmn' || head === 'yue') {
      const upper = r.toUpperCase();
      return (upper.includes('TW') || upper.includes('HANT')) ? 'zh-TW' : 'zh-CN';
    }
    return (head.length === 2 || head.length === 3) ? head : fallback;
  }

  static isCjkCodePoint(cp: number): boolean {
    return (cp >= 0x3040 && cp <= 0x9fff) || (cp >= 0xac00 && cp <= 0xd7af);
  }

  static isIdeographic(cp: number): boolean {
    return (cp >= 0x3400 && cp <= 0x4dbf) || (cp >= 0x4e00 && cp <= 0x9fff) || (cp >= 0xf900 && cp <= 0xfaff);
  }

  static isLetter(cp: number): boolean {
    if ((cp >= 0x41 && cp <= 0x5a) || (cp >= 0x61 && cp <= 0x7a)) {
      return true;
    }
    if (cp >= 0xc0 && cp <= 0x024f && cp !== 0xd7 && cp !== 0xf7) {
      return true;
    }
    if (cp >= 0x0400 && cp <= 0x04ff) {
      return true;
    }
    if (Languages.isCjkCodePoint(cp) || Languages.isIdeographic(cp)) {
      return true;
    }
    return false;
  }

  static isLetterOrDigit(cp: number): boolean {
    if (cp >= 0x30 && cp <= 0x39) {
      return true;
    }
    return Languages.isLetter(cp);
  }

  private static countLettersAndCjk(text: string): number[] {
    let letters = 0;
    let cjk = 0;
    for (let i = 0; i < text.length; i++) {
      const cp = text.codePointAt(i);
      if (cp === undefined) {
        continue;
      }
      if (cp > 0xffff) {
        i++;
      }
      if (Languages.isLetter(cp)) {
        letters++;
        if (Languages.isCjkCodePoint(cp)) {
          cjk++;
        }
      }
    }
    return [letters, cjk];
  }

  static inScript(text: string, target: string): boolean {
    const counts = Languages.countLettersAndCjk(text);
    const letters = counts[0];
    const cjk = counts[1];
    if (letters === 0) {
      return true;
    }
    const wantsCjk = target.startsWith('zh') || target.startsWith('ja') || target.startsWith('ko');
    return wantsCjk ? cjk > 0 : cjk * 2 <= letters;
  }

  static writtenIn(text: string, englishLanguage: string): boolean {
    const counts = Languages.countLettersAndCjk(text);
    const letters = counts[0];
    const cjk = counts[1];
    if (letters === 0) {
      return true;
    }
    const wantsCjk = englishLanguage.includes('Chinese') || englishLanguage.includes('Japanese') || englishLanguage.includes('Korean');
    return wantsCjk ? cjk * 5 >= letters : cjk * 2 < letters;
  }

  static clock(t: number): string {
    const s = Math.floor(Math.max(0, t));
    if (s >= 3600) {
      const h = Math.floor(s / 3600);
      const m = String(Math.floor((s / 60) % 60)).padStart(2, '0');
      const sec = String(s % 60).padStart(2, '0');
      return `${h}:${m}:${sec}`;
    }
    const m = String(Math.floor(s / 60)).padStart(2, '0');
    const sec = String(s % 60).padStart(2, '0');
    return `${m}:${sec}`;
  }

  static same(a: string, b: string): boolean {
    if (a.toLowerCase() === b.toLowerCase()) {
      return true;
    }
    const x = a.split('-')[0].toLowerCase();
    const y = b.split('-')[0].toLowerCase();
    return x === y && (!a.includes('-') || !b.includes('-'));
  }

  static isCjkLanguage(code: string): boolean {
    return code.startsWith('zh') || code.startsWith('ja') || code.startsWith('ko');
  }
}
