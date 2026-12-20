import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'models.dart';
import 'notifier.dart';

enum ConnStatus { disconnected, connecting, connected }

/// Talks to the NodeMCU gateway:
///  * WebSocket `ws://<host>:81` for real-time state, events and commands
///  * HTTP `http://<host>/api/history` for the stored history
/// In demo mode a simulator replaces the hardware (same rules as the STM32).
class DeviceService extends ChangeNotifier {
  String host = '192.168.4.1';
  String userName = 'User';
  bool demo = false;

  ConnStatus status = ConnStatus.disconnected;
  DeviceState state = DeviceState.empty;
  final List<HistoryPoint> history = [];
  final List<ActivityEvent> events = [];
  String? lastError;

  /// Alerts for the UI (snackbars): sensor went critical, alarm fired...
  final StreamController<(Level, String)> _alerts = StreamController.broadcast();
  Stream<(Level, String)> get alerts => _alerts.stream;

  WebSocketChannel? _ws;
  StreamSubscription? _wsSub;
  Timer? _reconnect;
  _Simulator? _sim;
  DateTime _lastLivePoint = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, Level> _lastLevels = {};
  bool _disposed = false;

  // Gateway ports. Overridable only for local testing:
  //   flutter run --dart-define=HTTP_PORT=8080 --dart-define=WS_PORT=8081
  static const _httpPort = int.fromEnvironment('HTTP_PORT', defaultValue: 80);
  static const _wsPort = int.fromEnvironment('WS_PORT', defaultValue: 81);

