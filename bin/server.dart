import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:key_server/relay_server.dart';

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  final port = args.isNotEmpty ? int.tryParse(args.first) ?? 8080 : 8080;
  final dataDir = env['KEY_DATA_DIR'] ?? 'data';
  final trustProxy = env['KEY_TRUST_PROXY'] == '1';

  final adminKey = await _adminKey(dataDir, env['KEY_ADMIN_KEY']);

  final server = RelayServer(
    storage: FileStorage(dataDir),
    adminKey: adminKey,
    trustProxy: trustProxy,
  );
  final used = await server.start(port: port);

  print('KEY relay encendido en el puerto $used');
  print('Los datos se guardan en la carpeta: $dataDir');
  print('Para apagarlo presiona Ctrl+C.');
}

/// La clave del administrador: de la variable KEY_ADMIN_KEY, o de un archivo
/// (admin_key.txt) que se crea solo la primera vez.
Future<String> _adminKey(String dataDir, String? fromEnv) async {
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;

  final file = File('$dataDir${Platform.pathSeparator}admin_key.txt');
  if (await file.exists()) {
    final saved = (await file.readAsString()).trim();
    if (saved.isNotEmpty) return saved;
  }

  final rnd = Random.secure();
  final bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
  final key = base64Url.encode(bytes).replaceAll('=', '');
  await Directory(dataDir).create(recursive: true);
  await file.writeAsString(key, flush: true);
  print('Se creó tu clave de administrador (guárdala, solo tú la debes tener):');
  print(key);
  print('También queda en el archivo: ${file.path}');
  return key;
}