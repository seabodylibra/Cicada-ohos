/*
 * Floating subtitle & live notes window manager:
 * - Primary: In-app draggable floating SubWindow (windowStage.createSubWindow) with
 *   setWindowPrivacyMode(!showInCapture) so it stays hidden from screen captures by default
 *   and displays a visible badge when screen-sharing visibility is toggled on.
 * - Optional global system float window (WindowType.TYPE_FLOAT) requires Huawei ACL
 *   permission `ohos.permission.SYSTEM_FLOAT_WINDOW`; if unavailable, falls back cleanly
 *   to SubWindow + HarmonyOS Split-Screen / Freeform Multi-Window.
 */

import { display, window } from '@kit.ArkUI';
import { Log } from '../core/Support';

export class FloatingSubtitleWindow {
  private windowStage: window.WindowStage | null = null;
  private subWin: window.Window | null = null;
  private xPx: number = 36;
  private yPx: number = 180;
  private widthPx: number = 780;
  private heightPx: number = 250;
  visible: boolean = false;
  collapsed: boolean = false;
  privacyBlocked: boolean = true;

  attachWindowStage(stage: window.WindowStage): void {
    this.windowStage = stage;
  }

  async show(showInCapture: boolean): Promise<boolean> {
    if (this.windowStage === null) {
      return false;
    }
    this.privacyBlocked = !showInCapture;
    if (this.subWin !== null) {
      try {
        await this.subWin.setWindowPrivacyMode(!showInCapture);
        await this.subWin.showWindow();
        this.visible = true;
        return true;
      } catch (_e) {
        await this.destroy();
      }
    }

    try {
      const disp = display.getDefaultDisplaySync();
      const d = disp.densityPixels > 0 ? disp.densityPixels : 3.0;
      const widthVp = Math.min(Math.round((disp.width / d) * 0.92), 440);
      const heightVp = this.collapsed ? 46 : 126;
      this.widthPx = Math.max(Math.round(280 * d), Math.round(widthVp * d));
      this.heightPx = Math.round(heightVp * d);
      this.xPx = Math.trunc((disp.width - this.widthPx) / 2);
      this.yPx = Math.trunc(disp.height * 0.68);

      const sub = await this.windowStage.createSubWindow('cicada_floating_subtitle');
      this.subWin = sub;
      await sub.resize(this.widthPx, this.heightPx);
      await sub.moveWindowTo(this.xPx, this.yPx);
      await sub.setUIContent('pages/FloatingSubtitlePage');
      await sub.setWindowBackgroundColor('#00000000');
      try {
        await sub.setWindowFocusable(false);
      } catch (_e) {}
      try {
        await sub.setWindowPrivacyMode(!showInCapture);
      } catch (_e) {
        Log.d('floating: setWindowPrivacyMode not supported on this build');
      }
      await sub.showWindow();
      this.visible = true;
      Log.d(`floating: SubWindow shown privacy=${!showInCapture}`);
      return true;
    } catch (err) {
      Log.d(`floating: createSubWindow failed ${err instanceof Error ? err.message : 'err'}`);
      return false;
    }
  }

  async setPrivacy(showInCapture: boolean): Promise<void> {
    this.privacyBlocked = !showInCapture;
    if (this.subWin !== null) {
      try {
        await this.subWin.setWindowPrivacyMode(!showInCapture);
      } catch (_e) {}
    }
  }

  async toggleCollapse(): Promise<void> {
    this.collapsed = !this.collapsed;
    if (this.subWin !== null) {
      let d = 3.0;
      try {
        const dp = display.getDefaultDisplaySync().densityPixels;
        if (dp > 0) d = dp;
      } catch (_e) {}
      this.heightPx = Math.round((this.collapsed ? 46 : 126) * d);
      try {
        await this.subWin.resize(this.widthPx, this.heightPx);
      } catch (_e) {}
    }
  }

  async moveBy(dxPx: number, dyPx: number): Promise<void> {
    if (this.subWin === null) return;
    try {
      const disp = display.getDefaultDisplaySync();
      this.xPx = Math.max(0, Math.min(disp.width - this.widthPx, this.xPx + Math.trunc(dxPx)));
      this.yPx = Math.max(80, Math.min(disp.height - this.heightPx - 40, this.yPx + Math.trunc(dyPx)));
      await this.subWin.moveWindowTo(this.xPx, this.yPx);
    } catch (_e) {}
  }

  async hide(): Promise<void> {
    await this.destroy();
  }

  async destroy(): Promise<void> {
    this.visible = false;
    const sub = this.subWin;
    this.subWin = null;
    if (sub !== null) {
      try {
        await sub.destroyWindow();
      } catch (_e) {}
    }
  }
}
