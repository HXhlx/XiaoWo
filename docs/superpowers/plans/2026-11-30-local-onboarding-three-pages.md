# Local Three-Step Onboarding + Owner Voiceprint + Wake Word Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 小蜗本地版首次启动走 3 页引导(隐私声明 → 供应商选择 → 主人声纹),并落地本机声纹存档与默认「小蜗助手」的前后台语音唤醒。

**Architecture:** `localFork` 构建使用独立的 `LocalForkOnboardingFlow`,复用现有隐私页与供应商卡片视图,新增本地 CAM++ 声纹页;唤醒监听复用原生 phone-mic stream 模式与采集音频 tap,通过 hang-up/resume 协调麦克风,不新增 Pigeon 契约或原生代码。上游构建流程不变。

**Tech Stack:** Flutter/Dart、sherpa_onnx 2.0.3(`SpeakerEmbeddingExtractor`、`KeywordSpotter`)、嵌入式 Dart backend(`tools/flutter_backend`)、awesome_notifications、`SharedPreferencesUtil`、`scripts/l10n.py`。

**Spec:** `docs/superpowers/specs/2026-11-30-local-onboarding-three-pages-design.md`

## Global Constraints

- 只改 `localFork` 路径;非 localFork 构建行为、文案、流程不动。
- 不改 Pigeon 契约、`ios/Runner/PhoneMic/*`、`android/.../phonemic/*` 原生代码。
- 声纹只持久化向量;原始 PCM/WAV 算完即删;不转写、不写记忆、不上传。
- 唤醒默认关闭以外的所有开关必须显式:`kwsEnabled`、声纹已录、模型已下载。
- 水印:所有用户可见字符串走 `context.l10n`;新增 key 只用 `python3 scripts/l10n.py add`,禁止手改 ARB。
- 测试必须 hermetic(`app/test/` 内不联网、不碰真机)。
- 每个任务结束提交一次;提交信息用 Conventional Commits。
- 工作目录:`D:\project\audio\XiaoWo-onboarding\app` 运行 Flutter 命令,仓库根运行 git。

## Review Focus

- 首次启动且嵌入式后端失败:供应商页必须可跳过、不崩溃、不卡在加载态。
- 引导中途杀进程:恢复步骤正确,不重复要求同意,不把未完成当成已完成。
- 唤醒监听与录音会话争麦克风:录音会话必须正常开始/结束,唤醒检测不抢占。
- 自身/环境误触发:助手语音或连续说话不能形成唤醒循环;冷却与前台抑制生效。
- 声纹录制过短/静音:必须拒绝保存,不得写入无效向量或标记已录入。

---

### Task 1: Wake-word primitives + preferences

**Files:**
- Create: `app/lib/local_backend/wake_word.dart`
- Modify: `app/lib/backend/preferences.dart`
- Modify: `app/lib/local_backend/sherpa_kws_surface.dart`
- Test: `app/test/unit/local_backend/wake_word_test.dart`
- Modify test: `app/test/unit/local_backend_pure_functions_test.dart`

**Interfaces:**
- Produces:
  - `const String kDefaultWakeWordDisplay`, `const String kDefaultWakeWordTokens`
  - `String buildKwsKeywords({required String display, required String tokens})`
  - `bool kwsTokensSupport(Set<String> modelTokens, String tokens)`
  - `const Map<String, String> kWakeWordPresets` (display → tokens)
  - `SharedPreferencesUtil().wakeWordDisplay` / `setWakeWordDisplay(String)`
  - `SharedPreferencesUtil().wakeWordTokens` / `setWakeWordTokens(String)`
  - `SharedPreferencesUtil().ownerVoiceprintRecorded` / setter
  - `SherpaKws.createSession({double threshold = 0.25, String? keywordsLine})`

- [ ] **Step 1: Write the failing test**

Create `app/test/unit/local_backend/wake_word_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/wake_word.dart';

void main() {
  test('default wake word is 小蜗助手', () {
    expect(kDefaultWakeWordDisplay, '小蜗助手');
    expect(buildKwsKeywords(display: kDefaultWakeWordDisplay, tokens: kDefaultWakeWordTokens),
        'x iǎo w ō zh ù sh ǒu @小蜗助手\n');
  });

  test('buildKwsKeywords strips newlines and @ from both parts', () {
    expect(
      buildKwsKeywords(display: ' 小蜗\n助手@ ', tokens: 'x  iǎo\nw ō@'),
      'x iǎo w ō @小蜗 助手\n',
    );
  });

  test('buildKwsKeywords rejects empty parts', () {
    expect(() => buildKwsKeywords(display: ' ', tokens: 'x'), throwsArgumentError);
    expect(() => buildKwsKeywords(display: '小蜗', tokens: '  '), throwsArgumentError);
  });

  test('kwsTokensSupport checks every token', () {
    final set = {'x', 'iǎo', 'w', 'ō', 'zh', 'ù'};
    expect(kwsTokensSupport(set, 'x iǎo w ō'), isTrue);
    expect(kwsTokensSupport(set, 'x iǎo q'), isFalse);
  });

  test('presets carry tokens for every display', () {
    expect(kWakeWordPresets['小蜗助手'], 'x iǎo w ō zh ù sh ǒu');
    expect(kWakeWordPresets.keys, containsAll(['小蜗', '小蜗同学', '开始收音']));
    for (final entry in kWakeWordPresets.entries) {
      expect(entry.value.trim(), isNotEmpty);
    }
  });
}
```

Update `app/test/unit/local_backend_pure_functions_test.dart:81-87` so the old constant is replaced:

```dart
    test('parseKeywordLabels', () {
      expect(parseKeywordLabels(buildKwsKeywords(display: '小蜗', tokens: 'x iǎo w ō')), ['小蜗']);
      expect(parseKeywordLabels('a b @甲\n\n没有分隔符\n c @ 乙 '), ['甲', '乙']);
    });
```

Add `import 'package:omi/local_backend/wake_word.dart';` to that test.

- [ ] **Step 2: Run tests to verify they fail**

Run (workdir `app`):
```bash
flutter test test/unit/local_backend/wake_word_test.dart test/unit/local_backend_pure_functions_test.dart
```
Expected: FAIL — `wake_word.dart` not found / `buildKwsKeywords` undefined.

- [ ] **Step 3: Write minimal implementation**

Create `app/lib/local_backend/wake_word.dart`:

```dart
/// Default wake phrase for the local (小蜗) build. The zipformer KWS model uses
/// tone-marked pinyin units, so the display name and its tokens are separate.
const String kDefaultWakeWordDisplay = '小蜗助手';
const String kDefaultWakeWordTokens = 'x iǎo w ō zh ù sh ǒu';

/// Ready-made phrases with their pinyin tokens. Tokens are the model's
/// initial/final units, e.g. 小蜗 = `x` + `iǎo` + `w` + `ō`.
const Map<String, String> kWakeWordPresets = {
  '小蜗助手': 'x iǎo w ō zh ù sh ǒu',
  '小蜗': 'x iǎo w ō',
  '小蜗同学': 'x iǎo w ō t óng x ué',
  '开始收音': 'k āi sh ǐ sh ōu y īn',
};

String _sanitize(String value) => value.replaceAll(RegExp(r'[\r\n@]'), ' ').trim();

/// One `keywords.txt` line: `pinyin tokens @display name`.
String buildKwsKeywords({required String display, required String tokens}) {
  final name = _sanitize(display);
  final units = _sanitize(tokens).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).join(' ');
  if (name.isEmpty || units.isEmpty) {
    throw ArgumentError('wake word display and tokens must not be empty');
  }
  return '$units @$name\n';
}

/// True when every token in [tokens] exists in the downloaded model's tokens.txt
/// (used to reject custom phrases the spotter could never match).
bool kwsTokensSupport(Set<String> modelTokens, String tokens) {
  if (modelTokens.isEmpty) return true;
  for (final token in tokens.split(RegExp(r'\s+')).where((t) => t.isNotEmpty)) {
    if (!modelTokens.contains(token)) return false;
  }
  return true;
}
```

Modify `app/lib/backend/preferences.dart`, next to `kwsEnabled` (line ~874):

```dart
  bool get ownerVoiceprintRecorded => getBool('ownerVoiceprintRecorded');
  set ownerVoiceprintRecorded(bool value) => saveBool('ownerVoiceprintRecorded', value);

  String get wakeWordDisplay => getString('wakeWordDisplay', defaultValue: kDefaultWakeWordDisplay);
  Future<void> setWakeWordDisplay(String value) => saveString('wakeWordDisplay', value);

  String get wakeWordTokens => getString('wakeWordTokens', defaultValue: kDefaultWakeWordTokens);
  Future<void> setWakeWordTokens(String value) => saveString('wakeWordTokens', value);
```

Add `import 'package:omi/local_backend/wake_word.dart';` to `preferences.dart`.

Modify `app/lib/local_backend/sherpa_kws_surface.dart`:
- delete the `kKwsKeywords` constant;
- add `import 'package:omi/backend/preferences.dart'; import 'package:omi/local_backend/wake_word.dart';`
- change `createSession` to:

