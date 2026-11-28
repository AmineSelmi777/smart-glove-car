import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/models/gateway_models.dart';
import '../data/gateway.dart';
import '../data/gateway_client.dart';
import '../data/mock_gateway.dart';

enum LinkMode { demo, gateway }

/// Owns the connection to the gateway (real or demo) and the latest telemetry.
/// Telemetry arrives at 50 Hz, so the UI is notified at most about 15 times per second.
class LinkController extends ChangeNotifier {
  Gateway _gw = MockGateway();
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _flush;
  bool _dirty = false;

  LinkMode mode = LinkMode.demo;
  String host = 'localhost';
  int port = 8080;
  bool secure = false;

  // Login (only used when the gateway runs with AUTH_REQUIRED=1)
  String? token;
  String? userEmail;
  bool authRequired = false;
  bool setupNeeded = false;
  bool get needsLogin => mode == LinkMode.gateway && authRequired && token == null;

  LinkState link = LinkState.disconnected;
  GatewayStatus status = const GatewayStatus();
  GloveData? glove;
  CarData? car;
  int? latencyMs;

  /// Latest packets at full rate (about 50/s), for widgets that animate every frame.
  final ValueNotifier<GloveData?> gloveLive = ValueNotifier(null);
  final ValueNotifier<CarData?> carLive = ValueNotifier(null);
  final List<GatewayEvent> events = []; // newest first

  Gateway get gateway => _gw;
  GatewayConfig get config => GatewayConfig(host: host, port: port, secure: secure, token: token);
  GatewayApi? get api => mode == LinkMode.gateway ? GatewayApi(config) : null;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    mode = p.getString('link_mode') == 'gateway' ? LinkMode.gateway : LinkMode.demo;
    host = p.getString('link_host') ?? 'localhost';
    port = p.getInt('link_port') ?? 8080;
    secure = p.getBool('link_secure') ?? false;
    token = p.getString('auth_token');
    userEmail = p.getString('auth_email');
    await _start();
  }

  Future<void> apply({LinkMode? mode, String? host, int? port, bool? secure}) async {
    this.mode = mode ?? this.mode;
    this.host = host ?? this.host;
    this.port = port ?? this.port;
    this.secure = secure ?? this.secure;
    final p = await SharedPreferences.getInstance();
    await p.setString('link_mode', this.mode == LinkMode.gateway ? 'gateway' : 'demo');
    await p.setString('link_host', this.host);
    await p.setInt('link_port', this.port);
    await p.setBool('link_secure', this.secure);
    await _start();
  }

  /// Asks the gateway whether it needs a login, checks the saved token, then connects.
  Future<void> _start() async {
    authRequired = false;
    setupNeeded = false;
    if (mode != LinkMode.gateway) {
      await _use(MockGateway());
      return;
    }
    try {
      final st = await GatewayApi(config).authStatus();
      authRequired = st.required;
      setupNeeded = st.setupNeeded;
      if (authRequired && token != null) {
        final email = await GatewayApi(config).me();
        if (email == null) {
          await _saveToken(null, null); // expired or rejected
        } else {
          userEmail = email;
        }
      }
    } catch (_) {
      // Old gateway without /api/auth, or unreachable: connect anyway, the client retries.
    }
    await _use(GatewayClient(config), connect: !needsLogin);
  }

  Future<void> _saveToken(String? t, String? email) async {
    token = t;
    userEmail = email;
    final p = await SharedPreferences.getInstance();
    if (t == null) {
      await p.remove('auth_token');
      await p.remove('auth_email');
    } else {
      await p.setString('auth_token', t);
      await p.setString('auth_email', email ?? '');
    }
  }

  /// Returns an error message, or null on success.
  Future<String?> signIn(String email, String password) => _authenticate(email, password, create: false);
  Future<String?> createOrganizer(String email, String password) => _authenticate(email, password, create: true);

  Future<String?> _authenticate(String email, String password, {required bool create}) async {
    try {
      final api = GatewayApi(config);
      final r = create ? await api.setup(email.trim(), password) : await api.login(email.trim(), password);
      await _saveToken(r.token, r.email);
      await _start();
      return null;
    } on AuthException catch (e) {
      return e.message;
    } catch (e) {
      return 'Cannot reach the gateway ($e)';
    }
  }

  Future<void> signOut() async {
    await _saveToken(null, null);
    await _start();
  }

  Future<void> _use(Gateway next, {bool connect = true}) async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final old = _gw;
    _gw = next;
    await old.dispose();

    link = LinkState.disconnected;
    status = const GatewayStatus();
    glove = null;
    car = null;
    gloveLive.value = null;
    carLive.value = null;
    latencyMs = null;
    events.clear();

    _subs.addAll([
      next.linkState.listen((s) {
        link = s;
        _touch();
      }),
      next.status.listen((s) {
        status = s;
        _touch();
      }),
      next.glove.listen((d) {
        glove = d;
        gloveLive.value = d;
        _touch();
      }),
      next.car.listen((d) {
        car = d;
        carLive.value = d;
        _touch();
      }),
      next.events.listen((e) {
        events.insert(0, e);
        if (events.length > 200) events.removeLast();
        _touch();
      }),
      next.latencyMs.listen((ms) {
        latencyMs = ms;
        _touch();
      }),
    ]);
    if (connect) await next.connect();
    notifyListeners();
  }

  void _touch() {
    _dirty = true;
    _flush ??= Timer.periodic(const Duration(milliseconds: 66), (_) {
      if (_dirty) {
        _dirty = false;
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _flush?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _gw.dispose();
    gloveLive.dispose();
    carLive.dispose();
    super.dispose();
  }
}