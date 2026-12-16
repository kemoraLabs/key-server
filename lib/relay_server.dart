import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'admin_page.dart';
import 'push_sender.dart';
import 'turn_provider.dart';
import 'relay_models.dart';
import 'relay_storage.dart';
import 'relay_support.dart';

export 'push_sender.dart';
export 'turn_provider.dart';
export 'relay_models.dart';
export 'relay_storage.dart';
export 'relay_support.dart';

/// Servidor de reenvío de KEY.
///
/// - Guarda mensajes cifrados hasta que el destinatario los recoge.
/// - No puede leerlos: solo ve quién se lo manda a quién y cuándo.
/// - Cada petición debe ir firmada con la llave Ed25519 de quien la hace.
/// - Sabe el tipo de cada cuenta (normal o Gold) y NO deja que se comuniquen
///   cuentas de distinto tipo.
/// - Una cuenta Gold vencida (pasada la gracia) no envía ni recibe.
/// - Una misma cuenta no puede llenar el buzón de otra: hay un máximo de
///   mensajes pendientes por remitente.
/// - Si el teléfono dejó su dirección de aviso, se le avisa (sin contenido)
///   cuando llega un mensaje. El aviso lleva solo el código de KEY de quien
///   escribe; el teléfono arma la notificación con el nombre.
/// - Si quien envía marca el envío como oferta de llamada ('offer', o
///   'offer_video' si es videollamada), el aviso al teléfono es el de llamada
///   entrante: lleva solo el código de KEY de quien llama, y el teléfono
///   decide si suena (solo si es un contacto).
/// - El buzón puede esperar unos segundos a que llegue algo (?wait=N) para
///   que los mensajes lleguen casi al instante.
class RelayServer {
  static const int maxPayloadChars = 64 * 1024;
  static const int maxBodyBytes = 96 * 1024;
  static const int maxQueue = 1000;

  /// Máximo de mensajes pendientes que UNA cuenta puede tener en el buzón de
  /// otra. Evita que alguien llene el buzón de una persona con basura.
  static const int maxPerSender = 200;

  static const int maxClockSkewMs = 2 * 60 * 1000;

  /// Máximo de segundos que el buzón espera un mensaje nuevo.
  static const int maxWaitSeconds = 25;

  /// Esperas abiertas a la vez: por cuenta y en total.
  static const int maxWaitersPerAccount = 3;
  static const int maxWaitersTotal = 5000;

  /// Largo máximo de una dirección de aviso.
  static const int maxPushTokenChars = 4096;

  static final _ed = Ed25519();
  static final _sha = Sha256();
  static final _idPattern = RegExp(r'^[A-Z0-9]{2}-[A-Z0-9]{4}-[A-Z0-9]{4}$');

  final RelayStorage _storage;
  final RelayLimits limits;
  final String? _adminKey;
  final bool _trustProxy;
  final PushSender? _push;
  final TurnProvider? _turn;
  final int Function() _nowMs;

  final Map<String, Account> _accounts = {};
  final Map<String, List<StoredMessage>> _inbox = {};
  final Map<String, List<Completer<void>>> _waiters = {};
  final Random _rnd = Random.secure();
  HttpServer? _server;
  Timer? _cleanup;

  late final RateLimiter _sends;
  late final RateLimiter _registers;
  late final RateLimiter _badAuth;
  late final RateLimiter _adminFails;
  late final RateLimiter _lookups;
  late final RateLimiter _pushes;
  late final RateLimiter _callPushes;
  late final RateLimiter _turnRequests;

