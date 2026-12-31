/// High-performance Dart and Flutter plugin for local LLM inference.
///
/// **llamadart** allows you to run Large Language Models (LLMs) locally with
/// GGUF models through llama.cpp and `.litertlm` bundles through LiteRT-LM
/// across native and web platforms.
///
/// ### Core Components
///
/// * [LlamaEngine]: The stateless engine for model loading, tokenization,
///   and generation.
/// * [ChatSession]: A high-level, stateful interface for chat-based interactions.
///   It automatically manages conversation history and context window limits.
/// * [LlamaBackend]: The platform-agnostic interface for inference.
///
/// Custom backends and their test fakes also import
/// `package:llamadart/backend.dart`. The raw llama.cpp FFI is in
/// `package:llamadart/llama_cpp_bindings.dart`, outside semantic versioning.
///
/// ### Simple Example
///
/// ```dart
/// final engine = await LlamaEngine.load(
///   // or model.litertlm, or a download: ModelSource.parse('hf://...')
///   LlamaModel(ModelSource.path('path/to/model.gguf')),
/// );
///
/// try {
///   final session = ChatSession(engine);
///   await for (final chunk in session.create([LlamaTextContent('Hello!')])) {
///     stdout.write(chunk.text);
///   }
///
///   final reply = await session.send('Say that again, shorter.');
///   print(reply.text);
/// } finally {
///   await engine.dispose();
/// }
/// ```
library;

export 'src/core/diagnostics/litert_lm_npu_probe.dart';
export 'src/core/diagnostics/llama_cpp_hexagon_probe.dart';
export 'src/core/diagnostics/llama_cpp_openvino_probe.dart';
export 'src/core/diagnostics/runtime_setup_report.dart'
    show
        LlamaRuntimeDiagnosticSeverity,
        LlamaRuntimeSetupDevice,
        LlamaRuntimeSetupIssue,
        LlamaRuntimeSetupReport,
        LlamaRuntimeSetupRuntime,
        collectLlamaRuntimeSetupReport;
export 'src/core/diagnostics/web_setup_report.dart'
    show
        LlamaWebSetupReport,
        LlamaWebAdapterLimits,
        LlamaWebStorageReport,
        LlamaWebRuntimeReport,
        LlamaWebDiagnosticIssue,
        LlamaWebDiagnosticSeverity,
        collectLlamaWebSetupReport;

// Engine & Chat
export 'src/core/engine/engine.dart'
    show
        LlamaEngine,
        LlamaEngineCompletionExtension,
        rawGenerationUsage,
        generationLiteRtLmNpuPlacement,
        rawTokenLogprobs;
export 'src/core/engine/engine_capabilities.dart';
export 'src/core/engine/llamadart_engine.dart';
export 'src/core/engine/engine_observer.dart';
export 'src/core/engine/litert_lm_npu_dispatch_report.dart'
    show
        LiteRtLmNpuDispatchReport,
        LiteRtLmNpuDispatchStatus,
        LiteRtLmNpuVendor;
export 'src/core/engine/litert_lm_npu_placement_report.dart';
export 'src/core/engine/llama_cpp_hexagon_report.dart'
    show LlamaCppHexagonReport, LlamaCppHexagonStatus;
export 'src/core/engine/llama_cpp_openvino_report.dart'
    show LlamaCppOpenVinoReport, LlamaCppOpenVinoStatus;
export 'src/core/engine/load_report.dart';
export 'src/core/engine/load_check_report.dart'
    show LlamaLoadCheckReport, LlamaLoadCheckStatus;
export 'src/core/engine/chat_session.dart'
    show ChatSession, ChatSessionCompletionExtension, TemplateTimeChatSession;
export 'src/core/engine/chat_session_tool_loop.dart';

// Speech
export 'src/core/speech/speech_to_text.dart';
export 'src/core/speech/speech_to_text_model.dart';
export 'src/core/speech/text_to_speech.dart';
export 'src/core/speech/text_to_speech_model.dart';

// Image generation (experimental)
export 'src/core/image/generated_image.dart';
export 'src/core/image/image_generation_engine.dart'
    show
        ImageGenerationCapabilities,
        ImageGenerationEngine,
        ImageGenerationTask,
        estimateImageGenerationMemoryBytes;
export 'src/core/image/image_generation_events.dart';
export 'src/core/image/image_generation_model.dart';
export 'src/core/image/image_ip_adapter_request.dart'
    show
        ImageIpAdapterCondition,
        ImageIpAdapterPixels,
        IpAdapterImageGenerationRequest;
export 'src/core/image/image_lora.dart';
export 'src/core/image/image_model_params.dart';
export 'src/core/image/image_model_placement.dart';
export 'src/core/image/image_editing_request.dart'
    show ImageEditingPixels, ImageEditingRequest;
export 'src/core/image/image_control_net_request.dart'
    show
        ControlNetImageGenerationRequest,
        ImageControlNetCondition,
        ImageControlNetType;
export 'src/core/image/image_preview_request.dart'
    show ImagePreviewOptions, PreviewImageGenerationRequest;
export 'src/core/image/image_hires_fix_request.dart'
    show HiresFixImageGenerationRequest, ImageHiresFix, ImageHiresUpscaler;
export 'src/core/image/image_reference_editing_request.dart'
    show ImageReferenceEditingRecipe, ReferenceImageEditingRequest;
