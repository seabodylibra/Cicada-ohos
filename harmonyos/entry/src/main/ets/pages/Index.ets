/*
 * Main adaptive Entry page for Cicada-ohos:
 * - Phone / narrow split-screen (< 720 vp): single-pane navigation + floating bottom pill (会议记录 / 设置)
 * - Tablet / Landscape / Foldable unfolded / 2-in-1 (>= 720 vp): adaptive 2-pane split layout
 *   (Left: Home & Records list; Right: Active Record Detail or Settings)
 * - Seamless full-screen Live Listening workspace and first-run Onboarding flow
 */

import { Strings } from '../core/Strings';
import { AppController } from '../platform/AppController';
import { HomeRecordsView } from '../ui/HomeRecordsView';
import { LiveListeningView } from '../ui/LiveListeningView';
import { OnboardingView } from '../ui/OnboardingView';
import { RecordDetailView } from '../ui/RecordDetailView';
import { SettingsView } from '../ui/SettingsView';
import { CicadaTheme, ColorPalette } from '../ui/Theme';

@Entry
@Component
struct Index {
  @StorageProp('cicadaRev') @Watch('onRevChanged') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('topSafeVp') topSafe: number = 38;
  @StorageProp('bottomSafeVp') bottomSafe: number = 24;
  @StorageProp('windowWidthVp') windowWidth: number = 390;

  @State showOnboarding: boolean = false;
  @State activeTab: number = 0; // 0 = records, 1 = settings
  @State inLiveView: boolean = false;
  @State inSettingsSubPage: boolean = false;
  @State selectedSessionId: string = '';

  aboutToAppear(): void {
    const app = AppController.get();
    this.showOnboarding = !app.settings.onboarded;
    this.checkPendingImport();
  }

  onRevChanged(): void {
    this.checkPendingImport();
    if (this.inLiveView && AppController.hasInstance()) {
      const app = AppController.get();
      if (!app.listen.listening && !app.importStatus.active) {
        const sid = app.listen.sessionId;
        this.inLiveView = false;
        if (sid !== null && app.store.get(sid) !== null) {
          this.selectSession(sid);
        }
      }
    }
  }

  private checkPendingImport(): void {
    if (!AppController.hasInstance()) return;
    const app = AppController.get();
    if (app.pendingImportUri !== null) {
      const uri = app.pendingImportUri;
      app.pendingImportUri = null;
      this.showOnboarding = false;
      app.importAudioUri(uri).then((id: string | null) => {
        if (id !== null) this.inLiveView = true;
      });
    }
  }

  private p(): ColorPalette {
    return CicadaTheme.of(this.isDark);
  }

  private L(key: string): string {
    return this.rev >= 0 ? Strings.L(key) : Strings.L(key);
  }

  private selectSession(id: string): void {
    this.selectedSessionId = id;
    AppStorage.setOrCreate('cicadaSelectedSessionId', id);
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.showOnboarding) {
        OnboardingView({
          onFinish: () => {
            this.showOnboarding = false;
          },
          onOpenRecord: (id: string) => {
            this.showOnboarding = false;
            this.selectSession(id);
          }
        })
      } else if (this.inLiveView) {
        LiveListeningView({
          onBack: () => {
            this.inLiveView = false;
          },
          onEnded: (sid: string | null) => {
            this.inLiveView = false;
            if (sid !== null && AppController.get().store.get(sid) !== null) {
              this.selectSession(sid);
              this.activeTab = 0;
            }
          }
        })
      } else if (CicadaTheme.isWide(this.windowWidth)) {
        /* Tablet / Landscape / 2-in-1 Adaptive 2-Pane Split Layout (modeled on official iPad PadRoot) */
        Row({ space: 0 }) {
          Column() {
            HomeRecordsView({
              isPadSidebar: true,
              settingsActive: this.activeTab === 1,
              onOpenLive: () => { this.inLiveView = true; },
              onOpenRecord: (sid: string) => {
                this.activeTab = 0;
                this.selectSession(sid);
              },
              onOpenSettings: () => {
                this.activeTab = this.activeTab === 1 ? 0 : 1;
              },
              onOpenAiSettings: () => {
                AppStorage.setOrCreate('cicadaSettingsTarget', 'ai');
                this.activeTab = 1;
              }
            })
          }
          .width(Math.min(400, Math.max(340, Math.round(this.windowWidth * 0.32))))
          .height('100%')

          Column() {
            if (this.activeTab === 1) {
              SettingsView({
                onReopenOnboarding: () => { this.showOnboarding = true; },
                onSubPageChange: (sub: boolean) => { this.inSettingsSubPage = sub; }
              })
            } else {
              RecordDetailView({
                sessionId: this.selectedSessionId.length > 0
                  ? this.selectedSessionId
                  : (AppController.get().store.all().length > 0 ? AppController.get().store.all()[0].id : ''),
                showBack: false,
                onDeleted: () => { this.selectSession(''); },
                onRetranscribeStarted: () => { this.inLiveView = true; }
              })
            }
          }
          .layoutWeight(1)
          .height('100%')
          .border({ width: { left: 1 }, color: this.p().divider })
        }
        .width('100%')
        .height('100%')
      } else {
        /* Phone / Narrow Split-Screen Single-Pane Layout */
        if (this.activeTab === 1) {
          SettingsView({
            onReopenOnboarding: () => { this.showOnboarding = true; },
            onSubPageChange: (sub: boolean) => { this.inSettingsSubPage = sub; }
          })
        } else if (this.selectedSessionId.length > 0) {
          RecordDetailView({
            sessionId: this.selectedSessionId,
            showBack: true,
            onBack: () => { this.selectSession(''); },
            onDeleted: () => { this.selectSession(''); },
            onRetranscribeStarted: () => { this.inLiveView = true; }
          })
        } else {
          HomeRecordsView({
            onOpenLive: () => { this.inLiveView = true; },
            onOpenRecord: (sid: string) => { this.selectSession(sid); },
            onOpenAiSettings: () => { this.activeTab = 1; }
          })
        }
      }

      /* Floating Bottom Navigation Pill (Phone / narrow mode ONLY — Tablet uses iPad-style sidebar Settings button) */
      if (!this.showOnboarding && !this.inLiveView && !CicadaTheme.isWide(this.windowWidth) && !(this.activeTab === 1 && this.inSettingsSubPage) && this.selectedSessionId.length === 0) {
        Row({ space: 6 }) {
          Button(this.L('会议记录'))
            .height(44)
            .padding({ left: 22, right: 22 })
            .borderRadius(22)
            .fontSize(14)
            .fontWeight(this.activeTab === 0 ? FontWeight.Bold : FontWeight.Normal)
            .backgroundColor(this.activeTab === 0 ? this.p().ink : Color.Transparent)
            .fontColor(this.activeTab === 0 ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
            .onClick(() => { this.activeTab = 0; this.inSettingsSubPage = false; })

          Button(this.L('设置'))
            .height(44)
            .padding({ left: 22, right: 22 })
            .borderRadius(22)
            .fontSize(14)
            .fontWeight(this.activeTab === 1 ? FontWeight.Bold : FontWeight.Normal)
            .backgroundColor(this.activeTab === 1 ? this.p().ink : Color.Transparent)
            .fontColor(this.activeTab === 1 ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
            .onClick(() => { this.activeTab = 1; })
        }
        .padding(6)
        .backgroundColor(this.p().card)
        .borderRadius(28)
        .shadow({ radius: 18, color: '#2815171C', offsetX: 0, offsetY: 6 })
        .margin({ bottom: this.bottomSafe + 12 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.p().ground)
  }
}
