---
title: Recent releases
description: Release notes for the current and previous llamadart minor, with a link to the full changelog for older releases.
---

This page keeps the current and previous minor
releases. Notes for every older release are in
[`CHANGELOG.md`](https://github.com/leehack/llamadart/blob/main/CHANGELOG.md).

For upgrade planning, combine this page with the
[Upgrade Checklist](../migration/upgrade-checklist). For breaking changes,
validate against the exact release tag notes.

## 0.40.0

- Update native and Web llama.cpp to v1.3.0. Build custom libraries from the matching commit and recreate saved prompt caches.
- Native llama.cpp reports decode failures after partial output. The chat parser can flush buffered text before errors on native, WebGPU and LiteRT-LM. Failed chats omit the final chunk. Vulkan device loss raises `LlamaGpuDeviceLostException`.
- Recompute affected Qwen3 reranker scores because llama.cpp v1.3.0 tokenizes literal ` </s>` differently. The pinned Windows CUDA cache directory limit is now 179 characters.
- On Metal and CUDA, a positive `moeCacheBytes` budget warms the expert cache during context creation. Local load progress can reach 100% before warmup. Cancellation and disposal wait for context creation to finish. Set `LLAMA_MOE_CACHE_WARMUP=0` beforehand to skip warmup.
- Opt-in Vulkan on the tested Pixel 9 Pro (Mali-G715) increased first-token latency from 1.4 s to 2.4 s versus native v1.2.0-8. The default CPU route avoids shader compilation. OpenCL with automatic flash attention decoded 5–10% slower on the tested Galaxy Tab S9.
- Experimental native llama.cpp decisions via `DecisionModel.gguf` were validated on macOS arm64. vLLM d3 and Perplexity decider ran on CPU and Metal. Nemotron 3.5 Decision and Clef-Flash ran on Metal. Clef-Flash supports joint decisions and transcript tags. Use `maxParallelGenerations: 1` for Clef embeddings. Clef refuses text generation and next-token scoring.
- Implementations of `BackendDecisionLogitsInfo` need ten new metadata getters. Constructor callers can keep using the defaults. The migration guide lists the getters and the empty-context requirement for custom logits backends.
- LFM3 d1 formats structured instructions and option descriptions like llama.cpp, so scores can change. It rejects null and audio instructions. Single-GGUF decisions require finite numbers. Keep the original JSON to reproduce prompts.
- Update LiteRT-LM native to v0.21.0-5. Recognized GPU resource limits include CPU guidance on explicit GPU loads and the retry failure when automatic CPU fallback also fails.
- Use classic or Plus SD 1.5 IP-Adapter image prompts on macOS arm64 CPU or Metal and Linux or Windows x64 CPU or Vulkan. Plus needs a Safetensors adapter and stable-diffusion-native v0.5.0-9. Plus GGUF and FaceID remain unsupported.
- Enable FLUX.2 klein 4B reference editing with one to four images on Linux and Windows x64 Vulkan with stable-diffusion-native v0.5.0-8 or later.
- Qualify ERNIE-Image-Turbo Q4_K_M text-to-image on Linux x64 NVIDIA L4 Vulkan and Windows x64 RTX 2080 Vulkan at 512×512 and 1024×1024.
- Aligned default WebGPU bridge assets to `v0.1.118`.

Runtime baseline: native llama.cpp `v1.3.0` and Web use upstream `v1.3.0@f1abd29bce8675f9c57a8d970e8a520b37f87b2a`; native LiteRT-LM uses `v0.21.0-5` and stable-diffusion uses `v0.5.0-9`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `521efb35b3e65aab5ff703c971ce9847811c60c84811e119af0bd001616192aa`.

## 0.39.0

- **Migration:** Re-evaluate prompts and recreate saved native llama.cpp state when upgrading the bundled runtime to `v1.2.0-7`. The saved build identity no longer matches.
- **Breaking for image capability implementations:** Add `supportsIpAdapter` and `supportedReferenceEditingRecipes`. Update exhaustive switches for `ImageModelRole.ipAdapter`, `ImageModelRole.clipVision` and `ImageReferenceEditingRecipe.flux2Klein`.
- **Breaking for download manager implementations:** Add `prepareDownloadedFile` and `commitDownloadedFile` to implementations of `DefaultModelDownloadManager`.
- **Breaking for engine implementations:** Add `generateDiffusion` to implementations of `LlamaEngine` and `supportsDiffusionGeneration` to implementations of `LlamaEngineCapabilities`. Return false when diffusion generation is unavailable.
- **Breaking for model parameter implementations and overrides:** Implement the `cudaRuntimeDir` getter and accept `String? cudaRuntimeDir` and `bool clearCudaRuntimeDir = false` in `copyWith` on `ModelParams`, `LlamaCppModelParams` and `LiteRtLmModelParams`.
- **Breaking:** Remove assignments to `LlamaWebSetupReport.runtimes`. It now exposes a read-only getter. Copy the list before editing it.
- Default desktop LiteRT-LM load failures now raise `LlamaBackendInitializationException` with the cause and a fix, including from media and generation capability queries and automatic tool loops. The deprecated speech capability query reports the advice in its unsupported result.
- With v0.1.117 assets, Web lazy-grammar triggers over 4096 UTF-8 bytes throw `LlamaArgumentException`, although some worked before (direct mode, and worker mode just above the limit); built-in chat handlers are unaffected.
- LiliCorr draft refusals on Web now throw `LlamaUnsupportedException` instead of `LlamaModelException`, on older assets too.
- With v0.1.117 assets, Web refuses DFlash and DSpark drafts without a usable mask token when they load; before, completions with them aborted, except DSpark at `draftTokenMax: 1`.
- Stream diffusion text generation on native llama.cpp with models including LLaDA, LLaDA-MoE and Dream. Custom backends can opt in with `BackendDiffusionGeneration`. Web rejects diffusion-model generation and next-token scoring with `LlamaUnsupportedException`.
- Added DFlash2 draft speculative decoding on Web under `SpeculativeDecodingStrategy.draftDflash`; it was slower than no drafting on CPU and WebGPU in our tests.
- Speed up eligible native llama.cpp structured output and lazy tool calls with v1.2.0-6 grammar sampling, preserving seeded tokens and older-runtime fallback.
- Native llama.cpp speech synthesis can cancel sooner during CPU prompt decoding, audio decoding and Qwen3-TTS reference encoding on runtimes that support cancellation.
- Ship llama.cpp native `v1.2.0-7` with matching Apple SwiftPM and Windows CUDA 12 artifacts. It includes the Linux NVIDIA Vulkan shutdown crash fix. An embedding host must shut the Dart VM down before calling C `exit()`.
- Report Vulkan GPU loss as `LlamaGpuDeviceLostException` in native llama.cpp and Stable Diffusion. CPU recovery remains available. Stable Diffusion `v0.5.0-8` bounds Vulkan attention submissions to reduce Windows watchdog resets and validates upscaler headers more safely.
- Fail generation with an error for unsupported active LoRA or ControlNet weight types instead of terminating the process.
- Default diffusion flash attention to on when Vulkan can select only NVIDIA GPUs, including devices named Tesla, Quadro, GeForce, GRID or TITAN. Fixed-seed images can change. See the [NVIDIA Vulkan measurements](https://llamadart.leehack.com/docs/next/guides/image-generation-settings#vulkan-flash-attention) for speed and VRAM. Set `ImageModelParams(flashAttention: false)` to use the previous attention path.
- Enable Preview PixelShuffle MoSR image upscaling on Linux and Windows x64 with CPU or Vulkan.
- Enable SD 1.x image LoRA on Windows x64 with CPU or Vulkan.
- Guide SD 1.5 generation with an IP-Adapter reference image on macOS arm64 CPU and Metal. Edit FLUX.2 klein 4B images with one to four references on macOS arm64 Metal.
- Qualify text-to-image on macOS arm64 Metal for FLUX.2 klein 4B Base and distilled, Chroma1-HD Q4_K_M, PixArt-Σ XL-2 1024-MS, ERNIE-Image-Turbo Q4_K_M and Qwen Image 2.1 Turbo Q8_0 with custom sigmas.
- Reject image dimensions that are not multiples of 16 for FLUX.2 klein, PixArt and ERNIE-Image, or multiples of 32 for Qwen Image 2.1.
- Refuse header-proven incompatible image text encoders before native load in FLUX.2 dev and klein, Chroma, PixArt, SeFi-Image, Z-Image, Qwen-Image, Qwen Image 2.1, Nucleus-Image and ERNIE-Image. Refuse verified decoder mismatches for FLUX.2, ERNIE-Image and Qwen Image 2.1.
- On Windows x64, install CUDA after app installation with `LlamaCppCudaRuntimeStore` and select it with `ModelParams.cudaRuntimeDir`. The installer checks eligibility, cache path length and free space before downloading. The chat example can install and remove it.
- On Windows, choosing Vulkan or CPU now works when the app folder has non-ASCII characters.
- Prevent concurrent builds sharing a package cache from corrupting native runtime downloads or extractions.
- Show a cause, a fix and usually a doctor code for desktop llama.cpp load failures. The opt-in setup probe also reports Metal devices on physical iOS hardware.
- Validate whole-file speech-to-text with Nemotron 3 Nano Omni's Parakeet audio encoder on macOS arm64 Metal and document the Parakeet and MiMo-Audio projectors.
- Verify and stage completed model downloads outside cache locks. Verify pinned cache hits under a read lease when available, report unreadable leases as model errors, and handle concurrent removal during import.
- Aligned default WebGPU bridge assets to `v0.1.117`.

Runtime baseline: native llama.cpp `v1.2.0-7` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-4` and stable-diffusion uses `v0.5.0-8`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `4f69c03b333993f2c990ae40d7b2760f6dc079156b26e1db5b4b2c8b64d2a81a`.

