/*
 * System internal playback audio capture via native OH_AVScreenCapture (OH_ALL_PLAYBACK)
 * in libcicada_native.so. Excludes Cicada's own audio and drains resampled 16 kHz mono PCM.
 * Note: Apps marking audio as PRIVACY_TYPE_PRIVATE or voice calls may yield silence per OS policy.
 */

import native from 'libcicada_native.so';
import { AudioSource } from '../core/Audio';
import { Log } from '../core/Support';

export class SystemAudioCapture implements AudioSource {
  onSamples: ((pcm: Int16Array) => void) | null = null;
  onEnded: ((reason: string | null) => void) | null = null;

  private timer: number | null = null;
  private running: boolean = false;

  start(): void {
    if (this.running) return;
    const rc = native.screenAudioStart(48000, 2);
    if (rc !== 0) {
      Log.d(`system audio: OH_AVScreenCapture start failed rc=${rc}`);
      if (this.onEnded !== null) {
        this.onEnded(`screen_capture_error_${rc}`);
      }
      throw new Error(`screen_capture_error_${rc}`);
    }
    this.running = true;
    this.timer = setInterval(() => {
      this.poll();
    }, 80) as number;
    Log.d('system audio: OH_AVScreenCapture started (awaiting/active consent)');
  }

  private poll(): void {
    if (!this.running) return;
    const st = native.screenAudioState();
    /* State 1=CANCELED, 2=STOPPED_BY_USER, 3=INTERRUPTED_BY_OTHER, 4=STOPPED_BY_CALL */
    if (!st.running && (st.state === 1 || st.state === 2 || st.state === 3 || st.state === 4 || st.error !== 0)) {
      const reason = st.state === 1 ? 'canceled' : (st.state === 2 ? 'stopped_by_user' : `error_${st.error}`);
      this.stop();
      if (this.onEnded !== null) {
        this.onEnded(reason);
      }
      return;
    }
    const ab = native.screenAudioDrain();
    if (ab.byteLength >= 2 && this.onSamples !== null) {
      this.onSamples(new Int16Array(ab));
    }
  }

  stop(): void {
    if (this.timer !== null) {
      clearInterval(this.timer);
      this.timer = null;
    }
    if (this.running) {
      this.running = false;
      try {
        native.screenAudioStop();
      } catch (_e) {}
      Log.d('system audio: stopped');
    }
  }
}
