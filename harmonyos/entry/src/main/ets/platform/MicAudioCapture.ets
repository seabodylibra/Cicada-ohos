/*
 * High-quality 16 kHz mono Int16 microphone audio capture using @kit.AudioKit AudioCapturer.
 * Uses SOURCE_TYPE_MIC as primary source (avoids device-specific VOICE_RECOGNITION DSP failures),
 * with automatic 48 kHz -> 16 kHz resampling fallback, interruption handling, and RMS diagnostics.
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
  private chunkCount: number = 0;
  private peakAbs: number = 0;
  private lastDiagMs: number = 0;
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
    this.chunkCount = 0;
    this.peakAbs = 0;
    this.lastDiagMs = Date.now();

    cap.on('stateChange', (state: audio.AudioState) => {
      Log.d(`mic: state=${state}`);
    });

    cap.on('readData', (buffer: ArrayBuffer) => {
      if (!this.running || this.onSamples === null || buffer.byteLength < 2) {
        return;
      }
      const raw = new Int16Array(buffer.slice(0));
      const pcm = this.activeRateHz === SAMPLE_RATE ? raw : this.downsampleTo16k(raw, this.activeRateHz);
      if (pcm.length === 0) return;

      this.chunkCount++;
      for (let k = 0; k < pcm.length; k++) {
        const a = pcm[k] < 0 ? -pcm[k] : pcm[k];
        if (a > this.peakAbs) this.peakAbs = a;
      }
      const now = Date.now();
      if (now - this.lastDiagMs >= 3000) {
        Log.d(`mic: ${profile.label} chunks=${this.chunkCount} samples=${pcm.length} peak=${this.peakAbs}`);
        this.peakAbs = 0;
        this.lastDiagMs = now;
      }
      this.onSamples(pcm);
    });

    cap.on('audioInterrupt', (event: audio.InterruptEvent) => {
      if (event.forceType === audio.InterruptForceType.INTERRUPT_FORCE) {
        if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
            event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
          this.silenced = true;
          if (this.onSilencedChange !== null) this.onSilencedChange(true);
          Log.d(`mic: interrupted force hint=${event.hintType}`);
        }
      } else if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME) {
        this.silenced = false;
        if (this.onSilencedChange !== null) this.onSilencedChange(false);
        if (this.running && this.capturer !== null) {
          this.capturer.start().catch(() => {});
        }
        Log.d('mic: resumed after audio interruption');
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
