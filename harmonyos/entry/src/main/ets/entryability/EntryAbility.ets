/*
 * HarmonyOS NEXT EntryAbility lifecycle:
 * - Initializes AppController singleton
 * - Enables immersive edge-to-edge layout + tracks top/bottom avoid areas & dark mode
 * - Responds to breakpoint/window size changes (phone, foldable, tablet, landscape, split-screen)
 * - Handles incoming audio file share/open Wants for direct transcription
 */

import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { display, KeyboardAvoidMode, window } from '@kit.ArkUI';
import { AppController } from '../platform/AppController';
import { Log } from '../core/Support';

export default class EntryAbility extends UIAbility {
  private mainWin: window.Window | null = null;

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    const app = AppController.init(this.context);
    AppStorage.setOrCreate('isDarkMode', this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    AppStorage.setOrCreate('windowWidthVp', 390);
    AppStorage.setOrCreate('windowHeightVp', 844);
    AppStorage.setOrCreate('topSafeVp', 38);
    AppStorage.setOrCreate('bottomSafeVp', 24);
    this.handleIncomingWant(want, app);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    if (AppController.hasInstance()) {
      this.handleIncomingWant(want, AppController.get());
    }
  }

  private handleIncomingWant(want: Want, app: AppController): void {
    const uri = want.uri;
    if (uri !== undefined && uri.length > 0) {
      app.pendingImportUri = uri;
      Log.d(`ability: incoming audio URI queued for import`);
      app.notifyUi();
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    if (newConfig.colorMode !== undefined) {
      const dark = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      AppStorage.setOrCreate('isDarkMode', dark);
      this.updateSystemBarColor(dark);
    }
    if (newConfig.language !== undefined && AppController.hasInstance()) {
      const app = AppController.get();
      app.reloadLocalization();
      app.notifyUi();
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    const app = AppController.get();
    app.attachWindowStage(windowStage);

    windowStage.getMainWindow().then((win: window.Window) => {
      this.mainWin = win;
      this.setupImmersiveWindow(win);
    }).catch(() => {});

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        Log.d(`ability: loadContent failed ${err.code}`);
        return;
      }
      windowStage.getMainWindow().then((win: window.Window) => {
        try {
          win.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
        } catch (_e) {}
      }).catch(() => {});
    });
  }

  private setupImmersiveWindow(win: window.Window): void {
    try {
      win.setWindowLayoutFullScreen(true).catch(() => {});
      const isDark = AppStorage.get<boolean>('isDarkMode') ?? false;
      this.updateSystemBarColor(isDark);

      const updateMetrics = (): void => {
        try {
          const props = win.getWindowProperties();
          const rect = props.windowRect;
          const density = this.getDensityFallback();
          AppStorage.setOrCreate('windowWidthVp', Math.round(rect.width / density));
          AppStorage.setOrCreate('windowHeightVp', Math.round(rect.height / density));

          const sysArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
          const navArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
          AppStorage.setOrCreate('topSafeVp', Math.max(0, Math.round(sysArea.topRect.height / density)));
          AppStorage.setOrCreate('bottomSafeVp', Math.max(0, Math.round(navArea.bottomRect.height / density)));
        } catch (_e) {}
      };

      updateMetrics();
      win.on('windowSizeChange', () => updateMetrics());
      win.on('avoidAreaChange', () => updateMetrics());
    } catch (_e) {}
  }

  private getDensityFallback(): number {
    try {
      const d = display.getDefaultDisplaySync().densityPixels;
      if (d > 0) return d;
    } catch (_e) {}
    try {
      const dpi = this.context.resourceManager.getDeviceCapabilitySync().screenDensity;
      return dpi > 0 ? dpi / 160.0 : 3.0;
    } catch (_e) {
      return 3.0;
    }
  }

  private updateSystemBarColor(dark: boolean): void {
    if (this.mainWin === null) return;
    try {
      this.mainWin.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: dark ? '#F2F4F8' : '#15171C',
        navigationBarContentColor: dark ? '#F2F4F8' : '#15171C'
      }).catch(() => {});
    } catch (_e) {}
  }

  onForeground(): void {
    if (AppController.hasInstance()) AppController.get().setForeground(true);
  }

  onBackground(): void {
    if (AppController.hasInstance()) AppController.get().setForeground(false);
  }

  onDestroy(): void {
    if (AppController.hasInstance()) {
      AppController.get().shutdown().catch(() => {});
    }
  }
}
