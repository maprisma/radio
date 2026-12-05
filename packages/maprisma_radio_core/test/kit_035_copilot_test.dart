// maprisma-kit v0.3.5 (0.9.12): GitHub Copilot from the kit catalog also gets --deny-tool=read and
// --disable-builtin-mcps, and an installed helpers.json of Maprisma 2.2.5 or older (catalog
// version 6, without those flags) is not used in its place. Maprisma Radio still never asks
// Copilot (the MCP servers of the user's own Copilot settings cannot all be switched off).
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' as kit;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _oldCopilot = [
  'copilot', '-s', '--no-ask-user', '--deny-tool=shell', '--deny-tool=write', '--deny-tool=url', '--deny-tool=memory',
];

void main() {
  late Directory t;
  final savedCatalog = kit.systemHelpersCatalog;

  setUp(() {
    t = Directory.systemTemp.createTempSync('radio-kit035-');
    kit.systemHelpersCatalog = p.join(t.path, 'missing-helpers.json');
  });

  tearDown(() {
    kit.systemHelpersCatalog = savedCatalog;
    t.deleteSync(recursive: true);
  });

  test('Copilot denies file reads and its built-in MCP servers, and is still not asked', () {
    expect(radioHelperArgvTemplate('copilot'), [
      'copilot', '-s', '--no-ask-user', '--deny-tool=shell', '--deny-tool=write', '--deny-tool=read',
      '--deny-tool=url', '--deny-tool=memory', '--disable-builtin-mcps',
    ]);
    expect(radioHelperSealed('copilot'), isFalse);
  });

  test("Maprisma 2.2.5's installed catalog (version 6, old Copilot argv) is not picked", () {
    File(p.join(t.path, 'helpers.json')).writeAsStringSync(jsonEncode({
      'version': 6,
      'helpers': [
        {
          'id': 'copilot',
          'name': 'GitHub Copilot',
          'command': 'copilot',
          'ask': {'argv': _oldCopilot, 'stdin': true},
          'task': null,
          'verified': false,
        },
      ],
    }));
    kit.systemHelpersCatalog = p.join(t.path, 'helpers.json');
    expect(radioHelperArgvTemplate('copilot'), containsAll(['--deny-tool=read', '--disable-builtin-mcps']));
  });
}
