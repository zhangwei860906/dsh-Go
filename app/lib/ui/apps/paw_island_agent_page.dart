import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../l10n/l10n.dart';
import 'paw_app_page.dart';

/// An independent iOS island presentation. The normal PawAppPage is never
/// touched. This uses the existing Owner-gated mobile origin and its original
/// AI orb, with the normal WKWebView cookie store. No business writes.
class PawIslandAgentPage extends StatefulWidget {
  const PawIslandAgentPage({super.key});

  @override
  State<PawIslandAgentPage> createState() => _PawIslandAgentPageState();
}

class _PawIslandAgentPageState extends State<PawIslandAgentPage> {
  late final WebViewController _web = WebViewController();
  Timer? _timer;
  int _generation = 0;
  bool _ready = false;
  bool _login = false;
  bool _failed = false;
  bool _opening = false;

  static const _activate = """
    (() => {
      const api = window.PAW_TRADE_AGENT_ORB;
      const root = document.getElementById('paw-trading-agent-orb');
      const trigger = document.getElementById('paw-orb-trigger');
      const panel = document.getElementById('paw-orb-panel');
      const editor = document.getElementById('paw-orb-editor');
      if (!api || !root || !trigger || !panel || !editor) return 'not_ready';
      if (root.hidden || !root.getClientRects().length || !trigger.getClientRects().length)
        return 'blocked';
      const opened = () => !panel.hidden && panel.getClientRects().length > 0
        && panel.getAttribute('aria-label') === '交易智能体'
        && editor.getClientRects().length > 0;
      if (opened()) return 'opened';
      // This is the original AI orb action, requested by the island tap.
      // It can ask for speech permission; it never sends a task or an order.
      trigger.click();
      return opened() ? 'opened' : 'blocked';
    })()
  """;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  void _trace(String event) {
    unawaited(const MethodChannel('dsh/notify').invokeMethod<void>('pawIslandTrace', event).catchError((Object _) {}));
  }

  void _fail() {
    if (!mounted) return;
    _timer?.cancel();
    _trace('agent_ui_not_verified');
    setState(() {
      _failed = true;
      _ready = false;
      _login = false;
    });
  }

  Future<void> _start() async {
    try {
      await _web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: PawAppPage.navigationPolicy,
          onPageStarted: (_) {
            if (!mounted) return;
            _generation++;
            _timer?.cancel();
            setState(() {
              _ready = false;
              _login = false;
              _failed = false;
            });
          },
          onPageFinished: (raw) {
            if (!mounted) return;
            final uri = Uri.tryParse(raw);
            if (uri?.host != PawAppPage.entry.host || uri?.scheme != 'https') {
              _fail();
              return;
            }
            if (uri!.path == '/v2/agent-ui/login') {
              _trace('agent_waiting_login');
              setState(() => _login = true);
              return;
            }
            if (!const {'/paw/mobile', '/paw/mobile/', '/paw/mobile/index.html'}.contains(uri.path)) {
              // The user's history button is part of the original orb. Once it
              // is deliberately used in this separate route, allow its existing
              // same-origin conversation page; never send a navigation to PAW.
              if (uri.path == '/v2/agent-ui/index.html' && uri.queryParameters['project'] == 'trading') {
                setState(() => _ready = true);
                return;
              }
              _fail();
              return;
            }
            _trace('agent_document_loaded');
            unawaited(_probe(_generation, 20));
          },
          onHttpError: (error) {
            final uri = error.request?.uri ?? error.response?.uri;
            if (uri == null || uri.path == '/paw/mobile') _fail();
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame != false) _fail();
          },
        ),
      );
      await _web.loadRequest(PawAppPage.entry);
    } on Object {
      _fail();
    }
  }

  Future<void> _probe(int generation, int remaining) async {
    if (!mounted || generation != _generation || _opening || _failed) return;
    _opening = true;
    String status;
    try {
      status = (await _web.runJavaScriptReturningResult(_activate)).toString().replaceAll('"', '');
    } on Object {
      status = 'not_ready';
    } finally {
      _opening = false;
    }
    if (!mounted || generation != _generation) return;
    if (status == 'opened') {
      _trace('agent_ui_verified');
      setState(() => _ready = true);
    } else if (status == 'not_ready' && remaining > 0) {
      _timer = Timer(const Duration(milliseconds: 500), () => unawaited(_probe(generation, remaining - 1)));
    } else {
      _fail();
    }
  }

  @override
  void dispose() {
    _generation++;
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          key: const ValueKey('close-paw-island-agent'),
          tooltip: l10n.commonClose,
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close),
        ),
        title: const Text('PAW AI'),
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _web),
          if (!_ready && !_login)
            Positioned.fill(
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Center(
                  child: _failed
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(padding: const EdgeInsets.all(16), child: Text(l10n.pawIslandOpenFailed)),
                            FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonClose)),
                          ],
                        )
                      : const CircularProgressIndicator(),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
