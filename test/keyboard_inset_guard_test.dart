import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/ui/widgets/keyboard_inset_guard.dart';

void main() {
  testWidgets('a keyboard inset without a focused field is ignored', (t) async {
    double? seen;
    final focus = FocusNode();
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(400, 800),
          viewInsets: EdgeInsets.only(bottom: 300),
        ),
        child: MaterialApp(
          home: KeyboardInsetGuard(
            child: Builder(
              builder: (context) {
                seen = MediaQuery.viewInsetsOf(context).bottom;
                return Scaffold(body: TextField(focusNode: focus));
              },
            ),
          ),
        ),
      ),
    );
    expect(seen, 0); // stale: nothing is being typed
    focus.requestFocus();
    await t.pump();
    expect(seen, 300); // a real keyboard for the focused field
    focus.unfocus();
    await t.pump();
    expect(seen, 0);
  });
}
