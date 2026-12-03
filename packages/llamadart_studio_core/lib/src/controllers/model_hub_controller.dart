import 'dart:async';
import 'dart:math' as math;

import 'package:llamadart/llamadart.dart';
import 'package:meta/meta.dart';

import '../adapters/curated_studio_model_catalog.dart';
import '../domain/curated_model_catalog.dart';
import '../domain/studio_android_npu.dart';
import '../domain/studio_model_descriptor.dart';
import '../domain/studio_runtime_snapshot.dart';
import '../domain/studio_settings.dart';
import '../ports/inference_port.dart';
import '../ports/model_storage_port.dart';
import '../ports/studio_context_ports.dart';
import '../reactive/state_store.dart';
import '../services/discovery/hugging_face_discovery_service.dart';
import '../services/discovery/memory_fit_estimator.dart';
import '../services/studio_error_formatter.dart';

/// Capability metadata used to narrow Model Hub results.
enum ModelHubCapability {
  /// Image input.
  vision('Vision'),

  /// Audio input, speech recognition, or speech synthesis.
  audio('Audio'),

  /// Structured tool calls.
  tools('Tools'),

  /// Reasoning output.
  thinking('Thinking'),

  /// Embedding encoders.
  embeddings('Embeddings'),

  /// Cross-encoder rerankers.
  reranking('Reranking');

  const ModelHubCapability(this.label);

  /// Label shown in the Model Hub.
  final String label;

  bool _matches(StudioModelDescriptor model, {required bool isWeb}) =>
      switch (this) {
        vision => model.supportsVision,
        audio =>
          model.effectiveSupportsAudio(isWeb: isWeb) ||
              model.supportsSpeechToText ||
              model.supportsTextToSpeech,
        tools => model.supportsToolCalling,
        thinking => model.supportsThinking,
        embeddings => model.specialty == StudioModelSpecialty.embedding,
        reranking => model.specialty == StudioModelSpecialty.reranker,
      };
}

/// Ordering options for curated and discovered Model Hub models.
enum ModelHubSort {
  /// Host recommendations, then catalog recommendations, then other models.
  recommended('Recommended first'),

  /// Installed models before models that need to be downloaded.
  installed('Installed first'),

  /// Known sizes from smallest to largest.
  smallest('Smallest first'),

  /// Known sizes from largest to smallest.
  largest('Largest first'),

  /// Alphabetical order by model name.
  name('Name A–Z');

  const ModelHubSort(this.label);

  /// Label shown in the Model Hub.
  final String label;
}

/// Session-scoped selections for the Model Hub catalog and local inventory.
@immutable
class ModelHubFilters {
  const ModelHubFilters._({
    this.capabilities = const {},
    this.format,
    this.computeDevice = ComputeDevice.auto,
    this.installedOnly = false,
    this.sort = ModelHubSort.recommended,
  });

  /// Capabilities a model must have.
  final Set<ModelHubCapability> capabilities;

  /// Selected file format, or null for all formats.
  final ModelFormat? format;

  /// Selected compute target, or auto for all targets.
  final ComputeDevice computeDevice;

  /// Whether to require an installed model in Browse.
  final bool installedOnly;

  /// Selected result ordering.
  final ModelHubSort sort;
}

/// Immutable state for the Model Hub & Cache Manager workspace.
@immutable
class ModelHubState {
  /// Creates a [ModelHubState].
  const ModelHubState({
    this.selectedCategory,
    this.searchQuery = '',
    this.browseFilters = const ModelHubFilters._(),
    this.hfResults = const <HuggingFaceRepoHit>[],
    this.expandedRepoId,
    this.expandedRepoFiles = const <StudioModelDescriptor>[],
    this.isSearchingHf = false,
    this.hfErrorMessage,
    this.downloadsByModelId = const <String, StudioModelDownloadProgress>{},
    this.cachedModelIds = const <String>{},
    this.localModels = const <StudioModelDescriptor>[],
    this.localDiscoveredBytes = 0,
    this.cacheEntries = const <ModelCacheEntry>[],
    this.bearerToken = '',
    this.activatingDescriptor,
    this.activationErrorMessage,
  });

  /// Active category filter (`null` = all categories).
  final StudioModelCategory? selectedCategory;

  /// Search filter or Hugging Face repository query.
  final String searchQuery;

  /// Browse and installed inventory selections for this app session.
  final ModelHubFilters browseFilters;

  /// Live Hugging Face search results.
  final List<HuggingFaceRepoHit> hfResults;

  /// Currently expanded Hugging Face repo ID (`owner/repo`).
  final String? expandedRepoId;

  /// Compatible `.gguf`/`.litertlm` files inside [expandedRepoId].
  final List<StudioModelDescriptor> expandedRepoFiles;

  /// Whether a Hugging Face API request is running.
  final bool isSearchingHf;

  /// Optional Hugging Face search error message.
  final String? hfErrorMessage;

  /// Active or completed download snapshots keyed by `modelId`.
  final Map<String, StudioModelDownloadProgress> downloadsByModelId;

  /// Set of curated/custom `modelId`s verified on local disk.
  final Set<String> cachedModelIds;

  /// Standalone local `.gguf`/`.litertlm` models discovered across local cache
  /// and user-configured folders.
  final List<StudioModelDescriptor> localModels;

  /// Total unique bytes discovered across local model directories.
  final int localDiscoveredBytes;

  /// Raw cache entries for the Storage & Prune drawer.
  final List<ModelCacheEntry> cacheEntries;

  /// Optional Hugging Face access token for gated repositories.
  final String bearerToken;

  /// Model being prepared or loaded, including file and settings preparation.
  final StudioModelDescriptor? activatingDescriptor;

  /// Last Chat model load error, retained until another load attempt.
  final String? activationErrorMessage;

  /// Total disk usage across managed [cacheEntries] and discovered local files.
  int get totalCacheBytes {
    final managed = cacheEntries.fold<int>(
      0,
      (int sum, ModelCacheEntry entry) => sum + (entry.bytes ?? 0),
    );
    return math.max(managed, localDiscoveredBytes);
  }

