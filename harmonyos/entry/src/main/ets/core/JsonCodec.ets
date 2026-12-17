/*
 * Strict-ArkTS JSON parser and Mac-compatible serializer (sorted keys, "key" : value spacing,
 * optional escaped slashes, omitting null object fields) for byte-for-byte session.json parity.
 */

export enum JsonKind {
  Null = 0,
  Bool = 1,
  Number = 2,
  String = 3,
  Array = 4,
  Object = 5
}

export class JsonValue {
  readonly kind: JsonKind;
  readonly boolVal: boolean;
  readonly numVal: number;
  readonly strVal: string;
  readonly arrVal: JsonValue[];
  readonly objVal: Map<string, JsonValue>;

  private constructor(
    kind: JsonKind,
    boolVal: boolean = false,
    numVal: number = 0,
    strVal: string = '',
    arrVal: JsonValue[] = [],
    objVal: Map<string, JsonValue> = new Map<string, JsonValue>()
  ) {
    this.kind = kind;
    this.boolVal = boolVal;
    this.numVal = numVal;
    this.strVal = strVal;
    this.arrVal = arrVal;
    this.objVal = objVal;
  }

  static nullVal(): JsonValue {
    return new JsonValue(JsonKind.Null);
  }

  static bool(v: boolean): JsonValue {
    return new JsonValue(JsonKind.Bool, v);
  }

  static num(v: number): JsonValue {
    return new JsonValue(JsonKind.Number, false, v);
  }

  static str(v: string): JsonValue {
    return new JsonValue(JsonKind.String, false, 0, v);
  }

  static arr(items: JsonValue[]): JsonValue {
    return new JsonValue(JsonKind.Array, false, 0, '', items);
  }

  static obj(entries?: Map<string, JsonValue>): JsonValue {
    return new JsonValue(JsonKind.Object, false, 0, '', [], entries ?? new Map<string, JsonValue>());
  }

  asString(): string | null {
    return this.kind === JsonKind.String ? this.strVal : null;
  }

  asNumber(): number | null {
    return this.kind === JsonKind.Number ? this.numVal : null;
  }

  asInt(): number | null {
    return this.kind === JsonKind.Number ? Math.trunc(this.numVal) : null;
  }

  asBool(): boolean | null {
    return this.kind === JsonKind.Bool ? this.boolVal : null;
  }

  asArray(): JsonValue[] {
    return this.kind === JsonKind.Array ? this.arrVal : [];
  }

  asObject(): Map<string, JsonValue> | null {
    return this.kind === JsonKind.Object ? this.objVal : null;
  }

  get(key: string): JsonValue | null {
    if (this.kind !== JsonKind.Object) {
      return null;
    }
    const v = this.objVal.get(key);
    return v !== undefined ? v : null;
  }
}

export class JsonParseError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'JsonParseError';
  }
}

export class JsonCodec {
  static parse(text: string): JsonValue {
    const parser = new JsonParser(text);
    const val = parser.parseValue();
    parser.skipWs();
    if (!parser.eof()) {
      throw new JsonParseError('Trailing characters after JSON');
    }
    return val;
  }

  static parseObject(text: string): Map<string, JsonValue> | null {
    try {
      const v = JsonCodec.parse(text);
      return v.asObject();
    } catch (_e) {
      return null;
    }
  }

  static parseArray(text: string): JsonValue[] | null {
    try {
      const v = JsonCodec.parse(text);
      return v.kind === JsonKind.Array ? v.arrVal : null;
    } catch (_e) {
      return null;
    }
  }

  static write(value: JsonValue, pretty: boolean = true, slashes: boolean = true): string {
    const out: string[] = [];
    JsonCodec.emit(value, pretty, slashes, 0, out);
    return out.join('');
  }

  static writeObj(map: Map<string, JsonValue>, pretty: boolean = true, slashes: boolean = true): string {
    return JsonCodec.write(JsonValue.obj(map), pretty, slashes);
  }

