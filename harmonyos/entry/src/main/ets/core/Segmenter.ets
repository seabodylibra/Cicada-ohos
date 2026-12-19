/*
 * Faithful port of Cicada's speech segmenter, adaptive VoiceGate, rumble/steady-noise rejection,
 * voiced zero-crossing short-word detector, and PressSpeech hold-to-talk validator.
 */

import { SAMPLE_RATE } from './Audio';

export class Segment {
  readonly index: number;
  readonly start: number;
  readonly samples: Int16Array;

  constructor(index: number, start: number, samples: Int16Array) {
    this.index = index;
    this.start = start;
    this.samples = samples;
  }

  get seconds(): number {
    return this.samples.length / SAMPLE_RATE;
  }
}

export class VoiceGate {
  static readonly FIXED = 0.01;
  static readonly LOWEST = 0.0015;

  private quietest: number[] = [];
  private second: number = Number.POSITIVE_INFINITY;
  private elapsed: number = 0.0;

  private cachedThreshold: number = 0.004;

  get threshold(): number {
    return this.cachedThreshold;
  }

  private calculateThreshold(): number {
    if (this.quietest.length < 3) {
      return 0.004;
    }
    const sorted = this.quietest.slice().sort((a: number, b: number) => a - b);
    const floor = sorted[Math.floor(sorted.length / 5)];
    return Math.min(VoiceGate.FIXED, Math.max(VoiceGate.LOWEST, floor * 2.0));
  }

  voiced(rms: number, seconds: number): boolean {
    const on = rms >= this.threshold;
    this.second = Math.min(this.second, rms);
    this.elapsed += seconds;
    if (this.elapsed >= 1.0 - 1e-9) {
      this.quietest.push(this.second);
      if (this.quietest.length > 30) {
        this.quietest.shift();
      }
      this.cachedThreshold = this.calculateThreshold();
      this.second = Number.POSITIVE_INFINITY;
      this.elapsed = 0.0;
    }
    return on;
  }
}

class PreRollFrame {
  readonly frame: Int16Array;
  level: number;
  high: number;

  constructor(frame: Int16Array, level: number, high: number) {
    this.frame = frame;
    this.level = level;
    this.high = high;
  }
}

class ShortList {
  private buf: Int16Array = new Int16Array(16000);
  size: number = 0;

  addAll(src: Int16Array, from: number = 0, to: number = src.length): void {
    const n = to - from;
    if (n <= 0) {
      return;
    }
    if (this.size + n > this.buf.length) {
      const next = new Int16Array(Math.max(this.buf.length * 2, this.size + n));
      next.set(this.buf.subarray(0, this.size), 0);
      this.buf = next;
    }
    this.buf.set(from === 0 && to === src.length ? src : src.subarray(from, to), this.size);
    this.size += n;
  }

  slice(from: number, to: number): Int16Array {
    return this.buf.slice(from, to);
  }

  view(): Int16Array {
    return this.buf.subarray(0, this.size);
  }

  clear(): void {
    this.size = 0;
  }
}

export class Segmenter {
  static readonly RATE = SAMPLE_RATE;
  private static readonly FRAME = 480;
  private static readonly STEP = 160;
  private static readonly ONSET = 3;
  private static readonly PRE_ROLL = 0.15;
  private static readonly TAIL = 0.15;
  private static readonly CUT_WINDOW = 2.0;
  private static readonly HIGH_PASS = 1.0 / (1.0 + (2.0 * Math.PI * 100.0) / SAMPLE_RATE);

  static threshold = 0.01;
  static pause = 0.6;
  static maxLength = 8.0;
  static minSpeech = 0.25;
  static minWord = 0.2;
  static steady = 2.0;
  static dips = 2.5;
  static short = 2.0;
  static swell = Math.pow(10.0, 10.0 / 20.0);
  static fade = Math.pow(10.0, 30.0 / 20.0);
  static voiced = 0.15;
  static above = 0.25;

  private readonly gate: VoiceGate | null;
  private readonly pending = new Int16Array(Segmenter.FRAME);
  private pendingSize: number = 0;
  level: number = 0.0;
  private readonly current = new ShortList();
  private levels: number[] = [];
  private highs: number[] = [];
  private speech: boolean[] = [];
  private sounding: number = 0;
  private carried: boolean = false;
  private hx: number = 0.0;
  private hy: number = 0.0;
  private before: PreRollFrame[] = [];
  private idle: number[] = [];
  private lead: number | null = null;
  private consumed: number = 0;
  private currentStart: number = 0.0;
  private quietFrames: number = 0;
  private loudFrames: number = 0;
  private index: number = 0;
  private line: number = Segmenter.threshold;

  onSegment: ((seg: Segment) => void) | null = null;
  rejected: number = 0;

  constructor(gate: VoiceGate | null = null) {
    this.gate = gate;
  }

