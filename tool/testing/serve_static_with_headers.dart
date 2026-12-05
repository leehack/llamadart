import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const _usage = '''
usage: serve_static_with_headers.dart [-h] [--port PORT] --directory DIRECTORY
                                      [--coep {credentialless,require-corp}]
                                      [--cors-origin CORS_ORIGIN]''';

Future<void> main(List<String> args) async {
  final options = readWebOptions(
    args,
    'serve_static_with_headers.dart',
    _usage,
    '''
options:
  -h, --help            show this help message and exit
  --port PORT
  --directory DIRECTORY
  --coep {credentialless,require-corp}
  --cors-origin CORS_ORIGIN''',
    names: ['port', 'directory', 'coep', 'cors-origin'],
    required: ['directory'],
    choices: {
      'coep': ['credentialless', 'require-corp'],
    },
    integers: {'port'},
  );
  if (options == null) return;
  try {
    await bindCoiServer(
      port: int.parse(options['port'] ?? '7357'),
      coep: options['coep'] ?? 'credentialless',
      corsOrigin: options['cors-origin'],
      handler: (request) =>
          serveDirectory(request, Directory(options['directory']!)),
      log: stderr.writeln,
    );
  } on SocketException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } on ArgumentError catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

/// Starts a loopback HTTP server with consistent isolation headers.
Future<HttpServer> bindCoiServer({
  required int port,
  required Future<void> Function(HttpRequest) handler,
  String coep = 'credentialless',
  String? corsOrigin,
  void Function(String)? log,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  server.defaultResponseHeaders
    ..clear()
    ..set('Cross-Origin-Opener-Policy', 'same-origin')
    ..set('Cross-Origin-Embedder-Policy', coep)
    ..set('Cross-Origin-Resource-Policy', 'cross-origin');
  if (corsOrigin != null && corsOrigin.isNotEmpty) {
    server.defaultResponseHeaders.set(
      'Access-Control-Allow-Origin',
      corsOrigin,
    );
  }
  server.listen((request) async {
    final response = request.response;
    response.persistentConnection = false;
    response.headers.date = DateTime.now();
    try {
      if (request.method == 'GET' || request.method == 'HEAD') {
        await handler(request);
      } else {
        await sendWebError(
          request,
          501,
          "Unsupported method ('${request.method}')",
        );
      }
    } on HttpException {
      // A cancelled model fetch can close its socket during a write.
    } on SocketException {
      // A cancelled model fetch can reset its socket during a write.
    } finally {
      await response.close();
      log?.call('${request.method} ${request.uri} ${response.statusCode}');
    }
  });
  return server;
}

/// Serves the requested path relative to [root].
Future<void> serveDirectory(HttpRequest request, Directory root) async {
  final segments = [
    for (final segment in request.uri.pathSegments)
      if (segment.isNotEmpty &&
          segment != '.' &&
          segment != '..' &&
          p.basename(segment) == segment)
        segment,
  ];
  final path = p.joinAll([root.path, ...segments]);
  if (await Directory(path).exists()) {
    if (!request.uri.path.endsWith('/')) {
      request.response
        ..statusCode = HttpStatus.movedPermanently
        ..headers.set(
          HttpHeaders.locationHeader,
          request.uri.replace(path: '${request.uri.path}/').toString(),
        )
        ..contentLength = 0;
      return;
    }
    for (final name in ['index.html', 'index.htm']) {
      final index = File(p.join(path, name));
      if (await index.exists()) {
        await serveStaticFile(request, index, allowRange: false);
        return;
      }
    }
    await _listDirectory(request, Directory(path));
    return;
  }
  await serveStaticFile(request, File(path));
}

/// Streams a complete file or a single byte range with Python server semantics.
Future<void> serveStaticFile(
  HttpRequest request,
  File file, {
  bool allowRange = true,
}) async {
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file) {
    await sendWebError(request, 404, 'File not found');
    return;
  }
  final response = request.response;
  final headers = response.headers;
  final requestRange = request.headers[HttpHeaders.rangeHeader]?.first;
  final range = allowRange ? parseStaticRange(requestRange, stat.size) : null;
  if (allowRange) headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
  final (start, end) = range ?? (0, stat.size);
  if (start < 0) {
    response
      ..statusCode = HttpStatus.requestedRangeNotSatisfiable
      ..contentLength = 0;
    headers.set(HttpHeaders.contentRangeHeader, 'bytes */${stat.size}');
    return;
  }
  if (!allowRange &&
      request.headers[HttpHeaders.ifNoneMatchHeader] == null &&
      _unmodified(request, stat.modified)) {
    response
      ..statusCode = HttpStatus.notModified
      ..contentLength = 0;
    return;
  }
  if (range != null) {
    response.statusCode = HttpStatus.partialContent;
    headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-${end - 1}/${stat.size}',
    );
  }
  headers.set(HttpHeaders.contentTypeHeader, _contentType(file.path));
  headers.set(HttpHeaders.lastModifiedHeader, HttpDate.format(stat.modified));
  response.contentLength = end - start;
  if (request.method != 'HEAD' && end > start) {
    await response.addStream(file.openRead(start, end));
  }
}

