import 'package:dio/dio.dart';

import '../models/image_model_profile.dart';
import 'image_model_service.dart';

/// The browser's image engine downloads each model into browser storage the
/// first time it loads and reuses that copy, so every profile is ready.
class _WebImageModelService implements ImageModelService {
  @override
  bool get isSupported => true;

  @override
  bool get fetchesDuringLoad => true;

  @override
  Future<InstalledImageModel?> resolve(ImageModelProfile profile) async =>
      InstalledImageModel.fromUrls(profile);

  @override
  Future<InstalledImageModel> install(
    ImageModelProfile profile, {
    required CancelToken cancelToken,
    required void Function(double progress) onProgress,
    required void Function() onVerifying,
  }) {
    throw UnsupportedError('Web image models download when they first load.');
  }

  @override
  Future<void> delete(ImageModelProfile profile) async {}
}

/// Creates the browser implementation.
ImageModelService createImageModelService() => _WebImageModelService();
