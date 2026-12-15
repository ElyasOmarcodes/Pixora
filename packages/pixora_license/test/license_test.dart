import 'package:pixora_license/pixora_license.dart';
import 'package:test/test.dart';

void main() {
  test('device codes are stable, formatted and parse back', () async {
    final a = await DeviceCode.of('a1b2c3d4e5f60718');
    final b = await DeviceCode.of('a1b2c3d4e5f60718');
    expect(a, b);
    expect(a, matches(RegExp(r'^[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}$')));
    expect(DeviceCode.normalize(a.toLowerCase()), a.replaceAll('-', ''));
    expect(DeviceCode.find('Pixora Premium\nDevice: $a\nPlan: yearly'), a.replaceAll('-', ''));
  });

  test('a signed code activates its own phone only, until it expires', () async {
    final (seed, pub) = await GiftCode.newKey();
    final phone = await DeviceCode.of('phone-1');
    final other = await DeviceCode.of('phone-2');
    final issued = DateTime.utc(2026, 12, 1);
    final code = await GiftCode.create(
      License(plan: LicensePlan.yearly, device: phone, issued: issued, days: 365, serial: 42),
      seed,
    );
    expect(code, startsWith('PXR1-'));
    final ok = await GiftCode.check(code, pub, phone, now: DateTime.utc(2027, 3, 1));
    expect(ok.ok, isTrue);
    expect(ok.license!.plan, LicensePlan.yearly);
    expect(ok.license!.daysLeft(DateTime.utc(2027, 3, 1)), 275);
    // Pasted with spaces, lower case, as a link: still fine.
    final messy = 'pixora://activate?code=${code.toLowerCase().replaceAll('-', ' ')}';
    expect((await GiftCode.check(messy, pub, phone, now: DateTime.utc(2027))).ok, isTrue);
    expect((await GiftCode.check(code, pub, other)).error, CodeError.otherDevice);
    expect(
      (await GiftCode.check(code, pub, phone, now: DateTime.utc(2028))).error,
      CodeError.expired,
    );
    // One changed character breaks the signature.
    final i = code.length - 3;
    final forged = code.replaceRange(i, i + 1, code[i] == 'A' ? 'B' : 'A');
    expect((await GiftCode.check(forged, pub, phone)).ok, isFalse);
    // Another key cannot make codes for this app.
    final (seed2, _) = await GiftCode.newKey();
    final fake = await GiftCode.create(
      License(plan: LicensePlan.lifetime, device: phone, issued: issued, days: 0, serial: 1),
      seed2,
    );
    expect((await GiftCode.check(fake, pub, phone)).error, CodeError.badSignature);
  });

  test('lifetime codes never expire', () async {
    final (seed, pub) = await GiftCode.newKey();
    final phone = await DeviceCode.of('x');
    final code = await GiftCode.create(
      License(plan: LicensePlan.lifetime, device: phone, issued: DateTime.utc(2026), days: 0, serial: 7),
      seed,
    );
    final r = await GiftCode.check(code, pub, phone, now: DateTime.utc(2099));
    expect(r.ok, isTrue);
    expect(r.license!.lifetime, isTrue);
    expect(await GiftCode.publicKeyOf(seed), pub);
  });
}
