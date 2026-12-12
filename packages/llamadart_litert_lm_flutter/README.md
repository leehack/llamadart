# llamadart_litert_lm_flutter

Flutter Apple Swift Package Manager (SwiftPM) companion package for
[`llamadart`](https://pub.dev/packages/llamadart) `.litertlm` / LiteRT-LM
support.

It links the prebuilt LiteRT-LM Apple XCFrameworks into a Flutter iOS or macOS
app through SwiftPM instead of relying on the core package's native-assets
fallback. On macOS it also links the Dawn XCFramework, so the app bundle holds
the complete runtime and a sandboxed or distributed app loads LiteRT-LM on CPU
and GPU. `LiteRtLm` embeds LiteRT and its GPU accelerator (Metal on iOS, WebGPU
on macOS), so the package links no separate `LiteRt`, WebGPU accelerator or
Metal accelerator.

This package has no runtime Dart API of its own. Import `package:llamadart`
normally from the core package and use `LlamaBackend()` / `LlamaEngine` there.

Source for this package lives in
`packages/llamadart_litert_lm_flutter` in the
[`llamadart`](https://github.com/leehack/llamadart) repository.

## When to use it

| | This package (SwiftPM) | Core native-assets fallback |
| --- | --- | --- |
| How LiteRT-LM is linked | Prebuilt XCFrameworks through SwiftPM; macOS also links Dawn | Dylibs bundled by the core package's build hook |
| Apple privacy manifest | iOS frameworks carry their own | None in the dylibs |
| App Store builds | Use this package for LiteRT-LM on iOS | Declare the privacy categories in the app's own `PrivacyInfo.xcprivacy` (see below) |

## Install

Companion `0.27.x` pairs with core `0.27.x`. The published `0.20.x` companion
uses the `v0.19.1` runtime line. Earlier pairings are in the
[changelog](https://github.com/leehack/llamadart/blob/main/CHANGELOG.md).

```yaml
dependencies:
  llamadart: ^0.27.0
  llamadart_litert_lm_flutter: ^0.27.0
```

The Apple SwiftPM manifest pins `leehack/litert-lm-native@v0.20.2`.
The runtime loads dedicated ASR `.litertlm` containers such as Whisper tiny.

## Requirements and limits

**macOS is arm64 only.** Every macOS XCFramework is arm64 only; a universal
build prints an `ignoring file ... required architecture 'x86_64'` linker
warning for each. LiteRT-LM is not available on x86_64 macOS:
`litert-lm-native` publishes arm64-only macOS runtimes. A universal app still
launches on an Intel Mac or under Rosetta, where LiteRT-LM throws
`LlamaUnsupportedException`. Building the macOS app for arm64 only, for example
with `EXCLUDED_ARCHS = x86_64`, just silences the linker warnings.

The core uses this macOS runtime when it recognizes this package's manifest and
accepts its pin. If the companion pins a newer build than the core accepts,
LiteRT-LM stays in the hook cache and the build warns.

**iOS slices.** The iOS artifacts include arm64 device and arm64 Simulator
slices. Apps that also request an x86_64 Simulator slice must exclude x86_64
for LiteRT-LM builds.

**Gemma constrained decoding.** These iOS artifacts omit the Gemma FST
constraint provider. Gemma 3/4 and FunctionGemma conversations must use
constrained decoding disabled, as the Dart adapter already does. Enabling it
through the native C API fails conversation creation with a null handle and a
build-time-disabled diagnostic. Ordinary generation, thinking and best-effort
tool formatting remain available; automatic tool loops and strict structured
output remain unsupported. On macOS, `LiteRtLm.framework` carries its own
provider.

**Device qualification.** iOS 16.4 is the declared deployment floor, not a
tested one: the Swift package requires an iOS 16.4 app target, but nothing has
been run on iOS 16.4 or an iPad. On a device, Qwen3.5 0.8B int8 qualified on
the CPU at `0.20.1-3` on iPhone 16 Pro (iOS patch unrecorded), iPhone 17 Pro
(iOS 26.5.2) and iPhone SE 3 (iOS 18.4), and at `0.20.1-5` on iPhone SE 3
(iOS 26.3.1).
Gemma 4 E2B qualified on the CPU at `0.20.1-3` on the two Pro phones. With the
GPU requested, Qwen3.5 passed 17 of 17 functional cases on all four, with
placement unverified (`accelerator_evidence_missing`). Gemma 4 E2B failed GPU
engine creation on iPhone 16 Pro and 17 Pro at `0.20.1-3`; the `0.20.1-5`
rotation did not rerun it (NOT_RUN). Gemma 4 E2B was not run on iPhone SE 3
because its 2,098 MB app limit was below the model's 2.59 GB size.
LiteRT-LM `v0.20.2` includes the upstream Metal 31-buffer limit patch. The
owner reproduced the fix in a macOS source build using the native Metal
delegate. Packaged macOS builds use WebGPU on Metal. Gemma 4 E2B GPU on
physical iOS devices remains `NOT_RUN` at `v0.20.2`.
See the [owner qualification](https://github.com/leehack/litert-lm-native/blob/8e479bcf/docs/v0202_qualification.md).
Results and pins:
[llamadart#2871](https://github.com/leehack/llamadart/issues/2871); open rows:
[#2882](https://github.com/leehack/llamadart/issues/2882) and
[#1019](https://github.com/leehack/llamadart/issues/1019).

## Apple privacy manifest

Apps bound for the App Store should use this package for LiteRT-LM on iOS:
its iOS frameworks carry Apple privacy manifests for the
[required-reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
they reference, and the dylibs the core package's native-assets fallback
bundles carry none. `LiteRtLm` declares File Timestamp (`C617.1`, `3B52.1`)
and System Boot Time (`35F9.1`), and `CLiteRTLM` no API. If the embedded
LiteRT-LM frameworks in the built app have no `PrivacyInfo.xcprivacy`, or the
app uses the fallback, declare those two categories and reasons in the app's own
`PrivacyInfo.xcprivacy`. The reasons come from the runtime owner's audit
([litert-lm-native#65](https://github.com/leehack/litert-lm-native/issues/65))
and have not been verified with an App Store Connect upload. See
[Apple privacy manifest](https://llamadart.leehack.com/docs/platforms/apple-setup#apple-privacy-manifest).

## Fresh macOS builds

Keep Runner's deployment target at macOS 14.0 or newer. If SwiftPM reports
that `FlutterGeneratedPluginSwiftPackage` supports only 12.0, follow the
[Flutter 3.47.1 consumer bootstrap](https://llamadart.leehack.com/docs/platforms/apple-setup#fresh-macos-swiftpm-bootstrap)
before the first build. It updates only the ignored generated manifest and
builds with `--no-pub`; keep this package's platform requirements, native
URLs and checksums intact.