  private static emit(v: JsonValue, pretty: boolean, slashes: boolean, depth: number, out: string[]): void {
    if (v.kind === JsonKind.Null) {
      out.push('null');
      return;
    }
    if (v.kind === JsonKind.Bool) {
      out.push(v.boolVal ? 'true' : 'false');
      return;
    }
    if (v.kind === JsonKind.Number) {
      if (!Number.isFinite(v.numVal)) {
        out.push('null');
      } else {
        out.push(String(v.numVal));
      }
      return;
    }
    if (v.kind === JsonKind.String) {
      out.push(JsonCodec.quote(v.strVal, slashes));
      return;
    }
    if (v.kind === JsonKind.Array) {
      if (v.arrVal.length === 0) {
        out.push('[]');
        return;
      }
      out.push('[');
      if (pretty) {
        out.push('\n');
      }
      for (let i = 0; i < v.arrVal.length; i++) {
        if (i > 0) {
          out.push(pretty ? ',\n' : ',');
        }
        if (pretty) {
          out.push(JsonCodec.indent(depth + 1));
        }
        JsonCodec.emit(v.arrVal[i], pretty, slashes, depth + 1, out);
      }
      if (pretty) {
        out.push('\n' + JsonCodec.indent(depth));
      }
      out.push(']');
      return;
    }
    if (v.kind === JsonKind.Object) {
      const keys: string[] = [];
      v.objVal.forEach((val: JsonValue, k: string) => {
        if (val.kind !== JsonKind.Null) {
          keys.push(k);
        }
      });
      keys.sort();
      if (keys.length === 0) {
        out.push('{}');
        return;
      }
      out.push('{');
      if (pretty) {
        out.push('\n');
      }
      for (let i = 0; i < keys.length; i++) {
        if (i > 0) {
          out.push(pretty ? ',\n' : ',');
        }
        if (pretty) {
          out.push(JsonCodec.indent(depth + 1));
        }
        const k = keys[i];
        out.push(JsonCodec.quote(k, slashes));
        out.push(pretty ? ' : ' : ':');
        const child = v.objVal.get(k);
        JsonCodec.emit(child !== undefined ? child : JsonValue.nullVal(), pretty, slashes, depth + 1, out);
      }
      if (pretty) {
        out.push('\n' + JsonCodec.indent(depth));
      }
      out.push('}');
    }
  }

  private static indent(level: number): string {
    let s = '';
    for (let i = 0; i < level; i++) {
      s += '  ';
    }
    return s;
  }

  static quote(s: string, slashes: boolean): string {
    let start = 0;
    const out: string[] = ['"'];
    for (let i = 0; i < s.length; i++) {
      const ch = s.charCodeAt(i);
      if (ch >= 0x20 && ch !== 0x22 && ch !== 0x5c && (!slashes || ch !== 0x2f)) continue;
      if (i > start) out.push(s.substring(start, i));
      start = i + 1;
      if (ch === 0x22) {
        out.push('\\"');
      } else if (ch === 0x5c) {
        out.push('\\\\');
      } else if (ch === 0x2f && slashes) {
        out.push('\\/');
      } else if (ch === 0x08) {
        out.push('\\b');
      } else if (ch === 0x0c) {
        out.push('\\f');
      } else if (ch === 0x0a) {
        out.push('\\n');
      } else if (ch === 0x0d) {
        out.push('\\r');
      } else if (ch === 0x09) {
        out.push('\\t');
      } else if (ch < 0x20) {
        const hex = ch.toString(16).padStart(4, '0');
        out.push('\\u' + hex);
      }
    }
    if (start < s.length) out.push(s.substring(start));
    out.push('"');
    return out.join('');
  }
}

class JsonParser {
  private readonly text: string;
  private pos: number = 0;

  constructor(text: string) {
    this.text = text;
  }

  eof(): boolean {
    return this.pos >= this.text.length;
  }

  skipWs(): void {
    while (this.pos < this.text.length) {
      const c = this.text.charCodeAt(this.pos);
      if (c === 0x20 || c === 0x09 || c === 0x0a || c === 0x0d) {
        this.pos++;
      } else {
        break;
      }
    }
  }

  parseValue(): JsonValue {
    this.skipWs();
    if (this.eof()) {
      throw new JsonParseError('Unexpected end of JSON');
    }
    const c = this.text.charAt(this.pos);
    if (c === '{') {
      return this.parseObject();
    }
    if (c === '[') {
      return this.parseArray();
    }
    if (c === '"') {
      return JsonValue.str(this.parseString());
    }
    if (c === 't') {
      this.expect('true');
      return JsonValue.bool(true);
    }
    if (c === 'f') {
      this.expect('false');
      return JsonValue.bool(false);
    }
    if (c === 'n') {
      this.expect('null');
      return JsonValue.nullVal();
    }
    if (c === '-' || (c >= '0' && c <= '9')) {
      return JsonValue.num(this.parseNumber());
    }
    throw new JsonParseError('Unexpected character: ' + c);
  }

  private expect(lit: string): void {
    if (this.text.substring(this.pos, this.pos + lit.length) !== lit) {
      throw new JsonParseError('Expected ' + lit);
    }
    this.pos += lit.length;
  }

  private parseObject(): JsonValue {
    this.pos++;
    const map = new Map<string, JsonValue>();
    this.skipWs();
    if (!this.eof() && this.text.charAt(this.pos) === '}') {
      this.pos++;
      return JsonValue.obj(map);
    }
    while (true) {
      this.skipWs();
      if (this.eof() || this.text.charAt(this.pos) !== '"') {
        throw new JsonParseError('Expected string key');
      }
      const key = this.parseString();
      this.skipWs();
      if (this.eof() || this.text.charAt(this.pos) !== ':') {
        throw new JsonParseError('Expected colon');
      }
      this.pos++;
      const val = this.parseValue();
      map.set(key, val);
      this.skipWs();
      if (this.eof()) {
        throw new JsonParseError('Unterminated object');
      }
      const sep = this.text.charAt(this.pos);
      if (sep === '}') {
        this.pos++;
        return JsonValue.obj(map);
      }
      if (sep !== ',') {
        throw new JsonParseError('Expected comma or }');
      }
      this.pos++;
    }
  }