  /// Returns an updated copy of [ModelHubState].
  ModelHubState copyWith({
    StudioModelCategory? selectedCategory,
    bool clearSelectedCategory = false,
    String? searchQuery,
    ModelHubFilters? browseFilters,
    List<HuggingFaceRepoHit>? hfResults,
    String? expandedRepoId,
    bool clearExpandedRepoId = false,
    List<StudioModelDescriptor>? expandedRepoFiles,
    bool? isSearchingHf,
    String? hfErrorMessage,
    bool clearHfErrorMessage = false,
    Map<String, StudioModelDownloadProgress>? downloadsByModelId,
    Set<String>? cachedModelIds,
    List<StudioModelDescriptor>? localModels,
    int? localDiscoveredBytes,
    List<ModelCacheEntry>? cacheEntries,
    String? bearerToken,
    StudioModelDescriptor? activatingDescriptor,
    bool clearActivatingDescriptor = false,
    String? activationErrorMessage,
    bool clearActivationErrorMessage = false,
  }) {
    return ModelHubState(
      selectedCategory: clearSelectedCategory
          ? null
          : (selectedCategory ?? this.selectedCategory),
      searchQuery: searchQuery ?? this.searchQuery,
      browseFilters: browseFilters ?? this.browseFilters,
      hfResults: hfResults ?? this.hfResults,
      expandedRepoId: clearExpandedRepoId
          ? null
          : (expandedRepoId ?? this.expandedRepoId),
      expandedRepoFiles: expandedRepoFiles ?? this.expandedRepoFiles,
      isSearchingHf: isSearchingHf ?? this.isSearchingHf,
      hfErrorMessage: clearHfErrorMessage
          ? null
          : (hfErrorMessage ?? this.hfErrorMessage),
      downloadsByModelId: downloadsByModelId ?? this.downloadsByModelId,
      cachedModelIds: cachedModelIds ?? this.cachedModelIds,
      localModels: localModels ?? this.localModels,
      localDiscoveredBytes: localDiscoveredBytes ?? this.localDiscoveredBytes,
      cacheEntries: cacheEntries ?? this.cacheEntries,
      bearerToken: bearerToken ?? this.bearerToken,
      activationErrorMessage: clearActivationErrorMessage
          ? null
          : (activationErrorMessage ?? this.activationErrorMessage),
      activatingDescriptor: clearActivatingDescriptor
          ? null
          : (activatingDescriptor ?? this.activatingDescriptor),
    );
  }
}

/// Coordinates curated model discovery, local cache scanning, Hugging Face Hub
/// browsing, package-cache downloads/pruning, VRAM fit estimation, and
/// crash-guarded chat model loading.
class ModelHubController {
  /// Creates a [ModelHubController].
  ModelHubController({
    required StudioStorageAndInferenceDeps deps,
    required this.isWeb,
    required this.isMobile,
    this.autoLoadStarterOnFirstLaunch = false,
    this.androidNpu = const StudioAndroidNpu.unavailable(),
    HuggingFaceDiscoveryService? hfService,
    StudioModelCatalog modelCatalog = const CuratedStudioModelCatalog(),
    Timer Function(Duration, void Function())? scheduleRetry,
    void Function()? onExplicitChatModelLoaded,
  }) : _storage = deps.storagePort,
       _inference = deps.inferencePort,
       _shell = deps.shellController,
       _hf = hfService ?? HuggingFaceDiscoveryService(),
       _catalog = modelCatalog,
       _onExplicitChatModelLoaded = onExplicitChatModelLoaded,
       _scheduleRetry = scheduleRetry ?? Timer.new {
    _progressSub = _storage.progressStream.listen(_onDownloadProgress);
  }

  final StudioModelStoragePort _storage;
  final StudioInferencePort _inference;
  final StudioModelHubSettingsPort _shell;
  final HuggingFaceDiscoveryService _hf;
  final StudioModelCatalog _catalog;
  final void Function()? _onExplicitChatModelLoaded;
  final Timer Function(Duration, void Function()) _scheduleRetry;

  static const _retryDelay = Duration(seconds: 5);
  static const _maxRetriesWithoutGrowth = 3;

  final Map<String, _InterruptedDownload> _downloadAttempts =
      <String, _InterruptedDownload>{};
  bool _appResumed = false;

  /// Whether running in a browser/WebGPU host.
  final bool isWeb;

  /// Whether running on iOS or Android.
  final bool isMobile;

  /// Eligibility of the host's installed Android dispatch kit.
  final StudioAndroidNpu androidNpu;

  /// Whether the model is recommended in the catalog or for this host's NPU.
  bool isRecommendedForHost(StudioModelDescriptor descriptor) =>
      descriptor.isRecommended || hostRecommendationBadge(descriptor) != null;

  /// Labels a model recommended specifically for this host's verified NPU.
  String? hostRecommendationBadge(StudioModelDescriptor descriptor) {
    if (isWeb) return null;
    if (StudioAndroidNpu.isTensorModel(descriptor) &&
        androidNpu.vendor == LiteRtLmNpuVendor.googleTensor) {
      return 'Recommended · Tensor G6 NPU';
    }
    if (descriptor.id == CuratedModelCatalog.hexagonQwen3.id &&
        androidNpu.hexagon.isAvailable) {
      return 'Recommended · Hexagon NPU';
    }
    return null;
  }

  /// Explains why a model card cannot be activated on this host.
  String? modelUnavailableReason(StudioModelDescriptor descriptor) {
    if (StudioAndroidNpu.isUnpinnedTensorModel(descriptor)) {
      return 'Use the pinned Tensor G6 bundle in the curated catalog.';
    }
    if (!StudioAndroidNpu.isMediaTekModel(descriptor) &&
        StudioAndroidNpu.isMediaTekFilename(descriptor.filename)) {
      return 'Import the MediaTek MT6989 model from a verified local file.';
    }
    if (isWeb && StudioAndroidNpu.isNpuModel(descriptor)) {
      return 'NPU requires an Android arm64 device.';
    }
    return StudioAndroidNpu.isNpuModel(descriptor)
        ? androidNpu.reasonForModel(descriptor)
        : null;
  }

  /// Whether first launch (when `activeModelId == null`) should automatically
  /// load the best cached chat model when `autoLoadLastModel` is enabled.
  final bool autoLoadStarterOnFirstLaunch;

  final StateStore<ModelHubState> _store = StateStore<ModelHubState>(
    const ModelHubState(),
  );
  StreamSubscription<StudioModelDownloadProgress>? _progressSub;
  Future<void>? _inFlightActivation;

  /// Reactive Model Hub state store.
  ReadOnlyStore<ModelHubState> get store => _store;

  /// Current Model Hub state snapshot.
  ModelHubState get state => _store.state;

