import native from 'libcicada_native.so';
import { deviceInfo } from '@kit.BasicServicesKit';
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

export class MeetingRecorder {
  private wav: StreamingWavRecorder | null = null;
  private handle: Object | null = null;
  private rawPath: string = '';
  private finalPath: string = '';
  private failed: boolean = false;
  private received: boolean = false;
  onFailure: (() => void) | null = null;

  private fail(): void {
    if (this.failed) return;
    this.failed = true;
    Log.d('recorder: AAC capture incomplete');
    if (this.onFailure !== null) this.onFailure();
  }

  start(wavPath: string, m4aPath: string): boolean {
    if (this.handle !== null || this.wav !== null) return false;
    this.failed = false;
    this.received = false;
    this.finalPath = m4aPath;
    this.rawPath = m4aPath.slice(0, -4) + '.aac';
    let raw: fileIo.File | null = null;
    try {
      const dir = wavPath.substring(0, wavPath.lastIndexOf('/'));
      if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
      if (fileIo.accessSync(this.rawPath) || fileIo.accessSync(m4aPath) || fileIo.accessSync(wavPath)) return false;
      raw = fileIo.openSync(this.rawPath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
      this.handle = native.openAac(raw.fd);
    } catch (_e) {
      this.handle = null;
    } finally {
      if (raw !== null) {
        try { fileIo.closeSync(raw); } catch (_e) {}
      }
    }
    if (this.handle !== null) return true;
    if (raw !== null) {
      try { fileIo.unlinkSync(this.rawPath); } catch (_e) {}
    }
    Log.d('recorder: AAC unavailable, using WAV');
    const wav = new StreamingWavRecorder();
    if (!wav.start(wavPath)) return false;
    this.wav = wav;
    return true;
  }

  write(pcm: Int16Array): void {
    if (pcm.length === 0 || this.failed) return;
    this.received = true;
    if (this.wav !== null) {
      this.wav.write(pcm);
    } else if (this.handle !== null) {
      try {
        if (!native.writeAac(this.handle, pcm)) this.fail();
      } catch (_e) {
        this.fail();
      }
    }
  }

  async stop(): Promise<boolean> {
    if (this.wav !== null) {
      const wav = this.wav;
      this.wav = null;
      return wav.stop();
    }
    const handle = this.handle;
    if (handle === null) return false;
    this.handle = null;
    const tmp = this.finalPath + '.partial';
    let file: fileIo.File | null = null;
    let status = 0;
    try {
      file = fileIo.openSync(tmp, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    } catch (_e) {}
    try {
      status = await native.finishAac(handle, file === null ? -1 : file.fd);
    } catch (_e) {
      this.fail();
    } finally {
      if (file !== null) {
        try { fileIo.closeSync(file); } catch (_e) {}
      }
    }
    if (status === 2) {
      try {
        if (fileIo.statSync(tmp).size > 44) {
          fileIo.renameSync(tmp, this.finalPath);
          try { fileIo.unlinkSync(this.rawPath); } catch (_e) {}
          Log.d('recorder: saved M4A');
          return true;
        }
      } catch (_e) {}
    }
    if (file !== null) {
      try { fileIo.unlinkSync(tmp); } catch (_e) {}
    }
    try {
      if (fileIo.statSync(this.rawPath).size > 7) {
        if (status === 0) this.fail();
        Log.d('recorder: retained ADTS');
        return true;
      }
      fileIo.unlinkSync(this.rawPath);
    } catch (_e) {}
    if (this.received) this.fail();
    return false;
  }
}

export class BackgroundKeepAlive {
  private readonly context: common.UIAbilityContext;
  private running: boolean = false;
  private taskId: number | undefined = undefined;
  private subscribed: boolean = false;
  onCanceled: (() => void) | null = null;

  private readonly canceled = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    if (deviceInfo.sdkApiVersion >= 15) {
      if (!this.running || this.taskId === undefined || info.id !== this.taskId) return;
      this.running = false;
      this.unsubscribe();
      if (this.onCanceled !== null) this.onCanceled();
    }
  };

  private unsubscribe(): void {
    this.taskId = undefined;
    if (this.subscribed && deviceInfo.sdkApiVersion >= 15) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', this.canceled);
        this.subscribed = false;
      } catch (_e) {
        Log.d('bg: unsubscribe failed');
      }
    }
  }

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  get isActive(): boolean {
    return this.running && (deviceInfo.sdkApiVersion < 15 || (this.subscribed && this.taskId !== undefined));
  }

  async start(): Promise<boolean> {
    if (this.running) return this.isActive;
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
      const task = await backgroundTaskManager.startBackgroundRunning(this.context, ['audioRecording'], agent);
      this.running = true;
      if (deviceInfo.sdkApiVersion >= 15) {
        this.taskId = task.continuousTaskId;
        if (!this.subscribed) {
          backgroundTaskManager.on('continuousTaskCancel', this.canceled);
          this.subscribed = true;
        }
      }
      Log.d('bg: started AUDIO_RECORDING continuous task');
    } catch (err) {
      Log.d(`bg: startBackgroundRunning failed ${err instanceof Error ? err.message : 'err'}`);
    }
    return this.isActive;
  }

  async stop(): Promise<void> {
    this.unsubscribe();
    if (this.running) {
      this.running = false;
      try {
        await backgroundTaskManager.stopBackgroundRunning(this.context);
        Log.d('bg: stopped continuous task');
      } catch (_e) {}
    }
  }
}
