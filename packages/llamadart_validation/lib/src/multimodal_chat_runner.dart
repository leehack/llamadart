part of 'runner.dart';

/// Public-projector lifecycle operations needed by the user-media chat pack.
abstract interface class MultimodalChatValidationEngine {
  Future<Map<String, bool>> multimodalChatCapabilities();
  Future<void> unloadChatProjector();
  Future<void> reloadChatProjector({required bool bySource});
}

mixin _PublicMultimodalChatValidation
    implements MultimodalChatValidationEngine {
  LlamaEngine get _engine;
  String? get projector;

  @override
  Future<Map<String, bool>> multimodalChatCapabilities() async {
    final capabilities = await _engine.capabilities;
    return {
      'projector': _engine.hasMultimodalProjector,
      'supports_vision': await _engine.supportsVision,
      'supports_audio': await _engine.supportsAudio,
      'report_vision': capabilities.supportsVision,
      'report_audio': capabilities.supportsAudio,
    };
  }

  @override
  Future<void> unloadChatProjector() => _engine.unloadMultimodalProjector();

  @override
  Future<void> reloadChatProjector({required bool bySource}) => bySource
      ? _engine.loadMultimodalProjectorSource(ModelSource.parse(projector!))
      // ignore: deprecated_member_use
      : _engine.loadMultimodalProjector(projector!);
}

extension _MultimodalChatValidation on ValidationRunner {
  List<LlamaChatMessage> _userMediaRequest(String modality, [String? fixture]) {
    final prompt = multimodalChatPrompt(modality);
    if (fixture == null) {
      return [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt),
      ];
    }
    final bytes = modality == 'image'
        ? base64Decode(toolResultMediaImage(fixture)['png_base64'] as String)
        : multimodalChatAudio?[fixture];
    if (bytes == null ||
        sha256.convert(bytes).toString() !=
            multimodalChatHashes(modality)[fixture]) {
      throw StateError(
        'Multimodal chat $modality fixture $fixture hash mismatch',
      );
    }
    return [
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          LlamaTextContent(prompt),
          if (modality == 'image')
            LlamaImageContent(bytes: bytes)
          else
            LlamaAudioContent(bytes: bytes),
        ],
      ),
    ];
  }

  Future<Map<String, dynamic>> _multimodalChatTrial(
    String modality, [
    String? fixture,
  ]) async {
    _operationPhase = 'multimodal_chat.$modality.${fixture ?? 'control'}';
    final output = await _checked(
      () => engine.generate(
        multimodalChatPrompt(modality),
        profile,
        history: _userMediaRequest(modality, fixture),
      ),
    );
    return {
      'request': multimodalChatRequest(output.remove('messages')),
      ...output,
    };
  }

  Future<Map<String, dynamic>> _multimodalChatCase(String id) async {
    final Object adapter = engine;
    if (adapter is! MultimodalChatValidationEngine ||
        ((id == 'V02.audio' || id == 'V03.projector') &&
            multimodalChatAudio == null)) {
      return {
        'status': 'NOT_RUN',
        'reason':
            'The host did not provide public projector operations or the locked audio fixtures',
      };
    }
    final evidence = <String, dynamic>{
      'projector_sha256': profile.chatProjector!['sha256'],
    };
    _partialCaseEvidence = evidence;
    _operationPhase = 'multimodal_chat.capabilities';
    final capabilities = await _checked(adapter.multimodalChatCapabilities);
    if (id == 'V03.projector') {
      await _multimodalChatLifecycle(adapter, evidence, capabilities);
    } else {
      final modality = id == 'V01.image' ? 'image' : 'audio';
      evidence['capabilities'] = capabilities;
      evidence['control'] = await _multimodalChatTrial(modality);
      final trials = <Map<String, dynamic>>[];
      evidence['trials'] = trials;
      for (final fixture in multimodalChatHashes(modality).keys) {
        trials.add(await _multimodalChatTrial(modality, fixture));
      }
    }
    return _withDiagnostics({
      ...evidence,
      'status': validMultimodalChatEvidence(id, evidence, profile)
          ? 'PASS'
          : 'FAIL',
      'expected': id == 'V03.projector'
          ? 'Unload removes both modalities, public chat refuses each with a typed error, and either reload API restores media.'
          : 'The text-only control reports missing media and each attachment yields its own answer.',
    });
  }

  Future<void> _multimodalChatLifecycle(
    MultimodalChatValidationEngine operations,
    Map<String, dynamic> evidence,
    Map<String, bool> initialCapabilities,
  ) async {
    final capabilities = {'initial': initialCapabilities};
    evidence['capabilities'] = capabilities;
    _operationPhase = 'multimodal_chat.unload';
    await _checked(operations.unloadChatProjector);
    capabilities['unloaded'] = await _checked(
      operations.multimodalChatCapabilities,
    );

    final refusals = <String, Map<String, dynamic>>{};
    evidence['refusals'] = refusals;
    for (final modality in multimodalChatModalities) {
      _operationPhase = 'multimodal_chat.refuse_$modality';
      final request = _userMediaRequest(
        modality,
        multimodalChatHashes(modality).keys.first,
      );
      final refusal = <String, dynamic>{
        'request': multimodalChatRequest(
          request.map((message) => message.toJson()).toList(),
        ),
      };
      refusals[modality] = refusal;
      try {
        await _checked(
          () => engine.generate(
            multimodalChatPrompt(modality),
            profile,
            history: request,
          ),
        );
      } on LlamaUnsupportedException catch (error) {
        refusal['error_type'] = 'LlamaUnsupportedException';
        refusal['message'] = error.message;
      }
    }
    _operationPhase = 'multimodal_chat.reload_source';
    await _checked(() => operations.reloadChatProjector(bySource: true));
    capabilities['source_reloaded'] = await _checked(
      operations.multimodalChatCapabilities,
    );
    _operationPhase = 'multimodal_chat.unload_source';
    await _checked(operations.unloadChatProjector);
    capabilities['source_unloaded'] = await _checked(
      operations.multimodalChatCapabilities,
    );
    _operationPhase = 'multimodal_chat.reload_path';
    await _checked(() => operations.reloadChatProjector(bySource: false));
    capabilities['path_reloaded'] = await _checked(
      operations.multimodalChatCapabilities,
    );
    evidence['recovery'] = await _multimodalChatTrial(
      'image',
      multimodalChatHashes('image').keys.first,
    );
  }
}
