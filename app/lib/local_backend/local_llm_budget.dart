/// Token budget for an on-device prompt.
///
/// The on-device engines have a hard context window: the system prompt (the
/// 小蜗 persona, the tool protocol, the recall snippets), the chat history and
/// the reply share one KV-cache budget. The chat path used to hand the engine
/// everything it had — twenty history turns by *count*, never by tokens — so a
/// tool-heavy conversation overflowed the window and the engine refused the
/// prompt instead of answering.
///
/// This module owns the estimate and the trim. It counts the prompt with a
/// conservative heuristic (neither engine exposes a tokenizer to the app), it
/// keeps a quarter of the input budget back as a safety margin, and it drops
/// the oldest history until the rest fits. The system prompt and the current
/// question are never dropped.
library;

/// Tokens a message costs beyond its text: the chat template's role markers
/// (`<|im_start|>user`, `<|im_end|>`) and the separators around them.
const int kMessageOverheadTokens = 4;

/// The share of the input budget kept back for the estimate's own error and
/// the chat template's overhead. A quarter is the floor the trim guarantees.
const double kPromptSafetyMargin = 0.25;

/// A conservative estimate of the tokens [text] costs.
///
/// Full-width characters (CJK, kana, Hangul, emoji) cost about one token
/// each; ASCII text about four characters per token. The ASCII part is
/// rounded up, so the estimate never understates the prompt. It is an
/// estimate, not a tokenizer count — the safety margin covers the gap.
int estimateTokens(String text) {
  if (text.isEmpty) return 0;
  var nonAscii = 0;
  var ascii = 0;
  for (final rune in text.runes) {
    if (rune < 0x80) {
      ascii++;
    } else {
      nonAscii++;
    }
  }
  return nonAscii + (ascii / 4).ceil();
}

/// The role of [message]: `system`, `assistant` or `user`. A message
/// without a role is a user turn, like the backends read it.
String messageRole(Map<String, String> message) {
  final role = message['role'] ?? 'user';
  if (role == 'system') return 'system';
  if (role == 'assistant') return 'assistant';
  return 'user';
}

/// The prompt budget of one on-device model.
///
/// [contextSize] is the engine's whole context window (prompt *and* reply);
/// [maxTokens] is the reply the caller asks for, which is reserved before the
/// prompt gets a share. What is left, minus the safety margin, is what the
/// prompt may use.
class LlmPromptBudget {
  LlmPromptBudget({
    required this.contextSize,
    required this.maxTokens,
    this.safetyMargin = kPromptSafetyMargin,
  })  : assert(contextSize > 0, 'contextSize must be positive'),
        assert(maxTokens >= 0, 'maxTokens must not be negative'),
        assert(safetyMargin >= 0 && safetyMargin < 1, 'safetyMargin must be a share below 1');

  /// The engine's context window, in tokens.
  final int contextSize;

  /// The reply the caller asked for, in tokens.
  final int maxTokens;

  /// The share of the input budget kept back as a safety margin.
  final double safetyMargin;

  /// The tokens the prompt may use: the window minus the reply, minus the
  /// safety margin. Never below one token, so a tiny window still trims.
  int get usableTokens {
    final input = contextSize - maxTokens;
    final base = input > 0 ? input : contextSize;
    final usable = (base * (1 - safetyMargin)).floor();
    return usable > 0 ? usable : 1;
  }

  /// The tokens [messages] cost, as [estimateTokens] counts them.
  int estimateMessageTokens(List<Map<String, String>> messages) {
    var total = 0;
    for (final message in messages) {
      total += estimateTokens(message['content'] ?? '') + kMessageOverheadTokens;
    }
    return total;
  }

  /// Trims [messages] until they fit [usableTokens].
  ///
  /// The system messages (the persona, the tool protocol and the recall
  /// snippets the router folds into one system turn) and the current user
  /// message are kept; every other message is history, and the history gives
  /// up its oldest entries first. When the protected messages alone do not
  /// fit, they are still kept — the fit reports [LlmPromptFit.overBudget] so
  /// the caller can log it, and the engine gets the truth instead of a
  /// silently shortened question.
  LlmPromptFit fit(List<Map<String, String>> messages) {
    final tokens = <int>[
      for (final message in messages) estimateTokens(message['content'] ?? '') + kMessageOverheadTokens,
    ];
    final currentQuestion = _lastUserIndex(messages);
    final protected = <bool>[
      for (var i = 0; i < messages.length; i++) messageRole(messages[i]) == 'system' || i == currentQuestion,
    ];
    var total = tokens.fold<int>(0, (sum, t) => sum + t);
    final usable = usableTokens;
    final dropped = <bool>[for (var _ in messages) false];

    // Oldest first: the history gives up its earliest turns before its later
    // ones, so the conversation stays coherent.
    for (var i = 0; i < messages.length; i++) {
      if (total <= usable) break;
      if (protected[i]) continue;
      total -= tokens[i];
      dropped[i] = true;
    }

    final kept = <Map<String, String>>[
      for (var i = 0; i < messages.length; i++)
        if (!dropped[i]) messages[i],
    ];
    final droppedCount = dropped.where((d) => d).length;
    return LlmPromptFit(
      messages: kept,
      droppedMessages: droppedCount,
      estimatedTokens: total,
      usableTokens: usable,
      overBudget: total > usable,
    );
  }

  /// The index of the current user message — the last user turn in
  /// [messages] — or -1 when there is none.
  static int _lastUserIndex(List<Map<String, String>> messages) {
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messageRole(messages[i]) == 'user') return i;
    }
    return -1;
  }
}

/// The prompt after the trim: what the engine is asked, and what the trim
/// cost.
class LlmPromptFit {
  const LlmPromptFit({
    required this.messages,
    required this.droppedMessages,
    required this.estimatedTokens,
    required this.usableTokens,
    required this.overBudget,
  });

  /// The messages the engine gets.
  final List<Map<String, String>> messages;

  /// How many history messages the trim dropped.
  final int droppedMessages;

  /// The estimated tokens of [messages].
  final int estimatedTokens;

  /// The tokens the prompt was allowed to use.
  final int usableTokens;

  /// True when the protected messages alone exceed the budget. The prompt is
  /// still passed on: the caller logs it and the engine decides.
  final bool overBudget;
}
