# llamadart_llama_cpp_flutter

Flutter Apple Swift Package Manager (SwiftPM) companion package for
[`llamadart`](https://pub.dev/packages/llamadart) GGUF / llama.cpp support.

It links the prebuilt llama.cpp Apple XCFramework into a Flutter iOS or macOS
app through SwiftPM instead of relying on the core package's native-assets
fallback. This package has no runtime Dart API of its own: import
`package:llamadart` normally from the core package and use `LlamaBackend()` /
`LlamaEngine` there.

Source for this package lives in
`packages/llamadart_llama_cpp_flutter` in the
[`llamadart`](https://github.com/leehack/llamadart) repository.

## When to use it

| | This package (SwiftPM) | Core native-assets fallback |
| --- | --- | --- |
| How llama.cpp is linked | Prebuilt XCFramework through SwiftPM | Dylibs bundled by the core package's build hook |
| Apple privacy manifest | Ships inside the XCFramework | None in the dylibs |
| App Store builds | Use this package | Declare the privacy category in the app's own `PrivacyInfo.xcprivacy` (see below) |

## Install

Use the companion that shares the core's `MAJOR.MINOR`: companion `0.26.x` pairs
with core `0.26.x`. Upgrade both together. Earlier pairings are in the
[changelog](https://github.com/leehack/llamadart/blob/main/CHANGELOG.md).

```yaml
dependencies:
  llamadart: ^0.26.1
  llamadart_llama_cpp_flutter: ^0.26.1
```

The Apple SwiftPM manifest pins `leehack/llamadart-native@v1.1.1-1`.

## Requirements and limits

- Flutter iOS and macOS only. Set the app's deployment target to iOS 16.4 or
  newer and macOS 14.0 or newer; see
  [Apple setup](https://llamadart.leehack.com/docs/platforms/apple-setup).
- Android, Windows, Linux and web do not use this package.

## Apple privacy manifest

Apps bound for the App Store should use this package: the Apple privacy
manifest for the llama.cpp runtime ships inside this XCFramework, never in the
dylibs the core package's native-assets fallback bundles. It declares
`NSPrivacyAccessedAPICategoryFileTimestamp` with reason `C617.1`. If the
embedded `llama.framework` in the built app has no `PrivacyInfo.xcprivacy`, or
the app uses the fallback, declare that category and reason in the app's own
`PrivacyInfo.xcprivacy`. See
[Apple privacy manifest](https://llamadart.leehack.com/docs/platforms/apple-setup#apple-privacy-manifest).

## Fresh macOS builds

Keep Runner's deployment target at macOS 14.0 or newer. If SwiftPM reports
that `FlutterGeneratedPluginSwiftPackage` supports only 12.0, follow the
[Flutter 3.47.1 consumer bootstrap](https://llamadart.leehack.com/docs/platforms/apple-setup#fresh-macos-swiftpm-bootstrap)
before the first build. It updates only the ignored generated manifest and
builds with `--no-pub`; keep this package's platform requirements, native
URLs and checksums intact.
