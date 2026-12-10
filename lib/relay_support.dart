/// Etapas de una cuenta KEY Gold.
enum GoldPhase { none, active, grace, expired }

/// Reglas del tipo de cuenta (las mismas que usa la app).
class PlanRules {
  static const int graceDays = 5;
  static const int dayMs = 24 * 60 * 60 * 1000;

  static GoldPhase phase({required int? goldUntil, required int now}) {
    if (goldUntil == null) return GoldPhase.none;
    if (now <= goldUntil) return GoldPhase.active;
    if (now <= goldUntil + graceDays * dayMs) return GoldPhase.grace;
    return GoldPhase.expired;
  }

  /// Una cuenta vencida (pasada la gracia) no envía ni recibe.
  static bool canMessage(GoldPhase phase) => phase != GoldPhase.expired;
}

/// Límites para evitar abusos.
class RelayLimits {
  final int sendsPerMinute;
  final int registersPerHour;
  final int badAuthPerMinute;
  final int adminFailsPerMinute;
  final int lookupsPerMinute;
  final int messageTtlDays;
  final int maxAccounts;

  const RelayLimits({
    this.sendsPerMinute = 600,
    this.registersPerHour = 30,
    this.badAuthPerMinute = 60,
    this.adminFailsPerMinute = 10,
    this.lookupsPerMinute = 120,
    this.messageTtlDays = 30,
    this.maxAccounts = 100000,
  });

  /// Sin límites (para pruebas).
  static const RelayLimits unlimited = RelayLimits(
    sendsPerMinute: 1000000000,
    registersPerHour: 1000000000,
    badAuthPerMinute: 1000000000,
    adminFailsPerMinute: 1000000000,
    lookupsPerMinute: 1000000000,
  );
}

/// Cuenta cuántas veces hace algo cada quien en una ventana de tiempo.
class RateLimiter {
  final int max;
  final Duration window;
  final int Function() nowMs;
  final Map<String, List<int>> _hits = {};

  RateLimiter(this.max, this.window, this.nowMs);

  /// true si todavía puede; anota el intento.
  bool allow(String key) {
    final now = nowMs();
    final cutoff = now - window.inMilliseconds;
    final list = _hits.putIfAbsent(key, () => <int>[]);
    list.removeWhere((t) => t <= cutoff);
    if (list.length >= max) return false;
    list.add(now);
    return true;
  }

  /// Borra lo viejo para no gastar memoria.
  void sweep() {
    final cutoff = nowMs() - window.inMilliseconds;
    _hits.removeWhere((key, list) {
      list.removeWhere((t) => t <= cutoff);
      return list.isEmpty;
    });
  }
}