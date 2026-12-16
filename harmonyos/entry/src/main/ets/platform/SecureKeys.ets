/* SPDX-License-Identifier: Apache-2.0 */
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

export class SecureKeys {
  private static alias(provider: string): Uint8Array {
    if (!['ling','openrouter','zenmux','custom','custom.notes'].includes(provider)) {
      throw new Error('Unknown provider');
    }
    return new util.TextEncoder().encodeInto('cicada.ai.' + provider);
  }

  static async save(provider: string, secret: string): Promise<void> {
    const bytes = new util.TextEncoder().encodeInto(secret.trim());
    if (bytes.length === 0 || bytes.length > 1024) {
      throw new Error('Invalid key length');
    }
    const attrs: asset.AssetMap = new Map();
    attrs.set(asset.Tag.ALIAS, SecureKeys.alias(provider));
    attrs.set(asset.Tag.SECRET, bytes);
    attrs.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    try { await asset.add(attrs); } finally { bytes.fill(0); }
  }

  static async read(provider: string): Promise<string> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, SecureKeys.alias(provider));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const result = await asset.query(query);
    const secret = result[0].get(asset.Tag.SECRET) as Uint8Array;
    try { return util.TextDecoder.create('utf-8').decodeWithStream(secret); }
    finally { secret.fill(0); }
  }

  static async remove(provider: string): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, SecureKeys.alias(provider));
    await asset.remove(query);
  }
}
