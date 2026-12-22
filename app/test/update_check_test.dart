import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:way2go/src/update_check.dart';

/// Runs `body` against a server on this computer that answers every request with `answer`.
Future<void> withServer(
  FutureOr<void> Function(HttpRequest request) answer,
  Future<void> Function(Uri address) body,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final serving = server.listen((request) async {
    try {
      await answer(request);
    } on Object {
      // The client may hang up early; that is what several tests are about.
    }
  });
  try {
    await body(Uri.parse('http://127.0.0.1:${server.port}/latest'));
  } finally {
    await serving.cancel();
    await server.close(force: true);
  }
}

Future<void> reply(
  HttpRequest request,
  Object? json, {
  int status = 200,
}) async {
  request.response
    ..statusCode = status
    ..write(jsonEncode(json));
  await request.response.close();
}

void main() {
  const version = AppVersion(0, 4, 0);

  group('versions', () {
    test('compare by number, not by text', () {
      expect(const AppVersion(0, 10, 0) > const AppVersion(0, 9, 9), isTrue);
      expect(const AppVersion(1, 0, 0) > const AppVersion(0, 99, 99), isTrue);
      expect(const AppVersion(0, 2, 10) > const AppVersion(0, 2, 9), isTrue);
      expect(const AppVersion(0, 2, 1) > const AppVersion(0, 2, 1), isFalse);
      expect(const AppVersion(0, 2, 0) > const AppVersion(0, 2, 1), isFalse);
    });

    test('are read only in their plain form', () {
      expect(AppVersion.tryParse('v0.4.0'), version);
      expect(AppVersion.tryParse('0.4.0'), version);
      expect('${AppVersion.tryParse('v00.04.0')}', '0.4.0');
      for (final odd in [
        null,
        4,
        ['v0.4.0'],
        '',
        'v0.4',
        'V0.4.0',
        'vv0.4.0',
        '0.4.0.0',
        '0.4.0-beta',
        '0.4.0+5',
        ' 0.4.0',
        '0.4.0\n',
        '0.4.0\nx',
        '-1.4.0',
        '0.12345.0',
        '٠.٤.٠',
        'https://example.com/0.4.0',
      ]) {
        expect(AppVersion.tryParse(odd), isNull, reason: '$odd');
      }
    });
  });

  group("GitHub's answer", () {
    test('gives its version', () {
      expect(
        parseLatestRelease(
          '{"tag_name": "v0.4.0", "draft": false, "prerelease": false, '
          '"html_url": "https://example.com", "body": "Hello"}',
        ),
        version,
      );
    });

    test('is ignored when it is not a normal release', () {
      for (final body in [
        '',
        'not json',
        'null',
        '"v0.4.0"',
        '[{"tag_name": "v0.4.0"}]',
        '{}',
        '{"tag_name": null}',
        '{"tag_name": {"a": 1}}',
        '{"tag_name": "nightly"}',
        '{"tag_name": "v0.4.0", "draft": true}',
        '{"tag_name": "v0.4.0", "prerelease": true}',
        '[' * 100000,
      ]) {
        expect(parseLatestRelease(body), isNull, reason: body);
      }
    });
  });

  group('the request', () {
    test('says nothing about this device', () async {
      late HttpHeaders headers;
      late String method;
      await withServer((request) {
        headers = request.headers;
        method = request.method;
        return reply(request, {'tag_name': 'v0.4.0'});
      }, (address) async => expect(await readLatestRelease(address), version));
      final sent = <String, String>{};
      headers.forEach((name, values) => sent[name] = values.join(','));
      expect(method, 'GET');
      expect(sent.remove('host'), startsWith('127.0.0.1'));
      expect(sent.remove('content-length') ?? '0', '0');
      expect(sent, {
        'user-agent': 'Way2Go',
        'accept': 'application/vnd.github+json',
        'accept-encoding': 'identity',
        'connection': 'close',
      });
    });

    test('takes only status 200, and follows no redirect', () async {
      for (final status in [201, 301, 302, 307, 403, 404, 429, 500]) {
        var requests = 0;
        await withServer((request) {
          requests++;
          request.response.headers.set('location', '/elsewhere');
          return reply(request, {'tag_name': 'v0.4.0'}, status: status);
        }, (address) async => expect(await readLatestRelease(address), isNull));
        expect(requests, 1, reason: '$status');
      }
    });

    test('gives up on an answer that says it is too long', () async {
      await withServer((request) async {
        request.response.contentLength = maxReleaseBytes + 1;
        request.response.write('{"tag_name": "v0.4.0"}');
        await request.response.flush();
      }, (address) async => expect(await readLatestRelease(address), isNull));
    });

    test('stops reading an answer that goes on and on', () async {
      var sent = 0;
      final chunk = utf8.encode(' ' * 16384);
      await withServer((request) async {
        request.response.bufferOutput = false;
        // Ten times the limit. A hang-up is not reported here, so the loop needs an end.
        for (; sent < 10 * maxReleaseBytes; sent += chunk.length) {
          request.response.add(chunk);
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        request.response.write('{"tag_name": "v0.4.0"}');
        await request.response.close();
      }, (address) async => expect(await readLatestRelease(address), isNull));
      expect(sent, lessThan(10 * maxReleaseBytes), reason: 'it hung up early');
    });

    test('reads an answer just under the limit', () async {
      final json = '{"tag_name": "v0.4.0"}'.padRight(maxReleaseBytes);
      await withServer((request) async {
        request.response.write(json);
        await request.response.close();
      }, (address) async => expect(await readLatestRelease(address), version));
    });

    test('does not wait for a slow answer', () async {
      const timeout = Duration(milliseconds: 300);
      // One that never comes, and one that drips so that no single read takes long.
      for (final drip in [false, true]) {
        final done = Completer<void>();
        final watch = Stopwatch()..start();
        await withServer(
          (request) async {
            request.response.bufferOutput = false;
            while (!done.isCompleted) {
              if (drip) request.response.write(' ');
              await request.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          },
          (address) async {
            expect(await readLatestRelease(address, timeout: timeout), isNull);
            done.complete();
          },
        );
        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      }
    });

    test('fails quietly when there is nothing to connect to', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      expect(
        await readLatestRelease(Uri.parse('http://127.0.0.1:$port/')),
        isNull,
      );
    });
  });

  // The update check compares the running version, which comes from app/rust/Cargo.toml, with
  // the release tag, which comes from pubspec.yaml.
  test('every part of Way2Go has the same version', () {
    String versionIn(String path) => RegExp(
      r'^version(?:: *| *= *")(\d+\.\d+\.\d+)',
      multiLine: true,
    ).firstMatch(File(path).readAsStringSync())!.group(1)!;
    final version = versionIn('pubspec.yaml');
    for (final crate in ['rust', '../core', '../cli']) {
      expect(versionIn('$crate/Cargo.toml'), version, reason: crate);
    }
  });
}
