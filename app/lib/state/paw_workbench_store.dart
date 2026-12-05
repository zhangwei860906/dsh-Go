// Local, host-scoped draft storage for the isolated PAW workbench page.
// The page's localStorage/sessionStorage are shadowed by a host bridge because
// an opaque sandbox cannot use the browser's storage. Values stay on this
// device, are keyed by the selected DSH host and never cross to another host.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _prefix = 'paw.workbench.storage.v1.';
const _maxKey = 512;
const _maxValue = 64 * 1024;
const _maxTotal = 512 * 1024;

String pawWorkbenchHostKey(String kind, String id) => '$kind:${id.isEmpty ? "default" : id}';

class PawWorkbenchStore {
  final Map<String, Map<String, Map<String, String>>> _memory = {};
  final Map<String, Future<void>> _queues = {};

  Future<Map<String, Map<String, String>>> load(String hostKey) async {
    final cached = _memory[hostKey];
    if (cached != null) return cached;
    Map<String, Map<String, String>> value = {'local': {}, 'session': {}};
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefix$hostKey');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          value = {
            'local': _map(decoded['local']),
            'session': _map(decoded['session']),
          };
        }
      }
    } catch (_) {
      // A corrupt local blob is not business state: start empty, never fake it.
    }
    _memory[hostKey] = value;
    return value;
  }

  static Map<String, String> _map(Object? raw) {
    if (raw is! Map) return {};
    final out = <String, String>{};
    var used = 0;
    for (final entry in raw.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! String || key.length > _maxKey || value.length > _maxValue) continue;
      if (used + key.length + value.length > _maxTotal) break;
      out[key] = value;
      used += key.length + value.length;
    }
    return out;
  }

  void apply(String hostKey, String storage, String op, String key, String? value) {
    final bucket = _memory.putIfAbsent(hostKey, () => {'local': {}, 'session': {}});
    final map = bucket[storage];
    if (map == null) return;
    switch (op) {
      case 'set':
        if (value == null || key.length > _maxKey || value.length > _maxValue) return;
        map[key] = value;
      case 'remove':
        map.remove(key);
      case 'clear':
        map.clear();
      default:
        return;
    }
    _trim(map);
    _queuePersist(hostKey);
  }

  static void _trim(Map<String, String> map) {
    var used = 0;
    for (final entry in map.entries) {
      used += entry.key.length + entry.value.length;
    }
    if (used <= _maxTotal) return;
    for (final key in map.keys.toList()) {
      if (used <= _maxTotal) break;
      final removed = map.remove(key);
      if (removed != null) used -= key.length + removed.length;
    }
  }

  void _queuePersist(String hostKey) {
    final previous = _queues[hostKey] ?? Future<void>.value();
    _queues[hostKey] = previous.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('$_prefix$hostKey', jsonEncode(_memory[hostKey]));
      } catch (_) {
        // Persist failure keeps the in-memory draft; the page stays usable.
      }
    });
  }
}

final pawWorkbenchStoreProvider = Provider<PawWorkbenchStore>((ref) => PawWorkbenchStore());

final pawWorkbenchStorageProvider = FutureProvider.family<Map<String, Map<String, String>>, String>(
  (ref, hostKey) => ref.watch(pawWorkbenchStoreProvider).load(hostKey),
);