  /// [storage]: dónde guardar (por defecto memoria, se pierde al apagar).
  /// [adminKey]: clave del administrador; sin clave, el panel queda apagado.
  /// [trustProxy]: leer la IP real desde el proxy (solo detrás de HTTPS).
  /// [push]: quien avisa a los teléfonos; sin él, no hay avisos.
  /// [turn]: quien entrega las credenciales del relevo de llamadas.
  RelayServer({
    RelayStorage? storage,
    this.limits = const RelayLimits(),
    String? adminKey,
    bool trustProxy = false,
    PushSender? push,
    TurnProvider? turn,
    int Function()? nowMs,
  })  : _storage = storage ?? MemoryStorage(),
        _adminKey = adminKey,
        _trustProxy = trustProxy,
        _push = push,
        _turn = turn ?? CloudflareTurn.fromEnvironment(),
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _sends = RateLimiter(limits.sendsPerMinute, const Duration(minutes: 1), _nowMs);
    _registers =
        RateLimiter(limits.registersPerHour, const Duration(hours: 1), _nowMs);
    _badAuth =
        RateLimiter(limits.badAuthPerMinute, const Duration(minutes: 1), _nowMs);
    _adminFails = RateLimiter(
        limits.adminFailsPerMinute, const Duration(minutes: 1), _nowMs);
    _lookups =
        RateLimiter(limits.lookupsPerMinute, const Duration(minutes: 1), _nowMs);
    _pushes = RateLimiter(20, const Duration(minutes: 1), _nowMs);
    _callPushes = RateLimiter(10, const Duration(minutes: 1), _nowMs);
    _turnRequests = RateLimiter(20, const Duration(minutes: 1), _nowMs);
  }

  /// Enciende el servidor. Devuelve el puerto en uso.
  /// Con [localOnly] solo acepta conexiones de este mismo computador.
  Future<int> start({int port = 8080, bool localOnly = false}) async {
    _accounts
      ..clear()
      ..addAll(await _storage.loadAccounts());
    _inbox
      ..clear()
      ..addAll(await _storage.loadInboxes());

    final address =
        localOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4;
    final server = await HttpServer.bind(address, port);
    _server = server;
    server.listen(_handle);

    if (_turn != null) {
      stdout.writeln('Relevo de llamadas (TURN): encendido');
    }

    _cleanup = Timer.periodic(const Duration(minutes: 10), (_) {
      _purgeAll();
    });
    return server.port;
  }

  Future<void> stop() async {
    _cleanup?.cancel();
    _cleanup = null;
    for (final list in _waiters.values) {
      for (final c in list) {
        if (!c.isCompleted) c.complete();
      }
    }
    _waiters.clear();
    await _server?.close(force: true);
    _server = null;
  }

  /// Texto que se firma en cada petición (lo usan también los clientes).
  static Future<List<int>> signingMessage(
    String method,
    String path,
    String time,
    List<int> body,
  ) async {
    final hash = await _sha.hash(body);
    return utf8.encode(
      'KEY-req-v1\n$method\n$path\n$time\n${_hex(hash.bytes)}',
    );
  }

  // ---------- Atender peticiones ----------

  Future<void> _handle(HttpRequest req) async {
    try {
      final body = await _readBody(req);
      if (body == null) {
        await _reply(req, 413, {'error': 'too_large'});
        return;
      }

      final method = req.method;
      final path = req.uri.path;
      final ip = _clientIp(req);

      if (method == 'GET' && path == '/health') {
        await _reply(req, 200, {'ok': true});
        return;
      }
      if (method == 'GET' && (path == '/admin' || path == '/admin/')) {
        await _adminPage(req);
        return;
      }
      if (path.startsWith('/admin/')) {
        await _admin(req, method, path, body, ip);
        return;
      }
      if (method == 'POST' && path == '/register') {
        await _register(req, body, ip);
        return;
      }

      final me = await _authenticate(req, body);
      if (me == null) {
        final allowed = _badAuth.allow(ip);
        await _reply(req, allowed ? 401 : 429, {
          'error': allowed ? 'unauthorized' : 'rate_limited',
        });
        return;
      }

      if (method == 'GET' && path == '/me') {
        await _reply(req, 200, _planJson(me, _accounts[me]!));
      } else if (method == 'GET' && path == '/peer') {
        await _peer(req, me);
      } else if (method == 'POST' && path == '/send') {
        await _send(req, me, body);
      } else if (method == 'GET' && path == '/inbox') {
        await _inboxOf(req, me);
      } else if (method == 'POST' && path == '/ack') {
        await _ack(req, me, body);
      } else if (method == 'POST' && path == '/push-token') {
        await _pushToken(req, me, body);
      } else if (method == 'GET' && path == '/turn') {
        await _turnCredentials(req, me);
      } else {
        await _reply(req, 404, {'error': 'not_found'});
      }
    } catch (_) {
      try {
        await _reply(req, 500, {'error': 'server_error'});
      } catch (_) {}
    }
  }

  Future<void> _register(HttpRequest req, List<int> body, String ip) async {
    final map = _jsonMap(body);
    final id = map?['id'];
    final ed = map?['ed'];
    final x = map?['x'];
    final sig = map?['sig'];

    if (id is! String || ed is! String || x is! String || sig is! String) {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }
    if (!_idPattern.hasMatch(id) || !_isKey(ed) || !_isKey(x)) {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }

    // Prueba de que quien se registra tiene la llave privada
    var valid = false;
    try {
      valid = await _ed.verify(
        utf8.encode('KEY-register-v1|$id|$ed|$x'),
        signature: Signature(
          base64Decode(sig),
          publicKey: SimplePublicKey(
            base64Decode(ed),
            type: KeyPairType.ed25519,
          ),
        ),
      );
    } catch (_) {
      valid = false;
    }
    if (!valid) {
      await _reply(req, 401, {'error': 'bad_signature'});
      return;
    }

    final existing = _accounts[id];
    if (existing != null && existing.ed != ed) {
      await _reply(req, 409, {'error': 'id_taken'});
      return;
    }

    if (existing == null) {
      if (!_registers.allow(ip)) {
        await _reply(req, 429, {'error': 'rate_limited'});
        return;
      }
      if (_accounts.length >= limits.maxAccounts) {
        await _reply(req, 503, {'error': 'server_full'});
        return;
      }
    }

    // Al volver a registrarse se conserva el tipo de cuenta, la fecha y la
    // dirección de aviso
    final updated = Account(
      ed,
      x,
      goldUntil: existing?.goldUntil,
      createdAt: existing?.createdAt ?? _nowMs(),
      push: existing?.push,
    );
    final changed = existing == null || existing.x != x;
    _accounts[id] = updated;
    if (changed) {
      try {
        await _storage.saveAccounts(_accounts);
      } catch (_) {
        if (existing == null) {
          _accounts.remove(id);
        } else {
          _accounts[id] = existing;
        }
        rethrow;
      }
    }
    await _reply(req, 200, {'ok': true});
  }

  /// Devuelve el ID de quien firmó la petición, o null si no es válida.
  Future<String?> _authenticate(HttpRequest req, List<int> body) async {
    final id = req.headers.value('x-key-id');
    final time = req.headers.value('x-key-time');
    final sig = req.headers.value('x-key-sig');
    if (id == null || time == null || sig == null) return null;

    final account = _accounts[id];
    if (account == null) return null;

    final t = int.tryParse(time);
    if (t == null) return null;
    final now = _nowMs();
    if ((now - t).abs() > maxClockSkewMs) return null;

    try {
      final message = await signingMessage(req.method, req.uri.path, time, body);
      final ok = await _ed.verify(
        message,
        signature: Signature(
          base64Decode(sig),
          publicKey: SimplePublicKey(
            base64Decode(account.ed),
            type: KeyPairType.ed25519,
          ),
        ),
      );
      return ok ? id : null;
    } catch (_) {
      return null;
    }
  }

  // ---------- Tipo de cuenta ----------

  GoldPhase _phaseOf(Account account) =>
      PlanRules.phase(goldUntil: account.goldUntil, now: _nowMs());

  bool _isExpired(String id) {
    final account = _accounts[id];
    if (account == null) return false;
    return !PlanRules.canMessage(_phaseOf(account));
  }

  Map<String, dynamic> _planJson(String id, Account account) => {
        'id': id,
        'kind': account.isGold ? 'gold' : 'normal',
        'goldUntil': account.goldUntil,
        'phase': _phaseOf(account).name,
        'now': _nowMs(),
      };

  /// Dice si otra cuenta es Gold o normal (para marcar los contactos).
  Future<void> _peer(HttpRequest req, String me) async {
    if (!_lookups.allow(me)) {
      await _reply(req, 429, {'error': 'rate_limited'});
      return;
    }
    final id = req.uri.queryParameters['id'];
    final account = id == null ? null : _accounts[id];
    if (id == null || account == null) {
      await _reply(req, 404, {'error': 'unknown_account'});
      return;
    }
    await _reply(req, 200, {
      'id': id,
      'kind': account.isGold ? 'gold' : 'normal',
      'ed': account.ed,
      'x': account.x,
    });
  }

  // ---------- Avisos al teléfono ----------

  /// Guarda (o borra) la dirección de aviso del teléfono de quien pregunta.
  /// Cuerpo: {"token": "..."}; con token vacío o null se borra.
  Future<void> _pushToken(HttpRequest req, String me, List<int> body) async {
    if (!_lookups.allow(me)) {
      await _reply(req, 429, {'error': 'rate_limited'});
      return;
    }
    final map = _jsonMap(body);
    if (map == null || !map.containsKey('token')) {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }
    final raw = map['token'];
    String? value;
    if (raw == null) {
      value = null;
    } else if (raw is String && raw.isEmpty) {
      value = null;
    } else if (raw is String && raw.length <= maxPushTokenChars) {
      value = raw;
    } else {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }

    final account = _accounts[me]!;
    if (account.push == value) {
      await _reply(req, 200, {'ok': true});
      return;
    }

    final before = Map<String, Account>.from(_accounts);
    _accounts[me] = account.withPush(value);
    // Un mismo teléfono no puede avisar a dos cuentas: si otra cuenta tenía
    // esta misma dirección, se la quitamos.
    if (value != null) {
      for (final e in _accounts.entries.toList()) {
        if (e.key != me && e.value.push == value) {
          _accounts[e.key] = e.value.withPush(null);
        }
      }
    }
    try {
      await _storage.saveAccounts(_accounts);
    } catch (_) {
      _accounts
        ..clear()
        ..addAll(before);
      rethrow;
    }
    await _reply(req, 200, {'ok': true});
  }

  /// Avisa al teléfono de [to] (sin contenido) si tiene dirección de aviso.
  /// Con [call] ('offer', 'offer_video' o 'end') el aviso es de llamada:
  /// 'offer' y 'offer_video' hacen sonar el teléfono y 'end' quita la llamada
  /// que sonaba. [from] es el código de KEY de quien escribe o llama; el
  /// teléfono lo busca en sus contactos.
  void _notifyPhone(
    String to,
    Account recipient, {
    String? call,
    String? from,
  }) {
    final push = _push;
    final token = recipient.push;
    if (push == null || token == null) return;
    if (_isExpired(to)) return;

    if (call != null) {
      if (!_callPushes.allow(to)) return;
      unawaited(_deliverPush(to, token, push, call: call, from: from));
      return;
    }
    if (!_pushes.allow(to)) return;
    unawaited(_deliverPush(to, token, push, from: from));
  }

  Future<void> _deliverPush(
    String to,
    String token,
    PushSender push, {
    String? call,
    String? from,
  }) async {
    try {
      final PushResult result;
      if (push is EventPushSender && from != null) {
        // Aviso con el código de quien escribe o llama (sin contenido)
        if (call != null) {
          result = await push.notifyCallFrom(
            token,
            from: from,
            video: call == 'offer_video',
            end: call == 'end',
          );
        } else {
          result = await push.notifyMessageFrom(token, from: from);
        }
      } else if (call != null && push is CallPushSender) {
        result = await push.notifyCall(token, end: call == 'end', from: from);
      } else {
        // Sin llamada (o con un avisador que no sabe de llamadas): aviso normal
        result = await push.notify(token);
      }
      if (result == PushResult.invalidToken) {
        // Ese teléfono ya no existe o desinstaló la app: se olvida la dirección
        final current = _accounts[to];
        if (current != null && current.push == token) {
          _accounts[to] = current.withPush(null);
          await _storage.saveAccounts(_accounts);
        }
      }
    } catch (_) {
      // Un aviso que falla no debe afectar al servidor
    }
  }

  // ---------- Relevo de llamadas ----------

  /// Entrega credenciales temporales del relevo (TURN) para una llamada.
  /// Solo para cuentas registradas y con un máximo por minuto, porque cada
  /// llamada que pasa por el relevo consume datos del plan.
  Future<void> _turnCredentials(HttpRequest req, String me) async {
    final turn = _turn;
    if (turn == null) {
      await _reply(req, 404, {'error': 'turn_off'});
      return;
    }
    if (_isExpired(me)) {
      await _reply(req, 403, {'error': 'gold_expired'});
      return;
    }
    if (!_turnRequests.allow(me)) {
      await _reply(req, 429, {'error': 'rate_limited'});
      return;
    }
    final servers = await turn.iceServers();
    if (servers == null) {
      await _reply(req, 502, {'error': 'turn_failed'});
      return;
    }
    await _reply(req, 200, {'iceServers': servers});
  }

  // ---------- Mensajes ----------

  Future<void> _send(HttpRequest req, String from, List<int> body) async {
    final map = _jsonMap(body);
    final to = map?['to'];
    final payload = map?['payload'];
    final callRaw = map?['call'];
    final callKind = (callRaw == 'offer' ||
            callRaw == 'offer_video' ||
            callRaw == 'end')
        ? callRaw as String
        : null;

    if (to is! String || payload is! String) {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }
    if (payload.isEmpty || payload.length > maxPayloadChars) {
      await _reply(req, 400, {'error': 'bad_payload'});
      return;
    }
    final recipient = _accounts[to];
    if (recipient == null) {
      await _reply(req, 404, {'error': 'unknown_recipient'});
      return;
    }

    // Una cuenta Gold vencida no envía
    if (_isExpired(from)) {
      await _reply(req, 403, {'error': 'gold_expired'});
      return;
    }
    // Gold solo con Gold, normal solo con normal
    if (_accounts[from]!.isGold != recipient.isGold) {
      await _reply(req, 403, {'error': 'plan_mismatch'});
      return;
    }
    if (!_sends.allow(from)) {
      await _reply(req, 429, {'error': 'rate_limited'});
      return;
    }

    final queue = _inbox.putIfAbsent(to, () => []);
    if (queue.length >= maxQueue) {
      await _reply(req, 429, {'error': 'inbox_full'});
      return;
    }

    // Una sola cuenta no puede llenar el buzón de otra
    var fromSender = 0;
    for (final m in queue) {
      if (m.from == from) fromSender++;
    }
    if (fromSender >= maxPerSender) {
      await _reply(req, 429, {'error': 'sender_full'});
      return;
    }

    final mid = _newId();
    final message = StoredMessage(mid, from, payload, _nowMs());
    queue.add(message);
    try {
      await _storage.saveInbox(to, queue);
    } catch (_) {
      queue.remove(message);
      rethrow;
    }

    // Despierta a quien esté esperando en el buzón y avisa al teléfono
    _wake(to);
    if (map?['quiet'] != true || callKind != null) {
      _notifyPhone(to, recipient, call: callKind, from: from);
    }

    await _reply(req, 200, {'mid': mid});
  }

  /// Despierta las esperas abiertas del buzón de [id].
  void _wake(String id) {
    final list = _waiters.remove(id);
    if (list == null) return;
    for (final c in list) {
      if (!c.isCompleted) c.complete();
    }
  }

  int _waitSeconds(HttpRequest req) {
    final raw = int.tryParse(req.uri.queryParameters['wait'] ?? '');
    if (raw == null || raw <= 0) return 0;
    return raw > maxWaitSeconds ? maxWaitSeconds : raw;
  }

  bool _canWait(String id) {
    if ((_waiters[id]?.length ?? 0) >= maxWaitersPerAccount) return false;
    var total = 0;
    for (final l in _waiters.values) {
      total += l.length;
    }
    return total < maxWaitersTotal;
  }

  Future<void> _inboxOf(HttpRequest req, String me) async {
    if (_isExpired(me)) {
      await _reply(req, 403, {'error': 'gold_expired'});
      return;
    }
    final queue = _inbox[me];
    if (queue != null && _dropOld(queue)) {
      await _storage.saveInbox(me, queue);
    }

    // Con ?wait=N, si no hay nada, espera hasta N segundos a que llegue algo
    final wait = _waitSeconds(req);
    if (wait > 0 && (_inbox[me]?.isEmpty ?? true) && _canWait(me)) {
      final waiter = Completer<void>();
      _waiters.putIfAbsent(me, () => []).add(waiter);
      await waiter.future.timeout(Duration(seconds: wait), onTimeout: () {});
      final open = _waiters[me];
      if (open != null) {
        open.remove(waiter);
        if (open.isEmpty) _waiters.remove(me);
      }
    }

    final list = _inbox[me] ?? const <StoredMessage>[];
    await _reply(req, 200, {
      'messages': list.map((m) => m.toJson()).toList(),
    });
  }

  Future<void> _ack(HttpRequest req, String me, List<int> body) async {
    if (_isExpired(me)) {
      await _reply(req, 403, {'error': 'gold_expired'});
      return;
    }
    final map = _jsonMap(body);
    final mids = map?['mids'];
    if (mids is! List) {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }

    final wanted = mids.whereType<String>().toSet();
    final queue = _inbox[me];
    var removed = 0;
    if (queue != null) {
      final before = queue.length;
      queue.removeWhere((m) => wanted.contains(m.mid));
      removed = before - queue.length;
      if (removed > 0) await _storage.saveInbox(me, queue);
    }
    await _reply(req, 200, {'removed': removed});
  }

  // ---------- Limpieza ----------

  /// Quita los mensajes más viejos que el límite. true si quitó alguno.
  bool _dropOld(List<StoredMessage> queue) {
    final cutoff =
        _nowMs() - limits.messageTtlDays * PlanRules.dayMs;
    final before = queue.length;
    queue.removeWhere((m) => m.at < cutoff);
    return queue.length != before;
  }

  Future<void> _purgeAll() async {
    try {
      for (final entry in _inbox.entries.toList()) {
        if (_dropOld(entry.value)) {
          await _storage.saveInbox(entry.key, entry.value);
        }
      }
      _inbox.removeWhere((_, queue) => queue.isEmpty);
      _sends.sweep();
      _registers.sweep();
      _badAuth.sweep();
      _adminFails.sweep();
      _lookups.sweep();
      _pushes.sweep();
      _callPushes.sweep();
      _turnRequests.sweep();
    } catch (_) {
      // Si falla, se reintenta en la próxima vuelta
    }
  }

  // ---------- Administración ----------

  /// Entrega la página del panel (HTML fijo, sin datos). Si no hay clave de
  /// administrador configurada, el panel no existe.
  Future<void> _adminPage(HttpRequest req) async {
    final key = _adminKey;
    if (key == null || key.isEmpty) {
      await _reply(req, 404, {'error': 'not_found'});
      return;
    }
    final res = req.response;
    res.statusCode = 200;
    res.headers.contentType = ContentType.html;
    res.headers.set('cache-control', 'no-store');
    res.headers.set('x-frame-options', 'DENY');
    res.headers.set('referrer-policy', 'no-referrer');
    res.headers.set(
      'content-security-policy',
      "default-src 'none'; script-src 'unsafe-inline'; "
      "style-src 'unsafe-inline'; connect-src 'self'; "
      "frame-ancestors 'none'",
    );
    res.write(adminPageHtml);
    await res.close();
  }

  /// Panel del administrador. Todo exige la clave en el encabezado
  /// x-admin-key. Sin clave configurada, este panel está apagado.
  Future<void> _admin(
    HttpRequest req,
    String method,
    String path,
    List<int> body,
    String ip,
  ) async {
    final key = _adminKey;
    if (key == null || key.isEmpty) {
      await _reply(req, 404, {'error': 'not_found'});
      return;
    }
    final given = req.headers.value('x-admin-key') ?? '';
    if (!_safeEqual(given, key)) {
      final allowed = _adminFails.allow(ip);
      await _reply(req, allowed ? 401 : 429, {
        'error': allowed ? 'unauthorized' : 'rate_limited',
      });
      return;
    }

    if (method == 'GET' && path == '/admin/accounts') {
      await _adminList(req);
    } else if (method == 'GET' && path == '/admin/account') {
      await _adminOne(req);
    } else if (method == 'POST' && path == '/admin/gold') {
      await _adminGold(req, body);
    } else if (method == 'POST' && path == '/admin/suspend') {
      await _adminSuspend(req, body);
    } else {
      await _reply(req, 404, {'error': 'not_found'});
    }
  }

  Future<void> _adminList(HttpRequest req) async {
    final entries = _accounts.entries.toList()
      ..sort((a, b) => b.value.createdAt.compareTo(a.value.createdAt));
    final shown = entries.take(500).map((e) {
      return {
        ..._planJson(e.key, e.value),
        'createdAt': e.value.createdAt,
      };
    }).toList();
    await _reply(req, 200, {'total': entries.length, 'accounts': shown});
  }

  Future<void> _adminOne(HttpRequest req) async {
    final id = req.uri.queryParameters['id'];
    final account = id == null ? null : _accounts[id];
    if (id == null || account == null) {
      await _reply(req, 404, {'error': 'unknown_account'});
      return;
    }
    await _reply(req, 200, {
      ..._planJson(id, account),
      'createdAt': account.createdAt,
      'queued': _inbox[id]?.length ?? 0,
    });
  }

  /// Activa o renueva KEY Gold. Con "days" suma días: desde hoy si estaba
  /// vencida o era normal, desde su vencimiento si todavía estaba vigente.
  /// Con "until" fija la fecha exacta. Anota el pago en payments.jsonl.
  Future<void> _adminGold(HttpRequest req, List<int> body) async {
    final map = _jsonMap(body);
    final id = map?['id'];
    if (id is! String) {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }
    final account = _accounts[id];
    if (account == null) {
      await _reply(req, 404, {'error': 'unknown_account'});
      return;
    }

    final now = _nowMs();
    final untilIn = map?['until'];
    final daysIn = map?['days'];
    int until;
    if (untilIn is int && untilIn > 0) {
      until = untilIn;
    } else if (daysIn is int && daysIn >= 1 && daysIn <= 800) {
      final current = account.goldUntil;
      final base = (current != null && current > now) ? current : now;
      until = base + daysIn * PlanRules.dayMs;
    } else {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }

    final updated = account.copyWith(goldUntil: until);
    _accounts[id] = updated;
    try {
      await _storage.saveAccounts(_accounts);
    } catch (_) {
      _accounts[id] = account;
      rethrow;
    }

    final amount = map?['amountUsd'];
    await _storage.appendPayment({
      'at': now,
      'id': id,
      'until': until,
      'days': daysIn is int ? daysIn : null,
      'method': _text(map?['method'], 40),
      'amountUsd': amount is num ? amount : null,
      'note': _text(map?['note'], 200),
    });
    await _reply(req, 200, _planJson(id, updated));
  }

  /// Suspende un Gold: queda vencido ya, sin gracia. Para reactivarlo se usa
  /// /admin/gold.
  Future<void> _adminSuspend(HttpRequest req, List<int> body) async {
    final map = _jsonMap(body);
    final id = map?['id'];
    if (id is! String) {
      await _reply(req, 400, {'error': 'bad_request'});
      return;
    }
    final account = _accounts[id];
    if (account == null) {
      await _reply(req, 404, {'error': 'unknown_account'});
      return;
    }
    if (!account.isGold) {
      await _reply(req, 400, {'error': 'not_gold'});
      return;
    }

    final until = _nowMs() - (PlanRules.graceDays + 1) * PlanRules.dayMs;
    final updated = account.copyWith(goldUntil: until);
    _accounts[id] = updated;
    try {
      await _storage.saveAccounts(_accounts);
    } catch (_) {
      _accounts[id] = account;
      rethrow;
    }
    await _storage.appendPayment({
      'at': _nowMs(),
      'id': id,
      'until': until,
      'days': null,
      'method': 'suspension',
      'amountUsd': null,
      'note': _text(map?['note'], 200),
    });
    await _reply(req, 200, _planJson(id, updated));
  }

  // ---------- Utilidades ----------

  /// La IP de quien hace la petición. Detrás de un proxy propio se toma la
  /// ÚLTIMA dirección del encabezado (la que añadió nuestro proxy): las
  /// anteriores las puede escribir el cliente y no son de fiar.
  String _clientIp(HttpRequest req) {
    if (_trustProxy) {
      final forwarded = req.headers.value('x-forwarded-for');
      if (forwarded != null && forwarded.isNotEmpty) {
        final last = forwarded.split(',').last.trim();
        if (last.isNotEmpty) return last;
      }
    }
    return req.connectionInfo?.remoteAddress.address ?? 'unknown';
  }

  /// Compara dos textos sin que el tiempo delate cuántas letras coinciden.
  bool _safeEqual(String a, String b) {
    final x = utf8.encode(a);
    final y = utf8.encode(b);
    var diff = x.length ^ y.length;
    final n = max(x.length, y.length);
    for (var i = 0; i < n; i++) {
      final p = i < x.length ? x[i] : 0;
      final q = i < y.length ? y[i] : 0;
      diff |= p ^ q;
    }
    return diff == 0;
  }

  String? _text(Object? value, int maxLength) {
    if (value is! String) return null;
    return value.length <= maxLength ? value : value.substring(0, maxLength);
  }

  Future<List<int>?> _readBody(HttpRequest req) async {
    final bytes = <int>[];
    await for (final chunk in req) {
      bytes.addAll(chunk);
      if (bytes.length > maxBodyBytes) return null;
    }
    return bytes;
  }

  Future<void> _reply(
    HttpRequest req,
    int status,
    Map<String, dynamic> data,
  ) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(data));
    await req.response.close();
  }

  Map<String, dynamic>? _jsonMap(List<int> body) {
    try {
      final data = jsonDecode(utf8.decode(body));
      return data is Map<String, dynamic> ? data : null;
    } catch (_) {
      return null;
    }
  }

  bool _isKey(String b64) {
    try {
      return base64Decode(b64).length == 32;
    } catch (_) {
      return false;
    }
  }

  String _newId() {
    final bytes = List<int>.generate(16, (_) => _rnd.nextInt(256));
    return _hex(bytes);
  }

  static String _hex(List<int> bytes) {
    final buffer = StringBuffer();
    for (final b in bytes) {
      buffer.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}