  /// Reactive runtime/hardware snapshot store from [StudioInferencePort].
  ReadOnlyStore<StudioRuntimeSnapshot> get runtimeStore =>
      _inference.runtimeStore;

  /// Probes hardware diagnostics, scans local caches, and optionally restores
  /// the previously active (or best cached starter) chat model when safe.
  Future<void> initialize() async {
    await _inference.refreshHardwareDiagnostics();
    await refreshCacheInventory();

    final settings = _shell.currentSettings;
    if (!settings.autoLoadLastModel) {
      return;
    }
    if (settings.activeModelId != null) {
      final descriptor =
          _catalog.byId(settings.activeModelId) ??
          _findLocalById(settings.activeModelId!);
      if (descriptor != null &&
          descriptor.category == StudioModelCategory.chat) {
        if (StudioAndroidNpu.isNpuModel(descriptor)) {
          final reason =
              modelUnavailableReason(descriptor) ??
              (await _storage.isCached(descriptor, isWeb: isWeb)
                  ? null
                  : StudioAndroidNpu.isMediaTekModel(descriptor)
                  ? 'The MediaTek MT6989 model is missing. Import the local file again.'
                  : 'The Tensor G6 model is missing. Open Model Hub to download it.');
          if (reason != null) {
            _store.update((s) => s.copyWith(activationErrorMessage: reason));
          } else {
            // Activation already reports failures to the Model Hub state.
            activateChatModel(descriptor, applyModelPreset: false).ignore();
          }
          return;
        }
        final cached = await _storage.isCached(descriptor, isWeb: isWeb);
        if (cached) {
          if (settings.computeDevice == ComputeDevice.npu) {
            final reason = isWeb
                ? 'NPU requires an Android arm64 device.'
                : androidNpu.reasonForModel(descriptor);
            if (reason != null) {
              _store.update((s) => s.copyWith(activationErrorMessage: reason));
              return;
            }
          }
          unawaited(activateChatModel(descriptor, applyModelPreset: false));
          return;
        }
      }
    }
    if (autoLoadStarterOnFirstLaunch) {
      final starter = bestAutoLoadChatModel();
      if (starter != null) {
        unawaited(activateChatModel(starter, applyModelPreset: true));
      }
    }
  }

  /// Returns all locally cached/discovered chat models supported on this host,
  /// ordered with recommended curated models first, then other cached curated
  /// models, then standalone discovered local models.
  List<StudioModelDescriptor> installedChatModels() {
    final s = _store.state;
    final seenFilenames = <String>{};
    final result = <StudioModelDescriptor>[];

    final curatedChat =
        _catalog
            .forCategory(
              StudioModelCategory.chat,
              isWeb: isWeb,
              isMobile: isMobile,
            )
            .where((m) => modelUnavailableReason(m) == null)
            .where((StudioModelDescriptor m) => s.cachedModelIds.contains(m.id))
            .toList()
          ..sort((StudioModelDescriptor a, StudioModelDescriptor b) {
            if (a.isRecommended != b.isRecommended) {
              return a.isRecommended ? -1 : 1;
            }
            return a.sizeBytes.compareTo(b.sizeBytes);
          });

    for (final m in curatedChat) {
      seenFilenames.add(m.filename.toLowerCase());
      result.add(m);
    }

    for (final local in s.localModels) {
      if (local.category != StudioModelCategory.chat) {
        continue;
      }
      if (!local.isSupportedOn(isWeb: isWeb, isMobile: isMobile) ||
          modelUnavailableReason(local) != null) {
        continue;
      }
      if (seenFilenames.contains(local.filename.toLowerCase())) {
        continue;
      }
      seenFilenames.add(local.filename.toLowerCase());
      result.add(local);
    }
    return result;
  }

  /// Picks the best cached chat model that safely fits hardware memory.
  StudioModelDescriptor? bestAutoLoadChatModel() {
    final activeId = _shell.currentSettings.activeModelId;
    final installed = installedChatModels();
    if (activeId == CuratedModelCatalog.tensorG6Gemma.id ||
        activeId == StudioAndroidNpu.mediaTekModelId) {
      return installed.where((model) => model.id == activeId).firstOrNull;
    }
    final candidates = installed
        .where((model) => !StudioAndroidNpu.isNpuModel(model))
        .toList();
    if (candidates.isEmpty) {
      return null;
    }
    if (activeId != null) {
      for (final c in candidates) {
        if (c.id == activeId) {
          return c;
        }
      }
    }
    final fitting = candidates
        .where(
          (StudioModelDescriptor c) =>
              evaluateFit(c).status != MemoryFitStatus.exceedsMemory,
        )
        .toList(growable: false);
    if (fitting.isNotEmpty) {
      return fitting.first;
    }
    return candidates.first;
  }

