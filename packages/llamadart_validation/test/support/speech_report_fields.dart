import 'package:test/test.dart';

void expectSpeechReportFields(
  Map<dynamic, dynamic> evidence,
  String schema, {
  bool exact = false,
}) {
  final fields = schema.split(' ').where((field) => field.isNotEmpty);
  if (exact) {
    expect(evidence.keys, unorderedEquals(fields));
  } else {
    expect(fields, containsAll(evidence.keys));
  }
}