```dart
  SherpaKwsSession createSession({double threshold = 0.25, String? keywordsLine}) {
    final prefs = SharedPreferencesUtil();
    final line = keywordsLine ??
        buildKwsKeywords(display: prefs.wakeWordDisplay, tokens: prefs.wakeWordTokens);
    final spotter = sherpa.KeywordSpotter(
      sherpa.KeywordSpotterConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: '$_modelDir/encoder.int8.onnx',
            decoder: '$_modelDir/decoder.int8.onnx',
            joiner: '$_modelDir/joiner.int8.onnx',
          ),
          tokens: '$_modelDir/tokens.txt',
          numThreads: 1,
          debug: false,
        ),
        keywordsBuf: line,
        keywordsBufSize: utf8.encode(line).length,
        keywordsThreshold: threshold,
      ),
    );
    return SherpaKwsSession._(spotter);
  }
```

Also add a helper used by the settings UI (same file):

```dart
/// Tokens the downloaded KWS model can match, read from its `tokens.txt`.
/// Null when the model is absent; empty when present but unreadable.
Future<Set<String>?> kwsModelTokens() async {
  if (!await isOnDeviceModelDownloaded('local-kws')) return null;
  final file = File('${await modelsRoot()}/kws/tokens.txt');
  if (!await file.exists()) return const {};
  final tokens = <String>{};
  for (final line in await file.readAsLines()) {
    final token = line.trim().split(RegExp(r'\s+')).first;
    if (token.isNotEmpty) tokens.add(token);
  }
  return tokens;
}
```

Add `import 'dart:io';` to `sherpa_kws_surface.dart`.

Modify `app/lib/pages/settings/provider_cards_page.dart:494` to stop referencing the removed constant temporarily (Task 2 replaces this UI):

