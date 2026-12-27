/// Offline (on-device) GGUF model catalogue.
///
/// Every entry describes a llama.cpp-compatible GGUF file that Cortex can run
/// locally through `libllama.so` — no network and no API key required.
///
/// The RAM figures are the measured working-set for a 4096-token context
/// (weights + KV cache + runtime overhead), not just the file size, because a
/// model that "fits" the download budget can still be unloadable on a 4 GB
/// device once the KV cache is allocated.
library;

/// Which device tier a model is comfortable on.
enum DeviceTier { low, mid, high, any }

/// A single downloadable / importable on-device model.
class OfflineModel {
  /// Stable identifier used for on-disk paths and settings persistence.
  final String id;

  /// Human-facing name shown in the Model Library.
  final String displayName;

  /// Upstream family, e.g. `Qwen2.5-Coder`.
  final String family;

  /// Parameter count label, e.g. `7B`.
  final String parameters;

  /// Quantisation label, e.g. `Q4_K_M`.
  final String quantization;

  /// File name written to the models directory.
  final String fileName;

  /// Exact download size in bytes (verified against the upstream host).
  final int sizeBytes;

  /// Direct HTTPS source of the GGUF file.
  final String downloadUrl;

  /// Free-RAM floor in MB below which this model must not be loaded.
  final int minRamMb;

  /// Free-RAM level in MB at which this model runs comfortably.
  final int recommendedRamMb;

  /// Context window the app loads the model with.
  final int contextLength;

  /// Short marketing/description line for the library card.
  final String description;

  /// True for models tuned specifically for code generation.
  final bool isCoder;

  /// Device tier this model targets, used for capability hints.
  final DeviceTier tier;

  const OfflineModel({
    required this.id,
    required this.displayName,
    required this.family,
    required this.parameters,
    required this.quantization,
    required this.fileName,
    required this.sizeBytes,
    required this.downloadUrl,
    required this.minRamMb,
    required this.recommendedRamMb,
    required this.contextLength,
    required this.description,
    required this.isCoder,
    required this.tier,
  });

  /// Download size rendered as `4.4 GB` / `620 MB`.
  String get sizeLabel => formatBytes(sizeBytes);

  /// Minimum free RAM as `6.0 GB`.
  String get minRamLabel => '${(minRamMb / 1024).toStringAsFixed(1)} GB';

  /// Comfortable free RAM as `8.0 GB`.
  String get recommendedRamLabel =>
      '${(recommendedRamMb / 1024).toStringAsFixed(1)} GB';

  /// `7B · Q4_K_M · 4.4 GB` for compact card subtitles.
  String get subtitle =>
      '$parameters · $quantization · $sizeLabel';

  /// Renders a byte count with binary units.
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    const kb = 1024;
    const mb = kb * 1024;
    const gb = mb * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(0)} MB';
    return '${(bytes / kb).toStringAsFixed(0)} KB';
  }
}

/// The bundled catalogue of supported offline models.
///
/// Ordered smallest-first so a device with limited RAM can pick the first
/// entry it meets and still get a working local model.
class OfflineModelRegistry {
  const OfflineModelRegistry._();

