import 'dart:convert';
import 'dart:io';

/// A local HTTP server for model files, counting the requests per path.
final class ModelServer {
  ModelServer._(this._server);

  /// Starts a server for [files], keyed by path such as `/model.gguf`.
  static Future<ModelServer> start(Map<String, List<int>> files) async {
    final server = ModelServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    server._files.addAll(files);
    server._server.listen(server._handle);
    return server;
  }

  final HttpServer _server;
  final Map<String, List<int>> _files = <String, List<int>>{};

  /// Requests received per path.
  final Map<String, int> requests = <String, int>{};

  /// Paths whose requests from now on get `503 Service Unavailable`.
  final Set<String> failing = <String>{};

  /// Requests for a path wait for its gate before the server answers.
  final Map<String, Future<void>> gates = <String, Future<void>>{};

  /// Headers of every request received.
  final List<HttpHeaders> requestHeaders = <HttpHeaders>[];

  /// Paths that honor a request for the remaining bytes.
  final Set<String> resumable = <String>{};

  /// Pauses a full response after the specified number of bytes.
  final bodyGates = <String, (int, Future<void>)>{};

  /// Send one prematurely closed response with the given number of bytes.
  final shortBodies = <String, int>{};

  /// The URL of [path] on this server.
  Uri url(String path, {Map<String, String>? query}) => Uri(
    scheme: 'http',
    host: _server.address.host,
    port: _server.port,
    path: path,
    queryParameters: query,
  );

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    requests[path] = (requests[path] ?? 0) + 1;
    requestHeaders.add(request.headers);
    final fail = failing.contains(path);
    await gates[path];
    final body = _files[path];
    if (fail) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
    } else if (body == null) {
      request.response.statusCode = HttpStatus.notFound;
    } else {
      final short = shortBodies.remove(path);
      if (short != null) {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.add(
          ascii.encode(
            'HTTP/1.1 200 OK\r\n'
            'Content-Length: ${body.length}\r\n'
            'ETag: "${body.length}"\r\n'
            'Connection: close\r\n\r\n',
          ),
        );
        socket.add(body.sublist(0, short));
        await socket.flush();
        socket.destroy();
        return;
      }
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final match = resumable.contains(path) && range != null
          ? RegExp(r'^bytes=(\d+)-$').firstMatch(range)
          : null;
      final start = match == null ? 0 : int.parse(match[1]!);
      if (match != null) {
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${body.length - 1}/${body.length}',
        );
      }
      request.response.contentLength = body.length - start;
      request.response.headers.set(HttpHeaders.etagHeader, '"${body.length}"');
      final bodyGate = bodyGates[path];
      if (start == 0 && bodyGate != null) {
        final (offset, proceed) = bodyGate;
        request.response.bufferOutput = false;
        request.response.add(body.sublist(0, offset));
        await request.response.flush();
        await proceed;
        request.response.add(body.sublist(offset));
      } else {
        request.response.add(body.sublist(start));
      }
    }
    await request.response.close();
  }

  /// Changes the bytes served for [path].
  void replace(String path, List<int> bytes) => _files[path] = bytes;

  /// Stops the server.
  Future<void> close() => _server.close(force: true);
}
