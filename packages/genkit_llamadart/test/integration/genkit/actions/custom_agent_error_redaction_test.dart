// ignore_for_file: experimental_member_use
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:dartastic_opentelemetry/dartastic_opentelemetry.dart' as otel;
import 'package:dartastic_opentelemetry/proto/collector/trace/v1/trace_service.pb.dart';
import 'package:genkit/experimental.dart';
import 'package:genkit/experimental_io.dart';
import 'package:genkit/genkit.dart';
import 'package:genkit/io.dart';
import 'package:genkit/src/o11y/direct_http_instrumentation.dart';
import 'package:genkit/src/o11y/instrumentation.dart' show resetInstrumentation;
import 'package:genkit/src/o11y/telemetry/span_data.dart';
import 'package:genkit/telemetry.dart';
import 'package:genkit_llamadart/experimental.dart';
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:genkit_otel/genkit_otel.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:schemantic/schemantic.dart';
import 'package:test/test.dart';

import '../../../core/runtime/test_support/fake_runtime.dart';

const _path = '/private/fixture/models/secret.gguf';
const _token = 'fixture-token-98765';
const _diagnostic = 'Failed loading $_path?token=$_token';

enum _Route { generate, embed, scorer, tool, prompt }

enum _Transport { http, sseHeader, sseQuery }

