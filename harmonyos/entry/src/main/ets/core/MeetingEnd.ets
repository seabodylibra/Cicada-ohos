/*
 * Automatic silence / end-of-meeting watcher with prompt countdown, auto-end, or disabled modes.
 */

export enum SilenceMode {
  Prompt = 'prompt',
  End = 'end',
  Off = 'off'
}

export function silenceModeOf(key: string): SilenceMode {
  if (key === 'end') return SilenceMode.End;
  if (key === 'off') return SilenceMode.Off;
  return SilenceMode.Prompt;
}

export class MeetingEndConfig {
  readonly silence: SilenceMode;
  readonly silenceAfter: number;
  readonly countdown: number;

  constructor(silence: SilenceMode = SilenceMode.Prompt, silenceAfter: number = 600.0, countdown: number = 60.0) {
    this.silence = silence;
    this.silenceAfter = silenceAfter;
    this.countdown = countdown;
  }
}

export enum MeetingEndReason {
  Silence = 'silence',
  NobodySpoke = 'nobodySpoke'
}

export class PendingEnd {
  readonly reason: MeetingEndReason;
  readonly deadline: number;

  constructor(reason: MeetingEndReason, deadline: number) {
    this.reason = reason;
    this.deadline = deadline;
  }
}

export class MeetingEndWatch {
  config: MeetingEndConfig;
  pending: PendingEnd | null = null;
  lastSpeech: number;

  constructor(config: MeetingEndConfig, startSec: number) {
    this.config = config;
    this.lastSpeech = startSec;
  }

  heard(nowSec: number): void {
    this.lastSpeech = nowSec;
    if (this.pending !== null && this.pending.reason === MeetingEndReason.Silence) {
      this.pending = null;
    }
  }

  keepGoing(nowSec: number): void {
    this.pending = null;
    this.lastSpeech = nowSec;
  }

  tick(nowSec: number, said: boolean): MeetingEndReason | null {
    if (!said) {
      this.pending = null;
      if (this.config.silence !== SilenceMode.Off && nowSec - this.lastSpeech >= this.config.silenceAfter) {
        return MeetingEndReason.NobodySpoke;
      }
      return null;
    }
    if (this.pending === null && this.config.silence !== SilenceMode.Off && nowSec - this.lastSpeech >= this.config.silenceAfter) {
      if (this.config.silence === SilenceMode.End) {
        return MeetingEndReason.Silence;
      }
      this.pending = new PendingEnd(MeetingEndReason.Silence, nowSec + this.config.countdown);
    }
    if (this.config.silence === SilenceMode.Off && this.pending !== null) {
      this.pending = null;
    }
    if (this.pending !== null && nowSec >= this.pending.deadline) {
      const r = this.pending.reason;
      this.pending = null;
      return r;
    }
    return null;
  }
}
