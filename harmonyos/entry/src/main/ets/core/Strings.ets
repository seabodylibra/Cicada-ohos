/*
 * Upstream-compatible localization loader: parses Apple Localizable.strings, Android.strings,
 * and Localizable.stringsdict plural rules with Simplified Chinese keys as fallback.
 */

export class PluralRule {
  readonly format: string;
  readonly forms: Map<string, Map<string, string>>;

  constructor(format: string, forms: Map<string, Map<string, string>>) {
    this.format = format;
    this.forms = forms;
  }
}

export class Strings {
  private static table: Map<string, string> = new Map<string, string>();
  private static plurals: Map<string, PluralRule> = new Map<string, PluralRule>();
  private static _language: string = 'zh-Hans';

  static get language(): string {
    return Strings._language;
  }

  static load(ui: string, read: (path: string) => string | null): void {
    const head = ui.split(/[-_]/)[0].toLowerCase();
    Strings._language = (head === 'en' || head === 'ja' || head === 'ko') ? head : 'zh-Hans';
    const merged = new Map<string, string>();
    const names = ['Localizable.strings', 'Android.strings', 'HarmonyOS.strings'];
    for (let i = 0; i < names.length; i++) {
      const content = read(`${Strings._language}.lproj/${names[i]}`);
      if (content !== null) {
        const parsed = Strings.parse(content);
        parsed.forEach((v: string, k: string) => {
          merged.set(k, v);
        });
      }
    }
    Strings.table = merged;
    const dictText = read(`${Strings._language}.lproj/Localizable.stringsdict`);
    Strings.plurals = dictText !== null ? Strings.parsePlurals(dictText) : new Map<string, PluralRule>();
  }

  private static category(n: Object): string {
    if (Strings._language === 'en' && typeof n === 'number' && n === 1) {
      return 'one';
    }
    return 'other';
  }

  static L(key: string): string {
    const v = Strings.table.get(key);
    return v !== undefined && v.length > 0 ? v : key;
  }

  static LF(key: string, ...args: Object[]): string {
    const plural = Strings.plurals.get(key);
    const text = plural !== undefined ? plural.format : Strings.L(key);
    const out: string[] = [];
    let next = 0;
    let i = 0;
    while (i < text.length) {
      if (text.charAt(i) !== '%' || i + 1 >= text.length) {
        out.push(text.charAt(i));
        i++;
        continue;
      }
      let j = i + 1;
      let position: number = -1;
      const d = text.charCodeAt(j);
      if (d >= 0x31 && d <= 0x39 && j + 1 < text.length && text.charAt(j + 1) === '$') {
        position = d - 0x31;
        j += 2;
      }
      const getArg = (): Object => {
        const idx = position >= 0 ? position : next++;
        return idx >= 0 && idx < args.length ? args[idx] : '';
      };

      if (text.startsWith('#@', j) && plural !== undefined) {
        const end = text.indexOf('@', j + 2);
        if (end > 0) {
          const n = getArg();
          const varName = text.substring(j + 2, end);
          const forms = plural.forms.get(varName);
          let form = '';
          if (forms !== undefined) {
            const cat = Strings.category(n);
            const matched = forms.get(cat) ?? forms.get('other');
            if (matched !== undefined) {
              form = matched;
            }
          }
          const numStr = String(n);
          out.push(form.replace(/%lld|%ld|%d/g, numStr));
          i = end + 1;
          continue;
        }
      }

      const specs = ['@', 'lld', 'ld', 'd'];
      let matchedSpec = '';
      for (let s = 0; s < specs.length; s++) {
        if (text.startsWith(specs[s], j)) {
          matchedSpec = specs[s];
          break;
        }
      }
      if (matchedSpec.length > 0) {
        out.push(String(getArg()));
        i = j + matchedSpec.length;
        continue;
      }
      out.push(text.charAt(i));
      i++;
    }
    return out.join('');
  }

