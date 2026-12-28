import 'dart:io';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'platform.dart';

/// Deletes the temporary copies among `paths`, once their transfer needs them no more.
typedef DiscardPickedCopies = void Function(List<String> paths);

/// Android lets Way2Go read a file the user picked, but gives it no path. The file picker therefore
/// copies each one to the app's cache, where it would stay and take up as much space as everything
/// ever sent. Tests override this.
final pickedCopiesProvider = Provider<DiscardPickedCopies>(
  (ref) => (paths) {
    if (Platform.isAndroid) deletePickedCopies(paths).ignore();
  },
);

/// The original (a `content://` address) of each copy among `files`, by the path of the copy.
Map<String, String> pickedOriginals(List<PlatformFile> files) => {
  for (final f in files)
    if (f is AndroidPlatformFile)
      if ((f.path, f.safHandle) case (final path?, final original?))
        path: '${original.uri}',
};

/// Gives each copy among `files` the date of its original. Goes on without the dates if they take too
/// long: Android asks other apps for them, and one that never answers must not hold up the user.
Future<void> keepPickedDates(
  List<PlatformFile> files, {
  Future<void> Function(Map<String, String> originals)? keep,
}) async {
  final originals = pickedOriginals(files);
  if (originals.isEmpty) return;
  await (keep ?? const AndroidPlatform().keepFileDates)(originals)
      .timeout(const Duration(seconds: 10), onTimeout: () {});
}

/// The picker's part of the cache, with a folder of its own for each copy. The names come from the
/// plugin (`PickerPaths.kt`).
final _copy = RegExp(r'/cache/file_picker/[^/]+/[^/]+$');

/// Deletes those of `paths` that are the picker's copies, and never anything else.
Future<void> deletePickedCopies(List<String> paths) async {
  for (final path in paths) {
    if (!_copy.hasMatch(path) || path.contains('/../')) continue;
    try {
      await File(path).delete();
      // The folder is empty now. If it is not, this fails and it stays.
      await File(path).parent.delete();
    } on FileSystemException {
      // Whatever is left goes the next time Way2Go starts.
    }
  }
}

/// Deletes the copies an earlier run left behind. Only when starting, before anything is picked.
Future<void> clearPickedCopies() async {
  if (!Platform.isAndroid) return;
  try {
    await FilePicker.clearTemporaryFiles();
  } on Object {
    // Tried again at the next start.
  }
}
