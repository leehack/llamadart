import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/src/image_capability_evidence.dart';
import 'package:llamadart_validation/src/image_catalog.dart';
import 'package:llamadart_validation/src/image_runner.dart';
import 'package:llamadart_validation/src/runtime_environment.dart';
import 'package:path/path.dart' as p;

Future<bool> _matches(File file, Map model) async =>
    file.existsSync() &&
    await file.length() == model['bytes'] &&
    (await sha256.bind(file.openRead()).first).toString() == model['sha256'];

/// The verified checkpoint: [supplied], or the cached copy, downloaded from
/// the locked URL when missing.
Future<String> _prepareModel(
  Map model,
  String? supplied,
  Directory cache,
) async {
  if (supplied != null) {
    if (!await _matches(File(supplied), model)) {
      throw const FormatException('Locked image model mismatch');
    }
    return supplied;
  }
  final target = File(
    p.join(cache.path, model['sha256'] as String, model['filename'] as String),
  );
  if (await _matches(target, model)) return target.path;
  final url = Uri.parse(model['url'] as String);
  if (url.scheme != 'https' ||
      url.host != 'huggingface.co' ||
      !url.path.contains('/resolve/${model['revision']}/')) {
    throw const FormatException('Image model URL is not an immutable lock');
  }
  target.parent.createSync(recursive: true);
  final partial = File('${target.path}.partial');
  final client = http.Client();
  try {
    final response = await client.send(http.Request('GET', url));
    if (response.statusCode != 200) {
      throw HttpException(
        'Image model download returned ${response.statusCode}',
      );
    }
    await response.stream.pipe(partial.openWrite());
  } finally {
    client.close();
  }
  if (!await _matches(partial, model)) {
    partial.deleteSync();
    throw const FormatException('Downloaded image model mismatch');
  }
  partial.renameSync(target.path);
  return target.path;
}

/// Runs a locked SDXS image profile; output is a diagnostic, never a
/// qualification.
Future<void> main(List<String> args) async {
  Directory? output;
  try {
    final options = parseOptions(args, {'profile', 'out', 'model', 'cache'});
    final id =
        options['profile'] ?? (throw ArgumentError('--profile required'));
    if (!RegExp(r'^[a-z][a-z0-9-]{0,63}$').hasMatch(id)) {
      throw ArgumentError('Invalid --profile');
    }
    requireValidationRuntimeEnvironment();
    final package = File.fromUri(Platform.script).parent.parent.path;
    final profile =
        jsonDecode(
              File(
                p.join(package, 'assets', 'image_profiles', '$id.json'),
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    if (profile['id'] != id || imageProfileCaseIds(profile).isEmpty) {
      throw ArgumentError('Profile selects no image capability case');
    }
    final out = Directory(
      options['out'] ?? (throw ArgumentError('--out required')),
    );
    if (out.existsSync()) throw StateError('Output must be a new directory');
    out.createSync(recursive: true);
    File(p.join(out.path, '.image-owner')).createSync(exclusive: true);
    output = out;
    final model = await _prepareModel(
      profile['model'] as Map,
      options['model'],
      Directory(
        options['cache'] ??
            p.join(
              Directory.current.path,
              '.dart_tool',
              'validation',
              'model-cache',
            ),
      ),
    );
    final result = await runImageValidation(
      PublicImageValidationAdapter(
        modelPath: model,
        backend: profile['backend'] as String,
      ),
      profile: profile,
      host: Abi.current().toString(),
      savePng: (index, png) =>
          File(p.join(out.path, 'image-$index.png')).writeAsBytes(png),
    );
    result.addAll({
      'os': Platform.operatingSystem,
      'dart': Platform.version,
      'accelerator_execution_verified': false,
    });
    final report = File(p.join(out.path, 'image-results.json'));
    await report.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(result)}\n',
    );
    stdout.writeln('Image report: ${report.path}');
    final pngs = <Uint8List>[];
    for (var index = 0; ; index++) {
      final png = File(p.join(out.path, 'image-$index.png'));
      if (!png.existsSync()) break;
      pngs.add(await png.readAsBytes());
    }
    final problems = verifyImageCapabilityJournal(
      jsonDecode(await report.readAsString()) as Map<String, Object?>,
      pngs: pngs,
    );
    for (final problem in problems) {
      stderr.writeln('Image capability evidence: $problem');
    }
    if (result['functional_pass'] != true || problems.isNotEmpty) {
      exitCode = 1;
    }
  } catch (error) {
    // Do not expose URLs or caller paths through raw native error strings.
    stderr.writeln('Image validation failed: ${error.runtimeType}');
    if (output != null && output.existsSync()) {
      await File(p.join(output.path, 'failure.json')).writeAsString(
        jsonEncode({'qualified': false, 'error_type': '${error.runtimeType}'}),
      );
    }
    exitCode = 1;
  }
}