  static parse(text: string): Map<string, string> {
    const result = new Map<string, string>();
    let i = 0;
    const readString = (): string | null => {
      while (i < text.length) {
        if (text.charAt(i) === '"') {
          break;
        }
        if (text.startsWith('/*', i)) {
          const end = text.indexOf('*/', i + 2);
          i = end < 0 ? text.length : end + 2;
          continue;
        }
        if (text.startsWith('//', i)) {
          const end = text.indexOf('\n', i);
          i = end < 0 ? text.length : end + 1;
          continue;
        }
        i++;
      }
      if (i >= text.length) {
        return null;
      }
      i++;
      const out: string[] = [];
      while (i < text.length && text.charAt(i) !== '"') {
        if (text.charAt(i) === '\\' && i + 1 < text.length) {
          i++;
          const esc = text.charAt(i);
          out.push(esc === 'n' ? '\n' : esc === 't' ? '\t' : esc);
        } else {
          out.push(text.charAt(i));
        }
        i++;
      }
      i++;
      return out.join('');
    };

    while (true) {
      const k = readString();
      if (k === null) {
        break;
      }
      const v = readString();
      if (v === null) {
        break;
      }
      result.set(k, v);
    }
    return result;
  }

  static parsePlurals(xml: string): Map<string, PluralRule> {
    let i = 0;
    const nextTag = (): string | null => {
      while (true) {
        const a = xml.indexOf('<', i);
        if (a < 0) {
          return null;
        }
        const e = xml.indexOf('>', a);
        if (e < 0) {
          return null;
        }
        i = e + 1;
        const t = xml.substring(a + 1, e).trim();
        if (!t.startsWith('?') && !t.startsWith('!')) {
          return t;
        }
      }
    };

    const readText = (close: string): string => {
      const e = xml.indexOf(close, i);
      const stop = e < 0 ? xml.length : e;
      const raw = xml.substring(i, stop);
      i = Math.min(xml.length, stop + close.length);
      return raw
        .replace(/&lt;/g, '<')
        .replace(/&gt;/g, '>')
        .replace(/&quot;/g, '"')
        .replace(/&apos;/g, "'")
        .replace(/&amp;/g, '&');
    };

    const readStringMap = (): Map<string, string> => {
      const m = new Map<string, string>();
      while (true) {
        const t = nextTag();
        if (t === null || t === '/dict') {
          return m;
        }
        if (t !== 'key') {
          continue;
        }
        const k = readText('</key>');
        const vt = nextTag();
        if (vt === 'string') {
          m.set(k, readText('</string>'));
        } else if (vt === 'string/') {
          m.set(k, '');
        } else if (vt === 'dict') {
          readStringMap();
        }
      }
    };

    const readRuleEntry = (): PluralRule | null => {
      let format = '';
      const forms = new Map<string, Map<string, string>>();
      while (true) {
        const t = nextTag();
        if (t === null || t === '/dict') {
          break;
        }
        if (t !== 'key') {
          continue;
        }
        const k = readText('</key>');
        const vt = nextTag();
        if (vt === 'string') {
          const val = readText('</string>');
          if (k === 'NSStringLocalizedFormatKey') {
            format = val;
          }
        } else if (vt === 'dict') {
          forms.set(k, readStringMap());
        }
      }
      return format.length > 0 ? new PluralRule(format, forms) : null;
    };

    while (true) {
      const t = nextTag();
      if (t === null) {
        return new Map<string, PluralRule>();
      }
      if (t === 'dict') {
        break;
      }
    }

    const result = new Map<string, PluralRule>();
    while (true) {
      const t = nextTag();
      if (t === null || t === '/dict') {
        break;
      }
      if (t !== 'key') {
        continue;
      }
      const key = readText('</key>');
      const vt = nextTag();
      if (vt === 'dict') {
        const rule = readRuleEntry();
        if (rule !== null) {
          result.set(key, rule);
        }
      }
    }
    return result;
  }
}
