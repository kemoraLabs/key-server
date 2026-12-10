/// Cuenta registrada: solo llaves públicas y el tipo de cuenta.
class Account {
  final String ed; // llave pública Ed25519 (base64), para verificar firmas
  final String x; // llave pública X25519 (base64)

  /// Hasta cuándo vale KEY Gold (milisegundos desde 1970).
  /// null = cuenta normal. Una cuenta que fue Gold nunca vuelve a ser normal.
  final int? goldUntil;

  /// Cuándo se registró (milisegundos desde 1970).
  final int createdAt;

  const Account(this.ed, this.x, {this.goldUntil, this.createdAt = 0});

  bool get isGold => goldUntil != null;

  Account copyWith({String? x, int? goldUntil}) => Account(
        ed,
        x ?? this.x,
        goldUntil: goldUntil ?? this.goldUntil,
        createdAt: createdAt,
      );

  Map<String, dynamic> toJson() => {
        'ed': ed,
        'x': x,
        'goldUntil': goldUntil,
        'createdAt': createdAt,
      };

  static Account? fromJson(Map<String, dynamic> json) {
    final ed = json['ed'];
    final x = json['x'];
    if (ed is! String || x is! String) return null;
    final g = json['goldUntil'];
    final c = json['createdAt'];
    return Account(
      ed,
      x,
      goldUntil: g is int ? g : null,
      createdAt: c is int ? c : 0,
    );
  }
}

/// Mensaje guardado. El contenido (payload) es texto cifrado que el servidor
/// no puede leer.
class StoredMessage {
  final String mid;
  final String from;
  final String payload;
  final int at;
  const StoredMessage(this.mid, this.from, this.payload, this.at);

  Map<String, dynamic> toJson() => {
        'mid': mid,
        'from': from,
        'payload': payload,
        'at': at,
      };

  static StoredMessage? fromJson(Map<String, dynamic> json) {
    final mid = json['mid'];
    final from = json['from'];
    final payload = json['payload'];
    final at = json['at'];
    if (mid is! String ||
        from is! String ||
        payload is! String ||
        at is! int) {
      return null;
    }
    return StoredMessage(mid, from, payload, at);
  }
}