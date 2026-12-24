import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// What a phone keyboard does when someone types and then deletes: it sends the whole new text with the caret at its end.
Future<void> _ime(WidgetTester tester, String text) async {
  tester.testTextInput.updateEditingValue(TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length)));
  await tester.pump();
}

EditableTextState _editable(WidgetTester tester, Finder field) =>
    tester.state<EditableTextState>(find.descendant(of: field, matching: find.byType(EditableText)));

/// Types "123" into [field], then deletes one character at a time down to empty, then types again. After every step the field must
/// still have focus, keep the text it was given and keep a valid caret at the end of it. A field that loses focus (the keyboard
/// closes) or whose caret is reset to "none" (what assigning `controller.text = …` while typing does) makes the person tap it again
/// after every deletion.
Future<void> expectCaretSurvivesDeleting(WidgetTester tester, Finder field, {String label = 'field'}) async {
  await tester.ensureVisible(field);
  await tester.showKeyboard(field);
  await tester.pump();
  for (final text in ['1', '12', '123', '12', '1', '', '4', '45', '4']) {
    await _ime(tester, text);
    final state = _editable(tester, field);
    final sel = state.widget.controller.selection;
    expect(state.widget.focusNode.hasFocus, isTrue, reason: '$label lost focus after its text became "$text"');
    expect(state.widget.controller.text, text, reason: '$label changed what was typed ("$text")');
    expect(sel.isValid && sel.isCollapsed && sel.baseOffset == text.length, isTrue,
        reason: '$label has no caret at the end after its text became "$text" (selection $sel)');
  }
}

/// Runs [expectCaretSurvivesDeleting] on every text field currently on screen, using whatever the screen is showing.
/// [skip] lists keys of fields that are not free text (for example a search box that starts a request on every keystroke).
Future<int> expectEveryFieldKeepsItsCaret(WidgetTester tester, {Set<Key> skip = const {}}) async {
  final count = find.byType(TextField).evaluate().length;
  expect(count, greaterThan(0), reason: 'no text fields on screen to check');
  var checked = 0;
  for (var i = 0; i < count; i++) {
    final field = find.byType(TextField).at(i);
    final widget = tester.widget<TextField>(field);
    if (widget.key != null && skip.contains(widget.key)) continue;
    if (widget.enabled == false || widget.readOnly) continue;
    final name = widget.key?.toString() ?? widget.decoration?.labelText ?? widget.decoration?.hintText ?? 'text field #$i';
    await expectCaretSurvivesDeleting(tester, field, label: name);
    checked++;
  }
  return checked;
}
