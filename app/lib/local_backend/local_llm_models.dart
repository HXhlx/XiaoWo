/// Registry and on-disk storage for the `local-llm` card's models.
///
/// The card offers four models: two engines (Edge AI's llama.cpp backend and
/// Cactus' own int4 weights) at two sizes (Qwen3.5 0.8B and 2B). The engine
/// is encoded in the model id's prefix, so the card's dropdown is the only
/// place a user picks one — there is no separate engine setting to persist.
///
/// Each engine owns its model directory, so the app never keeps a second copy
/// of the weights:
///
/// - Edge AI installs the GGUF into its own store and answers
///   `isModelInstalled` from its install record.
/// - Cactus reads `<documents>/models/<slug>/`, the layout its FFI layer
///   expects; this file streams the int4 zip into that directory.
///
/// The registry is the single source of truth for the dropdown: the backend
/// catalog's `staticModels['llm']` must match it exactly and in order (the
/// first entry is the default).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_llama/flutter_edge_ai_llama.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:flutter_backend/embedded.dart';

/// Which engine runs a model.
enum LocalLlmEngine {
  /// Cactus' int4 weights, through the FFI layer of `package:cactus`.
  cactus,

  /// A GGUF file, through Edge AI's llama.cpp backend.
  edgeLlama,
}

/// One downloadable model of the `local-llm` card.
class LocalLlmModel {
  const LocalLlmModel({
    required this.id,
    required this.engine,
    required this.contextSize,
    required this.sizeBytes,
    required this.sha256,
    required this.slug,
    required this.mirrorUrls,
  });

  /// The card-visible id. Its prefix picks the engine.
  final String id;

  final LocalLlmEngine engine;

  /// The context window this entry runs with, in tokens: the KV-cache budget
  /// the engine reserves for the prompt *and* the reply.
  ///
  /// The tier follows the model size, not the engine: the 0.8B weights get
  /// 4096 and the 2B weights 8192. Qwen3.5 is compiled for a 256k window
  /// (`qwen35.context_length`), so both tiers sit far below what the model
  /// could take — they are sized for a phone's KV cache, not for the model.
  /// The ledger behind the numbers is in `.agent-brief/m21-report.md`.
  final int contextSize;

  /// The published blob size (what `Content-Length` reports), used for the
  /// download prompt and as the size check.
  final int sizeBytes;

  /// The blob's sha256 (the Hugging Face LFS oid).
  final String sha256;

  /// Cactus' model directory name; the file name Edge AI installs under.
  final String slug;

  /// Mirrors tried in order — domestic first.
  final List<String> mirrorUrls;
}

/// The context window the 0.8B weights run with, in tokens.
///
/// The KV cache of a 4096-token window is ~50 MB on this architecture (see
/// the memory ledger in `.agent-brief/m21-report.md`), which a 4GB phone can
/// hold next to the weights; the 0.8B entry is the default for that reason.
const int kLocalLlmContextSmall = 4096;

/// The context window the 2B weights run with, in tokens.
const int kLocalLlmContextLarge = 8192;

