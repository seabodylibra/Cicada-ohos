/*
 * Long-session background audio recording manager:
 * 1. Acquires HarmonyOS Continuous Task (BackgroundMode.AUDIO_RECORDING) via @kit.BackgroundTasksKit
 *    for 90-120 min uninterrupted lecture recording (without creating a playback AVSession).
 * 2. Streams 16 kHz mono Int16 PCM to disk (<session>/system.wav) using a 64 KB write buffer (~2s)
 *    so the real-time readData audio thread is not stalled by per-20ms disk syscalls, with periodic
 *    44-byte RIFF header checkpoints every 10s so audio survives sudden kills.
 */

import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { fileIo } from '@kit.CoreFileKit';
import { SAMPLE_RATE, Wav } from '../core/Audio';
import { Log } from '../core/Support';

export class StreamingWavRecorder {
  private static readonly FLUSH_THRESHOLD = 65536;

  private file: fileIo.File | null = null;
  private path: string = '';
  private dataBytes: number = 0;
  private lastHeaderFlushMs: number = 0;
  private active: boolean = false;
  private pending: Uint8Array = new Uint8Array(StreamingWavRecorder.FLUSH_THRESHOLD * 2);
  private pendingLen: number = 0;

  start(filePath: string): boolean {
    this.stop();
    const slash = filePath.lastIndexOf('/');
    if (slash > 0) {
      const dir = filePath.substring(0, slash);
      try {
        if (!fileIo.accessSync(dir)) {
          fileIo.mkdirSync(dir, true);
        }
      } catch (_e) {}
    }
    try {
      const f = fileIo.openSync(filePath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      const hdr = Wav.header(0, SAMPLE_RATE, 1);
      fileIo.writeSync(f.fd, hdr.buffer.slice(hdr.byteOffset, hdr.byteOffset + hdr.byteLength));
      this.file = f;
      this.path = filePath;
      this.dataBytes = 0;
      this.pendingLen = 0;
      this.lastHeaderFlushMs = Date.now();
      this.active = true;
      Log.d(`recorder: started streaming WAV ${filePath}`);
      return true;
    } catch (_e) {
      Log.d('recorder: failed to open WAV file');
      return false;
    }
  }

  write(pcm: Int16Array): void {
    if (!this.active || this.file === null || pcm.length === 0) {
      return;
    }
    const bytes = new Uint8Array(pcm.buffer, pcm.byteOffset, pcm.byteLength);
    if (bytes.length >= StreamingWavRecorder.FLUSH_THRESHOLD || this.pendingLen + bytes.length > this.pending.length) {
      this.flushPending();
    }
    if (bytes.length >= StreamingWavRecorder.FLUSH_THRESHOLD) {
      this.writeRaw(bytes);
    } else {
      this.pending.set(bytes, this.pendingLen);
      this.pendingLen += bytes.length;
      if (this.pendingLen >= StreamingWavRecorder.FLUSH_THRESHOLD) {
        this.flushPending();
      }
    }
    const now = Date.now();
    if (now - this.lastHeaderFlushMs >= 10000) {
      this.flushPending();
      this.patchHeader(false);
      this.lastHeaderFlushMs = now;
    }
  }

  private flushPending(): void {
    if (this.pendingLen <= 0 || this.file === null) return;
    const chunk = this.pending.subarray(0, this.pendingLen);
    this.pendingLen = 0;
    this.writeRaw(chunk);
  }

  private writeRaw(bytes: Uint8Array): void {
    if (this.file === null || bytes.length === 0) return;
    try {
      let pos = 0;
      while (pos < bytes.length) {
        const raw = bytes.buffer.slice(bytes.byteOffset + pos, bytes.byteOffset + bytes.byteLength);
        const written = fileIo.writeSync(this.file.fd, raw, { offset: 44 + this.dataBytes });
        if (written <= 0) throw new Error('short_write');
        this.dataBytes += written;
        pos += written;
      }
    } catch (_e) {
      Log.d('recorder: write chunk failed');
    }
  }

  private patchHeader(syncDisk: boolean): void {
    if (this.file === null) return;
    try {
      const hdr = Wav.header(this.dataBytes, SAMPLE_RATE, 1);
      fileIo.writeSync(this.file.fd, hdr.buffer.slice(hdr.byteOffset, hdr.byteOffset + hdr.byteLength), { offset: 0 });
      if (syncDisk) {
        fileIo.fsyncSync(this.file.fd);
      }
    } catch (_e) {
      // Best-effort checkpoint
    }
  }

  stop(): boolean {
    if (!this.active) return false;
    this.active = false;
    this.flushPending();
    const hasData = this.dataBytes > 0;
    if (this.file !== null) {
      this.patchHeader(true);
      try {
        fileIo.closeSync(this.file);
      } catch (_e) {}
      this.file = null;
    }
    if (!hasData && this.path.length > 0) {
      try { fileIo.unlinkSync(this.path); } catch (_e) {}
    }
    Log.d(`recorder: stopped (${(this.dataBytes / (SAMPLE_RATE * 2)).toFixed(1)}s saved)`);
    return hasData;
  }

  get recordedSeconds(): number {
    return (this.dataBytes + this.pendingLen) / (SAMPLE_RATE * 2);
  }
}

export class BackgroundKeepAlive {
  private readonly context: common.UIAbilityContext;
  private running: boolean = false;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  get isActive(): boolean {
    return this.running;
  }

  async start(): Promise<boolean> {
    if (this.running) return true;
    try {
      const wantAgentInfo: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: this.context.abilityInfo.bundleName,
            abilityName: this.context.abilityInfo.name
          }
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(wantAgentInfo);
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.AUDIO_RECORDING,
        agent
      );
      this.running = true;
      Log.d('bg: started AUDIO_RECORDING continuous task');
    } catch (err) {
      Log.d(`bg: startBackgroundRunning failed ${err instanceof Error ? err.message : 'err'}`);
    }
    return this.running;
  }

  async stop(): Promise<void> {
    if (this.running) {
      this.running = false;
      try {
        await backgroundTaskManager.stopBackgroundRunning(this.context);
        Log.d('bg: stopped continuous task');
      } catch (_e) {}
    }
  }
}
