import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Hybrid-isolate model server for `model_load_cancellation_e2e_test.dart`.
///
/// A model URL with `?cancel=<name>&hold=<mode>` has one response held back so
/// the test can cancel while it is in flight: `head` holds the first HEAD,
/// `body` the first range GET after it sent part of its body, and `second`
/// the second range GET. The `bytes=0-0` size probe is never held. Held
/// responses own a detached socket, so a client abort shows up as that socket
/// closing. `/hold-mark`, `/hold-release` and `/hold-events` let the page put
/// marks in the event timeline, release a held response and read the timeline.
///
/// The model file path comes from LLAMADART_WEB_LOAD_CANCEL_MODEL; the first
/// message sent back is the server port. `channel` is untyped because `package:stream_channel` is not
/// a dependency of this package.
Future<void> hybridMain(dynamic channel, Object? message) async {
  final model = await File(
    Platform.environment['LLAMADART_WEB_LOAD_CANCEL_MODEL']!,
  ).readAsBytes();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final holds = _Holds(model);
  // A cancelled client resets its sockets, which must never end the server.
  runZonedGuarded(
    () => server.listen((request) => unawaited(holds.handle(request))),
    (_, _) {},
  );
  channel.sink.add(server.port);
  await channel.stream.drain<void>();
  await server.close(force: true);
  holds.closeSockets();
}

const _cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
  'Access-Control-Allow-Headers': 'range',
  'Access-Control-Expose-Headers':
      'Content-Length, Content-Range, Accept-Ranges',
};

class _HoldState {
  _HoldState(this.mode);

  final String? mode;
  int gets = 0;
  bool held = false;
  void Function()? release;
}

class _Holds {
  _Holds(this.model);

  final Uint8List model;
  final List<Map<String, Object?>> events = [];
  final Map<String, _HoldState> _states = {};
  final List<Socket> _sockets = [];

  void closeSockets() {
    for (final socket in _sockets) {
      socket.destroy();
    }
  }

  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    _cors.forEach(response.headers.set);
    final uri = request.uri;
    if (request.method == 'OPTIONS') {
      response.statusCode = HttpStatus.noContent;
      await response.close();
      return;
    }
    if (uri.path.startsWith('/hold-')) {
      _control(uri, response);
      return;
    }
    if (uri.path != '/model.gguf') {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    final name = uri.queryParameters['cancel'];
    final range = request.headers.value('range');
    if (name != null) {
      final state = _states.putIfAbsent(
        name,
        () => _HoldState(uri.queryParameters['hold']),
      );
      events.add({
        'name': name,
        'event': 'request',
        'method': request.method,
        'range': range,
      });
      if (range != 'bytes=0-0' && !state.held) {
        if (request.method == 'GET' && range != null) state.gets += 1;
        final hold =
            (state.mode == 'head' && request.method == 'HEAD') ||
            (state.mode == 'body' &&
                request.method == 'GET' &&
                range != null &&
                state.gets == 1) ||
            (state.mode == 'second' &&
                request.method == 'GET' &&
                range != null &&
                state.gets == 2);
        if (hold) {
          await _hold(request, name, state, range);
          return;
        }
      }
    }
    await _send(response, request.method, range);
  }

  Future<void> _send(HttpResponse response, String method, String? range) {
    response.headers
      ..set('Accept-Ranges', 'bytes')
      ..contentType = ContentType.binary;
    final slice = _slice(range);
    if (slice == null) {
      response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set('Content-Range', 'bytes */${model.length}');
      return response.close();
    }
    final (start, end, partial) = slice;
    response
      ..statusCode = partial ? HttpStatus.partialContent : HttpStatus.ok
      ..contentLength = end - start + 1;
    if (partial) {
      response.headers.set(
        'Content-Range',
        'bytes $start-$end/${model.length}',
      );
    }
    if (method != 'HEAD') {
      response.add(Uint8List.sublistView(model, start, end + 1));
    }
    return response.close();
  }

  (int, int, bool)? _slice(String? range) {
    if (range == null) return (0, model.length - 1, false);
    final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
    if (match == null) return null;
    final start = int.parse(match.group(1)!);
    final end = match.group(2)!.isEmpty
        ? model.length - 1
        : int.parse(match.group(2)!);
    final last = end < model.length - 1 ? end : model.length - 1;
    if (start > last) return null;
    return (start, last, true);
  }

  Future<void> _hold(
    HttpRequest request,
    String name,
    _HoldState state,
    String? range,
  ) async {
    state.held = true;
    final socket = await request.response.detachSocket(writeHeaders: false);
    _sockets.add(socket);
    var closed = false;
    socket.listen(
      (_) {},
      onError: (_) {},
      onDone: () {
        closed = true;
        events.add({'name': name, 'event': 'held-closed'});
      },
      cancelOnError: true,
    );
    final partial = state.mode == 'body';
    final slice = partial ? _slice(range) : null;
    if (partial && slice != null) {
      final (start, end, _) = slice;
      socket.add(
        _head(
          HttpStatus.partialContent,
          'Partial Content',
          end - start + 1,
          contentRange: 'bytes $start-$end/${model.length}',
        ),
      );
      socket.add(Uint8List.sublistView(model, start, start + 1000));
      state.release = () {
        if (closed) return;
        socket.add(Uint8List.sublistView(model, start + 1000, end + 1));
        unawaited(socket.close());
      };
    } else {
      state.release = () {
        if (closed) return;
        final slice = _slice(range) ?? (0, model.length - 1, false);
        final (start, end, partialRange) = slice;
        socket.add(
          _head(
            partialRange ? HttpStatus.partialContent : HttpStatus.ok,
            partialRange ? 'Partial Content' : 'OK',
            end - start + 1,
            contentRange: partialRange
                ? 'bytes $start-$end/${model.length}'
                : null,
          ),
        );
        if (request.method != 'HEAD') {
          socket.add(Uint8List.sublistView(model, start, end + 1));
        }
        unawaited(socket.close());
      };
    }
    events.add({
      'name': name,
      'event': 'held',
      'method': request.method,
      'range': range,
    });
  }

  Uint8List _head(
    int status,
    String reason,
    int length, {
    String? contentRange,
  }) {
    final lines = [
      'HTTP/1.1 $status $reason',
      ..._cors.entries.map((e) => '${e.key}: ${e.value}'),
      'Accept-Ranges: bytes',
      'Content-Type: application/octet-stream',
      'Content-Length: $length',
      'Connection: close',
      ?(contentRange == null ? null : 'Content-Range: $contentRange'),
      '',
      '',
    ];
    return Uint8List.fromList(utf8.encode(lines.join('\r\n')));
  }

  void _control(Uri uri, HttpResponse response) {
    final name = uri.queryParameters['name'];
    final state = _states[name];
    if (uri.path == '/hold-mark') {
      events.add({'name': name, 'event': uri.queryParameters['event']});
    } else if (uri.path == '/hold-release') {
      events.add({'name': name, 'event': 'release'});
      state?.release?.call();
    }
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode({'held': state?.held == true, 'events': events}));
    unawaited(response.close());
  }
}
