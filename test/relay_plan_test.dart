import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:key_server/relay_server.dart';
import 'package:test/test.dart';

const _admin = 'clave-de-prueba';
final _alg = Ed25519();

class FakeClock {
  int now = DateTime.now().millisecondsSinceEpoch;
  void addDays(int days) => now += days * PlanRules.dayMs;
}

class Resp {
  final int status;
  final Map<String, dynamic> json;
  Resp(this.status, this.json);
}

class Client {
  final String id;
  final SimpleKeyPair keyPair;
  final String ed;
  final String x;
  Client(this.id, this.keyPair, this.ed, this.x);
}

Future<Client> newClient(String id) async {
  final kp = await _alg.newKeyPair();
  final pub = await kp.extractPublicKey();
  return Client(
    id,
    kp,
    base64Encode(pub.bytes),
    base64Encode(List<int>.filled(32, 7)),
  );
}

class Env {
  final RelayServer server;
  final int port;
  final FakeClock clock;
  final HttpClient http = HttpClient();

  Env(this.server, this.port, this.clock);

  Future<Resp> call(
    String method,
    String pathAndQuery, {
    Client? who,
    Map<String, dynamic>? body,
    String? adminKey,
  }) async {
    final uri = Uri.parse('http://127.0.0.1:$port$pathAndQuery');
    final bytes = body == null ? <int>[] : utf8.encode(jsonEncode(body));
    final req = await http.openUrl(method, uri);

    if (who != null) {
      final time = '${clock.now}';
      final msg =
          await RelayServer.signingMessage(method, uri.path, time, bytes);
      final sig = await _alg.sign(msg, keyPair: who.keyPair);
      req.headers.set('x-key-id', who.id);
      req.headers.set('x-key-time', time);
      req.headers.set('x-key-sig', base64Encode(sig.bytes));
    }
    if (adminKey != null) req.headers.set('x-admin-key', adminKey);
    if (bytes.isNotEmpty) {
      req.headers.contentType = ContentType.json;
      req.add(bytes);
    }

    final res = await req.close();
    final text = await res.transform(utf8.decoder).join();
    return Resp(
      res.statusCode,
      text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>,
    );
  }

  Future<void> register(Client c) async {
    final sig = await _alg.sign(
      utf8.encode('KEY-register-v1|${c.id}|${c.ed}|${c.x}'),
      keyPair: c.keyPair,
    );
    final r = await call('POST', '/register', body: {
      'id': c.id,
      'ed': c.ed,
      'x': c.x,
      'sig': base64Encode(sig.bytes),
    });
    expect(r.status, 200);
  }

  Future<Resp> makeGold(Client c, int days) => call(
        'POST',
        '/admin/gold',
        adminKey: _admin,
        body: {'id': c.id, 'days': days, 'method': 'USDT', 'amountUsd': 250},
      );

  Future<Resp> send(Client from, Client to, [String text = 'cifrado']) =>
      call('POST', '/send', who: from, body: {'to': to.id, 'payload': text});

  Future<Resp> inbox(Client who) => call('GET', '/inbox', who: who);

  Future<Resp> me(Client who) => call('GET', '/me', who: who);

  Future<void> close() async {
    http.close(force: true);
    await server.stop();
  }
}

Future<Env> startEnv({
  RelayStorage? storage,
  RelayLimits limits = const RelayLimits(),
  String? adminKey = _admin,
  FakeClock? clock,
}) async {
  final c = clock ?? FakeClock();
  final server = RelayServer(
    storage: storage,
    limits: limits,
    adminKey: adminKey,
    nowMs: () => c.now,
  );
  final port = await server.start(port: 0, localOnly: true);
  return Env(server, port, c);
}

