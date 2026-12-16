/*
 * High-quality 16 kHz mono Int16 microphone audio capture using @kit.AudioKit AudioCapturer,
 * with audio interruption handling for 90-120 min continuous classroom sessions.
 */

import { audio } from '@kit.AudioKit';
import { AudioSource, SAMPLE_RATE } from '../core/Audio';
import { Log } from '../core/Support';

export class MicAudioCapture implements AudioSource {
  onSamples: ((pcm: Int16Array) => void) | null = null;
  onEnded: ((reason: string | null) => void) | null = null;
  onSilencedChange: ((silenced: boolean) => void) | null = null;

  private capturer: audio.AudioCapturer | null = null;
  private running: boolean = false;
  silenced: boolean = false;

  async start(): Promise<void> {
    if (this.running) return;
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const capturerInfo: audio.AudioCapturerInfo = {
      source: audio.SourceType.SOURCE_TYPE_VOICE_RECOGNITION,
      capturerFlags: 0
    };
    const options: audio.AudioCapturerOptions = {
      streamInfo: streamInfo,
      capturerInfo: capturerInfo
    };

    try {
      const cap = await audio.createAudioCapturer(options);
      this.capturer = cap;
      this.running = true;
      this.silenced = false;

      cap.on('readData', (buffer: ArrayBuffer) => {
        if (!this.running || this.onSamples === null || buffer.byteLength < 2) {
          return;
        }
        const copy = new Int16Array(buffer.slice(0));
        this.onSamples(copy);
      });

      cap.on('audioInterrupt', (event: audio.InterruptEvent) => {
        if (event.forceType === audio.InterruptForceType.INTERRUPT_FORCE) {
          if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
              event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
            this.silenced = true;
            if (this.onSilencedChange !== null) this.onSilencedChange(true);
            Log.d('mic: interrupted by system audio focus');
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
      Log.d(`mic: started AudioCapturer ${SAMPLE_RATE}Hz mono S16LE`);
    } catch (err) {
      this.running = false;
      Log.d(`mic: start failed ${err instanceof Error ? err.message : 'err'}`);
      await this.stop();
      if (this.onEnded !== null) {
        this.onEnded('mic_start_failed');
      }
      throw new Error('mic_start_failed');
    }
  }

  async stop(): Promise<void> {
    this.running = false;
    const cap = this.capturer;
    this.capturer = null;
    if (cap !== null) {
      try { cap.off('readData'); } catch (_e) {}
      try { cap.off('audioInterrupt'); } catch (_e) {}
      try { await cap.stop(); } catch (_e) {}
      try { await cap.release(); } catch (_e) {}
    }
    this.silenced = false;
    Log.d('mic: stopped');
  }
}