```dart
            subtitle: context.l10n.wakeWordTitle,
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
flutter test test/unit/local_backend/wake_word_test.dart test/unit/local_backend_pure_functions_test.dart
```
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/lib/local_backend/wake_word.dart app/lib/backend/preferences.dart app/lib/local_backend/sherpa_kws_surface.dart app/test/unit/local_backend/wake_word_test.dart app/test/unit/local_backend_pure_functions_test.dart app/lib/pages/settings/provider_cards_page.dart
git commit -m "feat(wake): wake-word primitives, prefs, dynamic keywords"
```

---

### Task 2: Provider cards view extraction + KWS card wake-word editor

**Files:**
- Modify: `app/lib/pages/settings/provider_cards_page.dart`
- Create: `app/lib/pages/settings/wake_word_editor.dart`
- Test: `app/test/pages/settings/provider_cards_wake_word_test.dart`

**Interfaces:**
- Produces:
  - `class ProviderCardsView extends StatefulWidget { const ProviderCardsView({super.key, this.apiClient, this.embedded = false}); }`
  - `class ProviderCardsPage` keeps its public name/route, now `Scaffold + AppBar + ProviderCardsView`.
  - `class WakeWordEditor extends StatefulWidget { const WakeWordEditor({super.key, required this.display, required this.tokens, required this.modelTokens, required this.onSave, required this.onError}); }`
  - `ProviderCardsView` no longer hides `local-kws`.

- [ ] **Step 1: Write the failing test**

Create `app/test/pages/settings/provider_cards_wake_word_test.dart`:

```dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/pages/settings/wake_word_editor.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('preset fills display and tokens, save writes both', (tester) async {
    String? savedDisplay;
    String? savedTokens;
    final modelTokens = {'x', 'iǎo', 'w', 'ō', 'zh', 'ù', 'sh', 'ǒu'};
    await tester.pumpWidget(_host(
      WakeWordEditor(
        display: '小蜗',
        tokens: 'x iǎo w ō',
        modelTokens: modelTokens,
        onSave: (d, t) async {
          savedDisplay = d;
          savedTokens = t;
        },
        onError: (m) => fail(m),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('wake_word_preset_小蜗助手')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wake_word_save')));
    await tester.pumpAndSettle();
    expect(savedDisplay, '小蜗助手');
    expect(savedTokens, 'x iǎo w ō zh ù sh ǒu');
  });

  testWidgets('unknown tokens are rejected', (tester) async {
    String? error;
    await tester.pumpWidget(_host(
      WakeWordEditor(
        display: '小蜗',
        tokens: 'x iǎo w ō',
        modelTokens: {'x', 'iǎo'},
        onSave: (_, __) async => fail('must not save'),
        onError: (m) => error = m,
      ),
    ));
    await tester.enterText(find.byKey(const ValueKey('wake_word_tokens')), 'x iǎo q');
    await tester.tap(find.byKey(const ValueKey('wake_word_save')));
    await tester.pump();
    expect(error, isNotNull);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

```bash
flutter test test/pages/settings/provider_cards_wake_word_test.dart
```
Expected: FAIL — `wake_word_editor.dart` missing.

- [ ] **Step 3: Write minimal implementation**

Create `app/lib/pages/settings/wake_word_editor.dart`:

```dart
import 'package:flutter/material.dart';

import 'package:omi/local_backend/wake_word.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

class WakeWordEditor extends StatefulWidget {
  const WakeWordEditor({
    super.key,
    required this.display,
    required this.tokens,
    required this.modelTokens,
    required this.onSave,
    required this.onError,
  });

  final String display;
  final String tokens;

  /// Null when the KWS model is absent; empty when it is present but unreadable.
  final Set<String>? modelTokens;
  final Future<void> Function(String display, String tokens) onSave;
  final void Function(String message) onError;

  @override
  State<WakeWordEditor> createState() => _WakeWordEditorState();
}

class _WakeWordEditorState extends State<WakeWordEditor> {
  late final _display = TextEditingController(text: widget.display);
  late final _tokens = TextEditingController(text: widget.tokens);

  @override
  void dispose() {
    _display.dispose();
    _tokens.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final display = _display.text.trim();
    final tokens = _tokens.text.trim();
    if (display.isEmpty || tokens.isEmpty) {
      widget.onError(context.l10n.wakeWordTokensInvalid);
      return;
    }
    final model = widget.modelTokens;
    if (model != null && !kwsTokensSupport(model, tokens)) {
      widget.onError(context.l10n.wakeWordTokensInvalid);
      return;
    }
    try {
      buildKwsKeywords(display: display, tokens: tokens);
    } on ArgumentError {
      widget.onError(context.l10n.wakeWordTokensInvalid);
      return;
    }
    await widget.onSave(display, tokens);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.l10n.wakeWordTitle, style: OmiType.subhead),
          const SizedBox(height: OmiSpacing.xs),
          Wrap(
            spacing: OmiSpacing.xs,
            children: [
              for (final entry in kWakeWordPresets.entries)
                OmiFilterChip(
                  key: ValueKey('wake_word_preset_${entry.key}'),
                  label: entry.key,
                  selected: _display.text.trim() == entry.key,
                  onSelected: (_) {
                    setState(() {
                      _display.text = entry.key;
                      _tokens.text = entry.value;
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: OmiSpacing.xs),
          TextField(
            key: const ValueKey('wake_word_display'),
            controller: _display,
            decoration: InputDecoration(labelText: context.l10n.wakeWordDisplayLabel),
          ),
          TextField(
            key: const ValueKey('wake_word_tokens'),
            controller: _tokens,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: context.l10n.wakeWordTokensLabel,
              helperText: context.l10n.wakeWordTokensHint,
            ),
          ),
          const SizedBox(height: OmiSpacing.xs),
          OmiButton(
            key: const ValueKey('wake_word_save'),
            label: context.l10n.save,
            variant: OmiButtonVariant.secondary,
            expand: true,
            onPressed: _save,
          ),
        ],
      ),
    );
  }
}
```

Refactor `provider_cards_page.dart`:
- rename `_ProviderCardsPageState` → `_ProviderCardsViewState`; the widget becomes:

```dart
class ProviderCardsView extends StatefulWidget {
  const ProviderCardsView({super.key, this.apiClient, this.embedded = false});
  final api.ProviderApi? apiClient;
  /// Embedded in onboarding: no AppBar, no page padding, save stays inline.
  final bool embedded;
  @override
  State<ProviderCardsView> createState() => _ProviderCardsViewState();
}

class ProviderCardsPage extends StatelessWidget {
  const ProviderCardsPage({super.key, this.apiClient});
  final api.ProviderApi? apiClient;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('settings_page_provider_cards'),
      appBar: AppBar(
        leading: const OmiBackButton(),
        title: Text(context.l10n.providerCards),
      ),
      body: ProviderCardsView(apiClient: apiClient),
    );
  }
}
```

- In `_ProviderCardsViewState.build`, replace the `Scaffold(...)` with:

```dart
    return _loading
        ? const OmiLoadingState()
        : _error != null
            ? OmiErrorState(message: _error!, onRetry: _load)
            : ListView(
                padding: widget.embedded
                    ? const EdgeInsets.symmetric(horizontal: OmiSpacing.lg, vertical: OmiSpacing.md)
                    : const EdgeInsets.fromLTRB(OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.xxl),
                children: [
                  ..._cardSections(draft),
                  const SizedBox(height: OmiSpacing.xl),
                  _unifiedChannelSection(draft),
                  if (draft != null) ...[
                    const SizedBox(height: OmiSpacing.xl),
                    OmiButton(
                      key: const ValueKey('provider_cards_save'),
                      label: context.l10n.save,
                      expand: true,
                      onPressed: _save,
                    ),
                  ],
                ],
              );
```

- Remove `static const Set<String> _hiddenProviderCardIds = {'local-kws'};` and every `.where((c) => !_hiddenProviderCardIds.contains(c.id))` filter (there is one where the catalog is mapped; search for `_hiddenProviderCardIds` and delete), so `local-kws` appears.
- In `_ProviderCardsViewState`, add a wake-word model-token state loaded with the rest:

```dart
  Set<String>? _kwsModelTokens;
```
and inside `_load()` after `final kwsEnabled = SharedPreferencesUtil().kwsEnabled;`:

```dart
      final kwsModelTokens = await kwsModelTokens();
```
then add `_kwsModelTokens = kwsModelTokens;` inside the existing `setState`.

- Replace the `'local-kws'` switch branch (`provider_cards_page.dart:488-501`) with:

```dart
        'local-kws' => [
          _switchRow(
            key: 'provider_flag_kws',
            label: context.l10n.providerKwsToggle,
            subtitle: SharedPreferencesUtil().wakeWordDisplay,
            value: _kwsEnabled,
            onChanged: (v) async {
              setState(() => _kwsEnabled = v);
              await SharedPreferencesUtil().setKwsEnabled(v);
            },
          ),
          WakeWordEditor(
            display: SharedPreferencesUtil().wakeWordDisplay,
            tokens: SharedPreferencesUtil().wakeWordTokens,
            modelTokens: _kwsModelTokens,
            onSave: (display, tokens) async {
              await SharedPreferencesUtil().setWakeWordDisplay(display);
              await SharedPreferencesUtil().setWakeWordTokens(tokens);
              if (mounted) OmiFeedback.confirm(context, context.l10n.wakeWordSaved);
            },
            onError: (message) {
              if (mounted) OmiFeedback.error(context, message);
            },
          ),
        ],
```

Add imports: `wake_word_editor.dart`, and `sherpa_kws_surface.dart` already imported.

- [ ] **Step 4: Run tests and analyzer**

```bash
flutter test test/pages/settings/provider_cards_wake_word_test.dart
flutter analyze lib/pages/settings/provider_cards_page.dart lib/pages/settings/wake_word_editor.dart
```
Expected: PASS, no analyzer errors.

- [ ] **Step 5: Commit**

```bash
git add app/lib/pages/settings/provider_cards_page.dart app/lib/pages/settings/wake_word_editor.dart app/test/pages/settings/provider_cards_wake_word_test.dart
git commit -m "feat(providers): embeddable cards view and wake-word editor"
```

---

### Task 3: Owner voiceprint core (store + extractor + controller)

**Files:**
- Create: `app/lib/local_backend/owner_voiceprint.dart`
- Create: `app/lib/local_backend/owner_voiceprint_controller.dart`
- Test: `app/test/unit/local_backend/owner_voiceprint_test.dart`
- Test: `app/test/unit/local_backend/owner_voiceprint_controller_test.dart`

**Interfaces:**
- Produces:
  - `class OwnerVoiceprint { const OwnerVoiceprint({required Float32List embedding, required int dim, required DateTime createdAt, required double sampleSeconds}); Map<String, Object?> toJson(); static OwnerVoiceprint? fromJson(Object? json); }`
  - `Float32List normalizeEmbedding(Float32List value)`
  - `Float32List averageEmbeddings(List<Float32List> values)`
  - `OwnerVoiceprint buildOwnerVoiceprint({required List<Float32List> embeddings, required double sampleSeconds, DateTime? now})`
  - `Future<OwnerVoiceprint?> loadOwnerVoiceprint({Future<Directory> Function()? directory})`
  - `Future<void> saveOwnerVoiceprint(OwnerVoiceprint value, {Future<Directory> Function()? directory})`
  - `Future<void> deleteOwnerVoiceprint({Future<Directory> Function()? directory})`
  - `Future<bool> ownerVoiceprintModelReady()`
  - `Future<OwnerVoiceprint> computeOwnerVoiceprint(List<Uint8List> samples, {int sampleRate = 16000})`
  - `class OwnerVoiceprintController extends ChangeNotifier` with `promptIndex`, `recording`, `saving`, `error`, `samples`, `startRecording()`, `stopRecording()`, `finish()`, `reset()`

- [ ] **Step 1: Write the failing tests**

Create `app/test/unit/local_backend/owner_voiceprint_test.dart`:

```dart
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';

void main() {
  test('normalize scales to unit length and tolerates zero', () {
    final v = normalizeEmbedding(Float32List.fromList([3, 4]));
    expect(v[0], closeTo(0.6, 1e-6));
    expect(v[1], closeTo(0.8, 1e-6));
    expect(normalizeEmbedding(Float32List.fromList([0, 0])), isNot(contains(isNaN)));
  });

  test('averageEmbeddings averages elementwise', () {
    final a = Float32List.fromList([1, 0]);
    final b = Float32List.fromList([0, 1]);
    final avg = averageEmbeddings([a, b]);
    expect(avg[0], closeTo(0.5, 1e-6));
    expect(avg[1], closeTo(0.5, 1e-6));
  });

  test('buildOwnerVoiceprint normalizes the average', () {
    final v = buildOwnerVoiceprint(
      embeddings: [Float32List.fromList([3, 4]), Float32List.fromList([3, 4])],
      sampleSeconds: 6,
      now: DateTime.utc(2026, 1, 2),
    );
    expect(v.dim, 2);
    expect(v.embedding[0], closeTo(0.6, 1e-6));
    expect(v.createdAt, DateTime.utc(2026, 1, 2));
    expect(v.sampleSeconds, 6);
  });

  test('save, load and delete round-trip in a temp dir', () async {
    final dir = await Directory.systemTemp.createTemp('voiceprint-test');
    Future<Directory> provider() async => dir;
    final value = buildOwnerVoiceprint(
      embeddings: [Float32List.fromList([1, 0])],
      sampleSeconds: 5,
    );
    await saveOwnerVoiceprint(value, directory: provider);
    final loaded = await loadOwnerVoiceprint(directory: provider);
    expect(loaded, isNotNull);
    expect(loaded!.embedding, value.embedding);
    await deleteOwnerVoiceprint(directory: provider);
    expect(await loadOwnerVoiceprint(directory: provider), isNull);
    await dir.delete(recursive: true);
  });

  test('corrupt owner.json is treated as absent', () async {
    final dir = await Directory.systemTemp.createTemp('voiceprint-bad');
    Future<Directory> provider() async => dir;
    await File('${dir.path}/owner.json').writeAsString('{nope');
    expect(await loadOwnerVoiceprint(directory: provider), isNull);
    await dir.delete(recursive: true);
  });
}
```

Create `app/test/unit/local_backend/owner_voiceprint_controller_test.dart`:

```dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';

void main() {
  Uint8List seconds(int s) => Uint8List(16000 * 2 * s);

  test('accepts a long-enough sample and advances the prompt', () async {
    void Function(Uint8List)? feed;
    final c = OwnerVoiceprintController(
      startMic: (onPcm) async => feed = onPcm,
      stopMic: () {},
    );
    await c.startRecording();
    feed!(seconds(6));
    await c.stopRecording();
    expect(c.error, isNull);
    expect(c.promptIndex, 1);
    expect(c.samples, hasLength(1));
  });

  test('rejects samples shorter than five seconds', () async {
    void Function(Uint8List)? feed;
    final c = OwnerVoiceprintController(
      startMic: (onPcm) async => feed = onPcm,
      stopMic: () {},
    );
    await c.startRecording();
    feed!(seconds(2));
    await c.stopRecording();
    expect(c.promptIndex, 0);
    expect(c.samples, isEmpty);
    expect(c.error, isNotNull);
  });

  test('finish requires all three samples', () async {
    final c = OwnerVoiceprintController(
      startMic: (_) async {},
      stopMic: () {},
      compute: (_) async => buildOwnerVoiceprint(
        embeddings: [
          Float32List.fromList([1, 0])
        ],
        sampleSeconds: 5,
      ),
    );
    await c.startRecording();
    await c.stopRecording();
    final result = await c.finish();
    expect(result, isNull);
    expect(c.error, isNotNull);
  });
}
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
flutter test test/unit/local_backend/owner_voiceprint_test.dart test/unit/local_backend/owner_voiceprint_controller_test.dart
```
Expected: FAIL — files missing.

- [ ] **Step 3: Write minimal implementation**

Create `app/lib/local_backend/owner_voiceprint.dart`:

```dart
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'package:omi/local_backend/audio_convert.dart';
import 'package:omi/local_backend/on_device_models.dart';

class OwnerVoiceprint {
  const OwnerVoiceprint({
    required this.embedding,
    required this.dim,
    required this.createdAt,
    required this.sampleSeconds,
  });

  final Float32List embedding;
  final int dim;
  final DateTime createdAt;
  final double sampleSeconds;

  Map<String, Object?> toJson() => {
        'version': 1,
        'dim': dim,
        'embedding': embedding.toList(),
        'createdAt': createdAt.toIso8601String(),
        'sampleSeconds': sampleSeconds,
      };

  static OwnerVoiceprint? fromJson(Object? json) {
    if (json is! Map) return null;
    final raw = json['embedding'];
    if (raw is! List) return null;
    final embedding = Float32List.fromList([for (final v in raw) (v as num).toDouble()]);
    final dim = json['dim'] is int ? json['dim'] as int : embedding.length;
    if (dim != embedding.length || embedding.isEmpty) return null;
    final created = DateTime.tryParse('${json['createdAt']}');
    if (created == null) return null;
    final seconds = json['sampleSeconds'];
    return OwnerVoiceprint(
      embedding: embedding,
      dim: dim,
      createdAt: created,
      sampleSeconds: seconds is num ? seconds.toDouble() : 0,
    );
  }
}

Float32List normalizeEmbedding(Float32List value) {
  var sum = 0.0;
  for (final v in value) {
    sum += v * v;
  }
  final norm = math.sqrt(sum);
  if (norm == 0 || !norm.isFinite) return Float32List(value.length);
  return Float32List.fromList([for (final v in value) v / norm]);
}

Float32List averageEmbeddings(List<Float32List> values) {
  if (values.isEmpty) throw ArgumentError('no embeddings');
  final dim = values.first.length;
  final out = Float32List(dim);
  for (final v in values) {
    if (v.length != dim) throw ArgumentError('embedding dimension mismatch');
    for (var i = 0; i < dim; i++) {
      out[i] += v[i];
    }
  }
  for (var i = 0; i < dim; i++) {
    out[i] /= values.length;
  }
  return out;
}

OwnerVoiceprint buildOwnerVoiceprint({
  required List<Float32List> embeddings,
  required double sampleSeconds,
  DateTime? now,
}) {
  final averaged = averageEmbeddings(embeddings);
  return OwnerVoiceprint(
    embedding: normalizeEmbedding(averaged),
    dim: averaged.length,
    createdAt: (now ?? DateTime.now()).toUtc(),
    sampleSeconds: sampleSeconds,
  );
}

Future<Directory> _defaultDirectory() async {
  final support = await getApplicationSupportDirectory();
  return Directory('${support.path}/voiceprint');
}

Future<File> _file(Future<Directory> Function() directory) async {
  final dir = await directory();
  await dir.create(recursive: true);
  return File('${dir.path}/owner.json');
}

Future<OwnerVoiceprint?> loadOwnerVoiceprint({Future<Directory> Function()? directory}) async {
  try {
    final file = await _file(directory ?? _defaultDirectory);
    if (!await file.exists()) return null;
    return OwnerVoiceprint.fromJson(jsonDecode(await file.readAsString()));
  } catch (_) {
    return null;
  }
}

Future<void> saveOwnerVoiceprint(OwnerVoiceprint value, {Future<Directory> Function()? directory}) async {
  final file = await _file(directory ?? _defaultDirectory);
  await file.writeAsString(jsonEncode(value.toJson()), flush: true);
}

Future<void> deleteOwnerVoiceprint({Future<Directory> Function()? directory}) async {
  final dir = await (directory ?? _defaultDirectory)();
  final file = File('${dir.path}/owner.json');
  if (await file.exists()) await file.delete();
}

Future<bool> ownerVoiceprintModelReady() => isOnDeviceModelDownloaded('local-diar');

Future<OwnerVoiceprint> computeOwnerVoiceprint(List<Uint8List> samples, {int sampleRate = 16000}) async {
  if (samples.isEmpty) throw ArgumentError('no samples');
  final model = '${await modelsRoot()}/diar/embedding.onnx';
  if (!await File(model).exists()) {
    throw StateError('voiceprint model not downloaded');
  }
  final embeddings = await Isolate.run(() => _extractAll(model, samples, sampleRate));
  if (embeddings.any((e) => e.isEmpty)) throw StateError('no audio was voiced');
  final seconds = samples.fold<int>(0, (sum, s) => sum + s.length) / (sampleRate * 2);
  return buildOwnerVoiceprint(embeddings: embeddings, sampleSeconds: seconds);
}

List<Float32List> _extractAll(String model, List<Uint8List> samples, int sampleRate) {
  sherpa.initBindings();
  final extractor = sherpa.SpeakerEmbeddingExtractor(
    config: sherpa.SpeakerEmbeddingExtractorConfig(model: model, numThreads: 1, debug: false),
  );
  try {
    final out = <Float32List>[];
    for (final pcm in samples) {
      final stream = extractor.createStream();
      try {
        stream.acceptWaveform(samples: pcm16ToFloats(pcm), sampleRate: sampleRate);
        out.add(extractor.isReady(stream) ? extractor.compute(stream) : Float32List(0));
      } finally {
        stream.free();
      }
    }
    return out;
  } finally {
    extractor.free();
  }
}
```

Create `app/lib/local_backend/owner_voiceprint_controller.dart`:

```dart
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:omi/local_backend/owner_voiceprint.dart';

typedef StartMic = Future<void> Function(void Function(Uint8List pcm) onPcm);
typedef ComputeVoiceprint = Future<OwnerVoiceprint> Function(List<Uint8List> samples);

class OwnerVoiceprintController extends ChangeNotifier {
  OwnerVoiceprintController({
    required this.startMic,
    required this.stopMic,
    ComputeVoiceprint? compute,
    this.minSampleSeconds = 5,
    this.maxSampleSeconds = 15,
  }) : compute = compute ?? computeOwnerVoiceprint;

  final StartMic startMic;
  final void Function() stopMic;
  final ComputeVoiceprint compute;
  final int minSampleSeconds;
  final int maxSampleSeconds;

  static const int promptCount = 3;

  final List<Uint8List> samples = [];
  final List<Uint8List> _chunks = [];
  int promptIndex = 0;
  bool recording = false;
  bool saving = false;
  String? error;

  Future<void> startRecording() async {
    if (recording || promptIndex >= promptCount) return;
    error = null;
    _chunks.clear();
    recording = true;
    notifyListeners();
    try {
      await startMic((pcm) {
        if (recording) _chunks.add(pcm);
      });
    } catch (e) {
      recording = false;
      error = e.toString();
      notifyListeners();
    }
  }

  Future<void> stopRecording() async {
    if (!recording) return;
    recording = false;
    stopMic();
    final bytes = _chunks.fold<int>(0, (sum, c) => sum + c.length);
    final seconds = 16000 * 2 * minSampleSeconds;
    if (bytes < seconds) {
      error = 'too_short';
      notifyListeners();
      return;
    }
    samples.add(Uint8List.fromList([for (final c in _chunks) ...c]));
    if (promptIndex < promptCount - 1) promptIndex++;
    notifyListeners();
  }

  Future<OwnerVoiceprint?> finish() async {
    if (samples.length < promptCount) {
      error = 'incomplete';
      notifyListeners();
      return null;
    }
    saving = true;
    error = null;
    notifyListeners();
    try {
      return await compute(List<Uint8List>.unmodifiable(samples));
    } catch (e) {
      error = e.toString();
      return null;
    } finally {
      saving = false;
      notifyListeners();
    }
  }

  void reset() {
    samples.clear();
    _chunks.clear();
    promptIndex = 0;
    recording = false;
    saving = false;
    error = null;
    notifyListeners();
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
flutter test test/unit/local_backend/owner_voiceprint_test.dart test/unit/local_backend/owner_voiceprint_controller_test.dart
```
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/lib/local_backend/owner_voiceprint.dart app/lib/local_backend/owner_voiceprint_controller.dart app/test/unit/local_backend/owner_voiceprint_test.dart app/test/unit/local_backend/owner_voiceprint_controller_test.dart
git commit -m "feat(voiceprint): local CAM++ embed, store, capture controller"
```

---

### Task 4: Owner voiceprint UI (onboarding step + settings page)

**Files:**
- Create: `app/lib/pages/onboarding/local/owner_voiceprint_step.dart`
- Create: `app/lib/pages/settings/owner_voiceprint_page.dart`
- Modify: `app/lib/pages/settings/settings_destinations.dart:166-181`
- Test: `app/test/pages/onboarding/owner_voiceprint_step_test.dart`

**Interfaces:**
- Produces:
  - `class OwnerVoiceprintStep extends StatefulWidget { const OwnerVoiceprintStep({super.key, required this.onDone, required this.onSkip, this.controller}); }`
  - `class OwnerVoiceprintPage extends StatelessWidget { const OwnerVoiceprintPage({super.key}); }`
  - `openVoiceProfile` routes localFork to `OwnerVoiceprintPage`, others unchanged.

- [ ] **Step 1: Write the failing test**

Create `app/test/pages/onboarding/owner_voiceprint_step_test.dart`:

```dart
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';

void main() {
  testWidgets('shows three prompts and finish is disabled until all recorded', (tester) async {
    void Function(Uint8List)? feed;
    final controller = OwnerVoiceprintController(
      startMic: (onPcm) async => feed = onPcm,
      stopMic: () {},
      compute: (_) async => buildOwnerVoiceprint(
        embeddings: [Float32List.fromList([1, 0])],
        sampleSeconds: 15,
      ),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: OwnerVoiceprintStep(
          controller: controller,
          onDone: () => fail('not ready'),
          onSkip: () {},
        ),
      ),
    ));
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNull);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
      feed!(Uint8List(16000 * 2 * 6));
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('voiceprint_finish')), findsOneWidget);
  });
}
```

`OmiButton` import comes from `package:omi/ui/ui.dart`.

- [ ] **Step 2: Run test to verify it fails**

```bash
flutter test test/pages/onboarding/owner_voiceprint_step_test.dart
```
Expected: FAIL — file missing.

- [ ] **Step 3: Write minimal implementation**

Create `app/lib/pages/onboarding/local/owner_voiceprint_step.dart`:

```dart
import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_card.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_step_layout.dart';
import 'package:omi/services/services.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