  static const _maxHistory = 720;
  static const _livePointEvery = Duration(seconds: 5);

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    host = p.getString('host') ?? host;
    userName = p.getString('user') ?? userName;
    demo = p.getBool('demo') ?? demo;
  }

  Future<void> saveSettings({required String host, required String user, required bool demo}) async {
    this.host = host.trim().isEmpty ? '192.168.4.1' : host.trim();
    userName = user.trim().isEmpty ? 'User' : user.trim();
    this.demo = demo;
    final p = await SharedPreferences.getInstance();
    await p.setString('host', this.host);
    await p.setString('user', userName);
    await p.setBool('demo', demo);
    await connect();
  }

  // ---------------------------------------------------------------- connection

  Future<void> connect() async {
    await _closeAll();
    history.clear();
    events.clear();
    state = DeviceState.empty;
    _lastLevels.clear();
    lastError = null;

    if (demo) {
      _sim = _Simulator(this);
      _sim!.start();
      status = ConnStatus.connected;
      notifyListeners();
      return;
    }

    status = ConnStatus.connecting;
    notifyListeners();
    try {
      final ch = WebSocketChannel.connect(Uri.parse('ws://$host:$_wsPort'));
      _ws = ch;
      await ch.ready.timeout(const Duration(seconds: 5));
      _wsSub = ch.stream.listen(_onMessage, onDone: _onClosed, onError: (e) => _onClosed(e));
      status = ConnStatus.connected;
      ch.sink.add('HELLO ${_safeName(userName)}');
      notifyListeners();
      unawaited(fetchHistory());
    } catch (e) {
      lastError = 'Cannot reach $host. Join the "HomeEnv" Wi-Fi first.';
      _onClosed(e);
    }
  }

  /// The device accepts letters, digits, space, '-' and '_' (max 16).
  String _safeName(String n) {
    final c = n.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim();
    if (c.isEmpty) return 'User';
    return c.length > 16 ? c.substring(0, 16) : c;
  }

  void _onClosed([Object? e]) {
    _wsSub?.cancel();
    _wsSub = null;
    _ws = null;
    if (_disposed || demo) return;
    status = ConnStatus.disconnected;
    notifyListeners();
    _reconnect?.cancel();
    _reconnect = Timer(const Duration(seconds: 3), () {
      if (!demo && status == ConnStatus.disconnected) _reconnectKeepData();
    });
  }

  /// Reconnect without clearing history/events (Wi-Fi hiccup).
  Future<void> _reconnectKeepData() async {
    status = ConnStatus.connecting;
    notifyListeners();
    try {
      final ch = WebSocketChannel.connect(Uri.parse('ws://$host:$_wsPort'));
      _ws = ch;
      await ch.ready.timeout(const Duration(seconds: 5));
      events.clear(); // the device resends its recent events on connect
      _wsSub = ch.stream.listen(_onMessage, onDone: _onClosed, onError: (e) => _onClosed(e));
      status = ConnStatus.connected;
      lastError = null;
      ch.sink.add('HELLO ${_safeName(userName)}');
      notifyListeners();
    } catch (e) {
      _onClosed(e);
    }
  }

  Future<void> _closeAll() async {
    _reconnect?.cancel();
    _sim?.stop();
    _sim = null;
    await _wsSub?.cancel();
    _wsSub = null;
    await _ws?.sink.close();
    _ws = null;
  }

  Future<void> fetchHistory() async {
    if (demo) return;
    try {
      final r = await http
          .get(Uri.parse('http://$host:$_httpPort/api/history'))
          .timeout(const Duration(seconds: 8));
      if (r.statusCode != 200) return;
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final now = DateTime.now();
      final pts = <HistoryPoint>[];
      for (final s in (j['samples'] as List)) {
        final a = (s as List).map((e) => (e as num).toInt()).toList();
        if (a.length < 7) continue;
        pts.add(HistoryPoint(now.subtract(Duration(seconds: a[0])),
            {'t': a[1], 'h': a[2], 'l': a[3], 'a': a[4], 'p': a[5], 'm': a[6]}));
      }
      // Device samples first, then whatever live points we already have.
      final newer = history.where((p) => pts.isEmpty || p.time.isAfter(pts.last.time));
      final merged = [...pts, ...newer];
      history
        ..clear()
        ..addAll(merged.length > _maxHistory ? merged.sublist(merged.length - _maxHistory) : merged);
      notifyListeners();
    } catch (_) {
      // History is optional; live data keeps working.
    }
  }

  // ------------------------------------------------------------------ messages

  void _onMessage(dynamic data) {
    try {
      final j = jsonDecode(data as String) as Map<String, dynamic>;
      switch (j['type']) {
        case 'state':
          _applyState(DeviceState.fromJson(j));
        case 'event':
          _addEvent(ActivityEvent(
            '${j['kind']}',
            '${j['user']}',
            '${j['text']}',
            DateTime.now().subtract(Duration(seconds: (j['age_s'] as num?)?.toInt() ?? 0)),
          ));
        case 'error':
          _alerts.add((Level.bad, 'Device: ${j['text']}'));
      }
    } catch (_) {
      // ignore malformed frames
    }
  }

  void _applyState(DeviceState s) {
    final prev = state;
    state = s;
    if (s.valid) {
      _checkAlerts(prev, s);
      final now = DateTime.now();
      if (now.difference(_lastLivePoint) >= _livePointEvery) {
        _lastLivePoint = now;
        history.add(HistoryPoint(now, {for (final d in kSensors) d.key: s.get(d.key)}));
        if (history.length > _maxHistory) history.removeAt(0);
      }
    }
    notifyListeners();
  }

  void _checkAlerts(DeviceState prev, DeviceState s) {
    for (final d in s.sensors) {
      if (d.isMotion) continue;
      final l = d.classify(s.get(d.key));
      final before = _lastLevels[d.key];
      _lastLevels[d.key] = l;
      // Alert when a reading leaves green, and again if it gets worse.
      // First reading counts as coming from green, so a reading that is
      // already orange/red when the app connects is reported too.
      if (l.index <= (before ?? Level.good).index) continue;
      final now = DateTime.now();
      final value = '${d.format(s.get(d.key))} ${d.unit}';
      final title = l == Level.bad ? '${d.name} critical' : '${d.name} needs attention';
      final msg = l == Level.bad ? '${d.name} is critical: $value' : '${d.name} is outside the optimal range: $value';
      _alerts.add((l, msg));
      Notifier.show(l, title, '$value · LED is ${l == Level.bad ? 'red' : 'orange'}');
      _addEvent(ActivityEvent('alert', 'App', msg, now), notify: false);
    }
  }

  void _addEvent(ActivityEvent e, {bool notify = true}) {
    events.insert(0, e);
    if (events.length > 100) events.removeLast();
    if (notify) notifyListeners();
  }

  // ------------------------------------------------------------------ commands

  bool get canControl => status == ConnStatus.connected && state.valid;

  void sendCommand(String cmd) {
    if (demo) {
      _sim?.command(userName, cmd);
    } else {
      _ws?.sink.add('CMD $cmd');
    }
  }

  /// Sends new limits for one sensor; the STM32 uses them for the RGB LED
  /// and the touchscreen, then reports them back to every client.
  void setThresholds(SensorDef d, Thresholds t) {
    if (d.isMotion || !t.valid) return;
    sendCommand('TH ${d.index} ${t.warnLo} ${t.goodLo} ${t.goodHi} ${t.warnHi}');
  }

  @override
  void dispose() {
    _disposed = true;
    _closeAll();
    _alerts.close();
    super.dispose();
  }
}

