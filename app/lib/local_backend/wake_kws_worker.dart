import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/local_backend/sherpa_kws_surface.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// How much audio around a wake word the owner gate compares.
///
/// The window holds the wake word and the speech after it: 1.5 s before the
/// phrase was recognised (the phrase itself sits at the end of it) and 2.5 s
/// after it, 4 s in total. A longer window would dilute the owner's voice
/// with more of the room; a shorter one gives the embedding model too little
/// to work with.
const int kWakePreRollBytes = 16000 * 2 * 3 ~/ 2;
const int kWakePostHitBytes = 16000 * 2 * 5 ~/ 2;

/// The shortest window the gate will look at. Below this the embedding model
/// has too little speech and the wake cannot be judged.
const int kWakeWindowMinBytes = 16000 * 2 * 2;

/// The keyword spotter the wake listener talks to.
///
/// The interface exists so the listener can be driven by fixture audio in a
/// test, where no model is downloaded and no isolate is spawned.
abstract class WakeKwsSpotter {
  /// Feeds one device packet (the transport header included).
  void feed(List<int> packet, BleAudioCodec codec);

  /// Stops the spotter and frees what it holds.
  void close();
}

/// The keyword spotter, in its own isolate.
///
/// The capture path hands it the device's packets; it decodes them to 16 kHz
/// PCM, feeds the sherpa spotter, and keeps the rolling window the owner
/// gate compares. Everything expensive happens here, so the capture thread
/// only ever copies bytes into a message — the transcript path is untouched.
class WakeKwsWorker implements WakeKwsSpotter {
  WakeKwsWorker._(this._commands, this._isolate, this._events);

  final SendPort _commands;
  final Isolate _isolate;
  final ReceivePort _events;
  StreamSubscription<dynamic>? _subscription;

  @override
  void feed(List<int> packet, BleAudioCodec codec) {
    _commands.send(<Object?>['packet', Uint8List.fromList(packet), codec]);
  }

  @override
  void close() {
    _commands.send(<Object?>['close']);
    _subscription?.cancel();
    _events.close();
    _isolate.kill(priority: Isolate.immediate);
  }
}