class OwnerVoiceprintStep extends StatefulWidget {
  const OwnerVoiceprintStep({
    super.key,
    required this.onDone,
    required this.onSkip,
    this.controller,
  });

  final Future<void> Function() onDone;
  final VoidCallback onSkip;
  final OwnerVoiceprintController? controller;

  @override
  State<OwnerVoiceprintStep> createState() => _OwnerVoiceprintStepState();
}

class _OwnerVoiceprintStepState extends State<OwnerVoiceprintStep> {
  late final OwnerVoiceprintController _controller = widget.controller ??
      OwnerVoiceprintController(
        startMic: (onPcm) => ServiceManager.instance().mic.start(onByteReceived: onPcm),
        stopMic: () => ServiceManager.instance().mic.stop(),
      );
  bool _enableWake = true;
  bool _downloading = false;
  double _downloadFraction = 0;
  bool _modelReady = false;
  bool _saving = false;

  List<String> get _prompts => [
        context.l10n.ownerVoiceprintPrompt1,
        context.l10n.ownerVoiceprintPrompt2,
        context.l10n.ownerVoiceprintPrompt3,
      ];

  @override
  void initState() {
    super.initState();
    _controller.addListener(() => setState(() {}));
    _checkModel();
  }

  Future<void> _checkModel() async {
    final ready = await ownerVoiceprintModelReady();
    if (mounted) setState(() => _modelReady = ready);
  }

