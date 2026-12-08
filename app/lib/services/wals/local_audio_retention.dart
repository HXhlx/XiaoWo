import 'package:omi/backend/schema/bt_device/bt_device.dart' show BleAudioCodec;
import 'package:omi/services/wals/wal.dart';

/// The days / 2 GB on-phone audio policy (owner decision 2026-12-08). Pure: it decides which
/// retained recordings may go and in what order; `LocalWalSyncImpl` deletes them. The user picks
/// 1–30 days in Settings (default 7); the 2 GB cap and the low-disk path are fixed.
///
/// Only two kinds of file are ever deletable here: pendant playback copies (never custody; they go
/// first) and confirmed, retained audio (`synced` with `syncedAt > 0`), never the only copy of a
/// conversation's audio (an on-device result has no server audio).
/// Custody (waiting, uploading, failed, refused), on-device pending, Transcribe Later holds,
/// transport-only `syncedAt == 0` rows and sole copies are never selected (CUSTODY rule 2).
class LocalAudioRetention {
  const LocalAudioRetention({
    this.days = defaultDays,
    this.capBytes = defaultCapBytes,
    this.lowDiskEnabled = true,
  });

  static const defaultDays = 7;
  static const defaultCapBytes = 2 * 1024 * 1024 * 1024;

  /// Below this much free space, retained audio is freed oldest first until [lowDiskTargetBytes].
  static const lowDiskFloorBytes = 2 * 1024 * 1024 * 1024;
  static const lowDiskTargetBytes = 2560 * 1024 * 1024;

  /// Confirmed audio younger than this many seconds since confirmation always stays, so an old
  /// backlog that just uploaded is not deleted on the same day.
  static const confirmationGraceSeconds = 86400;

  final int days;
  final int capBytes;

  /// Whether low disk frees retained audio before its time.
  final bool lowDiskEnabled;

  /// The user's setting decides the day count; anything outside 1–30 reads as the nearest bound.
  /// 小蜗 has no PostHog, so no remote payload or kill switch can change it.
  static LocalAudioRetention forDays(int days) => LocalAudioRetention(days: days.clamp(1, 30));

  /// Reads a remote payload defensively: days 1–30 and cap 256 MB–10 GB (whole numbers, ints or
  /// A file's size from the index alone, without touching the disk: the recorded byte count when
  /// the producer stored one, else the codec's rate. Opus WALs run about 4.4 KB/s with framing
  /// (32 kbps VBR, DESIGN §2.1); PCM16 is exact.
  static int estimatedBytes(Wal wal) {
    if (wal.storageTotalBytes > 0) return wal.storageTotalBytes;
    final seconds = wal.seconds > 0 ? wal.seconds : 0;
    final perSecond = switch (wal.codec) {
      BleAudioCodec.pcm16 => wal.sampleRate * 2 * wal.channel + 400,
      BleAudioCodec.pcm8 => wal.sampleRate * wal.channel + 400,
      BleAudioCodec.opusFS320 => 8400,
      _ => 4600,
    };
    return seconds * perSecond;
  }

  /// Whether retention may ever delete [wal].
  static bool deletable(Wal wal) {
    if (wal.storage != WalStorage.disk) return false;
    // A playback copy is never custody: always deletable, and deleted first.
    if (wal.playbackCopy) return true;
    return wal.status == WalStatus.synced &&
        wal.syncedAt > 0 &&
        wal.onDeviceConversation == null &&
        !wal.holdForUser &&
        !wal.isSyncing;
  }

  /// Deletion order for [rows]: expired first (oldest recording first), then the oldest until retained audio fits [capBytes], then, when
  /// [freeBytes] is below [lowDiskFloorBytes], the oldest until [lowDiskTargetBytes] would be free.
  /// [sizeOf] is each file's size in bytes; [protectedIds] (files being played) are skipped.
  List<Wal> select(
    Iterable<Wal> rows, {
    required int nowSeconds,
    required int Function(Wal wal) sizeOf,
    int? freeBytes,
    Set<String> protectedIds = const {},
  }) {
    final candidates = rows.where((wal) => deletable(wal) && !protectedIds.contains(wal.id)).toList()
      ..sort(_oldestFirst);
    final cutoff = nowSeconds - days * 86400;
    final chosen = <Wal>[];
    final kept = <Wal>[];
    for (final wal in candidates) {
      final recordedEnd = wal.timerStart + wal.seconds;
      final confirmedLongEnough = wal.playbackCopy || wal.syncedAt <= nowSeconds - confirmationGraceSeconds;
      if (recordedEnd <= cutoff && confirmedLongEnough) {
        chosen.add(wal);
      } else {
        kept.add(wal);
      }
    }
    var retained = kept.fold<int>(0, (total, wal) => total + sizeOf(wal));
    final byAge = List.of(kept)..sort(_oldestFirst);
    var index = 0;
    while (retained > capBytes && index < byAge.length) {
      final wal = byAge[index++];
      chosen.add(wal);
      retained -= sizeOf(wal);
    }
    if (lowDiskEnabled && freeBytes != null && freeBytes < lowDiskFloorBytes) {
      var freed = chosen.fold<int>(0, (total, wal) => total + sizeOf(wal));
      while (freeBytes + freed < lowDiskTargetBytes && index < byAge.length) {
        final wal = byAge[index++];
        chosen.add(wal);
        freed += sizeOf(wal);
      }
    }
    return chosen;
  }

  /// Playback copies before confirmed audio, then the oldest recording first.
  static int _oldestFirst(Wal a, Wal b) {
    if (a.playbackCopy != b.playbackCopy) return a.playbackCopy ? -1 : 1;
    return (a.timerStart + a.seconds).compareTo(b.timerStart + b.seconds);
  }
}
