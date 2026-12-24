import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/widgets/rename_rule_sheet.dart';

void main() {
  test('suggests the part of a bank descriptor before the digits', () {
    expect(RenameRuleSheet.suggestMatch('COT*HTL844-422-6922MA'), 'COT*HTL');
    expect(RenameRuleSheet.suggestMatch('COT*FLT844-422-6922MA'), 'COT*FLT');
    expect(RenameRuleSheet.suggestMatch('SQ *COFFEE SHOP 8675309 BROOKLYN NY'), 'SQ *COFFEE SHOP');
    expect(RenameRuleSheet.suggestMatch('WHOLEFDS MKT #10289'), 'WHOLEFDS MKT');
    expect(RenameRuleSheet.suggestMatch('AMAZON MKTPLACE PMTS'), 'AMAZON MKTPLACE PMTS');
  });

  test('falls back to the whole text when nothing useful comes before the digits', () {
    expect(RenameRuleSheet.suggestMatch('7-ELEVEN 1234'), '7-ELEVEN 1234');
    expect(RenameRuleSheet.suggestMatch('  12345  '), '12345');
  });
}
