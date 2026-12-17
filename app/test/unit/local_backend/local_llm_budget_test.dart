// Token estimation and the prompt trim for the on-device chat path.
//
// The trim is the app's last line of defence against the engine refusing a
// prompt that fills the context window, so the rules are pinned here: the
// system prompt and the current question survive, the history gives up its
// oldest turns first, and a quarter of the input budget stays unspent.

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/local_backend/local_llm_budget.dart';

/// A message with [text] as its content.
Map<String, String> msg(String role, String text) => {'role': role, 'content': text};

void main() {
  group('estimateTokens', () {
    test('an empty string costs nothing', () {
      expect(estimateTokens(''), 0);
    });

    test('ASCII costs about four characters per token, rounded up', () {
      expect(estimateTokens('a'), 1);
      expect(estimateTokens('abcd'), 1);
      expect(estimateTokens('abcde'), 2);
      expect(estimateTokens('a' * 40), 10);
    });

    test('full-width characters cost about one token each', () {
      expect(estimateTokens('你'), 1);
      expect(estimateTokens('你好'), 2);
      expect(estimateTokens('你好吗'), 3);
    });

    test('mixed text counts the two parts apart', () {
      // One CJK character plus one ASCII character: 1 + ceil(1/4) = 2.
      expect(estimateTokens('你a'), 2);
    });

    test('the estimate never understates the text', () {
      const text = '小蜗 端侧 LLM 上下文预算 abcdefgh';
      expect(estimateTokens(text), greaterThanOrEqualTo(text.length ~/ 4));
    });
  });

  group('LlmPromptBudget.usableTokens', () {
    test('the reply is reserved before the prompt gets a share', () {
      expect(LlmPromptBudget(contextSize: 4096, maxTokens: 768).usableTokens, 2496);
      expect(LlmPromptBudget(contextSize: 8192, maxTokens: 768).usableTokens, 5568);
    });

    test('at least a quarter of the input budget stays unspent', () {
      for (final window in [2048, 4096, 8192]) {
        final budget = LlmPromptBudget(contextSize: window, maxTokens: 768);
        final input = window - 768;
        expect(budget.usableTokens, lessThanOrEqualTo((input * 0.75).floor()));
        expect(budget.usableTokens, lessThan(input));
      }
    });

    test('a window smaller than the reply still leaves a usable budget', () {
      final budget = LlmPromptBudget(contextSize: 256, maxTokens: 768);
      expect(budget.usableTokens, greaterThan(0));
    });
  });

  group('LlmPromptBudget.fit', () {
    test('a prompt that fits is passed on unchanged', () {
      final budget = LlmPromptBudget(contextSize: 4096, maxTokens: 768);
      final messages = [
        msg('system', '你是小蜗'),
        msg('user', '你好'),
        msg('assistant', '你好呀'),
        msg('user', '今天做什么'),
      ];

      final fit = budget.fit(messages);

      expect(fit.messages, messages);
      expect(fit.droppedMessages, 0);
      expect(fit.overBudget, isFalse);
      expect(fit.estimatedTokens, budget.estimateMessageTokens(messages));
    });

    test('the history gives up its oldest turns first', () {
      // 14 tokens per long message, 6 for the short question: 62 > 60.
      final budget = LlmPromptBudget(contextSize: 100, maxTokens: 20);
      final messages = [
        msg('system', 'S' * 40),
        msg('user', 'A' * 40),
        msg('assistant', 'A' * 40),
        msg('user', 'A' * 40),
        msg('user', 'Q' * 8),
      ];

      final fit = budget.fit(messages);

      expect(fit.droppedMessages, 1);
      expect(fit.overBudget, isFalse);
      // The oldest turn is the one that went; the rest kept their order.
      expect(fit.messages.map((m) => m['content']), [
        'S' * 40,
        'A' * 40,
        'A' * 40,
        'Q' * 8,
      ]);
    });

    test('the system prompt and the current question are never dropped', () {
      final budget = LlmPromptBudget(contextSize: 100, maxTokens: 20);
      final messages = [
        msg('system', 'S' * 400),
        msg('user', 'A' * 400),
        msg('assistant', 'A' * 400),
        msg('user', 'Q' * 8),
      ];

      final fit = budget.fit(messages);

      expect(fit.messages.map((m) => m['content']), ['S' * 400, 'Q' * 8]);
      expect(fit.droppedMessages, 2);
      // The protected messages alone do not fit: the caller is told.
      expect(fit.overBudget, isTrue);
    });

    test('a system-only prompt is kept whole', () {
      final budget = LlmPromptBudget(contextSize: 100, maxTokens: 20);
      final messages = [msg('system', 'S' * 400)];

      final fit = budget.fit(messages);

      expect(fit.messages, messages);
      expect(fit.droppedMessages, 0);
      expect(fit.overBudget, isTrue);
    });

    test('an empty prompt is left alone', () {
      final budget = LlmPromptBudget(contextSize: 4096, maxTokens: 768);

      final fit = budget.fit([]);

      expect(fit.messages, isEmpty);
      expect(fit.droppedMessages, 0);
      expect(fit.estimatedTokens, 0);
      expect(fit.overBudget, isFalse);
    });

    test('a trailing assistant turn is history and may be dropped', () {
      final budget = LlmPromptBudget(contextSize: 100, maxTokens: 20);
      final messages = [
        msg('system', 'S' * 40),
        msg('user', 'Q' * 8),
        msg('assistant', 'A' * 200),
      ];

      final fit = budget.fit(messages);

      expect(fit.messages.map((m) => m['content']), ['S' * 40, 'Q' * 8]);
      expect(fit.droppedMessages, 1);
    });

    test('the tool-result turn the router appends last is the current message', () {
      // The tool loop appends "工具 x 返回: …" as a user turn; it is the last
      // user message, so it is the one the trim keeps.
      final budget = LlmPromptBudget(contextSize: 100, maxTokens: 20);
      final messages = [
        msg('system', 'S' * 40),
        msg('user', 'Q' * 8),
        msg('assistant', 'A' * 200),
        msg('user', '工具 search 返回: NaN'),
      ];

      final fit = budget.fit(messages);

      expect(fit.messages.last['content'], startsWith('工具 search 返回:'));
      expect(fit.messages.first['content'], 'S' * 40);
      expect(fit.droppedMessages, 2);
    });
  });
}
