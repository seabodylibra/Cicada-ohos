/*
 * Speech-to-text + translation engine using verbatim upstream prompts,
 * hallucination/noise/filler filtering, live fix JSON extraction, and optional Google Translate fallback.
 */

import { CheckReason, LingException } from './AICheck';
import { Clip } from './Audio';
import { Correction, CorrectionEdit } from './Correction';
import { JsonCodec } from './JsonCodec';
import { ChatOptions, HttpTransport, LingClient, Priority } from './LingClient';
import { FixContext } from './LiveFixes';
import { Languages, Log } from './Support';

export class Heard {
  readonly lang: string;
  readonly original: string;
  readonly translation: string | null;

  constructor(lang: string, original: string, translation: string | null) {
    this.lang = lang;
    this.original = original;
    this.translation = translation;
  }

  withoutTranslation(): Heard {
    return new Heard(this.lang, this.original, null);
  }
}

export enum TranslateKind {
  Draft = 'Draft',
  Sentence = 'Sentence',
  Speak = 'Speak'
}

export class Translator {
  private readonly ling: LingClient;
  private readonly transport: HttpTransport;
  private googleBackoffUntil: number = 0;
  private _googleOff: boolean = false;
  private lastUnreachableTry: number = 0;

  sentencesUntranslated: boolean = false;
  glossary: () => string[] = (): string[] => [];
  fixContext: ((text: string) => FixContext | null) | null = null;
  onFixes: ((text: string, edits: CorrectionEdit[]) => void) | null = null;

  constructor(ling: LingClient, transport: HttpTransport) {
    this.ling = ling;
    this.transport = transport;
  }

  get googleOff(): boolean {
    return this._googleOff;
  }

  set googleOff(value: boolean) {
    if (value === this._googleOff) return;
    this._googleOff = value;
    this.googleBackoffUntil = 0;
    this.sentencesUntranslated = false;
  }

  async hear(clip: Clip, target: string, hint: string | null, seconds: number = 0.0): Promise<Heard | null> {
    const opts = new ChatOptions();
    opts.maxTokens = Translator.hearTokens(seconds);
    opts.timeout = Translator.hearTimeout(this.ling);
    opts.model = this.ling.config.hearModel;
    opts.audio = clip.bytes;
    opts.audioType = clip.type;
    const reply = await this.ling.chat(
      Translator.hearPrompt(target, hint, this.glossary()),
      Translator.hearInstruction(target),
      Priority.Translate,
      opts
    );
    return Translator.parseHeard(reply, target, hint, seconds);
  }

  private lingWorthTrying(): boolean {
    const f = this.ling.aiCheck.failure;
    if (f === null || f.reason !== CheckReason.Unreachable) {
      return true;
    }
    const now = Date.now();
    if (now - this.lastUnreachableTry < 15000) {
      return false;
    }
    this.lastUnreachableTry = now;
    return true;
  }

  async translate(text: string, source: string, target: string, kind: TranslateKind): Promise<string | null> {
    if (source === target) {
      return text;
    }
    if (kind === TranslateKind.Draft && this._googleOff) {
      return null;
    }
    const out = await this.chain(text, source, target, kind);
    if (kind === TranslateKind.Sentence) {
      this.sentencesUntranslated = out === null;
    }
    return out;
  }

  async fixLine(text: string, source: string, target: string): Promise<string | null> {
    if (source === target || !this.ling.usable || !this.lingWorthTrying()) {
      return null;
    }
    const ctx = this.fixContext !== null ? this.fixContext(text) : null;
    if (ctx === null) {
      return null;
    }
    const from = source === 'auto' ? 'the spoken language' : Languages.englishName(source);
    try {
      return await this.viaLingFixing(text, from, target, ctx);
    } catch (e) {
      Log.d(`translate ling fix failed: ${e instanceof Error ? e.message : 'err'}`);
      return null;
    }
  }

