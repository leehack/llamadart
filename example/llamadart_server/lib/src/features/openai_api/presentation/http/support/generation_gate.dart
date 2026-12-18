import '../../../../server_engine/server_engine.dart';

/// Coordinates concurrent chat requests and exclusive inference requests.
class GenerationGate {
  final EngineCancellationPort _engine;
  final int _capacity;

  int _occupiedSlots = 0;

  /// Creates a gate with [capacity] slots on one engine.
  GenerationGate(this._engine, {required int capacity}) : _capacity = capacity {
    if (capacity < 1) {
      throw ArgumentError.value(capacity, 'capacity', 'Must be at least 1.');
    }
  }

  /// Whether every generation slot is occupied or reserved.
  bool get isFull => _occupiedSlots == _capacity;

  /// Attempts to acquire one slot, or reserves all slots for exclusive work.
  bool tryAcquire({bool exclusive = false}) {
    final slots = exclusive ? _capacity : 1;
    if (_occupiedSlots > _capacity - slots) {
      return false;
    }

    _occupiedSlots += slots;
    return true;
  }

  /// Releases the slots reserved by a successful acquisition.
  void release({bool exclusive = false}) {
    try {
      // A parallel request relies on subscription cancellation because the
      // engine-wide signal would also cancel its peers.
      if (_capacity == 1 && !exclusive) {
        _engine.cancelGeneration();
      }
    } finally {
      _occupiedSlots -= exclusive ? _capacity : 1;
    }
  }
}
