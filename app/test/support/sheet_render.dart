import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/ui/ui.dart';

import '../helpers/sfpro_font_fixtures.dart';

/// Renders a sheet's content at a fixed device size, optionally wrapped in the sheet chrome, and
/// writes a review PNG of it when `--dart-define=OMI_STOREFRONT_UI_EVIDENCE_DIR=<dir>` is set.
const evidence = String.fromEnvironment('OMI_STOREFRONT_UI_EVIDENCE_DIR');
const boundaryKey = Key('storefront_evidence');

Future<void> capture(WidgetTester tester, String name) async {
  if (evidence.isEmpty) return;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  InlineSpan productFont(InlineSpan span) {
    if (span is! TextSpan) return span;
    final style = span.style ?? const TextStyle();
    return TextSpan(
      text: span.text,
      // Keep package icon fonts intact: copying their already-qualified fontFamily
      // would apply the package prefix a second time.
      style: style.fontFamily == null ? style.copyWith(fontFamily: 'SF Pro Display') : style,
      children: span.children?.map(productFont).toList(),
      recognizer: span.recognizer,
      semanticsLabel: span.semanticsLabel,
      locale: span.locale,
    );
  }

  for (final element in find.byType(RichText).evaluate()) {
    final paragraph = element.renderObject;
    if (paragraph is RenderParagraph) paragraph.text = productFont(paragraph.text);
  }
  void repaint(RenderObject object) {
    object.visitChildren(repaint);
    object.markNeedsPaint();
  }

  repaint(tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey)));
  await tester.pump();
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(evidence).create(recursive: true);
    await File('$evidence/$name').writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

Future<void> pumpSheet(
  WidgetTester tester, {
  required Widget content,
  bool dark = true,
  Size size = const Size(390, 844),
  double scale = 1,
  String? title = 'Plans',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final previousPalette = OmiColors.active;
  addTearDown(() => OmiColors.active = previousPalette);
  OmiColors.active = dark ? OmiPalette.dark : OmiPalette.light;
  await tester.runAsync(() async {
    final fonts = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
    for (final entry in fonts) {
      final loader = FontLoader(entry['family'] as String);
      for (final font in entry['fonts'] as List<dynamic>) {
        loader.addFont(rootBundle.load(font['asset'] as String));
      }
      await loader.load();
    }
    for (final family in [
      'Roboto',
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
      '.SF UI Text',
      '.SF UI Display',
      'SF Pro Display',
      'FlutterTest',
      'Ahem'
    ]) {
      final loader = FontLoader(family)
        ..addFont(sfProFont('SFPRODISPLAYREGULAR.OTF'))
        ..addFont(sfProFont('SFPRODISPLAYMEDIUM.OTF'));
      await loader.load();
    }
  });
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(MaterialApp(
    key: UniqueKey(),
    debugShowCheckedModeBanner: false,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: buildOmiTheme(brightness: dark ? Brightness.dark : Brightness.light).copyWith(
      platform: TargetPlatform.iOS,
      textTheme: buildOmiTheme(brightness: dark ? Brightness.dark : Brightness.light)
          .textTheme
          .apply(fontFamily: 'SF Pro Display'),
    ),
    builder: (context, child) =>
        MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
    home: RepaintBoundary(
      key: boundaryKey,
      child: Scaffold(
        body: Align(
          alignment: title == null ? Alignment.topCenter : Alignment.bottomCenter,
          child: title == null ? content : OmiSheetScaffold(title: title, padding: EdgeInsets.zero, child: content),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}
