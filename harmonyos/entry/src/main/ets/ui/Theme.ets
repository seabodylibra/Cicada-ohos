/*
 * Cicada official visual design tokens (light + dark mode) and responsive layout helpers.
 * Matches upstream Ui.kt Palette verbatim in light mode and extends cleanly for HarmonyOS dark mode.
 */

import { Strings } from '../core/Strings';

export class ColorPalette {
  readonly ground: string;
  readonly card: string;
  readonly ink: string;
  readonly body: string;
  readonly secondary: string;
  readonly tertiary: string;
  readonly line: string;
  readonly divider: string;
  readonly selected: string;
  readonly accent: string;
  readonly accentPale: string;
  readonly link: string;
  readonly ok: string;
  readonly okPale: string;
  readonly warn: string;
  readonly warnPale: string;
  readonly danger: string;
  readonly dangerPale: string;
  readonly scrim: string;
  readonly onScrim: string;

  constructor(
    ground: string,
    card: string,
    ink: string,
    body: string,
    secondary: string,
    tertiary: string,
    line: string,
    divider: string,
    selected: string,
    accent: string,
    accentPale: string,
    link: string,
    ok: string,
    okPale: string,
    warn: string,
    warnPale: string,
    danger: string,
    dangerPale: string,
    scrim: string,
    onScrim: string
  ) {
    this.ground = ground;
    this.card = card;
    this.ink = ink;
    this.body = body;
    this.secondary = secondary;
    this.tertiary = tertiary;
    this.line = line;
    this.divider = divider;
    this.selected = selected;
    this.accent = accent;
    this.accentPale = accentPale;
    this.link = link;
    this.ok = ok;
    this.okPale = okPale;
    this.warn = warn;
    this.warnPale = warnPale;
    this.danger = danger;
    this.dangerPale = dangerPale;
    this.scrim = scrim;
    this.onScrim = onScrim;
  }
}

export class SpeakerColors {
  readonly bg: string;
  readonly fg: string;

  constructor(bg: string, fg: string) {
    this.bg = bg;
    this.fg = fg;
  }
}

export class CicadaTheme {
  static readonly LIGHT = new ColorPalette(
    '#F3F4F6', '#FFFFFF', '#15171C', '#3D414A', '#5A5F6B', '#6B7080',
    '#E4E6EA', '#EEF0F2', '#E9EAED', '#E8552B', '#FDEBE4', '#B33B14',
    '#1E7B45', '#E3F3E8', '#8A5900', '#FFF4D6', '#B3261E', '#FBEAE8',
    '#EB15171C', '#D7D9DE'
  );

  static readonly DARK = new ColorPalette(
    '#0D0F13', '#171A21', '#F2F4F8', '#CFD4DF', '#9AA0AD', '#7B8292',
    '#2A2F3A', '#232833', '#242934', '#FF6B42', '#3A1F16', '#FF8B66',
    '#4CD084', '#163524', '#F5B841', '#382B10', '#F2746E', '#3A1B1A',
    '#EE101218', '#D7D9DE'
  );

  static of(isDark: boolean): ColorPalette {
    return isDark ? CicadaTheme.DARK : CicadaTheme.LIGHT;
  }

  static speakerColor(speakerNum: number | null, isDark: boolean): SpeakerColors {
    if (speakerNum === null || speakerNum <= 0) {
      return isDark ? new SpeakerColors('#262B36', '#C2C8D6') : new SpeakerColors('#E7E9EE', '#3F434C');
    }
    const idx = (speakerNum - 1) % 4;
    if (isDark) {
      if (idx === 0) return new SpeakerColors('#1B2F4D', '#8FB8FF');
      if (idx === 1) return new SpeakerColors('#42271A', '#FFA880');
      if (idx === 2) return new SpeakerColors('#183825', '#7BE0A0');
      return new SpeakerColors('#31204A', '#C9A4FF');
    }
    if (idx === 0) return new SpeakerColors('#DCE7F7', '#1F4E8C');
    if (idx === 1) return new SpeakerColors('#F6E2D6', '#8A3A16');
    if (idx === 2) return new SpeakerColors('#DFF0E4', '#1E6B3A');
    return new SpeakerColors('#EDE3F6', '#5B2E8A');
  }

  static isWide(windowWidthVp: number): boolean {
    return windowWidthVp >= 720;
  }

  static dayGroupLabel(epochMs: number): string {
    const d = new Date(epochMs);
    const now = new Date();
    const sameYear = d.getFullYear() === now.getFullYear();
    const sameMonth = sameYear && d.getMonth() === now.getMonth();
    if (sameMonth && d.getDate() === now.getDate()) {
      return Strings.L('今天');
    }
    const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
    if (d.getFullYear() === yesterday.getFullYear() &&
        d.getMonth() === yesterday.getMonth() &&
        d.getDate() === yesterday.getDate()) {
      return Strings.L('昨天');
    }
    if (sameYear) {
      return `${d.getMonth() + 1}月${d.getDate()}日`;
    }
    return `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日`;
  }
}