  private parseArray(): JsonValue {
    this.pos++;
    const list: JsonValue[] = [];
    this.skipWs();
    if (!this.eof() && this.text.charAt(this.pos) === ']') {
      this.pos++;
      return JsonValue.arr(list);
    }
    while (true) {
      list.push(this.parseValue());
      this.skipWs();
      if (this.eof()) {
        throw new JsonParseError('Unterminated array');
      }
      const sep = this.text.charAt(this.pos);
      if (sep === ']') {
        this.pos++;
        return JsonValue.arr(list);
      }
      if (sep !== ',') {
        throw new JsonParseError('Expected comma or ]');
      }
      this.pos++;
    }
  }

  private parseString(): string {
    this.pos++;
    const out: string[] = [];
    while (this.pos < this.text.length) {
      const c = this.text.charAt(this.pos++);
      if (c === '"') {
        return out.join('');
      }
      if (c === '\\') {
        if (this.pos >= this.text.length) {
          throw new JsonParseError('Unterminated escape');
        }
        const e = this.text.charAt(this.pos++);
        if (e === '"' || e === '\\' || e === '/') {
          out.push(e);
        } else if (e === 'b') {
          out.push('\b');
        } else if (e === 'f') {
          out.push('\f');
        } else if (e === 'n') {
          out.push('\n');
        } else if (e === 'r') {
          out.push('\r');
        } else if (e === 't') {
          out.push('\t');
        } else if (e === 'u') {
          const hex = this.text.substring(this.pos, this.pos + 4);
          if (hex.length < 4) {
            throw new JsonParseError('Short unicode escape');
          }
          const code = parseInt(hex, 16);
          if (Number.isNaN(code)) {
            throw new JsonParseError('Invalid unicode escape');
          }
          out.push(String.fromCharCode(code));
          this.pos += 4;
        } else {
          out.push(e);
        }
      } else {
        out.push(c);
      }
    }
    throw new JsonParseError('Unterminated string');
  }

  private parseNumber(): number {
    const start = this.pos;
    if (this.text.charAt(this.pos) === '-') {
      this.pos++;
    }
    while (this.pos < this.text.length && this.text.charAt(this.pos) >= '0' && this.text.charAt(this.pos) <= '9') {
      this.pos++;
    }
    if (this.pos < this.text.length && this.text.charAt(this.pos) === '.') {
      this.pos++;
      while (this.pos < this.text.length && this.text.charAt(this.pos) >= '0' && this.text.charAt(this.pos) <= '9') {
        this.pos++;
      }
    }
    if (this.pos < this.text.length && (this.text.charAt(this.pos) === 'e' || this.text.charAt(this.pos) === 'E')) {
      this.pos++;
      if (this.pos < this.text.length && (this.text.charAt(this.pos) === '+' || this.text.charAt(this.pos) === '-')) {
        this.pos++;
      }
      while (this.pos < this.text.length && this.text.charAt(this.pos) >= '0' && this.text.charAt(this.pos) <= '9') {
        this.pos++;
      }
    }
    const raw = this.text.substring(start, this.pos);
    const num = Number(raw);
    if (Number.isNaN(num)) {
      throw new JsonParseError('Invalid number: ' + raw);
    }
    return num;
  }
}

export function jObjGetStr(m: Map<string, JsonValue> | null, key: string): string | null {
  if (!m) {
    return null;
  }
  const v = m.get(key);
  return v !== undefined ? v.asString() : null;
}

export function jObjGetNum(m: Map<string, JsonValue> | null, key: string): number | null {
  if (!m) {
    return null;
  }
  const v = m.get(key);
  return v !== undefined ? v.asNumber() : null;
}

export function jObjGetInt(m: Map<string, JsonValue> | null, key: string): number | null {
  if (!m) {
    return null;
  }
  const v = m.get(key);
  return v !== undefined ? v.asInt() : null;
}

export function jObjGetBool(m: Map<string, JsonValue> | null, key: string): boolean | null {
  if (!m) {
    return null;
  }
  const v = m.get(key);
  return v !== undefined ? v.asBool() : null;
}

export function jObjGetArr(m: Map<string, JsonValue> | null, key: string): JsonValue[] {
  if (!m) {
    return [];
  }
  const v = m.get(key);
  return v !== undefined ? v.asArray() : [];
}

export function jObjGetObj(m: Map<string, JsonValue> | null, key: string): Map<string, JsonValue> | null {
  if (!m) {
    return null;
  }
  const v = m.get(key);
  return v !== undefined ? v.asObject() : null;
}
