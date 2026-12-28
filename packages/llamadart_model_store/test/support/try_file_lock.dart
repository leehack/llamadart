import 'dart:io';

/// Prints whether this process can lock the file, without waiting for it.
Future<void> main(List<String> args) async {
  final file = await File(args[0]).open(mode: FileMode.append);
  try {
    await file.lock(FileLock.exclusive);
    stdout.writeln('locked');
    await file.unlock();
  } on FileSystemException {
    stdout.writeln('busy');
  } finally {
    await file.close();
  }
}
