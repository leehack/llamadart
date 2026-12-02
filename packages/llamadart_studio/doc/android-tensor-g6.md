# Verify the Studio Tensor G6 release APK

Studio builds the arm64 dispatch from Google's Maven AAR
`com.google.ai.edge.litert:litert-npu-runtime-google-tensor:2.4.1`.
Gradle verifies the AAR and copies the original dispatch ELF, `LICENSE`, and
`THIRD_PARTY_NOTICE.txt`. The license includes Apache-2.0 and the Caffe
binary redistribution notice. Android provides `libedgetpu_litert.so` and
`libedgetpu_util.so`. The model is downloaded separately from the
[pinned LiteRT Community model card][model] under Apache-2.0.

Studio enables Android extraction so the runtime can scan
`ApplicationInfo.nativeLibraryDir`. The release APK compresses native entries,
and Android extracts them on installation. Verify both archive size and
installed disk use when comparing builds. This procedure covers an ordinary
arm64 APK. Qualify any future split app-bundle distribution on its installed
splits.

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
completed TPU work and leaves CPU partition coverage unknown. Studio shows the
reply after the runtime confirms participation at the end of the turn. Repeat
after reload and cancellation. Run missing-dispatch and mismatched-device controls on
separately approved candidates and devices. Verify that the generic bundle
still offers CPU and GPU and that NPU is disabled for it.

[model]: https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/blob/2e12bfd869b2962984f97a1f2a26807316d534cc/README.md