bool _unmodified(HttpRequest request, DateTime modified) {
  final date = request.headers.value(HttpHeaders.ifModifiedSinceHeader);
  if (date == null) return false;
  try {
    return modified.millisecondsSinceEpoch ~/ 1000 <=
        HttpDate.parse(date).millisecondsSinceEpoch ~/ 1000;
  } on HttpException {
    return false;
  } on FormatException {
    return false;
  }
}

/// Returns an exclusive-end byte range, null for an ignored header, or
/// (-1, -1) for an unsatisfiable range.
(int, int)? parseStaticRange(String? header, int size) {
  if (header == null || !header.startsWith('bytes=') || header.contains(',')) {
    return null;
  }
  final separator = header.indexOf('-', 6);
  if (separator < 0) return null;
  final startText = header.substring(6, separator);
  final endText = header.substring(separator + 1);
  BigInt? parse(String value) => RegExp(r'^[+-]?[0-9]+$').hasMatch(value.trim())
      ? BigInt.tryParse(value.trim())
      : null;
  final length = BigInt.from(size);
  if (startText.isEmpty) {
    final count = parse(endText);
    if (count == null) return null;
    if (count <= BigInt.zero || size == 0) return (-1, -1);
    return (count >= length ? 0 : (length - count).toInt(), size);
  }
  final start = parse(startText);
  final last = BigInt.from(size - 1);
  final end = endText.isEmpty ? last : parse(endText);
  if (start == null || end == null) return null;
  if (start < BigInt.zero || start >= length || end < start) return (-1, -1);
  return (start.toInt(), end >= last ? size : end.toInt() + 1);
}

String _contentType(String path) => switch (p.extension(path).toLowerCase()) {
  '.html' || '.htm' => 'text/html',
  '.js' || '.mjs' => 'text/javascript',
  '.css' => 'text/css',
  '.json' || '.map' => 'application/json',
  '.wasm' => 'application/wasm',
  '.png' => 'image/png',
  '.svg' => 'image/svg+xml',
  '.jpg' || '.jpeg' => 'image/jpeg',
  '.gif' => 'image/gif',
  '.webp' => 'image/webp',
  '.ico' => 'image/vnd.microsoft.icon',
  '.woff' => 'font/woff',
  '.woff2' => 'font/woff2',
  '.ttf' => 'font/ttf',
  '.otf' => 'font/otf',
  '.wav' => 'audio/x-wav',
  '.mp3' => 'audio/mpeg',
  '.ogg' => 'audio/ogg',
  '.mp4' => 'video/mp4',
  '.txt' => 'text/plain',
  '.gz' => 'application/gzip',
  '.zip' => 'application/zip',
  _ => 'application/octet-stream',
};

const _htmlEscape = HtmlEscape(HtmlEscapeMode.element);

