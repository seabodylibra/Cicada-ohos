/*
 * Runtime permission checker and requester via @kit.AbilityKit abilityAccessCtrl.
 */

import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { Log } from '../core/Support';

export class PermissionHelper {
  static checkGranted(permission: Permissions): boolean {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const tokenId = info.appInfo.accessTokenId;
      const status = atManager.checkAccessTokenSync(tokenId, permission);
      return status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (_e) {
      return false;
    }
  }

  static async requestMicrophone(context: common.UIAbilityContext): Promise<boolean> {
    const perm: Permissions = 'ohos.permission.MICROPHONE';
    if (PermissionHelper.checkGranted(perm)) {
      return true;
    }
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result = await atManager.requestPermissionsFromUser(context, [perm]);
      const granted = result.authResults.length > 0 && result.authResults[0] === 0;
      Log.d(`perm: MICROPHONE granted=${granted}`);
      return granted;
    } catch (err) {
      Log.d(`perm: request failed ${err instanceof Error ? err.message : 'err'}`);
      return false;
    }
  }
}
