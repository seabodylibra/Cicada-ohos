/*
 * Home & Meeting Records screen:
 * - Dynamic hero card (Start card / Live card / Import progress card)
 * - Audio source segmented switch (面对面 / 麦克风 vs 手机内部声音) & target language picker
 * - AI status warning banner
 * - Real-time search + filter chips (全部 / 有纪要 / 有待办)
 * - Day-grouped session history list with Obsidian export & audio indicators
 */

import { Session } from '../core/Models';
import { SessionStore } from '../core/SessionStore';
import { Strings } from '../core/Strings';
import { Lang, Languages } from '../core/Support';
import { TranscriptSearch } from '../core/TranscriptSearch';
import { AppController } from '../platform/AppController';
import { CicadaTheme, ColorPalette } from './Theme';

@Component
export struct HomeRecordsView {
  @StorageProp('cicadaRev') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('topSafeVp') topSafe: number = 38;
  @StorageProp('cicadaSelectedSessionId') selectedSessionId: string = '';

  @State searchText: string = '';
  @State showSearch: boolean = false;
  @State filterMode: string = 'all'; // 'all' | 'notes' | 'todos'
  @State showTargetPicker: boolean = false;

  onOpenLive: () => void = () => {};
  onOpenRecord: (sessionId: string) => void = () => {};
  onOpenAiSettings: () => void = () => {};

  private p(): ColorPalette {
    return CicadaTheme.of(this.isDark);
  }

  private filteredSessions(): Session[] {
    const _r = this.rev;
    const app = AppController.get();
    const all = app.store.all();
    const q = this.searchText.trim();
    const ql = q.toLowerCase();
    const out: Session[] = [];
    for (let i = 0; i < all.length; i++) {
      const s = all[i];
      if (this.filterMode === 'notes' && (s.notes === null || s.notes.isEmpty)) continue;
      if (this.filterMode === 'todos' && (s.notes === null || s.notes.todos.length === 0)) continue;
      if (q.length > 0) {
        const titleHit = SessionStore.displayTitle(s).toLowerCase().includes(ql);
        const summaryHit = (s.notes?.summary ?? '').toLowerCase().includes(ql);
        const terms = TranscriptSearch.terms(q, s.notes?.terms ?? []);
        const lineHit = TranscriptSearch.matches(s.lines, terms).length > 0;
        if (!titleHit && !summaryHit && !lineHit) continue;
      }
      out.push(s);
    }
    return out;
  }

  private targetLabel(): string {
    const app = AppController.get();
    if (app.settings.target === 'system') {
      return `${Strings.L('跟随系统')} (${Languages.targetDisplayName(app.settings.targetCode)})`;
    }
    return Languages.targetDisplayName(app.settings.target);
  }

  @Builder
  TargetPickerSheet() {
    Column({ space: 10 }) {
      Text(Strings.L('翻译目标语言'))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.p().ink)
        .padding({ bottom: 4 })

      Row() {
        Text(Strings.L('跟随系统'))
          .fontSize(15)
          .fontColor(this.p().ink)
          .layoutWeight(1)
        if (AppController.get().settings.target === 'system') {
          Text('✓').fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.p().accent)
        }
      }
      .width('100%')
      .padding({ top: 12, bottom: 12, left: 14, right: 14 })
      .backgroundColor(AppController.get().settings.target === 'system' ? this.p().accentPale : this.p().card)
      .borderRadius(14)
      .onClick(() => {
        const app = AppController.get();
        app.settings.target = 'system';
        app.saveSettings();
        this.showTargetPicker = false;
      })

