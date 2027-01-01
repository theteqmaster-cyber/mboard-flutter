import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'local_board_store.dart';
import 'models.dart';
import 'review_service.dart';

/// Resilient Multi-Tier LAN Transport & Discovery Engine for mBoard Pad.
///
/// Connection tiers:
///   1. Instant QR Pair (`mboard://pair?h=<ip>&p=8790&hp=80`) -> wakes PC relay via
///      `/mboard/mobile_api.php?action=handshake` -> zero-latency WebSocket upgrade.
///   2. Fast probe of last saved host & recent hosts.
///   3. Active UDP :45459 broadcast radar (`MBOARD_DISCOVER_V1`) to auto-heal Wi-Fi IP changes.
///   4. `mphatic.local` fallback + optional user-triggered bounded `/24` sweep.
///
/// Includes application-level pong watchdog (kills half-open zombie Wi-Fi sockets)
/// and app-resume reconnection.
class MBoardWsClient extends ChangeNotifier {
  static const String _kHostKey = 'mboard_ws_host_v2';
  static const String _kRecentHostsKey = 'mboard_recent_hosts_v2';
  static const String _kDeviceIdKey = 'mboard_device_id_v1';
  static const int udpDiscoveryPort = 45459;

  final LocalBoardStore localStore = LocalBoardStore();
  String _deviceId = '';
  bool _syncingReviews = false;

  String _host = '';
  int _wsPort = 8790;
  int _httpPort = 80;
  String _wifiSsid = '';
  List<String> _recentHosts = [];

  ConnectionPhase _phase = ConnectionPhase.idle;
  String _statusMessage = 'Initializing mBoard...';

  WebSocket? _socket;
  StreamSubscription? _sub;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  final http.Client _http = http.Client();

  bool _disposed = false;
  bool _connecting = false;
  bool _discovering = false;
  bool _initialized = false;
  int _lastPongMs = 0;
  int _consecutiveFailures = 0;

  bool connected = false;
  int desktopPeers = 0;
  int? latencyMs;

  // Centrally synced board catalog & active board snapshot
  List<BoardSummary> _boards = [];
  String? _activeBoardId;
  Map<String, dynamic>? _activeBoardPayload;

  void Function(Map<String, dynamic> msg)? onMessage;
  VoidCallback? onConnected;

  String get host => _host;
  String get deviceId => _deviceId;
  int get wsPort => _wsPort;
  int get httpPort => _httpPort;
  String get hostDisplay => _host.isEmpty ? '' : '$_host:$_wsPort';
  String get wsUrl => 'ws://$_host:$_wsPort';
  String get wifiSsid => _wifiSsid;
  List<String> get recentHosts => List.unmodifiable(_recentHosts);
  ConnectionPhase get phase => _phase;
  String get statusMessage => _statusMessage;
  bool get discovering => _discovering;
  List<BoardSummary> get boards => List.unmodifiable(_boards);
  String? get activeBoardId => _activeBoardId;
  Map<String, dynamic>? get activeBoardPayload => _activeBoardPayload;

  BoardSummary? get activeBoardSummary {
    if (_boards.isEmpty) return null;
    if (_activeBoardId != null) {
      for (final b in _boards) {
        if (b.id == _activeBoardId) return b;
      }
    }
    return _boards.first;
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    await localStore.open();

    final prefs = await SharedPreferences.getInstance();
    _deviceId = prefs.getString(_kDeviceIdKey) ?? '';
    if (_deviceId.isEmpty) {
      final rng = Random();
      _deviceId =
          'mb_mob_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}_${rng.nextInt(99999)}';
      await prefs.setString(_kDeviceIdKey, _deviceId);
    }

    final saved = prefs.getString(_kHostKey) ?? prefs.getString('mboard_ws_host') ?? '';
    final parsed = PairTarget.parse(saved);
    if (parsed != null) {
      _host = parsed.host;
      _wsPort = parsed.wsPort;
      _httpPort = parsed.httpPort;
    }

    _recentHosts = prefs.getStringList(_kRecentHostsKey) ?? [];
    await reloadBoardsFromLocalStore();

    _startWatchdogTimer();
    await discoverAndConnect(forceScan: _host.isEmpty);
  }

