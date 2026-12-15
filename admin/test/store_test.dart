import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixora_admin/main.dart';
import 'package:pixora_admin/store.dart';
import 'package:pixora_license/pixora_license.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('issued codes verify for the device, and the row maths', () async {
    final (seed, pub) = await GiftCode.newKey();
    SharedPreferences.setMockInitialValues({'seed': base64Encode(seed)});
    final store = await AdminStore.load();
    expect(store.hasKey, isTrue);
    const device = 'ABCD-EFGH-JKMN';
    final c = await store.issue(
      name: 'احمد',
      contact: '+93 700 000 000',
      device: device,
      model: 'Samsung A54',
      plan: LicensePlan.monthly,
      days: 30,
      price: 200,
      paid: false,
      notes: '',
    );
    final r = await GiftCode.check(c.code, pub, device);
    expect(r.error, isNull);
    expect(r.license!.days, 30);
    final other = await GiftCode.check(c.code, pub, 'ZZZZ-ZZZZ-ZZZZ');
    expect(other.error, CodeError.otherDevice);

    final later = c.issued.add(const Duration(days: 10, hours: 2));
    expect(c.usedDays(later), 10);
    expect(c.leftDays(later), 20);
    expect(c.activeAt(c.issued.add(const Duration(days: 31))), isFalse);
    expect(store.csv(later), contains('احمد'));

    // Reloaded from storage.
    final again = await AdminStore.load();
    expect(again.customers.single.code, c.code);
  });

  test('a key that is not Pixora\'s is refused', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await AdminStore.load();
    final (seed, _) = await GiftCode.newKey();
    expect(await store.importKey('PRIVATE ${base64Encode(seed)}'), 'mismatch');
    expect(await store.importKey('nonsense'), 'bad');
    expect(store.hasKey, isFalse);
  });

  testWidgets('the app opens on the generate tab', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final store = await AdminStore.load();
    await tester.pumpWidget(AdminApp(store: store));
    await tester.pumpAndSettle();
    expect(find.text('د ډالۍ کوډ جوړول'), findsWidgets);
    await tester.tap(find.byIcon(Icons.groups_outlined));
    await tester.pumpAndSettle();
    expect(find.text('تر اوسه هیڅ کوډ نه دی جوړ شوی'), findsOneWidget);
  });
}
