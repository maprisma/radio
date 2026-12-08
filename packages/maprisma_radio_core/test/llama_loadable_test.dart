// Only models llama-server can load become helpers: a llama.cpp router also lists models.ini
// presets without a model file. A fake /v1/models server on loopback, no real llama-server.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' show LocalServerModels;
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<HttpServer> _modelsServer(List<Map<String, Object?>> rows) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    if (req.uri.path == '/v1/models') {
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'object': 'list', 'data': rows}));
    } else {
      req.response.statusCode = 404;
    }
    await req.response.close();
  });
  return server;
}

const _preset = {
  'id': 'qwen3-8b',
  'source': 'preset',
  'status': {
    'value': 'unloaded',
    'args': ['llama-server', '--ctx-size', '8192', '--alias', 'qwen3-8b'],
  },
};

const _fromModelsDir = {
  'id': 'gemma-3-4b',
  'source': 'models_dir',
  'status': {
    'value': 'unloaded',
    'args': ['llama-server', '--model', '/models/gemma-3-4b.gguf'],
  },
};

void main() {
  late Directory home;
  late Directory config;

  setUp(() {
    home = Directory.systemTemp.createTempSync('radio-llama-home-');
    config = Directory(p.join(home.path, '.config'))..createSync();
  });
  tearDown(() => home.deleteSync(recursive: true));

  SystemRadioAskRunner runnerFor(HttpServer server) => SystemRadioAskRunner(
    home: home.path,
    environment: {'HOME': home.path, 'PATH': '/nonexistent'},
    configHome: config.path,
    llamaPort: server.port,
    lmStudioPort: 0,
    ollamaPort: 0,
  );

  test('presets without a model file: no llama helper, not-loadable state, folder with ~', () async {
    final server = await _modelsServer([_preset]);
    addTearDown(() => server.close(force: true));
    Directory(p.join(config.path, 'llama.cpp')).createSync();
    File(p.join(config.path, 'llama.cpp', 'server.env'))
        .writeAsStringSync('LLAMA_ARG_MODELS_DIR=${home.path}/models\n');

    final runner = runnerFor(server);
    final helpers = await runner.discoverHelpers();
    expect(helpers.where((h) => h.id.startsWith('llama:')), isEmpty);
    expect(runner.llamaModels, LocalServerModels.notLoadable);
    expect(runner.llamaModelsFolder(), '~/models');
    // Automatic skips llama.cpp: nothing to resolve to
    expect(resolveRadioAiHelper(helpers: readyRadioHelpers(helpers)), isNull);
  });

  test('a model from the models folder is a ready llama helper', () async {
    final server = await _modelsServer([_preset, _fromModelsDir]);
    addTearDown(() => server.close(force: true));

    final runner = runnerFor(server);
    final helpers = await runner.discoverHelpers();
    expect([for (final h in helpers) if (h.id.startsWith('llama:')) h.id], ['llama:gemma-3-4b']);
    expect(helpers.firstWhere((h) => h.id == 'llama:gemma-3-4b').ready, isTrue);
    expect(runner.llamaModels, LocalServerModels.loadable);
    expect(runner.llamaModelsFolder(), isNull); // no server.env
    expect(resolveRadioAiHelper(helpers: readyRadioHelpers(helpers))?.id, 'llama:gemma-3-4b');
  });

  test('a single-model server without status rows stays a helper', () async {
    final server = await _modelsServer([
      {'id': 'mistral-7b'},
    ]);
    addTearDown(() => server.close(force: true));
    final runner = runnerFor(server);
    final helpers = await runner.discoverHelpers();
    expect(helpers.map((h) => h.id), contains('llama:mistral-7b'));
    expect(runner.llamaModels, LocalServerModels.loadable);
  });
}
