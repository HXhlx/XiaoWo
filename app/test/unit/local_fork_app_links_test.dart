import 'package:flutter_test/flutter_test.dart';

import 'package:omi/core/app_shell.dart';

void main() {
  group('localForkBlocksAppLink', () {
    final callbacks = <String>['todoist', 'asana', 'google-tasks', 'clickup', 'google_calendar'];

    test('local fork drops every third-party integration OAuth callback', () {
      for (final host in callbacks) {
        final uri = Uri.parse('https://$host/callback?success=true&code=secret-token');
        expect(localForkBlocksAppLink(uri, localFork: true), isTrue, reason: host);
        expect(localForkBlocksAppLink(uri, localFork: false), isFalse, reason: host);
      }
    });

    test('local fork drops paid-plan and integration marketplace targets', () {
      for (final raw in [
        'omi://app/unlimited?source=test',
        'omi://app/apps/paid-integration?token=secret',
        'https://h.omi.me/apps/some-app',
      ]) {
        final uri = Uri.parse(raw);
        expect(localForkBlocksAppLink(uri, localFork: true), isTrue, reason: raw);
        expect(localForkBlocksAppLink(uri, localFork: false), isFalse, reason: raw);
      }
    });

    test('local fork keeps its own links, haptics, shared tasks and wrapped', () {
      for (final raw in [
        'omi://device/haptic?level=2',
        'omi://app/conversation/conversation-1',
        'omi://app/settings',
        'omi://app/action-items',
        'https://h.omi.me/conversation/conversation-1',
        'https://h.omi.me/items?conversation=conversation-1&task=task-1&memory=memory-1',
        'https://h.omi.me/task/task-1',
        'https://xiaowozhushou.icu/tasks/share-token',
        'https://xiaowozhushou.icu/wrapped',
        'https://todoist/settings',
        'omi://app/apps',
      ]) {
        final uri = Uri.parse(raw);
        expect(localForkBlocksAppLink(uri, localFork: true), isFalse, reason: raw);
        expect(localForkBlocksAppLink(uri, localFork: false), isFalse, reason: raw);
      }
    });
  });
}
