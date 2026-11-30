import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/experiments/plan_storefront_gate.dart';

void main() {
  test('retired storefront rollouts stay off without reading the store', () async {
    var reads = 0;
    Future<bool> read(String key) async {
      reads++;
      return true;
    }

    expect(await PlanStorefrontGate.sheetEnabled(readFlag: read), isFalse);
    expect(await PlanStorefrontGate.upsellsEnabled(readFlag: read), isFalse);
    expect(await PlanStorefrontGate.contextualEnabled(readFlag: read), isFalse);
    expect(reads, 0);
  });
}
