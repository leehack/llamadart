import '../engine/llama_cpp_hexagon_report.dart';
import 'llama_cpp_hexagon_probe_stub.dart'
    if (dart.library.io) '../../backends/llama_cpp/llama_cpp_hexagon_resolver.dart'
    as platform;

/// Checks llama.cpp Qualcomm Hexagon HTP prerequisites before loading a model.
///
/// On Android arm64 this verifies `libllamadart.so` admission/barriers,
/// `libggml-hexagon.so`, `libcdsprpc.so`, [hexagonAssetsDir],
/// `hexagon-assets.json` (`owner_build_identity` and SHA-256 digests).
/// Before registering the Hexagon backend, the probe puts the canonical
/// skeleton directory first in `ADSP_LIBRARY_PATH`, preserving other
/// non-empty entries, and sets `GGML_HEXAGON_LIBHTP_DIR` to that directory
/// alone. It then runs a caught-exception `HTP0` session probe.
/// The probe verifies both extracted host libraries before loading
/// `libggml-hexagon.so` from beside `libllamadart.so`. An absent sidecar beside
/// an extracted `libllamadart.so` returns [LlamaCppHexagonStatus.missingHostModule].
/// An APK-backed or unresolved host library returns
/// [LlamaCppHexagonStatus.runtimeUnsupported].
/// Other platforms return [LlamaCppHexagonStatus.unsupportedPlatform].
Future<LlamaCppHexagonReport> probeLlamaCppHexagon({
  String? hexagonAssetsDir,
  String? manifestPath,
}) => platform.probeLlamaCppHexagonPlatform(
  hexagonAssetsDir: hexagonAssetsDir,
  manifestPath: manifestPath,
);