/// The card's models, in dropdown order. The first entry is the default.
///
/// Order is deliberate: the two 0.8B entries come first because 0.8B is what
/// a 4GB phone can actually run, and the 2B entries are an explicit upgrade
/// choice. The backend catalog's `staticModels['llm']` mirrors this list.
const List<LocalLlmModel> kLocalLlmModels = [
  LocalLlmModel(
    id: 'edge-llama-qwen3.5-0.8b-q4_k_m',
    engine: LocalLlmEngine.edgeLlama,
    contextSize: kLocalLlmContextSmall,
    sizeBytes: 532517120,
    sha256: 'bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517',
    slug: 'qwen3.5-0.8b-q4_k_m.gguf',
    mirrorUrls: [
      'https://hf-mirror.com/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf',
      'https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf',
    ],
  ),
  LocalLlmModel(
    id: 'cactus-qwen3.5-0.8b-int4',
    engine: LocalLlmEngine.cactus,
    contextSize: kLocalLlmContextSmall,
    sizeBytes: 572752875,
    sha256: '9fe7299a2a62fccc2b98ebe511babe805327a9bba04e75edfc29b7c0c6c1ae72',
    slug: 'qwen3.5-0.8b',
    mirrorUrls: [
      'https://hf-mirror.com/Cactus-Compute/Qwen3.5-0.8B/resolve/main/weights/qwen3.5-0.8b-int4.zip',
      'https://huggingface.co/Cactus-Compute/Qwen3.5-0.8B/resolve/main/weights/qwen3.5-0.8b-int4.zip',
    ],
  ),
  LocalLlmModel(
    id: 'edge-llama-qwen3.5-2b-q4_k_m',
    engine: LocalLlmEngine.edgeLlama,
    contextSize: kLocalLlmContextLarge,
    sizeBytes: 1280835840,
    sha256: 'aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223',
    slug: 'qwen3.5-2b-q4_k_m.gguf',
    mirrorUrls: [
      'https://hf-mirror.com/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf',
      'https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf',
    ],
  ),
  LocalLlmModel(
    id: 'cactus-qwen3.5-2b-int4',
    engine: LocalLlmEngine.cactus,
    contextSize: kLocalLlmContextLarge,
    sizeBytes: 1327893436,
    sha256: 'e57c9e50ece5f9fd3ca366a5a0db5cc0e79303e595cf004912e9c6fa871feeb4',
    slug: 'qwen3.5-2b',
    mirrorUrls: [
      'https://hf-mirror.com/Cactus-Compute/Qwen3.5-2B/resolve/main/weights/qwen3.5-2b-int4.zip',
      'https://huggingface.co/Cactus-Compute/Qwen3.5-2B/resolve/main/weights/qwen3.5-2b-int4.zip',
    ],
  ),
];

/// The registry entry for [id], or null. Exact match only — a fuzzy match
/// would hand the user a model they did not pick.
LocalLlmModel? localLlmModel(String? id) {
  if (id == null || id.isEmpty) return null;
  for (final m in kLocalLlmModels) {
    if (m.id == id) return m;
  }
  return null;
}

/// The registry entry for [id], falling back to the default (the first entry).
/// A card whose stored model id no longer exists lands here.
LocalLlmModel localLlmModelOrFallback(String? id) => localLlmModel(id) ?? kLocalLlmModels.first;

Future<void>? _edgeInit;

/// Edge AI must be initialized before its first API call, including
/// `isModelInstalled`. Lazy: a Cactus-only install never registers the
/// llama.cpp engine.
Future<void> ensureEdgeLlmInitialized() {
  final existing = _edgeInit;
  if (existing != null) return existing;
  final init = FlutterEdgeAi.initialize(
    inferenceEngines: const [LlamaEngineProvider()],
  );
  _edgeInit = init;
  // A failed init must not poison the session: the next call retries.
  unawaited(
    init.then<void>(
      (_) {},
      onError: (Object _) {
        _edgeInit = null;
      },
    ),
  );
  return init;
}

/// Where the mirror that actually served a model is remembered.
///
/// Edge AI re-downloads when the source URL differs, so activation has to
/// reuse the URL the download won with — otherwise switching between the two
/// Edge models would fetch the file again.
Future<File> _edgeSourceFile() async {
  final docs = await getApplicationDocumentsDirectory();
  return File('${docs.path}/models/edge-sources.json');
}

Future<Map<String, String>> _readEdgeSources() async {
  try {
    final file = await _edgeSourceFile();
    if (!await file.exists()) return {};
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) return {};
    return {for (final e in decoded.entries) '${e.key}': '${e.value}'};
  } catch (_) {
    return {};
  }
}

Future<void> _rememberEdgeSource(LocalLlmModel model, String url) async {
  final sources = await _readEdgeSources();
  sources[model.id] = url;
  final file = await _edgeSourceFile();
  await file.parent.create(recursive: true);
  await file.writeAsString(jsonEncode(sources), flush: true);
}

/// The URL activation should pass to Edge AI. Falls back to the first mirror
/// when no download was recorded yet.
Future<String> edgeLlmSource(LocalLlmModel model) async =>
    (await _readEdgeSources())[model.id] ?? model.mirrorUrls.first;

/// Cactus' model directory: the one holding the `.weights` files.
Future<Directory> cactusModelDir(String slug) async {
  final docs = await getApplicationDocumentsDirectory();
  return Directory('${docs.path}/models/$slug');
}