  feed(samples: Int16Array): void {
    let i = 0;
    if (this.pendingSize > 0) {
      i = Math.min(samples.length, Segmenter.FRAME - this.pendingSize);
      this.pending.set(samples.subarray(0, i), this.pendingSize);
      this.pendingSize += i;
      if (this.pendingSize < Segmenter.FRAME) return;
      this.pendingSize = 0;
      this.step(this.pending);
    }
    while (i + Segmenter.FRAME <= samples.length) {
      this.step(samples.subarray(i, i + Segmenter.FRAME));
      i += Segmenter.FRAME;
    }
    if (i < samples.length) {
      this.pending.set(samples.subarray(i));
      this.pendingSize = samples.length - i;
    }
  }

  flush(): void {
    if (this.current.size > 0) {
      this.close(this.current.size - this.quietFrames * Segmenter.FRAME + Math.trunc(Segmenter.TAIL * Segmenter.RATE));
    }
  }

  private isSpeech(frame: Int16Array, level: number): boolean {
    if (this.gate !== null) {
      const on = this.gate.voiced(level, Segmenter.FRAME / Segmenter.RATE);
      this.sounding = on ? this.sounding + Segmenter.FRAME / Segmenter.STEP : 0;
      this.carried = false;
      return on;
    }
    let said = false;
    let early = this.sounding > 0;
    let i = 0;
    while (i < frame.length) {
      const end = Math.min(frame.length, i + Segmenter.STEP);
      let sum = 0.0;
      for (let k = i; k < end; k++) {
        sum += frame[k] * frame[k];
      }
      if (Math.sqrt(sum / (end - i)) / 32768.0 >= this.line) {
        if (++this.sounding >= Segmenter.ONSET && !said) {
          said = true;
          this.carried = early;
        }
      } else {
        this.sounding = 0;
        early = false;
      }
      i = end;
    }
    return said;
  }

  private step(frame: Int16Array): void {
    const highVal = this.measureFrame(frame);
    const level = this.level;
    this.line = this.gate !== null ? this.gate.threshold : Segmenter.threshold;
    const loud = this.isSpeech(frame, level);
    const now = this.consumed / Segmenter.RATE;
    this.consumed += frame.length;

    if (this.current.size === 0) {
      if (!loud) {
        this.idle.push(level);
        const maxIdle = Math.trunc((Segmenter.pause * Segmenter.RATE) / Segmenter.FRAME);
        while (this.idle.length > maxIdle) {
          this.idle.shift();
        }
        const maxPre = (Segmenter.PRE_ROLL * Segmenter.RATE) / Segmenter.FRAME + 1;
        const oldest = this.before.length >= maxPre ? this.before.shift() : undefined;
        if (oldest !== undefined) {
          oldest.frame.set(frame);
          oldest.level = level;
          oldest.high = highVal;
          this.before.push(oldest);
        } else {
          this.before.push(new PreRollFrame(frame.slice(), level, highVal));
        }
        return;
      }
      const keepPre = (Segmenter.PRE_ROLL * Segmenter.RATE) / Segmenter.FRAME + (this.carried ? 1 : 0);
      while (this.before.length > keepPre) {
        this.before.shift();
      }
      this.currentStart = now - (this.before.length * Segmenter.FRAME) / Segmenter.RATE;
      this.lead = this.minOrNull(this.idle);
      this.idle = [];
      for (let i = 0; i < this.before.length; i++) {
        const pre = this.before[i];
        this.current.addAll(pre.frame, 0, pre.frame.length);
        this.levels.push(pre.level);
        this.highs.push(pre.high);
        this.speech.push(false);
      }
      this.before = [];
      this.quietFrames = 0;
      this.loudFrames = 0;
    }

    this.current.addAll(frame, 0, frame.length);
    this.levels.push(level);
    this.highs.push(highVal);
    this.speech.push(loud);
    if (loud) {
      this.quietFrames = 0;
      this.loudFrames++;
    } else {
      this.quietFrames++;
    }

    if (this.quietFrames * Segmenter.FRAME >= Segmenter.pause * Segmenter.RATE) {
      this.close(this.current.size - this.quietFrames * Segmenter.FRAME + Math.trunc(Segmenter.TAIL * Segmenter.RATE));
    } else if (this.current.size >= Segmenter.maxLength * Segmenter.RATE) {
      const from = Math.max(1, this.levels.length - Math.trunc((Segmenter.CUT_WINDOW * Segmenter.RATE) / Segmenter.FRAME));
      let cut = from;
      for (let i = from; i < this.levels.length; i++) {
        if (this.levels[i] < this.levels[cut]) {
          cut = i;
        }
      }
      this.close(cut * Segmenter.FRAME);
    }
  }

