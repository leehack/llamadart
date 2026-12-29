/// Vendors the pinned WebGPU bridge assets into a Flutter Web app for
/// `dart run llamadart:web_setup`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/exceptions.dart';
import '../core/image/image_generation_web_policy.dart';

/// The asset repository that publishes the pinned bridge release.
const String webBridgeAssetsRepository = 'leehack/llama-web-bridge-assets';

/// The bridge asset release this llamadart version is qualified against.
const String webBridgeAssetsTag = 'v0.1.117';

/// SHA-256 of the exact approved `manifest.json` of [webBridgeAssetsTag].
///
/// The manifest lists the SHA-256 and size of every asset, so pinning its
/// bytes pins every file the tool writes.
const String webBridgeManifestSha256 =
    '4f69c03b333993f2c990ae40d7b2760f6dc079156b26e1db5b4b2c8b64d2a81a';

/// Directory under the app's `web/` directory that receives the assets.
const String webBridgeAssetsDirName = 'webgpu_bridge';

/// The files the bootstrap snippet loads at runtime.
const List<String> webBridgeRuntimeFiles = <String>[
  'llama_webgpu_bridge.js',
  'llama_webgpu_bridge_worker.js',
  'llama_webgpu_core.js',
  'llama_webgpu_core.wasm',
  'llama_webgpu_core_mem64.js',
  'llama_webgpu_core_mem64.wasm',
  'llama_webgpu_core_st.js',
  'llama_webgpu_core_st.wasm',
  'llama_webgpu_core_mem64_st.js',
  'llama_webgpu_core_mem64_st.wasm',
];

/// The image-generation files `dart run llamadart:web_setup --image` adds.
const List<String> webBridgeImageFiles = <String>[
  'llama_webgpu_image_bridge.js',
  'llama_webgpu_image_bridge_worker.js',
  'llama_webgpu_image_bridge.d.ts',
  'sd_webgpu_core.js',
  'sd_webgpu_core.wasm',
];

const String _manifestFileName = 'manifest.json';
const int _maxManifestBytes = 64 * 1024;
const String _beginMarker = '<!-- llamadart:web_setup:begin -->';
const String _endMarker = '<!-- llamadart:web_setup:end -->';
final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');
final RegExp _stableBridgeTag = RegExp(
  r'^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$',
);
final RegExp _tagOpen = RegExp(r'</?[a-zA-Z][^\s/>]*|<![a-zA-Z]');
final RegExp _htmlIndent = RegExp(r'^[ \t]*');
final RegExp _tagAttribute = RegExp(
  r'''\s+([^\s"'<>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?''',
);
final RegExp _srcAttribute = RegExp(
  r'''\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))''',
  caseSensitive: false,
);
final RegExp _bridgeModule = RegExp(r'llama_webgpu_bridge\.js');
final RegExp _bridgeModuleImport = RegExp(
  r'\bimport\b[^;]*?llama_webgpu_bridge\.js',
);
final RegExp _bridgeGlobalAssignment = RegExp(
  r'''(?<![\w$.])(?:(?:window|globalThis|self)\s*\.\s*)?LlamaWebGpuBridge\s*=(?![=>])'''
  r'''|(?<![\w$.])(?:window|globalThis|self)\s*\[\s*["']LlamaWebGpuBridge["']\s*\]\s*=(?![=>])''',
);
const int _maxExcerptChars = 80;
const String _byteOrderMark = '\uFEFF';

/// A bridge asset release identified by the SHA-256 of its manifest.
final class WebBridgePin {
  /// Creates a pin for [tag] of [repository] whose `manifest.json` hashes to
  /// [manifestSha256].
  const WebBridgePin({
    required this.repository,
    required this.tag,
    required this.manifestSha256,
  });

  /// `owner/name` of the asset repository.
  final String repository;

  /// Release tag of the assets.
  final String tag;

  /// Lowercase hex SHA-256 of the release's `manifest.json` bytes.
  final String manifestSha256;

  /// The CDN directory that serves this release.
  ///
  /// Official stable releases from v0.1.91 use npm. Other tags and custom
  /// repositories use the GitHub route.
  Uri get baseUri {
    final stable = _stableBridgeTag.firstMatch(tag);
    if (repository == webBridgeAssetsRepository && stable?.end == tag.length) {
      final major = stable![1]!;
      final minor = stable[2]!;
      final patch = stable[3]!;
      if (major != '0' ||
          (minor != '0' && minor != '1') ||
          (minor == '1' &&
              (patch.length > 2 ||
                  (patch.length == 2 && patch.compareTo('91') >= 0)))) {
        return _npmDistUri(tag);
      }
    }
    return Uri.parse('https://cdn.jsdelivr.net/gh/$repository@$tag/');
  }