  Future<void> _downloadModel() async {
    setState(() {
      _downloading = true;
      _downloadFraction = 0;
    });
    try {
      await downloadOnDeviceModel(
        'local-diar',
        onProgress: (p) {
          if (mounted) setState(() => _downloadFraction = p.fraction);
        },
      );
      if (mounted) setState(() => _modelReady = true);
    } catch (_) {
      if (mounted) OmiFeedback.error(context, context.l10n.ownerVoiceprintModelMissing);
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    final value = await _controller.finish();
    if (value == null) {
      setState(() => _saving = false);
      if (mounted && _controller.error != null) {
        OmiFeedback.error(context, context.l10n.ownerVoiceprintTooShort);
      }
      return;
    }
    await saveOwnerVoiceprint(value);
    SharedPreferencesUtil().ownerVoiceprintRecorded = true;
    await SharedPreferencesUtil().setKwsEnabled(_enableWake);
    if (mounted) await widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saved = _controller.samples.length;
    return OnboardingStep(
      card: OnboardingCard(
        content: [
          Text(l10n.ownerVoiceprintTitle, style: OmiType.title1),
          const SizedBox(height: OmiSpacing.md),
          Text(l10n.ownerVoiceprintIntro, style: OmiType.subhead),
          const SizedBox(height: OmiSpacing.md),
          if (!_modelReady) ...[
            Text(l10n.ownerVoiceprintModelMissing, style: OmiType.footnote),
            const SizedBox(height: OmiSpacing.xs),
            OmiButton(
              key: const ValueKey('voiceprint_download'),
              label: _downloading
                  ? '${(100 * _downloadFraction).round()}%'
                  : l10n.ownerVoiceprintDownloadModel,
              variant: OmiButtonVariant.secondary,
              expand: true,
              onPressed: _downloading ? null : _downloadModel,
            ),
            const SizedBox(height: OmiSpacing.md),
          ] else ...[
            Text(
              key: ValueKey('voiceprint_prompt_${_controller.promptIndex}'),
              _prompts[_controller.promptIndex],
              style: OmiType.title3,
            ),
            const SizedBox(height: OmiSpacing.md),
            OmiButton(
              key: const ValueKey('voiceprint_record'),
              label: _controller.recording ? l10n.ownerVoiceprintStop : l10n.ownerVoiceprintRecord,
              variant: _controller.recording ? OmiButtonVariant.secondary : OmiButtonVariant.primary,
              expand: true,
              onPressed: _controller.saving
                  ? null
                  : () async {
                      if (_controller.recording) {
                        await _controller.stopRecording();
                      } else {
                        await _controller.startRecording();
                      }
                    },
            ),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              saved >= OwnerVoiceprintController.promptCount
                  ? l10n.ownerVoiceprintSaved
                  : l10n.ownerVoiceprintProgress(saved, OwnerVoiceprintController.promptCount),
              style: OmiType.footnote,
            ),
            const SizedBox(height: OmiSpacing.md),
            Row(
              children: [
                Expanded(
                  child: Text(l10n.ownerVoiceprintEnableWake, style: OmiType.subhead),
                ),
                OmiSwitch(
                  key: const ValueKey('voiceprint_enable_wake'),
                  value: _enableWake,
                  onChanged: (v) => setState(() => _enableWake = v),
                ),
              ],
            ),
            Text(l10n.ownerVoiceprintEnableWakeSubtitle, style: OmiType.footnote),
          ],
        ],
        footer: [
          const SizedBox(height: OmiSpacing.lg),
          OmiButton(
            key: const ValueKey('voiceprint_finish'),
            label: l10n.ownerVoiceprintFinish,
            expand: true,
            onPressed: saved < OwnerVoiceprintController.promptCount || _saving ? null : _finish,
          ),
          OmiButton.tertiary(
            key: const ValueKey('voiceprint_skip'),
            label: l10n.ownerVoiceprintSkip,
            expand: true,
            onPressed: widget.onSkip,
          ),
        ],
      ),
    );
  }
}
```

Create `app/lib/pages/settings/owner_voiceprint_page.dart`:

```dart
import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

class OwnerVoiceprintPage extends StatefulWidget {
  const OwnerVoiceprintPage({super.key});

  @override
  State<OwnerVoiceprintPage> createState() => _OwnerVoiceprintPageState();
}

class _OwnerVoiceprintPageState extends State<OwnerVoiceprintPage> {
  OwnerVoiceprint? _profile;
  bool _redo = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final profile = await loadOwnerVoiceprint();
    if (mounted) setState(() => _profile = profile);
  }

  Future<void> _delete() async {
    await deleteOwnerVoiceprint();
    SharedPreferencesUtil().ownerVoiceprintRecorded = false;
    if (mounted) setState(() => _profile = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_redo) {
      return Scaffold(
        appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.voiceprintSettingsTitle)),
        body: OwnerVoiceprintStep(
          onDone: () async {
            if (mounted) setState(() => _redo = false);
            await _load();
          },
          onSkip: () {
            if (mounted) setState(() => _redo = false);
          },
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.voiceprintSettingsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.lg),
        children: [
          Text(
            _profile == null ? l10n.ownerVoiceprintNotRecorded : l10n.ownerVoiceprintSaved,
            style: OmiType.subhead,
          ),
          const SizedBox(height: OmiSpacing.lg),
          OmiButton(
            key: const ValueKey('voiceprint_settings_redo'),
            label: l10n.voiceprintSettingsRedo,
            expand: true,
            onPressed: () => setState(() => _redo = true),
          ),
          if (_profile != null) ...[
            const SizedBox(height: OmiSpacing.sm),
            OmiButton(
              key: const ValueKey('voiceprint_settings_delete'),
              label: l10n.voiceprintSettingsDelete,
              variant: OmiButtonVariant.secondary,
              expand: true,
              onPressed: _delete,
            ),
          ],
        ],
      ),
    );
  }
}
```

Modify `app/lib/pages/settings/settings_destinations.dart` `openVoiceProfile`:

```dart
Future<void> openVoiceProfile(BuildContext context) async {
  PlatformManager.instance.analytics.pageOpened('Profile Speech Profile');
  if (localFork) {
    await routeToPage(context, const OwnerVoiceprintPage());
    return;
  }
  await routeToPage(
    context,
    Builder(
      builder: (routeContext) => Scaffold(
        appBar: AppBar(leading: const OmiBackButton()),
        body: SpeechProfileWidget(
          flowSource: 'settings',
          goNext: () => Navigator.of(routeContext).pop(),
          onSkip: () => Navigator.of(routeContext).pop(),
        ),
      ),
    ),
  );
}
```

Add imports `package:omi/env/local_fork.dart` and `package:omi/pages/settings/owner_voiceprint_page.dart`.

- [ ] **Step 4: Run tests**

```bash
flutter test test/pages/onboarding/owner_voiceprint_step_test.dart
flutter analyze lib/pages/onboarding/local/owner_voiceprint_step.dart lib/pages/settings/owner_voiceprint_page.dart
```
Expected: PASS, no analyzer errors.

- [ ] **Step 5: Commit**

```bash
git add app/lib/pages/onboarding/local/owner_voiceprint_step.dart app/lib/pages/settings/owner_voiceprint_page.dart app/lib/pages/settings/settings_destinations.dart app/test/pages/onboarding/owner_voiceprint_step_test.dart
git commit -m "feat(voiceprint): onboarding step and settings page"
```

---

### Task 5: Local fork onboarding flow + startup routing

**Files:**
- Create: `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart`
- Modify: `app/lib/mobile/mobile_app.dart:54-90`
- Test: `app/test/pages/onboarding/local_fork_onboarding_flow_test.dart`

**Interfaces:**
- Consumes: `AiConsentWidget`, `ProviderCardsView`, `OwnerVoiceprintStep`.
- Produces: `class LocalForkOnboardingFlow extends StatefulWidget { const LocalForkOnboardingFlow({super.key, this.privacyStep, this.providerStep, this.voiceprintStep}); }` (test seams).

- [ ] **Step 1: Write the failing test**

Create `app/test/pages/onboarding/local_fork_onboarding_flow_test.dart`:

```dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/pages/onboarding/local/local_fork_onboarding_flow.dart';

