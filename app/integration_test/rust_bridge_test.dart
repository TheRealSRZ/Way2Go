import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:way2go/src/rust/api/device.dart';
import 'package:way2go/src/rust/frb_generated.dart';

/// Runs on a real device or emulator: `flutter test integration_test`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => RustLib.init());

  test('creates a hybrid identity and reloads it from its secret', () async {
    final created = await createIdentity();
    expect(created.fingerprint, hasLength(64));
    final reloaded = await identityFingerprint(secret: created.secret);
    expect(reloaded, created.fingerprint);
  });

  test('verification code is the same from both sides', () async {
    final a = await createIdentity();
    final b = await createIdentity();
    expect(
      verificationCodeFor(mine: a.fingerprint, theirs: b.fingerprint),
      verificationCodeFor(mine: b.fingerprint, theirs: a.fingerprint),
    );
  });
}
