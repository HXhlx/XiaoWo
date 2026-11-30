import 'package:flutter_test/flutter_test.dart';

import 'package:omi/services/experiments/summary_generation_gate.dart';

void main() {
  tearDown(() {
    SummaryGenerationV2Gate.debugOverride = null;
  });

  test('retired rollout stays off without reading the store', () async {
    SummaryGenerationV2Gate.debugOverride = null;
    var reads = 0;
    final result = await SummaryGenerationV2Gate.refresh(readFlag: (_) async {
      reads++;
      return true;
    });
    expect(result, isFalse);
    expect(SummaryGenerationV2Gate.isEnabled, isFalse);
    expect(reads, 0);
  });
}
