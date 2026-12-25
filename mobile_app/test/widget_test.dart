import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:mobile_app/main.dart';
import 'package:mobile_app/services/auth_service.dart';

class _FakeAuthService extends Fake implements AuthService {
  @override
  Future<AuthSession?> restoreSession() async => null;

  @override
  void dispose() {}
}

void main() {
  testWidgets('Renders officer-only badge login screen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(KochiTacticalApp(authService: _FakeAuthService()));
    await tester.pumpAndSettle();

    expect(find.text('Kochi City Police'), findsOneWidget);
    expect(find.text('Field Officer Tactical Terminal'), findsOneWidget);
    expect(find.text('Badge No / Callsign'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
    expect(find.text('Sign Up'), findsNothing);
  });
}