void main() {
  for (final route in _Route.values) {
    for (final unsupported in [true, false]) {
      if (unsupported && (route == _Route.tool || route == _Route.prompt)) {
        continue;
      }
      final status = switch (route) {
        _Route.tool => 'INTERNAL',
        _ when unsupported => 'UNIMPLEMENTED',
        _ => 'UNKNOWN',
      };
      for (final transport in _Transport.values) {
        final name =
            '${route.name}, unsupported=$unsupported, ${transport.name}';
        test('$name agent response', () async {
          final fixture = _setup(route, _error(route, unsupported));
          final output = await _serve(
            fixture.agent,
            transport,
            checkWire: true,
          );
          _expectError(output.error, status);
        });
        test('$name saved snapshot', () async {
          final fixture = _setup(route, _error(route, unsupported));
          final output = await _serve(fixture.agent, transport);
          final snapshot = await fixture.store.getSnapshot(
            snapshotId: output.snapshotId!,
          );
          _expectRedacted(jsonEncode(snapshot!.toJson()), 'saved snapshot');
          _expectError(snapshot.error, status);
        });
        test('$name snapshot HTTP', () async {
          final fixture = _setup(route, _error(route, unsupported));
          final router = GenkitRouter()
            ..addAgent(fixture.agent, path: '/agent');
          final output = await _serve(fixture.agent, transport, router: router);
          final result = await _request(router, '/agent/getSnapshot', {
            'snapshotId': output.snapshotId!,
          }, _Transport.http);
          _expectError(SessionSnapshot.fromJson(result).error, status);
        });
      }
    }
  }

  test('only nested tool error details carry the diagnostic hint', () async {
    const hint = 'LlamaDartErrorCause.exception';
    for (final route in [_Route.generate, _Route.tool]) {
      final fixture = _setup(route, _error(route, false));
      final output = await _serve(fixture.agent, _Transport.http);
      final snapshot = await fixture.store.getSnapshot(
        snapshotId: output.snapshotId!,
      );
      final expected = route == _Route.tool
          ? contains(hint)
          : isNot(contains(hint));
      for (final error in [output.error!, snapshot!.error!]) {
        expect(error.details, expected, reason: route.name);
        expect(error.message, isNot(contains(hint)), reason: route.name);
        _expectRedacted(jsonEncode(error.toJson()), route.name);
      }
    }
  });

  for (final unsupported in [true, false]) {
    test(
      'DirectHttpInstrumentation redacts agent spans (unsupported=$unsupported)',
      () async {
        final sink = _TelemetryCapture();
        resetInstrumentation();
        configureInstrumentation(
          DirectHttpInstrumentation(sink, captureLogs: false),
        );
        addTearDown(resetInstrumentation);
        await _traceAgentActions(unsupported);
        final spans = sink.spans
            .where((span) => span.endTimeUnixNano != 0)
            .toList();
        expect(
          spans.map((span) => span.attributes['genkit:type']),
          containsAll(['agent', 'agent-snapshot', 'model', 'embedder']),
        );
        for (final span in spans) {
          _expectRedacted(jsonEncode(encodeResourceSpans([span])), span.name);
        }
      },
    );

    for (final captureActionIO in [false, true]) {
      test(
        'GenAiInstrumentation redacts agent spans (unsupported=$unsupported, captureActionIO=$captureActionIO)',
        () async {
          await otel.OTel.reset();
          final collector = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          final traces = ExportTraceServiceRequest();
          collector.listen((request) async {
            final bytes = await request.fold<List<int>>(
              [],
              (all, part) => all..addAll(part),
            );
            if (request.uri.path == '/v1/traces') traces.mergeFromBuffer(bytes);
            request.response.headers.contentType = ContentType(
              'application',
              'x-protobuf',
            );
            await request.response.close();
          });
          resetInstrumentation();
          await otel.OTel.initialize(
            serviceName: 'genkit-agent-redaction-test',
            enableLogs: false,
            enableMetrics: false,
            detectPlatformResources: false,
            spanProcessor: otel.SimpleSpanProcessor(
              otel.OtlpHttpSpanExporter(
                otel.OtlpHttpExporterConfig(
                  endpoint: 'http://127.0.0.1:${collector.port}',
                ),
              ),
            ),
          );
          addTearDown(() async {
            resetInstrumentation();
            await otel.OTel.shutdown();
            await collector.close(force: true);
          });
          configureInstrumentation(
            GenAiInstrumentation(
              contentCapturingMode: ContentCapturingMode.noContent,
              captureActionIO: captureActionIO,
            ),
          );
          await _traceAgentActions(unsupported);
          await otel.OTel.tracerProvider().forceFlush();
          final spans = traces.resourceSpans
              .expand((resource) => resource.scopeSpans)
              .expand((scope) => scope.spans)
              .toList();
          expect(
            spans.map((span) => span.name),
            containsAll([
              'chat local',
              'llamadart/local',
              'generate',
              'runTurn-1',
            ]),
          );
          for (final span in spans) {
            _expectRedacted(jsonEncode(span.toProto3Json()), span.name);
          }
        },
      );
    }
  }

  test('bidi telemetry redacts failures in the inner model span', () async {
    final sink = _TelemetryCapture();
    resetInstrumentation();
    configureInstrumentation(
      DirectHttpInstrumentation(sink, captureLogs: false),
    );
    final runtime = FakeRuntime()
      ..capabilitySnapshot = const llama.LlamaEngineCapabilities(
        isSupported: true,
        runtime: llama.LlamaRuntime.llamaCpp,
        supportsMultiTurnChat: true,
      )
      ..createError = llama.LlamaInferenceException(_diagnostic);
    final plugin = LlamaDartBidiPlugin(
      models: const [
        LlamaModelDefinition(name: 'local', modelPath: '/unused.gguf'),
      ],
      runtimeFactory: () => runtime,
    );
    final ai = Genkit(plugins: [plugin], isDevEnv: false);
    addTearDown(() async {
      await plugin.dispose();
      await ai.shutdown();
      resetInstrumentation();
    });

    final session = await ai.generateBidi(model: 'llamadart-bidi/local');
    try {
      final failed = expectLater(
        session.stream.toList(),
        throwsA(
          isA<GenkitException>().having(
            (error) => error.status,
            'session status',
            StatusCode.dataLoss,
          ),
        ),
      );
      session.send('hello');
      await failed;
    } finally {
      await session.close();
    }
    final modelSpan = sink.spans.singleWhere(
      (span) =>
          span.endTimeUnixNano != 0 &&
          span.attributes['genkit:type'] == 'model',
    );
    expect(modelSpan.status.code, GenkitStatusCode.error);
    _expectRedacted(
      jsonEncode(encodeResourceSpans([modelSpan])),
      modelSpan.name,
    );
    expect(modelSpan.status.message, contains('UNKNOWN'));
  });

  group('typed action errors', () {
    void check<T extends llama.LlamaException>(
      T original, {
      void Function(T original, T caught)? checkGetters,
    }) {
      for (final route in [_Route.generate, _Route.embed]) {
        test('$T preserves typed catches from ${route.name}', () async {
          final fixture = _setup(route, original);
          try {
            await _invoke(fixture.ai, fixture.plugin, route);
          } on T catch (caught) {
            checkGetters?.call(original, caught);
            _expectRedacted(caught.toString(), '$T');
            if (original is llama.LlamaModelUnloadedException) {
              expect(caught, same(original));
              return;
            }
            expect(caught, isA<GenkitException>());
            final failure = caught as GenkitException;
            expect(failure.details, isNull);
            _expectRedacted(failure.message, '$T message');
            _expectRedacted(failure.cause.toString(), '$T cause');
            final cause = failure.cause;
            expect(cause, isA<LlamaDartErrorCause>());
            expect((cause as LlamaDartErrorCause).exception, same(original));
            return;
          }
          fail('Expected a $T');
        });
      }
    }

    check<llama.LlamaUnsupportedException>(_CustomUnsupported(_diagnostic));
    check<llama.LlamaModelException>(_CustomModel(_diagnostic));
    check<llama.LlamaGpuMemoryFitException>(
      llama.LlamaGpuMemoryFitException(
        _diagnostic,
        report: const llama.GpuMemoryFitReport(
          outcome: llama.GpuMemoryFitOutcome.skipped,
          reason: _diagnostic,
        ),
      ),
      checkGetters: (original, caught) =>
          expect(caught.report, same(original.report)),
    );
    check<llama.LlamaModelFormatException>(
      llama.LlamaModelFormatException(
        detected: llama.ModelFormat.gguf,
        declared: llama.ModelFormat.liteRtLm,
      ),
      checkGetters: (original, caught) {
        expect(caught.detected, original.detected);
        expect(caught.declared, original.declared);
      },
    );
    check<llama.LlamaArgumentException>(
      llama.LlamaArgumentException(
        _diagnostic,
        name: 'model',
        invalidValue: _path,
      ),
      checkGetters: (original, caught) {
        expect(caught.name, original.name);
        expect(caught.invalidValue, original.invalidValue);
      },
    );
    check<llama.LlamaContextException>(
      llama.LlamaContextException(_diagnostic),
    );
    check<llama.LlamaInferenceException>(
      llama.LlamaInferenceException(_diagnostic),
    );
    check<llama.LlamaEmbeddingInputTooLongException>(
      llama.LlamaEmbeddingInputTooLongException(
        _diagnostic,
        maxInputTokens: 8,
        actualTokens: 12,
      ),
      checkGetters: (original, caught) {
        expect(caught.maxInputTokens, original.maxInputTokens);
        expect(caught.actualTokens, original.actualTokens);
      },
    );
    check<llama.LlamaBackendInitializationException>(
      llama.LlamaBackendInitializationException(_diagnostic),
    );
    check<llama.LlamaStateException>(llama.LlamaStateException(_diagnostic));
    check<llama.LlamaModelUnloadedException>(
      llama.LlamaModelUnloadedException(),
    );
    check<llama.LlamaException>(_CustomRuntimeError(_diagnostic));
  });
}

