import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/onboarding/local/local_fork_onboarding_flow.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  testWidgets('walks privacy, providers, voiceprint in order', (tester) async {
    final seen = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: LocalForkOnboardingFlow(
        privacyStep: (onAgree) => _Button(label: 'privacy', onTap: onAgree),
        providerStep: (onDone) => _Button(label: 'providers', onTap: onDone),
        voiceprintStep: (onDone, onSkip) => _Button(label: 'voiceprint', onTap: onDone),
        onComplete: () async => seen.add('complete'),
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

  testWidgets('voiceprint step goes back to providers', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: LocalForkOnboardingFlow(
        privacyStep: (onAgree) => _Button(label: 'privacy', onTap: onAgree),
        providerStep: (onDone) => _Button(label: 'providers', onTap: onDone),
        voiceprintStep: (onDone, onSkip) => _Button(label: 'voiceprint', onTap: onSkip),
        onComplete: () async {},
      ),
    ));
    await tester.tap(find.text('privacy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('providers'));
    await tester.pumpAndSettle();
    expect(find.text('voiceprint'), findsOneWidget);

    await tester.tap(find.byKey(const Key('onboarding_back')));
    await tester.pumpAndSettle();

    expect(find.text('providers'), findsOneWidget);
  });
}

class _Button extends StatelessWidget {
  const _Button({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Scaffold(body: Center(child: TextButton(onPressed: onTap, child: Text(label))));
}