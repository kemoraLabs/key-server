import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:googleapis_auth/auth_io.dart';

import 'push_sender.dart';

/// Avisa a los teléfonos Android con Firebase Cloud Messaging.
/// El aviso solo dice "KEY: Nuevo mensaje"; no lleva texto ni remitente.
class FcmPushSender implements PushSender {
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

  @override
  Future<PushResult> notify(String token) async {
    try {
      final client = await _auth();
      final res = await client
          .post(
            Uri.parse(
              'https://fcm.googleapis.com/v1/projects/$projectId/messages:send',
            ),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'message': {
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
              },
            }),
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