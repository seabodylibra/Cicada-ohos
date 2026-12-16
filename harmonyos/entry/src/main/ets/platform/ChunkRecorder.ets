/* SPDX-License-Identifier: Apache-2.0 */
import { audio } from '@kit.AudioKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { wav } from '../core/AudioFormat';

export class ChunkRecorder {
  private capturer?: audio.AudioCapturer;
  private chunk: Uint8Array = new Uint8Array(16000 * 2 * 8);
  private used: number = 0;
  private index: number = 0;
  private queue: Promise<void> = Promise.resolve();
  private queued: number = 0;
  private failed: boolean = false;
  private accepting: boolean = false;
  private directory: string = '';
  onFailure: () => void = () => {};
  onSaved: (path: string, start: number) => void = () => {};

  private enqueue(): void {
    if (this.used === 0 || this.failed) return;
    if (this.queued >= 4) {
      this.failed = true;
      this.accepting = false;
      this.onFailure();
      return;
    }
    const payload = this.chunk.slice(0, this.used).buffer;
    const i = this.index++;
    const path = this.directory + '/' + String(i).padStart(6,'0') + '.wav';
    this.used = 0;
    this.queued++;
    this.queue = this.queue.then(async () => {
      if (this.failed) return;
      const data = wav(payload);
      const file = fs.openSync(path + '.part', fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        const written = await fs.write(file.fd, data);
        if (written !== data.byteLength) throw new Error('Short audio write');
        fs.fsyncSync(file.fd);
      } finally { fs.closeSync(file); }
      fs.renameSync(path + '.part', path);
      this.onSaved(path, i * 8);
    }).catch(() => {
      this.failed = true;
      this.accepting = false;
      this.onFailure();
    }).finally(() => { this.queued--; });
  }

  private receive(buffer: ArrayBuffer): void {
    if (!this.accepting || this.failed) return;
    const input = new Uint8Array(buffer);
    if (input.length % 2 !== 0) {
      this.failed = true; this.accepting = false; this.onFailure(); return;
    }
    let offset = 0;
    while (offset < input.length && this.accepting) {
      const n = Math.min(this.chunk.length - this.used, input.length - offset);
      this.chunk.set(input.subarray(offset, offset + n), this.used);
      offset += n; this.used += n;
      if (this.used === this.chunk.length) this.enqueue();
    }
  }

  async start(directory: string): Promise<void> {
    if (this.capturer !== undefined) throw new Error('Already recording');
    this.directory = directory;
    this.index = 0; this.used = 0; this.failed = false;
    const options: audio.AudioCapturerOptions = {
      streamInfo: { samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1, sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW },
      capturerInfo: { source: audio.SourceType.SOURCE_TYPE_MIC, capturerFlags: 0 }
    };
    const c = await audio.createAudioCapturer(options);
    this.capturer = c;
    try {
      c.on('readData', (buffer: ArrayBuffer) => { this.receive(buffer); });
      this.accepting = true;
      await c.start();
    } catch (error) {
      this.accepting = false;
      try { await c.release(); } finally { this.capturer = undefined; }
      throw new Error('Capture start failed');
    }
  }

  async stop(): Promise<void> {
    const c = this.capturer;
    if (c === undefined) return;
    try { await c.stop(); }
    finally {
      this.accepting = false;
      try { await c.release(); }
      finally {
        this.capturer = undefined;
        this.enqueue();
        await this.queue;
      }
    }
    if (this.failed) throw new Error('Recording incomplete');
  }
}
