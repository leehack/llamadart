@TestOn('browser')
library;

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/download/model_download_manager_base.dart';
import 'package:llamadart/src/core/models/download/model_download_manager_stub.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/core/models/model_source.dart';
import 'package:test/test.dart';

void main() {
  group('DefaultModelDownloadManager stub placeholder', () {
    test('throws unsupported exception for ensureModel', () async {
      const manager = DefaultModelDownloadManager();

      await expectLater(
        manager.ensureModel(ModelSource.path('/models/model.gguf')),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('throws unsupported exception for importDownloadedFile', () async {
      const manager = DefaultModelDownloadManager();

      await expectLater(
        manager.importDownloadedFile(
          ModelSource.url(
            Uri.parse('https://example.com/model.gguf'),
            fileName: 'model.gguf',
          ),
          '/downloads/model.gguf',
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('importDownloadedFile'),
          ),
        ),
      );
    });

    test('throws unsupported exception for removePartialDownload', () async {
      const manager = DefaultModelDownloadManager();
      await expectLater(
        manager.removePartialDownload('a' * 64),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('removePartialDownload'),
          ),
        ),
      );
    });

    test(
      'exposes the prepared import API and refuses to prepare on web',
      () async {
        const manager = DefaultModelDownloadManager();
        await expectLater(
          manager.prepareDownloadedFile(
            ModelSource.parse('https://example.com/model.gguf'),
            '/downloads/model.gguf',
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('prepareDownloadedFile'),
            ),
          ),
        );
        expect(
          manager.commitDownloadedFile,
          isA<
            Future<ModelCacheEntry?> Function(
              PreparedModelImport, {
              ModelDownloadCancelToken? cancelToken,
            })
          >(),
        );
      },
    );

    test('keeps globalCacheDirectory but still throws', () async {
      DefaultModelDownloadManager.globalCacheDirectory = '/app/models';
      addTearDown(
        () => DefaultModelDownloadManager.globalCacheDirectory = null,
      );
      const manager = DefaultModelDownloadManager();

      expect(DefaultModelDownloadManager.globalCacheDirectory, '/app/models');
      expect(
        () => manager.defaultCacheDirectory,
        throwsA(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        manager.ensureModel(ModelSource.path('/models/model.gguf')),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('auto constructor compiles on non-IO platforms', () async {
      const manager = DefaultModelDownloadManager.auto(
        appPrivateCacheDirectory: '/app/models',
        androidAppPrivateCacheDirectory: '/android/models',
        iosAppPrivateCacheDirectory: '/ios/models',
      );

      await expectLater(
        manager.ensureModel(ModelSource.path('/models/model.gguf')),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('default cache directory getter throws unsupported exception', () {
      const manager = DefaultModelDownloadManager.auto(
        appPrivateCacheDirectory: '/app/models',
        androidAppPrivateCacheDirectory: '/android/models',
        iosAppPrivateCacheDirectory: '/ios/models',
      );

      expect(
        () => manager.defaultCacheDirectory,
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('throws unsupported exception for file-backed shared cache root', () {
      expect(
        DefaultModelDownloadManager.defaultSharedCacheDirectory,
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });
  });
}