/// Whether the card's selected model is usable right now. Never throws: the
/// cards page treats a failed probe as "not downloaded".
Future<bool> isLocalLlmModelDownloaded(String? id) async {
  final model = localLlmModel(id);
  if (model == null) return false;
  try {
    if (model.engine == LocalLlmEngine.edgeLlama) {
      await ensureEdgeLlmInitialized();
      return await FlutterEdgeAi.isModelInstalled(model.slug);
    }
    final dir = await cactusModelDir(model.slug);
    if (!await dir.exists()) return false;
    await for (final entry in dir.list(recursive: true)) {
      if (entry is File && await entry.length() > 0) return true;
    }
    return false;
  } catch (_) {
    return false;
  }
}

/// Thrown when the caller cancelled an in-flight download through its
/// [CancelToken]. Distinct from a failed download: nothing was activated and
/// the caller asked for this outcome.
class LocalLlmDownloadCancelled implements Exception {
  const LocalLlmDownloadCancelled(this.id);

  /// The registry id whose download stopped.
  final String id;

  @override
  String toString() => 'on-device llm download cancelled: $id';
}

void _throwIfCancelled(String id, CancelToken? token) {
  if (token != null && token.isCancelled) throw LocalLlmDownloadCancelled(id);
}

bool _cancelled(CancelToken? token, Object error) =>
    (token?.isCancelled ?? false) || error is DownloadCancelledException;

/// Downloads (or re-activates) the selected model and returns its size in
/// bytes. This and [deleteLocalLlmModel] are the only entry points allowed to
/// touch either engine's model directory. [cancelToken] stops the network
/// phase; a cancelled download throws [LocalLlmDownloadCancelled] and leaves
/// any existing install in place.
Future<int> downloadLocalLlmModel(
  String id, {
  required void Function(double) onProgress,
  http.Client? client,
  CancelToken? cancelToken,
}) async {
  final model = localLlmModel(id);
  if (model == null) throw ArgumentError('unknown on-device llm model: $id');
  return downloadLocalLlmModelEntry(
    model,
    onProgress: onProgress,
    client: client,
    cancelToken: cancelToken,
  );
}

/// Downloads a registry entry.
///
/// Split from [downloadLocalLlmModel] so a test can drive the whole path with
/// a model whose checksum matches the bytes it serves.
@visibleForTesting
Future<int> downloadLocalLlmModelEntry(
  LocalLlmModel model, {
  required void Function(double) onProgress,
  http.Client? client,
  CancelToken? cancelToken,
}) async {
  _throwIfCancelled(model.id, cancelToken);
  if (model.engine == LocalLlmEngine.edgeLlama) {
    return _downloadEdge(model, onProgress, cancelToken);
  }
  final owned = client == null;
  final c = client ?? http.Client();
  try {
    return await _downloadCactus(model, onProgress, c, cancelToken);
  } finally {
    if (owned) c.close();
  }
}

Future<int> _downloadEdge(
  LocalLlmModel model,
  void Function(double) onProgress,
  CancelToken? cancelToken,
) async {
  await ensureEdgeLlmInitialized();
  Object? lastErr;
  for (final url in model.mirrorUrls) {
    // A cancelled round never touches the next mirror, even after a failure.
    _throwIfCancelled(model.id, cancelToken);
    try {
      var builder = FlutterEdgeAi.installModel(
        modelType: ModelType.qwen35,
        fileType: ModelFileType.gguf,
      ).fromNetwork(url, filename: model.slug, expectedSize: model.sizeBytes).withProgress((p) => onProgress(p / 100));
      if (cancelToken != null) builder = builder.withCancelToken(cancelToken);
      await builder.install();
      // Late completion: the SDK finished after the reader cancelled.
      _throwIfCancelled(model.id, cancelToken);
      await _rememberEdgeSource(model, url);
      return model.sizeBytes;
    } catch (e) {
      if (_cancelled(cancelToken, e)) throw LocalLlmDownloadCancelled(model.id);
      lastErr = e;
    }
  }
  throw LlmException('on-device llm download failed for ${model.id}: $lastErr');
}