export 'src/core/image/image_generation_request.dart'
    show
        CustomSigmaImageGenerationRequest,
        ImageGenerationRequest,
        SeamlessImageGenerationRequest,
        TiledImageGenerationRequest,
        ImageVaeTiling;

export 'src/core/image/image_upscale_events.dart';
export 'src/core/image/image_upscale_request.dart'
    show ImageUpscalePixels, ImageUpscaleRequest;
export 'src/core/image/image_upscaler_engine.dart';
export 'src/core/image/image_upscaler_model.dart';

// Decision models
export 'src/core/decision/decision_engine.dart'
    show
        DecisionCapabilities,
        DecisionEngine,
        DecisionModelInfo,
        DecisionTask,
        DecisionCompletion,
        DecisionCompletionState;
export 'src/core/decision/decision_model.dart';
export 'src/core/decision/decision_model_params.dart' show DecisionModelParams;
export 'src/core/decision/decision_key.dart';
export 'src/core/decision/decision_question.dart' hide decisionInstructionValue;
export 'src/core/decision/decision_result.dart';

// Template APIs
export 'src/backends/litert_lm/litert_lm_templates.dart';
export 'src/core/template/chat_format.dart' show ChatFormat;
export 'src/core/template/chat_parse_result.dart' show ChatParseResult;
export 'src/core/template/chat_template_engine.dart' show ChatTemplateEngine;
export 'src/core/template/chat_template_handler.dart' show ChatTemplateHandler;
export 'src/core/template/template_render_context.dart'
    show TemplateToolCallSerialization;

// Backend: the app-facing part. The custom-backend SPI is in
// package:llamadart/backend.dart.
export 'src/backends/backend.dart'
    show
        LlamaBackend,
        BackendPerfContextData,
        BackendTextToSpeechModel,
        StateLoadResult;

// Models - Inference
export 'src/core/models/inference/embedding.dart';
export 'src/core/engine/text_embedder.dart';
export 'src/core/engine/reranker.dart';
export 'src/core/models/inference/reranking.dart';
export 'src/core/models/inference/model_params.dart';
export 'src/core/models/inference/next_token_scores.dart';
export 'src/core/models/inference/state_identity.dart';
export 'src/core/models/inference/diffusion_generation.dart';
export 'src/core/models/inference/generation_params.dart';
export 'src/core/models/inference/generation_usage.dart';
export 'src/core/models/inference/infill_request.dart';
export 'src/core/models/inference/structured_output.dart';
export 'src/core/models/inference/tool_choice.dart';

// Models - Sources, resolution, and downloads
export 'src/core/models/model_format.dart';
export 'src/core/models/model_source.dart';
export 'src/core/models/model_resolver.dart';
export 'src/core/models/model_file_store.dart';
export 'src/core/models/model_load_options.dart'
    show ModelCachePolicy, ModelDownloadCancelToken, ModelLoadOptions;
export 'src/core/models/download/model_download_manager.dart';

// Windows CUDA runtime download
export 'src/core/runtime/llama_cpp_cuda_runtime.dart';
export 'src/core/runtime/llama_cpp_cuda_runtime_store_stub.dart'
    if (dart.library.io) 'src/platform/io/llama_cpp_cuda_runtime_store.dart'
    show LlamaCppCudaRuntimeStore;

// Models - Chat
export 'src/core/models/chat/chat_message.dart';
export 'src/core/models/chat/content_part.dart';
export 'src/core/models/chat/chat_role.dart';
export 'src/core/models/chat/chat_template_result.dart';
export 'src/core/models/chat/completion.dart'
    show LlamaCompletion, LlamaCompletionStreamExtension;
export 'src/core/models/chat/completion_chunk.dart';

// Tools
export 'src/core/models/tools/tool_definition.dart'
    show ToolDefinition, ToolHandler;
export 'src/core/models/tools/tool_param.dart' show ToolParam;
export 'src/core/models/tools/tool_output.dart';
export 'src/core/models/tools/tool_params.dart';

// Models - Config
// Logging
export 'src/core/llama_logger.dart';
export 'src/core/llama_logging.dart' show LlamaLogging;
export 'src/core/models/config/log_level.dart';
export 'src/core/models/config/compute_device.dart';
export 'src/core/models/config/embedding_pooling_type.dart';
export 'src/core/models/config/gpu_backend.dart';
export 'src/core/models/config/gpu_device_info.dart';
export 'src/core/models/config/flash_attention.dart';
export 'src/core/models/config/kv_cache_type.dart';
export 'src/core/models/config/rope_scaling_type.dart';
export 'src/core/models/config/lora_config.dart' show LoraAdapterConfig;
export 'src/core/models/config/control_vector_config.dart'
    show ControlVectorConfig;
export 'src/core/models/diagnostics/model_file_type.dart';

// Utils
export 'src/core/exceptions.dart';
export 'src/core/cache_policy.dart' show hasPersistentCacheSensitiveUrlParts;

// LiteRT-LM speech-to-text configuration
export 'src/backends/litert_lm/litert_lm_asr_types.dart'
    show LiteRtLmAsrBackend, LiteRtLmAsrModelPreset, LiteRtLmAsrRuntimeConfig;

export 'src/core/engine/generation_task.dart'
    show
        GenerationTaskState,
        ChatGenerationTask,
        ChatGenerationCompletion,
        TextGenerationTask,
        TextGenerationCompletion;
