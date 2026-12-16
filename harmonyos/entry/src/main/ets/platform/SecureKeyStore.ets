/*
 * System hardware-backed API key storage via HarmonyOS @kit.AssetStoreKit (TEE).
 * Keys are NEVER written to Preferences, logs, source code, or exported files.
 */

import { asset } from '@kit.AssetStoreKit';
import { SecretKeyStore } from '../core/LingClient';
import { Log, Utf8Codec } from '../core/Support';

export class SecureKeyStore implements SecretKeyStore {
  private static readonly ALIAS_PREFIX = 'cicada_api_key_';
  private cache: Map<string, string | null> = new Map<string, string | null>();

  private aliasBytes(service: string): Uint8Array {
    const clean = service === 'ling' ? 'ling' : service;
    return Utf8Codec.encode(SecureKeyStore.ALIAS_PREFIX + clean);
  }

  read(service: string): string | null {
    if (this.cache.has(service)) {
      return this.cache.get(service) ?? null;
    }
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, this.aliasBytes(service));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const list = asset.querySync(query);
      if (list.length > 0) {
        const secretVal = list[0].get(asset.Tag.SECRET);
        if (secretVal instanceof Uint8Array) {
          const decoded = Utf8Codec.decode(secretVal).trim();
          const res = decoded.length > 0 ? decoded : null;
          this.cache.set(service, res);
          return res;
        }
      }
      this.cache.set(service, null);
      return null;
    } catch (_e) {
      this.cache.set(service, null);
      return null;
    }
  }

  save(service: string, key: string): boolean {
    const trimmed = key.trim();
    if (trimmed.length === 0) {
      return false;
    }
    try {
      const attr: asset.AssetMap = new Map();
      attr.set(asset.Tag.ALIAS, this.aliasBytes(service));
      attr.set(asset.Tag.SECRET, Utf8Codec.encode(trimmed));
      attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attr.set(asset.Tag.IS_PERSISTENT, true);
      attr.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
      asset.addSync(attr);
      this.cache.set(service, trimmed);
      Log.d(`keystore: saved secret for service=${service}`);
      return true;
    } catch (_e) {
      Log.d(`keystore: asset.addSync failed for service=${service}`);
      return false;
    }
  }

  remove(service: string): void {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, this.aliasBytes(service));
      asset.removeSync(query);
    } catch (_e) {
      // Ignore not-found errors during deletion
    }
    this.cache.set(service, null);
    Log.d(`keystore: removed secret for service=${service}`);
  }

  reload(): void {
    this.cache.clear();
  }
}
