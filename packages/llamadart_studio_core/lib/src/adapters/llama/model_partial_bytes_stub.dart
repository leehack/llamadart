import 'package:llamadart/llamadart.dart';

/// Browser download managers have no local partial file.
Future<int> readModelPartialBytes(
  ModelDownloadManager manager,
  ModelSource source,
) async => 0;