  /// The CDN directory that serves the image-generation files, or null when
  /// this pin has none.
  ///
  /// `sd_webgpu_core.wasm` is about 46 MB and jsDelivr's GitHub route refuses
  /// files over 20 MB, so only the npm package of an official stable release
  /// can serve it. [baseUri] falls back to the GitHub route for other pins,
  /// which is why the image files do not use it.
  Uri? get imageBaseUri {
    final RegExpMatch? stable = _stableBridgeTag.firstMatch(tag);
    return repository == webBridgeAssetsRepository && stable?.end == tag.length
        ? _npmDistUri(tag)
        : null;
  }
}

Uri _npmDistUri(String tag) => Uri.parse(
  'https://cdn.jsdelivr.net/npm/llama-web-bridge@${tag.substring(1)}/dist/',
);

/// The pin this llamadart version ships with.
const WebBridgePin pinnedWebBridge = WebBridgePin(
  repository: webBridgeAssetsRepository,
  tag: webBridgeAssetsTag,
  manifestSha256: webBridgeManifestSha256,
);

/// Thrown when the web setup cannot complete; [message] says what to fix.
final class WebSetupException extends LlamaException {
  /// Creates an exception with an actionable [message].
  WebSetupException(super.message);

  @override
  String toString() => 'WebSetupException: $message';
}

/// Opens [url] and returns its body; throws on a non-success response.
typedef WebBridgeFetch = Future<Stream<List<int>>> Function(Uri url);

/// What [setUpWebBridge] changed.
final class WebSetupResult {
  /// Creates a result.
  const WebSetupResult({
    required this.assetsDir,
    required this.downloaded,
    required this.unchanged,
    required this.indexHtmlUpdated,
  });

  /// Directory that holds the assets.
  final Directory assetsDir;

  /// Files that were fetched and verified in this run.
  final List<String> downloaded;

  /// Files that already matched the manifest.
  final List<String> unchanged;

  /// Whether `index.html` was written.
  final bool indexHtmlUpdated;
}

/// Downloads the [pin]ned bridge assets into `<webDir>/webgpu_bridge/`,
/// verifies each against the pinned manifest, and adds the bootstrap snippet
/// to `<webDir>/index.html` when [patchIndexHtml] is true.
///
/// [includeImage] also vendors [webBridgeImageFiles] from the npm package and
/// adds their URLs to the bootstrap. Without it no image file is fetched or
/// advertised, unless the bootstrap [patchIndexHtml] rewrites already names
/// them: a rerun after an upgrade keeps an image setup, as [checkWebBridgeSetup]
/// does, instead of dropping the URLs.
///
/// Files that already match the manifest are not fetched again, and an
/// up-to-date `index.html` is not rewritten, so rerunning is a no-op.
/// `index.html` is validated before any download, and a file is replaced
/// only after its download verified. Throws
/// [WebSetupException] on any failure.
Future<WebSetupResult> setUpWebBridge({
  required Directory webDir,
  WebBridgePin pin = pinnedWebBridge,
  WebBridgeFetch? fetch,
  bool patchIndexHtml = true,
  bool includeImage = false,
  void Function(String message)? log,
}) async {
  final File indexHtml = _requireWebDir(webDir, needIndexHtml: patchIndexHtml);
  if (!includeImage && patchIndexHtml && webBridgeSetupIncludesImage(webDir)) {
    includeImage = true;
    log?.call(
      'index.html already names the image generation files; keeping them.',
    );
  }
  final Uri? imageBase = includeImage ? _requireImageBase(pin) : null;
  final String? html = patchIndexHtml ? _readText(indexHtml) : null;
  final String? patched = html == null
      ? null
      : patchWebBridgeIndexHtml(html, pin, includeImage: includeImage);
  final WebBridgeFetch fetchUrl = fetch ?? _httpFetch;
  final Directory assetsDir = Directory(
    p.join(webDir.path, webBridgeAssetsDirName),
  )..createSync(recursive: true);

  final File manifestFile = File(p.join(assetsDir.path, _manifestFileName));
  List<int>? manifestBytes = _readIfPinned(manifestFile, pin);
  final bool manifestWasCurrent = manifestBytes != null;
  if (manifestBytes == null) {
    final Uri url = pin.baseUri.resolve(_manifestFileName);
    log?.call('Fetching $url');
    manifestBytes = await _download(fetchUrl, url, maxBytes: _maxManifestBytes);
  }
  final Map<String, _AssetDigest> digests = _parseManifest(
    manifestBytes,
    pin,
    includeImage: includeImage,
  );

  final downloaded = <String>[];
  final unchanged = <String>[];
  for (final String name in _assetNames(includeImage)) {
    final _AssetDigest digest = digests[name]!;
    final File target = File(p.join(assetsDir.path, name));
    if (await _matches(target, digest)) {
      unchanged.add(name);
      continue;
    }
    final Uri url =
        (webBridgeImageFiles.contains(name) ? imageBase! : pin.baseUri).resolve(
          name,
        );
    log?.call('Fetching $url');
    await _downloadVerified(fetchUrl, url, target, digest);
    downloaded.add(name);
  }
  if (!manifestWasCurrent) {
    _writeAtomically(manifestFile, manifestBytes);
  }

  final bool indexHtmlUpdated = patched != html;
  if (indexHtmlUpdated) {
    _writeAtomically(indexHtml, utf8.encode(patched!));
  }

  return WebSetupResult(
    assetsDir: assetsDir,
    downloaded: downloaded,
    unchanged: unchanged,
    indexHtmlUpdated: indexHtmlUpdated,
  );
}

