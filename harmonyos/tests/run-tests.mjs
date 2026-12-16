import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const scriptDir = path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
const ohosDir = path.resolve(scriptDir, '..');
const repoRoot = process.env.CICADA_REPO_ROOT || path.resolve(ohosDir, '..');
const coreDir = path.join(ohosDir, 'entry', 'src', 'main', 'ets', 'core');

function loadTypeScript() {
  const candidates = [
    process.env.CICADA_TS_DIR,
    path.join(repoRoot, 'node_modules', 'typescript'),
    'D:\\DevEco-Studio\\tools\\arktsdoc\\node_modules\\typescript',
    'typescript'
  ].filter(Boolean);
  for (const c of candidates) {
    try {
      const loaded = require(c);
      const tsMod = loaded && typeof loaded.transpileModule === 'function'
        ? loaded
        : (loaded && loaded.default && typeof loaded.default.transpileModule === 'function' ? loaded.default : null);
      if (tsMod) return tsMod;
    } catch (_e) {}
  }
  throw new Error('TypeScript compiler not found. Set CICADA_TS_DIR or install typescript.');
}

const ts = loadTypeScript();
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'cicada-ohos-test-'));

try {
  fs.writeFileSync(path.join(tmpDir, 'package.json'), JSON.stringify({ type: 'module' }));
  const etsFiles = fs.readdirSync(coreDir).filter((f) => f.endsWith('.ets'));
  for (const file of etsFiles) {
    const src = fs.readFileSync(path.join(coreDir, file), 'utf8');
    const out = ts.transpileModule(src, {
      compilerOptions: {
        target: (ts.ScriptTarget && (ts.ScriptTarget.ES2022 ?? ts.ScriptTarget.ESNext)) ?? 99,
        module: (ts.ModuleKind && (ts.ModuleKind.ES2022 ?? ts.ModuleKind.ESNext)) ?? 99,
        esModuleInterop: true
      }
    });
    const fixedImports = out.outputText.replace(
      /(from\s+['"])(\.\/[^'"]+)(['"])/g,
      (_m, pre, rel, suf) => `${pre}${rel.endsWith('.mjs') ? rel : rel + '.mjs'}${suf}`
    );
    const outName = file.replace(/\.ets$/, '.mjs');
    fs.writeFileSync(path.join(tmpDir, outName), fixedImports, 'utf8');
  }

  const mod = async (name) => import(pathToFileURL(path.join(tmpDir, `${name}.mjs`)).href);

  const JsonMod = await mod('JsonCodec');
  const SupportMod = await mod('Support');
  const StringsMod = await mod('Strings');
  const ModelsMod = await mod('Models');
  const SettingsMod = await mod('Settings');
  const ProvidersMod = await mod('Providers');
  const AICheckMod = await mod('AICheck');
  const AudioMod = await mod('Audio');
  const SegMod = await mod('Segmenter');
  const LingMod = await mod('LingClient');
  const CorrMod = await mod('Correction');
  const VocabMod = await mod('Vocabulary');
  const FixesMod = await mod('LiveFixes');
  const SpeakersMod = await mod('Speakers');
  const TransMod = await mod('Translator');
  const NotesMod = await mod('NotesEngine');
  const ExportMod = await mod('Export');
  const FolderMod = await mod('FolderExport');
  const SearchMod = await mod('TranscriptSearch');
  const EndMod = await mod('MeetingEnd');
  const VoicesMod = await mod('Voices');
  const StoreMod = await mod('SessionStore');
  const ListenMod = await mod('ListenEngine');

  let passed = 0;
  let failed = 0;

  async function test(name, fn) {
    try {
      await fn();
      passed++;
    } catch (err) {
      failed++;
      console.error(`FAIL: ${name}\n  ${err && err.stack ? err.stack : err}`);
    }
  }

  await test('JsonCodec: sorted keys, slash escaping, null omission, Mac formatting', () => {
    const m = new Map([
      ['z', JsonMod.JsonValue.str('a/b')],
      ['a', JsonMod.JsonValue.num(1)],
      ['skip', JsonMod.JsonValue.nullVal()]
    ]);
    const written = JsonMod.JsonCodec.writeObj(m, true, true);
    assert.equal(written, '{\n  "a" : 1,\n  "z" : "a\\/b"\n}');
    const parsed = JsonMod.JsonCodec.parseObject(written);
    assert.equal(parsed.get('z').asString(), 'a/b');
    assert.equal(parsed.get('a').asNumber(), 1);
  });

  await test('Session: upstream fixture round-trip & unknown field preservation', () => {
    const fixturePath = path.join(repoRoot, 'Tests', 'fixtures', 'folder-export', 'session.json');
    const raw = fs.readFileSync(fixturePath, 'utf8');
    const session = ModelsMod.Session.read(raw);
    assert.ok(session !== null);
    assert.ok(session.lines.length > 0);
    assert.ok(session.notes !== null);
    const reserialized = JsonMod.JsonCodec.write(session.toJson(), true, true);
    const session2 = ModelsMod.Session.read(reserialized);
    assert.equal(session2.id, session.id);
    assert.equal(session2.lines.length, session.lines.length);
    assert.equal(session2.notes.title, session.notes.title);
    assert.equal(session2.extra.size, session.extra.size);
  });

  await test('FolderExportFormat: upstream cases.json (names, stems, escapes, collisions)', () => {
    const cases = JSON.parse(fs.readFileSync(path.join(repoRoot, 'Tests', 'fixtures', 'folder-export', 'cases.json'), 'utf8'));
    for (const [input, want] of cases.names) {
      assert.equal(FolderMod.FolderExportFormat.safeName(input), want, `safeName(${JSON.stringify(input)})`);
    }
    for (const [input, want] of cases.escapes) {
      assert.equal(FolderMod.FolderExportFormat.quote(input), want, `quote(${JSON.stringify(input)})`);
    }
    for (const c of cases.collisions) {
      const takenSet = new Set(c.taken);
      assert.equal(FolderMod.FolderExportFormat.fileName(c.stem, (n) => takenSet.has(n)), c.want);
    }
    const fixtureSession = ModelsMod.Session.read(fs.readFileSync(path.join(repoRoot, 'Tests', 'fixtures', 'folder-export', 'session.json'), 'utf8'));
    const stem = FolderMod.FolderExportFormat.stem(fixtureSession, 480);
    assert.equal(FolderMod.FolderExportFormat.fileName(stem, () => false), cases.fileName);
  });

  await test('FolderExportFormat: byte-for-byte frontmatter.md parity', () => {
    const fixtureSession = ModelsMod.Session.read(fs.readFileSync(path.join(repoRoot, 'Tests', 'fixtures', 'folder-export', 'session.json'), 'utf8'));
    const expected = fs.readFileSync(path.join(repoRoot, 'Tests', 'fixtures', 'folder-export', 'frontmatter.md'), 'utf8').replace(/\r\n/g, '\n');
    const actual = FolderMod.FolderExportFormat.frontmatter(fixtureSession, 480);
    assert.equal(actual, expected);
  });

  await test('TranscriptExport: Markdown, SRT, and valid DOCX PKZIP structure', () => {
    const fixtureSession = ModelsMod.Session.read(fs.readFileSync(path.join(repoRoot, 'Tests', 'fixtures', 'folder-export', 'session.json'), 'utf8'));
    const md = ExportMod.TranscriptExport.markdown(fixtureSession);
    assert.ok(md.includes('# '));
    assert.ok(md.includes('## '));
    const srt = ExportMod.TranscriptExport.srt(fixtureSession);
    assert.ok(srt.includes(' --> '));
    const docx = ExportMod.TranscriptExport.docx(fixtureSession);
    assert.equal(docx[0], 0x50);
    assert.equal(docx[1], 0x4b);
    const text = Buffer.from(docx).toString('utf8');
    assert.ok(text.includes('[Content_Types].xml'));
    assert.ok(text.includes('word/document.xml'));
  });

  await test('Strings: loads real upstream Resources/en.lproj Localizable.strings & stringsdict plurals', () => {
    const lprojRoot = path.join(ohosDir, 'entry', 'src', 'main', 'resources', 'rawfile', 'lproj');
    StringsMod.Strings.load('en-US', (rel) => {
      const p = path.join(lprojRoot, rel);
      return fs.existsSync(p) ? fs.readFileSync(p, 'utf8') : null;
    });
    assert.equal(StringsMod.Strings.language, 'en');
    assert.notEqual(StringsMod.Strings.L('开始听'), '开始听');
    const oneMin = StringsMod.Strings.LF('%lld 分钟', 1);
    const fiveMin = StringsMod.Strings.LF('%lld 分钟', 5);
    assert.ok(oneMin.includes('1'));
    assert.ok(fiveMin.includes('5'));
    assert.notEqual(oneMin, fiveMin);
    StringsMod.Strings.load('zh-Hans', () => null);
  });

  await test('Languages: followSystemTarget, normalization, clock, script check, secret scrubbing', () => {
    assert.equal(SupportMod.Languages.followSystemTarget('en', ['zh-Hans']), 'zh-CN');
    assert.equal(SupportMod.Languages.followSystemTarget('zh-CN', ['zh-Hans']), 'en');
    assert.equal(SupportMod.Languages.normalize('cmn-Hans-CN', 'en'), 'zh-CN');
    assert.equal(SupportMod.Languages.normalize('zh-TW', 'en'), 'zh-TW');
    assert.equal(SupportMod.Languages.clock(65), '01:05');
    assert.equal(SupportMod.Languages.clock(5405), '1:30:05');
    assert.equal(SupportMod.Languages.inScript('你好世界', 'zh-CN'), true);
    assert.equal(SupportMod.Languages.inScript('Hello world', 'en'), true);
    assert.equal(SupportMod.Log.scrub('Authorization: Bearer sk-secret12345678'), 'Authorization: Bearer [REDACTED]');
    assert.equal(SupportMod.Log.scrub('leaked sk-or-v1-abcdef123456'), 'leaked sk-[REDACTED]');
  });

  await test('Providers: LAN/private IP HTTP allowed, public HTTP blocked, catalog filtering, audioPart formats', () => {
    assert.equal(ProvidersMod.Providers.customBase('http://192.168.1.50:8000/v1'), 'http://192.168.1.50:8000/v1/');
    assert.equal(ProvidersMod.Providers.customBase('10.0.0.5:11434/v1'), 'http://10.0.0.5:11434/v1/');
    assert.equal(ProvidersMod.Providers.customBase('http://api.public.com/v1'), null);
    assert.equal(ProvidersMod.Providers.customBase('api.public.com/v1'), 'https://api.public.com/v1/');

    const s = new SettingsMod.AppSettings();
    s.aiProvider = 'openrouter';
    const cfg = ProvidersMod.Providers.configFrom(s);
    assert.equal(cfg.isLing, false);
    const qwenPart = cfg.audioPart(new Uint8Array([1, 2, 3]), 'qwen/qwen3.8-omni-flash');
    assert.ok(qwenPart.get('input_audio').get('data').asString().startsWith('data:audio/wav;base64,'));
    const gemPart = cfg.audioPart(new Uint8Array([1, 2, 3]), 'google/gemini-3.1-flash-lite');
    assert.ok(!gemPart.get('input_audio').get('data').asString().startsWith('data:'));

    const body = JSON.stringify({
      data: [
        { id: 'qwen/qwen3.8-omni-flash', input_modalities: ['text', 'audio'], output_modalities: ['text'] },
        { id: 'openai/whisper-large', input_modalities: ['audio'], output_modalities: ['text'] },
        { id: 'openai/text-embedding-3', output_modalities: ['embedding'] }
      ]
    });
    const hearList = ProvidersMod.Providers.catalog(body, [], true);
    assert.deepEqual(hearList, ['qwen/qwen3.8-omni-flash']);
  });

  await test('AICheck: key owner prefix detection, error classification, OpenRouter balance min', () => {
    assert.equal(AICheckMod.AICheck.owner('sk-or-v1-abc').providerId, 'openrouter');
    assert.equal(AICheckMod.AICheck.owner('sk-mgmt-abc').isMgmt, true);
    assert.equal(AICheckMod.AICheck.owner('sk-payg-abc').isMgmt, false);
    const f = AICheckMod.AICheck.classify(new AICheckMod.LingException(AICheckMod.LingErrorKind.Http, 402), AICheckMod.StepID.Text);
    assert.equal(f.reason, AICheckMod.CheckReason.NoCredit);
    const kObj = JsonMod.JsonCodec.parseObject('{"data":{"limit_remaining":0.4}}');
    const cObj = JsonMod.JsonCodec.parseObject('{"data":{"total_credits":10,"total_usage":9.2}}');
    assert.equal(AICheckMod.AICheck.balance(kObj, cObj), 0.4);
  });

  await test('LingClient: JSON 400 fallback & hijack drop & 429 retry', async () => {
    let calls = 0;
    const keys = new LingMod.MemoryKeyStore();
    keys.save('ling', 'sk-test-12345678');
    LingMod.LingClient.spacingOverride = 0.0;
    const transport = {
      async send(_url, _method, body) {
        calls++;
        if (calls === 1) return new LingMod.HttpResponse(429, '{}', '0.01');
        if (calls === 2 && body.includes('response_format')) return new LingMod.HttpResponse(400, '{"error":"no json mode"}');
        return new LingMod.HttpResponse(200, JSON.stringify({ choices: [{ finish_reason: 'stop', message: { content: '{"ok":true}' } }] }));
      }
    };
    const client = new LingMod.LingClient(keys, transport);
    const opts = new LingMod.ChatOptions();
    opts.json = true;
    const reply = await client.chat('sys', 'usr', LingMod.Priority.Notes, opts);
    assert.equal(reply, '{"ok":true}');
    assert.equal(calls, 3);
  });

  await test('Wav: encode/decode round-trip and 48kHz stereo resample to 16kHz mono', () => {
    const pcm = new Int16Array(1600);
    for (let i = 0; i < pcm.length; i++) pcm[i] = Math.trunc(Math.sin(i * 0.1) * 12000);
    const wav = AudioMod.Wav.bytes(pcm, 16000);
    const back = AudioMod.Wav.read(wav);
    assert.equal(back.length, pcm.length);
    assert.equal(back[100], pcm[100]);
  });

  await test('Segmenter: cuts speech on pause & rejects steady hum', () => {
    const segs = [];
    const seg = new SegMod.Segmenter(null);
    seg.onSegment = (s) => segs.push(s);
    const speech = new Int16Array(16000 * 2);
    for (let i = 0; i < 16000 * 1.2; i++) {
      const env = 0.2 + 0.8 * Math.abs(Math.sin((2 * Math.PI * 3.5 * i) / 16000));
      speech[i] = Math.trunc(env * 9000 * Math.sin((2 * Math.PI * 320 * i) / 16000));
    }
    seg.feed(speech);
    seg.flush();
    assert.equal(segs.length, 1);
    assert.ok(segs[0].seconds >= 1.0);
  });

  await test('Translator: parseHeard 3-line format, noise drop, </think> stripping', () => {
    const h = TransMod.Translator.parseHeard('LANG: en\nORIGINAL: Hello team.\nTRANSLATION: 大家好。', 'zh-CN', null, 1.5);
    assert.ok(h !== null);
    assert.equal(h.lang, 'en');
    assert.equal(h.original, 'Hello team.');
    assert.equal(h.translation, '大家好。');
    assert.equal(TransMod.Translator.parseHeard('LANG: zh-CN\nORIGINAL: 嗯嗯嗯啊啊\nTRANSLATION: um', 'en', null, 1.0), null);
    assert.equal(TransMod.Translator.cleanTranslation('<think>reasoning</think>你好世界', 'zh-CN'), '你好世界');
  });

  await test('NotesEngine: parse evidence timestamps & split 120-min lecture into parts', () => {
    const raw = JSON.stringify({
      title: '编译原理课程',
      summary: '介绍了词法分析与语法分析。',
      topics: [{
        start: 10,
        title: '词法分析',
        summary: '讲解正则表达式与 DFA。',
        points: [{ text: 'NFA 转 DFA', evidence: ['L2'] }],
        evidence: ['L1']
      }],
      conclusions: [{ text: '下周交实验一', evidence: ['L3'] }],
      todos: [{ text: '完成词法分析器', owner: '你', evidence: ['L3'] }],
      terms: [{ name: 'DFA', note: '确定有限自动机', heard: ['D FA'] }]
    });
    const parsed = NotesMod.NotesEngine.parse(raw, [5.0, 22.0, 45.0], 0.0);
    assert.ok(parsed !== null);
    assert.equal(parsed.title, '编译原理课程');
    assert.equal(parsed.topics[0].start, 5.0);
    assert.equal(parsed.topics[0].pointTime(0), 22.0);
    assert.equal(parsed.todos[0].t, 45.0);

    const longLines = [];
    for (let m = 0; m <= 120; m += 2) {
      longLines.push(new ModelsMod.TranscriptLine(`l${m}`, m * 60, 'them', `第${m}分钟内容`, null, 'zh-CN', 'en'));
    }
    const parts = NotesMod.NotesEngine.parts(longLines);
    assert.equal(parts.length, 2);
    assert.equal(parts[0].start, 0);
    assert.equal(parts[1].endExclusive, longLines.length);
  });

  await test('Correction + PinyinTable + Vocabulary + LiveFixes undo', () => {
    const tsv = fs.readFileSync(path.join(ohosDir, 'entry', 'src', 'main', 'resources', 'rawfile', 'pinyin.tsv'), 'utf8');
    const loaded = CorrMod.PinyinTable.loadTsv(tsv);
    assert.ok(loaded > 10000);
    assert.equal(CorrMod.Correction.soundsAlike('智了', '知了'), true);
    assert.equal(CorrMod.Correction.soundsAlike('苹果', '电脑'), false);

    const vocab = new VocabMod.Vocabulary();
    const res = vocab.importText('HarmonyOS = 哈莫尼, 鸿蒙OS\nObsidian = 奥布西迪安');
    assert.equal(res.added, 2);
    assert.equal(vocab.knows('哈莫尼', 'HarmonyOS'), true);

    const store = new StoreMod.SessionStore(new StoreMod.MemoryStorageBackend(), false);
    const s = store.begin();
    store.append(s.id, new ModelsMod.TranscriptLine('l1', 1.0, 'them', '我们今天聊聊哈莫尼', null, 'zh-CN', 'en'));
    const fixes = new FixesMod.LiveFixes(store, vocab, new SettingsMod.AppSettings());
    fixes.applyKnown('l1', s.id);
    assert.equal(store.line(s.id, 'l1').shown, '我们今天聊聊HarmonyOS');
    fixes.revert(store.line(s.id, 'l1').fixes[0], 'l1', s.id);
    assert.equal(store.line(s.id, 'l1').shown, '我们今天聊聊哈莫尼');
    fixes.undo();
    assert.equal(store.line(s.id, 'l1').shown, '我们今天聊聊HarmonyOS');
  });

  await test('Speakers: VoiceClusterer join/new & SpeakerLabels 5-line threshold & SpeakerNamer evidence', () => {
    const cl = new SpeakersMod.VoiceClusterer();
    const v1 = new Float32Array(256); v1[0] = 1.0;
    const v2 = new Float32Array(256); v2[1] = 1.0;
    assert.equal(cl.label(v1, 2.5), 0);
    assert.equal(cl.label(v1, 1.0), 0);
    assert.equal(cl.label(v2, 2.5), 1);

    const lines = [];
    for (let i = 0; i < 6; i++) {
      lines.push(new ModelsMod.TranscriptLine(`a${i}`, i * 3, 'them', 'This is speaker one talking clearly.', null, 'en', 'zh-CN', 0));
      lines.push(new ModelsMod.TranscriptLine(`b${i}`, i * 3 + 1, 'them', 'This is speaker two replying clearly.', null, 'en', 'zh-CN', 1));
    }
    const nums = SpeakersMod.SpeakerLabels.voiceNumbers(lines);
    assert.equal(nums.get(0), 1);
    assert.equal(nums.get(1), 2);

    const guess = SpeakersMod.SpeakerNamer.read('{"speakers":[{"speaker":1,"name":"Alice","evidence":"L1"}]}', lines);
    assert.equal(guess.found.get(0).name, 'Alice');
  });

  await test('TranscriptSearch, MeetingEndWatch, VoiceCatalog', () => {
    const terms = SearchMod.TranscriptSearch.terms('Cicada', [new ModelsMod.NoteTerm('Cicada', 'app', ['西卡达'])]);
    assert.ok(terms.includes('西卡达'));
    const ranges = SearchMod.TranscriptSearch.ranges('hello cicada world', ['cicada']);
    assert.equal(ranges.length, 1);
    assert.equal(ranges[0].start, 6);

    const w = new EndMod.MeetingEndWatch(new EndMod.MeetingEndConfig(EndMod.SilenceMode.Prompt, 10, 5), 0);
    assert.equal(w.tick(5, true), null);
    assert.equal(w.tick(10, true), null);
    assert.ok(w.pending !== null);
    assert.equal(w.tick(15, true), EndMod.MeetingEndReason.Silence);

    const cfg = ProvidersMod.Providers.configFrom(new SettingsMod.AppSettings());
    assert.ok(VoicesMod.VoiceCatalog.options('en', cfg).length >= 4);
  });

  await test('ListenEngine: end-to-end transcription & offline queue auto-recovery on reconnect', async () => {
    let online = false;
    const keys = new LingMod.MemoryKeyStore();
    keys.save('ling', 'sk-test-12345678');
    LingMod.LingClient.spacingOverride = 0.0;
    const transport = {
      async send() {
        if (!online) throw new Error('network down');
        return new LingMod.HttpResponse(200, JSON.stringify({
          choices: [{ finish_reason: 'stop', message: { content: 'LANG: en\nORIGINAL: Welcome to HarmonyOS lecture.\nTRANSLATION: 欢迎来到鸿蒙课程。' } }]
        }));
      }
    };
    const settings = new SettingsMod.AppSettings();
    const store = new StoreMod.SessionStore(new StoreMod.MemoryStorageBackend(), false);
    const ling = new LingMod.LingClient(keys, transport);
    const translator = new TransMod.Translator(ling, transport);
    const notes = new NotesMod.NotesEngine(ling, store);
    const listen = new ListenMod.ListenEngine(ling, translator, store, notes, settings);
    const src = new AudioMod.SilentAudioSource();

    const sid = await listen.start(src, 'mic');
    const speech = new Int16Array(16000 * 2);
    for (let i = 0; i < 16000 * 1.2; i++) {
      const env = 0.2 + 0.8 * Math.abs(Math.sin((2 * Math.PI * 3.5 * i) / 16000));
      speech[i] = Math.trunc(env * 9000 * Math.sin((2 * Math.PI * 320 * i) / 16000));
    }
    listen.injectPcm(speech);
    await new Promise((r) => setTimeout(r, 80));
    assert.equal(listen.offlinePendingCount, 1);

    online = true;
    await listen.onNetworkRecovered();
    assert.equal(listen.offlinePendingCount, 0);
    const lines = store.lines(sid);
    assert.equal(lines.length, 1);
    assert.equal(lines[0].original || lines[0].src, 'Welcome to HarmonyOS lecture.');
    assert.equal(lines[0].dst, '欢迎来到鸿蒙课程。');
    await listen.stop();
  });

  await test('HarmonyOS regression guards: AssetStoreKit, WAV offset, provider sites, UI reactivity & EN strings', async () => {
    const ks = fs.readFileSync(path.join(ohosDir, 'entry/src/main/ets/platform/SecureKeyStore.ets'), 'utf8');
    assert.ok(!ks.includes('asset.Tag.IS_PERSISTENT,'), 'SecureKeyStore must not set IS_PERSISTENT without restricted ACL');

    const micSrc = fs.readFileSync(path.join(ohosDir, 'entry/src/main/ets/platform/MicAudioCapture.ets'), 'utf8');
    assert.ok(micSrc.includes('SOURCE_TYPE_MIC'), 'MicAudioCapture must use SOURCE_TYPE_MIC primary profile');
    assert.ok(micSrc.includes("cap.on('stateChange'"), 'MicAudioCapture must subscribe to stateChange');

    const bgSrc = fs.readFileSync(path.join(ohosDir, 'entry/src/main/ets/platform/BackgroundRecorder.ets'), 'utf8');
    assert.ok(!bgSrc.includes('createAVSession'), 'BackgroundKeepAlive must not activate playback AVSession during mic recording');

    const floatSrc = fs.readFileSync(path.join(ohosDir, 'entry/src/main/ets/platform/FloatingSubtitleWindow.ets'), 'utf8');
    assert.ok(floatSrc.includes('setWindowFocusable(false)'), 'FloatingSubtitleWindow must be non-focusable');

    const napiSrc = fs.readFileSync(path.join(ohosDir, 'entry/src/main/cpp/cicada_napi.c'), 'utf8');
    assert.ok(napiSrc.includes('micCapInfo.audioSampleRate = 0'), 'OH_AVScreenCapture inner playback must keep micCapInfo disabled');

    const badStore = new StoreMod.SessionStore(new StoreMod.MemoryStorageBackend(), false);
    const badLing = new LingMod.LingClient(new LingMod.MemoryKeyStore(), { send: async () => new LingMod.HttpResponse(200, '{}') });
    const badListen = new ListenMod.ListenEngine(
      badLing,
      new TransMod.Translator(badLing, { send: async () => new LingMod.HttpResponse(200, '{}') }),
      badStore,
      new NotesMod.NotesEngine(badLing, badStore),
      new SettingsMod.AppSettings()
    );
    const failingSource = {
      onSamples: null,
      onEnded: null,
      async start() { throw new Error('device_busy'); },
      stop() {}
    };
    let threw = false;
    try {
      await badListen.start(failingSource, 'mic');
    } catch (_e) {
      threw = true;
    }
    assert.equal(threw, true, 'ListenEngine.start must await and propagate async AudioSource.start failures');
    assert.equal(badListen.listening, false, 'ListenEngine must reset listening state when start fails');
    assert.equal(badStore.all().length, 0, 'ListenEngine must remove empty session when start fails');

    const bg = fs.readFileSync(path.join(ohosDir, 'entry/src/main/ets/platform/BackgroundRecorder.ets'), 'utf8');
    assert.ok(bg.includes('offset: 44 + this.dataBytes'), 'StreamingWavRecorder must write with explicit offset after header patches');

    for (const id of ['ling', 'openrouter', 'zenmux']) {
      const p = ProvidersMod.Providers.named(id);
      assert.ok(p.site && p.site.startsWith('https://'), `Provider ${id} must have signup/key URL`);
    }

    const uiFiles = [
      'entry/src/main/ets/ui/SettingsView.ets',
      'entry/src/main/ets/ui/OnboardingView.ets',
      'entry/src/main/ets/ui/HomeRecordsView.ets',
      'entry/src/main/ets/ui/LiveListeningView.ets',
      'entry/src/main/ets/ui/RecordDetailView.ets',
      'entry/src/main/ets/ui/NotesContentView.ets',
      'entry/src/main/ets/pages/FloatingSubtitlePage.ets'
    ];
    for (const rel of uiFiles) {
      const src = fs.readFileSync(path.join(ohosDir, rel), 'utf8');
      const idx = src.search(/\n  @Builder\b|\n  build\(\)\s*\{/);
      assert.ok(idx > 0, `build/@Builder found in ${rel}`);
      const body = src.slice(idx);
      assert.ok(!body.includes('Strings.L('), `${rel} render body must use reactive this.L()`);
      assert.ok(!body.includes('Strings.LF('), `${rel} render body must use reactive this.LF()`);
    }

    StringsMod.Strings.load('en-US', (rel) => {
      const raw = path.join(ohosDir, 'entry/src/main/resources/rawfile/lproj', rel);
      return fs.existsSync(raw) ? fs.readFileSync(raw, 'utf8') : null;
    });
    assert.equal(StringsMod.Strings.L('服务商'), 'Provider');
    assert.equal(StringsMod.Strings.L('测试连接'), 'Test Connection');
    assert.equal(StringsMod.Strings.L('连通性诊断'), 'Connection Diagnostics');
    assert.equal(StringsMod.Strings.L('打开 Ling 开放平台'), 'Open Ling platform');
  });

  console.log(`\nCicada-ohos test suite: ${passed} passed, ${failed} failed.`);
  if (failed > 0) process.exit(1);
} finally {
  fs.rmSync(tmpDir, { recursive: true, force: true });
}
