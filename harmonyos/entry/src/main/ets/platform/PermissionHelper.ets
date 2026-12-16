/*
 * Runtime permission checker and requester via @kit.AbilityKit abilityAccessCtrl,
 * with requestPermissionOnSetting fallback when the user previously denied permission.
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
      if (granted) {
        Log.d('perm: MICROPHONE granted');
        return true;
      }
      const shown = result.dialogShownResults !== undefined &&
        result.dialogShownResults.length > 0 &&
        result.dialogShownResults[0];
      if (!shown) {
        try {
          const settingsRes = await atManager.requestPermissionOnSetting(context, [perm]);
          const ok = settingsRes.length > 0 && settingsRes[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
          Log.d(`perm: MICROPHONE setting result=${ok}`);
          return ok;
        } catch (_e2) {}
      }
      Log.d('perm: MICROPHONE denied');
      return false;
    } catch (err) {
      Log.d(`perm: request failed ${err instanceof Error ? err.message : 'err'}`);
      return false;
    }
  }
}
