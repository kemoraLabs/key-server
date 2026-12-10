import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:key_server/relay_server.dart';
import 'package:test/test.dart';

/// Una persona de prueba, con sus llaves.
class TestClient {
  final String id;
  final SimpleKeyPair edKey;
  final String ed;
  final String x;

  TestClient(this.id, this.edKey, this.ed, this.x);

  static Future<TestClient> create(String id) async {
    final edKey = await Ed25519().newKeyPair();
    final xKey = await X25519().newKeyPair();
    final ed = base64Encode((await edKey.extractPublicKey()).bytes);
    final x = base64Encode((await xKey.extractPublicKey()).bytes);
    return TestClient(id, edKey, ed, x);
  }

  Future<Map<String, dynamic>> registerBody() async {
    final sig = await Ed25519().sign(
      utf8.encode('KEY-register-v1|$id|$ed|$x'),
      keyPair: edKey,
    );
    return {'id': id, 'ed': ed, 'x': x, 'sig': base64Encode(sig.bytes)};
  }
}

late RelayServer server;
late int port;
late HttpClient http;

Future<(int, Map<String, dynamic>)> call(
  String method,
  String path, {
  Map<String, dynamic>? json,
  TestClient? as,
  int? timeOverride,
  String? sigOverride,
}) async {
  final bodyBytes = json == null ? <int>[] : utf8.encode(jsonEncode(json));
  final req = await http.openUrl(method, Uri.parse('http://127.0.0.1:$port$path'));

  if (as != null) {
    final time = '${timeOverride ?? DateTime.now().millisecondsSinceEpoch}';
    final message = await RelayServer.signingMessage(method, path, time, bodyBytes);
    final sig = await Ed25519().sign(message, keyPair: as.edKey);
    req.headers.set('x-key-id', as.id);
    req.headers.set('x-key-time', time);
    req.headers.set('x-key-sig', sigOverride ?? base64Encode(sig.bytes));
  }
  if (bodyBytes.isNotEmpty) {
    req.headers.contentType = ContentType.json;
    req.add(bodyBytes);
  }

  final res = await req.close();
  final text = await utf8.decodeStream(res);
  return (res.statusCode, jsonDecode(text) as Map<String, dynamic>);
}

Future<void> register(TestClient c) async {
  final (status, _) = await call('POST', '/register', json: await c.registerBody());
  expect(status, 200);
}