Future<int> _downloadCactus(
  LocalLlmModel model,
  void Function(double) onProgress,
  http.Client client,
  CancelToken? cancelToken,
) async {
  final target = await cactusModelDir(model.slug);
  final parent = target.parent;
  await _settleInterruptedDownload(target, model.slug);
  final tmp = await getTemporaryDirectory();
  final zip = File(
    '${tmp.path}/llm-${model.slug}-${DateTime.now().millisecondsSinceEpoch}.zip',
  );
  Object? lastErr;
  try {
    for (final url in model.mirrorUrls) {
      _throwIfCancelled(model.id, cancelToken);
      Directory? staging;
      try {
        await _fetchToFile(client, url, zip, model, onProgress, cancelToken);
        _throwIfCancelled(model.id, cancelToken);
        await parent.create(recursive: true);
        final work = _downloadStaging(target, model.slug);
        await _removeOwnTemp(work);
        staging = await work.create(recursive: true);
        await extractZipToDirectory(zip, staging);
        // A valid-checksum archive that yields no file is not an install; never
        // swap it over a working one.
        if (!await _directoryHasFile(staging)) {
          throw HttpException('archive for ${model.slug} contained no files');
        }
        // Extraction cannot be interrupted; a cancel or an extraction error
        // never leaves a half directory at `target` and never replaces an
        // existing install with an incomplete one.
        _throwIfCancelled(model.id, cancelToken);
        // Swap the finished staging dir in; the old install is only removed
        // once the new one is complete and uncancelled.
        final backup = _downloadBackup(target, model.slug);
        await _removeOwnTemp(backup);
        final hadTarget = await target.exists() && !await FileSystemEntity.isLink(target.path);
        if (hadTarget) await target.rename(backup.path);
        try {
          await staging.rename(target.path);
        } catch (_) {
          if (hadTarget && !await target.exists() && await backup.exists()) await backup.rename(target.path);
          rethrow;
        }
        staging = null;
        if (hadTarget) await _removeOwnTemp(backup);
        // Late cancel: the complete install stays, but the round is cancelled.
        _throwIfCancelled(model.id, cancelToken);
        onProgress(1);
        return model.sizeBytes;
      } catch (e) {
        if (staging != null && await staging.exists()) await staging.delete(recursive: true);
        if (_cancelled(cancelToken, e)) throw LocalLlmDownloadCancelled(model.id);
        lastErr = e;
      }
    }
  } finally {
    if (await zip.exists()) await zip.delete();
  }
  throw LlmException('on-device llm download failed for ${model.id}: $lastErr');
}

Future<bool> _directoryHasFile(Directory dir) async {
  if (!await dir.exists()) return false;
  if (await FileSystemEntity.isLink(dir.path)) return false;
  await for (final entry in dir.list(recursive: true)) {
    if (entry is File && await entry.length() > 0) return true;
  }
  return false;
}

/// Deterministic sibling working dirs owned by one model's download. Only the
/// model's own slug names them: cleanup never scans or matches other models'
/// directories and never follows symlinks.
Directory _downloadStaging(Directory target, String slug) => Directory('${target.parent.path}/.xiaowo-$slug.staging');

Directory _downloadBackup(Directory target, String slug) => Directory('${target.parent.path}/.xiaowo-$slug.old');

Future<void> _removeOwnTemp(Directory dir) async {
  if (!await dir.exists()) return;
  if (await FileSystemEntity.isLink(dir.path)) return;
  await dir.delete(recursive: true);
}

/// Before an explicit download of one model: recover a complete backup left by
/// an interrupted swap, and drop this model's own stale staging/backup.
Future<void> _settleInterruptedDownload(Directory target, String slug) async {
  final staging = _downloadStaging(target, slug);
  final backup = _downloadBackup(target, slug);
  await _removeOwnTemp(staging);
  final targetOk = await _directoryHasFile(target);
  if (!targetOk && await _directoryHasFile(backup)) {
    if (await target.exists() && !await FileSystemEntity.isLink(target.path)) {
      await target.delete(recursive: true);
    }
    await backup.rename(target.path);
    return;
  }
  if (targetOk) await _removeOwnTemp(backup);
}

