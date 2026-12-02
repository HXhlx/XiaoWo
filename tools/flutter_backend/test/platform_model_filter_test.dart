import 'package:test/test.dart';
import 'package:flutter_backend/src/provider_catalog.dart';

void main() {
  test('ModelScope keeps only platform-hosted models', () {
    expect(isPlatformHostedModel('modelscope', 'XingChen-AGI/Xing4.1-Preview'), isTrue);
    expect(isPlatformHostedModel('modelscope', 'Qwen/Qwen3.5-35B-A3B'), isTrue);
    expect(isPlatformHostedModel('modelscope', 'moonshotai/Kimi-K3.1-Pro'), isFalse);
    expect(isPlatformHostedModel('modelscope', 'stepfun-ai/Step-5-Preview'), isFalse);
    expect(isPlatformHostedModel('modelscope', 'inclusionAI/Ring-2.6-1T'), isFalse);
    expect(isPlatformHostedModel('modelscope', 'moonshotai/Kimi-K3.1-Pro:DashScope'), isFalse);
  });

  test('AtomGit allows platform-hosted experience models, not vendor-key ones', () {
    expect(isPlatformHostedModel('atomgit', 'qwen3.8-27b'), isTrue);
    expect(isPlatformHostedModel('atomgit', 'smart-speed'), isTrue);
    expect(isPlatformHostedModel('atomgit', 'Qwen/Qwen3.5-397B-A17B'), isTrue);
    expect(isPlatformHostedModel('atomgit', 'moonshotai/Kimi-K3.1-Pro'), isFalse);
    expect(isPlatformHostedModel('atomgit', 'MoonshotAI/Kimi-K3.1-Pro:DashScope'), isFalse);
  });

  test('other channels are not filtered', () {
    expect(isPlatformHostedModel('siliconflow', 'deepseek-ai/DeepSeek-OCR'), isTrue);
    expect(isPlatformHostedModel('xfyun', 'xop3qwen8bembedding'), isTrue);
  });

  test('catalog JSON drops a vendor-key model from the static lists', () {
    const descriptor = ProviderDescriptor(
      id: 'modelscope',
      label: 'ModelScope',
      capabilities: {ProviderCapability.llm},
      staticModels: {
        'llm': [
          'Qwen/Qwen3.5-35B-A3B',
          'moonshotai/Kimi-K3.1-Pro',
          'moonshotai/Kimi-K3.1-Pro:DashScope',
        ],
      },
    );
    final models = (descriptor.toJson()['staticModels'] as Map)['llm'] as List;
    expect(models, ['Qwen/Qwen3.5-35B-A3B']);
  });
}