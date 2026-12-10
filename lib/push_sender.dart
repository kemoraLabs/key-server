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