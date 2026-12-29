import 'dart:io';

/// Serves a generated file on the host at a fixed pace, with ranges and an
/// ETag: `dart paced_server.dart <port> <MiB> <KiB per second>`.
Future<void> main(List<String> args) async {
  final length = int.parse(args[1]) << 20;
  final rate = int.parse(args[2]);
  final chunk = List<int>.filled(64 * 1024, 7);
  final pause = Duration(microseconds: 64 * 1000000 ~/ rate);
  final server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    int.parse(args[0]),
  );
  await for (final request in server) {
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final start = range == null
        ? 0
        : int.parse(RegExp(r'\d+').firstMatch(range)![0]!);
    stdout.writeln('${DateTime.now().toIso8601String()} range=$range');
    final response = request.response
      ..bufferOutput = false
      ..contentLength = length - start
      ..headers.set(HttpHeaders.etagHeader, '"paced"');
    if (range != null) {
      response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${length - 1}/$length',
        );
    }
    () async {
      try {
        for (var sent = start; sent < length; sent += chunk.length) {
          final left = length - sent;
          response.add(left < chunk.length ? chunk.sublist(0, left) : chunk);
          await response.flush();
          await Future<void>.delayed(pause);
        }
        await response.close();
      } on Object {
        stdout.writeln('client left');
      }
    }();
  }
}