/// Downloads [url] into [dest], reporting progress and checking the blob's
/// sha256 against the registry. The hash is computed on the way down, so the
/// artifact is not read twice. With a [cancelToken] the request is abortable,
/// so a cancel stops the stream instead of waiting for the whole blob.
Future<void> _fetchToFile(
  http.Client client,
  String url,
  File dest,
  LocalLlmModel model,
  void Function(double) onProgress,
  CancelToken? cancelToken,
) async {
  final uri = Uri.parse(url);
  final request = cancelToken == null
      ? http.Request('GET', uri)
      : http.AbortableRequest('GET', uri, abortTrigger: cancelToken.whenCancelled);
  final res = await client.send(request);
  if (res.statusCode != 200) {
    throw HttpException('${res.statusCode} from $url');
  }
  final total = res.contentLength ?? model.sizeBytes;
  var received = 0;
  final digestSink = _DigestSink();
  final hashSink = sha256.startChunkedConversion(digestSink);
  final sink = dest.openWrite();
  try {
    await for (final chunk in res.stream) {
      sink.add(chunk);
      hashSink.add(chunk);
      received += chunk.length;
      if (total > 0) onProgress((received / total).clamp(0, 1).toDouble());
    }
    await sink.flush();
    await sink.close();
  } catch (e) {
    await sink.close().catchError((_) {});
    rethrow;
  }
  hashSink.close();
  if (digestSink.hex != model.sha256) {
    throw HttpException(
      'sha256 mismatch for $url: got ${digestSink.hex}, '
      'expected ${model.sha256}',
    );
  }
}

/// Collects the sha256 digest of a download stream. `package:convert`'s
/// AccumulatorSink does the same, but the app does not depend on it.
class _DigestSink implements Sink<Digest> {
  Digest? _digest;

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}

  /// The digest as lowercase hex, empty before the stream ends.
  String get hex => _digest?.toString() ?? '';
}

/// Streams every file of [zip] into [target].
///
/// The archive is decoded from an [InputFileStream], so the 573MB (0.8B) and
/// 1.3GB (2B) artifacts never land in memory at once. The central directory
/// is read first (a few hundred small entries), then every member is
/// decompressed straight into its file.
Future<void> extractZipToDirectory(File zip, Directory target) async {
  final root = target.absolute.path;
  final input = InputFileStream(zip.path);
  try {
    final entries = <ArchiveFile>[];
    ZipDecoder().decodeStream(input, callback: entries.add);
    for (final entry in entries) {
      if (!entry.isFile) continue;
      final out = File('$root${Platform.pathSeparator}${entry.name}');
      final path = out.absolute.path;
      // Zip-slip guard: an entry must not write outside the target.
      if (path != root && !path.startsWith('$root${Platform.pathSeparator}')) {
        throw FormatException('zip entry escapes target: ${entry.name}');
      }
      await out.parent.create(recursive: true);
      final output = OutputFileStream(out.path);
      try {
        entry.writeContent(output);
      } finally {
        output.closeSync();
      }
    }
  } finally {
    input.closeSync();
  }
}

/// Removes the selected model from whichever engine owns it.
Future<void> deleteLocalLlmModel(String id) async {
  final model = localLlmModel(id);
  if (model == null) return;
  await deleteLocalLlmModelEntry(model);
}

/// Removes a registry entry's model from whichever engine owns it.
///
/// Split from [deleteLocalLlmModel] so a test can drive it with a model of
/// its own.
@visibleForTesting
Future<void> deleteLocalLlmModelEntry(LocalLlmModel model) async {
  if (model.engine == LocalLlmEngine.edgeLlama) {
    await ensureEdgeLlmInitialized();
    if (await FlutterEdgeAi.isModelInstalled(model.slug)) {
      await FlutterEdgeAi.uninstallModel(model.slug);
    }
    final sources = await _readEdgeSources();
    if (sources.remove(model.id) != null) {
      final file = await _edgeSourceFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(sources), flush: true);
    }
    return;
  }
  final dir = await cactusModelDir(model.slug);
  await _removeOwnTemp(_downloadStaging(dir, model.slug));
  await _removeOwnTemp(_downloadBackup(dir, model.slug));
  if (await dir.exists() && !await FileSystemEntity.isLink(dir.path)) await dir.delete(recursive: true);
}

/// The 0.6B GGUF the retired llama.cpp surface downloaded is dead weight
/// (~378MB). Deleting it is safe: no code reads that path any more.
Future<void> purgeLegacyLocalLlmModel() async {
  try {
    final support = await getApplicationSupportDirectory();
    final legacy = File('${support.path}/models/llm/qwen3-0.6b-q4_k_m.gguf');
    if (await legacy.exists()) await legacy.delete();
  } catch (_) {
    // Best effort: an unreadable legacy path must not fail the cards page.
  }
}
