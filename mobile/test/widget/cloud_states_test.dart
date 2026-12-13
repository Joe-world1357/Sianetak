import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sianetak_customer/features/auth/domain/auth_models.dart';

import '../support/fakes.dart';
import '../support/pump_app.dart';

void main() {
  testWidgets('starting without a connection says so and retries', (
    tester,
  ) async {
    final auth = FakeAuthRepository()..offline = true;
    final harness = TestHarness(auth: auth, signedIn: true);
    await pumpApp(tester, harness: harness);
    expect(find.text('أنت غير متصل'), findsOneWidget);
    expect(find.text('تسجيل الدخول'), findsNothing);

    auth.offline = false;
    await tester.tap(find.text('حاول مرة أخرى'));
    await tester.pumpAndSettle();
    expect(find.text('أنت غير متصل'), findsNothing);
    expect(find.text('الرئيسية'), findsOneWidget);
  });

  testWidgets('an admin can disable and re-enable a customer account', (
    tester,
  ) async {
    final admin = FakeAdminRepository()
      ..accounts.add({
        'id': 'c1',
        'name': 'منى',
        'email': 'mona@example.com',
        'phone': '+201112345678',
        'role': 'customer',
        'disabled': false,
      });
    await pumpApp(
      tester,
      harness: TestHarness(
        auth: FakeAuthRepository(role: UserRole.admin),
        admin: admin,
        signedIn: true,
      ),
    );
    await tester.tap(find.byIcon(Icons.manage_accounts_outlined));
    await tester.pumpAndSettle();
    expect(find.text('منى'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'إيقاف'));
    await tester.pumpAndSettle();
    expect(admin.disabledCalls, [('c1', true)]);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(admin.disabledCalls.last, ('c1', false));
  });

  testWidgets('an empty catalog offers to load the starting catalog', (
    tester,
  ) async {
    final admin = FakeAdminRepository();
    await pumpApp(
      tester,
      harness: TestHarness(
        auth: FakeAuthRepository(role: UserRole.admin),
        admin: admin,
        signedIn: true,
      ),
    );
    await tester.tap(find.byIcon(Icons.manage_accounts_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الخدمات'));
    await tester.pumpAndSettle();
    expect(find.text('دليل الخدمات فارغ.'), findsOneWidget);
    await tester.tap(find.text('تحميل الدليل المبدئي'));
    await tester.pumpAndSettle();
    expect(admin.seedCalls, 1);
  });
}
