import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'relay_models.dart';

/// Dónde guarda el servidor sus datos.
abstract class RelayStorage {
  Future<Map<String, Account>> loadAccounts();
  Future<void> saveAccounts(Map<String, Account> accounts);
  Future<Map<String, List<StoredMessage>>> loadInboxes();
  Future<void> saveInbox(String id, List<StoredMessage> messages);
  Future<void> appendPayment(Map<String, dynamic> record);
}

/// Todo en memoria (se pierde al apagar). Sirve para pruebas.
class MemoryStorage implements RelayStorage {
  @override
  Future<Map<String, Account>> loadAccounts() async => {};

  @override
  Future<void> saveAccounts(Map<String, Account> accounts) async {}

  @override
  Future<Map<String, List<StoredMessage>>> loadInboxes() async => {};

  @override
  Future<void> saveInbox(String id, List<StoredMessage> messages) async {}

  @override
  Future<void> appendPayment(Map<String, dynamic> record) async {}
}

/// Guarda todo en archivos dentro de una carpeta.
///
/// - accounts.json: las cuentas (solo llaves públicas y tipo de cuenta)
/// - inbox_<ID>.json: mensajes cifrados pendientes de cada cuenta
/// - payments.jsonl: un renglón por cada activación o renovación de Gold
///
/// Cada archivo se escribe a medias y luego se renombra, para que un corte
/// de luz no lo deje roto.
class FileStorage implements RelayStorage {
  final Directory dir;
  Future<void> _chain = Future<void>.value();

  FileStorage(String path) : dir = Directory(path);

  String _path(String name) => '${dir.path}${Platform.pathSeparator}$name';

  Future<void> _enqueue(Future<void> Function() job) {
    final run = _chain.then((_) => job());
    _chain = run.catchError((_) {});
    return run;
  }

  Future<void> _write(String name, String content) {
    return _enqueue(() async {
      await dir.create(recursive: true);
      final target = File(_path(name));
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(target.path);
    });
  }

  @override
  Future<Map<String, Account>> loadAccounts() async {
    final file = File(_path('accounts.json'));
    if (!await file.exists()) return {};
    // Si el archivo está dañado se deja que falle: es mejor no encender
    // que arrancar vacío y pisar los datos.
    final data = jsonDecode(await file.readAsString());
    final out = <String, Account>{};
    if (data is Map<String, dynamic>) {
      data.forEach((id, value) {
        if (value is Map<String, dynamic>) {
          final account = Account.fromJson(value);
          if (account != null) out[id] = account;
        }
      });
    }
    return out;
  }

  @override
  Future<void> saveAccounts(Map<String, Account> accounts) {
    final data = {
      for (final e in accounts.entries) e.key: e.value.toJson(),
    };
    return _write('accounts.json', jsonEncode(data));
  }

  @override
  Future<Map<String, List<StoredMessage>>> loadInboxes() async {
    final out = <String, List<StoredMessage>>{};
    if (!await dir.exists()) return out;
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!name.startsWith('inbox_') || !name.endsWith('.json')) continue;
      final id = name.substring(6, name.length - 5);
      final data = jsonDecode(await entity.readAsString());
      final list = <StoredMessage>[];
      if (data is List) {
        for (final item in data) {
          if (item is Map<String, dynamic>) {
            final m = StoredMessage.fromJson(item);
            if (m != null) list.add(m);
          }
        }
      }
      if (list.isNotEmpty) out[id] = list;
    }
    return out;
  }

  @override
  Future<void> saveInbox(String id, List<StoredMessage> messages) {
    final name = 'inbox_$id.json';
    if (messages.isEmpty) {
      return _enqueue(() async {
        final file = File(_path(name));
        if (await file.exists()) await file.delete();
      });
    }
    return _write(
      name,
      jsonEncode(messages.map((m) => m.toJson()).toList()),
    );
  }

  @override
  Future<void> appendPayment(Map<String, dynamic> record) {
    return _enqueue(() async {
      await dir.create(recursive: true);
      await File(_path('payments.jsonl')).writeAsString(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
        flush: true,
      );
    });
  }
}