/// Whether the bootstrap in `<webDir>/index.html` names the image-generation
/// URLs, which is what a run with `includeImage` leaves there. `false` when
/// there is no readable `index.html`.
bool webBridgeSetupIncludesImage(Directory webDir) {
  final File indexHtml = File(p.join(webDir.path, 'index.html'));
  try {
    return indexHtml.existsSync() &&
        indexHtml.readAsStringSync().contains(_imageModuleGlobal);
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
}

/// Verifies an existing setup without network access.
///
/// Returns one actionable message per problem; empty means the assets match
/// the [pin]ned manifest and `index.html` carries the current snippet (when
/// [checkIndexHtml] is true). [includeImage] also checks [webBridgeImageFiles]
/// and their bootstrap URLs, and so does a bootstrap that already names them:
/// a check never reads an image setup as a stale default one. Throws
/// [WebSetupException] when [webDir] or its `index.html` is missing.
Future<List<String>> checkWebBridgeSetup({
  required Directory webDir,
  WebBridgePin pin = pinnedWebBridge,
  bool checkIndexHtml = true,
  bool includeImage = false,
}) async {
  final File indexHtml = _requireWebDir(webDir, needIndexHtml: checkIndexHtml);
  final bool image =
      includeImage || (checkIndexHtml && webBridgeSetupIncludesImage(webDir));
  final String assetsPath = p.join(webDir.path, webBridgeAssetsDirName);
  final File manifestFile = File(p.join(assetsPath, _manifestFileName));
  final List<int>? manifestBytes = _readIfPinned(manifestFile, pin);
  if (manifestBytes == null) {
    return <String>[
      '${manifestFile.path} is missing or is not the ${pin.tag} manifest',
    ];
  }

  final Map<String, _AssetDigest> digests = _parseManifest(
    manifestBytes,
    pin,
    includeImage: image,
  );
  final problems = <String>[];
  for (final String name in _assetNames(image)) {
    final File file = File(p.join(assetsPath, name));
    if (!file.existsSync()) {
      problems.add('${file.path} is missing');
    } else if (!await _matches(file, digests[name]!)) {
      problems.add('${file.path} does not match the ${pin.tag} manifest');
    }
  }
  if (checkIndexHtml) {
    final String html = _readText(indexHtml);
    try {
      if (patchWebBridgeIndexHtml(html, pin, includeImage: image) != html) {
        problems.add(
          '${indexHtml.path} lacks the current llamadart bridge bootstrap',
        );
      }
    } on _ManualLoaderException catch (error) {
      problems.add(
        '${indexHtml.path} also loads the WebGPU bridge by hand '
        '("${error.excerpt}"). Remove that loader, or skip this page with '
        '--no-index-html.',
      );
    } on WebSetupException catch (error) {
      problems.add(
        '${indexHtml.path} '
        '${error.message.replaceFirst(RegExp(r'^index\.html '), '')}',
      );
    }
  }
  return problems;
}

/// Returns [html] with the bridge bootstrap for [pin] inserted, or replacing
/// the one a previous run inserted.
///
/// A new snippet goes just before the first HTML `flutter_bootstrap.js` script
/// outside an HTML comment, or before `</head>` when there is none. Throws
/// [WebSetupException] when neither exists, the markers are unbalanced, or the
/// page already loads the bridge outside the generated block. The snippet
/// names the image-generation URLs only when [includeImage] is true.
String patchWebBridgeIndexHtml(
  String html,
  WebBridgePin pin, {
  bool includeImage = false,
}) {
  final int begin = html.indexOf(_beginMarker);
  final int end = html.indexOf(_endMarker);
  final bool hasBegin = begin >= 0;
  final bool hasEnd = end >= 0;
  if (hasBegin != hasEnd ||
      (hasBegin &&
          (end < begin ||
              html.indexOf(_beginMarker, begin + 1) >= 0 ||
              html.indexOf(_endMarker, end + 1) >= 0))) {
    throw WebSetupException(
      'index.html has unbalanced "$_beginMarker" / "$_endMarker" markers. '
      'Remove the llamadart block by hand and rerun.',
    );
  }
  _rejectManualBridgeLoader(
    hasBegin
        ? html.substring(0, begin) + html.substring(end + _endMarker.length)
        : html,
  );
  final String newline = html.contains('\r\n') ? '\r\n' : '\n';

  if (hasBegin) {
    final int lineStart = html.lastIndexOf('\n', begin) + 1;
    final String bom = lineStart == 0 && html.startsWith(_byteOrderMark)
        ? _byteOrderMark
        : '';
    final String prefix = html.substring(lineStart + bom.length, begin);
    final String indent = _htmlIndent.stringMatch(prefix)!;
    // Markup before the marker on its line stays once, on its own line.
    final String kept = prefix == indent ? '' : '${prefix.trimRight()}$newline';
    return bom +
        html.substring(0, lineStart) +
        kept +
        _indentedSnippet(pin, indent, newline, includeImage) +
        html.substring(end + _endMarker.length);
  }

  final _Markup markup = _scanMarkup(html);
  final int? anchor =
      markup.scripts.where(_isFlutterBootstrap).firstOrNull?.tagStart ??
      markup.headClose;
  if (anchor == null) {
    throw WebSetupException(
      'index.html has no <script src="flutter_bootstrap.js"> tag and no '
      '</head>, so the bridge bootstrap has no place to go. Add one, or '
      'rerun with --no-index-html and load the bridge yourself.',
    );
  }
  final int lineStart = html.lastIndexOf('\n', anchor) + 1;
  final int contentStart = lineStart == 0 && html.startsWith(_byteOrderMark)
      ? _byteOrderMark.length
      : lineStart;
  final String prefix = html.substring(contentStart, anchor);
  final String indent = _htmlIndent.stringMatch(prefix)!;
  final bool inline = prefix != indent;
  final String before = inline
      ? html.substring(0, anchor) + newline
      : html.substring(0, contentStart);
  return before +
      _indentedSnippet(pin, indent, newline, includeImage) +
      newline +
      html.substring(inline ? anchor : contentStart);
}

/// A `<script>` element outside any comment.
typedef _Script = ({
  int tagStart,
  String openTag,
  int bodyStart,
  String body,
  bool isHtml,
});

bool _isFlutterBootstrap(_Script script) {
  if (!script.isHtml) return false;
  for (final RegExpMatch attr in _tagAttribute.allMatches(script.openTag)) {
    if (attr.group(1)!.toLowerCase() != 'src') continue;
    final String? src = attr.group(2) ?? attr.group(3) ?? attr.group(4);
    return src == 'flutter_bootstrap.js' || src == './flutter_bootstrap.js';
  }
  return false;
}

/// The parts of a page that decide where the bootstrap may go and whether a
/// loader is already there.
final class _Markup {
  _Markup(this.headClose, this.scripts);

  final int? headClose;
  final List<_Script> scripts;
}

enum _MarkupNamespace { html, svg, math }

typedef _MarkupElement = ({
  String name,
  _MarkupNamespace namespace,
  _MarkupNamespace childNamespace,
});

const _mathTextIntegrationPoints = {'mi', 'mo', 'mn', 'ms', 'mtext'};
const _svgHtmlIntegrationPoints = {'foreignobject', 'desc', 'title'};
final _htmlVoidTag = RegExp(
  r'^(?:area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr)$',
);
final _foreignBreakoutTag = RegExp(
  r'^(?:b|big|blockquote|body|br|center|code|dd|div|dl|dt|em|embed|'
  r'h[1-6]|head|hr|i|img|li|listing|menu|meta|nobr|ol|p|pre|ruby|s|'
  r'small|span|strong|strike|sub|sup|table|tt|u|ul|var)$',
);

bool _breaksOutOfForeignContent(String name, String attributes, bool closing) {
  if (closing) return name == 'br' || name == 'p';
  return _foreignBreakoutTag.hasMatch(name) ||
      (name == 'font' &&
          _tagAttribute
              .allMatches(attributes)
              .any(
                (attr) => const {
                  'color',
                  'face',
                  'size',
                }.contains(attr[1]!.toLowerCase()),
              ));
}

bool _isHtmlAnnotation(String attributes) {
  for (final Match attr in _tagAttribute.allMatches(attributes)) {
    if (attr[1]!.toLowerCase() != 'encoding') continue;
    final String? encoding = (attr[2] ?? attr[3] ?? attr[4])?.toLowerCase();
    // An encoded value may resolve to an HTML MIME type in the browser.
    return encoding == 'text/html' ||
        encoding == 'application/xhtml+xml' ||
        (encoding?.contains('&') ?? false);
  }
  return false;
}

/// HTML text elements consume a body even with a trailing slash. Their
/// counterparts in foreign content can be self-closing.
_Markup _scanMarkup(String html) {
  int? headClose;
  final scripts = <_Script>[];
  final elements = <_MarkupElement>[];
  var at = 0;
  while (true) {
    final int lt = html.indexOf('<', at);
    if (lt < 0) break;
    if (html.startsWith('<!--', lt)) {
      // An unclosed comment must not hide the rest of the page.
      final int close = html.indexOf('-->', lt + 4);
      at = close < 0 ? lt + 4 : close + 3;
      continue;
    }
    final _MarkupElement? parent = elements.lastOrNull;
    if (parent != null &&
        parent.namespace != _MarkupNamespace.html &&
        html.startsWith('<![CDATA[', lt)) {
      final int close = html.indexOf(']]>', lt + 9);
      at = close < 0 ? html.length : close + 3;
      continue;
    }

    final Match? tag = _tagOpen.matchAsPrefix(html, lt);
    if (tag == null) {
      at = lt + 1;
      continue;
    }
    final String spelling = tag[0]!.toLowerCase();
    final tagEnd = _scanTagEnd(html, tag.end);
    at = tagEnd.end;
    if (spelling.startsWith('<!')) continue;

    final bool closing = spelling.startsWith('</');
    final String name = spelling.substring(closing ? 2 : 1);
    final String attributes = html.substring(tag.end, at);
    var namespace = parent?.childNamespace ?? _MarkupNamespace.html;
    if (namespace != _MarkupNamespace.html &&
        _breaksOutOfForeignContent(name, attributes, closing)) {
      while (elements.isNotEmpty &&
          elements.last.childNamespace != _MarkupNamespace.html) {
        elements.removeLast();
      }
      namespace = _MarkupNamespace.html;
    }
    if (closing) {
      if (name == 'head' && elements.isEmpty) headClose ??= lt;
      final int match = elements.lastIndexWhere(
        (element) => element.name == name,
      );
      if (match >= 0) elements.removeRange(match, elements.length);
      continue;
    }

    if (parent?.namespace == _MarkupNamespace.math &&
        _mathTextIntegrationPoints.contains(parent?.name) &&
        (name == 'mglyph' || name == 'malignmark')) {
      namespace = _MarkupNamespace.math;
    }
    if (name == 'svg' &&
        (namespace == _MarkupNamespace.html ||
            (parent?.namespace == _MarkupNamespace.math &&
                parent?.name == 'annotation-xml'))) {
      namespace = _MarkupNamespace.svg;
    } else if (name == 'math' && namespace == _MarkupNamespace.html) {
      namespace = _MarkupNamespace.math;
    }

    final bool foreign = namespace != _MarkupNamespace.html;
    final bool selfClosing = foreign && tagEnd.selfClosing;
    final bool integrationPoint = switch (namespace) {
      _MarkupNamespace.html => false,
      _MarkupNamespace.svg => _svgHtmlIntegrationPoints.contains(name),
      _MarkupNamespace.math =>
        _mathTextIntegrationPoints.contains(name) ||
            (name == 'annotation-xml' && _isHtmlAnnotation(attributes)),
    };
    if (const {'script', 'style', 'title'}.contains(name) &&
        (selfClosing || !integrationPoint)) {
      final int bodyStart = at;
      final RegExpMatch? close = selfClosing
          ? null
          : RegExp(
              '</$name(?=[\\s/>])',
              caseSensitive: false,
            ).allMatches(html, bodyStart).firstOrNull;
      final int bodyEnd = selfClosing ? bodyStart : close?.start ?? html.length;
      if (name == 'script') {
        scripts.add((
          tagStart: lt,
          openTag: html.substring(lt, bodyStart),
          bodyStart: bodyStart,
          body: html.substring(bodyStart, bodyEnd),
          isHtml: !foreign,
        ));
      }
      at = close == null ? bodyEnd : _scanTagEnd(html, close.end).end;
      continue;
    }
    if (!selfClosing &&
        (foreign || (elements.isNotEmpty && !_htmlVoidTag.hasMatch(name)))) {
      elements.add((
        name: name,
        namespace: namespace,
        childNamespace: integrationPoint ? _MarkupNamespace.html : namespace,
      ));
    }
  }
  return _Markup(headClose, scripts);
}

({int end, bool selfClosing}) _scanTagEnd(String html, int from) {
  String? quote;
  var awaitingValue = false;
  var unquotedValue = false;
  var selfClosing = false;
  for (var i = from; i < html.length; i++) {
    final String c = html[i];
    if (quote != null) {
      if (c == quote) quote = null;
    } else if (c == '>') {
      return (end: i + 1, selfClosing: selfClosing);
    } else if (c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f') {
      unquotedValue = false;
      selfClosing = false;
    } else if (awaitingValue) {
      awaitingValue = false;
      selfClosing = false;
      // Quotes inside an unquoted value are literal, even in malformed HTML.
      if (c == '"' || c == "'") {
        quote = c;
      } else {
        unquotedValue = true;
      }
    } else if (!unquotedValue && c == '=') {
      awaitingValue = true;
      selfClosing = false;
    } else if (!unquotedValue && c == '/') {
      selfClosing = true;
    } else {
      selfClosing = false;
    }
  }
  return (end: html.length, selfClosing: false);
}

/// A manual bridge loader outside the generated block.
final class _ManualLoaderException extends WebSetupException {
  _ManualLoaderException(this.excerpt)
    : super(
        'index.html already loads the WebGPU bridge outside the generated '
        'llamadart block ("$excerpt"). Loading it twice wastes memory, and a '
        'failing old loader makes model loads fail. Remove that loader and '
        'rerun, or keep it and rerun with --no-index-html.',
      );

  final String excerpt;
}

void _rejectManualBridgeLoader(String htmlOutsideBlock) {
  final _Markup markup = _scanMarkup(htmlOutsideBlock);
  for (final _Script script in markup.scripts) {
    final int? at = _loaderOffset(script);
    if (at != null) {
      throw _ManualLoaderException(_excerpt(htmlOutsideBlock, at));
    }
  }
}

int? _loaderOffset(_Script script) {
  for (final RegExpMatch src in _srcAttribute.allMatches(script.openTag)) {
    final String value = src.group(1) ?? src.group(2) ?? src.group(3)!;
    if (_bridgeModule.hasMatch(value)) return script.tagStart + src.start;
  }
  final RegExpMatch? loader =
      _bridgeModuleImport.firstMatch(script.body) ??
      _bridgeGlobalAssignment.firstMatch(script.body);
  return loader == null ? null : script.bodyStart + loader.start;
}

String _excerpt(String html, int at) {
  final int lineStart = html.lastIndexOf('\n', at) + 1;
  final int lineEnd = html.indexOf('\n', at);
  final int end = lineEnd < 0 ? html.length : lineEnd;
  final int from = at - lineStart > _maxExcerptChars ~/ 2
      ? at - _maxExcerptChars ~/ 2
      : lineStart;
  final int to = end - from > _maxExcerptChars ? from + _maxExcerptChars : end;
  return '${from > lineStart ? '...' : ''}'
      '${html.substring(from, to).trim()}'
      '${to < end ? '...' : ''}';
}

String _indentedSnippet(
  WebBridgePin pin,
  String indent,
  String newline,
  bool includeImage,
) {
  final String snippet = _bootstrapTemplate.replaceAll('{{TAG}}', pin.tag);
  return const LineSplitter()
      .convert(snippet)
      .expand(
        (String line) => line.trim() == _imageUrlsPlaceholder
            ? (includeImage ? _imageBootstrapLines : const <String>[])
            : <String>[line],
      )
      .map((String line) => line.isEmpty ? line : '$indent$line')
      .join(newline);
}

const String _imageUrlsPlaceholder = '{{IMAGE_URLS}}';
const String _imageModuleGlobal = 'window.$webGpuImageBridgeModuleUrlGlobal';

const List<String> _imageBootstrapLines = <String>[
  "    window.$webGpuImageBridgeModuleUrlGlobal = asset('llama_webgpu_image_bridge.js');",
  "    window.$webGpuImageBridgeWorkerUrlGlobal = asset('llama_webgpu_image_bridge_worker.js');",
  "    window.$webGpuImageBridgeCoreUrlGlobal = asset('sd_webgpu_core.js');",
  "    window.$webGpuImageBridgeWasmUrlGlobal = asset('sd_webgpu_core.wasm');",
];

// The `v` query keeps browsers from reusing a previous release's cached files.
const String _bootstrapTemplate = r'''
<!-- llamadart:web_setup:begin -->
<!-- WebGPU bridge assets {{TAG}}. Generated by `dart run llamadart:web_setup`; rerun it instead of editing. -->
<script type="module">
  try {
    const base = new URL('webgpu_bridge/', document.baseURI);
    const asset = (name) => {
      const url = new URL(name, base);
      url.searchParams.set('v', '{{TAG}}');
      return url.href;
    };
    {{IMAGE_URLS}}
    const mod = await import(asset('llama_webgpu_bridge.js'));
    if (typeof mod.LlamaWebGpuBridge !== 'function') {
      throw new Error('llama_webgpu_bridge.js does not export LlamaWebGpuBridge');
    }
    window.__llamadartBridgeCoreModuleUrl = asset('llama_webgpu_core.js');
    window.__llamadartBridgeWasmUrl = asset('llama_webgpu_core.wasm');
    window.__llamadartBridgeCoreModuleUrlMem64 = asset('llama_webgpu_core_mem64.js');
    window.__llamadartBridgeWasmUrlMem64 = asset('llama_webgpu_core_mem64.wasm');
    window.__llamadartBridgeCoreModuleUrlSt = asset('llama_webgpu_core_st.js');
    window.__llamadartBridgeWasmUrlSt = asset('llama_webgpu_core_st.wasm');
    window.__llamadartBridgeCoreModuleUrlMem64St = asset('llama_webgpu_core_mem64_st.js');
    window.__llamadartBridgeWasmUrlMem64St = asset('llama_webgpu_core_mem64_st.wasm');
    if (typeof mod.enableBridgeWorkerHost === 'function') {
      window.__llamadartBridgeWorkerUrl = asset('llama_webgpu_bridge_worker.js');
    }
    window.__llamadartBridgeSpeechToTextSupported ??= true;
    window.__llamadartBridgeAdaptiveSafariGpu =
      mod.LlamaWebGpuBridge.supportsSafariAdaptiveGpu === true;
    window.LlamaWebGpuBridge = mod.LlamaWebGpuBridge;
  } catch (error) {
    window.__llamadartBridgeLoadError =
      `webgpu_bridge/ assets {{TAG}} failed to load; rerun dart run llamadart:web_setup and serve web/webgpu_bridge/ (${error})`;
  }
</script>
<!-- llamadart:web_setup:end -->''';

File _requireWebDir(Directory webDir, {required bool needIndexHtml}) {
  if (!webDir.existsSync()) {
    throw WebSetupException(
      '${webDir.path} does not exist. Run this from the app root of a '
      'Flutter Web app (flutter create --platforms web .), or pass --web-dir.',
    );
  }
  final File indexHtml = File(p.join(webDir.path, 'index.html'));
  if (needIndexHtml && !indexHtml.existsSync()) {
    throw WebSetupException(
      '${indexHtml.path} does not exist. Pass the directory that holds the '
      "app's index.html with --web-dir, or use --no-index-html.",
    );
  }
  return indexHtml;
}

String _readText(File file) {
  try {
    return file.readAsStringSync();
  } on FileSystemException catch (error) {
    throw WebSetupException('Cannot read ${file.path}: ${error.message}');
  } on FormatException {
    throw WebSetupException('${file.path} is not UTF-8 text.');
  }
}

List<int>? _readIfPinned(File manifestFile, WebBridgePin pin) {
  if (!manifestFile.existsSync()) return null;
  final List<int> bytes = manifestFile.readAsBytesSync();
  return sha256.convert(bytes).toString() == pin.manifestSha256 ? bytes : null;
}

final class _AssetDigest {
  const _AssetDigest(this.sha256Hex, this.sizeBytes);

  final String sha256Hex;
  final int sizeBytes;
}

List<String> _assetNames(bool includeImage) => <String>[
  ...webBridgeRuntimeFiles,
  if (includeImage) ...webBridgeImageFiles,
];

Uri _requireImageBase(WebBridgePin pin) {
  final Uri? base = pin.imageBaseUri;
  if (base == null) {
    throw WebSetupException(
      'Image generation assets need an official stable release of '
      '$webBridgeAssetsRepository, served from the llama-web-bridge npm '
      'package: sd_webgpu_core.wasm is about 46 MB and the jsDelivr GitHub '
      'route refuses files over 20 MB. ${pin.repository}@${pin.tag} has no '
      'such route. Nothing was downloaded.',
    );
  }
  return base;
}

Map<String, _AssetDigest> _parseManifest(
  List<int> bytes,
  WebBridgePin pin, {
  required bool includeImage,
}) {
  final String actual = sha256.convert(bytes).toString();
  if (actual != pin.manifestSha256) {
    throw WebSetupException(
      'The ${pin.tag} manifest has SHA-256 $actual, but this llamadart '
      'version trusts ${pin.manifestSha256}. Nothing was written. Retry; if '
      'it repeats, the CDN is serving different bytes, so do not use them and '
      'report it at https://github.com/leehack/llamadart/issues.',
    );
  }
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException catch (error) {
    throw WebSetupException('The ${pin.tag} manifest is not JSON: $error');
  }
  final Object? files = json is Map<String, Object?> ? json['files'] : null;
  final Object? tag = json is Map<String, Object?> ? json['release_tag'] : null;
  if (files is! Map<String, Object?> || tag != pin.tag) {
    throw WebSetupException(
      'The ${pin.tag} manifest does not describe release ${pin.tag} files.',
    );
  }
  final digests = <String, _AssetDigest>{};
  for (final String name in _assetNames(includeImage)) {
    final Object? entry = files[name];
    final Object? hash = entry is Map<String, Object?> ? entry['sha256'] : null;
    final Object? size = entry is Map<String, Object?>
        ? entry['size_bytes']
        : null;
    if (hash is! String || !_sha256Hex.hasMatch(hash) || size is! int) {
      throw WebSetupException(
        'The ${pin.tag} manifest has no valid SHA-256 and size for $name.'
        '${webBridgeImageFiles.contains(name) ? ' This bridge release has no image generation assets.' : ''}',
      );
    }
    digests[name] = _AssetDigest(hash, size);
  }
  if (includeImage &&
      !_advertisesImageGeneration(json as Map<String, Object?>)) {
    throw WebSetupException(
      'The ${pin.tag} manifest does not advertise worker-based image '
      'generation, so its image files are not usable. Nothing was written.',
    );
  }
  return digests;
}

Future<bool> _matches(File file, _AssetDigest digest) async {
  if (!file.existsSync() || file.lengthSync() != digest.sizeBytes) {
    return false;
  }
  final Digest actual = await sha256.bind(file.openRead()).first;
  return actual.toString() == digest.sha256Hex;
}

Future<List<int>> _download(
  WebBridgeFetch fetch,
  Uri url, {
  required int maxBytes,
}) async {
  final bytes = <int>[];
  try {
    await for (final List<int> chunk in await fetch(url)) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) {
        throw WebSetupException('$url is larger than $maxBytes bytes.');
      }
    }
  } on Exception catch (error) {
    throw _downloadFailure(url, error);
  }
  return bytes;
}

