import 'package:flutter_test/flutter_test.dart';
import 'package:webrtc_flutter_test/main.dart';
import 'package:webrtc_flutter_test/services/auth_service.dart';

void main() {
  testWidgets('Login page shows test accounts', (WidgetTester tester) async {
    await tester.pumpWidget(const VoiceChannelApp());
    expect(find.text('Voice Channel'), findsOneWidget);
    expect(find.text('zaid / user123'), findsOneWidget);
    expect(find.text('asem / user123'), findsOneWidget);
  });

  test('Auth validates test users', () {
    expect(AuthService.validate('zaid', 'user123'), 'zaid');
    expect(AuthService.validate('asem', 'user123'), 'asem');
    expect(AuthService.validate('zaid', 'wrong'), isNull);
  });
}
