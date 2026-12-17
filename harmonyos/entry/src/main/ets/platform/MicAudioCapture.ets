/*
 * High-quality 16 kHz mono Int16 microphone audio capture using @kit.AudioKit AudioCapturer.
 * Uses SOURCE_TYPE_MIC as primary source (avoids device-specific VOICE_RECOGNITION DSP failures),
 * with automatic 48 kHz -> 16 kHz resampling fallback, interruption handling, and source diagnostics.
 */

import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AudioSource, SAMPLE_RATE } from '../core/Audio';
import { Log } from '../core/Support';

interface CaptureProfile {
  source: audio.SourceType;
  rate: audio.AudioSamplingRate;
  rateHz: number;
  label: string;
}

export class MicAudioCapture implements AudioSource {
  onSamples: ((pcm: Int16Array) => void) | null = null;
  onEnded: ((reason: string | null) => void) | null = null;
  onSilencedChange: ((silenced: boolean) => void) | null = null;

  private capturer: audio.AudioCapturer | null = null;
  private running: boolean = false;
  private activeRateHz: number = SAMPLE_RATE;

  silenced: boolean = false;

  async start(): Promise<void> {
    if (this.running) return;
    const profiles: CaptureProfile[] = [
      {
        source: audio.SourceType.SOURCE_TYPE_MIC,
        rate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        rateHz: 16000,
        label: 'MIC/16kHz'
      },
      {
        source: audio.SourceType.SOURCE_TYPE_MIC,
        rate: audio.AudioSamplingRate.SAMPLE_RATE_48000,
        rateHz: 48000,
        label: 'MIC/48kHz'
      },
      {
        source: audio.SourceType.SOURCE_TYPE_VOICE_RECOGNITION,
        rate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        rateHz: 16000,
        label: 'VOICE_RECOGNITION/16kHz'
      }
    ];

    let lastErr = 'mic_start_failed';
    for (let i = 0; i < profiles.length; i++) {
      const profile = profiles[i];
      try {
        await this.startWithProfile(profile);
        return;
      } catch (err) {
        const be = err as BusinessError;
        lastErr = `${profile.label}: code=${be.code ?? 'err'} ${be.message ?? ''}`;
        Log.d(`mic: profile ${lastErr}`);
        await this.stop();
      }
    }
    throw new Error(lastErr);
  }

  private async startWithProfile(profile: CaptureProfile): Promise<void> {
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: profile.rate,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const capturerInfo: audio.AudioCapturerInfo = {
      source: profile.source,
      capturerFlags: 0
    };
    const options: audio.AudioCapturerOptions = {
      streamInfo: streamInfo,
      capturerInfo: capturerInfo
    };

    const cap = await audio.createAudioCapturer(options);
    this.capturer = cap;
    this.activeRateHz = profile.rateHz;
    this.running = true;
    this.silenced = false;

    cap.on('stateChange', (state: audio.AudioState) => {
      Log.d(`mic: state=${state}`);
    });

    cap.on('readData', (buffer: ArrayBuffer) => {
      if (!this.running || this.capturer !== cap || this.silenced || this.onSamples === null || buffer.byteLength < 2) {
        return;
      }
      const raw = new Int16Array(buffer, 0, Math.floor(buffer.byteLength / 2));
      const pcm = this.activeRateHz === SAMPLE_RATE ? raw : this.downsampleTo16k(raw, this.activeRateHz);
      if (pcm.length === 0) return;

      this.onSamples(pcm);
    });

    cap.on('audioInterrupt', (event: audio.InterruptEvent) => {
      if (!this.running || this.capturer !== cap) return;
      if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
        this.endCapture('focus_stop');
      } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE) {
        this.focusRevision++;
        this.silenced = true;
        if (this.onSilencedChange !== null) this.onSilencedChange(true);
      } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME && this.silenced && !this.resuming) {
        this.resumeCapture(cap, this.focusRevision);
      }
    });

    await cap.start();
    let devDesc = '';
    try {
      const devs = cap.getCurrentInputDevices();
      if (devs.length > 0) {
        devDesc = ` dev=${devs[0].deviceType}(${devs[0].name})`;
      }
    } catch (_e) {}
    Log.d(`mic: started AudioCapturer ${profile.label}${devDesc}`);
  }

  private focusRevision: number = 0;
  private resuming: boolean = false;

  private endCapture(reason: string): void {
    this.running = false;
    if (this.onEnded !== null) this.onEnded(reason);
  }

  private async resumeCapture(cap: audio.AudioCapturer, revision: number): Promise<void> {
    this.resuming = true;
    try {
      if (cap.state !== audio.AudioState.STATE_RUNNING) await cap.start();
      if (!this.running || this.capturer !== cap || revision !== this.focusRevision) return;
      this.silenced = false;
      if (this.onSilencedChange !== null) this.onSilencedChange(false);
    } catch (_e) {
      if (this.running && this.capturer === cap && revision === this.focusRevision) this.endCapture('resume_failed');
    } finally {
      this.resuming = false;
    }
  }

  private downsampleTo16k(src: Int16Array, srcRate: number): Int16Array {
    if (srcRate === 48000) {
      const outLen = Math.floor(src.length / 3);
      const out = new Int16Array(outLen);
      for (let i = 0; i < outLen; i++) {
        const base = i * 3;
        out[i] = Math.trunc((src[base] + src[base + 1] + src[base + 2]) / 3);
      }
      return out;
    }
    const ratio = srcRate / SAMPLE_RATE;
    const outLen = Math.floor(src.length / ratio);
    const out = new Int16Array(outLen);
    for (let i = 0; i < outLen; i++) {
      const idx = Math.min(src.length - 1, Math.floor(i * ratio));
      out[i] = src[idx];
    }
    return out;
  }

  async stop(): Promise<void> {
    this.running = false;
    const cap = this.capturer;
    this.capturer = null;
    if (cap !== null) {
      try {
        const lost = cap.getOverflowCountSync();
        if (lost > 0) Log.d(`mic: overflow frames=${lost}`);
      } catch (_e) {}
      try { cap.off('readData'); } catch (_e) {}
      try { cap.off('audioInterrupt'); } catch (_e) {}
      try { cap.off('stateChange'); } catch (_e) {}
      try { await cap.stop(); } catch (_e) {}
      try { await cap.release(); } catch (_e) {}
    }
    this.silenced = false;
    Log.d('mic: stopped');
  }
}
