import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/features/editor/editor_scope.dart';

void main() {
  test('the hand returns to the tool it interrupted', () {
    final ui = EditorUiState();
    ui.panel = ToolPanel.warp;
    expect(ui.mode, ToolMode.warp);
    ui.toggleHand();
    expect(ui.mode, ToolMode.hand);
    expect(ui.panel, ToolPanel.warp);
    ui.toggleHand();
    expect(ui.mode, ToolMode.warp);
    expect(ui.panel, ToolPanel.warp);

    ui.panel = ToolPanel.selection;
    ui.mode = ToolMode.hand;
    expect(ui.panel, ToolPanel.selection, reason: 'panel stays open');
    ui.toggleHand();
    expect(ui.mode, ToolMode.select);
    ui.dispose();
  });
}