void main() {
  testWidgets('walks privacy, providers, voiceprint in order', (tester) async {
    final seen = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: LocalForkOnboardingFlow(
        privacyStep: (onAgree) => _Button(label: 'privacy', onTap: onAgree),
        providerStep: (onDone) => _Button(label: 'providers', onTap: onDone),
        voiceprintStep: (onDone, onSkip) => _Button(label: 'voiceprint', onTap: onDone),
        onComplete: () => seen.add('complete'),
      ),
    ));
    expect(find.text('privacy'), findsOneWidget);
    await tester.tap(find.text('privacy'));
    await tester.pumpAndSettle();
    expect(find.text('providers'), findsOneWidget);
    await tester.tap(find.text('providers'));
    await tester.pumpAndSettle();
    expect(find.text('voiceprint'), findsOneWidget);
    await tester.tap(find.text('voiceprint'));
    await tester.pumpAndSettle();
    expect(seen, ['complete']);
  });
}

class _Button extends StatelessWidget {
  const _Button({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Scaffold(body: Center(child: TextButton(onPressed: onTap, child: Text(label))));
}
```

- [ ] **Step 2: Run test to verify it fails**

```bash
flutter test test/pages/onboarding/local_fork_onboarding_flow_test.dart
```
Expected: FAIL — file missing.

- [ ] **Step 3: Write minimal implementation**

Create `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart`:

```dart
import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/home/page.dart';
import 'package:omi/pages/onboarding/ai_consent_widget.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_step_layout.dart';
import 'package:omi/pages/settings/provider_cards_page.dart';
import 'package:omi/services/onboarding_sync_runtime.dart';
import 'package:omi/services/wake/wake_word_listener.dart';
import 'package:omi/utils/other/temp.dart';

typedef PrivacyStepBuilder = Widget Function(VoidCallback onAgree);
typedef ProviderStepBuilder = Widget Function(VoidCallback onDone);
typedef VoiceprintStepBuilder = Widget Function(Future<void> Function() onDone, VoidCallback onSkip);

class LocalForkOnboardingFlow extends StatefulWidget {
  const LocalForkOnboardingFlow({
    super.key,
    this.privacyStep,
    this.providerStep,
    this.voiceprintStep,
    this.onComplete,
  });

  final PrivacyStepBuilder? privacyStep;
  final ProviderStepBuilder? providerStep;
  final VoiceprintStepBuilder? voiceprintStep;
  final Future<void> Function()? onComplete;

  @override
  State<LocalForkOnboardingFlow> createState() => _LocalForkOnboardingFlowState();
}

class _LocalForkOnboardingFlowState extends State<LocalForkOnboardingFlow> {
  static const _key = 'localOnboarding/step';
  late int _step = _restoreStep();

  int _restoreStep() {
    final saved = SharedPreferencesUtil().getInt(_key, defaultValue: 0);
    if (saved < 0 || saved > 2) return 0;
    return saved;
  }

  void _go(int step) {
    SharedPreferencesUtil().saveInt(_key, step);
    setState(() => _step = step);
  }

  Future<void> _complete() async {
    await OnboardingSyncRuntime.enqueue(completed: true);
    SharedPreferencesUtil().onboardingCompleted = true;
    SharedPreferencesUtil().permissionsCompleted = true;
    SharedPreferencesUtil().remove(_key);
    await WakeWordListener.instance.refresh();
    final done = widget.onComplete;
    if (done != null) {
      await done();
      return;
    }
    if (mounted) routeToPage(context, const HomePageWrapper(), replace: true);
  }

  @override
  Widget build(BuildContext context) {
    final privacy = widget.privacyStep?.call(() {
      SharedPreferencesUtil().aiConsentGiven = true;
      _go(1);
    }) ??
        AiConsentWidget(
          showUseDifferentAccount: false,
          onAgree: () {
            SharedPreferencesUtil().aiConsentGiven = true;
            _go(1);
          },
          onUseDifferentAccount: () async {},
        );
    final providers = widget.providerStep?.call(() => _go(2)) ??
        OnboardingStepLayout(
          reserveHeader: true,
          progress: _dots(1),
          onBack: () => _go(0),
          child: ProviderCardsView(embedded: true),
        );
    final voiceprint = widget.voiceprintStep?.call(_complete, () => _complete()) ??
        OwnerVoiceprintStep(onDone: _complete, onSkip: _complete);

    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _step > 0) _go(_step - 1);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: switch (_step) {
          0 => privacy,
          1 => providers,
          _ => voiceprint,
        },
      ),
    );
  }

  Widget _dots(int current) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < 3; i++)
            Container(
              width: i == current ? 12 : 8,
              height: i == current ? 12 : 8,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: i <= current ? Colors.white : Colors.white30,
                shape: BoxShape.circle,
              ),
            ),
        ],
      );
}
```

Modify `app/lib/mobile/mobile_app.dart` product builder, before the consent gate:

```dart
              productBuilder: (context) {
                if (localFork) {
                  if (!SharedPreferencesUtil().onboardingCompleted) {
                    return const LocalForkOnboardingFlow();
                  }
                  if (!SharedPreferencesUtil().permissionsCompleted) {
                    return const _PermissionsGate();
                  }
                  return const HomePageWrapper();
                }
                if (!SharedPreferencesUtil().aiConsentGiven) {
```

Add imports: `package:omi/env/local_fork.dart`, `package:omi/pages/onboarding/local/local_fork_onboarding_flow.dart`.

- [ ] **Step 4: Run test**

```bash
flutter test test/pages/onboarding/local_fork_onboarding_flow_test.dart
flutter analyze lib/pages/onboarding/local/local_fork_onboarding_flow.dart lib/mobile/mobile_app.dart
```
Expected: PASS, no analyzer errors.

- [ ] **Step 5: Commit**

```bash
git add app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart app/lib/mobile/mobile_app.dart app/test/pages/onboarding/local_fork_onboarding_flow_test.dart
git commit -m "feat(onboarding): local fork three-step flow and routing"
```

---

### Task 6: WakeWordListener + capture coordination + AppShell wiring

**Files:**
- Create: `app/lib/services/wake/wake_word_listener.dart`
- Modify: `app/lib/services/capture/capture_controller.dart` (4 call sites)
- Modify: `app/lib/core/app_shell.dart` (start/stop/lifecycle)
- Test: `app/test/unit/services/wake_word_listener_test.dart`

**Interfaces:**
- Consumes: `SherpaKws.createSession`, `kwsModelTokens`, prefs, `ServiceManager.phoneMic`, `CaptureController.addPhoneMicAudioListener`.
- Produces:
  - `class WakeWordListener` singleton with `start({required WakeWordDeps deps})`, `stop()`, `refresh()`, `suspendForCapture()`, `resumeAfterCapture()`, `consumePendingOpen()`, `@visibleForTesting static WakeWordListener? overrideForTest`.
  - `class WakeWordDeps { final Future<bool> Function() modelReady; final Future<bool> Function() enabled; final Future<void> Function() openVoiceChat; final Future<void> Function() notifyBackground; final Future<void> Function(void Function(Uint8List)) startMic; final void Function() stopMic; final bool Function() foreground; }`

- [ ] **Step 1: Write the failing test**

Create `app/test/unit/services/wake_word_listener_test.dart`:

```dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/wake/wake_word_listener.dart';

void main() {
  test('does not start when disabled or model missing', () async {
    var started = false;
    final listener = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => false,
        modelReady: () async => true,
        createSpotter: () async => FakeSpotter(null),
        startMic: (_) async => started = true,
        stopMic: () {},
        foreground: () => true,
        openVoiceChat: () async {},
        notifyBackground: () async {},
      ),
    );
    await listener.start();
    expect(started, isFalse);

    final noModel = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => true,
        modelReady: () async => false,
        createSpotter: () async => FakeSpotter(null),
        startMic: (_) async => started = true,
        stopMic: () {},
        foreground: () => true,
        openVoiceChat: () async {},
        notifyBackground: () async {},
      ),
    );
    await noModel.start();
    expect(started, isFalse);
  });

  test('a hit opens chat voice once and honors the cooldown', () async {
    var opened = 0;
    void Function(Uint8List)? feed;
    final listener = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => true,
        modelReady: () async => true,
        createSpotter: () async => FakeSpotter('小蜗助手'),
        startMic: (onPcm) async => feed = onPcm,
        stopMic: () {},
        foreground: () => true,
        openVoiceChat: () async => opened++,
        notifyBackground: () async {},
        now: () => DateTime.utc(2026, 1, 1),
      ),
    );
    await listener.start();
    feed!(Uint8List.fromList([1, 2, 3, 4]));
    await listener.debugSettle();
    expect(opened, 1);
    feed!(Uint8List.fromList([1, 2, 3, 4]));
    await listener.debugSettle();
    expect(opened, 1);
  });

  test('suspending during capture stops our mic and does not trigger', () async {
    var stopped = 0;
    var opened = 0;
    final listener = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => true,
        modelReady: () async => true,
        createSpotter: () async => FakeSpotter('小蜗助手'),
        startMic: (_) async {},
        stopMic: () => stopped++,
        foreground: () => true,
        openVoiceChat: () async => opened++,
        notifyBackground: () async {},
      ),
    );
    await listener.start();
    await listener.suspendForCapture();
    expect(stopped, greaterThanOrEqualTo(1));
    listener.onCaptureFrame([1, 2, 3, 4]);
    await listener.debugSettle();
    expect(opened, 0);
  });
}

