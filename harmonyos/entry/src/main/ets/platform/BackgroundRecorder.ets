/*
 * Long-session background audio recording manager:
 * 1. Acquires HarmonyOS Continuous Task (BackgroundMode.AUDIO_RECORDING) via @kit.BackgroundTasksKit
 *    and active @kit.AVSessionKit media session for 90-120 min uninterrupted lecture recording.
 * 2. Streams 16 kHz mono Int16 PCM directly to disk (<session>/system.wav) with periodic 44-byte
 *    RIFF header checkpoints every 10s so RAM stays O(1) (~32 KB) and audio survives sudden kills.
 */

import { common, wantAgent } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { fileIo } from '@kit.CoreFileKit';
import { SAMPLE_RATE, Wav } from '../core/Audio';
import { Log } from '../core/Support';

export class StreamingWavRecorder {
  private file: fileIo.File | null = null;
  private path: string = '';
  private dataBytes: number = 0;
  private lastHeaderFlushMs: number = 0;
  private active: boolean = false;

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
    try {
      const raw = pcm.buffer.slice(pcm.byteOffset, pcm.byteOffset + pcm.byteLength);
      const written = fileIo.writeSync(this.file.fd, raw, { offset: 44 + this.dataBytes });
      this.dataBytes += written;
      const now = Date.now();
      if (now - this.lastHeaderFlushMs >= 10000) {
        this.patchHeader();
        this.lastHeaderFlushMs = now;
      }
    } catch (_e) {
      Log.d('recorder: write chunk failed');
    }
  }

  private patchHeader(): void {
    if (this.file === null) return;
    try {
      const hdr = Wav.header(this.dataBytes, SAMPLE_RATE, 1);
      fileIo.writeSync(this.file.fd, hdr.buffer.slice(hdr.byteOffset, hdr.byteOffset + hdr.byteLength), { offset: 0 });
      fileIo.fsyncSync(this.file.fd);
    } catch (_e) {
      // Best-effort checkpoint
    }
  }

  stop(): boolean {
    if (!this.active) return false;
    this.active = false;
    const hasData = this.dataBytes > 0;
    if (this.file !== null) {
      this.patchHeader();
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
    return this.dataBytes / (SAMPLE_RATE * 2);
  }
}

export class BackgroundKeepAlive {
  private readonly context: common.UIAbilityContext;
  private running: boolean = false;
  private session: avSession.AVSession | null = null;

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

    try {
      const av = await avSession.createAVSession(this.context, 'CicadaRecorder', 'audio');
      await av.activate();
      this.session = av;
    } catch (_e) {
      // Optional AVSession keep-alive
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
    if (this.session !== null) {
      const av = this.session;
      this.session = null;
      try {
        await av.deactivate();
        await av.destroy();
      } catch (_e) {}
    }
  }
}
