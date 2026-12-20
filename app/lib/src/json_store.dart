import 'dart:convert';
import 'dart:io';

/// Somewhere to keep one JSON document, such as the settings or the history.
abstract interface class JsonStore {
  /// The stored document, or null if there is none or it cannot be read.
  Future<Object?> read();

  /// Replaces the stored document.
  Future<void> write(Object? value);
}

/// A [JsonStore] in a file, in the app's private support folder.
///
/// Writes go to a temporary file that then replaces the real one, so a crash mid-write never
/// leaves a half-written file behind.
class FileJsonStore implements JsonStore {
  FileJsonStore(this.file);

  final File file;

  @override
  Future<Object?> read() async {
    try {
      return jsonDecode(await file.readAsString());
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(Object? value) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(value), flush: true);
    await temp.rename(file.path);
  }
}

/// A [JsonStore] in memory, for tests.
class MemoryJsonStore implements JsonStore {
  MemoryJsonStore([this.value]);

  Object? value;

  @override
  Future<Object?> read() async => value;

  @override
  Future<void> write(Object? value) async {
    // Round-trip through JSON so tests catch values that would not survive a real save.
    this.value = jsonDecode(jsonEncode(value));
  }
}