  /// Ensures a chat model is loaded before sending a message, automatically
  /// activating [bestAutoLoadChatModel] when one is already cached on disk.
  Future<bool> ensureChatModelReady() async {
    if (_inference.runtimeStore.state.isReady) {
      return true;
    }
    final pending = _inFlightActivation;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
      return _inference.runtimeStore.state.isReady;
    }
    if (_store.state.cachedModelIds.isEmpty &&
        _store.state.localModels.isEmpty) {
      await refreshCacheInventory();
    }
    final candidate = bestAutoLoadChatModel();
    if (candidate == null) {
      return false;
    }
    try {
      await activateChatModel(
        candidate,
        applyModelPreset: _shell.currentSettings.activeModelId == null,
      );
    } catch (_) {
      return false;
    }
    return _inference.runtimeStore.state.isReady;
  }

  StudioModelDescriptor? _findLocalById(String id) {
    for (final model in _store.state.localModels) {
      if (model.id == id) {
        return model;
      }
    }
    return null;
  }

  /// Returns discovered standalone local models filtered by category & query.
  List<StudioModelDescriptor> filteredLocalModels() {
    final s = _store.state;
    final base = s.localModels
        .where((model) => !StudioAndroidNpu.isMediaTekModel(model))
        .where(
          (StudioModelDescriptor m) =>
              s.selectedCategory == null || m.category == s.selectedCategory,
        )
        .where(
          (StudioModelDescriptor m) =>
              m.isSupportedOn(isWeb: isWeb, isMobile: isMobile),
        )
        .toList(growable: false);
    return base
        .where((m) => _matchesSearch(m, s.searchQuery))
        .toList(growable: false);
  }

  /// Returns curated models filtered by active category, search text, and host.
  List<StudioModelDescriptor> filteredCuratedModels() {
    final s = _store.state;
    final base = _catalog.forCategory(
      s.selectedCategory,
      isWeb: isWeb,
      isMobile: isMobile,
    );
    return base
        .where((m) => _matchesSearch(m, s.searchQuery))
        .toList(growable: false);
  }

  /// Whether [model] is already cached or points to a native local file.
  bool isInstalled(StudioModelDescriptor model) =>
      state.cachedModelIds.contains(model.id) ||
      (!isWeb && model.primarySource(isWeb: false).isLocal);

  /// Applies the Browse filters to curated and discovered models.
  ///
  /// The filters intersect, and a model must match every selected capability.
  List<StudioModelDescriptor> browseModels({
    Set<ModelHubCapability> capabilities = const {},
    ModelFormat? format,
    ComputeDevice computeDevice = ComputeDevice.auto,
    bool installedOnly = false,
    ModelHubSort sort = ModelHubSort.recommended,
  }) {
    final models = [...filteredCuratedModels(), ...filteredLocalModels()].where(
      (model) {
        return (!installedOnly || isInstalled(model)) &&
            (format == null ||
                ModelFormat.fromPath(model.filename) == format) &&
            capabilities.every((c) => c._matches(model, isWeb: isWeb)) &&
            _matchesComputeFit(model, computeDevice);
      },
    ).toList();
    return models..sort((a, b) {
      final order = switch (sort) {
        ModelHubSort.recommended => _compareRecommended(a, b),
        ModelHubSort.installed => _compareInstalled(a, b),
        ModelHubSort.smallest || ModelHubSort.largest => _compareSize(
          a,
          b,
          descending: sort == ModelHubSort.largest,
        ),
        ModelHubSort.name => 0,
      };
      if (order != 0) return order;
      final byName = a.name.compareTo(b.name);
      return byName == 0 ? a.id.compareTo(b.id) : byName;
    });
  }

  /// Updates the selected Model Hub filters or ordering for this session.
  void updateBrowseFilters({
    Set<ModelHubCapability>? capabilities,
    ModelFormat? format,
    bool clearFormat = false,
    ComputeDevice? computeDevice,
    bool? installedOnly,
    ModelHubSort? sort,
  }) {
    _store.update((s) {
      final current = s.browseFilters;
      return s.copyWith(
        browseFilters: ModelHubFilters._(
          capabilities: capabilities == null
              ? current.capabilities
              : Set.unmodifiable(capabilities),
          format: clearFormat ? null : format ?? current.format,
          computeDevice: computeDevice ?? current.computeDevice,
          installedOnly: installedOnly ?? current.installedOnly,
          sort: sort ?? current.sort,
        ),
      );
    });
  }

  /// Clears Model Hub catalog search and restores default filters and ordering.
  void resetBrowseFilters() => _store.update(
    (s) => s.copyWith(
      clearSelectedCategory: true,
      searchQuery: '',
      browseFilters: const ModelHubFilters._(),
    ),
  );

  bool _matchesComputeFit(StudioModelDescriptor model, ComputeDevice device) {
    if (device == ComputeDevice.auto) return true;
    if (modelUnavailableReason(model) != null) return false;
    if (device == ComputeDevice.npu) {
      return !isWeb &&
          model.category == StudioModelCategory.chat &&
          androidNpu.reasonForModel(model) == null &&
          (model.format != ModelFormat.gguf || _fitsInSystemRam(model));
    }
    if (StudioAndroidNpu.isNpuModel(model)) return false;

    if (device == ComputeDevice.cpu) {
      return !isWeb && _fitsInSystemRam(model);
    }
    if (ModelFormat.fromPath(model.filename) == null) return false;
    final runtime = runtimeStore.state;
    final reportsGpu = runtime.gpuDevices.isEmpty
        ? runtime.vramFreeBytes > 0 || runtime.vramTotalBytes > 0
        : runtime.gpuDevices.any(
            (device) =>
                device.type == GpuDeviceType.discreteGpu ||
                device.type == GpuDeviceType.integratedGpu,
          );
    return (isWeb || reportsGpu) &&
        evaluateFit(model).status == MemoryFitStatus.fitsInVram;
  }

  bool _fitsInSystemRam(StudioModelDescriptor model) {
    final runtime = runtimeStore.state;
    return model.effectiveSizeBytes(isWeb: false) > 0 &&
        MemoryFitEstimator.fitsInSystemRam(
          evaluateFit(model),
          availableBytes: runtime.systemRamAvailableBytes,
          totalBytes: runtime.systemRamTotalBytes,
        );
  }

  int _compareRecommended(StudioModelDescriptor a, StudioModelDescriptor b) {
    int priority(StudioModelDescriptor model) {
      if (hostRecommendationBadge(model) != null) return 2;
      return model.isRecommended ? 1 : 0;
    }

    final byRecommendation = priority(b).compareTo(priority(a));
    return byRecommendation == 0 ? _compareInstalled(a, b) : byRecommendation;
  }

  int _compareInstalled(StudioModelDescriptor a, StudioModelDescriptor b) =>
      (isInstalled(b) ? 1 : 0).compareTo(isInstalled(a) ? 1 : 0);

  int _compareSize(
    StudioModelDescriptor a,
    StudioModelDescriptor b, {
    required bool descending,
  }) {
    final aBytes = a.effectiveSizeBytes(isWeb: isWeb);
    final bBytes = b.effectiveSizeBytes(isWeb: isWeb);
    if (aBytes <= 0) return bBytes <= 0 ? 0 : 1;
    if (bBytes <= 0) return -1;
    return descending ? bBytes.compareTo(aBytes) : aBytes.compareTo(bBytes);
  }

  static bool _matchesSearch(StudioModelDescriptor model, String query) {
    final terms = query.trim().toLowerCase().split(RegExp(r'\s+'));
    final text =
        '${model.name} ${model.description} ${model.publisher} ${model.filename} ${model.quantizationLabel ?? ''}'
            .toLowerCase();
    return terms.every(text.contains);
  }

  /// Registers a custom local model directory to scan and refreshes inventory.
  Future<void> addCustomModelDirectory(String directoryPath) async {
    final clean = directoryPath.trim();
    if (clean.isEmpty) {
      return;
    }
    final existing = _shell.currentSettings.customModelDirectories;
    if (!existing.contains(clean)) {
      await _shell.updateSettings(
        (s) => s.copyWith(customModelDirectories: <String>[...existing, clean]),
      );
    }
    await refreshCacheInventory();
  }

  /// Removes a custom local model directory and refreshes inventory.
  Future<void> removeCustomModelDirectory(String directoryPath) async {
    final existing = _shell.currentSettings.customModelDirectories;
    if (!existing.contains(directoryPath)) {
      return;
    }
    await _shell.updateSettings(
      (s) => s.copyWith(
        customModelDirectories: existing
            .where((String dir) => dir != directoryPath)
            .toList(growable: false),
      ),
    );
    await refreshCacheInventory();
  }

  /// Evaluates VRAM/RAM fit for [descriptor] on the current device.
  MemoryFitAssessment evaluateFit(StudioModelDescriptor descriptor) {
    final settings = _shell.currentSettings;
    return _evaluateFit(
      descriptor,
      settings,
      _fitContextSize(descriptor, settings),
    );
  }

  int _fitContextSize(
    StudioModelDescriptor descriptor,
    StudioSettings settings,
  ) => settings.autoTuneHardware
      ? descriptor.preset.contextSize
      : settings.contextSize;

  MemoryFitAssessment _evaluateFit(
    StudioModelDescriptor descriptor,
    StudioSettings settings,
    int fitContextSize,
  ) {
    final runtime = _inference.runtimeStore.state;
    final projectorSizeBytes = math.max(
      0,
      descriptor.projectorCompanion?.sizeBytes ?? 0,
    );
    final modelSizeBytes = math.max(
      0,
      descriptor.effectiveSizeBytes(isWeb: isWeb) - projectorSizeBytes,
    );
    return MemoryFitEstimator.evaluate(
      modelSizeBytes: modelSizeBytes,
      requestedContextSize: fitContextSize,
      cacheTypeK: settings.cacheTypeK,
      cacheTypeV: settings.cacheTypeV,
      vramFreeBytes: runtime.vramFreeBytes,
      vramTotalBytes: runtime.vramTotalBytes,
      projectorSizeBytes: projectorSizeBytes,
      systemRamAvailableBytes: runtime.systemRamAvailableBytes,
      systemRamTotalBytes: runtime.systemRamTotalBytes,
      sharedSystemMemory: isMobile || _reportsOnlySharedMemoryDevices(runtime),
      minRamGb: descriptor.minRamGb,
      isWeb: isWeb,
    );
  }

  // Backends register GPU devices only on the first model load, so an empty
  // list on desktop means "not probed yet", not "no GPU".
  static bool _reportsOnlySharedMemoryDevices(StudioRuntimeSnapshot runtime) =>
      runtime.gpuDevices.isNotEmpty &&
      !runtime.gpuDevices.any(
        (device) => device.type == GpuDeviceType.discreteGpu,
      );

  /// Updates the active category filter (`null` shows all categories).
  void selectCategory(StudioModelCategory? category) {
    _store.update(
      (ModelHubState s) => category == null
          ? s.copyWith(clearSelectedCategory: true)
          : s.copyWith(selectedCategory: category),
    );
  }

  /// Updates the search text.
  void setSearchQuery(String query) {
    _store.update((ModelHubState s) => s.copyWith(searchQuery: query));
  }

  /// Sets an optional Hugging Face bearer token in memory for gated downloads.
  void setBearerToken(String token) {
    _store.update((ModelHubState s) => s.copyWith(bearerToken: token.trim()));
  }

  /// Queries Hugging Face Hub for GGUF / LiteRT-LM repositories.
  Future<void> searchHuggingFace([String? customQuery]) async {
    if (_disposed) return;
    final request = ++_searchRequest;
    final query = (customQuery ?? _store.state.searchQuery).trim();
    _store.update(
      (ModelHubState s) => s.copyWith(
        searchQuery: query,
        isSearchingHf: true,
        clearHfErrorMessage: true,
      ),
    );
    try {
      final hits = await _hf.searchRepositories(
        query,
        bearerToken: _store.state.bearerToken,
      );
      if (_disposed || request != _searchRequest) return;
      _store.update(
        (ModelHubState s) => s.copyWith(hfResults: hits, isSearchingHf: false),
      );
    } catch (error) {
      if (_disposed || request != _searchRequest) return;
      _store.update(
        (ModelHubState s) => s.copyWith(
          isSearchingHf: false,
          hfErrorMessage: humanizeStudioError(
            error,
            sensitiveValues: <String>[_store.state.bearerToken],
          ),
        ),
      );
    }
  }

  int _searchRequest = 0;
  int _repoRequest = 0;
  bool _disposed = false;
  Future<void> Function()? _retryLastLoad;

  /// Retries the most recently requested Chat model load with its options.
  Future<void> retryLastChatModelLoad() async {
    await _retryLastLoad?.call();
  }

  /// Expands a Hugging Face repository and lists its loadable GGUF files.
  Future<void> expandHuggingFaceRepo(String repoId) async {
    if (_disposed) return;
    final request = ++_repoRequest;
    if (_store.state.expandedRepoId == repoId) {
      _store.update(
        (ModelHubState s) => s.copyWith(
          clearExpandedRepoId: true,
          isSearchingHf: false,
          expandedRepoFiles: const <StudioModelDescriptor>[],
        ),
      );
      return;
    }
    _store.update(
      (ModelHubState s) => s.copyWith(
        expandedRepoId: repoId,
        expandedRepoFiles: const <StudioModelDescriptor>[],
        isSearchingHf: true,
        clearHfErrorMessage: true,
      ),
    );
    try {
      final files = await _hf.inspectRepositoryFiles(
        repoId,
        bearerToken: _store.state.bearerToken,
      );
      if (_disposed ||
          request != _repoRequest ||
          _store.state.expandedRepoId != repoId) {
        return;
      }
      _store.update(
        (ModelHubState s) =>
            s.copyWith(expandedRepoFiles: files, isSearchingHf: false),
      );
    } catch (error) {
      if (_disposed ||
          request != _repoRequest ||
          _store.state.expandedRepoId != repoId) {
        return;
      }
      _store.update(
        (ModelHubState s) => s.copyWith(
          isSearchingHf: false,
          hfErrorMessage: humanizeStudioError(
            error,
            sensitiveValues: <String>[_store.state.bearerToken],
          ),
        ),
      );
    }
  }

  /// Downloads [descriptor] into the package cache without loading it.
  Future<ResolvedModelAssets> downloadModel(
    StudioModelDescriptor descriptor, {
    bool userInitiated = true,
  }) async {
    final reason = modelUnavailableReason(descriptor);
    if (reason != null) throw LlamaUnsupportedException(reason);
    final resolved = await _storage.ensureDownloaded(
      descriptor,
      isWeb: isWeb,
      userInitiated: userInitiated,
      bearerToken: _store.state.bearerToken.isEmpty
          ? null
          : _store.state.bearerToken,
    );
    await refreshCacheInventory();
    return resolved;
  }

  /// Marks ongoing user transfers when Android removes foreground protection.
  ///
  /// A retry still requires a transport failure from the storage port.
  void markDownloadServiceTimedOut() {
    if (_disposed) return;
    final downloads = state.downloadsByModelId;
    if (!downloads.values.any((progress) => progress.isUserTransfer)) return;
    _store.update(
      (s) => s.copyWith(
        downloadsByModelId: downloads.map(
          (id, progress) => MapEntry(
            id,
            progress.isUserTransfer
                ? StudioModelDownloadProgress(
                    modelId: progress.modelId,
                    stage: progress.stage,
                    receivedBytes: progress.receivedBytes,
                    totalBytes: progress.totalBytes,
                    fraction: progress.fraction,
                    statusLabel: progress.statusLabel,
                    errorMessage: progress.errorMessage,
                    interrupted: true,
                    userInitiated: true,
                  )
                : progress,
          ),
        ),
      ),
    );
  }

  /// Retries interrupted downloads now that the app is in the foreground.
  Future<void> resumeInterruptedDownloads() async {
    if (_disposed) return;
    _appResumed = true;
    await Future.wait(
      _downloadAttempts.values.toList().map(_retryInterruptedDownload),
    );
  }

  /// Defers automatic retries until the app returns to the foreground.
  void pauseDownloadResumes() {
    _appResumed = false;
    for (final attempt in _downloadAttempts.values) {
      attempt.timer?.cancel();
      attempt.timer = null;
    }
  }

  Future<void> _retryInterruptedDownload(_InterruptedDownload attempt) async {
    if (!_appResumed ||
        !attempt.pending ||
        _disposed ||
        !identical(_downloadAttempts[attempt.modelId], attempt)) {
      return;
    }
    attempt.pending = false;
    attempt.timer?.cancel();
    attempt.timer = null;
    attempt.retriesWithoutGrowth++;
    final storage = _storage;
    if (storage is! StudioResumableModelStoragePort) return;
    attempt.startingRetry = true;
    try {
      final resolved = await storage.resumeInterruptedDownload(attempt.modelId);
      if (resolved != null) await refreshCacheInventory();
    } catch (_) {
      // Storage reports failures on its progress stream.
    }
  }

  /// Cancels an active or pending download for [modelId].
  void cancelDownload(String modelId) {
    _downloadAttempts.remove(modelId)?.timer?.cancel();
    _storage.cancelDownload(modelId);
  }

  /// Downloads (if needed) and loads [descriptor] into the Chat runtime,
  /// applying [BootGuardService] crash protection and hardware auto-tuning.
  Future<void> activateChatModel(
    StudioModelDescriptor descriptor, {
    bool applyModelPreset = true,
    bool userInitiated = false,
  }) async {
    final wasQueued = _inFlightActivation != null;
    return _queueModelOperation(() async {
      if (wasQueued &&
          _inference.runtimeStore.state.activeDescriptor?.id == descriptor.id &&
          _inference.runtimeStore.state.isReady) {
        return;
      }
      _retryLastLoad = () => activateChatModel(
        descriptor,
        applyModelPreset: applyModelPreset,
        userInitiated: true,
      );
      _store.update(
        (s) => s.copyWith(
          activatingDescriptor: descriptor,
          clearActivationErrorMessage: true,
        ),
      );
      try {
        await _performActivateChatModel(
          descriptor,
          applyModelPreset: applyModelPreset,
          userInitiated: userInitiated,
        );
        if (userInitiated && !_disposed) _onExplicitChatModelLoaded?.call();
      } catch (error) {
        _store.update(
          (s) => s.copyWith(
            activationErrorMessage: humanizeStudioError(
              error,
              sensitiveValues: <String>[_store.state.bearerToken],
            ),
          ),
        );
        rethrow;
      } finally {
        _store.update((s) => s.copyWith(clearActivatingDescriptor: true));
      }
    });
  }

  Future<void> _queueModelOperation(Future<void> Function() action) {
    if (_disposed) return Future<void>.value();
    final previous = _inFlightActivation;
    final operation = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // A failed load must not prevent the user's next model selection.
        }
      }
      if (_disposed) return;
      await action();
    }();
    _inFlightActivation = operation;
    return operation.whenComplete(() {
      if (identical(_inFlightActivation, operation)) {
        _inFlightActivation = null;
      }
    });
  }

  Future<void> _performActivateChatModel(
    StudioModelDescriptor descriptor, {
    required bool applyModelPreset,
    required bool userInitiated,
  }) async {
    if (descriptor.id.startsWith('custom:')) {
      await _loadCustomModel(
        pathOrUrl: descriptor.sourceUri,
        applyModelPreset: applyModelPreset,
        mmprojPathOrUrl: descriptor.companions
            .where((companion) => companion.role == 'projector')
            .firstOrNull
            ?.sourceUri,
      );
      return;
    }
    final assets = await downloadModel(
      descriptor,
      userInitiated: userInitiated,
    );
    if (_disposed) return;
    final npuModel = StudioAndroidNpu.isNpuModel(descriptor);
    final defaultToHexagon =
        applyModelPreset &&
        !isWeb &&
        descriptor.id == CuratedModelCatalog.hexagonQwen3.id &&
        androidNpu.hexagon.isAvailable;
    final current = _shell.currentSettings;
    var nextSettings = current.copyWith(
      activeModelId: descriptor.id,
      modelPath: assets.primarySource.path ?? descriptor.sourceUri,
      mmprojPath: assets.companionSources['projector']?.path,
      clearMmprojPath: assets.companionSources['projector'] == null,
      modelBytesHint: descriptor.effectiveSizeBytes(isWeb: isWeb),
      computeDevice: npuModel || defaultToHexagon
          ? ComputeDevice.npu
          : _computeDeviceForTarget(
              current,
              descriptor,
              sameModelReload:
                  !applyModelPreset && current.activeModelId == descriptor.id,
            ),
    );
    if (defaultToHexagon) {
      nextSettings = nextSettings.copyWith(
        preferredBackend: GpuBackend.auto,
        gpuLayers: current.gpuLayers <= 0 ? 99 : current.gpuLayers,
        moeCacheBytes: 0,
      );
    }

    final fitContextSize = _fitContextSize(descriptor, nextSettings);
    final fit = nextSettings.autoTuneHardware && !npuModel
        ? _evaluateFit(descriptor, nextSettings, fitContextSize)
        : null;
    if (applyModelPreset) {
      nextSettings = nextSettings.copyWith(
        temperature: descriptor.preset.temperature,
        topK: descriptor.preset.topK,
        topP: descriptor.preset.topP,
        minP: descriptor.preset.minP,
        penalty: descriptor.preset.penalty,
        requestedContextSize: descriptor.preset.contextSize,
        contextSize: descriptor.preset.contextSize,
        maxTokens: descriptor.preset.maxTokens,
        thinkingEnabled:
            descriptor.supportsThinking && descriptor.preset.thinkingEnabled,
        thinkingBudgetTokens: descriptor.preset.thinkingBudgetTokens,
      );
    }
    if (fit != null) {
      nextSettings = nextSettings.copyWith(
        contextSize: fit.recommendedContextSize,
        gpuLayers:
            descriptor.format == ModelFormat.gguf &&
                nextSettings.computeDevice == ComputeDevice.npu
            ? nextSettings.gpuLayers
            : fit.recommendedGpuLayers,
      );
    }
    if (npuModel) {
      nextSettings = nextSettings.copyWith(
        speculativeMode: StudioSpeculativeMode.off,
        thinkingEnabled:
            StudioAndroidNpu.isTensorModel(descriptor) &&
            nextSettings.thinkingEnabled,
        contextSize: nextSettings.contextSize <= 0
            ? descriptor.preset.contextSize
            : nextSettings.contextSize.clamp(1, descriptor.preset.contextSize),
      );
    }

    await _shell.updateSettings((_) => nextSettings);
    if (_disposed) return;
    await _shell.bootGuard.beginModelLoad(
      modelName: descriptor.name,
      modelIdOrPath: descriptor.id,
    );
    try {
      if (_disposed) return;
      await _inference.loadModel(
        assets: assets,
        settings: nextSettings,
        isWeb: isWeb,
        autoTunedFromContextSize:
            fit != null && fit.recommendedContextSize != fitContextSize
            ? fitContextSize
            : null,
      );
    } finally {
      await _shell.bootGuard.completeModelLoad();
    }
  }

  ComputeDevice _computeDeviceForTarget(
    StudioSettings current,
    StudioModelDescriptor target, {
    required bool sameModelReload,
  }) {
    if (current.computeDevice != ComputeDevice.npu || sameModelReload) {
      return current.computeDevice;
    }
    return isWeb || androidNpu.reasonForModel(target) != null
        ? ComputeDevice.auto
        : ComputeDevice.npu;
  }

  /// Loads a custom local file path or remote URL directly into the Chat engine.
  Future<void> loadCustomModel({
    required String pathOrUrl,
    String? mmprojPathOrUrl,
  }) => _queueModelOperation(
    () => _loadCustomModel(
      pathOrUrl: pathOrUrl,
      mmprojPathOrUrl: mmprojPathOrUrl,
      applyModelPreset: true,
    ),
  );

  Future<void> _loadCustomModel({
    required String pathOrUrl,
    String? mmprojPathOrUrl,
    required bool applyModelPreset,
  }) async {
    final trimmed = pathOrUrl.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final filename =
        Uri.tryParse(trimmed)?.pathSegments.lastOrNull ??
        trimmed.split('/').last;
    if (StudioAndroidNpu.isMediaTekFilename(filename)) {
      await _importAndLoadMediaTek(
        trimmed,
        hasProjector: mmprojPathOrUrl?.trim().isNotEmpty == true,
      );
      return;
    }
    final descriptor = StudioModelDescriptor(
      id: 'custom:$trimmed',
      name: filename.isEmpty ? 'Custom Model' : filename,
      description: 'User-provided local path or URL.',
      category: StudioModelCategory.chat,
      filename: filename.isEmpty ? 'model.gguf' : filename,
      sourceUri: trimmed,
      supportsVision: mmprojPathOrUrl != null && mmprojPathOrUrl.isNotEmpty,
      supportsToolCalling: true,
      supportsThinking: true,
      companions: <StudioModelCompanionAsset>[
        if (mmprojPathOrUrl != null && mmprojPathOrUrl.trim().isNotEmpty)
          StudioModelCompanionAsset(
            role: 'projector',
            filename: 'mmproj.gguf',
            sourceUri: mmprojPathOrUrl.trim(),
          ),
      ],
    );

    _retryLastLoad = () => _queueModelOperation(
      () => _loadCustomModel(
        pathOrUrl: pathOrUrl,
        mmprojPathOrUrl: mmprojPathOrUrl,
        applyModelPreset: applyModelPreset,
      ),
    );
    _store.update(
      (ModelHubState s) => s.copyWith(
        activatingDescriptor: descriptor,
        clearActivationErrorMessage: true,
      ),
    );
    try {
      await _shell.bootGuard.beginModelLoad(
        modelName: descriptor.name,
        modelIdOrPath: 'custom',
      );
      if (_disposed) return;
      final current = _shell.currentSettings;
      final computeDevice = _computeDeviceForTarget(
        current,
        descriptor,
        sameModelReload: !applyModelPreset,
      );
      if (computeDevice != current.computeDevice) {
        await _shell.updateSettings(
          (settings) => settings.copyWith(computeDevice: computeDevice),
        );
        if (_disposed) return;
      }
      await _inference.loadCustomSource(
        descriptor: descriptor,
        settings: _shell.currentSettings,
        isWeb: isWeb,
      );
    } catch (error) {
      _store.update(
        (s) => s.copyWith(
          activationErrorMessage: humanizeStudioError(
            error,
            sensitiveValues: <String>[_store.state.bearerToken],
          ),
        ),
      );
      rethrow;
    } finally {
      _store.update(
        (ModelHubState s) => s.copyWith(clearActivatingDescriptor: true),
      );
      await _shell.bootGuard.completeModelLoad();
    }
    if (!_disposed) _onExplicitChatModelLoaded?.call();
  }

  Future<void> _importAndLoadMediaTek(
    String source, {
    required bool hasProjector,
  }) async {
    final storage = _storage;
    final descriptor = StudioAndroidNpu.mediaTekModel('');
    _retryLastLoad = null;
    _store.update(
      (s) => s.copyWith(
        activatingDescriptor: descriptor,
        clearActivationErrorMessage: true,
      ),
    );
    try {
      if (isWeb || hasProjector || storage is! StudioMediaTekModelStoragePort) {
        throw LlamaUnsupportedException(
          'Use a local MediaTek MT6989 model file for Android text chat.',
        );
      }
      final reason = androidNpu.reasonForModel(descriptor);
      if (reason != null) throw LlamaUnsupportedException(reason);
      _retryLastLoad = () => loadCustomModel(pathOrUrl: source);
      final imported = await storage.importMediaTekModel(source);
      if (_disposed) return;
      _retryLastLoad = () => activateChatModel(imported, userInitiated: true);
      await _performActivateChatModel(
        imported,
        applyModelPreset: true,
        userInitiated: true,
      );
      if (!_disposed) _onExplicitChatModelLoaded?.call();
    } catch (error) {
      _store.update(
        (s) => s.copyWith(activationErrorMessage: humanizeStudioError(error)),
      );
      rethrow;
    } finally {
      _store.update((s) => s.copyWith(clearActivatingDescriptor: true));
    }
  }

  /// Reloads the currently active chat model after hardware/context changes.
  Future<void> reloadActiveModel() async {
    final active = _inference.runtimeStore.state.activeDescriptor;
    if (active == null) {
      return;
    }
    await activateChatModel(active, applyModelPreset: false);
    if (!_disposed && _inference.runtimeStore.state.isReady) {
      _onExplicitChatModelLoaded?.call();
    }
  }

  /// Unloads the active chat model from memory.
  Future<void> unloadActiveModel() =>
      _queueModelOperation(_inference.unloadModel);

  /// Refreshes local directory scan, cached model flags, and raw disk inventory.
  Future<void> refreshCacheInventory() async {
    if (_disposed) return;
    final localModels = await _storage.refreshLocalModels(
      extraDirectories: _shell.currentSettings.customModelDirectories,
    );
    if (_disposed) return;
    final entries = await _storage.listCachedEntries();
    if (_disposed) return;
    final cachedIds = <String>{for (final local in localModels) local.id};
    for (final model in _catalog.models) {
      if (_disposed) return;
      if (await _storage.isCached(model, isWeb: isWeb)) {
        cachedIds.add(model.id);
      }
    }
    _store.update(
      (ModelHubState s) => s.copyWith(
        localModels: localModels,
        localDiscoveredBytes: _storage.discoveredLocalBytes,
        cacheEntries: entries,
        cachedModelIds: cachedIds,
      ),
    );
  }

  /// Deletes cached files for [descriptor].
  Future<void> deleteCachedModel(StudioModelDescriptor descriptor) async {
    _downloadAttempts.remove(descriptor.id)?.timer?.cancel();
    await _storage.removeCachedModel(descriptor, isWeb: isWeb);
    await refreshCacheInventory();
  }

  /// Deletes an individual cache entry by [cacheKey].
  Future<void> deleteCacheEntry(String cacheKey) async {
    await _storage.removeCacheEntry(cacheKey);
    await refreshCacheInventory();
  }

  /// Prunes cached models older than [maxAge] or exceeding [maxBytes].
  Future<void> pruneCache({Duration? maxAge, int? maxBytes}) async {
    await _storage.pruneCache(maxAge: maxAge, maxBytes: maxBytes);
    await refreshCacheInventory();
  }

  void _onDownloadProgress(StudioModelDownloadProgress progress) {
    if (progress.stage == ModelDownloadTaskStage.failed &&
        progress.interrupted &&
        _storage is StudioResumableModelStoragePort) {
      final attempt = _downloadAttempts.putIfAbsent(
        progress.modelId,
        () => _InterruptedDownload(progress.modelId),
      );
      if (progress.receivedBytes > attempt.persistedBytes) {
        attempt.persistedBytes = progress.receivedBytes;
        attempt.retriesWithoutGrowth = 0;
      }
      attempt.pending = attempt.retriesWithoutGrowth < _maxRetriesWithoutGrowth;
      if (attempt.pending && _appResumed) {
        attempt.timer ??= _scheduleRetry(_retryDelay, () {
          unawaited(_retryInterruptedDownload(attempt));
        });
      }
    } else if (progress.stage == ModelDownloadTaskStage.checkingCache) {
      final attempt = _downloadAttempts[progress.modelId];
      if (attempt != null && attempt.startingRetry) {
        attempt.startingRetry = false;
      } else {
        _downloadAttempts.remove(progress.modelId)?.timer?.cancel();
      }
    } else if (!progress.isActive) {
      _downloadAttempts.remove(progress.modelId)?.timer?.cancel();
    }
    final updated = Map<String, StudioModelDownloadProgress>.of(
      _store.state.downloadsByModelId,
    )..[progress.modelId] = progress;
    final cached = Set<String>.of(_store.state.cachedModelIds);
    if (progress.stage == ModelDownloadTaskStage.ready) {
      cached.add(progress.modelId);
    } else if (progress.stage == ModelDownloadTaskStage.idle) {
      cached.remove(progress.modelId);
    }
    _store.update(
      (ModelHubState s) =>
          s.copyWith(downloadsByModelId: updated, cachedModelIds: cached),
    );
  }

  /// Disposes internal subscriptions and reactive stores.
  Future<void> dispose() async {
    _disposed = true;
    pauseDownloadResumes();
    _downloadAttempts.clear();
    _searchRequest++;
    _repoRequest++;
    await _progressSub?.cancel();
    await _store.dispose();
  }
}

class _InterruptedDownload {
  _InterruptedDownload(this.modelId);

  final String modelId;
  int persistedBytes = 0;
  int retriesWithoutGrowth = 0;
  bool pending = false;
  bool startingRetry = false;
  Timer? timer;
}

/// Dependency bundle passed into [ModelHubController].
@immutable
class StudioStorageAndInferenceDeps {
  /// Creates [StudioStorageAndInferenceDeps].
  const StudioStorageAndInferenceDeps({
    required this.storagePort,
    required this.inferencePort,
    required this.shellController,
  });

  /// Model download & cache port.
  final StudioModelStoragePort storagePort;

  /// Primary inference port.
  final StudioInferencePort inferencePort;

  /// Settings persistence and boot-guard port.
  final StudioModelHubSettingsPort shellController;
}
