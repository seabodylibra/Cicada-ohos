/*
 * Crash-safe atomic SessionStore managing Sessions/<id>/session.json and original audio files,
 * with automatic interrupted-session recovery on startup and debounced disk flushing.
 */

import { JsonCodec } from './JsonCodec';
import { LineFix, MeetingNotes, Session, TranscriptLine, VoiceGuess } from './Models';
import { Strings } from './Strings';
import { Log } from './Support';

export interface StorageBackend {
  listSessionDirs(): string[];
  readText(path: string): string | null;
  writeAtomic(path: string, content: string): boolean;
  deleteDir(path: string): void;
  exists(path: string): boolean;
  sessionsRoot(): string;
}

export class MemoryStorageBackend implements StorageBackend {
  private files: Map<string, string> = new Map<string, string>();
  private dirs: Set<string> = new Set<string>();

  sessionsRoot(): string {
    return '/mem/Sessions';
  }

  listSessionDirs(): string[] {
    const out: string[] = [];
    this.dirs.forEach((d: string) => out.push(d));
    return out;
  }

  readText(path: string): string | null {
    return this.files.get(path) ?? null;
  }

  writeAtomic(path: string, content: string): boolean {
    this.files.set(path, content);
    const parts = path.split('/');
    if (parts.length >= 2) {
      this.dirs.add(parts.slice(0, parts.length - 1).join('/'));
    }
    return true;
  }

  deleteDir(path: string): void {
    this.dirs.delete(path);
    const prefix = path + '/';
    const toDelete: string[] = [];
    this.files.forEach((_v: string, k: string) => {
      if (k.startsWith(prefix)) toDelete.push(k);
    });
    for (let i = 0; i < toDelete.length; i++) {
      this.files.delete(toDelete[i]);
    }
  }

  exists(path: string): boolean {
    return this.files.has(path);
  }
}

export class HeardLineMatch {
  readonly sessionId: string;
  readonly line: TranscriptLine;

  constructor(sessionId: string, line: TranscriptLine) {
    this.sessionId = sessionId;
    this.line = line;
  }
}

export class SessionStore {
  private readonly backend: StorageBackend;
  private sessions: Map<string, Session> = new Map<string, Session>();
  private dirty: Set<string> = new Set<string>();
  private pendingTimer: number | null = null;
  private listeners: ((id: string) => void)[] = [];

  liveId: string | null = null;
  loaded: boolean = false;

  constructor(backend: StorageBackend, loadNow: boolean = true) {
    this.backend = backend;
    if (loadNow) {
      this.load();
    }
  }

  onChange(listener: (id: string) => void): void {
    this.listeners.push(listener);
  }

  private fire(id: string): void {
    const snap = this.listeners.slice();
    for (let i = 0; i < snap.length; i++) {
      snap[i](id);
    }
  }

  folderPath(id: string): string {
    return `${this.backend.sessionsRoot()}/${id}`;
  }

  sessionFilePath(id: string): string {
    return `${this.folderPath(id)}/session.json`;
  }

  private gapCache: Map<string, string> = new Map<string, string>();

  gaps(id: string): string {
    if (!this.gapCache.has(id)) {
      this.gapCache.set(id, this.backend.readText(this.folderPath(id) + '/gaps.txt') ?? '');
    }
    return this.gapCache.get(id) ?? '';
  }

  saveGaps(id: string, summary: string): void {
    if (!this.sessions.has(id)) return;
    this.gapCache.set(id, summary);
    this.backend.writeAtomic(this.folderPath(id) + '/gaps.txt', summary);
  }

  audioWavPath(id: string): string {
    return `${this.folderPath(id)}/system.wav`;
  }

  audioM4aPath(id: string): string {
    return `${this.folderPath(id)}/system.m4a`;
  }

  existingAudioPath(id: string): string | null {
    const wav = this.audioWavPath(id);
    if (this.backend.exists(wav)) return wav;
    const m4a = this.audioM4aPath(id);
    if (this.backend.exists(m4a)) return m4a;
    const aac = `${this.folderPath(id)}/system.aac`;
    if (this.backend.exists(aac)) return aac;
    return null;
  }

