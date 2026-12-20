import 'package:flutter_test/flutter_test.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/home_screen.dart';
import 'package:way2go/src/identity_store.dart';

void main() {
  const fingerprint =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

  testWidgets('home screen shows this device and an empty nearby list', (
    tester,
  ) async {
    await tester.pumpWidget(
      const Way2GoApp(
        device: DeviceInfo(name: 'Test PC', fingerprint: fingerprint),
        cryptoSummary: 'w2g-pq1: test',
      ),
    );

    expect(find.text('Test PC'), findsOneWidget);
    expect(
      find.text('0123 4567 89AB CDEF 0123 4567 89AB CDEF'),
      findsOneWidget,
    );
    expect(find.text('No devices found yet'), findsOneWidget);
  });

  test('groupFingerprint handles short input', () {
    expect(groupFingerprint('abcdef'), 'ABCD EF');
  });
}
