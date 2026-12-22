import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'rust/api/app.dart' as rust;

/// Whether this build can check for new versions at all.
///
/// App stores such as F-Droid deliver updates themselves. Build with
/// `--dart-define=WAY2GO_UPDATE_CHECK=false` for them: the settings and the home screen card are
/// then left out, and no request is ever made.
const updateCheckBuiltIn = bool.fromEnvironment(
  'WAY2GO_UPDATE_CHECK',
  defaultValue: true,
);

/// A version such as 0.10.2. Compares by number, so 0.10.0 is newer than 0.9.9.
@immutable
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  static final _pattern = RegExp(r'^v?(\d{1,4})\.(\d{1,4})\.(\d{1,4})$');

  /// Reads exactly `1.2.3` or `v1.2.3`, and returns null for anything else.
  static AppVersion? tryParse(Object? text) {
    if (text is! String) return null;
    final match = _pattern.firstMatch(text);
    if (match == null) return null;
    int part(int group) => int.parse(match.group(group)!);
    return AppVersion(part(1), part(2), part(3));
  }

  @override
  int compareTo(AppVersion other) => major != other.major
      ? major.compareTo(other.major)
      : minor != other.minor
      ? minor.compareTo(other.minor)
      : patch.compareTo(other.patch);

  bool operator >(AppVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

/// Asks for the newest released version. Returns null when there was no usable answer.
typedef UpdateFetcher = Future<AppVersion?> Function();

/// The one address the update check ever asks.
final _latestRelease = Uri.https(
  'api.github.com',
  '/repos/TheRealSRZ/Way2Go/releases/latest',
);

/// Asks GitHub for the newest release of Way2Go. Never throws: being offline is normal for
/// this app.
Future<AppVersion?> fetchLatestRelease() async =>
    updateCheckBuiltIn ? readLatestRelease(_latestRelease) : null;

/// Longest answer read. GitHub's is a few kilobytes plus the release notes.
const maxReleaseBytes = 256 * 1024;

/// The request behind [fetchLatestRelease]; tests point it at a server of their own.
///
/// The answer is untrusted. Only the version number is taken from it, never a text or a link,
/// so the worst a false answer can do is name a version that does not exist. The request says
/// nothing about this device or its version.
@visibleForTesting
Future<AppVersion?> readLatestRelease(
  Uri uri, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = 'Way2Go'
    // Straight to GitHub, whatever proxy the environment variables name.
    ..findProxy = ((_) => 'DIRECT')
    // No compression, so the size limit below counts everything that ends up in memory.
    ..autoUncompress = false;
  try {
    return await _read(client, uri).timeout(timeout);
  } on Object {
    return null;
  } finally {
    // Also ends a request that is still running after the timeout.
    client.close(force: true);
  }
}

Future<AppVersion?> _read(HttpClient client, Uri uri) async {
  final request = await client.getUrl(uri);
  request
    ..followRedirects = false
    ..persistentConnection = false;
  request.headers
    ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
    ..set(HttpHeaders.acceptEncodingHeader, 'identity');
  final response = await request.close();
  if (response.statusCode != HttpStatus.ok ||
      response.contentLength > maxReleaseBytes) {
    return null;
  }
  final body = BytesBuilder(copy: false);
  await for (final chunk in response) {
    if (body.length + chunk.length > maxReleaseBytes) return null;
    body.add(chunk);
  }
  return parseLatestRelease(utf8.decode(body.takeBytes()));
}

/// The version in GitHub's description of a release, or null if it is not a normal release
/// with a plain version number.
@visibleForTesting
AppVersion? parseLatestRelease(String body) {
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (json is! Map || json['draft'] == true || json['prerelease'] == true) {
    return null;
  }
  return AppVersion.tryParse(json['tag_name']);
}

/// Where the user reads what changed and finds the download. Shown when no browser opens.
const changelogAddress = 'way2go.fyi/changelog';

/// Opens the changelog in the browser; returns whether that worked.
typedef ChangelogOpener = Future<bool> Function();

const _webChannel = MethodChannel('fyi.way2go.app/web');

/// Opens the changelog through Android (`WebPages.kt`) or the Rust bridge (Windows). The
/// address is fixed on that side; none is ever passed from here.
Future<bool> openChangelog() async {
  try {
    return Platform.isAndroid
        ? await _webChannel.invokeMethod<bool>('openChangelog') ?? false
        : await rust.openWebPage(page: rust.WebPage.changelog);
  } on Object {
    return false;
  }
}