  load(): void {
    const dirs = this.backend.listSessionDirs();
    for (let i = 0; i < dirs.length; i++) {
      const file = `${dirs[i]}/session.json`;
      const raw = this.backend.readText(file);
      if (raw === null) continue;
      try {
        const s = Session.read(raw);
        if (s === null) continue;
        if (s.endedAtMs === null) {
          const lastT = s.lines.length > 0 ? s.lines[s.lines.length - 1].t : 0.0;
          s.endedAtMs = s.startedAtMs + Math.trunc((lastT + 5.0) * 1000);
          if (!s.hasAudio && this.existingAudioPath(s.id) !== null) {
            s.hasAudio = true;
          }
          this.dirty.add(s.id);
          Log.d(`store: recovered interrupted session ${s.id}`);
        }
        if (!this.sessions.has(s.id)) {
          this.sessions.set(s.id, s);
        }
      } catch (_e) {
        Log.d(`store: skipped unreadable session dir ${dirs[i]}`);
      }
    }
    this.loaded = true;
    this.flush();
    this.fire('');
  }

  all(): Session[] {
    const list: Session[] = [];
    this.sessions.forEach((s: Session) => list.push(s));
    list.sort((a: Session, b: Session) => b.startedAtMs - a.startedAtMs);
    return list;
  }

  get(id: string): Session | null {
    return this.sessions.get(id) ?? null;
  }

  lines(id: string): TranscriptLine[] {
    const s = this.sessions.get(id);
    return s !== undefined ? s.lines.map((l: TranscriptLine) => l.copy()) : [];
  }

  begin(atMs: number = Date.now()): Session {
    const d = new Date(atMs);
    const id = `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, '0')}${String(d.getDate()).padStart(2, '0')}-${String(d.getHours()).padStart(2, '0')}${String(d.getMinutes()).padStart(2, '0')}${String(d.getSeconds()).padStart(2, '0')}`;
    if (this.sessions.has(id) || this.backend.exists(this.sessionFilePath(id))) return this.begin(atMs + 1000);
    const s = new Session(id, SessionStore.defaultTitle(atMs), Math.floor(atMs / 1000) * 1000);
    this.sessions.set(id, s);
    this.liveId = id;
    this.markDirty(id);
    this.fire(id);
    return s;
  }

  append(id: string, line: TranscriptLine): void {
    this.mutate(id, (s: Session) => {
      s.lines.push(line);
    });
  }

  replace(id: string, line: TranscriptLine): void {
    this.mutate(id, (s: Session) => {
      for (let i = 0; i < s.lines.length; i++) {
        if (s.lines[i].id === line.id) {
          line.fixes = s.lines[i].fixes;
          s.lines[i] = line;
          break;
        }
      }
    });
  }

  setFixes(id: string, lineId: string, fixes: LineFix[]): void {
    const s = this.sessions.get(id);
    if (s === undefined) return;
    for (let i = 0; i < s.lines.length; i++) {
      if (s.lines[i].id === lineId) {
        s.lines[i].fixes = fixes.length === 0 ? null : fixes.map((f: LineFix) => f.copy());
        this.markDirty(id);
        this.fire(id);
        return;
      }
    }
  }

  lineHeard(text: string): HeardLineMatch | null {
    const ids: string[] = [];
    if (this.liveId !== null) ids.push(this.liveId);
    this.sessions.forEach((s: Session) => {
      if (s.importing === true && !ids.includes(s.id)) ids.push(s.id);
    });
    for (let i = 0; i < ids.length; i++) {
      const s = this.sessions.get(ids[i]);
      if (s === undefined) continue;
      for (let j = s.lines.length - 1; j >= 0; j--) {
        if (s.lines[j].src === text) {
          return new HeardLineMatch(s.id, s.lines[j].copy());
        }
      }
    }
    return null;
  }

  line(id: string, lineId: string): TranscriptLine | null {
    const s = this.sessions.get(id);
    if (s === undefined) return null;
    for (let i = 0; i < s.lines.length; i++) {
      if (s.lines[i].id === lineId) return s.lines[i].copy();
    }
    return null;
  }

  setNotes(id: string, notes: MeetingNotes): void {
    this.mutate(id, (s: Session) => {
      s.notes = notes;
    });
  }

  rename(id: string, title: string): void {
    this.mutate(id, (s: Session) => {
      const t = title.trim();
      if (t === SessionStore.displayTitle(s)) return;
      if (t.length === 0) {
        s.title = SessionStore.defaultTitle(s.startedAtMs);
        s.renamed = false;
      } else {
        s.title = t;
        s.renamed = true;
      }
    });
  }

