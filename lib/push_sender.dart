/// Resultado de intentar avisar a un teléfono.
enum PushResult {
  /// El aviso salió.
  sent,

  /// Esa dirección ya no existe (app desinstalada): hay que olvidarla.
  invalidToken,

  /// Falló por otra causa; se puede intentar con el próximo mensaje.
  failed,
}

/// Quien avisa a los teléfonos que hay un mensaje nuevo. El aviso no lleva
/// contenido, solo despierta al teléfono.
abstract class PushSender {
  Future<PushResult> notify(String token);
}

/// Un avisador que además sabe avisar de llamadas entrantes. El aviso de
/// llamada lleva solo el código de KEY de quien llama (sin nombre ni
/// contenido): el teléfono lo busca en sus contactos y decide si suena.
abstract class CallPushSender implements PushSender {
  /// Avisa de una llamada entrante de [from]; con [end] avisa que la llamada
  /// se canceló.
  Future<PushResult> notifyCall(
    String token, {
    bool end = false,
    String? from,
  });
}