/// Simulated STM32 + NodeMCU, used in demo mode (no hardware needed).
/// Applies `TH` commands like the firmware does.
class _Simulator {
  final DeviceService svc;
  _Simulator(this.svc);

  Timer? _timer;
  final _rnd = Random();
  final List<Thresholds> th = [for (final d in kSensors.take(5)) d.thresholds];

  void start() {
    // One hour of fake history, one point per 10 s.
    final now = DateTime.now();
    for (var i = 360; i > 0; i--) {
      final t = now.subtract(Duration(seconds: i * 10));
      svc.history.add(HistoryPoint(t, _sample(t)));
    }
    _event('link', 'STM32', 'Connected');
    _event('join', 'Maria', 'joined');
    _event('join', svc.userName, 'joined');
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _step());
    _step();
  }

  void stop() => _timer?.cancel();

  Map<String, int> _sample(DateTime t) {
    final s = t.millisecondsSinceEpoch / 1000.0;
    double wave(double period, double amp) => sin(2 * pi * s / period) * amp;
    final air = 3600 + wave(900, 1400) + wave(97, 300) + _rnd.nextDouble() * 120;
    return {
      't': (228 + wave(1800, 25) + wave(60, 2)).round(),
      'h': (480 + wave(1200, 70) + _rnd.nextDouble() * 6).round(),
      'l': max(0, (2500 + wave(600, 2000) + _rnd.nextDouble() * 100)).round(),
      'a': air.round().clamp(0, 10000),
      'p': (10132 + wave(3600, 15)).round(),
      'm': _rnd.nextDouble() < 0.12 ? 1 : 0,
    };
  }

  void _step() {
    final v = _sample(DateTime.now());
    final state = DeviceState(
      raw: v,
      valid: true,
      stale: false,
      clients: 2,
      users: [svc.userName, 'Maria'],
      thresholds: List.of(th),
    );
    svc._applyState(DeviceState(
      raw: {...v, 'lv': state.overall.index},
      valid: true,
      stale: false,
      clients: 2,
      users: state.users,
      thresholds: state.thresholds,
    ));
  }

  void command(String user, String cmd) {
    final p = cmd.split(' ');
    if (p.length != 6 || p[0] != 'TH') return;
    final n = p.skip(1).map(int.tryParse).toList();
    if (n.contains(null) || n[0]! < 0 || n[0]! > 4) return;
    final t = Thresholds(n[1]!, n[2]!, n[3]!, n[4]!);
    if (!t.valid) return;
    th[n[0]!] = t;
    _event('cmd', user, cmd);
    _step();
  }

  void _event(String kind, String user, String text) =>
      svc._addEvent(ActivityEvent(kind, user, text, DateTime.now()));
}