/// Starts the worker. Null when the model could not be opened — the caller
/// then keeps the wake feature off instead of failing loudly.
Future<WakeKwsSpotter?> startWakeKwsSpotter({
  required String modelDir,
  required String keywordsLine,
  required void Function(Uint8List windowPcm) onWindow,
  required void Function(String keyword) onKeyword,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final events = ReceivePort();
  final commands = ReceivePort();
  late final Isolate isolate;
  try {
    isolate = await Isolate.spawn(
      _workerMain,
      _WorkerStart(modelDir, keywordsLine, commands, events.sendPort),
      debugName: 'wake-kws',
      errorsAreFatal: false,
    );
  } catch (e) {
    events.close();
    commands.close();
    return null;
  }
  final ready = Completer<bool>();
  final subscription = events.listen((message) {
    if (message is! List || message.isEmpty) return;
    switch (message[0]) {
      case 'ready':
        if (!ready.isCompleted) ready.complete(true);
      case 'error':
        if (!ready.isCompleted) ready.complete(false);
      case 'keyword':
        if (message.length > 1 && message[1] is String) onKeyword(message[1] as String);
      case 'window':
        if (message.length > 1 && message[1] is Uint8List) onWindow(message[1] as Uint8List);
    }
  });
  bool started;
  try {
    started = await ready.future.timeout(timeout, onTimeout: () => false);
  } catch (_) {
    started = false;
  }
  if (!started) {
    await subscription.cancel();
    events.close();
    commands.close();
    isolate.kill(priority: Isolate.immediate);
    return null;
  }
  final worker = WakeKwsWorker._(commands.sendPort, isolate, events);
  // The port stays open for the worker's lifetime; the subscription owns it.
  worker._subscription = subscription;
  return worker;
}

/// The worker's own bookkeeping: the spotter, the opus decoder and the
/// rolling window.
class _WorkerState {
  _WorkerState(this.modelDir, this.keywordsLine, this.events);

  final String modelDir;
  final String keywordsLine;

  /// Where the window and the keyword go.
  final SendPort events;

  SherpaKwsSession? session;
  SimpleOpusDecoder? opus;

  /// The rolling window: the newest audio, oldest first.
  final List<Uint8List> chunks = <Uint8List>[];
  int chunkBytes = 0;

  /// True while a window is being collected after a hit.
  bool collecting = false;
  int postHitBytes = 0;
}

class _WorkerStart {
  const _WorkerStart(this.modelDir, this.keywordsLine, this.commands, this.events);

  final String modelDir;
  final String keywordsLine;

  /// The port the app isolate sends commands to.
  final ReceivePort commands;

  /// The port the worker sends the window and the keyword back on.
  final SendPort events;
}

void _workerMain(_WorkerStart start) {
  final state = _WorkerState(start.modelDir, start.keywordsLine, start.events);
  late final StreamSubscription<dynamic> subscription;
  subscription = start.commands.listen((message) {
    if (message is! List || message.isEmpty) return;
    switch (message[0]) {
      case 'packet':
        if (message.length < 3) return;
        final packet = message[1];
        final codec = message[2];
        if (packet is Uint8List && codec is BleAudioCodec) _feedPacket(state, packet, codec);
      case 'close':
        state.session?.dispose();
        state.opus?.destroy();
        subscription.cancel();
        start.events.send(<Object?>['closed']);
        Isolate.exit();
    }
  });
  try {
    sherpa.initBindings();
    final session = SherpaKws.at(state.modelDir).createSession(keywordsLine: state.keywordsLine);
    state.session = session;
    start.events.send(<Object?>['ready']);
  } catch (e) {
    start.events.send(<Object?>['error', e.toString()]);
  }
}

/// Decodes one device packet into 16 kHz PCM and feeds the spotter.
void _feedPacket(_WorkerState state, Uint8List packet, BleAudioCodec codec) {
  if (packet.length <= 3) return;
  final payload = Uint8List.fromList(packet.sublist(3));
  final Uint8List pcm;
  if (codec == BleAudioCodec.pcm16) {
    pcm = payload;
  } else if (codec.isOpusSupported()) {
    final samples = _decodeOpus(state, payload);
    if (samples == null) return;
    pcm = samples;
  } else {
    return;
  }
  if (pcm.isEmpty) return;
  _append(state, pcm);
  final keyword = state.session?.accept(pcm);
  if (keyword == null || keyword.isEmpty) return;
  state.events.send(<Object?>['keyword', keyword]);
  state.collecting = true;
  state.postHitBytes = 0;
}

/// The opus frames of the 小蜗, decoded to 16 kHz mono PCM16. Null when the
/// frame could not be decoded — one bad frame must not stop the stream.
Uint8List? _decodeOpus(_WorkerState state, Uint8List payload) {
  try {
    final decoder = state.opus ??= SimpleOpusDecoder(sampleRate: 16000, channels: 1);
    final samples = decoder.decode(input: payload);
    if (samples.isEmpty) return null;
    final bytes = Uint8List(samples.length * 2);
    final view = ByteData.view(bytes.buffer);
    for (var i = 0; i < samples.length; i++) {
      view.setInt16(i * 2, samples[i], Endian.little);
    }
    return bytes;
  } catch (_) {
    return null;
  }
}

/// Keeps the rolling window: the newest [kWakePreRollBytes + kWakePostHitBytes]
/// of audio, oldest first.
void _append(_WorkerState state, Uint8List pcm) {
  state.chunks.add(pcm);
  state.chunkBytes += pcm.length;
  const budget = kWakePreRollBytes + kWakePostHitBytes;
  while (state.chunkBytes > budget && state.chunks.length > 1) {
    state.chunkBytes -= state.chunks.removeAt(0).length;
  }
  if (!state.collecting) return;
  state.postHitBytes += pcm.length;
  if (state.postHitBytes >= kWakePostHitBytes) {
    _sendWindow(state);
  }
}

/// Sends the collected window to the app isolate.
void _sendWindow(_WorkerState state) {
  state.collecting = false;
  state.postHitBytes = 0;
  if (state.chunkBytes < kWakeWindowMinBytes) {
    // Too little speech to judge: the gate is told nothing, which it reads
    // as an unverifiable wake.
    state.events.send(<Object?>['window', Uint8List(0)]);
    return;
  }
  final window = Uint8List(state.chunkBytes);
  var offset = 0;
  for (final chunk in state.chunks) {
    window.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
  }
  state.events.send(<Object?>['window', window]);
}
