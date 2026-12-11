import 'dart:io';

import 'package:path/path.dart' as p;

/// Non-executing filesystem status of optional external tools (`yt-dlp`, `whisper.cpp`).
///
/// Never spawns a subprocess while features are disabled (preserving strict opt-out).
class ToolInstallStatus {
  const ToolInstallStatus({
    required this.installed,
    this.binaryPath,
    this.version,
  });

  final bool installed;
  final String? binaryPath;
  final String? version;
}

/// Detected local Whisper STT binary and multilingual GGML models across
/// shared Maprisma directories (`maprisma-voice` / `maprisma/whisper` / `voxtype`).
class WhisperSetupStatus {
  const WhisperSetupStatus({
    required this.binaryPath,
    required this.modelPaths,
    this.cliPath,
    this.ffmpegPath,
  });

  final String? binaryPath;
  final String? cliPath;
  final String? ffmpegPath;
  final List<String> modelPaths;

  bool get hasBinary =>
      (cliPath != null && cliPath!.isNotEmpty) ||
      (binaryPath != null && binaryPath!.isNotEmpty);
  bool get hasCli => cliPath != null && cliPath!.isNotEmpty;
  bool get hasFfmpeg => ffmpegPath != null && ffmpegPath!.isNotEmpty;
  bool get hasModel => modelPaths.isNotEmpty;
  bool get ready => hasCli && hasFfmpeg && hasModel;

  /// Picks the highest-quality multilingual GGML model available (preferring
  /// large-v3-turbo > large > medium > small > base, avoiding `.en` when
  /// multilingual models exist).
  String? get bestMultilingualModelPath {
    if (modelPaths.isEmpty) return null;
    int score(String path) {
      final name = p.basename(path).toLowerCase();
      final isEnglishOnly = name.contains('.en.');
      var s = isEnglishOnly ? 0 : 100;
      if (name.contains('large-v3-turbo')) {
        s += 50;
      } else if (name.contains('large')) {
        s += 40;
      } else if (name.contains('medium')) {
        s += 30;
      } else if (name.contains('small')) {
        s += 20;
      } else if (name.contains('base')) {
        s += 10;
      }
      return s;
    }

    var best = modelPaths.first;
    var bestScore = score(best);
    for (final m in modelPaths.skip(1)) {
      final sc = score(m);
      if (sc > bestScore) {
        best = m;
        bestScore = sc;
      }
    }
    return best;
  }

  List<String> get modelNames => [
    for (final m in modelPaths) p.basename(m),
  ];
}

String? _findOnPath(String binaryName, Map<String, String> env) {
  final pathVar = env['PATH'] ?? '';
  if (pathVar.isEmpty) return null;
  for (final dir in pathVar.split(':')) {
    if (dir.isEmpty) continue;
    final candidate = p.join(dir, binaryName);
    final type = FileSystemEntity.typeSync(candidate, followLinks: true);
    if (type == FileSystemEntityType.file) {
      try {
        final mode = File(candidate).statSync().mode;
        if ((mode & 0x49) != 0) return candidate; // any execute bit set
      } on FileSystemException {
        continue;
      }
    }
  }
  return null;
}

/// Pure filesystem `$PATH` check for `yt-dlp` (executes nothing).
ToolInstallStatus detectYtDlpOnPath({Map<String, String>? env}) {
  final e = env ?? Platform.environment;
  final found = _findOnPath('yt-dlp', e);
  return ToolInstallStatus(installed: found != null, binaryPath: found);
}

/// Queries `yt-dlp --version` with a strict timeout; call ONLY when YouTube
/// audio is enabled or the user explicitly clicks "Check".
Future<ToolInstallStatus> probeYtDlpVersion({
  Map<String, String>? env,
  Duration timeout = const Duration(seconds: 3),
}) async {
  final status = detectYtDlpOnPath(env: env);
  if (!status.installed || status.binaryPath == null) return status;
  try {
    final res = await Process.run(
      status.binaryPath!,
      const ['--version'],
      includeParentEnvironment: false,
      environment: {
        'PATH': (env ?? Platform.environment)['PATH'] ?? '/usr/bin:/bin',
        'LANG': 'C',
      },
    ).timeout(timeout);
    if (res.exitCode == 0) {
      final line = (res.stdout?.toString() ?? '').trim().split('\n').first.trim();
      final clean = line.length > 40 ? line.substring(0, 40) : line;
      return ToolInstallStatus(
        installed: true,
        binaryPath: status.binaryPath,
        version: clean.isNotEmpty ? clean : null,
      );
    }
  } on Object {
    // Fall back to path-only installed status if version probe times out.
  }
  return status;
}

/// Pure filesystem check for `whisper-server` / `whisper-cli` and multilingual
/// GGML `.bin` models shared with Maprisma Dictation.
WhisperSetupStatus detectWhisperSetup({Map<String, String>? env}) {
  final e = env ?? Platform.environment;
  final home = e['HOME'] ?? '';
  final xdgData = (e['XDG_DATA_HOME']?.isNotEmpty == true)
      ? e['XDG_DATA_HOME']!
      : (home.isNotEmpty ? p.join(home, '.local', 'share') : '');

  String? bin;
  String? cli;
  if (xdgData.isNotEmpty) {
    final managedServer = p.join(
      xdgData,
      'maprisma-voice',
      'whisper.cpp',
      'bin',
      'whisper-server',
    );
    if (File(managedServer).existsSync()) bin = managedServer;
    final managedCli = p.join(
      xdgData,
      'maprisma-voice',
      'whisper.cpp',
      'bin',
      'whisper-cli',
    );
    if (File(managedCli).existsSync()) cli = managedCli;
  }
  cli ??= _findOnPath('whisper-cli', e);
  bin ??= _findOnPath('whisper-server', e) ?? cli;
  final ffmpeg = _findOnPath('ffmpeg', e);

  final modelDirs = <String>[
    if (xdgData.isNotEmpty) ...[
      p.join(xdgData, 'maprisma', 'whisper', 'models'),
      p.join(xdgData, 'maprisma-voice', 'models'),
      p.join(xdgData, 'voxtype', 'models'),
    ],
    if (home.isNotEmpty) p.join(home, '.cache', 'whisper'),
  ];

  final seen = <String>{};
  final models = <String>[];
  for (final dirPath in modelDirs) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) continue;
    try {
      for (final ent in dir.listSync(followLinks: false)) {
        final name = p.basename(ent.path);
        if (!name.startsWith('ggml-') || !name.endsWith('.bin')) continue;
        final type = FileSystemEntity.typeSync(ent.path, followLinks: true);
        if (type != FileSystemEntityType.file) continue;
        if (seen.add(name)) {
          models.add(ent.path);
        }
      }
    } on FileSystemException {
      continue;
    }
  }
  models.sort();
  return WhisperSetupStatus(
    binaryPath: bin,
    cliPath: cli,
    ffmpegPath: ffmpeg,
    modelPaths: models,
  );
}

/// Copyable distro install commands shown in Settings when `yt-dlp` is missing.
const List<({String distro, String command})> ytDlpInstallCommands = [
  (distro: 'Arch / CachyOS / Omarchy', command: 'sudo pacman -S yt-dlp'),
  (distro: 'Fedora', command: 'sudo dnf install yt-dlp'),
  (distro: 'Debian / Ubuntu', command: 'sudo apt install yt-dlp'),
  (distro: 'Universal (pipx)', command: 'pipx install yt-dlp'),
];
