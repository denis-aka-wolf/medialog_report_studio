import 'dart:async';
import 'dart:io';

/// Priority classes for local SQLite work.
enum SqliteOperationPriority {
  critical,
  interactive,
  normal,
  background,
}

/// Serializes writes and chooses the next waiting task by priority.
///
/// A running transaction is never interrupted. Waiting background work ages
/// over time so it cannot remain starved indefinitely.
class SqliteWriteCoordinator {
  SqliteWriteCoordinator._();

  static final SqliteWriteCoordinator instance = SqliteWriteCoordinator._();

  final List<_QueuedSqliteOperation<dynamic>> _pending = [];
  final Map<String, Future<Object?>> _coalesced = {};
  bool _running = false;
  int _sequence = 0;
  File? _processLockFile;
  static final Object _writeZoneKey = Object();

  static bool get isInsideWrite => Zone.current[_writeZoneKey] == true;

  void configureProcessLockFile(File file) {
    _processLockFile = file;
  }

  int get pendingCount => _pending.length;
  bool get isWriting => _running;

  Future<T> run<T>({
    required Future<T> Function() action,
    SqliteOperationPriority priority = SqliteOperationPriority.normal,
    String? coalesceKey,
  }) {
    if (isInsideWrite) return action();

    if (coalesceKey != null) {
      final existing = _coalesced[coalesceKey];
      if (existing != null) return existing.then((value) => value as T);
    }

    final completer = Completer<T>();
    final queued = _QueuedSqliteOperation<T>(
      priority: priority,
      sequence: _sequence++,
      enqueuedAt: DateTime.now(),
      action: action,
      completer: completer,
      coalesceKey: coalesceKey,
    );
    _pending.add(queued);

    if (coalesceKey != null) {
      _coalesced[coalesceKey] = completer.future;
    }

    _drain();
    return completer.future;
  }

  void _drain() {
    if (_running || _pending.isEmpty) return;
    _running = true;
    _runNext();
  }

  Future<void> _runNext() async {
    while (_pending.isNotEmpty) {
      _pending.sort(_compareByEffectivePriority);
      final operation = _pending.removeAt(0);
      try {
        final result = await _runWithProcessLock(operation.action);
        operation.completer.complete(result);
      } catch (error, stackTrace) {
        operation.completer.completeError(error, stackTrace);
      } finally {
        final key = operation.coalesceKey;
        if (key != null) {
          _coalesced.remove(key);
        }
      }
    }

    _running = false;
    // A task can be enqueued between the final empty check and this assignment.
    if (_pending.isNotEmpty) _drain();
  }

  Future<T> _runWithProcessLock<T>(Future<T> Function() action) async {
    final lockFile = _processLockFile;
    if (lockFile == null) {
      return runZoned(action, zoneValues: {_writeZoneKey: true});
    }

    await lockFile.parent.create(recursive: true);
    final handle = await lockFile.open(mode: FileMode.append);
    try {
      if (await lockFile.length() == 0) {
        await handle.writeByte(0);
        await handle.flush();
      }
      await handle.lock(FileLock.exclusive, start: 0, end: 1);
      try {
        return await runZoned(action, zoneValues: {_writeZoneKey: true});
      } finally {
        await handle.unlock(start: 0, end: 1);
      }
    } finally {
      await handle.close();
    }
  }

  int _compareByEffectivePriority(
    _QueuedSqliteOperation<dynamic> a,
    _QueuedSqliteOperation<dynamic> b,
  ) {
    final now = DateTime.now();
    final aAge = now.difference(a.enqueuedAt).inSeconds ~/ 15;
    final bAge = now.difference(b.enqueuedAt).inSeconds ~/ 15;
    final aRank = (a.priority.index - aAge).clamp(0, 3);
    final bRank = (b.priority.index - bAge).clamp(0, 3);
    final byPriority = aRank.compareTo(bRank);
    return byPriority != 0 ? byPriority : a.sequence.compareTo(b.sequence);
  }
}

class _QueuedSqliteOperation<T> {
  const _QueuedSqliteOperation({
    required this.priority,
    required this.sequence,
    required this.enqueuedAt,
    required this.action,
    required this.completer,
    required this.coalesceKey,
  });

  final SqliteOperationPriority priority;
  final int sequence;
  final DateTime enqueuedAt;
  final Future<T> Function() action;
  final Completer<T> completer;
  final String? coalesceKey;
}
