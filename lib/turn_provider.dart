import 'dart:convert';
import 'dart:io';

/// Quien entrega los servidores de relevo (TURN) para las llamadas.
abstract class TurnProvider {
  /// Servidores con credenciales temporales, o null si no se pudo.
  Future<List<Map<String, dynamic>>?> iceServers();
}

/// Relevo de Cloudflare. El ID y el secreto de la llave se leen del archivo
/// turn.json que está en la carpeta de datos del servidor. Ese archivo nunca
/// se sube a GitHub ni sale del servidor.
class CloudflareTurn implements TurnProvider {
  static const String _host = 'rtc.live.cloudflare.com';
  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_-]{8,128}$');
  static final RegExp _urlPattern = RegExp(r'^(stun|turn|turns):');

  final String keyId;
  final String _token;

  /// Cuánto duran las credenciales que se entregan (segundos).
  final int ttlSeconds;

  CloudflareTurn({
    required this.keyId,
    required String token,
    this.ttlSeconds = 14400,
  }) : _token = token;

  /// Lee {"keyId": "...", "token": "..."} de KEY_DATA_DIR/turn.json.
  /// Si no existe o está mal, devuelve null y el relevo queda apagado.
  static CloudflareTurn? fromEnvironment() {
    try {
      final dir = Platform.environment['KEY_DATA_DIR'];
      if (dir == null || dir.isEmpty) return null;
      final file = File('$dir/turn.json');
      if (!file.existsSync()) return null;
      final data = jsonDecode(file.readAsStringSync());
      if (data is! Map) return null;
      final id = data['keyId'];
      final token = data['token'];
      if (id is! String || token is! String) return null;
      if (!_idPattern.hasMatch(id) || token.isEmpty) return null;
      return CloudflareTurn(keyId: id, token: token);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<Map<String, dynamic>>?> iceServers() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final uri = Uri.https(
        _host,
        '/v1/turn/keys/$keyId/credentials/generate-ice-servers',
      );
      final req = await client.postUrl(uri);
      req.headers.set('authorization', 'Bearer $_token');
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'ttl': ttlSeconds}));

      final res = await req.close().timeout(const Duration(seconds: 10));
      final text = await utf8.decodeStream(res).timeout(
            const Duration(seconds: 10),
          );
      if (res.statusCode < 200 || res.statusCode >= 300) return null;

      final data = jsonDecode(text);
      return clean(data is Map ? data['iceServers'] : null);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Deja pasar solo lo que una llamada necesita: direcciones stun/turn y
  /// sus credenciales. Cualquier otra cosa se descarta.
  static List<Map<String, dynamic>>? clean(Object? raw) {
    if (raw is! List) return null;
    final out = <Map<String, dynamic>>[];

    for (final item in raw) {
      if (item is! Map) continue;

      final urlsRaw = item['urls'];
      final urls = <String>[];
      if (urlsRaw is String) {
        urls.add(urlsRaw);
      } else if (urlsRaw is List) {
        for (final u in urlsRaw) {
          if (u is String) urls.add(u);
        }
      }
      final valid =
          urls.where((u) => u.length <= 200 && _urlPattern.hasMatch(u)).toList();
      if (valid.isEmpty) continue;

      final entry = <String, dynamic>{'urls': valid};
      final user = item['username'];
      final cred = item['credential'];
      if (user is String &&
          cred is String &&
          user.length <= 512 &&
          cred.length <= 512) {
        entry['username'] = user;
        entry['credential'] = cred;
      }
      out.add(entry);
      if (out.length >= 6) break;
    }
    return out.isEmpty ? null : out;
  }
}