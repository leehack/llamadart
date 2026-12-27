import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../../core/exceptions.dart';
import '../../core/image/image_upscale_request.dart';
import '../../core/image/image_upscaler_model.dart';
import 'stable_diffusion_bindings.dart' as sd;
import 'stable_diffusion_calls.dart';
import 'stable_diffusion_params.dart';

/// Configures options for a guarded upscaler creation.
void applyStableDiffusionUpscalerParams(
  StableDiffusionOptionSink options,
  String path,
  String backend,
  ImageUpscalerParams params,
) {
  options.setString('model_path', path);
  options.setString('backend', backend);
  if (params.threads != 0) options.setInt('n_threads', params.threads);
  options.setInt('tile_size', params.tileSize!);
  options.setBool('conv_direct', params.directConvolution);
}

/// Sets the options for one upscale, retaining the input through [options].
void applyStableDiffusionUpscaleRequest(
  StableDiffusionCalls calls,
  Pointer<sd.sd_upscale_opt_t> options,
  Arena arena,
  ImageUpscaleRequest request,
) {
  StableDiffusionNativeOptions(
    calls,
    options,
    arena,
    context: false,
  ).setInt('repeats', request.repeats);
  final image = request.image;
  final shape = arena<Int64>(3);
  shape[0] = 3;
  shape[1] = image.width;
  shape[2] = image.height;
  final bytes = arena<Uint8>(image.pixels.length);
  bytes.asTypedList(image.pixels.length).setAll(0, image.pixels);
  final tensor = calls.tensorCreate(
    sd.SD_TENSOR_U8,
    3,
    shape,
    bytes.cast(),
    image.pixels.length,
  );
  if (tensor == nullptr) {
    throw LlamaInferenceException(
      'stable_diffusion could not create the upscale input tensor.',
    );
  }
  try {
    final key = 'image'.toNativeUtf8(allocator: arena).cast<Char>();
    if (calls.setTensor(options, key, tensor) !=
        sd.sd_status_t.SD_STATUS_OK.value) {
      throw LlamaInferenceException(
        'stable_diffusion refused the upscale input tensor.',
      );
    }
  } finally {
    calls.tensorFree(tensor);
  }
}
