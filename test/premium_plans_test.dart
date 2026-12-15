import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/premium/premium.dart';
import 'package:pixora_license/pixora_license.dart';

void main() {
  test('plans: dollars, yearly ≈ 40 % off, every feature gated', () {
    final [m, y, life] = Premium.plans;
    expect(m.priceText, r'$3');
    expect(y.priceText, r'$22');
    expect(y.savePercent, inInclusiveRange(38, 42));
    expect(life.plan, LicensePlan.lifetime);
    expect(PremiumPlan.money(22 / 12), r'$1.83');
    expect(Premium.featureOfEffect('gaussianBlur'), isNull);
    expect(Premium.featureOfEffect('blur'), isNull);
    expect(Premium.featureOfEffect('warp'), isNull);
    expect(Premium.featureOfEffect('motionBlur'), PremiumFeature.proBlur);
    expect(Premium.featureOfEffect('curves'), PremiumFeature.proColor);
    expect(Premium.locked, containsAll(PremiumFeature.values));
  });
}
