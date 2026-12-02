/// Whether a catalog model can take an image. Cloud cards and `local-llm`
/// read this same list. An id absent here is text-only, including OCR models.
class ModelProfile {
  const ModelProfile(this.id, {this.multimodal = false});

  final String id;
  final bool multimodal;
}

const List<ModelProfile> kModelProfiles = [
  // Cloud VLMs. OCR ids are omitted on purpose.
  ModelProfile('Qwen/Qwen3-VL-32B-Instruct', multimodal: true),
  ModelProfile('Qwen/Qwen3-VL-8B-Instruct', multimodal: true),
  ModelProfile('Qwen/Qwen3-Omni-30B-A3B-Instruct', multimodal: true),
  ModelProfile('Qwen/Qwen3.5-397B-A17B', multimodal: true),
  ModelProfile('Qwen/Qwen3.5-122B-A10B', multimodal: true),
  ModelProfile('Qwen/Qwen3.5-35B-A3B', multimodal: true),
  ModelProfile('OpenGVLab/InternVL3_5-241B-A28B', multimodal: true),
  ModelProfile('MiniMax/MiniMax-M3', multimodal: true),
  ModelProfile('PaddlePaddle/ERNIE-4.5-VL-28B-A3B-PT', multimodal: true),
  ModelProfile('Shanghai_AI_Laboratory/Intern-S2-Preview', multimodal: true),
  // Local Qwen3.5. The running engine still needs the weight plus a vision
  // tower (mmproj for llama.cpp). The flag only says the id may see images.
  ModelProfile('edge-llama-qwen3.5-0.8b-q4_k_m', multimodal: true),
  ModelProfile('cactus-qwen3.5-0.8b-int4', multimodal: true),
  ModelProfile('edge-llama-qwen3.5-2b-q4_k_m', multimodal: true),
  ModelProfile('cactus-qwen3.5-2b-int4', multimodal: true),
];

bool isMultimodalModel(String id) {
  for (final profile in kModelProfiles) {
    if (profile.id == id) return profile.multimodal;
  }
  return false;
}
