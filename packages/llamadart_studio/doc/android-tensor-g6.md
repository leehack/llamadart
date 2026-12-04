# Verify Studio Android NPU delivery

Studio builds the arm64 dispatch from Google's Maven AAR
`com.google.ai.edge.litert:litert-npu-runtime-google-tensor:2.4.1`.
Gradle verifies the AAR and copies the original dispatch ELF, `LICENSE`, and
`THIRD_PARTY_NOTICE.txt`. Review both files for redistribution. They include
Apache-2.0, the Caffe binary redistribution notice and third-party license
text, including GPL-2.0 text. Android provides `libedgetpu_litert.so` and
`libedgetpu_util.so`. The model is downloaded separately from the
[pinned LiteRT Community model card][model] under Apache-2.0.

Studio enables Android extraction so the runtime can scan
`ApplicationInfo.nativeLibraryDir`. The release APK compresses native entries,
and Android extracts them on installation. Verify both archive size and
installed disk use when comparing builds. The default arm64 APK bundles the Tensor kit. Use the
[app bundle procedure](#device-targeted-app-bundle) for install-time splits.

From `packages/llamadart_studio`, use the Flutter SDK in `.flutter-version`,
JDK 17 or later and the normal Studio release signing configuration described
in [Android release acceptance](android-release-acceptance.md).

```sh
flutter build apk --release --target-platform android-arm64
apk=build/app/outputs/flutter-apk/app-release.apk
python3 tool/verify_android_tensor_dispatch.py "$apk"
build_tools="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}/build-tools/36.1.0"
"$build_tools/apksigner" verify --print-certs "$apk"
"$build_tools/aapt2" dump xmltree "$apk" --file AndroidManifest.xml
shasum -a 256 "$apk"
```

Confirm `extractNativeLibs=true` and both `uses-native-library` entries are
optional. The APK verifier checks exact dispatch and notice digests, AArch64,
16 KiB load segments and exclusion of the compiler and vendor libraries.
Verify the APK certificate against the expected Studio release certificate
before installing on the qualification device.

With the Android SDK configured, run `flutter pub get` from Studio and
`gradle :app:testDebugUnitTest` from `android/` using the Gradle version in
`gradle/wrapper/gradle-wrapper.properties`. These JVM tests use the staged
dispatch bytes and simulate the Android host and system library loader.

After device approval, run the following on the Pixel 11 Pro XL with the
placement ABI 1 runtime (`litert-lm-native` `v0.20.0-1` and
[#2473](https://github.com/leehack/llamadart/pull/2473)).

```sh
adb -s "$XL_SERIAL" shell getprop ro.soc.model
adb -s "$XL_SERIAL" shell getprop ro.build.fingerprint
adb -s "$XL_SERIAL" shell getprop ro.build.version.sdk
adb -s "$XL_SERIAL" install -r "$apk"
adb -s "$XL_SERIAL" shell pm path dev.llamadart.studio
adb -s "$XL_SERIAL" logcat -v threadtime --pid="$(adb -s "$XL_SERIAL" shell pidof dev.llamadart.studio)"
```

Open Studio before capturing the process log. Keep the installed app and data
if a certificate mismatch prevents an update. Record the app UID, APK digest,
firmware, dispatched library digest and verified model digest. In Model Hub,
choose **Gemma 4 E2B for Tensor G6**, download it, and send a greeting followed
by `What is 2 + 2? Reply with just the number.` Capture successful vendor-call
deltas correlated to each Studio turn and the owner placement evidence. Zero
completed calls or unknown placement fails qualification. Read the latest-turn
placement in the Inspector's Hardware tab. **TPU participated** confirms some
completed TPU work and leaves CPU partition coverage unknown. Studio streams
text after the runtime observes participation with turn-progress ABI 1.
Otherwise the reply appears after terminal verification. The Tensor model
supports automatic tool calling. With **Tools** on, ask “What time is it?”
and verify that the tool card completes, the answer uses the result, and
Inspector → Hardware reports **TPU participated** after the final round.
Repeat the tool turn after reload and test that a new turn works after stopping
a tool round.

**Think** is off by default. Turn it on to see reasoning in the Thought process
panel. Reasoning counts toward **Max Completion Tokens**. The Tensor bundle
cannot cap reasoning separately. If generation reaches its limit during
reasoning, Studio keeps the partial reasoning and shows a notice on the turn.
Raise **Max Completion Tokens** or turn **Think** off before regenerating.

On the Tensor device, ask `Calculate 28 times 17` with **Think** on and check
for reasoning and a clean answer. Set **Max Completion Tokens** to 128 and
verify that a reply cut off during reasoning shows the partial reasoning and
the limit notice. Repeat the tool turn with **Think** on, then switch it off and
verify a follow-up with no reasoning. Check **TPU participated** after each
completed turn.

JSON Schema and required tool choice need a compatible CPU or GPU model. Run
missing-dispatch and mismatched-device controls on separately approved
candidates and devices.
Verify that the generic bundle still offers CPU and GPU and that NPU is
disabled for it.

## Device-targeted app bundle

From the Studio package, use its pinned Flutter SDK and the documented release
signing configuration. Build the app bundle with device targeting enabled.

```sh
ORG_GRADLE_PROJECT_studioPlayFeatureDelivery=true \
  flutter build appbundle --release --target-platform android-arm64
```

The base APK enables native extraction and declares the optional firmware
libraries. The Tensor feature is conditional on `Google_Tensor_G6` and API
37+. The MediaTek feature is conditional on `Mediatek_MT6989` and API 31+.
Each feature packages only its pinned Google Maven 2.4.1 arm64 dispatcher
and its unmodified notices. The `other` group receives the base. The actual
Studio build still requires a supported SoC, app-visible firmware libraries,
and a matching dispatcher discovered beside the LiteRT-LM runtime.

Verify a locally generated APK set with bundletool 1.18.3 and Android
build-tools 36.1.0. Provide an arm64 device-spec JSON and repeat for
`Google_Tensor_G6` at API 37, `Mediatek_MT6989` at API 36, and `other` at
the negative-control API.

```sh
aab=build/app/outputs/bundle/release/app-release.aab
java -jar "$BUNDLETOOL" validate --bundle="$aab"
java -jar "$BUNDLETOOL" build-apks --bundle="$aab" --output=studio.apks \
  --device-spec="$DEVICE_SPEC" --local-testing --overwrite
python3 tool/verify_android_npu_bundle.py --bundle="$aab" --bundletool="$BUNDLETOOL" \
  --apks=studio.apks --aapt2="$AAPT2" --device-spec="$DEVICE_SPEC" --device-group="$GROUP"
```

The verifier checks the base extraction flag, separate vendor payloads,
AArch64 16 KiB load-segment alignment, exact dispatch and notice digests,
exclusion of compiler plugins and bundled firmware, and group-specific
APK selection. Use the debug signing override from the release acceptance
guide only for local qualification. Play Console internal-track
qualification still requires the release signing setup, a Play-served
install with automatic group assignment, and an upgrade from the
standalone APK.

## Tensor redistribution review

Run the Gradle archive check from `android/` with the Studio Flutter SDK and
release signing configuration. It builds the ordinary APK and, in the second
invocation, the Play AAB. It verifies the exact hashes of both notices in the
ordinary APK assets and the AAB's `google_tensor_runtime` feature assets.

```sh
gradle :app:verifyReleaseTensorNotices -Ptarget-platform=android-arm64
gradle :app:verifyReleaseTensorNotices -Ptarget-platform=android-arm64 -PstudioPlayFeatureDelivery=true
```

For the maintainer review in [#2451][tensor-qualification], record the APK and
AAB digests, the notice verification results, review of both notice files and
the [pinned model card][model], and the result of the Play delivery review.

## Qualcomm Hexagon HTP

Ordinary arm64 Studio APKs and the base of the device-targeted arm64 app
bundle include the pinned llama.cpp Hexagon sidecar. The native-assets hook
provides the paired host libraries and Gradle adds the DSP skeletons,
`hexagon-assets.json`, and `HEXAGON-NOTICES.txt` under `assets/hexagon/`.
The app declares the firmware's `libcdsprpc.so` as optional and extracts the
assets to private storage before probing HTP. The installed firmware, DSP
skeletons, and runtime must pass the probe before Studio enables GGUF NPU.

After building the standalone arm64 APK above, verify the manifest,
payload digests, and optional FastRPC declaration:

```sh
python3 tool/verify_android_hexagon_assets.py "$apk" --aapt2 "$build_tools/aapt2"
```

The app-bundle verifier also checks the paired Hexagon payload in the base
module. For device qualification, use a Galaxy S24 (SM8650/v75) or S25 Ultra
(SM8750/v79) and a signed Studio build. Record the APK digest, firmware,
sidecar and model digests. In Model Hub, check the **Recommended · Hexagon
NPU** badge on **Qwen3 0.6B (Q4_0)**, load it, and confirm **NPU · Hexagon
(HTP0)** in the Inspector. Check generation, a JSON-schema-constrained turn,
a tool-call turn, and reloads between CPU and NPU. Open **Hexagon notices**.
On a non-Qualcomm control, verify a GGUF disables NPU and exposes the reason.
Also verify the Tensor G6 flow on a supported Tensor device. Use cooperative
engine disposal during teardown. Forced-exit qualification remains open in
[#2553](https://github.com/leehack/llamadart/issues/2553).

## MediaTek model import

Obtain the [pinned publisher file][mediatek-model] under its access terms
and choose it using Studio's custom model file picker. Studio copies the
1,032,830,976-byte file to private storage and verifies SHA-256
`10b10bb55851448c54840d3730650f6242245828a904d0baa2255ec5c0e8ff89`
before admitting it for MT6989 text chat at up to 1,280 tokens of context.
Studio uses the device's public Neuron libraries. On the Galaxy Tab S10+,
Studio reported NPU participation and returned empty answers for the tested
prompts. Semantic qualification remains open in [#2455][mediatek-qualification].
See the [device evidence matrix][tested-devices].

[model]: https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/blob/2e12bfd869b2962984f97a1f2a26807316d534cc/README.md
[mediatek-model]: https://huggingface.co/litert-community/Gemma3-1B-IT/blob/a9bd85643f05cdb1e5cd5af7ba4e74b0e8210ca0/Gemma3-1B-IT_q4_ekv1280_mt6989.litertlm
[tested-devices]: ../../../website/docs/platforms/support-matrix.md#android-npu-tested-devices
[mediatek-qualification]: https://github.com/leehack/llamadart/issues/2455

[tensor-qualification]: https://github.com/leehack/llamadart/issues/2451
