/*
 * Audio playback and speech output service:
 * 1. Recording playback with seek, play/pause, speed control (1x/1.5x/2x) via @kit.MediaKit AVPlayer
 * 2. Cloud TTS 24 kHz PCM playback via @kit.AudioKit AudioRenderer
 * 3. On-device HarmonyOS TTS fallback via @kit.CoreSpeechKit textToSpeech
 */

import { audio } from '@kit.AudioKit';
import { fileIo } from '@kit.CoreFileKit';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { media } from '@kit.MediaKit';
import { LingClient } from '../core/LingClient';
import { Log } from '../core/Support';

export class AudioPlayerService {
  private player: media.AVPlayer | null = null;
  private openFile: fileIo.File | null = null;
  private currentPath: string = '';
  private ttsEngine: textToSpeech.TextToSpeechEngine | null = null;
  private ttsLang: string = '';

  playing: boolean = false;
  positionMs: number = 0;
  durationMs: number = 0;
  speed: number = 1.0;
  private listeners: (() => void)[] = [];

  onChange(listener: () => void): void {
    this.listeners.push(listener);
  }

  private changed(): void {
    const snap = this.listeners.slice();
    for (let i = 0; i < snap.length; i++) {
      snap[i]();
    }
  }

  isCurrent(filePath: string | null): boolean {
    return filePath !== null && filePath.length > 0 && this.currentPath === filePath;
  }

  async openAndPlay(filePath: string, seekSec: number | null = null): Promise<void> {
    if (this.currentPath === filePath && this.player !== null) {
      if (seekSec !== null) {
        this.seekToSeconds(seekSec);
      }
      if (!this.playing) {
        try {
          await this.player.play();
        } catch (_e) {}
      }
      return;
    }
    await this.stopPlayback();
    try {
      const f = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
      const stat = fileIo.statSync(filePath);
      this.openFile = f;
      this.currentPath = filePath;

      const p = await media.createAVPlayer();
      this.player = p;

      p.on('stateChange', async (state: string) => {
        if (state === 'initialized') {
          try { await p.prepare(); } catch (_e) {}
        } else if (state === 'prepared') {
          this.durationMs = p.duration;
          this.applySpeed(this.speed);
          if (seekSec !== null && seekSec > 0) {
            p.seek(Math.trunc(seekSec * 1000));
          }
          try { await p.play(); } catch (_e) {}
        } else if (state === 'playing') {
          this.playing = true;
          this.changed();
        } else if (state === 'paused' || state === 'completed' || state === 'stopped') {
          this.playing = false;
          if (state === 'completed') this.positionMs = this.durationMs;
          this.changed();
        }
      });

      p.on('timeUpdate', (time: number) => {
        this.positionMs = time;
        this.changed();
      });

      p.on('durationUpdate', (dur: number) => {
        this.durationMs = dur;
        this.changed();
      });

      p.on('error', () => {
        this.playing = false;
        this.changed();
      });

      const fdSrc: media.AVFileDescriptor = {
        fd: f.fd,
        offset: 0,
        length: stat.size
      };
      p.fdSrc = fdSrc;
    } catch (err) {
      Log.d(`player: open failed ${err instanceof Error ? err.message : 'err'}`);
      await this.stopPlayback();
    }
  }

  async togglePlayPause(filePath: string): Promise<void> {
    if (this.currentPath !== filePath || this.player === null) {
      await this.openAndPlay(filePath);
      return;
    }
    try {
      if (this.playing) {
        await this.player.pause();
      } else {
        await this.player.play();
      }
    } catch (_e) {}
  }

  seekToSeconds(sec: number): void {
    if (this.player === null) return;
    const ms = Math.max(0, Math.trunc(sec * 1000));
    try {
      this.player.seek(ms);
      this.positionMs = ms;
      this.changed();
    } catch (_e) {}
  }

  cycleSpeed(): number {
    this.speed = this.speed === 1.0 ? 1.5 : (this.speed === 1.5 ? 2.0 : 1.0);
    this.applySpeed(this.speed);
    this.changed();
    return this.speed;
  }

