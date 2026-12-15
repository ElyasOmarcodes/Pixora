import 'dart:convert';

import 'package:pixora_license/pixora_license.dart';

/// Prints a new signing key: the private seed (keep it secret: it goes in
/// the admin app only) and the public key (built into Pixora).
Future<void> main() async {
  final (seed, pub) = await GiftCode.newKey();
  // ignore: avoid_print
  print('PRIVATE ${base64Encode(seed)}');
  // ignore: avoid_print
  print('PUBLIC ${base64Encode(pub)}');
}