  Future<void> reloadBoardsFromLocalStore() async {
    final localSummaries = await localStore.listActiveSummaries();
    _boards = localSummaries;
    if (_activeBoardId == null && _boards.isNotEmpty) {
      _activeBoardId = _boards.first.id;
    }
    notifyListeners();
  }

  Future<LocalBoardRecord?> loadLocalBoard(String boardId) {
    return localStore.getBoard(boardId);
  }

  Future<void> _sendSyncManifest() async {
    if (!connected) return;
    // 1. Flush any risky offline edits made on Gateway-origin boards (appends below last ink!)
    final pendingRisky = await localStore.listBoardsWithOfflinePending();
    for (final rec in pendingRisky) {
      send({
        't': 'offline_append_merge',
        'board_id': rec.id,
        'base_version': rec.offlineBaseVersion,
        'items': rec.offlinePendingItems.map((e) => e.toJson()).toList(),
      });
    }
    // 2. Send manifest for mobile-origin backups & gateway-origin refreshes
    final manifest = await localStore.listSyncManifest();
    send({
      't': 'sync_manifest',
      'device_id': _deviceId,
      'boards': manifest,
    });
  }

  /// Fetches live assWrite config from Gateway -> MCR Core (falls back cleanly offline).
  Future<Map<String, dynamic>?> fetchAssWriteConfig() async {
    if (_host.isEmpty) return null;
    try {
      final uri = Uri.parse(
        'http://$_host:$_httpPort/mboard/read_api.php?action=agent_config',
      );
      final res = await _http.get(uri).timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        final dec = jsonDecode(res.body);
        if (dec is Map && dec['ok'] == true && dec['asswrite'] is Map) {
          return Map<String, dynamic>.from(dec['asswrite'] as Map);
        }
      }
    } catch (_) {}
    return null;
  }

  /// Relays lightweight batched assWrite telemetry to Gateway -> MCR Core Operations.
  Future<void> sendAssWriteTelemetry(Map<String, dynamic> payload) async {
    if (_host.isEmpty) return;
    try {
      final uri = Uri.parse(
        'http://$_host:$_httpPort/mboard/read_api.php?action=telemetry',
      );
      await _http
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// Syncs any offline-saved mBoard app reviews cleanly to `/mboard/mobile_api.php?action=review_sync`.
  Future<int> syncPendingReviews() async {
    if (_host.isEmpty || _syncingReviews || !localStore.isReady) return 0;
    final pending = await MBoardReviewLocalStore.getUnsyncedReviews(localStore.db);
    if (pending.isEmpty) return 0;

    _syncingReviews = true;
    try {
      final uri = Uri.parse(
        'http://$_host:$_httpPort/mboard/mobile_api.php?action=review_sync',
      );
      final res = await _http
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'device_id': _deviceId,
              'device_name': Platform.isAndroid ? 'Android Slate' : Platform.operatingSystem,
              'reviews': pending.map((r) => r.toSyncJson()).toList(),
            }),
          )
          .timeout(const Duration(seconds: 7));
      if (res.statusCode == 200) {
        final dec = jsonDecode(res.body);
        if (dec is Map && dec['ok'] == true && dec['accepted_ids'] is List) {
          final ids = (dec['accepted_ids'] as List).map((e) => e.toString()).toList();
          await MBoardReviewLocalStore.markSynced(localStore.db, ids);
          return ids.length;
        }
      }
    } catch (_) {
    } finally {
      _syncingReviews = false;
    }
    return 0;
  }

  void _startWatchdogTimer() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_disposed) return;
      if (connected) {
        final now = DateTime.now().millisecondsSinceEpoch;
        // Pong watchdog: tear down silent half-open Wi-Fi zombie socket after 9.5s
        if (_lastPongMs > 0 && (now - _lastPongMs) > 9500) {
          _statusMessage = 'Wi-Fi stalled — reconnecting...';
          _handleDrop();
          return;
        }
        send({'t': 'ping', 'ts': now});
      }
    });
  }

  /// Called when Android brings the app back from background/sleep.
  Future<void> onAppResumed() async {
    if (_disposed) return;
    if (connected) {
      final before = _lastPongMs;
      send({'t': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch});
      Future.delayed(const Duration(milliseconds: 2200), () {
        if (_disposed || !connected) return;
        if (_lastPongMs == before) {
          _statusMessage = 'Resuming connection...';
          _handleDrop();
        }
      });
    } else if (!_discovering && !_connecting) {
      await discoverAndConnect(forceScan: false);
    }
  }

  Future<void> _saveHost(PairTarget target) async {
    _host = target.host;
    _wsPort = target.wsPort;
    _httpPort = target.httpPort;
    final entry = target.display;
    _recentHosts.remove(entry);
    _recentHosts.insert(0, entry);
    if (_recentHosts.length > 6) {
      _recentHosts = _recentHosts.sublist(0, 6);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHostKey, entry);
    await prefs.setStringList(_kRecentHostsKey, _recentHosts);
  }

  Future<void> _persistBoardsCache() async {
    // Local SQLite is now the authoritative persistent cache.
  }

  /// Parse QR code URI or manual IP/host, wake PC relay via HTTP handshake, and link WS.
  Future<({bool ok, String message})> pairFromRawInput(String raw) async {
    final target = PairTarget.parse(raw);
    if (target == null) {
      return (ok: false, message: 'Invalid mBoard QR code or host address.');
    }

    _reconnectTimer?.cancel();
    _phase = ConnectionPhase.connecting;
    _statusMessage = 'Waking mBoard PC at ${target.host}...';
    notifyListeners();

    final resolved = await _handshakeCandidate(target, timeout: const Duration(milliseconds: 2600));
    final finalTarget = resolved ?? target;

    disconnectSocket(silent: true);
    await _saveHost(finalTarget);

    final linked = await _connectWebSocket(finalTarget, timeout: const Duration(seconds: 3));
    if (linked) {
      _consecutiveFailures = 0;
      _statusMessage = 'Linked to ${finalTarget.host}';
      notifyListeners();
      return (ok: true, message: 'Connected to ${finalTarget.host}');
    }

    _phase = ConnectionPhase.offline;
    _statusMessage = 'Could not reach ${target.host} — ensure same Wi-Fi';
    notifyListeners();
    _scheduleReconnect();
    return (
      ok: false,
      message: 'Could not reach ${target.host}:${target.wsPort}. Confirm both devices are on the same Wi-Fi.',
    );
  }

  Future<void> updateHost(String newHost) async {
    await pairFromRawInput(newHost);
  }

  /// Probing HTTP `/mboard/mobile_api.php?action=handshake` first wakes `ws_relay.py`
  /// on Apache if it wasn't running yet, AND returns fresh board catalog + Wi-Fi SSID.
  /// Falls back cleanly to direct `http://<host>:<wsPort>/health` if Apache port 80 is bypassed.
  Future<PairTarget?> _handshakeCandidate(
    PairTarget candidate, {
    Duration timeout = const Duration(milliseconds: 1100),
  }) async {
    if (candidate.host.isEmpty) return null;

    // 1. Apache LAN mobile_api.php handshake (wakes relay automatically!)
    try {
      final uri = Uri.parse(
        'http://${candidate.host}:${candidate.httpPort}/mboard/mobile_api.php?action=handshake',
      );
      final res = await _http.get(uri).timeout(timeout);
      if (res.statusCode == 200) {
        final dec = jsonDecode(res.body);
        if (dec is Map<String, dynamic> && dec['service'] == 'mboard-mobile-api') {
          final ip = (dec['lan_ip'] ?? candidate.host).toString().trim();
          final wsPort = (dec['ws_port'] as num?)?.toInt() ?? candidate.wsPort;
          if (dec['wifi_ssid'] != null) {
            _wifiSsid = dec['wifi_ssid'].toString();
          }
          _applyBoardsFromMap(dec);
          if (dec['relay_ok'] == true || dec['ok'] == true) {
            return PairTarget(
              host: ip.isNotEmpty && !ip.startsWith('127.') ? ip : candidate.host,
              wsPort: wsPort,
              httpPort: candidate.httpPort,
            );
          }
        }
      }
    } catch (_) {}

    // 2. Direct relay /health probe on wsPort
    try {
      final uri = Uri.parse('http://${candidate.host}:${candidate.wsPort}/health');
      final res = await _http.get(uri).timeout(timeout);
      if (res.statusCode == 200) {
        final dec = jsonDecode(res.body);
        if (dec is Map<String, dynamic> && dec['ok'] == true && dec['service'] == 'mboard-ws-relay') {
          if (dec['wifi_ssid'] != null) {
            _wifiSsid = dec['wifi_ssid'].toString();
          }
          return candidate;
        }
      }
    } catch (_) {}

    return null;
  }

  /// Multi-Tier Auto-Discovery:
  ///   Tier 1: Fast handshake on saved + recent hosts
  ///   Tier 2: UDP :45459 broadcast radar (`MBOARD_DISCOVER_V1`) across active Wi-Fi interfaces
  ///   Tier 3: `mphatic.local` fallback
  ///   Tier 4: Optional bounded `/24` local sweep (only when `deepSubnetScan == true`)
  Future<bool> discoverAndConnect({
    bool forceScan = false,
    bool deepSubnetScan = false,
  }) async {
    if (_disposed || _discovering) return connected;
    _discovering = true;
    _reconnectTimer?.cancel();
    _phase = ConnectionPhase.discovering;
    _statusMessage = 'Searching Wi-Fi for mBoard PC...';
    notifyListeners();

    try {
      // Tier 1: Saved & recent hosts
      if (!forceScan && _host.isNotEmpty) {
        _statusMessage = 'Connecting to $_host...';
        notifyListeners();
        final savedTarget = PairTarget(host: _host, wsPort: _wsPort, httpPort: _httpPort);
        final resolved = await _handshakeCandidate(savedTarget, timeout: const Duration(milliseconds: 1100));
        if (resolved != null) {
          await _saveHost(resolved);
          if (await _connectWebSocket(resolved)) return true;
        }
      }

      // Tier 2: Active UDP :45459 Radar (finds PC instantly even when DHCP IP changed!)
      _statusMessage = 'Scanning Wi-Fi via UDP radar (:45459)...';
      notifyListeners();
      final udpTarget = await _udpDiscover();
      if (udpTarget != null) {
        _statusMessage = 'Found mBoard PC at ${udpTarget.host}...';
        notifyListeners();
        final resolved = await _handshakeCandidate(udpTarget, timeout: const Duration(milliseconds: 1400)) ?? udpTarget;
        await _saveHost(resolved);
        if (await _connectWebSocket(resolved)) return true;
      }

      // Tier 3: Recent hosts + mphatic.local fallback
      final quickCandidates = <PairTarget>[
        if (forceScan && _host.isNotEmpty) PairTarget(host: _host, wsPort: _wsPort, httpPort: _httpPort),
        for (final r in _recentHosts.take(3))
          if (PairTarget.parse(r) != null) PairTarget.parse(r)!,
        const PairTarget(host: 'mphatic.local', wsPort: 8790, httpPort: 80),
      ];
      final seenHosts = <String>{};
      for (final c in quickCandidates) {
        if (!seenHosts.add(c.host)) continue;
        final resolved = await _handshakeCandidate(c, timeout: const Duration(milliseconds: 950));
        if (resolved != null) {
          await _saveHost(resolved);
          if (await _connectWebSocket(resolved)) return true;
        }
      }

      // Tier 4: Optional bounded /24 local sweep
      if (deepSubnetScan) {
        final prefixes = await _localIpv4Prefixes();
        for (final prefix in prefixes) {
          _statusMessage = 'Deep-scanning Wi-Fi $prefix.x...';
          notifyListeners();
          final found = await _sweepSubnet(prefix);
          if (found != null) {
            await _saveHost(found);
            if (await _connectWebSocket(found)) return true;
          }
        }
      }

      _phase = ConnectionPhase.offline;
      _statusMessage = 'PC not found — tap Scan QR on mBoard PC';
      notifyListeners();
      _scheduleReconnect();
      return false;
    } finally {
      _discovering = false;
      notifyListeners();
    }
  }

  Future<PairTarget?> _udpDiscover() async {
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;

      final targets = <String>{'255.255.255.255'};
      for (final p in await _localIpv4Prefixes()) {
        targets.add('$p.255');
      }

      final completer = Completer<PairTarget?>();
      final sub = sock.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = sock?.receive();
          if (dg == null) return;
          try {
            final msg = utf8.decode(dg.data, allowMalformed: true);
            final dec = jsonDecode(msg);
            if (dec is Map && dec['ok'] == true && dec['lan_ip'] != null) {
              final ip = dec['lan_ip'].toString().trim();
              final port = (dec['ws_port'] as num?)?.toInt() ?? 8790;
              final httpPort = (dec['http_port'] as num?)?.toInt() ?? 80;
              if (dec['wifi_ssid'] != null) {
                _wifiSsid = dec['wifi_ssid'].toString();
              }
              if (ip.isNotEmpty && !completer.isCompleted) {
                completer.complete(PairTarget(host: ip, wsPort: port, httpPort: httpPort));
              }
            }
          } catch (_) {}
        }
      });

      final payload = utf8.encode('MBOARD_DISCOVER_V1');
      for (int pulse = 0; pulse < 2; pulse++) {
        for (final t in targets) {
          try {
            sock.send(payload, InternetAddress(t), udpDiscoveryPort);
          } catch (_) {}
        }
        await Future.delayed(const Duration(milliseconds: 360));
        if (completer.isCompleted) break;
      }

      final result = await completer.future.timeout(
        const Duration(milliseconds: 850),
        onTimeout: () => null,
      );
      await sub.cancel();
      return result;
    } catch (_) {
      return null;
    } finally {
      sock?.close();
    }
  }

  Future<List<String>> _localIpv4Prefixes() async {
    final out = <String>[];
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        final n = iface.name.toLowerCase();
        if (n.contains('rmnet') || n.contains('tun') || n.contains('ccmni') || n.contains('dummy')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4 && (parts[0] == '192' || parts[0] == '10' || parts[0] == '172')) {
            final pref = '${parts[0]}.${parts[1]}.${parts[2]}';
            if (!out.contains(pref)) out.add(pref);
          }
        }
      }
    } catch (_) {}
    return out;
  }

  Future<PairTarget?> _sweepSubnet(String prefix) async {
    const batchSize = 32;
    for (int start = 1; start <= 254; start += batchSize) {
      final end = (start + batchSize - 1).clamp(1, 254);
      PairTarget? hit;
      await Future.wait([
        for (int i = start; i <= end; i++)
          () async {
            if (hit != null) return;
            final cand = PairTarget(host: '$prefix.$i', wsPort: 8790);
            try {
              final res = await _http
                  .get(Uri.parse('http://${cand.host}:${cand.wsPort}/health'))
                  .timeout(const Duration(milliseconds: 380));
              if (res.statusCode == 200) {
                final d = jsonDecode(res.body);
                if (d is Map && d['ok'] == true && d['service'] == 'mboard-ws-relay') {
                  hit = cand;
                }
              }
            } catch (_) {}
          }(),
      ]);
      if (hit != null) return hit;
    }
    return null;
  }

  Future<bool> _connectWebSocket(
    PairTarget target, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (_disposed || _connecting) return connected;
    _connecting = true;
    _phase = ConnectionPhase.connecting;
    notifyListeners();

    try {
      final ws = await WebSocket.connect(target.wsUrl).timeout(timeout);
      if (_disposed) {
        await ws.close();
        return false;
      }
      ws.pingInterval = const Duration(seconds: 12);
      _socket = ws;
      connected = true;
      _connecting = false;
      _consecutiveFailures = 0;
      _lastPongMs = DateTime.now().millisecondsSinceEpoch;
      _phase = ConnectionPhase.connected;
      _statusMessage = 'Connected to ${target.host}';
      notifyListeners();

      send({
        't': 'hello',
        'role': 'mobile',
        'device': Platform.isAndroid ? 'Android Slate' : Platform.operatingSystem,
        'device_id': _deviceId,
        if (_activeBoardId != null) 'board_id': _activeBoardId,
      });
      send({'t': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch});
      unawaited(_sendSyncManifest());
      unawaited(syncPendingReviews());
      onConnected?.call();

      _sub = ws.listen(
        _handleRawWsMessage,
        onDone: _handleDrop,
        onError: (_) => _handleDrop(),
        cancelOnError: true,
      );
      return true;
    } catch (_) {
      _connecting = false;
      return false;
    }
  }

  void _handleRawWsMessage(dynamic raw) {
    if (raw is! String) return;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) return;
      final t = parsed['t'];

      if (t == 'pong') {
        _lastPongMs = DateTime.now().millisecondsSinceEpoch;
        final ts = (parsed['ts'] as num?)?.toInt() ?? 0;
        if (ts > 0) {
          latencyMs = (_lastPongMs - ts).clamp(1, 999);
          notifyListeners();
        }
        return;
      }

      if (t == 'peers' && parsed['peers'] is Map) {
        desktopPeers = ((parsed['peers'] as Map)['desktop'] as num?)?.toInt() ?? 0;
        notifyListeners();
      } else if (t == 'sync_plan') {
        unawaited(_applySyncPlan(parsed));
      } else if (t == 'board_synced' && parsed['board'] is Map) {
        final bMap = Map<String, dynamic>.from(parsed['board'] as Map);
        final bid = (bMap['id'] ?? '').toString();
        unawaited(
          localStore
              .clearOfflinePending(bid)
              .then((_) => localStore.upsertFromGatewayPayload(
                    bMap,
                    forceOverwritePending: true,
                  ))
              .then((_) => reloadBoardsFromLocalStore()),
        );
      } else if (t == 'board_deleted' && parsed['board_id'] != null) {
        final rmId = parsed['board_id'].toString();
        unawaited(localStore.applyGatewayTombstone(rmId).then((_) => reloadBoardsFromLocalStore()));
      } else if (t == 'sync_state') {
        _lastPongMs = DateTime.now().millisecondsSinceEpoch;
        if (parsed['peers'] is Map) {
          desktopPeers = ((parsed['peers'] as Map)['desktop'] as num?)?.toInt() ?? 0;
        }
        if (parsed['net'] is Map && (parsed['net'] as Map)['ssid'] != null) {
          _wifiSsid = (parsed['net'] as Map)['ssid'].toString();
        }
        if (parsed['board'] is Map) {
          _activeBoardPayload = Map<String, dynamic>.from(parsed['board'] as Map);
          unawaited(localStore.upsertFromGatewayPayload(_activeBoardPayload!).then((_) => reloadBoardsFromLocalStore()));
        }
        _applyBoardsFromMap(parsed);
        notifyListeners();
      } else if (t == 'boards_list') {
        if (parsed['peers'] is Map) {
          desktopPeers = ((parsed['peers'] as Map)['desktop'] as num?)?.toInt() ?? 0;
        }
        _applyBoardsFromMap(parsed);
        notifyListeners();
      }

      onMessage?.call(parsed);
    } catch (_) {}
  }

  Future<void> _applySyncPlan(Map<String, dynamic> plan) async {
    // 1. Push any mobile-origin boards that Gateway needs or has an older backup of
    final needIds = (plan['need_from_mobile'] as List?) ?? const [];
    for (final rawId in needIds) {
      final bid = rawId.toString();
      final rec = await localStore.getBoard(bid, includeDeleted: true);
      if (rec != null && rec.isMobileOrigin) {
        send({
          't': 'board_push',
          'device_id': _deviceId,
          'board': rec.toSyncPayload(),
        });
      }
    }

    // 2. Save full snapshots pushed down from Gateway (gateway-origin mirrors + recovery copies)
    final incoming = (plan['push_to_mobile'] as List?) ?? const [];
    for (final rawBoard in incoming.whereType<Map>()) {
      await localStore.upsertFromGatewayPayload(Map<String, dynamic>.from(rawBoard));
    }

    // 3. Apply gateway-origin delete tombstones
    final tombstones = (plan['tombstones'] as List?) ?? const [];
    for (final t in tombstones.whereType<Map>()) {
      final id = (t['id'] ?? '').toString();
      if (id.isNotEmpty) {
        await localStore.applyGatewayTombstone(id);
      }
    }

    await reloadBoardsFromLocalStore();
  }

  void _applyBoardsFromMap(Map<String, dynamic> map) {
    if (map['active_board_id'] != null && _activeBoardId == null) {
      _activeBoardId = map['active_board_id'].toString();
    }
    if (map['boards'] is List) {
      final remoteList = (map['boards'] as List)
          .whereType<Map>()
          .map((m) => BoardSummary.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      // Merge local SQLite mobile boards with remote Gateway catalog so offline mobile boards never disappear!
      final byId = <String, BoardSummary>{
        for (final r in remoteList) r.id: r,
      };
      for (final localB in _boards) {
        if (localB.isMobileOrigin) {
          final existing = byId[localB.id];
          if (existing == null || localB.version >= existing.version) {
            byId[localB.id] = localB;
          }
        }
      }
      final merged = byId.values.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      _boards = merged;
      _persistBoardsCache();
    }
  }

  void _handleDrop() {
    if (_disposed) return;
    disconnectSocket(silent: true);
    _consecutiveFailures++;
    _phase = ConnectionPhase.offline;
    _statusMessage = _host.isNotEmpty
        ? 'Reconnecting to $_host...'
        : 'Offline — tap Scan QR to connect';
    notifyListeners();
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    final delayMs = _consecutiveFailures <= 1
        ? 600
        : (_consecutiveFailures == 2 ? 1500 : 3200);
    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () async {
      if (_disposed || connected || _discovering || _connecting) return;
      // After 2 consecutive failures on saved IP, trigger UDP radar automatically to self-heal DHCP changes!
      if (_consecutiveFailures >= 2 || _host.isEmpty) {
        await discoverAndConnect(forceScan: true);
      } else {
        final target = PairTarget(host: _host, wsPort: _wsPort, httpPort: _httpPort);
        final resolved = await _handshakeCandidate(target, timeout: const Duration(milliseconds: 1100)) ?? target;
        final ok = await _connectWebSocket(resolved, timeout: const Duration(seconds: 2));
        if (!ok) _handleDrop();
      }
    });
  }

  void disconnectSocket({bool silent = false}) {
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _sub = null;
    try {
      _socket?.close();
    } catch (_) {}
    _socket = null;
    connected = false;
    _connecting = false;
    desktopPeers = 0;
    latencyMs = null;
    if (!silent) {
      _phase = ConnectionPhase.offline;
      notifyListeners();
    }
  }

  void send(Map<String, dynamic> payload) {
    final ws = _socket;
    if (ws == null || !connected) return;
    try {
      ws.add(jsonEncode(payload));
    } catch (_) {}
  }

  // ---- High-Level Distributed Board Helpers ----
  void requestBoardsList() {
    if (connected) {
      send({'t': 'list_boards'});
    } else {
      unawaited(reloadBoardsFromLocalStore());
    }
  }

  void switchBoard(String boardId) {
    if (boardId.isEmpty) return;
    _activeBoardId = boardId;
    if (connected) {
      send({'t': 'board_switch', 'board_id': boardId});
    }
    notifyListeners();
  }

  /// Creates a new `mobile`-origin board locally FIRST (works 100% offline!),
  /// then pushes backup to Gateway automatically if connected.
  Future<LocalBoardRecord> createMobileBoard(
    String title, {
    String paperStyle = 'diary',
    double marginLeft = 24.0,
    double marginRight = 516.0,
  }) async {
    final rec = await localStore.createMobileBoard(
      title: title,
      paperStyle: paperStyle,
      deviceId: _deviceId,
      marginLeft: marginLeft,
      marginRight: marginRight,
    );
    _activeBoardId = rec.id;
    _activeBoardPayload = rec.toSyncPayload();
    await reloadBoardsFromLocalStore();
    if (connected) {
      send({
        't': 'board_push',
        'device_id': _deviceId,
        'board': rec.toSyncPayload(),
      });
    }
    return rec;
  }

  void createBoard(String title, {String paperStyle = 'diary'}) {
    unawaited(createMobileBoard(title, paperStyle: paperStyle));
  }

  /// Persists board locally in SQLite WITHOUT blasting full `board_push` on every stroke.
  /// Set `pushFullBoard: true` only for explicit syncs, reconnects, or board-level mutations.
  Future<void> persistLocalBoardAndBackup(
    LocalBoardRecord rec, {
    bool bumpVersion = true,
    bool pushFullBoard = false,
  }) async {
    await localStore.saveRecord(rec, bumpVersion: bumpVersion);
    _activeBoardPayload = rec.toSyncPayload();
    await reloadBoardsFromLocalStore();
    if (pushFullBoard && connected && rec.isMobileOrigin) {
      send({
        't': 'board_push',
        'device_id': _deviceId,
        'board': rec.toSyncPayload(),
      });
    }
  }

  Future<bool> renameBoardChecked(BoardSummary board, String newTitle) async {
    if (!BoardAccessPolicy.canEditOnMobile(
      origin: board.origin,
      gatewayConnected: connected,
    )) {
      return false;
    }
    final rec = await localStore.getBoard(board.id);
    if (rec != null) {
      rec.title = newTitle.trim();
      await localStore.saveRecord(rec, bumpVersion: true);
      await reloadBoardsFromLocalStore();
    }
    if (connected) {
      send({'t': 'board_rename', 'board_id': board.id, 'title': newTitle.trim()});
    }
    return true;
  }

  Future<bool> deleteBoardChecked(BoardSummary board) async {
    if (!BoardAccessPolicy.canEditOnMobile(
      origin: board.origin,
      gatewayConnected: connected,
    )) {
      return false;
    }
    if (board.isMobileOrigin) {
      final tomb = await localStore.markDeleted(board.id);
      await reloadBoardsFromLocalStore();
      if (connected && tomb != null) {
        send({
          't': 'board_push',
          'device_id': _deviceId,
          'board': tomb.toSyncPayload(),
        });
      }
      return true;
    } else {
      await localStore.applyGatewayTombstone(board.id);
      await reloadBoardsFromLocalStore();
      if (connected) {
        send({'t': 'board_delete', 'board_id': board.id});
      }
      return true;
    }
  }

  void renameBoard(String boardId, String title) {
    send({'t': 'board_rename', 'board_id': boardId, 'title': title});
  }

  void deleteBoard(String boardId) {
    send({'t': 'board_delete', 'board_id': boardId});
  }

  @override
  void dispose() {
    _disposed = true;
    _pingTimer?.cancel();
    disconnectSocket(silent: true);
    _http.close();
    super.dispose();
  }
}
