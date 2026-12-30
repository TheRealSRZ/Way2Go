import 'dart:convert';
import 'dart:io';

/// Somewhere to keep one JSON document, such as the settings or the history.
abstract interface class JsonStore {
  /// The stored document, or null if there is none or it cannot be read.
  Future<Object?> read();

  /// Whether the last [read] found a document that it could not make sense of, rather than none.
  bool get damaged;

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
  bool damaged = false;

  /// The write before the next one. They share the temporary file, so two at once could mix.
  Future<void> _last = Future.value();

  @override
  Future<Object?> read() async {
    damaged = false;
    try {
      return jsonDecode(await file.readAsString());
    } on PathNotFoundException {
      return null;
    } on FileSystemException {
      damaged = true;
      return null;
    } on FormatException {
      damaged = true;
      return null;
    }
  }

  @override
  Future<void> write(Object? value) {
    final text = jsonEncode(value);
    final done = _last.then((_) => _replace(text));
    // One that fails is for its own caller to deal with.
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<void> _replace(String text) async {
    await file.parent.create(recursive: true);
    if (damaged) {
      // Perhaps something in it can still be rescued by hand.
      try {
        await file.copy('${file.path}.bak');
      } on FileSystemException {
        // Then not.
      }
      damaged = false;
    }
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(text, flush: true);
    await temp.rename(file.path);
  }
}

/// A [JsonStore] in memory, for tests.
class MemoryJsonStore implements JsonStore {
  MemoryJsonStore([this.value]);

  Object? value;

  @override
  bool damaged = false;

  @override
  Future<Object?> read() async => value;

  @override
  Future<void> write(Object? value) async {
    // Round-trip through JSON so tests catch values that would not survive a real save.
    this.value = jsonDecode(jsonEncode(value));
  }
}