      ForEach(Languages.targets, (lang: Lang) => {
        Row() {
          Text(lang.name)
            .fontSize(15)
            .fontColor(this.p().ink)
            .layoutWeight(1)
          Text(lang.code)
            .fontSize(12)
            .fontColor(this.p().tertiary)
            .margin({ right: 8 })
          if (AppController.get().settings.target === lang.code) {
            Text('✓').fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.p().accent)
          }
        }
        .width('100%')
        .padding({ top: 11, bottom: 11, left: 14, right: 14 })
        .backgroundColor(AppController.get().settings.target === lang.code ? this.p().accentPale : this.p().card)
        .borderRadius(14)
        .onClick(() => {
          const app = AppController.get();
          app.settings.target = lang.code;
          app.saveSettings();
          this.showTargetPicker = false;
        })
      }, (lang: Lang) => lang.code)
    }
    .width('100%')
    .padding(20)
    .backgroundColor(this.p().ground)
  }

  build() {
    Column() {
      /* Top header */
      Row({ space: 10 }) {
        Text(Strings.L('会议记录'))
          .fontSize(30)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.p().ink)
          .layoutWeight(1)

        Button(Strings.L('导入'))
          .height(38)
          .borderRadius(19)
          .backgroundColor(this.p().card)
          .fontColor(this.p().ink)
          .fontSize(14)
          .onClick(() => {
            AppController.get().pickAndImportAudio().then((id: string | null) => {
              if (id !== null) this.onOpenLive();
            });
          })

        Button(this.showSearch ? Strings.L('关闭') : Strings.L('搜索'))
          .height(38)
          .borderRadius(19)
          .backgroundColor(this.showSearch ? this.p().ink : this.p().card)
          .fontColor(this.showSearch ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().ink)
          .fontSize(14)
          .onClick(() => {
            this.showSearch = !this.showSearch;
            if (!this.showSearch) this.searchText = '';
          })
      }
      .width('100%')
      .padding({ left: 18, right: 18, top: this.topSafe + 10, bottom: 8 })
      .alignItems(VerticalAlign.Center)

      Scroll() {
        Column({ space: 14 }) {
          /* Active Import Card */
          if (AppController.get().importStatus.active) {
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                Row().width(8).height(8).borderRadius(4).backgroundColor(this.p().accent)
                Text(Strings.L('正在转写'))
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.p().link)
                Text(AppController.get().importStatus.fileName)
                  .fontSize(14)
                  .fontColor(this.p().ink)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
              }
              .width('100%')

              Progress({
                value: AppController.get().importStatus.doneSec,
                total: Math.max(1, AppController.get().importStatus.totalSec),
                type: ProgressType.Linear
              })
                .color(this.p().accent)
                .backgroundColor(this.p().selected)
                .width('100%')

              Row({ space: 10 }) {
                Text(`${Languages.clock(AppController.get().importStatus.doneSec)} / ${Languages.clock(AppController.get().importStatus.totalSec)}`)
                  .fontSize(12)
                  .fontColor(this.p().secondary)
                  .layoutWeight(1)
                Button(Strings.L('查看实时内容'))
                  .height(36)
                  .borderRadius(18)
                  .backgroundColor(this.p().ground)
                  .fontColor(this.p().ink)
                  .fontSize(13)
                  .onClick(() => this.onOpenLive())
              }
              .width('100%')
            }
            .width('100%')
            .padding(18)
            .backgroundColor(this.p().card)
            .borderRadius(24)
          } else if (AppController.get().listen.listening) {
            /* Active Live Listening Card */
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                Row().width(9).height(9).borderRadius(4.5).backgroundColor(this.p().accent)
                Text(`${Strings.L('正在听')} · ${Languages.clock(AppController.get().listen.heardSeconds)}`)
                  .fontSize(15)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.p().link)
                  .layoutWeight(1)
                if (AppController.get().keepAlive.isActive) {
                  Text(Strings.L('后台保活中'))
                    .fontSize(11)
                    .fontColor(this.p().ok)
                    .backgroundColor(this.p().okPale)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .borderRadius(8)
                }
              }
              .width('100%')

              Text(AppController.get().listen.sourceKind === 'playback'
                ? `${Strings.L('手机里的声音')} · → ${Languages.targetDisplayName(AppController.get().settings.targetCode)}`
                : `${Strings.L('面对面 / 麦克风')} · → ${Languages.targetDisplayName(AppController.get().settings.targetCode)}`)
                .fontSize(13)
                .fontColor(this.p().secondary)

              Button(Strings.L('回到正在听'))
                .width('100%')
                .height(48)
                .borderRadius(24)
                .backgroundColor(this.p().ink)
                .fontColor(this.isDark ? '#15171C' : '#FFFFFF')
                .fontWeight(FontWeight.Bold)
                .onClick(() => this.onOpenLive())
            }
            .width('100%')
            .padding(18)
            .backgroundColor(this.p().card)
            .borderRadius(24)
            .alignItems(HorizontalAlign.Start)
          } else {
            /* Ready-to-Start Card */
            Column({ space: 14 }) {
              if (AppController.get().autoEndedNotice !== null) {
                Text(AppController.get().autoEndedNotice!)
                  .fontSize(13)
                  .fontColor(this.p().link)
                  .backgroundColor(this.p().accentPale)
                  .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                  .borderRadius(12)
                  .width('100%')
              }

              /* Audio source segmented selector */
              Row({ space: 6 }) {
                Button(Strings.L('面对面 / 麦克风'))
                  .layoutWeight(1)
                  .height(40)
                  .borderRadius(20)
                  .fontSize(14)
                  .fontWeight(AppController.get().settings.source === 'mic' ? FontWeight.Bold : FontWeight.Normal)
                  .backgroundColor(AppController.get().settings.source === 'mic' ? this.p().ink : this.p().ground)
                  .fontColor(AppController.get().settings.source === 'mic' ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
                  .onClick(() => {
                    const app = AppController.get();
                    app.settings.source = 'mic';
                    app.saveSettings();
                  })

                Button(Strings.L('手机里的声音'))
                  .layoutWeight(1)
                  .height(40)
                  .borderRadius(20)
                  .fontSize(14)
                  .fontWeight(AppController.get().settings.source === 'playback' ? FontWeight.Bold : FontWeight.Normal)
                  .backgroundColor(AppController.get().settings.source === 'playback' ? this.p().ink : this.p().ground)
                  .fontColor(AppController.get().settings.source === 'playback' ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
                  .onClick(() => {
                    const app = AppController.get();
                    app.settings.source = 'playback';
                    app.saveSettings();
                  })
              }
              .width('100%')

              Text(AppController.get().settings.source === 'mic'
                ? Strings.L('采集麦克风现场发言，支持课堂 90–120 分钟后台连续录音、声纹分人与按住说话面对面同传。')
                : Strings.L('通过原生 OH_AVScreenCapture 采集手机播放的课程/直播声音（通话与加密音轨可能被系统屏蔽）。'))
                .fontSize(13)
                .lineHeight(20)
                .fontColor(this.p().secondary)

              /* Language pill */
              Row({ space: 8 }) {
                Text(`${Strings.L('自动识别')}  →  ${this.targetLabel()}`)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.p().ink)
                  .layoutWeight(1)
                Text('▾')
                  .fontSize(14)
                  .fontColor(this.p().tertiary)
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 11, bottom: 11 })
              .backgroundColor(this.p().ground)
              .borderRadius(16)
              .onClick(() => { this.showTargetPicker = true; })
              .bindSheet($$this.showTargetPicker, this.TargetPickerSheet(), {
                detents: [SheetSize.MEDIUM, SheetSize.LARGE],
                dragBar: true
              })

              if (AppController.get().startError !== null) {
                Text(AppController.get().startError!)
                  .fontSize(13)
                  .fontColor(this.p().danger)
                  .backgroundColor(this.p().dangerPale)
                  .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                  .borderRadius(12)
                  .width('100%')
              }

              /* Primary Start CTA */
              Button(Strings.L('开始听'))
                .width('100%')
                .height(54)
                .borderRadius(27)
                .backgroundColor(this.p().accent)
                .fontColor('#FFFFFF')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .onClick(async () => {
                  const ok = await AppController.get().startListening(AppController.get().settings.source);
                  if (ok) {
                    this.onOpenLive();
                  }
                })

              Row({ space: 10 }) {
                Button(Strings.L('导入录音转写'))
                  .layoutWeight(1)
                  .height(40)
                  .borderRadius(20)
                  .backgroundColor(this.p().ground)
                  .fontColor(this.p().ink)
                  .fontSize(13)
                  .onClick(() => {
                    AppController.get().pickAndImportAudio().then((id: string | null) => {
                      if (id !== null) this.onOpenLive();
                    });
                  })
                Button(Strings.L('试听示例会议'))
                  .layoutWeight(1)
                  .height(40)
                  .borderRadius(20)
                  .backgroundColor(this.p().ground)
                  .fontColor(this.p().ink)
                  .fontSize(13)
                  .onClick(() => {
                    AppController.get().playBundledSample().then((id: string | null) => {
                      if (id !== null) this.onOpenLive();
                    });
                  })
              }
              .width('100%')
            }
            .width('100%')
            .padding(18)
            .backgroundColor(this.p().card)
            .borderRadius(28)
            .alignItems(HorizontalAlign.Start)
          }

          /* AI Key / Health Banner */
          if (!AppController.get().ling.hasKey || AppController.get().ling.blocking !== null) {
            Row({ space: 12 }) {
              Column({ space: 3 }) {
                Text(!AppController.get().ling.hasKey ? Strings.L('尚未配置 AI 服务 Key') : AppController.get().ling.blocking!)
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.p().link)
                Text(Strings.L('支持 Ling、OpenRouter、ZenMux 及 OpenAI 兼容自建服务'))
                  .fontSize(12)
                  .fontColor(this.p().secondary)
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Button(Strings.L('去设置'))
                .height(36)
                .borderRadius(18)
                .backgroundColor(this.p().accentPale)
                .fontColor(this.p().link)
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .onClick(() => this.onOpenAiSettings())
            }
            .width('100%')
            .padding(16)
            .backgroundColor(this.p().card)
            .borderRadius(22)
          }

          /* Search & Filter bar */
          if (this.showSearch) {
            Column({ space: 10 }) {
              TextInput({ placeholder: Strings.L('搜索会议、人名、术语、全文内容…'), text: this.searchText })
                .onChange((val: string) => { this.searchText = val; })
                .height(44)
                .borderRadius(22)
                .backgroundColor(this.p().card)
                .fontColor(this.p().ink)

              Row({ space: 8 }) {
                ForEach([['all', Strings.L('全部')], ['notes', Strings.L('有纪要')], ['todos', Strings.L('有待办')]], (item: string[]) => {
                  Text(item[1])
                    .fontSize(13)
                    .fontWeight(this.filterMode === item[0] ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.filterMode === item[0] ? (this.isDark ? '#15171C' : '#FFFFFF') : this.p().secondary)
                    .backgroundColor(this.filterMode === item[0] ? this.p().ink : this.p().card)
                    .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                    .borderRadius(16)
                    .onClick(() => { this.filterMode = item[0]; })
                }, (item: string[]) => item[0])
              }
            }
            .width('100%')
          }

          /* History List */
          if (this.filteredSessions().length === 0) {
            Column({ space: 6 }) {
              Text(this.searchText.length > 0 ? Strings.L('没有匹配的会议记录') : Strings.L('还没有会议记录'))
                .fontSize(15)
                .fontColor(this.p().secondary)
              Text(Strings.L('点击上方「开始听」或「导入录音转写」开始你的第一场记录'))
                .fontSize(13)
                .fontColor(this.p().tertiary)
            }
            .width('100%')
            .padding({ top: 36, bottom: 36 })
            .alignItems(HorizontalAlign.Center)
          } else {
            Column({ space: 8 }) {
              Text(`${Strings.L('最近记录')} (${this.filteredSessions().length})`)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.p().secondary)
                .padding({ left: 6, top: 4 })

              ForEach(this.filteredSessions(), (s: Session) => {
                Column({ space: 6 }) {
                  Row({ space: 8 }) {
                    if (AppController.get().store.liveId === s.id) {
                      Row().width(8).height(8).borderRadius(4).backgroundColor(this.p().accent)
                    }
                    Text(SessionStore.displayTitle(s))
                      .fontSize(16)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.p().ink)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    Text(CicadaTheme.dayGroupLabel(s.startedAtMs))
                      .fontSize(12)
                      .fontColor(this.p().tertiary)
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)

                  if (s.notes !== null && s.notes.summary.length > 0) {
                    Text(s.notes.summary)
                      .fontSize(13)
                      .lineHeight(19)
                      .fontColor(this.p().secondary)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }

                  Row({ space: 8 }) {
                    Text(`${Languages.clock(s.durationSeconds)} · ${s.lines.length} 句`)
                      .fontSize(12)
                      .fontColor(this.p().tertiary)

                    if (s.hasAudio) {
                      Text(Strings.L('有录音'))
                        .fontSize(11)
                        .fontColor(this.p().body)
                        .backgroundColor(this.p().ground)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(6)
                    }
                    if (s.sourceFile !== null) {
                      Text(Strings.L('导入'))
                        .fontSize(11)
                        .fontColor(this.p().body)
                        .backgroundColor(this.p().ground)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(6)
                    }
                    if (s.notes !== null && s.notes.todos.length > 0) {
                      Text(`${s.notes.todos.length} 待办`)
                        .fontSize(11)
                        .fontColor(this.p().link)
                        .backgroundColor(this.p().accentPale)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(6)
                    }
                    if (AppController.get().folderExport.exportedFileFor(s.id) !== null) {
                      Text('Obsidian ✓')
                        .fontSize(11)
                        .fontColor(this.p().ok)
                        .backgroundColor(this.p().okPale)
                        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                        .borderRadius(6)
                    }
                  }
                  .width('100%')
                }
                .width('100%')
                .padding(16)
                .backgroundColor(this.selectedSessionId === s.id ? this.p().accentPale : this.p().card)
                .borderRadius(20)
                .alignItems(HorizontalAlign.Start)
                .onClick(() => {
                  if (AppController.get().store.liveId === s.id) {
                    this.onOpenLive();
                  } else {
                    this.onOpenRecord(s.id);
                  }
                })
              }, (s: Session) => `${s.id}_${s.lines.length}_${s.notes?.covered ?? 0}_${s.title}`)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 6, bottom: 100 })
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.p().ground)
  }
}
