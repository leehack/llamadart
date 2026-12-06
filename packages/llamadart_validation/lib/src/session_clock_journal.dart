/// Records the template renders of one chat-session request at a time, in
/// call order, as the K01 journal entries `validSessionClockCaseEvidence`
/// checks.
final class SessionClockJournal {
  List<Map<String, Object?>>? _renders;

  /// Starts the journal of a new request. Renders it starts before the next
  /// [open] or [close] are recorded in the returned list.
  List<Map<String, Object?>> open() => _renders = [];

  void close() => _renders = null;

  /// Runs a budget [render] at [now] and records its [prompt] in the journal
  /// of the request that started it. The entry is reserved before the render
  /// awaits, so a render that settles after the next request opened cannot
  /// land in that request's journal; until it settles, it has no prompt.
  Future<T> budget<T>(
    DateTime? now,
    Future<T> Function() render,
    String Function(T result) prompt,
  ) async {
    final entry = <String, Object?>{
      'kind': 'budget',
      'template_now': now?.toIso8601String(),
    };
    _renders?.add(entry);
    final result = await render();
    entry['prompt'] = prompt(result);
    return result;
  }

  /// Records a public `create` call at [now].
  void generation(DateTime? now) => _renders?.add({
    'kind': 'generation',
    'template_now': now?.toIso8601String(),
  });
}