Future<void> _downloadVerified(
  WebBridgeFetch fetch,
  Uri url,
  File target,
  _AssetDigest digest,
) async {
  final File partial = File('${target.path}.download');
  final hashSink = _DigestSink();
  final ByteConversionSink hasher = sha256.startChunkedConversion(hashSink);
  final IOSink out = partial.openWrite();
  var received = 0;
  try {
    await for (final List<int> chunk in await fetch(url)) {
      received += chunk.length;
      if (received > digest.sizeBytes) {
        throw WebSetupException(
          '$url is larger than the ${digest.sizeBytes} bytes its manifest '
          'lists. Nothing was replaced.',
        );
      }
      hasher.add(chunk);
      out.add(chunk);
    }
    await out.close();
    hasher.close();
    final String actual = hashSink.value.toString();
    if (received != digest.sizeBytes || actual != digest.sha256Hex) {
      throw WebSetupException(
        '$url has $received bytes with SHA-256 $actual, but its pinned '
        'manifest lists ${digest.sizeBytes} bytes with ${digest.sha256Hex}. '
        'Nothing was replaced. Retry; if it repeats, report it at '
        'https://github.com/leehack/llamadart/issues.',
      );
    }
    partial.renameSync(target.path);
  } on Exception catch (error) {
    await out.close().catchError((Object _) {});
    if (partial.existsSync()) partial.deleteSync();
    throw _downloadFailure(url, error);
  }
}