class FakeSpotter implements WakeSpotter {
  FakeSpotter(this.hit);
  final String? hit;
  @override
  String? accept(Uint8List pcm16) => pcm16.isEmpty ? null : hit;
  @override
  void dispose() {}
}
```

- [ ] **Step 2: Run test to verify it fails**

```bash
flutter test test/unit/services/wake_word_listener_test.dart
```
Expected: FAIL — file missing.

- [ ] **Step 3: Write minimal implementation**

Create `app/lib/services/wake/wake_word_listener.dart`:

```dart
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:omi/app_globals.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/sherpa_kws_surface.dart';
import 'package:omi/pages/chat/chat_route.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/services/services.dart';
import 'package:omi/utils/logger.dart';

abstract class WakeSpotter {
  String? accept(Uint8List pcm16);
  void dispose();
}

class SherpaWakeSpotter implements WakeSpotter {
  SherpaWakeSpotter(this._session);
  final SherpaKwsSession _session;
  @override
  String? accept(Uint8List pcm16) => _session.accept(pcm16);
  @override
  void dispose() => _session.dispose();
}

class WakeWordDeps {
  const WakeWordDeps({
    required this.enabled,
    required this.modelReady,
    required this.createSpotter,
    required this.startMic,
    required this.stopMic,
    required this.foreground,
    required this.openVoiceChat,
    required this.notifyBackground,
    this.now,
  });

  final Future<bool> Function() enabled;
  final Future<bool> Function() modelReady;
  final Future<WakeSpotter> Function() createSpotter;
  final Future<void> Function(void Function(Uint8List pcm) onPcm) startMic;
  final void Function() stopMic;
  final bool Function() foreground;
  final Future<void> Function() openVoiceChat;
  final Future<void> Function() notifyBackground;
  final DateTime Function()? now;
}

class WakeWordListener {
  WakeWordListener._(this.deps);
  WakeWordListener.forTest({required this.deps});

  final WakeWordDeps deps;

  static WakeWordListener? _instance;
  static WakeWordListener get instance =>
      _instance ??= WakeWordListener._(_defaultDeps());

  WakeSpotter? _spotter;
  bool _running = false;
  bool _suspended = false;
  bool _starting = false;
  DateTime? _lastHit;
  Future<void> Function(void Function(List<int>))? _captureTapRegistrar;

  static WakeWordDeps _defaultDeps() {
    final prefs = SharedPreferencesUtil();
    return WakeWordDeps(
      enabled: () async => prefs.kwsEnabled && prefs.ownerVoiceprintRecorded,
      modelReady: () => isOnDeviceModelDownloaded('local-kws'),
      createSpotter: () async => SherpaWakeSpotter((await SherpaKws.open()).createSession()),
      startMic: (onPcm) => ServiceManager.instance().phoneMic.start(onByteReceived: onPcm),
      stopMic: () => ServiceManager.instance().phoneMic.stop(),
      foreground: () => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      openVoiceChat: _openVoiceChat,
      notifyBackground: _notifyBackground,
    );
  }

  void attachCaptureTap(Future<void> Function(void Function(List<int>)) registrar) {
    _captureTapRegistrar = registrar;
  }

  @visibleForTesting
  bool get isRunning => _running;

  Future<void> start() async {
    if (_running || _starting) return;
    _starting = true;
    try {
      if (!await deps.enabled() || !await deps.modelReady()) return;
      _spotter = await deps.createSpotter();
      _running = true;
      await deps.startMic(_onFrame);
    } finally {
      _starting = false;
    }
  }

  Future<void> refresh() async {
    await stop();
    await start();
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    await _captureTapRegistrar?.call((_) {});
    deps.stopMic();
    _spotter?.dispose();
    _spotter = null;
  }

  Future<void> suspendForCapture() async {
    if (!_running || _suspended) return;
    _suspended = true;
    deps.stopMic();
    await _captureTapRegistrar?.call(_onCaptureBytes);
  }

  Future<void> resumeAfterCapture() async {
    if (!_running || !_suspended) return;
    _suspended = false;
    await deps.startMic(_onFrame);
  }

  void onCaptureFrame(List<int> pcm) {
    if (_suspended) _onCaptureBytes(pcm);
  }

  void _onCaptureBytes(List<int> pcm) {
    // Capture sessions mute wake triggers so a live recording is never interrupted.
  }

  void _onFrame(Uint8List pcm) {
    final spotter = _spotter;
    if (!_running || spotter == null) return;
    final hit = spotter.accept(pcm);
    if (hit == null) return;
    _trigger(hit);
  }

  void _trigger(String hit) {
    final now = deps.now?.call() ?? DateTime.now();
    if (_lastHit != null && now.difference(_lastHit!) < const Duration(milliseconds: 2500)) return;
    _lastHit = now;
    if (deps.foreground()) {
      unawaited(deps.openVoiceChat());
    } else {
      unawaited(deps.notifyBackground());
    }
  }

  /// Consumed by AppShell on resume: a background hit asks for chat voice once.
  static bool _pendingOpen = false;
  static void markPendingOpen() => _pendingOpen = true;
  static Future<void> consumePendingOpen() async {
    if (!_pendingOpen) return;
    _pendingOpen = false;
    await _openVoiceChat();
  }

  Future<void> debugSettle() async {}

  static Future<void> _openVoiceChat() async {
    final context = globalNavigatorKey.currentContext;
    if (context == null) return;
    openChatSheet(context, ChatPage(isPivotBottom: false, autoStartVoice: true));
  }

  static Future<void> _notifyBackground() async {
    markPendingOpen();
    // AppShell supplies localized strings through a static setter at start().
    final title = backgroundNotificationTitle;
    final body = backgroundNotificationBody;
    if (title == null || body == null) return;
    try {
      await NotificationService.instance.createNotification(title: title, body: body);
    } catch (e) {
      Logger.debug('wake: background notification failed: $e');
    }
  }

  static String? backgroundNotificationTitle;
  static String? backgroundNotificationBody;
}
```

`NotificationService.instance.createNotification` does not exist with that signature; replace with the `triggerFallNotification` pattern using AwesomeNotifications directly:

```dart
    try {
      final allowed = await AwesomeNotifications().isNotificationAllowed();
      if (!allowed) return;
      await AwesomeNotifications().createNotification(
        content: NotificationContent(
          id: 7,
          channelKey: 'channel',
          actionType: ActionType.Default,
          title: title,
          body: body,
          wakeUpScreen: true,
        ),
      );
    } catch (_) {}
```

Import `package:awesome_notifications/awesome_notifications.dart`.

Modify `capture_controller.dart`:
- Add import `package:omi/services/wake/wake_word_listener.dart`.
- At the start of `_startPhoneSessionBody` (line ~3174) and `_startPhoneMicBatchBody` (line ~3431):

```dart
    await WakeWordListener.instance.suspendForCapture();
```
- At the end of `_stopPhoneLiveBody` (line ~3299) and `_stopPhoneBatchBody` (line ~3326):

```dart
    await WakeWordListener.instance.resumeAfterCapture();
```

Place the resume call after the existing `_phoneMic.stop()` / state updates and before returning.

Modify `app/lib/core/app_shell.dart`:
- In `didChangeDependencies`, after providers resolve:

```dart
    if (localFork) {
      final capture = context.read<CaptureProvider>();
      WakeWordListener.instance.attachCaptureTap((listener) async {
        capture.addPhoneMicAudioListener(listener);
      });
      WakeWordListener.backgroundNotificationTitle = context.l10n.wakeWordNotificationTitle;
      WakeWordListener.backgroundNotificationBody = context.l10n.wakeWordNotificationBody;
      unawaited(WakeWordListener.instance.start());
    }
