import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:flutter_backend/embedded.dart';

void main() {
  test('embedded server binds loopback, serves the API, and closes', () async {
    final dir = await Directory.systemTemp.createTemp('omi-embedded-test');
    final server = await LocalBackendServer.start(dbPath: '${dir.path}/t.db');
    addTearDown(() async {
      await server.close();
      await dir.delete(recursive: true);
    });

    expect(server.uri.host, '127.0.0.1');
    expect(server.uri.port, isNot(0));

    final client = HttpClient();
    addTearDown(client.close);
    final res = await (await client.getUrl(server.uri.resolve('/health'))).close();
    expect(res.statusCode, 200);
    expect(await res.transform(utf8.decoder).join(), contains('ok'));
  });

  // The app calls close() from its `detached` lifecycle hook and never awaits
  // it: the engine destroys the isolate right after. A listener that only
  // closed asynchronously would outlive its isolate and keep completing
  // handshakes nobody accepts (phone-batch-mic test plan F8).
  test('close() releases the listening port synchronously', () async {
    final dir = await Directory.systemTemp.createTemp('omi-embedded-test');
    final server = await LocalBackendServer.start(dbPath: '${dir.path}/t.db');
    final port = server.uri.port;
    addTearDown(() async {
      await server.close();
      await dir.delete(recursive: true);
    });

    // Not awaited: the next statement runs before the close future completes.
    final closed = server.close();
    await expectLater(Socket.connect(InternetAddress.loopbackIPv4, port), throwsA(isA<SocketException>()));
    await closed;
  });
}
