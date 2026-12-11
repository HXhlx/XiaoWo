/// Provider card static catalog for the local backend.
///
/// Migrated from the XiaoWo app provider system. Describes "which channels
/// exist, what they can do, and their fallback model lists" — no user config,
/// no keys. The app's provider-settings page renders one card per entry; each
/// card lists every service (asr / tts / realtime / llm / vision / video) the
/// channel supports, newest-first.
///
/// The backend keeps this catalog authoritative so the app and the backend
/// agree on capabilities; the app fetches it from `/v1/provider/catalog`.
library;

/// Capability id. Wire JSON uses `.name`.
enum ProviderCapability { asr, tts, realtime, llm, vision, video, embed }

/// Static description of one channel.
class ProviderDescriptor {
  const ProviderDescriptor({
    required this.id,
    required this.label,
    required this.capabilities,
    this.defaultBase = '',
    this.defaultEndpoints = const {},
    this.staticModels = const {},
    this.freeModels = const {},
    this.validatesKey = false,
    this.defaultVoice = '',
    this.discoverable = true,
    this.requiresKey = true,
    this.requiresModel = false,
  });

  final String id;
  final String label;
  final Set<ProviderCapability> capabilities;

  /// Empty = no default; the card must fill it in.
  final String defaultBase;

  /// Capability name -> full default endpoint (channels whose base differs per
  /// service, e.g. Doubao ASR/TTS).
  final Map<String, String> defaultEndpoints;

  /// Capability name -> static model list, newest-first. Used as fallback when
  /// discovery fails or is unavailable.
  final Map<String, List<String>> staticModels;

  /// Capability name -> ids that the provider's own price list marks free.
  /// Discovery cannot report prices, so this stays curated.
  final Map<String, List<String>> freeModels;

  /// Probe `/models` with the key before activating the card.
  final bool validatesKey;

  /// Default TTS voice; empty = a custom card must fill it.
  final String defaultVoice;

  /// Whether `/models` discovery applies.
  final bool discoverable;

  /// Local / key-free channels do not require a stored key.
  final bool requiresKey;

  /// On-device model channels activate only after the app reports the model
  /// downloaded via `PUT /v1/provider/model` — nothing is fetched unless the
  /// user picks the card.
  final bool requiresModel;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'capabilities': capabilities.map((c) => c.name).toList(),
    'defaultBase': defaultBase,
    'defaultEndpoints': defaultEndpoints,
    'staticModels': {
      for (final entry in staticModels.entries)
        entry.key: [
          for (final model in entry.value)
            if (isPlatformHostedModel(id, model)) model,
        ],
    },
    'freeModels': {
      for (final entry in freeModels.entries)
        entry.key: [
          for (final model in entry.value)
            if (isPlatformHostedModel(id, model)) model,
        ],
    },
    'validatesKey': validatesKey,
    'defaultVoice': defaultVoice,
    'discoverable': discoverable,
    'requiresKey': requiresKey,
    'requiresModel': requiresModel,
  };
}

ProviderCapability? capabilityFromName(String name) {
  for (final c in ProviderCapability.values) {
    if (c.name == name) return c;
  }
  return null;
}