  private applySpeed(spd: number): void {
    if (this.player === null) return;
    try {
      if (spd === 1.5) this.player.setSpeed(media.PlaybackSpeed.SPEED_FORWARD_1_50_X);
      else if (spd === 2.0) this.player.setSpeed(media.PlaybackSpeed.SPEED_FORWARD_2_00_X);
      else this.player.setSpeed(media.PlaybackSpeed.SPEED_FORWARD_1_00_X);
    } catch (_e) {}
  }

  async stopPlayback(): Promise<void> {
    this.playing = false;
    this.positionMs = 0;
    this.durationMs = 0;
    this.currentPath = '';
    const p = this.player;
    this.player = null;
    if (p !== null) {
      try { await p.stop(); } catch (_e) {}
      try { await p.release(); } catch (_e) {}
    }
    const f = this.openFile;
    this.openFile = null;
    if (f !== null) {
      try { fileIo.closeSync(f); } catch (_e) {}
    }
    this.changed();
  }

  async playPcm24k(pcmBytes: Uint8Array, sampleRate: number = LingClient.TTS_RATE): Promise<void> {
    if (pcmBytes.length < 2) return;
    const rateEnum = sampleRate === 16000
      ? audio.AudioSamplingRate.SAMPLE_RATE_16000
      : audio.AudioSamplingRate.SAMPLE_RATE_24000;
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: rateEnum,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const rendererInfo: audio.AudioRendererInfo = {
      usage: audio.StreamUsage.STREAM_USAGE_VOICE_ASSISTANT,
      rendererFlags: 0
    };
    const options: audio.AudioRendererOptions = {
      streamInfo: streamInfo,
      rendererInfo: rendererInfo
    };

    let renderer: audio.AudioRenderer | null = null;
    try {
      renderer = await audio.createAudioRenderer(options);
      let offset = 0;
      await new Promise<void>((resolve: () => void) => {
        renderer!.on('writeData', (buffer: ArrayBuffer): audio.AudioDataCallbackResult => {
          const dst = new Uint8Array(buffer);
          const rem = pcmBytes.length - offset;
          if (rem <= 0) {
            dst.fill(0);
            resolve();
            return audio.AudioDataCallbackResult.INVALID;
          }
          const take = Math.min(rem, dst.length);
          dst.set(pcmBytes.subarray(offset, offset + take), 0);
          if (take < dst.length) {
            dst.fill(0, take);
          }
          offset += take;
          return audio.AudioDataCallbackResult.VALID;
        });
        renderer!.start().catch(() => resolve());
      });
    } catch (err) {
      Log.d(`tts pcm play failed: ${err instanceof Error ? err.message : 'err'}`);
    } finally {
      if (renderer !== null) {
        try { renderer.off('writeData'); } catch (_e) {}
        try { await renderer.stop(); } catch (_e) {}
        try { await renderer.release(); } catch (_e) {}
      }
    }
  }

  async speakDeviceTts(text: string, langCode: string): Promise<void> {
    const lang = langCode.toLowerCase().startsWith('zh') ? 'zh-CN' : 'en-US';
    try {
      if (this.ttsEngine === null || this.ttsLang !== lang) {
        if (this.ttsEngine !== null) {
          try { this.ttsEngine.shutdown(); } catch (_e) {}
          this.ttsEngine = null;
        }
        const params: textToSpeech.CreateEngineParams = {
          language: lang,
          person: 0,
          online: 1
        };
        this.ttsEngine = await textToSpeech.createEngine(params);
        this.ttsLang = lang;
      }
      const reqId = `cicada_${Date.now()}`;
      const speakParams: textToSpeech.SpeakParams = {
        requestId: reqId
      };
      this.ttsEngine.speak(text, speakParams);
    } catch (err) {
      Log.d(`device tts unavailable: ${err instanceof Error ? err.message : 'err'}`);
    }
  }

  stopTts(): void {
    if (this.ttsEngine !== null) {
      try { this.ttsEngine.stop(); } catch (_e) {}
    }
  }
}
