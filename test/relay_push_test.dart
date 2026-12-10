import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:key_server/relay_server.dart';
import 'package:test/test.dart';

class FakePush implements PushSender {
  final List<String> sent = [];
  PushResult result = PushResult.sent;

  @override
  Future<PushResult> notify(String token) async {
    sent.add(token);
    return result;
  }
}

class _User {
  final String id;
  final KeyPair pair;
  final String edB64;
  final String xB64;
  _User(this.id, this.pair, this.edB64, this.xB64);
}

class _Reply {
  final int status;
  final Map<String, dynamic> data;
  _Reply(this.status, this.data);
}

Future<_User> _newUser(String id) async {
  final KeyPair pair = await Ed25519().newKeyPair();
  final pub = await pair.extractPublicKey() as SimplePublicKey;
  return _User(
    id,
    pair,
    base64Encode(pub.bytes),
    base64Encode(List<int>.filled(32, 7)),
  );
}

Future<_Reply> _http(
  int port,
  String method,
  String path, {
  _User? user,
  Map<String, dynamic>? json,
}) async {
  final client = HttpClient();
  try {
    final body = json == null ? <int>[] : utf8.encode(jsonEncode(json));
    final req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    if (user != null) {
      final time = '${DateTime.now().millisecondsSinceEpoch}';
      final message = await RelayServer.signingMessage(
        method,
        path.split('?').first,
        time,
        body,
      );
      final sig = await Ed25519().sign(message, keyPair: user.pair);
      req.headers.set('x-key-id', user.id);
      req.headers.set('x-key-time', time);
      req.headers.set('x-key-sig', base64Encode(sig.bytes));
    }
    if (body.isNotEmpty) {
      req.headers.contentType = ContentType.json;
      req.add(body);
    }
    final res = await req.close();
    final text = await utf8.decodeStream(res);
    final data = text.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(text) as Map<String, dynamic>;
    return _Reply(res.statusCode, data);
  } finally {
    client.close(force: true);
  }
}

Future<void> _register(int port, _User u) async {
  final sig = await Ed25519().sign(
    utf8.encode('KEY-register-v1|${u.id}|${u.edB64}|${u.xB64}'),
    keyPair: u.pair,
  );
  final r = await _http(port, 'POST', '/register', json: {
    'id': u.id,
    'ed': u.edB64,
    'x': u.xB64,
    'sig': base64Encode(sig.bytes),
  });
  expect(r.status, 200);
}

void main() {
  late RelayServer server;
  late int port;
  late FakePush push;
  late _User a;
  late _User b;

  setUp(() async {
    push = FakePush();
    server = RelayServer(push: push, limits: RelayLimits.unlimited);
    port = await server.start(port: 0, localOnly: true);
    a = await _newUser('AA-1111-1111');
    b = await _newUser('BB-2222-2222');
    await _register(port, a);
    await _register(port, b);
  });

  tearDown(() async {
    await server.stop();
  });

  test('guarda la dirección de aviso y avisa al recibir un mensaje', () async {
    final t = await _http(port, 'POST', '/push-token',
        user: b, json: {'token': 'tok-B'});
    expect(t.status, 200);

    final s = await _http(port, 'POST', '/send',
        user: a, json: {'to': b.id, 'payload': 'cifrado'});
    expect(s.status, 200);

    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(push.sent, ['tok-B']);
  });

  test('sin dirección de aviso no se avisa a nadie', () async {
    final s = await _http(port, 'POST', '/send',
        user: a, json: {'to': b.id, 'payload': 'cifrado'});
    expect(s.status, 200);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(push.sent, isEmpty);
  });

  test('una dirección inválida se olvida', () async {
    push.result = PushResult.invalidToken;
    await _http(port, 'POST', '/push-token',
        user: b, json: {'token': 'tok-B'});

    await _http(port, 'POST', '/send',
        user: a, json: {'to': b.id, 'payload': 'uno'});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await _http(port, 'POST', '/send',
        user: a, json: {'to': b.id, 'payload': 'dos'});
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(push.sent.length, 1);
  });

  test('la misma dirección no puede servir a dos cuentas', () async {
    await _http(port, 'POST', '/push-token',
        user: a, json: {'token': 'tok-compartido'});
    await _http(port, 'POST', '/push-token',
        user: b, json: {'token': 'tok-compartido'});

    await _http(port, 'POST', '/send',
        user: b, json: {'to': a.id, 'payload': 'hola'});
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(push.sent, isEmpty);
  });

  test('push-token rechaza peticiones sin token', () async {
    final r = await _http(port, 'POST', '/push-token',
        user: b, json: {'otra': 'cosa'});
    expect(r.status, 400);
  });

  test('el buzón espera y responde en cuanto llega un mensaje', () async {
    final started = DateTime.now();
    final waiting = _http(port, 'GET', '/inbox?wait=10', user: b);

    await Future<void>.delayed(const Duration(milliseconds: 300));
    final s = await _http(port, 'POST', '/send',
        user: a, json: {'to': b.id, 'payload': 'cifrado'});
    expect(s.status, 200);

    final r = await waiting;
    expect(r.status, 200);
    expect((r.data['messages'] as List).length, 1);
    expect(DateTime.now().difference(started).inSeconds, lessThan(5));
  });

  test('si no llega nada, el buzón responde vacío al terminar la espera',
      () async {
    final started = DateTime.now();
    final r = await _http(port, 'GET', '/inbox?wait=1', user: b);
    expect(r.status, 200);
    expect((r.data['messages'] as List), isEmpty);
    expect(
      DateTime.now().difference(started).inMilliseconds,
      greaterThanOrEqualTo(800),
    );
  });

  test('sin ?wait el buzón responde enseguida', () async {
    final started = DateTime.now();
    final r = await _http(port, 'GET', '/inbox', user: b);
    expect(r.status, 200);
    expect(DateTime.now().difference(started).inMilliseconds, lessThan(1000));
  });
}