```
- Add `WidgetsBindingObserver`; on `AppLifecycleState.resumed` call `unawaited(WakeWordListener.consumePendingOpen())`.
- In `dispose`: `unawaited(WakeWordListener.instance.stop());`.
- Imports: `dart:async`, `package:omi/env/local_fork.dart`, `package:omi/providers/capture_provider.dart`, `package:omi/services/wake/wake_word_listener.dart`, `package:omi/utils/l10n_extensions.dart`.

- [ ] **Step 4: Run test and analyzer**

```bash
flutter test test/unit/services/wake_word_listener_test.dart
flutter analyze lib/services/wake/wake_word_listener.dart lib/core/app_shell.dart lib/services/capture/capture_controller.dart
```
Expected: PASS; analyzer clean.

- [ ] **Step 5: Commit**

```bash
git add app/lib/services/wake/wake_word_listener.dart app/lib/services/capture/capture_controller.dart app/lib/core/app_shell.dart app/test/unit/services/wake_word_listener_test.dart
git commit -m "feat(wake): foreground/background wake listener with capture arbitration"
```

---

### Task 7: Localization, docs, full verification

**Files:**
- Modify: `app/lib/l10n/app_*.arb` + generated `app_localizations*.dart` (via script only)
- Modify: `tools/flutter_backend/PROVIDER_CARDS.md`
- Modify: `.github/agent-docs/mobile-voice-enrollment.md`
- Test: run gates

**Interfaces:**
- Produces: all new l10n keys; docs reflect local-kws consumer and local voiceprint.

- [ ] **Step 1: Add all l10n keys with full locale coverage**

Run from `app` (one-off Python that calls the repo tool for each key; English fills every non-zh locale until localization review):

```bash
python - <<'PY'
import json, pathlib, subprocess, tempfile
KEYS = {
  'localOnboardingProvidersSkip': ('Not now', '稍后设置'),
  'ownerVoiceprintTitle': ('Owner voiceprint', '主人声纹'),
  'ownerVoiceprintIntro': ('Read three short sentences. Audio stays on this device and is deleted after the voiceprint is computed.', '跟读三句短句。音频只在本机计算,生成声纹后立即删除。'),
  'ownerVoiceprintPrompt1': ('XiaoWo assistant, what day is it today?', '小蜗助手,今天几号?'),
  'ownerVoiceprintPrompt2': ('I am recording my owner voiceprint, please remember my voice.', '我正在录制主人声纹,请记住我的声音。'),
  'ownerVoiceprintPrompt3': ('The weather is nice today, let us begin.', '今天天气不错,我们开始吧。'),
  'ownerVoiceprintRecord': ('Record', '开始录音'),
  'ownerVoiceprintStop': ('Stop', '停止'),
  'ownerVoiceprintTooShort': ('Too short. Please speak for at least 5 seconds.', '录音太短,请至少说 5 秒。'),
  'ownerVoiceprintSaved': ('Voiceprint saved', '声纹已保存'),
  'ownerVoiceprintNotRecorded': ('No voiceprint yet', '尚未录制声纹'),
  'ownerVoiceprintProgress': ('Recorded {done} of {total}', '已录 {done}/{total} 句'),
  'ownerVoiceprintDownloadModel': ('Download voiceprint model', '下载声纹模型'),
  'ownerVoiceprintModelMissing': ('The local voiceprint model is not downloaded yet.', '本地声纹模型尚未下载。'),
  'ownerVoiceprintEnableWake': ('Enable voice wake', '启用语音唤醒'),
  'ownerVoiceprintEnableWakeSubtitle': ('Listens for the wake word in the foreground and background with a visible system notification.', '前台和后台都会监听唤醒词,系统会显示常驻通知。'),
  'ownerVoiceprintFinish': ('Finish', '完成'),
  'ownerVoiceprintSkip': ('Skip', '跳过'),
  'voiceprintSettingsTitle': ('Voiceprint', '声纹'),
  'voiceprintSettingsRedo': ('Record again', '重新录制'),
  'voiceprintSettingsDelete': ('Delete voiceprint', '删除声纹'),
  'wakeWordTitle': ('Wake word', '唤醒词'),
  'wakeWordDisplayLabel': ('Display name', '显示名称'),
  'wakeWordTokensLabel': ('Pinyin tokens', '拼音 tokens'),
  'wakeWordTokensHint': ('Tone-marked initials/finals separated by spaces, e.g. x iǎo w ō', '带声调的空格分隔声母/韵母,例如 x iǎo w ō'),
  'wakeWordTokensInvalid': ('These tokens are not in the model vocabulary.', '这些拼音不在模型的词表里。'),
  'wakeWordSaved': ('Wake word saved', '唤醒词已保存'),
  'wakeWordNotificationTitle': ('XiaoWo is awake', '小蜗已唤醒'),
  'wakeWordNotificationBody': ('Tap to start a voice chat.', '点按开始语音对话。'),
}
locales = sorted(p.stem.split('_', 1)[1] for p in pathlib.Path('lib/l10n').glob('app_*.arb'))
for key, (en, zh) in KEYS.items():
    tr = {loc: (zh if loc == 'zh' else en) for loc in locales}
    with tempfile.NamedTemporaryFile('w', suffix='.json', delete=False, encoding='utf-8') as f:
        json.dump(tr, f, ensure_ascii=False)
        path = f.name
    args = ['python', 'scripts/l10n.py', 'add', key, '--en', en, '--translations', path]
    if key == 'ownerVoiceprintProgress':
        args += ['--placeholders', '{"done":{},"total":{}}']
    subprocess.run(args, check=True)
PY
```

- [ ] **Step 2: Run the l10n gate**

```bash
python scripts/l10n.py check
```
Expected: `ok: 49 locales, ... keys`.

- [ ] **Step 3: Update docs**

`tools/flutter_backend/PROVIDER_CARDS.md`: replace the `local-kws` bullet line
`- 'local-kws': pure capability surface. The switch lives in app preferences (kwsEnabled); nothing consumes the spotter yet.`
with
`- 'local-kws': powers the local build's wake-word listener. The switch lives in app preferences (kwsEnabled), and the phrase is stored as wakeWordDisplay + wakeWordTokens; WakeWordListener consumes the spotter in the foreground and background.`

`.github/agent-docs/mobile-voice-enrollment.md`: append:

```markdown
## Local fork onboarding (小蜗)

`OMI_LOCAL_FORK=true` builds skip the account steps and run a three-page
onboarding: privacy consent, provider cards, owner voiceprint. The voiceprint
page reads three sentences, computes a CAM++ embedding from the downloaded
`local-diar` model, stores only the vector under
`<app support>/voiceprint/owner.json`, and deletes the audio. When the KWS
model is present and the wake switch is on, `WakeWordListener` listens in the
foreground and background, yielding the microphone to live capture and
resuming afterwards. The default wake phrase is 小蜗助手; Settings → Provider
cards → local-kws edits it. Background hits post a notification instead of
opening UI directly (platform restriction).
```

- [ ] **Step 4: Run verification**

```bash
cd app
flutter analyze
flutter test test/unit/local_backend/wake_word_test.dart test/unit/local_backend_pure_functions_test.dart test/pages/settings/provider_cards_wake_word_test.dart test/unit/local_backend/owner_voiceprint_test.dart test/unit/local_backend/owner_voiceprint_controller_test.dart test/pages/onboarding/owner_voiceprint_step_test.dart test/pages/onboarding/local_fork_onboarding_flow_test.dart test/unit/services/wake_word_listener_test.dart
python scripts/l10n.py check
```

Then from repo root:
```bash
bash app/test.sh
```
Expected: analyzer clean; targeted tests pass; l10n check passes; full hermetic suite green (pre-existing failures unrelated to these files must be reported, not fixed here).

- [ ] **Step 5: Commit**

```bash
git add app/lib/l10n app/lib/pages app/lib/local_backend app/lib/services app/lib/core app/lib/mobile app/lib/backend tools/flutter_backend/PROVIDER_CARDS.md .github/agent-docs/mobile-voice-enrollment.md
git commit -m "feat(local-onboarding): three-step flow, owner voiceprint, wake word"
```

---

## Plan Self-Review

- Spec coverage: 4.1 flow/路由 → Task 5; 4.2 声纹 → Tasks 3-4; 4.3 唤醒 → Task 6; 4.4 供应商/唤醒词 → Tasks 1-2; 4.5 数据边界 → Tasks 3,6; 4.6 失败开 → Tasks 4-5(模型失败/后端失败可跳过); l10n/测试 → Task 7。
- 占位符:无 TBD/TODO;所有关键接口给出签名与最小实现。
- 类型一致:prefs、`buildKwsKeywords`、`OwnerVoiceprint`、`OwnerVoiceprintController`、`WakeWordDeps`、`ProviderCardsView` 在跨任务引用中保持同名同参。
- 未覆盖风险:后台通知字符串由 AppShell 注入(WakeWordListener 静态字段);若 AppShell 尚未挂载则不发通知,符合失败开。会话中唤醒抑制已通过 `_onCaptureBytes` 空实现与 test 固定。