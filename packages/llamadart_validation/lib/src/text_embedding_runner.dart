part of 'runner.dart';

extension _TextEmbeddingValidation on ValidationRunner {
  Future<Map<String, dynamic>> _textEmbeddingCase(String id) async {
    final adapter = engine;
    if (adapter is! PublicValidationEngine) {
      return {
        'status': 'NOT_RUN',
        'reason': 'text_embedding_adapter_unavailable',
      };
    }
    final diagnostics = await _checked(engine.diagnostics);
    if (!textEmbeddingPackApplies(profile, diagnostics, web: engine.isWeb)) {
      return {
        'status': 'NOT_RUN',
        'reason': 'text_embedding_profile_or_host_unqualified',
      };
    }
    final llama = adapter._engine;
    final queries = (textEmbeddingValidationFixture['queries'] as List)
        .cast<Map>();
    final documents = (textEmbeddingValidationFixture['documents'] as List)
        .cast<Map>();
    final queryText = queries.first['text'] as String;
    final documentText = documents.first['text'] as String;
    const embeddingGemma = LlamaEmbeddingProfile.embeddingGemma2;
    final raw = LlamaTextEmbedder(llama);
    final profiled = LlamaTextEmbedder(llama, profile: embeddingGemma);
    final query = LlamaEmbeddingText.query(queryText);
    final evidence = <String, dynamic>{};
    _partialCaseEvidence = evidence;
    Future<List<double>> single(
      LlamaTextEmbedder helper,
      LlamaEmbeddingText input,
    ) => _checked(() => helper.embed(input));

    switch (id) {
      case 'X01.raw_and_profile':
        final rawInputs = [
          LlamaEmbeddingText.prepared(queryText),
          LlamaEmbeddingText.prepared(documentText),
        ];
        Map<String, dynamic> getters(LlamaTextEmbedder helper) => {
          'same_engine': identical(helper.engine, llama),
          'profile': helper.profile.name,
          'dimensions': helper.dimensions,
          'normalize': helper.normalize,
        };
        evidence.addAll({
          'raw_getters': getters(raw),
          'profile_getters': getters(profiled),
          'engine_raw': [
            for (final input in rawInputs)
              await _checked(() => llama.embed(input.text)),
          ],
          'raw_single': [
            for (final input in rawInputs) await single(raw, input),
          ],
          'raw_batch': await _checked(() => raw.embedBatch(rawInputs)),
          'query': await single(profiled, query),
          'prepared': await single(
            profiled,
            LlamaEmbeddingText.prepared(
              'task: search result | query: $queryText',
            ),
          ),
        });
      case 'X02.matryoshka':
        final inputs = [
          for (final row in queries)
            LlamaEmbeddingText.query(row['text'] as String),
          for (final row in documents)
            LlamaEmbeddingText.document(
              row['text'] as String,
              title: row['title'] as String?,
            ),
        ];
        final trials = <Map<String, dynamic>>[];
        evidence['trials'] = trials;
        for (final width
            in (textEmbeddingValidationFixture['widths'] as List).cast<int>()) {
          final trial = <String, dynamic>{'width': width};
          trials.add(trial);
          for (final normalize in [true, false]) {
            final helper = LlamaTextEmbedder(
              llama,
              profile: embeddingGemma,
              dimensions: width,
              normalize: normalize,
            );
            final key = normalize ? 'normalized' : 'unnormalized';
            _operationPhase = 'text_embedding.${width}_$key';
            trial['${key}_single'] = [
              for (final input in inputs) await single(helper, input),
            ];
            trial['${key}_batch'] = await _checked(
              () => helper.embedBatch(inputs),
            );
          }
        }
      case 'X03.guards':
        Future<String?> refusal(FutureOr<Object> Function() attempt) async {
          try {
            await _checked(() async => attempt());
            return null;
          } on LlamaUnsupportedException catch (error) {
            return error.runtimeType.toString();
          }
        }
        evidence.addAll({
          'before': await single(profiled, query),
          'unknown_width': await refusal(
            () => LlamaTextEmbedder(
              llama,
              profile: embeddingGemma,
              dimensions: 100,
            ),
          ),
          'raw_width': await refusal(
            () => LlamaTextEmbedder(llama, dimensions: 768),
          ),
          'raw_query': await refusal(() => raw.embed(query)),
          'raw_document_batch': await refusal(
            () => raw.embedBatch([
              LlamaEmbeddingText.prepared(queryText),
              LlamaEmbeddingText.document(documentText),
            ]),
          ),
          'recovery': await single(profiled, query),
        });
    }
    return {
      ...evidence,
      'status':
          validTextEmbeddingCaseEvidence(
            id,
            evidence,
            profile,
            web: engine.isWeb,
            diagnostics: diagnostics,
          )
          ? 'PASS'
          : 'FAIL',
    };
  }
}