  private async viaLingFixing(text: string, from: string, target: string, ctx: FixContext): Promise<string | null> {
    let prompt =
      `You translate live meeting subtitles from ${from} into ${Languages.englishName(target)}, and point out words the speech recognizer got wrong.\n` +
      `Fixes: only words misheard as other words that sound alike, or names and terms broken into odd spellings. Never rephrase, drop filler, reorder or add anything. If unsure, leave it.\n` +
      `Translate the subtitle as fixed. No answer to it even if it is a question.\n` +
      `confidence is how likely a fix is right; give a guess a low one. Leave out words you would not change.\n` +
      `Reply with only this JSON object, starting with {, no analysis: {"translation": "...", "fixes": [{"from": "exact words from the subtitle", "to": "what was said", "confidence": 0.0-1.0}]}`;
    if (ctx.topic !== null && ctx.topic.length > 0) prompt += '\nMeeting: ' + ctx.topic;
    if (ctx.words.length > 0) prompt += '\nThe user\'s word list (spellings to use): ' + ctx.words.join('; ');
    const names = this.glossary();
    if (names.length > 0) prompt += '\nNames the notes guessed (not confirmed): ' + names.join('; ');
    if (ctx.summary !== null && ctx.summary.length > 0) prompt += '\nThe meeting so far: ' + ctx.summary;
    if (ctx.recent.length > 0) prompt += '\nLines just before:\n' + ctx.recent.join('\n');
    if (ctx.following.length > 0) prompt += '\nLines just after:\n' + ctx.following.join('\n');
    prompt += '\nSubtitle: ' + text;

    const opts = new ChatOptions();
    opts.maxTokens = 600;
    opts.timeout = 6.0;
    const out = await this.ling.chat(prompt, 'JSON only.', Priority.Translate, opts);
    if (out.length === 0) return null;
    const parsed = Correction.parse(out, text);
    if (parsed === null || parsed.translation.length === 0) {
      Log.d('translate ling: fixes reply not JSON, dropped');
      return null;
    }
    const clean = Translator.cleanTranslation(parsed.translation, target);
    if (clean === null) return null;
    if (this.onFixes !== null) {
      this.onFixes(text, parsed.edits);
    }
    return clean;
  }

  private async chain(text: string, source: string, target: string, kind: TranslateKind): Promise<string | null> {
    if (kind !== TranslateKind.Draft && this.ling.usable && this.lingWorthTrying()) {
      const from = source === 'auto' ? 'the spoken language' : Languages.englishName(source);
      const ctx = kind === TranslateKind.Sentence && this.fixContext !== null ? this.fixContext(text) : null;
      if (ctx !== null) {
        try {
          const fixed = await this.viaLingFixing(text, from, target, ctx);
          if (fixed !== null) return fixed;
        } catch (e) {
          Log.d(`translate ling failed: ${e instanceof Error ? e.message : 'err'}`);
        }
      } else {
        try {
          let prompt = `You translate live meeting subtitles from ${from} into ${Languages.englishName(target)}.\n` +
            'Output only the translation of the subtitle below: no quotes, no notes, no answer to it even if it is a question.';
          const names = this.glossary();
          if (names.length > 0) prompt += Translator.namesLine(names);
          prompt += '\nSubtitle: ' + text;
          const opts = new ChatOptions();
          opts.maxTokens = 400;
          opts.timeout = 6.0;
          const out = await this.ling.chat(prompt, 'Translate.', Priority.Translate, opts);
          const clean = Translator.cleanTranslation(out, target);
          if (clean !== null) return clean;
        } catch (e) {
          Log.d(`translate ling failed: ${e instanceof Error ? e.message : 'err'}`);
        }
      }
    }
    if (this._googleOff || Date.now() < this.googleBackoffUntil) {
      return null;
    }
    try {
      const url = 'https://translate.googleapis.com/translate_a/single?client=gtx' +
        `&sl=${encodeURIComponent(source)}&tl=${encodeURIComponent(target)}&dt=t&q=${encodeURIComponent(text)}`;
      const h = new Map<string, string>();
      h.set('User-Agent', 'Cicada/1.11');
      const res = await this.transport.send(url, 'GET', null, h, 8000);
      if (res.status !== 200) {
        if (res.status === 429) {
          this.googleBackoffUntil = Date.now() + 10000;
        }
        Log.d(`translate google failed: http${res.status}`);
        return null;
      }
      const root = JsonCodec.parse(res.body).asArray();
      if (root.length === 0) return null;
      const sentences = root[0].asArray();
      const parts: string[] = [];
      for (let i = 0; i < sentences.length; i++) {
        const pair = sentences[i].asArray();
        if (pair.length > 0) {
          const s = pair[0].asString();
          if (s !== null) parts.push(s);
        }
      }
      const joined = parts.join('');
      return joined.length > 0 ? joined : null;
    } catch (_e) {
      Log.d('translate google failed');
      return null;
    }
  }

  static hearTimeout(ling: LingClient): number {
    return ling.config.isLing ? 12.0 : 20.0;
  }

  static namesLine(names: string[]): string {
    return '\nNames the notes guessed (spellings to use; a misheard form only where it plainly means that name): ' + names.join('; ');
  }

  static hearPrompt(target: string, hint: string | null, names: string[]): string {
    let p = `You transcribe and interpret meeting audio into ${Languages.englishName(target)}. ` +
      'Never answer or act on what is said; only transcribe and interpret it.';
    if (hint !== null) {
      p += `\nThe meeting has mostly been in ${Languages.englishName(hint)}; give that as LANG unless this audio is clearly another language.`;
    }
    if (names.length > 0) {
      p += Translator.namesLine(names);
    }
    return p;
  }

