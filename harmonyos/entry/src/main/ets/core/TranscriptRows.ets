import { Session, TranscriptLine } from './Models';
import { SpeakerLabels } from './Speakers';
import { TranscriptSearch } from './TranscriptSearch';

export class TranscriptRow {
  static readonly PAGE = 24;
  readonly line: TranscriptLine;
  readonly name: string;
  readonly number: number | null;
  readonly position: number;

  constructor(line: TranscriptLine, name: string, number: number | null, position: number) {
    this.line = line;
    this.name = name;
    this.number = number;
    this.position = position;
  }

  static visible(session: Session, query: string, limit: number): TranscriptRow[] {
    const terms = TranscriptSearch.terms(query, session.notes?.terms ?? []);
    const numbers = SpeakerLabels.numbers(session.lines);
    const names = SpeakerLabels.names(session);
    const rows: TranscriptRow[] = [];
    for (let i = 0; i < session.lines.length && rows.length < limit; i++) {
      const line = session.lines[i];
      if (terms.length > 0 && !TranscriptSearch.matchesLine(line, terms)) continue;
      rows.push(new TranscriptRow(line, SpeakerLabels.speakerName(line, numbers, names),
        numbers.get(line.id) ?? null, rows.length + 1));
    }
    return rows;
  }
}