void main() {
  test('dos cuentas normales se escriben', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('NA-0000-0001');
    final b = await newClient('NA-0000-0002');
    await env.register(a);
    await env.register(b);

    expect((await env.send(a, b)).status, 200);
    expect((await env.inbox(b)).json['messages'], hasLength(1));
    expect((await env.me(a)).json['kind'], 'normal');
  });

  test('Gold solo con Gold: Gold y normal no se comunican', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final gold1 = await newClient('GO-0000-0001');
    final gold2 = await newClient('GO-0000-0002');
    final normal = await newClient('NO-0000-0001');
    await env.register(gold1);
    await env.register(gold2);
    await env.register(normal);
    await env.makeGold(gold1, 180);
    await env.makeGold(gold2, 180);

    final r1 = await env.send(gold1, normal);
    expect(r1.status, 403);
    expect(r1.json['error'], 'plan_mismatch');

    final r2 = await env.send(normal, gold1);
    expect(r2.status, 403);
    expect(r2.json['error'], 'plan_mismatch');

    expect((await env.send(gold1, gold2)).status, 200);
    expect((await env.inbox(gold2)).json['messages'], hasLength(1));
    expect((await env.inbox(normal)).json['messages'], isEmpty);
  });

  test('cada cuenta puede saber si otra es Gold o normal', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('PE-0000-0001');
    final b = await newClient('PE-0000-0002');
    await env.register(a);
    await env.register(b);
    await env.makeGold(b, 30);

    final r = await env.call('GET', '/peer?id=${b.id}', who: a);
    expect(r.status, 200);
    expect(r.json['kind'], 'gold');

    final none = await env.call('GET', '/peer?id=ZZ-0000-0000', who: a);
    expect(none.status, 404);
  });

  test('volver a registrarse no pierde el tipo de cuenta', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('RE-0000-0001');
    await env.register(a);
    await env.makeGold(a, 30);
    await env.register(a);

    expect((await env.me(a)).json['kind'], 'gold');
  });

  test('Gold vencido: tras la gracia no envía ni recibe; al renovar recibe lo pendiente',
      () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('EX-0000-0001');
    final b = await newClient('EX-0000-0002');
    await env.register(a);
    await env.register(b);
    await env.makeGold(a, 10);
    await env.makeGold(b, 400);

    expect((await env.send(a, b)).status, 200);

    // Día 11: venció pero está en gracia (5 días): todo sigue funcionando
    env.clock.addDays(11);
    expect((await env.me(a)).json['phase'], 'grace');
    expect((await env.send(a, b)).status, 200);

    // Día 21: pasó la gracia
    env.clock.addDays(10);
    final me = await env.me(a);
    expect(me.status, 200);
    expect(me.json['phase'], 'expired');

    final blockedSend = await env.send(a, b);
    expect(blockedSend.status, 403);
    expect(blockedSend.json['error'], 'gold_expired');
    final blockedInbox = await env.inbox(a);
    expect(blockedInbox.status, 403);

    // Le escriben mientras está vencido: se guarda
    expect((await env.send(b, a)).status, 200);

    // Renueva y recibe lo pendiente
    final renewed = await env.makeGold(a, 30);
    expect(renewed.json['phase'], 'active');
    expect((await env.inbox(a)).json['messages'], hasLength(1));
    expect((await env.send(a, b)).status, 200);
  });

  test('suspender deja la cuenta vencida y renovar la reactiva', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('SU-0000-0001');
    await env.register(a);
    await env.makeGold(a, 100);

    final s = await env.call('POST', '/admin/suspend',
        adminKey: _admin, body: {'id': a.id});
    expect(s.status, 200);
    expect(s.json['phase'], 'expired');
    expect((await env.inbox(a)).status, 403);

    await env.makeGold(a, 30);
    expect((await env.inbox(a)).status, 200);
  });

  test('el panel exige la clave del administrador', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('AD-0000-0001');
    await env.register(a);

    expect((await env.call('GET', '/admin/accounts')).status, 401);
    expect(
      (await env.call('GET', '/admin/accounts', adminKey: 'otra')).status,
      401,
    );

    final ok = await env.call('GET', '/admin/accounts', adminKey: _admin);
    expect(ok.status, 200);
    expect(ok.json['total'], 1);

    final one = await env.call('GET', '/admin/account?id=${a.id}',
        adminKey: _admin);
    expect(one.status, 200);
    expect(one.json['kind'], 'normal');

    final missing = await env.call('POST', '/admin/gold',
        adminKey: _admin, body: {'id': 'ZZ-0000-0000', 'days': 30});
    expect(missing.status, 404);

    final bad = await env.call('POST', '/admin/gold',
        adminKey: _admin, body: {'id': a.id});
    expect(bad.status, 400);
  });

  test('sin clave de administrador el panel está apagado', () async {
    final env = await startEnv(adminKey: null);
    addTearDown(env.close);

    expect(
      (await env.call('GET', '/admin/accounts', adminKey: _admin)).status,
      404,
    );
  });

  test('renovar suma desde el vencimiento si todavía estaba vigente', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('RN-0000-0001');
    await env.register(a);

    final first = await env.makeGold(a, 100);
    final until1 = first.json['goldUntil'] as int;
    final second = await env.makeGold(a, 50);
    final until2 = second.json['goldUntil'] as int;

    expect(until2 - until1, 50 * PlanRules.dayMs);
  });

  test('guarda todo en disco y lo recupera al reiniciar', () async {
    final dir = Directory.systemTemp.createTempSync('key_srv_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final clock = FakeClock();

    var env = await startEnv(storage: FileStorage(dir.path), clock: clock);
    final a = await newClient('DI-0000-0001');
    final b = await newClient('DI-0000-0002');
    await env.register(a);
    await env.register(b);
    await env.makeGold(a, 100);
    await env.makeGold(b, 100);
    expect((await env.send(a, b)).status, 200);
    await env.close();

    expect(File('${dir.path}/payments.jsonl').existsSync(), isTrue);

    env = await startEnv(storage: FileStorage(dir.path), clock: clock);
    final me = await env.me(a);
    expect(me.status, 200);
    expect(me.json['kind'], 'gold');
    expect((await env.inbox(b)).json['messages'], hasLength(1));
    await env.close();
  });

  test('límite de mensajes por minuto', () async {
    final env = await startEnv(limits: const RelayLimits(sendsPerMinute: 2));
    addTearDown(env.close);
    final a = await newClient('LI-0000-0001');
    final b = await newClient('LI-0000-0002');
    await env.register(a);
    await env.register(b);

    expect((await env.send(a, b)).status, 200);
    expect((await env.send(a, b)).status, 200);
    final third = await env.send(a, b);
    expect(third.status, 429);
    expect(third.json['error'], 'rate_limited');
  });

  test('los mensajes muy viejos se descartan', () async {
    final env = await startEnv();
    addTearDown(env.close);
    final a = await newClient('TT-0000-0001');
    final b = await newClient('TT-0000-0002');
    await env.register(a);
    await env.register(b);
    expect((await env.send(a, b)).status, 200);

    env.clock.addDays(31);
    expect((await env.inbox(b)).json['messages'], isEmpty);
  });
}