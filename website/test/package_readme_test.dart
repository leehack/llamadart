import 'dart:io';

import 'package:jaspr_content/jaspr_content.dart';
import 'package:llamadart_website/src/site/docusaurus_markdown.dart';
import 'package:test/test.dart';

const _docsOrigin = 'https://llamadart.leehack.com/docs/';
const _rawMain = 'https://raw.githubusercontent.com/leehack/llamadart/main/';

/// pub.dev landing pages; see "Package READMEs" in
/// docs/maintainers/docs-site.md.
const _readmes = <String, ({int bytes, List<String> sections})>{
  '../README.md': (
    bytes: 12 * 1024,
    sections: [
      'Features',
      'Platforms',
      'Quick start',
      'Platform setup',
      'Examples',
      'More',
      'Bundled runtimes',
      'Contributing',
      'License',
    ],
  ),
  '../example/README.md': (
    bytes: 8 * 1024,
    sections: ['Runnable examples', 'More', 'License'],
  ),
  '../packages/llamadart_llama_cpp_flutter/README.md': (
    bytes: 4 * 1024,
    sections: [
      'When to use it',
      'Install',
      'Requirements and limits',
      'Apple privacy manifest',
      'Fresh macOS builds',
    ],
  ),
  '../packages/llamadart_litert_lm_flutter/README.md': (
    bytes: 8 * 1024,
    sections: [
      'When to use it',
      'Install',
      'Requirements and limits',
      'Apple privacy manifest',
      'Fresh macOS builds',
    ],
  ),
  '../packages/llamadart_stable_diffusion_flutter/README.md': (
    bytes: 6 * 1024,
    sections: [
      'When to use it',
      'Install',
      'Requirements and limits',
      'Apple privacy manifest',
      'Fresh macOS builds',
    ],
  ),
};

final _fence = RegExp(r'(^|\n)(`{3,}|~{3,})[^\n]*\n[\s\S]*?\n\2(?=\n|$)');
final _inlineCode = RegExp(r'`[^`\n]*`');
final _markdownTarget = RegExp(r'!?\[[^\]]*\]\(([^)\s]+)[^)]*\)');
final _htmlTarget = RegExp(r'''(?:src|href)=["']([^"']+)["']''');

Iterable<String> targets(String markdown) {
  final prose = markdown.replaceAll(_fence, '\n').replaceAll(_inlineCode, '');
  return [
    ..._markdownTarget.allMatches(prose).map((m) => m[1]!),
    ..._htmlTarget.allMatches(prose).map((m) => m[1]!),
  ];
}

Future<Set<String>> anchors(String id) async {
  final page = Page(
    path: '$id.md',
    url: '/docs/$id',
    content: File('docs/$id.md').readAsStringSync(),
    config: PageConfig(
      templateEngine: const DocusaurusMarkdown(),
      parsers: const [MarkdownParser()],
      extensions: [HeadingAnchorsExtension()],
    ),
    loader: FilesystemLoader('docs'),
  );
  page.parseFrontmatter();
  await page.renderTemplate([page]);
  final ids = <String>{};
  void walk(Iterable<Node> nodes) {
    for (final node in nodes.whereType<ElementNode>()) {
      if (node.attributes['id'] case final id?) ids.add(id);
      walk(node.children ?? const []);
    }
  }

  walk(await page.applyExtensions(page.parseNodes()));
  return ids;
}

void main() {
  for (final MapEntry(key: path, value: budget) in _readmes.entries) {
    final markdown = File(path).readAsStringSync();

    test('$path links and images resolve on pub.dev', () async {
      final problems = <String>[];
      for (final target in targets(markdown)) {
        final uri = Uri.tryParse(target);
        if (uri == null || !uri.hasScheme) {
          if (!target.startsWith('#')) problems.add('relative target $target');
        } else if (uri.scheme != 'https') {
          problems.add('non-https target $target');
        } else if (target.startsWith(_docsOrigin)) {
          final id = uri.path
              .substring('/docs/'.length)
              .replaceFirst(RegExp(r'^next/'), '');
          if (!File('docs/$id.md').existsSync()) {
            problems.add('missing docs page $target');
          } else if (uri.hasFragment &&
              !(await anchors(id)).contains(uri.fragment)) {
            problems.add('missing docs anchor $target');
          }
        } else if (target.startsWith(_rawMain)) {
          final file = '../${target.substring(_rawMain.length)}';
          if (!File(file).existsSync()) problems.add('missing image $target');
        }
      }
      expect(problems, isEmpty);
    });

    test('$path uses nothing pub.dev cannot render', () {
      expect(
        markdown.contains('```mermaid'),
        isFalse,
        reason: 'pub.dev shows a Mermaid fence as source.',
      );
      expect(
        markdown.contains(RegExp(r'^> \[!', multiLine: true)),
        isFalse,
        reason: 'pub.dev shows a GitHub alert block as a plain quote.',
      );
    });

    test('$path stays a landing page', () {
      expect(
        File(path).lengthSync(),
        lessThanOrEqualTo(budget.bytes),
        reason:
            'Put reference detail on the docs site and link to it; see '
            '"Package READMEs" in docs/maintainers/docs-site.md.',
      );
      expect(
        RegExp(
          r'^## (.+)$',
          multiLine: true,
        ).allMatches(markdown.replaceAll(_fence, '\n')).map((m) => m[1]),
        budget.sections,
      );
    });
  }
}