  setVoiceName(id: string, voice: number, name: string | null): void {
    this.mutate(id, (s: Session) => {
      const map = s.voiceNames !== null ? new Map<string, string>(s.voiceNames) : new Map<string, string>();
      if (name === null) map.delete(String(voice));
      else map.set(String(voice), name.trim());
      s.voiceNames = map;
    });
  }

  setVoiceGuesses(id: string, guesses: Map<number, VoiceGuess>, refuted: Map<number, string> = new Map<number, string>()): void {
    if (guesses.size === 0 && refuted.size === 0) return;
    this.mutate(id, (s: Session) => {
      const all = s.voiceGuesses !== null ? new Map<string, VoiceGuess>(s.voiceGuesses) : new Map<string, VoiceGuess>();
      refuted.forEach((name: string, v: number) => {
        const k = String(v);
        if (!guesses.has(v) && all.get(k)?.name === name) {
          all.delete(k);
        }
      });
      guesses.forEach((g: VoiceGuess, v: number) => {
        all.set(String(v), g);
      });
      s.voiceGuesses = all.size > 0 ? all : null;
    });
  }

  update(id: string, change: (s: Session) => void): void {
    this.mutate(id, change);
  }

  end(id: string, atMs: number | null = null): void {
    if (this.liveId === id) this.liveId = null;
    const s = this.sessions.get(id);
    if (s === undefined) return;
    s.endedAtMs = atMs !== null ? atMs : Date.now();
    if (s.lines.length === 0 && !s.hasAudio) {
      this.deleteNow(id);
    } else {
      this.markDirty(id);
      this.flush();
      this.fire(id);
    }
  }

  delete(id: string): void {
    if (id === this.liveId) {
      Log.d(`store: kept ${id}, it is live`);
      return;
    }
    this.deleteNow(id);
  }

  private deleteNow(id: string): void {
    this.gapCache.delete(id);
    this.sessions.delete(id);
    this.dirty.delete(id);
    this.backend.deleteDir(this.folderPath(id));
    this.fire(id);
  }

  importSession(session: Session): void {
    this.sessions.set(session.id, session);
    this.markDirty(session.id);
    this.flush();
    this.fire(session.id);
  }

  private mutate(id: string, change: (s: Session) => void): void {
    const s = this.sessions.get(id);
    if (s === undefined) return;
    change(s);
    this.markDirty(id);
    this.fire(id);
  }

  private markDirty(id: string): void {
    this.dirty.add(id);
    if (this.pendingTimer !== null) {
      clearTimeout(this.pendingTimer);
    }
    this.pendingTimer = setTimeout(() => {
      this.pendingTimer = null;
      this.flush();
    }, 1500) as number;
  }

  flush(): void {
    if (this.pendingTimer !== null) {
      clearTimeout(this.pendingTimer);
      this.pendingTimer = null;
    }
    const ids: string[] = [];
    this.dirty.forEach((id: string) => ids.push(id));
    this.dirty.clear();
    for (let i = 0; i < ids.length; i++) {
      const id = ids[i];
      const s = this.sessions.get(id);
      if (s === undefined) continue;
      const json = JsonCodec.write(s.toJson(), true, true);
      this.backend.writeAtomic(this.sessionFilePath(id), json);
    }
  }

  static defaultTitle(atMs: number): string {
    const d = new Date(atMs);
    return `会议 ${d.getMonth() + 1}月${d.getDate()}日 ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  }

  static displayTitle(s: Session): string {
    const isRenamed = s.renamed !== null ? s.renamed : !s.title.startsWith('会议 ');
    if (isRenamed) return s.title;
    const name = s.notes?.title;
    if ((!name || name.length === 0) && s.sourceFile !== null) {
      const dot = s.sourceFile.lastIndexOf('.');
      return dot > 0 ? s.sourceFile.substring(0, dot) : s.sourceFile;
    }
    const d = new Date(s.startedAtMs);
    const hhmm = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
    if (!name || name.length === 0) {
      return `${Strings.L('会议')} ${d.getMonth() + 1}月${d.getDate()}日 ${hhmm}`;
    }
    const sameYear = d.getFullYear() === new Date().getFullYear();
    const datePrefix = sameYear
      ? `${d.getMonth() + 1}月${d.getDate()}日`
      : `${d.getFullYear()}年${d.getMonth() + 1}月${d.getDate()}日`;
    return `${datePrefix} ${name}`;
  }

  static stamp(atMs: number): string {
    const d = new Date(atMs);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
  }
}
