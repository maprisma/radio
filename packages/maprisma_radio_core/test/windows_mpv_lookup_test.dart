import 'dart:io';

import 'package:maprisma_radio_core/src/mpv_player.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'finds WinGet mpv with stale PATH and prefers an explicit PATH install',
    () {
      final root = Directory.systemTemp.createTempSync('radio-mpv-');
      addTearDown(() => root.deleteSync(recursive: true));
      final env = {'PATH': '', 'ProgramFiles': root.path};
      expect(findMpvExecutable(env), isNull);
      final installed = File(
        p.join(
          root.path,
          'WinGet',
          'Packages',
          'mpv-player.mpv-CI.MSVC_Microsoft.Winget.Source_8wekyb3d8bbwe',
          'mpv.exe',
        ),
      );
      installed.createSync(recursive: true);
      expect(findMpvExecutable(env), installed.path);
      final preferred = File(p.join(root.path, 'bin', 'mpv.exe'));
      preferred.createSync(recursive: true);
      env['PATH'] = preferred.parent.path;
      expect(findMpvExecutable(env), preferred.path);
    },
    skip: !Platform.isWindows,
  );
}
