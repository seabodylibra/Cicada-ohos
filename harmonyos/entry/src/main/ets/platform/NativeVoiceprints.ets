/*
 * On-device speaker voiceprint bridge reusing upstream linux/native/voiceprint.c
 * (WeSpeaker ResNet34-LM, VoxCeleb, CC BY 4.0) compiled into libcicada_native.so.
 */

import native from 'libcicada_native.so';
import { Voiceprinter } from '../core/Speakers';
import { Log } from '../core/Support';
import { HarmonyFileSystem } from './HarmonyFileSystem';

export class NativeVoiceprints implements Voiceprinter {
  private handle: number = 0;
  private pending: number = 0;
  private closing: boolean = false;

  constructor(fs: HarmonyFileSystem) {
    const target = `${fs.modelsDir()}/voiceprint.bin`;
    const extracted = fs.extractRawFileIfMissing('voiceprint.bin', target);
    if (extracted !== null) {
      try {
        const h = native.voiceprintLoad(extracted);
        if (h !== 0 && native.voiceprintDims(h) === 256) {
          this.handle = h;
          Log.d('voiceprints: loaded native WeSpeaker ResNet34-LM (256-dim)');
        } else {
          Log.d('voiceprints: native load returned invalid handle');
        }
      } catch (err) {
        Log.d(`voiceprints: native load error ${err instanceof Error ? err.message : 'err'}`);
      }
    } else {
      Log.d('voiceprints: rawfile voiceprint.bin unavailable');
    }
  }

  get available(): boolean {
    return !this.closing && this.handle !== 0;
  }

  async embed(samples: Int16Array): Promise<Float32Array | null> {
    if (!this.available || samples.length === 0) {
      return null;
    }
    this.pending++;
    try {
      return await native.voiceprintEmbedAsync(this.handle, samples);
    } catch (_e) {
      return null;
    } finally {
      this.pending--;
      if (this.closing && this.pending === 0) this.release();
    }
  }

  release(): void {
    this.closing = true;
    if (this.pending > 0) return;
    if (this.handle !== 0) {
      try {
        native.voiceprintFree(this.handle);
      } catch (_e) {}
      this.handle = 0;
    }
  }
}