void main() {
  late TestClient ana;
  late TestClient beto;
  late TestClient carla;

  setUp(() async {
    server = RelayServer();
    port = await server.start(port: 0, localOnly: true);
    http = HttpClient();
    ana = await TestClient.create('AA-1111-2222');
    beto = await TestClient.create('BB-3333-4444');
    carla = await TestClient.create('CC-5555-6666');
  });

  tearDown(() async {
    http.close(force: true);
    await server.stop();
  });

  test('El servidor responde que está vivo', () async {
    final (status, body) = await call('GET', '/health');
    expect(status, 200);
    expect(body['ok'], true);
  });

  group('Registro', () {
    test('Se puede registrar y repetir el registro', () async {
      await register(ana);
      await register(ana);
    });

    test('Otro no puede quedarse con el ID de Ana', () async {
      await register(ana);
      final impostor = await TestClient.create(ana.id);
      final (status, _) =
          await call('POST', '/register', json: await impostor.registerBody());
      expect(status, 409);
    });

    test('Un registro con firma falsa se rechaza', () async {
      final body = await ana.registerBody();
      final otro = await beto.registerBody();
      body['sig'] = otro['sig'];
      final (status, _) = await call('POST', '/register', json: body);
      expect(status, 401);
    });

    test('Un ID con formato inválido se rechaza', () async {
      final raro = await TestClient.create('hola');
      final (status, _) =
          await call('POST', '/register', json: await raro.registerBody());
      expect(status, 400);
    });
  });

  group('Mensajes', () {
    test('Ana envía, Beto recibe y confirma', () async {
      await register(ana);
      await register(beto);

      final (sendStatus, sendBody) = await call(
        'POST',
        '/send',
        as: ana,
        json: {'to': beto.id, 'payload': 'TEXTO-CIFRADO-1'},
      );
      expect(sendStatus, 200);
      final mid = sendBody['mid'] as String;

      final (inboxStatus, inbox) = await call('GET', '/inbox', as: beto);
      expect(inboxStatus, 200);
      final messages = inbox['messages'] as List;
      expect(messages.length, 1);
      expect(messages[0]['from'], ana.id);
      expect(messages[0]['payload'], 'TEXTO-CIFRADO-1');
      expect(messages[0]['mid'], mid);

      // Mientras no confirme, el mensaje sigue ahí
      final (_, again) = await call('GET', '/inbox', as: beto);
      expect((again['messages'] as List).length, 1);

      final (ackStatus, ack) =
          await call('POST', '/ack', as: beto, json: {'mids': [mid]});
      expect(ackStatus, 200);
      expect(ack['removed'], 1);

      final (_, after) = await call('GET', '/inbox', as: beto);
      expect((after['messages'] as List), isEmpty);
    });

    test('Los mensajes llegan en el orden en que se enviaron', () async {
      await register(ana);
      await register(beto);
      for (var i = 0; i < 5; i++) {
        await call('POST', '/send', as: ana, json: {'to': beto.id, 'payload': 'm$i'});
      }
      final (_, inbox) = await call('GET', '/inbox', as: beto);
      final payloads = (inbox['messages'] as List).map((m) => m['payload']).toList();
      expect(payloads, ['m0', 'm1', 'm2', 'm3', 'm4']);
    });

    test('Cada quien ve solo su propia bandeja', () async {
      await register(ana);
      await register(beto);
      await register(carla);
      await call('POST', '/send', as: ana, json: {'to': beto.id, 'payload': 'solo-para-Beto'});

      final (_, deCarla) = await call('GET', '/inbox', as: carla);
      expect(deCarla['messages'], isEmpty);
      final (_, deAna) = await call('GET', '/inbox', as: ana);
      expect(deAna['messages'], isEmpty);
    });

    test('Carla no puede borrar los mensajes de Beto', () async {
      await register(ana);
      await register(beto);
      await register(carla);
      final (_, sent) = await call('POST', '/send',
          as: ana, json: {'to': beto.id, 'payload': 'importante'});
      final mid = sent['mid'] as String;

      final (_, ack) =
          await call('POST', '/ack', as: carla, json: {'mids': [mid]});
      expect(ack['removed'], 0);

      final (_, inbox) = await call('GET', '/inbox', as: beto);
      expect((inbox['messages'] as List).length, 1);
    });

    test('No se puede enviar a alguien que no está registrado', () async {
      await register(ana);
      final (status, _) = await call('POST', '/send',
          as: ana, json: {'to': beto.id, 'payload': 'hola'});
      expect(status, 404);
    });

    test('Un mensaje demasiado grande se rechaza', () async {
      await register(ana);
      await register(beto);
      final (status, _) = await call('POST', '/send',
          as: ana,
          json: {'to': beto.id, 'payload': 'x' * (RelayServer.maxPayloadChars + 1)});
      expect(status, 400);
    });
  });

  group('Seguridad de las peticiones', () {
    test('Sin firma se rechaza', () async {
      await register(ana);
      await register(beto);
      final (status, _) =
          await call('POST', '/send', json: {'to': beto.id, 'payload': 'hola'});
      expect(status, 401);
    });

    test('Con firma falsa se rechaza', () async {
      await register(ana);
      await register(beto);
      final (status, _) = await call(
        'POST',
        '/send',
        as: ana,
        sigOverride: base64Encode(List<int>.filled(64, 7)),
        json: {'to': beto.id, 'payload': 'hola'},
      );
      expect(status, 401);
    });

    test('Una petición vieja (repetida más tarde) se rechaza', () async {
      await register(ana);
      await register(beto);
      final viejo = DateTime.now().millisecondsSinceEpoch - 10 * 60 * 1000;
      final (status, _) = await call(
        'POST',
        '/send',
        as: ana,
        timeOverride: viejo,
        json: {'to': beto.id, 'payload': 'hola'},
      );
      expect(status, 401);
    });

    test('Alguien no registrado no puede usar el servidor', () async {
      await register(beto);
      final (status, _) = await call('POST', '/send',
          as: ana, json: {'to': beto.id, 'payload': 'hola'});
      expect(status, 401);
    });

    test('Carla no puede enviar firmando como si fuera Ana', () async {
      await register(ana);
      await register(beto);
      await register(carla);

      // Carla firma con su llave pero dice ser Ana
      final falsa = TestClient(ana.id, carla.edKey, carla.ed, carla.x);
      final (status, _) = await call('POST', '/send',
          as: falsa, json: {'to': beto.id, 'payload': 'soy Ana'});
      expect(status, 401);
    });
  });
}