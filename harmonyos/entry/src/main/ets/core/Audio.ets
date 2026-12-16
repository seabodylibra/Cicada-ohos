/*
 * Audio source contract, WAV encoder/decoder/resampler, RMS energy calculation,
 * and streaming WAV header helper for crash-safe 90-120 min classroom recordings.
 */

export const SAMPLE_RATE = 16000;

export interface AudioSource {
  onSamples: ((pcm: Int16Array) => void) | null;
  onEnded: ((reason: string | null) => void) | null;
  start(): Promise<void> | void;
  stop(): Promise<void> | void;
}

export class SilentAudioSource implements AudioSource {
  onSamples: ((pcm: Int16Array) => void) | null = null;
  onEnded: ((reason: string | null) => void) | null = null;
  start(): void {}
  stop(): void {}
}

export class Clip {
  readonly bytes: Uint8Array;
  readonly type: string;

  constructor(bytes: Uint8Array, type: string) {
    this.bytes = bytes;
    this.type = type;
  }

  static wav(pcm: Int16Array): Clip {
    return new Clip(Wav.bytes(pcm, SAMPLE_RATE), 'audio/wav');
  }
}

export class Wav {
  static header(dataBytes: number, rate: number = SAMPLE_RATE, channels: number = 1): Uint8Array {
    const buf = new ArrayBuffer(44);
    const view = new DataView(buf);
    const bytes = new Uint8Array(buf);
    Wav.putAscii(bytes, 0, 'RIFF');
    view.setUint32(4, 36 + dataBytes, true);
    Wav.putAscii(bytes, 8, 'WAVEfmt ');
    view.setUint32(16, 16, true);
    view.setUint16(20, 1, true); // PCM
    view.setUint16(22, channels, true);
    view.setUint32(24, rate, true);
    view.setUint32(28, rate * channels * 2, true);
    view.setUint16(32, channels * 2, true);
    view.setUint16(34, 16, true);
    Wav.putAscii(bytes, 36, 'data');
    view.setUint32(40, dataBytes, true);
    return bytes;
  }

  static bytes(pcm: Int16Array, rate: number = SAMPLE_RATE): Uint8Array {
    const dataBytes = pcm.length * 2;
    const out = new Uint8Array(44 + dataBytes);
    out.set(Wav.header(dataBytes, rate, 1), 0);
    const view = new DataView(out.buffer, out.byteOffset + 44, dataBytes);
    for (let i = 0; i < pcm.length; i++) {
      view.setInt16(i * 2, pcm[i], true);
    }
    return out;
  }

  static read(raw: Uint8Array): Int16Array {
    if (raw.length < 44) {
      throw new Error('not a WAV');
    }
    const view = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (Wav.getAscii(raw, 0, 4) !== 'RIFF' || Wav.getAscii(raw, 8, 4) !== 'WAVE') {
      throw new Error('not a WAV');
    }
    let channels = 1;
    let rate = SAMPLE_RATE;
    let bits = 16;
    let pos = 12;
    while (pos + 8 <= raw.length) {
      const id = Wav.getAscii(raw, pos, 4);
      const size = view.getUint32(pos + 4, true);
      pos += 8;
      if (id === 'fmt ') {
        const format = view.getUint16(pos, true);
        channels = view.getUint16(pos + 2, true);
        rate = view.getUint32(pos + 4, true);
        bits = view.getUint16(pos + 14, true);
        if ((format !== 1 && format !== 0xfffe) || bits !== 16) {
          throw new Error('only 16-bit PCM WAV supported');
        }
        pos += size + (size & 1);
      } else if (id === 'data') {
        const avail = Math.min(size, raw.length - pos);
        const frames = Math.floor(avail / (2 * channels));
        const mono = new Float64Array(frames);
        for (let f = 0; f < frames; f++) {
          let sum = 0;
          for (let c = 0; c < channels; c++) {
            sum += view.getInt16(pos + (f * channels + c) * 2, true);
          }
          mono[f] = sum / channels;
        }
        return Wav.resample(mono, rate);
      } else {
        pos += size + (size & 1);
      }
    }
    throw new Error('no data chunk in WAV');
  }

  static resample(mono: Float64Array, rate: number): Int16Array {
    const clamp = (x: number): number => {
      if (x > 32767) return 32767;
      if (x < -32768) return -32768;
      return Math.trunc(x);
    };
    if (rate === SAMPLE_RATE) {
      const out = new Int16Array(mono.length);
      for (let i = 0; i < mono.length; i++) {
        out[i] = clamp(mono[i]);
      }
      return out;
    }
    const win = Math.max(1, Math.floor(rate / SAMPLE_RATE));
    const count = Math.floor((mono.length * SAMPLE_RATE) / rate);
    const out = new Int16Array(count);
    for (let i = 0; i < count; i++) {
      const start = Math.floor((i * rate) / SAMPLE_RATE);
      const stop = Math.min(mono.length, start + win);
      let sum = 0;
      for (let j = start; j < stop; j++) {
        sum += mono[j];
      }
      out[i] = clamp(sum / Math.max(1, stop - start));
    }
    return out;
  }

  static pcmFromWav(wav: Uint8Array): Uint8Array {
    if (wav.length < 12 || Wav.getAscii(wav, 0, 4) !== 'RIFF') {
      return wav;
    }
    const view = new DataView(wav.buffer, wav.byteOffset, wav.byteLength);
    let pos = 12;
    while (pos + 8 <= wav.length) {
      const id = Wav.getAscii(wav, pos, 4);
      const size = view.getUint32(pos + 4, true);
      if (id === 'data') {
        return wav.slice(pos + 8, Math.min(wav.length, pos + 8 + size));
      }
      pos += 8 + size + (size & 1);
    }
    return new Uint8Array(0);
  }

  static rms(buf: Int16Array): number {
    if (buf.length === 0) {
      return 0.0;
    }
    let sum = 0.0;
    for (let i = 0; i < buf.length; i++) {
      const s = buf[i];
      sum += s * s;
    }
    return Math.sqrt(sum / buf.length) / 32768.0;
  }

  private static putAscii(dst: Uint8Array, offset: number, text: string): void {
    for (let i = 0; i < text.length; i++) {
      dst[offset + i] = text.charCodeAt(i);
    }
  }

  private static getAscii(src: Uint8Array, offset: number, len: number): string {
    let s = '';
    for (let i = 0; i < len && offset + i < src.length; i++) {
      s += String.fromCharCode(src[offset + i]);
    }
    return s;
  }
}