WebSetupException _downloadFailure(Uri url, Exception error) =>
    error is WebSetupException
    ? error
    : WebSetupException(
        'Cannot download $url: $error. Check the network connection and '
        'retry.',
      );

Future<Stream<List<int>>> _httpFetch(Uri url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final HttpClientResponse response = await (await client.getUrl(
      url,
    )).close();
    if (response.statusCode != HttpStatus.ok) {
      throw WebSetupException(
        'Cannot download $url: HTTP ${response.statusCode}.',
      );
    }
    return response
        .timeout(
          const Duration(seconds: 60),
          onTimeout: (EventSink<List<int>> sink) => sink.addError(
            WebSetupException('Download of $url stalled for 60 seconds.'),
          ),
        )
        .transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleDone: (EventSink<List<int>> sink) {
              client.close();
              sink.close();
            },
          ),
        );
  } catch (_) {
    client.close(force: true);
    rethrow;
  }
}

void _writeAtomically(File file, List<int> bytes) {
  final File partial = File('${file.path}.tmp')..writeAsBytesSync(bytes);
  partial.renameSync(file.path);
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

bool _advertisesImageGeneration(Map<String, Object?> manifest) {
  final Object? capabilities = manifest['capabilities'];
  final Object? image = capabilities is Map<String, Object?>
      ? capabilities['image_generation']
      : null;
  return image is Map<String, Object?> &&
      image['advertised'] == true &&
      image['worker'] == true;
}
