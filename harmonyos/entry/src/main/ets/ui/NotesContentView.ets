/*
 * Reusable AI Meeting Notes renderer: Summary, Timeline Topics with clickable timestamp jump,
 * Key Points, Fishbone cause-effect card, Conclusions, To-dos with owner tags, and Terms.
 */

import { FishboneBranch, MeetingNotes, NoteItem, NoteTerm, NoteTopic } from '../core/Models';
import { Strings } from '../core/Strings';
import { Languages } from '../core/Support';
import { CicadaTheme, ColorPalette } from './Theme';

@Component
export struct NotesContentView {
  @Prop notes: MeetingNotes | null = null;
  @Prop isLive: boolean = false;
  @Prop isUpdating: boolean = false;
  @StorageProp('cicadaRev') rev: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  onSeekTime: ((sec: number) => void) | null = null;

  private L(key: string): string {
    return this.rev >= 0 ? Strings.L(key) : Strings.L(key);
  }

  private LF(key: string, ...args: Object[]): string {
    return this.rev >= 0 ? Strings.LF(key, ...args) : Strings.LF(key, ...args);
  }

  private p(): ColorPalette {
    return CicadaTheme.of(this.isDark);
  }

  build() {
    Column({ space: 16 }) {
      if (this.notes === null || this.notes.isEmpty) {
        Column({ space: 10 }) {
          Text(this.isUpdating ? this.L('正在整理纪要…') : (this.isLive ? this.L('正在聆听，稍后自动生成结构化纪要') : this.L('暂无纪要')))
            .fontSize(15)
            .fontColor(this.p().secondary)
          if (this.isLive) {
            Text(this.L('每 45 秒自动增量更新，长课堂（90–120 分钟）结束后自动分段汇总'))
              .fontSize(13)
              .fontColor(this.p().tertiary)
              .textAlign(TextAlign.Center)
          }
        }
        .width('100%')
        .padding({ top: 36, bottom: 36, left: 16, right: 16 })
        .alignItems(HorizontalAlign.Center)
      } else {
        /* Summary */
        if (this.notes.summary.length > 0) {
          Column({ space: 6 }) {
            Row({ space: 8 }) {
              Text(this.L('摘要'))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.p().secondary)
              if (this.isUpdating) {
                Text(this.L('更新中…'))
                  .fontSize(12)
                  .fontColor(this.p().accent)
              }
            }
            Text(this.notes.summary)
              .fontSize(16)
              .lineHeight(26)
              .fontColor(this.p().ink)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }

        /* Topics */
        if (this.notes.topics.length > 0) {
          Column({ space: 14 }) {
            Text(this.L('议题脉络'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.p().secondary)

            ForEach(this.notes.topics, (topic: NoteTopic, idx: number) => {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Text(Languages.clock(topic.start))
                    .fontSize(12)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.p().link)
                    .backgroundColor(this.p().accentPale)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .borderRadius(8)
                    .onClick(() => {
                      if (this.onSeekTime !== null) this.onSeekTime(topic.start);
                    })
                  Text(topic.title)
                    .fontSize(17)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.p().ink)
                    .layoutWeight(1)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                if (topic.summary.length > 0) {
                  Text(topic.summary)
                    .fontSize(15)
                    .lineHeight(23)
                    .fontColor(this.p().body)
                }

                ForEach(topic.points, (pt: string, pIdx: number) => {
                  Row({ space: 8 }) {
                    Text('•')
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.p().accent)
                    Text(pt)
                      .fontSize(15)
                      .lineHeight(23)
                      .fontColor(this.p().ink)
                      .layoutWeight(1)
                    if (topic.pointTime(pIdx) !== null) {
                      Text(Languages.clock(topic.pointTime(pIdx)!))
                        .fontSize(12)
                        .fontColor(this.p().tertiary)
                        .onClick(() => {
                          const t = topic.pointTime(pIdx);
                          if (t !== null && this.onSeekTime !== null) this.onSeekTime(t);
                        })
                    }
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)
                }, (pt: string, pIdx: number) => `${idx}_p_${pIdx}_${pt.length}`)

                /* Fishbone cause-effect card */
                if (topic.fishbone !== null && topic.fishbone.branches.length > 0) {
                  Column({ space: 6 }) {
                    Text(topic.fishbone.question)
                      .fontSize(14)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.p().ink)
                    ForEach(topic.fishbone.branches, (br: FishboneBranch, bi: number) => {
                      Row({ space: 8 }) {
                        Text(br.label)
                          .fontSize(13)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(this.p().link)
                        Text(br.detail)
                          .fontSize(13)
                          .fontColor(this.p().body)
                          .layoutWeight(1)
                      }
                      .width('100%')
                      .alignItems(VerticalAlign.Top)
                    }, (br: FishboneBranch, bi: number) => `${idx}_fb_${bi}_${br.label}`)
                  }
                  .width('100%')
                  .padding(12)
                  .backgroundColor(this.p().ground)
                  .borderRadius(14)
                  .alignItems(HorizontalAlign.Start)
                }
              }
              .width('100%')
              .padding({ bottom: 12 })
              .border({ width: { bottom: 1 }, color: this.p().divider })
              .alignItems(HorizontalAlign.Start)
            }, (topic: NoteTopic, idx: number) => `t_${idx}_${topic.title}_${topic.points.length}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }

        /* Conclusions */
        if (this.notes.conclusions.length > 0) {
          Column({ space: 8 }) {
            Text(this.L('结论'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.p().secondary)
            ForEach(this.notes.conclusions, (c: NoteItem, idx: number) => {
              Row({ space: 8 }) {
                Text('✓')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.p().ok)
                Text(c.text)
                  .fontSize(15)
                  .lineHeight(23)
                  .fontColor(this.p().ink)
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            }, (c: NoteItem, idx: number) => `c_${idx}_${c.text.length}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }

        /* Todos */
        if (this.notes.todos.length > 0) {
          Column({ space: 8 }) {
            Text(this.L('待办'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.p().secondary)
            ForEach(this.notes.todos, (td: NoteItem, idx: number) => {
              Row({ space: 8 }) {
                Text('☐')
                  .fontSize(15)
                  .fontColor(this.p().accent)
                Text(td.withOwner)
                  .fontSize(15)
                  .lineHeight(23)
                  .fontColor(this.p().ink)
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            }, (td: NoteItem, idx: number) => `td_${idx}_${td.text.length}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }

        /* Terms & Knowledge points */
        if (this.notes.terms.length > 0) {
          Column({ space: 8 }) {
            Text(this.L('人名和术语'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.p().secondary)
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.notes.terms, (term: NoteTerm, idx: number) => {
                Column({ space: 2 }) {
                  Text(term.name)
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.p().ink)
                  if (term.note.length > 0) {
                    Text(term.note)
                      .fontSize(12)
                      .fontColor(this.p().secondary)
                  }
                  if (term.heard.length > 0) {
                    Text(`误听：${term.heard.join('、')}`)
                      .fontSize(11)
                      .fontColor(this.p().link)
                  }
                }
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                .margin({ right: 8, bottom: 8 })
                .backgroundColor(this.p().ground)
                .borderRadius(12)
                .alignItems(HorizontalAlign.Start)
              }, (term: NoteTerm, idx: number) => `term_${idx}_${term.name}`)
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
      }
    }
    .width('100%')
  }
}