/// Built-in channels. Local channels come first so a fresh install defaults to
/// them, matching the single-channel adapt this replaces.
const List<ProviderDescriptor> kProviderCatalog = <ProviderDescriptor>[
  ProviderDescriptor(
    id: 'local-stt',
    label: '本地 STT (FunASR)',
    capabilities: {ProviderCapability.asr},
    defaultBase: 'http://127.0.0.1:8200',
    staticModels: {
      'asr': ['funasr-paraformer-zh'],
    },
    discoverable: false,
    requiresKey: false,
  ),
  // On-device whisper: runs through the app's OnDeviceWhisperProvider
  // (whisper.cpp). The model is NOT bundled — it activates only after the app
  // reports it downloaded (`requiresModel`), so nothing is fetched unless the
  // user picks the card.
  ProviderDescriptor(
    id: 'local-whisper',
    label: '本地 ASR (Whisper)',
    capabilities: {ProviderCapability.asr},
    staticModels: {
      'asr': ['tiny', 'base', 'small'],
    },
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  // On-device SenseVoice via sherpa-onnx. Same on-demand model rule.
  ProviderDescriptor(
    id: 'local-sensevoice',
    label: '本地 ASR (SenseVoice)',
    capabilities: {ProviderCapability.asr},
    staticModels: {
      'asr': ['int8'],
    },
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  // Phone system speech recognizer (Android SpeechRecognizer; on MIUI the
  // recognition service is the 小爱 voice engine). Key-free and no model
  // download, so it is activated by default on every platform: on a host
  // without a recognizer (non-Android, below API 33, no recognition service)
  // the call throws SttException and ProviderRouter falls to the next card —
  // expected behaviour, not a defect. The static entry is a placeholder: the
  // recognizer itself is the "model", so the card's dropdown has one row.
  ProviderDescriptor(
    id: 'local-asr-system',
    label: '系统语音识别',
    capabilities: {ProviderCapability.asr},
    staticModels: {
      'asr': ['system'],
    },
    discoverable: false,
    requiresKey: false,
  ),
  ProviderDescriptor(
    id: 'local-tts',
    label: '本地 TTS (speaches)',
    capabilities: {ProviderCapability.tts},
    defaultBase: 'http://127.0.0.1:8300',
    staticModels: {
      'tts': ['speaches-ai/piper-zh_CN-huayan-medium'],
    },
    defaultVoice: 'speaches-ai/piper-zh_CN-huayan-medium',
    discoverable: false,
    requiresKey: false,
  ),
  // On-device neural TTS via sherpa-onnx (vits-melo-tts-zh_en int8). Same
  // on-demand model rule as the other on-device cards; joins the tts chain
  // next to `local-tts` (system engine), which stays as the fallback.
  ProviderDescriptor(
    id: 'local-tts-sherpa',
    label: '本地 TTS (Melo)',
    capabilities: {ProviderCapability.tts},
    staticModels: {
      'tts': ['vits-melo-tts-zh_en-int8'],
    },
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  // On-device LLM via llama.cpp (llama_cpp_dart). The 2020-class-phone rule
  // that used to live here is history: current phones run 0.6B Q4 at usable
  // rates, and the card is `requiresModel` so it never activates (and never
  // downloads) unless the user picks it — old devices simply leave it
  // unactivated and the chain stays cloud-only, exactly the old behaviour.
  ProviderDescriptor(
    id: 'local-llm',
    label: '本地 LLM (llama.cpp)',
    capabilities: {ProviderCapability.llm, ProviderCapability.vision},
    staticModels: {
      'llm': ['qwen3-0.6b-q4_k_m'],
      // Ids declared multimodal in model_profile.dart. Weights are not the
      // text 0.6B file; a missing tower fails that call and the chain continues.
      'vision': [
        'edge-llama-qwen3.5-0.8b-q4_k_m',
        'cactus-qwen3.5-0.8b-int4',
        'edge-llama-qwen3.5-2b-q4_k_m',
        'cactus-qwen3.5-2b-int4',
      ],
    },
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  ProviderDescriptor(
    id: 'edge',
    label: 'Edge TTS',
    capabilities: {ProviderCapability.tts},
    staticModels: {
      'tts': ['edge-tts'],
    },
    defaultVoice: 'zh-CN-XiaoxiaoNeural',
    discoverable: false,
    requiresKey: false,
  ),
  // On-device embedding for memory vector search. RequiresModel: the
  // weights download only when the user picks the card. Static list is the
  // selectable engine lineup — default is the quality/size sweet spot.
  ProviderDescriptor(
    id: 'local-embed',
    label: '本地嵌入 (bge)',
    capabilities: {ProviderCapability.embed},
    staticModels: {
      // [0] default: bge-base-zh-v1.5 int8, 102MB, dim 768, ~10ms/句 on
      // SD865. C-MTEB 2023 but still the zh quality/size sweet spot.
      'embed': ['bge-base-zh-v1.5', 'bge-small-zh-v1.5', 'qwen3-embedding-0.6b'],
    },
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  // On-device speaker diarization (sherpa-onnx: pyannote segmentation +
  // 3D-Speaker CAM++ embedding). The card only gates the model download:
  // `/v4/listen` labels a conversation at finalize when the card is active,
  // so it serves no routable capability (same shape as `custom`).
  ProviderDescriptor(
    id: 'local-diar',
    label: '本地说话人分离',
    capabilities: <ProviderCapability>{},
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  // On-device speech denoising (sherpa-onnx GTCRN). Model download only;
  // the switch lives on the card and `/v4/listen` applies it when on.
  ProviderDescriptor(
    id: 'local-denoise',
    label: '本地降噪 (GTCRN)',
    capabilities: <ProviderCapability>{},
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  // On-device keyword spotting (sherpa-onnx zipformer transducer). Model
  // download only; nothing consumes the spotter yet — it is an exposed
  // capability with a switch, not wired into the recording service.
  ProviderDescriptor(
    id: 'local-kws',
    label: '本地唤醒词 (KWS)',
    capabilities: <ProviderCapability>{},
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  // On-device punctuation restoration (sherpa-onnx ct-transformer). Model
  // download only; `local-sensevoice` post-processes its transcript with it
  // when the model is present.
  ProviderDescriptor(
    id: 'local-punct',
    label: '本地标点 (CT-Transformer)',
    capabilities: <ProviderCapability>{},
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
  ProviderDescriptor(
    id: 'minimax',
    label: 'MiniMax',
    capabilities: {ProviderCapability.asr, ProviderCapability.tts, ProviderCapability.llm, ProviderCapability.vision},
    defaultBase: 'https://api.minimax.chat/v1',
    staticModels: {
      'asr': ['asr-1.0'],
      'tts': ['speech-2.8-hd'],
      'llm': ['MiniMax-M3.1-Flash'],
      'vision': <String>[], // dynamic discovery only
    },
    defaultVoice: 'male-qn-qingse',
  ),
  ProviderDescriptor(
    id: 'qwen',
    label: '千问 Token Plan',
    capabilities: {
      ProviderCapability.asr,
      ProviderCapability.tts,
      ProviderCapability.realtime,
      ProviderCapability.video,
    },
    defaultBase: 'https://token-plan.maas.qianwenaiapi.com',
    defaultEndpoints: {
      'asr': 'https://token-plan.maas.qianwenaiapi.com/api/v1/services/aigc/multimodal-generation/generation',
      'realtime': 'wss://token-plan.maas.qianwenaiapi.com/api-ws/v1/realtime?model=qwen-audio-3.0-realtime-plus',
    },
    staticModels: {
      'asr': ['qwen-audio-3.0-asr-flash'],
      'tts': ['qwen-audio-3.0-realtime-plus'],
      'realtime': ['qwen-audio-3.0-realtime-plus'],
      'video': ['qwen3.8-omni-flash', 'qwen4-max'],
    },
    defaultVoice: 'longanqian',
  ),
  // 云知声 MaaS (maas-api.unisound.com, OpenAI-compatible). U Plan has a free
  // tier plus a free-token campaign. Key from maas.unisound.com console.
  ProviderDescriptor(
    id: 'unisound',
    label: '云知声',
    capabilities: {ProviderCapability.asr, ProviderCapability.tts, ProviderCapability.llm, ProviderCapability.vision},
    defaultBase: 'https://maas-api.unisound.com/v1',
    staticModels: {
      'asr': ['u2-asr'],
      'tts': ['u2-tts'],
      'llm': ['u2-flash', 'u2'],
      'vision': ['u1-ocr'],
    },
    defaultVoice: 'cn_male_chenyu',
  ),
  ProviderDescriptor(
    id: 'mimo',
    label: 'MiMo',
    capabilities: {ProviderCapability.tts, ProviderCapability.llm, ProviderCapability.vision},
    staticModels: {
      'tts': ['mimo-v2.5-tts'],
      'llm': <String>[],
      'vision': <String>[], // dynamic discovery only
    },
    defaultVoice: '白桦',
  ),
  ProviderDescriptor(
    id: 'doubao',
    label: '豆包 Agent Plan',
    capabilities: {ProviderCapability.asr, ProviderCapability.tts},
    defaultEndpoints: {
      'tts': 'https://openspeech.bytedance.com/api/v3/plan/tts/unidirectional',
      'asr': 'wss://openspeech.bytedance.com/api/v3/plan/sauc/bigmodel_nostream',
    },
    staticModels: {
      'tts': ['seed-tts-2.0'],
      'asr': <String>[],
    },
    defaultVoice: 'zh_female_vv_uranus_bigtts',
    discoverable: false,
  ),
  // 硅基流动: 0元 free models (chat, ASR, embedding, rerank, image) —
  // cloud.siliconflow.cn key. Free list scraped 2026-12 from
  // siliconflow.cn/pricing (免费) and docs.siliconflow.com free-LLM list.
  ProviderDescriptor(
    id: 'siliconflow',
    label: '硅基流动',
    capabilities: {
      ProviderCapability.asr,
      ProviderCapability.tts,
      ProviderCapability.llm,
      ProviderCapability.embed,
      ProviderCapability.vision,
    },
    defaultBase: 'https://api.siliconflow.cn/v1',
    defaultVoice: 'FunAudioLLM/CosyVoice2-0.5B:alex',
    staticModels: {
      // Free ASR tier (pricing page 免费); Qwen3-ASR is metered.
      'asr': [
        'XingChenAGI/XingChenASR-V3.2-Ultra',
        'XingChenAGI/XingChenASR-V3.2',
        'FunAudioLLM/SenseVoiceSmall',
        'XingChenAGI/XingChenASR-Diarize-V3.0',
        'XingChenAGI/XingChenGSR-V1.0',
        'Qwen/Qwen3-ASR-1.7B',
      ],
      // No free TTS tier: CosyVoice2 and MOSS-TTSD bill ¥0.05/千字符.
      'tts': ['FunAudioLLM/CosyVoice2-0.5B', 'fnlp/MOSS-TTSD-v0.5'],
      // 0元 tier: current pricing page (expanded) first, then the docs' free list.
      'llm': [
        'deepseek-ai/DeepSeek-R1-0528-Qwen3-8B',
        'Qwen/Qwen2.5-7B-Instruct',
        'Qwen/Qwen3.5-4B',
        'THUDM/GLM-Z1-9B-0414',
        'THUDM/GLM-4-9B-0414',
        'tencent/Hunyuan-MT-7B',
        'XingChenAGI/Xing4.1-Preview',
        'XingChenAGI/Xing4.0-29B',
        'Qwen/Qwen3-8B',
        'Qwen/Qwen3-14B',
        'Qwen/Qwen3-32B',
        'Qwen/Qwen3.5-9B',
        'Qwen/Qwen3.5-27B',
        'Qwen/Qwen3.5-35B-A3B',
      ],
      // Free embeddings (BAAI non-Pro tier).
      'embed': ['BAAI/bge-m3', 'BAAI/bge-large-zh-v1.5', 'BAAI/bge-large-en-v1.5'],
      'vision': [
        'deepseek-ai/DeepSeek-OCR',
        'PaddlePaddle/PaddleOCR-VL-1.5',
        'Qwen/Qwen3-VL-32B-Instruct',
        'Qwen/Qwen3-Omni-30B-A3B-Instruct',
        'Qwen/Qwen3-VL-8B-Instruct',
      ],
    },
    freeModels: {
      'asr': [
        'XingChenAGI/XingChenASR-V3.2-Ultra',
        'XingChenAGI/XingChenASR-V3.2',
        'FunAudioLLM/SenseVoiceSmall',
        'XingChenAGI/XingChenASR-Diarize-V3.0',
        'XingChenAGI/XingChenGSR-V1.0',
      ],
      'llm': [
        'deepseek-ai/DeepSeek-R1-0528-Qwen3-8B',
        'Qwen/Qwen2.5-7B-Instruct',
        'Qwen/Qwen3.5-4B',
        'THUDM/GLM-Z1-9B-0414',
        'THUDM/GLM-4-9B-0414',
        'tencent/Hunyuan-MT-7B',
        'XingChenAGI/Xing4.1-Preview',
        'XingChenAGI/Xing4.0-29B',
      ],
      'embed': ['BAAI/bge-m3', 'BAAI/bge-large-zh-v1.5', 'BAAI/bge-large-en-v1.5'],
      'vision': ['deepseek-ai/DeepSeek-OCR', 'PaddlePaddle/PaddleOCR-VL-1.5'],
    },
    validatesKey: true,
  ),
  // 魔搭社区 ModelScope API-Inference (OpenAI-compatible, free tier with a
  // ModelScope account token from modelscope.cn → 访问令牌). Static list is
  // the inference-enabled catalog snapshot (modelscope.cn/models
  // ?filter=inference_type), 2026-12; live discovery merges the rest.
  // Hosted criterion: the model page's inference sample uses a plain
  // ModelScope model id and shows the 魔搭社区 badge with 魔粒 cost. Ids with a
  // vendor suffix (`:DashScope` etc.) and models with no API-Inference section
  // (Kimi, StepFun, ...) are excluded. XingChen is ModelScope-hosted.
  ProviderDescriptor(
    id: 'modelscope',
    label: '魔搭社区',
    capabilities: {ProviderCapability.llm, ProviderCapability.vision},
    defaultBase: 'https://api-inference.modelscope.cn/v1',
    staticModels: {
      'llm': [
        'Qwen/Qwen3.5-397B-A17B',
        'Qwen/Qwen3.5-122B-A10B',
        'Qwen/Qwen3.5-35B-A3B',
        'Qwen/Qwen3.5-27B',
        'Qwen/Qwen3.8-27B',
        'Qwen/Qwen3.8-Flash-Next',
        'deepseek-ai/DeepSeek-V4.1-Flash-1017',
        'deepseek-ai/DeepSeek-V4.1-Flash',
        'deepseek-ai/DeepSeek-V4-Flash-0731',
        'deepseek-ai/DeepSeek-V4-Pro',
        'deepseek-ai/DeepSeek-V4-Pro-0813',
        'ZhipuAI/GLM-5.2',
        'ZhipuAI/GLM-4.7-Flash',
        'XingChen-AGI/Xing4.1-Preview',
        'MiniMax/MiniMax-M3',
        'MiniMax/MiniMax-M1-80k',
        'meituan-longcat/LongCat-Flash-Lite',
        'mistralai/Mistral-Large-Instruct-2407',
        'PaddlePaddle/ERNIE-4.5-0.3B-PT',
        'PaddlePaddle/ERNIE-4.5-21B-A3B-PT',
        'PaddlePaddle/ERNIE-4.5-300B-A47B-PT',
        'Shanghai_AI_Laboratory/Intern-S1',
        'Shanghai_AI_Laboratory/Intern-S1-mini',
        'Shanghai_AI_Laboratory/Intern-S2-Preview',
        'nex-agi/Nex-N2.5-mini',
        'nex-agi/Nex-N2.5-Pro',
        'MedAIBase/AntAngelMed',
        'opencompass/CompassJudger-1-32B-Instruct',
      ],
      'vision': [
        'Qwen/Qwen3.5-397B-A17B',
        'Qwen/Qwen3.5-122B-A10B',
        'Qwen/Qwen3.5-35B-A3B',
        'OpenGVLab/InternVL3_5-241B-A28B',
        'MiniMax/MiniMax-M3',
        'PaddlePaddle/ERNIE-4.5-VL-28B-A3B-PT',
        'Shanghai_AI_Laboratory/Intern-S2-Preview',
      ],
    },
    // ModelScope API-Inference is free within the daily quota (2000 calls);
    // mark the hosted list as free. Discovery still merges live ids.
    freeModels: {
      'llm': [
        'Qwen/Qwen3.5-397B-A17B',
        'Qwen/Qwen3.5-122B-A10B',
        'Qwen/Qwen3.5-35B-A3B',
        'Qwen/Qwen3.5-27B',
        'Qwen/Qwen3.8-27B',
        'Qwen/Qwen3.8-Flash-Next',
        'deepseek-ai/DeepSeek-V4.1-Flash-1017',
        'deepseek-ai/DeepSeek-V4.1-Flash',
        'deepseek-ai/DeepSeek-V4-Flash-0731',
        'deepseek-ai/DeepSeek-V4-Pro',
        'deepseek-ai/DeepSeek-V4-Pro-0813',
        'ZhipuAI/GLM-5.2',
        'ZhipuAI/GLM-4.7-Flash',
        'XingChen-AGI/Xing4.1-Preview',
        'MiniMax/MiniMax-M3',
        'MiniMax/MiniMax-M1-80k',
        'meituan-longcat/LongCat-Flash-Lite',
        'mistralai/Mistral-Large-Instruct-2407',
        'PaddlePaddle/ERNIE-4.5-0.3B-PT',
        'PaddlePaddle/ERNIE-4.5-21B-A3B-PT',
        'PaddlePaddle/ERNIE-4.5-300B-A47B-PT',
        'Shanghai_AI_Laboratory/Intern-S1',
        'Shanghai_AI_Laboratory/Intern-S1-mini',
        'Shanghai_AI_Laboratory/Intern-S2-Preview',
        'nex-agi/Nex-N2.5-mini',
        'nex-agi/Nex-N2.5-Pro',
        'MedAIBase/AntAngelMed',
        'opencompass/CompassJudger-1-32B-Instruct',
      ],
      'vision': [
        'Qwen/Qwen3.5-397B-A17B',
        'Qwen/Qwen3.5-122B-A10B',
        'Qwen/Qwen3.5-35B-A3B',
        'OpenGVLab/InternVL3_5-241B-A28B',
        'MiniMax/MiniMax-M3',
        'PaddlePaddle/ERNIE-4.5-VL-28B-A3B-PT',
        'Shanghai_AI_Laboratory/Intern-S2-Preview',
      ],
    },
    validatesKey: true,
  ),
  // 讯飞星辰 MaaS (OpenAI-compatible v2 endpoint). Single-key surface: the
  // models below are the ones this key's `/models` grants (plus the free
  // embedding endpoint). spark-x2.6 stays listed because the account enabled
  // it, even though the current key returns 403 until it is bound.
  ProviderDescriptor(
    id: 'xfyun',
    label: '讯飞 MaaS',
    capabilities: {ProviderCapability.llm, ProviderCapability.embed},
    defaultBase: 'https://maas-api.cn-huabei-1.xf-yun.com/v2',
    staticModels: {
      'llm': [
        'spark-x2.6-4b',
        'spark-x2.6-1.7b',
        'spark-x2.5-4b',
        'spark-x2.5-1.7b',
        'spark-x2.6',
        'xopdeepseekv4flash0731',
        'xopqwen36v35b',
        'xophunyuan7bmt',
        'xop35qwen2b',
      ],
      'embed': ['xop3qwen8bembedding'],
    },
    freeModels: {
      'llm': ['spark-x2.6-4b', 'spark-x2.6-1.7b', 'spark-x2.5-4b', 'spark-x2.5-1.7b'],
      'embed': ['xop3qwen8bembedding'],
    },
    validatesKey: true,
  ),
  // AtomGit / GitCode serverless API. `/models` lists three ids, but only
  // deepseek-ai/DeepSeek-V4-Flash answers chat/completions with this key;
  // Qwen2.5-VL-72B is not served on the chat URL and GLM-5.1 returns
  // model-not-found, so they are not offered.
  ProviderDescriptor(
    id: 'atomgit',
    label: 'AtomGit',
    capabilities: {ProviderCapability.llm},
    defaultBase: 'https://api-ai.gitcode.com/v1',
    staticModels: {
      'llm': ['deepseek-ai/DeepSeek-V4-Flash'],
    },
    freeModels: {
      'llm': ['deepseek-ai/DeepSeek-V4-Flash'],
    },
    validatesKey: true,
  ),
  ProviderDescriptor(
    id: 'custom',
    label: '自定义 OpenAI 兼容',
    capabilities: <ProviderCapability>{}, // chosen on the card
  ),
];

/// Models whose inference demo still bills the vendor's own API key instead
/// of a platform token. Suffixed ids (`owner/model:DashScope`) are rejected by
/// the suffix rule; this set covers plain ids that do the same.
const Set<String> _platformVendorKeyModels = {
  'moonshotai/Kimi-K3.1-Pro',
  'MoonshotAI/Kimi-K3.1-Pro',
  'stepfun-ai/Step-5-Preview',
  'StepFun/Step-5-Preview',
  'inclusionAI/Ring-2.6-1T',
};

/// Whether [modelId] can be called with this channel's own key. The provider
/// page and discovery both filter through this rule.
bool isPlatformHostedModel(String channelId, String modelId) {
  switch (channelId) {
    case 'modelscope':
    case 'atomgit':
      return !modelId.contains(':') && !_platformVendorKeyModels.contains(modelId);
    default:
      return true;
  }
}

ProviderDescriptor? descriptorOf(String id) {
  for (final d in kProviderCatalog) {
    if (d.id == id) return d;
  }
  return null;
}

/// Local channels are key-free and always usable.
bool isLocalChannel(String id) => id.startsWith('local-');

const List<String> _llmExcluded = [
  'embedding',
  'rerank',
  'asr',
  'stt',
  'tts',
  'realtime',
  'live',
  'image',
  'video',
  'vision',
  'moderation',
];

bool _containsAny(String lower, List<String> words) {
  for (final w in words) {
    if (lower.contains(w)) return true;
  }
  return false;
}

/// Filter model ids by capability. Deduped, input order preserved.
List<String> filterModels(ProviderCapability cap, Iterable<String> ids) {
  final out = <String>[];
  for (final id in ids) {
    final lower = id.toLowerCase();
    final ok = switch (cap) {
      ProviderCapability.asr => _containsAny(lower, const ['asr', 'stt', 'transcribe', 'speech-to-text']),
      ProviderCapability.tts => _containsAny(lower, const ['tts', 'speech-synthesis', 'audio-tts']),
      ProviderCapability.realtime => _containsAny(lower, const ['realtime', 'live', 'omni']),
      ProviderCapability.llm => !_containsAny(lower, _llmExcluded),
      ProviderCapability.vision || ProviderCapability.video => true,
      ProviderCapability.embed => _containsAny(lower, const ['embed', 'bge', 'gte', 'e5']),
    };
    if (ok && !out.contains(id)) out.add(id);
  }
  return out;
}

final RegExp _previewRe = RegExp('preview|beta|alpha|experimental');
final RegExp _digitsRe = RegExp(r'\d+');

List<int> _versionParts(String id) => _digitsRe.allMatches(id).map((m) => int.parse(m.group(0)!)).toList();

int _compareVersion(List<int> a, List<int> b) {
  final n = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

/// Newest-first ordering: stable releases first, then version descending, then
/// static-list order, then name ascending. The card's default selection is
/// `sorted.first`, i.e. the newest stable model.
List<String> sortModels(Iterable<String> ids, {List<String> staticOrder = const <String>[]}) {
  final unique = ids.toSet().toList();
  final stable = unique.where((m) => !_previewRe.hasMatch(m.toLowerCase())).toList();
  final pool = stable.isNotEmpty ? stable : unique;
  final staticIndex = <String, int>{for (var i = 0; i < staticOrder.length; i++) staticOrder[i]: i};
  pool.sort((a, b) {
    final byVersion = _compareVersion(_versionParts(b), _versionParts(a));
    if (byVersion != 0) return byVersion;
    final ai = staticIndex[a] ?? staticOrder.length;
    final bi = staticIndex[b] ?? staticOrder.length;
    if (ai != bi) return ai.compareTo(bi);
    return a.compareTo(b);
  });
  return pool;
}

/// Model-discovery candidate URLs, in attempt order. Empty when the channel is
/// not discoverable or has no base.
List<String> modelUrlCandidates(String base, ProviderDescriptor d) {
  if (!d.discoverable || base.trim().isEmpty) return const [];
  final b = base.trim().replaceAll(RegExp(r'/+$'), '');
  final out = <String>[];
  void add(String u) {
    if (!out.contains(u)) out.add(u);
  }

  final hasV1 = b.contains('/v1');
  if (hasV1) add('$b/models');
  if (!hasV1) {
    add('$b/v1/models');
    add('$b/models');
  }
  return out;
}
