# llamadart_stable_diffusion_flutter

Flutter Apple Swift Package Manager (SwiftPM) companion package for
[`llamadart`](https://pub.dev/packages/llamadart) image generation with
stable-diffusion.cpp.

Add it to a Flutter iOS or macOS app that uses `ImageGenerationEngine` to link
the prebuilt stable-diffusion.cpp Apple XCFramework through SwiftPM. This
package has no runtime Dart API of its own. Import `package:llamadart` normally
from the core package and use `ImageGenerationEngine` there.

Source for this package lives in
`packages/llamadart_stable_diffusion_flutter` in the
[`llamadart`](https://github.com/leehack/llamadart) repository.

## When to use it

| | This package (SwiftPM) | Core native-assets hook |
| --- | --- | --- |
| How stable-diffusion.cpp is linked | Prebuilt XCFramework through SwiftPM | Framework bundled by the core package's build hook |
| Apple privacy manifest | Ships inside the XCFramework | None in the hook's dylibs |
| App Store builds | Use this package | The iOS framework is rejected by App Store Connect: Flutter writes `MinimumOSVersion` 13.0 into it, while the library requires iOS 16.4 |

Adding this package opts iOS and macOS builds into that runtime, about 64 MB per
Apple architecture. The hook reports the `MinimumOSVersion` problem as an Xcode build
warning, which Xcode and `xcodebuild` show but plain `flutter build` and
`flutter run` output does not. Leave the package out if the app does not use image generation.

## Install

Use the companion that shares the core's `MAJOR.MINOR`: companion `0.27.x` pairs
with core `0.27.x`. Upgrade both together. Earlier pairings are in the
[changelog](https://github.com/leehack/llamadart/blob/main/CHANGELOG.md).

```yaml
dependencies:
  llamadart: ^0.27.0
  llamadart_stable_diffusion_flutter: ^0.27.0
```

The Apple SwiftPM manifest pins `leehack/stable-diffusion-native@v0.4.0-5`.

## Requirements and limits

Adding the package selects the `stable_diffusion` runtime for Flutter iOS and
macOS builds; `llamadart_native_runtimes` still decides the other platforms.
A list there replaces the default `llama_cpp` and `litert_lm`:
`[llama_cpp, stable_diffusion]` ships GGUF chat and images,
`[stable_diffusion]` images only, and `[all, stable_diffusion]` every runtime.
From core `0.12.0`, `all` alone includes `stable_diffusion`; on
Flutter iOS and macOS it does so only with this package.

## Apple privacy manifest

Apps bound for the App Store should use this package: the Apple privacy
manifest for the stable-diffusion.cpp runtime ships inside this XCFramework,
never in the dylibs the core package's native-assets hook bundles. It declares
`NSPrivacyAccessedAPICategoryFileTimestamp` with reasons `C617.1` and `3B52.1`.
If the embedded `stable_diffusion.framework` in the built app has no
`PrivacyInfo.xcprivacy`, or the app uses the hook path, declare that category
and those reasons in the app's own `PrivacyInfo.xcprivacy`. See
[Apple privacy manifest](https://llamadart.leehack.com/docs/platforms/apple-setup#apple-privacy-manifest).

## Fresh macOS builds

Keep Runner's deployment target at macOS 14.0 or newer. If SwiftPM reports
that `FlutterGeneratedPluginSwiftPackage` supports only 12.0, follow the
[Flutter 3.47.1 consumer bootstrap](https://llamadart.leehack.com/docs/platforms/apple-setup#fresh-macos-swiftpm-bootstrap)
before the first build. It updates only the ignored generated manifest and
builds with `--no-pub`; keep this package's platform requirements, native
URLs and checksums intact.
