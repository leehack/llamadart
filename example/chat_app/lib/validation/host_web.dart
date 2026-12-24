import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:http/http.dart' as http;
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:web/web.dart' as web;

import 'host.dart';
import 'locked_download.dart';

/// Creates the browser host, which exports its in-memory result journal.
ValidationHost createHost() => _WebHost();

@JS('__llamadartValidationLastRun')
external set _lastRun(JSObject value);

extension type _RunSnapshot._(JSObject _) implements JSObject {
  external factory _RunSnapshot({
    required String runId,
    required bool finished,
    required String journal,
  });
}

class _WebHost implements ValidationHost, ValidationJournalExport {
  String? _decisionHead;
  String? _decisionConfig;
  String? _projector;
  String? _runId;
  @override
  ValidationEngine createEngine(ValidationProfile profile) =>
      PublicValidationEngine(
        decisionHead: _decisionHead,
        decisionConfig: _decisionConfig,
        projector: _projector,
        // LiteRT-LM Web reads text history and tool declarations only
        // through the text-history backend; LlamaBackend() keeps single-turn
        // text.
        engineFactory: profile.isLiteRtWeb
            ? () => LlamaEngine(LlamaBackend.withTextHistory())
            : null,
      );
  final _lines = <String>[];
  http.Client? _client;
  @override
  void cancelPreparation() => _client?.close();
  @override
  String get outputLocation => 'Browser memory; export before closing the tab';

  @override
  Future<({String path, Map<String, dynamic> evidence})> prepare(
    ValidationProfile profile,
  ) async {
    if (profile.runtime == 'litert' && !profile.isLiteRtWeb) {
      throw UnsupportedError(
        'Use a LiteRT-LM Web profile with a browser-compatible model lock.',
      );
    }
    profile.requireRunnable(web: true);
    _decisionHead = null;
    _decisionConfig = null;
    _projector = null;
    final model = await _verify(profile.model);
    final projector = profile.chatProjector;
    final projectorEvidence = projector == null
        ? null
        : await _verify(projector);
    final decision = {
      for (final MapEntry(:key, :value) in profile.decisionArtifacts.entries)
        'decision_$key': await _verify(value as Map<String, dynamic>),
    };
    _decisionHead = profile.decisionArtifacts['head']?['url'] as String?;
    _decisionConfig = profile.decisionArtifacts['config']?['url'] as String?;
    _projector = projector?['url'] as String?;
    // The immutable URL retains the .gguf routing suffix. The bridge owns its
    // URL cache; report that second transfer separately from native file reuse.
    return (
      path: profile.model['url'] as String,
      evidence: {...model, ...decision, 'projector': ?projectorEvidence},
    );
  }

  Future<Map<String, dynamic>> _verify(Map<String, dynamic> lock) async {
    final watch = Stopwatch()..start();
    final client = _client = http.Client();
    final timer = Timer(const Duration(minutes: 5), client.close);
    try {
      await verifyLockedDownload(client, lock);
    } finally {
      timer.cancel();
      client.close();
      _client = null;
    }
    return {
      'sha256': lock['sha256'],
      'bytes': lock['bytes'],
      'verified': true,
      'total_ms': watch.elapsedMilliseconds,
      'bridge_transfer': 'immutable URL; bridge may transfer bytes again',
    };
  }

  @override
  Future<void> start(String runId) async {
    _lines.clear();
    _runId = runId;
    _lastRun = _RunSnapshot(runId: runId, finished: false, journal: '');
    web.console.log('LLAMADART_VALIDATION_RUN_START $runId'.toJS);
  }

  @override
  Future<void> emit(Map<String, dynamic> event) async {
    var line = jsonEncode(event);
    _lines.add(line);
    if (event['type'] == 'manifest' && line.length > 32768) {
      // Console event digests and the journal need the same fixture redaction.
      if (event['catalog'] case {
        'version': final int version,
        'fixtures': {
          'tool_result_media': {'images': final Map<String, dynamic> images},
        },
      } when version >= webGgufGenerationCatalogVersion) {
        line = jsonEncode({
          'type': 'manifest',
          'catalog': {
            'version': version,
            'fixtures': {
              'tool_result_media': {'images': images},
            },
          },
        });
      }
      if (line.length > 32768) return;
    }
    web.console.log('LLAMADART_VALIDATION $line'.toJS);
  }

  @override
  Future<ValidationReport> finish() async {
    final journal = _lines.join('\n');
    final runId = _runId!;
    _lastRun = _RunSnapshot(runId: runId, finished: true, journal: journal);
    web.console.log('LLAMADART_VALIDATION_RUN_END $runId'.toJS);
    return ValidationReport.parse(journal);
  }

  @override
  bool get hasJournal => _lines.isNotEmpty;

  @override
  Future<void> exportJournal() => export('events.jsonl', _lines.join('\n'));

  @override
  Future<void> export(String name, String text) async {
    final blob = web.Blob(
      [text.toJS].toJS,
      web.BlobPropertyBag(type: 'application/octet-stream'),
    );
    final url = web.URL.createObjectURL(blob);
    final anchor = web.document.createElement('a') as web.HTMLAnchorElement
      ..href = url
      ..download = name;
    anchor.click();
    Timer(const Duration(seconds: 1), () => web.URL.revokeObjectURL(url));
  }
}