  private isSteady(frameLevels: number[]): boolean {
    let first = -1;
    let last = -1;
    for (let i = 0; i < frameLevels.length; i++) {
      if (frameLevels[i] >= this.line) {
        if (first < 0) first = i;
        last = i;
      }
    }
    if (first < 0 || last <= first) {
      return false;
    }
    const body = frameLevels.slice(first, last + 1);
    const top = body.map((v: number) => Math.max(v, this.line)).sort((a: number, b: number) => a - b);
    if (top[Math.trunc(0.9 * (top.length - 1))] >= Segmenter.steady * top[Math.trunc(0.1 * (top.length - 1))]) {
      return false;
    }
    const low = body.map((v: number) => Math.max(v, this.line / 8.0)).sort((a: number, b: number) => a - b);
    return low[Math.trunc(0.5 * (low.length - 1))] < Segmenter.dips * low[Math.trunc(0.1 * (low.length - 1))];
  }

  private isWord(frameLevels: number[]): boolean {
    let first = -1;
    let last = -1;
    for (let i = 0; i < frameLevels.length; i++) {
      if (frameLevels[i] >= this.line) {
        if (first < 0) first = i;
        last = i;
      }
    }
    if (first < 0 || (last - first + 1) * Segmenter.FRAME > Segmenter.short * Segmenter.RATE) {
      return false;
    }
    const quiet = this.line / 4.0;
    const q = this.lead;
    if (q === null || q > quiet || last + 1 >= frameLevels.length) {
      return false;
    }
    const tailMin = this.minOrNull(frameLevels.slice(last + 1));
    if (tailMin === null || tailMin > quiet) {
      return false;
    }
    const samples = this.current.view();
    const steps: number[] = [];
    let i = 0;
    let maxStep = 0.0;
    while (i + Segmenter.STEP <= samples.length) {
      let sum = 0.0;
      for (let k = i; k < i + Segmenter.STEP; k++) {
        sum += samples[k] * samples[k];
      }
      const val = Math.sqrt(sum / Segmenter.STEP) / 32768.0;
      steps.push(val);
      if (val > maxStep) {
        maxStep = val;
      }
      i += Segmenter.STEP;
    }
    if (steps.length === 0) {
      return false;
    }
    const rise = Math.min(quiet, maxStep / Segmenter.fade);
    let from = -1;
    let to = -1;
    for (let s = 0; s < steps.length; s++) {
      if (steps[s] >= rise) {
        if (from < 0) from = s;
        to = s;
      }
    }
    if (from < 0 || to < from) {
      return false;
    }
    const body = steps.slice(from, to + 1).map((v: number) => Math.max(v, this.line / 8.0)).sort((a: number, b: number) => a - b);
    const low = Math.max(2, Math.trunc(0.05 * (body.length - 1)));
    return low < body.length &&
      body[Math.trunc(0.9 * (body.length - 1))] >= Segmenter.swell * body[low] &&
      this.isVoiced(frameLevels, samples);
  }

  private isVoiced(frameLevels: number[], samples: Int16Array): boolean {
    if (frameLevels.length === 0) {
      return false;
    }
    const sorted = frameLevels.slice().sort((a: number, b: number) => a - b);
    const full = sorted[Math.trunc(0.9 * (sorted.length - 1))] / Math.SQRT2;
    let slow = 0;
    for (let i = 0; i < frameLevels.length; i++) {
      if (frameLevels[i] < full) {
        continue;
      }
      const start = i * Segmenter.FRAME;
      const end = Math.min(samples.length, start + Segmenter.FRAME);
      let crossings = 0;
      for (let k = start + 1; k < end; k++) {
        if ((samples[k] >= 0) !== (samples[k - 1] >= 0)) {
          crossings++;
        }
      }
      if (crossings < Segmenter.voiced * (end - start - 1)) {
        slow++;
      }
    }
    return slow >= 2;
  }

  private measureFrame(frame: Int16Array): number {
    const a = Segmenter.HIGH_PASS;
    let x0 = this.hx;
    let y = this.hy;
    let squares = 0.0;
    let total = 0.0;
    for (let i = 0; i < frame.length; i++) {
      const x = frame[i];
      squares += x * x;
      y = a * (y + x - x0);
      x0 = x;
      total += y * y;
    }
    this.level = Math.sqrt(squares / frame.length) / 32768.0;
    this.hx = x0;
    this.hy = y;
    return frame.length === 0 ? 0.0 : Math.sqrt(total / frame.length) / 32768.0;
  }

  private isRumble(frameLevels: number[], frameHighs: number[]): boolean {
    let full = 0.0;
    let above = 0.0;
    const n = Math.min(frameLevels.length, frameHighs.length);
    for (let i = 0; i < n; i++) {
      if (frameLevels[i] < this.line) {
        continue;
      }
      full += frameLevels[i] * frameLevels[i];
      above += frameHighs[i] * frameHighs[i];
    }
    return above < Segmenter.above * full;
  }