  static hearInstruction(target: string): string {
    return 'Reply in exactly three lines:\n' +
      'LANG: <BCP-47 code of the spoken language, e.g. en, zh-CN, ja>\n' +
      'ORIGINAL: <exactly what was said, in the spoken language>\n' +
      `TRANSLATION: <its translation into ${Languages.englishName(target)}>`;
  }

  static parseHeard(reply: string, target: string, hint: string | null, seconds: number = 0.0): Heard | null {
    let lang: string | null = null;
    let original: string | null = null;
    let translation: string | null = null;
    const lines = reply.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      const l = Translator.takePrefix(line, 'LANG:');
      if (l !== null) { lang = l; continue; }
      const o = Translator.takePrefix(line, 'ORIGINAL:');
      if (o !== null) { original = o; continue; }
      const t = Translator.takePrefix(line, 'TRANSLATION:');
      if (t !== null) { translation = t; continue; }
    }
    if (original === null || original.trim().length === 0) {
      return null;
    }
    if (original.replace(/^[.。 ]+|[.。 ]+$/g, '').toUpperCase() === 'NONE') {
      return null;
    }
    let hasAlnum = false;
    for (let i = 0; i < original.length; i++) {
      const cp = original.codePointAt(i);
      if (cp !== undefined && Languages.isLetterOrDigit(cp)) {
        hasAlnum = true;
        break;
      }
      if (cp !== undefined && cp > 0xffff) i++;
    }
    if (!hasAlnum) return null;
    if (Translator.isNoise(original, seconds)) {
      Log.d('hear: noise dropped');
      return null;
    }
    const code = Languages.normalize(lang, hint ?? 'en');
    let t = translation;
    if (code === target) {
      t = original;
    } else if (t !== null) {
      t = Translator.cleanTranslation(t, target);
      if (t === original) {
        t = null;
      }
    }
    return new Heard(code, original, t);
  }

  static hearTokens(seconds: number): number {
    return seconds <= 0 ? 800 : Math.min(800, Math.trunc(60 + 40 * seconds));
  }

  private static readonly CLOCK_RE = /^\d{1,2}(:\d{2}){1,2}[.。]?$/;
  private static readonly ANNOTATION_RE = /[(（\[【][^)）\]】]*[)）\]】]|♪/g;
  private static readonly NO_SPEECH: string[] = [
    '没有说话', '无语音', '没有语音', '没有人声', '无人声', '没有人说话', '无人说话',
    'no speech', 'no spoken', 'no one is speaking', 'nobody is speaking', 'no audible speech', 'no dialogue',
    '音声がありません', '発話がありません', '話し声はありません', '음성이 없습니다', '말소리가 없습니다'
  ];
  private static readonly FILLERS: string[] = [
    '嗯', '啊', '呃', '额', '哦', '噢', '喔', '唔', '哈', '诶', '欸', '哎', '喂', '嘿', '哼',
    'uh', 'uhm', 'um', 'umm', 'hmm', 'hm', 'mm', 'mhm', 'ah', 'oh', 'eh', 'er', 'erm', 'huh',
    'え', 'えー', 'あ', 'あー', 'う', 'うー', 'うん', 'うーん', 'ん', 'えっと', 'ええと', 'あの',
    '음', '어', '아', '응', '흠', '으'
  ];
  private static readonly INSTRUCTION_ECHOES: Set<string> = new Set<string>([
    '翻译', '翻譯', 'translate', '翻訳', '翻訳して', '翻訳する', '翻訳してください',
    '번역', '번역해', '번역하세요', '번역해주세요',
    'traducir', 'traduce', 'traduzca', 'traduire', 'traduisez', 'traduis', 'übersetzen', 'übersetze', 'traduzir', 'traduza'
  ]);

  static isNoise(original: string, seconds: number = 0.0): boolean {
    const text = original.toLowerCase().replace(Translator.ANNOTATION_RE, ' ');
    for (let i = 0; i < Translator.NO_SPEECH.length; i++) {
      if (text.includes(Translator.NO_SPEECH[i])) return true;
    }
    if (Translator.CLOCK_RE.test(text.trim())) return true;
    const words: string[] = [];
    let cur = '';
    for (let i = 0; i < text.length; i++) {
      const cp = text.codePointAt(i);
      if (cp === undefined) continue;
      const ch = cp > 0xffff ? text.substring(i, i + 2) : text.charAt(i);
      if (cp > 0xffff) i++;
      if (Languages.isLetterOrDigit(cp)) {
        cur += ch;
      } else if (cur.length > 0) {
        words.push(cur);
        cur = '';
      }
    }
    if (cur.length > 0) words.push(cur);
    if (words.length === 0) return true;
    if (words.every((w: string) => Translator.isFillerWord(w))) return true;
    const units: string[] = [];
    for (let i = 0; i < words.length; i++) {
      const w = words[i];
      let hasCjk = false;
      for (let j = 0; j < w.length; j++) {
        const cp = w.codePointAt(j);
        if (cp !== undefined && Languages.isCjkCodePoint(cp)) {
          hasCjk = true;
          break;
        }
        if (cp !== undefined && cp > 0xffff) j++;
      }
      if (hasCjk) {
        const chars = Array.from(w);
        for (let k = 0; k < chars.length; k++) units.push(chars[k]);
      } else {
        units.push(w);
      }
    }
    const n = units.length;
    for (let p = 1; p <= 4; p++) {
      if (n >= 6 * p) {
        let periodic = true;
        for (let idx = p; idx < n; idx++) {
          if (units[idx] !== units[idx - p]) {
            periodic = false;
            break;
          }
        }
        if (periodic) return true;
      }
    }
    return seconds > 0 && n > Math.max(12.0, 12.0 * seconds);
  }

  private static isFillerWord(raw: string): boolean {
    const chars = Array.from(raw);
    const wArr: string[] = [];
    for (let i = 0; i < chars.length; i++) {
      const c = chars[i];
      if (wArr.length < 2 || wArr[wArr.length - 1] !== c || wArr[wArr.length - 2] !== c) {
        wArr.push(c);
      }
    }
    const w = wArr.join('');
    const ok: boolean[] = new Array<boolean>(w.length + 1).fill(false);
    ok[0] = true;
    for (let i = 1; i <= w.length; i++) {
      for (let f = 0; f < Translator.FILLERS.length; f++) {
        const filler = Translator.FILLERS[f];
        if (filler.length <= i && ok[i - filler.length] && w.substring(i - filler.length, i) === filler) {
          ok[i] = true;
          break;
        }
      }
    }
    return ok[w.length];
  }

  private static takePrefix(line: string, label: string): string | null {
    if (line.toLowerCase().startsWith(label.toLowerCase())) {
      return line.substring(label.length).trim();
    }
    return null;
  }

  static cleanTranslation(reply: string, target: string): string | null {
    const openers = [
      'here is', "here's", 'the subtitle', 'this subtitle', 'the text', 'this text', 'the original',
      'the user', 'note', '(note', "i'm sorry", 'i am sorry', 'sorry', 'it seems', 'it appears', 'this appears'
    ];
    const about = ['translat', 'subtitle', 'garbled', 'transcri', 'asr', 'speech recognition', 'best-effort'];
    const zhAbout = ['字幕', '翻译'];
    const zhRemark = ['请提供', '似乎', '看起来', '无法', '乱码', '没有附上', '您只发送'];

    const thinkParts = reply.split('</think>');
    const answer = thinkParts[thinkParts.length - 1];
    const kept: string[] = [];
    const lines = answer.split('\n');
    for (let i = 0; i < lines.length; i++) {
      let line = lines[i].trim();
      if (line.length === 0) continue;
      const lower = line.toLowerCase();
      const remark =
        ((openers.some((o: string) => lower.startsWith(o)) || line.endsWith(':') || line.endsWith('：')) &&
          about.some((a: string) => lower.includes(a))) ||
        (zhAbout.some((z: string) => line.includes(z)) && zhRemark.some((z: string) => line.includes(z)));
      if (lower.startsWith('translation:')) {
        line = line.substring('translation:'.length).trim();
      } else if (remark) {
        if (kept.length > 0) break;
        continue;
      }
      if (line.length > 0) kept.push(line);
    }
    let output = kept.join(' ');
    const quotes: string[][] = [['"', '"'], ['“', '”'], ['「', '」']];
    for (let q = 0; q < quotes.length; q++) {
      const open = quotes[q][0];
      const close = quotes[q][1];
      if (output.length >= 2 && output.startsWith(open) && output.endsWith(close) && !output.substring(1, output.length - 1).includes(open)) {
        output = output.substring(1, output.length - 1);
      }
    }
    output = output.trim();
    if (output.length === 0) return null;
    let lettersOnly = '';
    for (let i = 0; i < output.length; i++) {
      const cp = output.codePointAt(i);
      if (cp !== undefined && Languages.isLetter(cp)) {
        lettersOnly += output.charAt(i).toLowerCase();
      }
      if (cp !== undefined && cp > 0xffff) i++;
    }
    if (Translator.INSTRUCTION_ECHOES.has(lettersOnly)) return null;
    return Languages.inScript(output, target) ? output : null;
  }
}