llama.LlamaException _error(_Route route, bool unsupported) {
  if (unsupported) return llama.LlamaUnsupportedException(_diagnostic);
  return route == _Route.embed || route == _Route.tool
      ? llama.LlamaInferenceException(_diagnostic, _token)
      : llama.LlamaModelException(_diagnostic, _token);
}

({
  Genkit ai,
  LlamaDartPlugin plugin,
  Agent<dynamic> agent,
  InMemorySessionStore store,
})
_setup(_Route route, llama.LlamaException error) {
  final runtime = FakeRuntime();
  switch (route) {
    case _Route.generate:
    case _Route.prompt:
      runtime.createError = error;
    case _Route.embed:
      runtime.embedError = error;
    case _Route.scorer:
      runtime.initializeError = error;
    case _Route.tool:
      runtime.embedError = error;
      runtime.createChunks = [
        toolCallChunk(
          id: 'tool-1',
          name: 'lookup',
          arguments: '{"text":"hello"}',
        ),
      ];
  }
  final plugin = LlamaDartPlugin(
    models: const [
      LlamaModelDefinition(name: 'local', modelPath: '/unused.gguf'),
    ],
    runtimeFactory: () => runtime,
  );
  final ai = Genkit(plugins: [plugin], isDevEnv: false, promptDir: null);
  addTearDown(() async {
    await plugin.dispose();
    await ai.shutdown();
  });
  final store = InMemorySessionStore();
  final Agent<dynamic> agent;
  if (route == _Route.prompt) {
    ai.definePrompt(
      name: 'local-prompt',
      model: llamaDart.model('local'),
      system: 'Be brief.',
    );
    agent = ai.definePromptAgent(promptName: 'local-prompt', store: store);
  } else {
    agent = ai.defineCustomAgent(
      name: '${route.name}-agent',
      store: store,
      fn: (session, _) async {
        await session.run((input, _) async {
          await _invoke(ai, plugin, route);
          return TurnResult(finishReason: AgentFinishReason.stop);
        });
        return AgentResult(finishReason: session.lastTurnFinishReason);
      },
    );
  }
  return (ai: ai, plugin: plugin, agent: agent, store: store);
}