  private close(endAt: number): void {
    const end = Math.max(0, Math.min(this.current.size, endAt));
    const cutFrames = Math.min(this.levels.length, Math.trunc(end / Segmenter.FRAME));
    const restLevels = this.levels.slice(cutFrames);
    const restHighs = this.highs.slice(cutFrames);
    const restSpeech = this.speech.slice(cutFrames);
    const start = this.currentStart;
    const sent = this.levels.slice(0, cutFrames);

    let said: boolean;
    if (this.isWord(this.levels)) {
      let count = 0;
      for (let i = 0; i < sent.length; i++) {
        if (sent[i] >= this.line / 4.0) {
          count++;
        }
      }
      said = count * Segmenter.FRAME >= Segmenter.minWord * Segmenter.RATE;
    } else {
      said = this.loudFrames * Segmenter.FRAME >= Segmenter.minSpeech * Segmenter.RATE && !this.isSteady(sent);
    }
    const heard = said && !this.isRumble(sent, this.highs);
    if (!heard) this.rejected++;
    const samples = heard ? this.current.slice(0, end) : null;
    const rest = restSpeech.includes(true) ? this.current.slice(end, this.current.size) : null;

    this.current.clear();
    this.levels = [];
    this.highs = [];
    this.speech = [];
    this.quietFrames = 0;
    this.loudFrames = 0;

    if (samples !== null && this.onSegment !== null) {
      this.onSegment(new Segment(++this.index, Math.round(start * 1000) / 1000.0, samples));
    }

    if (rest !== null) {
      this.currentStart = start + end / Segmenter.RATE;
      this.lead = null;
      this.current.addAll(rest, 0, rest.length);
      this.levels = restLevels;
      this.highs = restHighs;
      this.speech = restSpeech;
      let trailing = 0;
      for (let i = this.speech.length - 1; i >= 0; i--) {
        if (this.speech[i]) {
          break;
        }
        trailing++;
      }
      this.quietFrames = trailing;
      let loudCount = 0;
      for (let i = 0; i < this.speech.length; i++) {
        if (this.speech[i]) {
          loudCount++;
        }
      }
      this.loudFrames = loudCount;
    }
  }

  private minOrNull(arr: number[]): number | null {
    if (arr.length === 0) {
      return null;
    }
    let m = arr[0];
    for (let i = 1; i < arr.length; i++) {
      if (arr[i] < m) m = arr[i];
    }
    return m;
  }
}

export class PressSpeech {
  private static readonly FRAME = 480;
  private static readonly NEEDED = 0.3;
  private static readonly FILLERS: Set<string> = new Set<string>([
    '嗯', '啊', '呃', '哦', '唔', '额', '噢', '哎',
    'um', 'uh', 'hmm', 'hm', 'mm', 'mhm', 'ah', 'oh', 'er',
    'えー', 'あの', '음', '어'
  ]);

  static spoken(pcm: Int16Array): boolean {
    if (pcm.length < PressSpeech.FRAME) {
      return false;
    }
    const levels: number[] = [];
    let i = 0;
    while (i + PressSpeech.FRAME <= pcm.length) {
      let sum = 0.0;
      for (let k = i; k < i + PressSpeech.FRAME; k++) {
        const v = pcm[k] / 32768.0;
        sum += v * v;
      }
      levels.push(Math.sqrt(sum / PressSpeech.FRAME));
      i += PressSpeech.FRAME;
    }
    const sorted = levels.slice().sort((a: number, b: number) => a - b);
    const floor = sorted[Math.floor(sorted.length / 10)];
    const line = Math.min(0.016, Math.max(0.0063, floor * 3.0));
    let count = 0;
    for (let j = 0; j < levels.length; j++) {
      if (levels[j] >= line) count++;
    }
    return (count * PressSpeech.FRAME) / SAMPLE_RATE >= PressSpeech.NEEDED;
  }

  static filler(text: string): boolean {
    const trimmed = text.trim();
    if (trimmed.length >= 1 && trimmed.length <= 12) {
      const last = trimmed.charAt(trimmed.length - 1);
      if (last === ':' || last === '：') {
        return true;
      }
    }
    const words = trimmed.toLowerCase().split(/[^\p{L}]+/u).filter((w: string) => w.length > 0);
    if (words.length === 0) {
      return true;
    }
    for (let i = 0; i < words.length; i++) {
      const w = words[i];
      if (PressSpeech.FILLERS.has(w)) {
        continue;
      }
      const chars = Array.from(w);
      const unique = new Set<string>(chars);
      if (chars.length > 1 && unique.size === 1 && PressSpeech.FILLERS.has(chars[0])) {
        continue;
      }
      return false;
    }
    return true;
  }
}