Future<void> _listDirectory(HttpRequest request, Directory directory) async {
  final List<FileSystemEntity> entries;
  try {
    entries = await directory.list(followLinks: false).toList();
  } on FileSystemException {
    await sendWebError(request, 404, 'No permission to list directory');
    return;
  }
  entries.sort(
    (a, b) => p
        .basename(a.path)
        .toLowerCase()
        .compareTo(p.basename(b.path).toLowerCase()),
  );
  final title =
      'Directory listing for ${_htmlEscape.convert(request.uri.path)}';
  final lines = [
    '<!DOCTYPE HTML>',
    '<html lang="en">',
    '<head>',
    '<meta charset="utf-8">',
    '<style type="text/css">\n:root {\ncolor-scheme: light dark;\n}\n</style>',
    '<title>$title</title>\n</head>',
    '<body>\n<h1>$title</h1>',
    '<hr>\n<ul>',
  ];
  for (final entry in entries) {
    final name = p.basename(entry.path);
    final suffix = await Directory(entry.path).exists() ? '/' : '';
    final label = _htmlEscape.convert('$name${entry is Link ? '@' : suffix}');
    lines.add(
      '<li><a href="${Uri.encodeComponent(name)}$suffix">$label</a></li>',
    );
  }
  lines.add('</ul>\n<hr>\n</body>\n</html>\n');
  await sendWebBytes(
    request,
    utf8.encode(lines.join('\n')),
    'text/html; charset=utf-8',
  );
}

/// Writes a fixed byte response, with HEAD semantics.
Future<void> sendWebBytes(
  HttpRequest request,
  List<int> bytes,
  String type,
) async {
  request.response
    ..headers.set(HttpHeaders.contentTypeHeader, type)
    ..contentLength = bytes.length;
  if (request.method != 'HEAD') request.response.add(bytes);
}

/// Reports a static server error without exposing local filesystem paths.
Future<void> sendWebError(HttpRequest request, int code, String message) async {
  request.response
    ..statusCode = code
    ..reasonPhrase = message;
  final explanation = code == 404
      ? 'Nothing matches the given URI'
      : 'Server does not support this operation';
  await sendWebBytes(
    request,
    utf8.encode('''
<!DOCTYPE HTML>
<html lang="en">
    <head>
        <meta charset="utf-8">
        <style type="text/css">
            :root {
                color-scheme: light dark;
            }
        </style>
        <title>Error response</title>
    </head>
    <body>
        <h1>Error response</h1>
        <p>Error code: $code</p>
        <p>Message: ${_htmlEscape.convert(message)}.</p>
        <p>Error code explanation: $code - $explanation.</p>
    </body>
</html>
'''),
    'text/html;charset=utf-8',
  );
}

/// Parses the value options used by the two local Web drivers.
Map<String, String>? readWebOptions(
  List<String> args,
  String program,
  String usage,
  String help, {
  required List<String> names,
  required List<String> required,
  Map<String, List<String>> choices = const {},
  Set<String> integers = const {},
}) {
  Map<String, String>? reject(String message) {
    stderr.writeln('$usage\n$program: error: $message');
    exitCode = 2;
    return null;
  }

  final options = <String, String>{};
  final unknown = <String>[];
  for (var i = 0; i < args.length; i++) {
    final argument = args[i];
    if (argument == '--help' || argument == '-h') {
      stdout.writeln('$usage\n\n$help');
      return null;
    }
    final equal = argument.indexOf('=');
    final flag = equal < 0 ? argument : argument.substring(0, equal);
    final matches = [
      for (final name in names)
        if ('--$name'.startsWith(flag) &&
            flag.startsWith('--') &&
            flag.length > 2)
          name,
    ];
    if (matches.length > 1) {
      return reject(
        'ambiguous option: $flag could match ${matches.map((name) => '--$name').join(', ')}',
      );
    }
    if (matches.isEmpty) {
      unknown.add(argument);
      continue;
    }
    final name = matches.single;
    final value = equal >= 0
        ? argument.substring(equal + 1)
        : i + 1 < args.length && !args[i + 1].startsWith('--')
        ? args[++i]
        : null;
    if (value == null) return reject('argument --$name: expected one argument');
    final allowed = choices[name];
    if (allowed != null && !allowed.contains(value)) {
      return reject(
        "argument --$name: invalid choice: '$value' (choose from ${allowed.map((value) => "'$value'").join(', ')})",
      );
    }
    if (integers.contains(name) && int.tryParse(value) == null) {
      return reject("argument --$name: invalid int value: '$value'");
    }
    options[name] = value;
  }
  final missing = required.where((name) => !options.containsKey(name));
  if (missing.isNotEmpty) {
    return reject(
      'the following arguments are required: ${missing.map((name) => '--$name').join(', ')}',
    );
  }
  if (unknown.isNotEmpty) {
    return reject('unrecognized arguments: ${unknown.join(' ')}');
  }
  return options;
}
