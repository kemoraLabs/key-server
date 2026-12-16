import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:googleapis_auth/auth_io.dart';

import 'push_sender.dart';

/// Avisa a los teléfonos Android con Firebase Cloud Messaging.
///
/// Los avisos son mensajes de datos de prioridad máxima que llevan solo el
/// código de KEY de quien escribe o llama (nunca el contenido). La app los
/// recibe, busca ese código en sus contactos y muestra ella misma la
/// notificación con el nombre.
class FcmPushSender implements EventPushSender {
  final String projectId;
  final ServiceAccountCredentials _credentials;
  Future<AuthClient>? _client;

  FcmPushSender._(this.projectId, this._credentials);

  /// Lee la cuenta de servicio de Firebase desde un archivo .json.
  static Future<FcmPushSender> fromFile(String path) async {
    final text = await File(path).readAsString();
    final data = jsonDecode(text);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('El archivo no es un JSON de cuenta de servicio');
    }
    final projectId = data['project_id'];
    if (projectId is! String || projectId.isEmpty) {
      throw const FormatException('Falta project_id');
    }
    return FcmPushSender._(projectId, ServiceAccountCredentials.fromJson(data));
  }

  Future<AuthClient> _auth() {
    return _client ??= clientViaServiceAccount(
      _credentials,
      const ['https://www.googleapis.com/auth/firebase.messaging'],
    );
  }

  /// Aviso de mensaje sin saber de quién (versión anterior). Lo muestra el
  /// propio Android, con un texto fijo.
  @override
  Future<PushResult> notify(String token) {
    return _post({
      'token': token,
      'notification': {
        'title': 'KEY',
        'body': 'Nuevo mensaje · New message',
      },
      'android': {
        'priority': 'HIGH',
        'collapse_key': 'key_new_message',
        'notification': {
          'channel_id': 'key_messages',
          'tag': 'key_new_message',
        },
      },
    });
  }

  @override
  Future<PushResult> notifyCall(
    String token, {
    bool end = false,
    String? from,
  }) {
    return _post({
      'token': token,
      'data': {
        't': end ? 'call_end' : 'call',
        if (from != null) 'caller': from,
      },
      'android': {
        'priority': 'HIGH',
        'ttl': '45s',
        'collapse_key': 'key_call',
      },
    });
  }

  /// Mensaje nuevo de [from]. Solo datos: la app arma la notificación.
  /// (FCM reserva la clave "from", por eso se usa "peer".)
  @override
  Future<PushResult> notifyMessageFrom(String token, {required String from}) {
    return _post({
      'token': token,
      'data': {
        't': 'msg',
        'peer': from,
      },
      'android': {
        'priority': 'HIGH',
        'ttl': '21600s',
        'collapse_key': 'key_msg_$from',
      },
    });
  }

  /// Llamada (o videollamada) de [from], o aviso de que se canceló.
  @override
  Future<PushResult> notifyCallFrom(
    String token, {
    required String from,
    bool video = false,
    bool end = false,
  }) {
    return _post({
      'token': token,
      'data': {
        't': end ? 'call_end' : 'call',
        'caller': from,
        if (video && !end) 'video': '1',
      },
      'android': {
        'priority': 'HIGH',
        'ttl': '45s',
        'collapse_key': 'key_call',
      },
    });
  }

  Future<PushResult> _post(Map<String, dynamic> message) async {
    try {
      final client = await _auth();
      final res = await client
          .post(
            Uri.parse(
              'https://fcm.googleapis.com/v1/projects/$projectId/messages:send',
            ),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({'message': message}),
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode >= 200 && res.statusCode < 300) {
        return PushResult.sent;
      }
      if (res.statusCode == 404) return PushResult.invalidToken;
      return PushResult.failed;
    } catch (_) {
      // Si algo falló al conectar o renovar permiso, se vuelve a intentar
      _client = null;
      return PushResult.failed;
    }
  }
}