Future<void> _invoke(Genkit ai, LlamaDartPlugin plugin, _Route route) async {
  Future<void> embed(String text) async {
    await ai.embed(
      embedder: llamaDart.embedder('local'),
      document: DocumentData(content: [TextPart(text: text)]),
    );
  }

  switch (route) {
    case _Route.embed:
      await embed('hello');
    case _Route.scorer:
      await plugin.scorer('local')(
        LlamaDartScoringRequest(prompt: 'hello', topK: 1),
      );
    case _Route.generate:
    case _Route.tool:
      final tool = route == _Route.tool
          ? ai.defineTool<Map<String, dynamic>, String>(
              name: 'lookup',
              description: 'Look up text using the embedder.',
              inputSchema: SchemanticType.from(
                jsonSchema: {
                  'type': 'object',
                  'properties': {
                    'text': {'type': 'string'},
                  },
                  'required': ['text'],
                },
                parse: (value) => (value as Map).cast<String, dynamic>(),
              ),
              outputSchema: SchemanticType.string(),
              fn: (input, _) async {
                await embed(input['text'] as String);
                return ToolResult.response('result');
              },
            )
          : null;
      final response = await ai.generate(
        model: llamaDart.model('local'),
        prompt: 'hello',
        tools: [?tool],
      );
      if (response.finishReason == FinishReason.failed) {
        throw response.cause!;
      }
      fail('Expected a failed generation result');
    case _Route.prompt:
      throw StateError('Prompt agent invokes its registered model directly.');
  }
}

Future<AgentOutput> _serve(
  Agent<dynamic> agent,
  _Transport transport, {
  GenkitRouter? router,
  bool checkWire = false,
}) async {
  final result = await _request(
    router ?? (GenkitRouter()..addAgent(agent, path: '/agent')),
    '/agent',
    AgentInput(
      message: Message(
        role: Role.user,
        content: [TextPart(text: 'hi')],
      ),
    ).toJson(),
    transport,
    checkWire: checkWire,
  );
  final output = AgentOutput.fromJson(result);
  expect(output.finishReason, AgentFinishReason.failed);
  return output;
}

Future<Map<String, dynamic>> _request(
  GenkitRouter router,
  String path,
  Object input,
  _Transport transport, {
  bool checkWire = false,
}) async {
  final response = await router.handle(
    GenkitHttpRequest(
      method: 'POST',
      path: path,
      headers: {
        if (transport == _Transport.sseHeader) 'accept': 'text/event-stream',
      },
      queryParameters: {if (transport == _Transport.sseQuery) 'stream': 'true'},
      body: Stream.value(utf8.encode(jsonEncode({'data': input}))),
    ),
  );
  expect(response!.statusCode, 200);
  final body = await utf8.decodeStream(response.body);
  if (checkWire) _expectRedacted(body, path);
  if (transport == _Transport.http) {
    return (jsonDecode(body) as Map)['result'] as Map<String, dynamic>;
  }

  final frames = body.trim().split('\n\n');
  expect(frames, everyElement(startsWith('data: ')));
  for (final frame in frames.take(frames.length - 1)) {
    _expectRedacted(frame, 'SSE chunk');
  }
  return (jsonDecode(frames.last.substring('data: '.length)) as Map)['result']
      as Map<String, dynamic>;
}

Future<void> _traceAgentActions(bool unsupported) async {
  for (final route in [_Route.generate, _Route.embed]) {
    final fixture = _setup(route, _error(route, unsupported));
    final router = GenkitRouter()..addAgent(fixture.agent, path: '/agent');
    final output = await _serve(fixture.agent, _Transport.http, router: router);
    await _request(router, '/agent/getSnapshot', {
      'snapshotId': output.snapshotId!,
    }, _Transport.http);
  }
}

void _expectError(AgentErrorInfo? error, String status) {
  expect(error, isNotNull);
  _expectRedacted(jsonEncode(error!.toJson()), 'agent error');
  expect(error.status, status);
}

void _expectRedacted(String rendered, String location) {
  expect(rendered, isNot(contains(_path)), reason: location);
  expect(rendered, isNot(contains(_token)), reason: location);
}

class _TelemetryCapture implements TelemetrySink {
  final spans = <GenkitSpanData>[];

  @override
  void export(List<GenkitSpanData> spans) => this.spans.addAll(spans);

  @override
  void exportLogs(List<GenkitLogData> logs) {}

  @override
  void shutdown() {}
}

class _CustomUnsupported extends llama.LlamaUnsupportedException {
  _CustomUnsupported(super.message);
}

class _CustomModel extends llama.LlamaModelException {
  _CustomModel(super.message);
}

class _CustomRuntimeError extends llama.LlamaException {
  _CustomRuntimeError(super.message);
}