  static const List<OfflineModel> all = <OfflineModel>[
    OfflineModel(
      id: 'tinyllama_1_1b_q4km',
      displayName: 'TinyLlama 1.1B Chat',
      family: 'TinyLlama',
      parameters: '1.1B',
      quantization: 'Q4_K_M',
      fileName: 'tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf',
      sizeBytes: 668788096,
      downloadUrl:
          'https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF/'
              'resolve/main/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf',
      minRamMb: 1536,
      recommendedRamMb: 2048,
      contextLength: 4096,
      description:
          'Smallest supported model. Loads on almost any Android phone and '
          'answers quickly, but weaker at complex multi-file code.',
      isCoder: false,
      tier: DeviceTier.low,
    ),
    OfflineModel(
      id: 'qwen2_5_coder_1_5b_q4km',
      displayName: 'Qwen2.5-Coder 1.5B',
      family: 'Qwen2.5-Coder',
      parameters: '1.5B',
      quantization: 'Q4_K_M',
      fileName: 'qwen2.5-coder-1.5b-instruct-q4_k_m.gguf',
      sizeBytes: 1117320736,
      downloadUrl:
          'https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct-GGUF/'
              'resolve/main/qwen2.5-coder-1.5b-instruct-q4_k_m.gguf',
      minRamMb: 2048,
      recommendedRamMb: 3072,
      contextLength: 8192,
      description:
          'Compact code specialist. Strong Dart/Flutter completions at a '
          'fraction of the 7B footprint — the best pick for 4 GB phones.',
      isCoder: true,
      tier: DeviceTier.low,
    ),
    OfflineModel(
      id: 'gemma_2_2b_it_q4km',
      displayName: 'Gemma 2 2B Instruct',
      family: 'Gemma 2',
      parameters: '2B',
      quantization: 'Q4_K_M',
      fileName: 'gemma-2-2b-it-Q4_K_M.gguf',
      sizeBytes: 1707385856,
      downloadUrl:
          'https://huggingface.co/bartowski/gemma-2-2b-it-GGUF/'
              'resolve/main/gemma-2-2b-it-Q4_K_M.gguf',
      minRamMb: 3072,
      recommendedRamMb: 4096,
      contextLength: 8192,
      description:
          "Google's general-purpose small model. Balanced reasoning and "
          'writing; a solid all-rounder when 7B is too heavy.',
      isCoder: false,
      tier: DeviceTier.mid,
    ),
    OfflineModel(
      id: 'qwen2_5_coder_3b_q4km',
      displayName: 'Qwen2.5-Coder 3B',
      family: 'Qwen2.5-Coder',
      parameters: '3B',
      quantization: 'Q4_K_M',
      fileName: 'qwen2.5-coder-3b-instruct-q4_k_m.gguf',
      sizeBytes: 2104933760,
      downloadUrl:
          'https://huggingface.co/Qwen/Qwen2.5-Coder-3B-Instruct-GGUF/'
              'resolve/main/qwen2.5-coder-3b-instruct-q4_k_m.gguf',
      minRamMb: 3072,
      recommendedRamMb: 4096,
      contextLength: 8192,
      description:
          'The sweet spot for most devices: noticeably better code quality '
          'than 1.5B while still comfortable on 4 GB of RAM.',
      isCoder: true,
      tier: DeviceTier.mid,
    ),
    OfflineModel(
      id: 'phi_3_mini_4k_q4',
      displayName: 'Phi-3 Mini 4K Instruct',
      family: 'Phi-3',
      parameters: '3.8B',
      quantization: 'Q4_0',
      fileName: 'Phi-3-mini-4k-instruct-q4.gguf',
      sizeBytes: 2393236192,
      downloadUrl:
          'https://huggingface.co/microsoft/Phi-3-mini-4k-instruct-gguf/'
              'resolve/main/Phi-3-mini-4k-instruct-q4.gguf',
      minRamMb: 4096,
      recommendedRamMb: 6144,
      contextLength: 4096,
      description:
          "Microsoft's reasoning-focused 3.8B model. Excellent at step-by-step "
          'explanations and planning; 4K context window only.',
      isCoder: false,
      tier: DeviceTier.mid,
    ),
    OfflineModel(
      id: 'qwen2_5_coder_7b_q4km',
      displayName: 'Qwen2.5-Coder 7B',
      family: 'Qwen2.5-Coder',
      parameters: '7B',
      quantization: 'Q4_K_M',
      fileName: 'qwen2.5-coder-7b-instruct-q4_k_m.gguf',
      sizeBytes: 4683070240,
      downloadUrl:
          'https://huggingface.co/Qwen/Qwen2.5-Coder-7B-Instruct-GGUF/'
              'resolve/main/qwen2.5-coder-7b-instruct-q4_k_m.gguf',
      minRamMb: 6144,
      recommendedRamMb: 8192,
      contextLength: 8192,
      description:
          'The flagship offline model. Near-cloud code quality for Dart, '
          'Flutter and general programming — needs a high-RAM device.',
      isCoder: true,
      tier: DeviceTier.high,
    ),
  ];

  /// The default model selected for a device with [freeRamMb] available.
  ///
  /// Returns the largest model whose [OfflineModel.minRamMb] fits, falling back
  /// to the smallest entry when even that does not fit (so the UI can still
  /// explain *why* nothing is loadable instead of showing an empty list).
  static OfflineModel defaultForDevice(int freeRamMb) {
    OfflineModel best = all.first;
    for (final model in all) {
      if (model.minRamMb <= freeRamMb) {
        if (model.minRamMb >= best.minRamMb) best = model;
      }
    }
    return best;
  }

  /// Every entry that can actually be loaded with [freeRamMb] of free RAM.
  static List<OfflineModel> runnableOn(int freeRamMb) =>
      all.where((m) => m.minRamMb <= freeRamMb).toList();

  /// Looks up a model by [id], or `null` when the id is unknown.
  static OfflineModel? byId(String id) {
    for (final model in all) {
      if (model.id == id) return model;
    }
    return null;
  }

  /// Looks up by catalogue file name — used to reconcile files found on disk
  /// that were not downloaded through the catalogue.
  static OfflineModel? byFileName(String fileName) {
    for (final model in all) {
      if (model.fileName == fileName) return model;
    }
    return null;
  }
}
