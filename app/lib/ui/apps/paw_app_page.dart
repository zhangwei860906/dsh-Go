import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../l10n/l10n.dart';
import '../../state/paw_agent_intent.dart';
import '../../state/read_list_identity.dart';
import '../web/web_file_chooser.dart';
import 'paw_agent_sheet_host.dart';
import 'paw_trading_entry.dart';

/// An isolated app surface: no DSH Web layout CSS, toolbar overlay or timed
/// reload is injected into PAW's trading UI.
/// Test seam for the one-time DSH handoff. Production uses the live DSH
/// connection selected by the app; `null` keeps the existing direct entry.
typedef PawTradingHandoffResolver = Future<Uri?> Function(DshConnection? connection);

class PawAppPage extends ConsumerStatefulWidget {
  const PawAppPage({super.key, this.workbench = false, this.active = true, this.onExit, this.handoffResolver});

  final bool workbench;
  final bool active;
  final VoidCallback? onExit;
  final PawTradingHandoffResolver? handoffResolver;

  static final Uri workbenchEntry = Uri.parse('https://paw-workbench-mobile-20261114.zw259577304.chatgpt.site/');
  Uri get startUri => workbench ? workbenchEntry : entry;

  static final Uri entry = Uri.parse('https://paw-43-106-15-201.sslip.io/paw/mobile');

  static bool _isPawUri(Uri? uri) => uri != null && uri.scheme == 'https' && uri.host == entry.host && uri.port == 443;

  static NavigationDecision navigationPolicy(NavigationRequest request) {
    if (!request.isMainFrame) return NavigationDecision.navigate;
    final uri = Uri.tryParse(request.url);
    return _isPawUri(uri) ? NavigationDecision.navigate : NavigationDecision.prevent;
  }

  /// The owner-private workbench needs the owner's own ChatGPT sign-in. The
  /// sign-in and its callback stay inside this isolated WebView; every other
  /// site is still refused as a main-frame navigation, and no credential is
  /// read, stored or forwarded by the app.
  static const Set<String> workbenchSignInHosts = <String>{
    'auth.openai.com',
    'auth0.openai.com',
    'chatgpt.com',
    'chat.openai.com',
  };

  static NavigationDecision workbenchNavigationPolicy(NavigationRequest request) {
    if (!request.isMainFrame) return NavigationDecision.navigate;
    final uri = Uri.tryParse(request.url);
    if (uri == null || uri.scheme != 'https' || uri.port != 443) return NavigationDecision.prevent;
    final host = uri.host.toLowerCase();
    return host == workbenchEntry.host || workbenchSignInHosts.contains(host)
        ? NavigationDecision.navigate
        : NavigationDecision.prevent;
  }

  @override
  ConsumerState<PawAppPage> createState() => _PawAppPageState();
}

enum _BackTarget { shellHistory, documentHistory, host }

class _PawAppPageState extends ConsumerState<PawAppPage> {
  final _chooser = WebFileChooser();
  late final WebViewController _web = WebViewController();
  Uri? _mainUri;
  bool _loading = true;
  bool _failed = false;
  bool _loginMode = false;
  bool _authRequired = false;
  String? _handoffFailure;
  int _sessionProbeGeneration = 0;
  int _progress = 0;
  bool _handoffAttempted = false;
  int _entryNavigationEpoch = 0;
  bool _handlingBack = false;
  DateTime? _lastBackAt;
  double _edgeDragDistance = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  DshConnection? _liveConnection() {
    final carrier = ref.read(readListLiveConnectionProvider)?.client.carrier;
    return carrier is DshHttpCarrier ? carrier.connection : null;
  }

  /// One handoff attempt. Any failure is a fallback, never a new login UI: the
  /// existing PAW entry still opens and shows PAW's own Owner sign-in.
  Future<Uri> _resolveEntry() async {
    if (widget.workbench) return widget.startUri;
    final epoch = _entryNavigationEpoch;
    String? failure;
    _handoffFailure = null;
    try {
      final resolver = widget.handoffResolver;
      final Uri? resolved;
      if (resolver != null) {
        resolved = await resolver(_liveConnection());
      } else {
        resolved = (await PawTradingEntry(entry: PawAppPage.entry, connection: _liveConnection()).resolve()).uri;
      }
      if (resolved != null) return resolved;
    } on PawTradingEntryException catch (error) {
      failure = error.code.name;
    } on Object {
      failure = PawTradingEntryCode.invalid.name;
    }
    if (mounted && epoch == _entryNavigationEpoch) {
      setState(() {
        _handoffFailure = failure;
        _loading = false;
      });
    }
    return widget.startUri;
  }

  Future<void> _retry() async {
    if (!mounted) return;
    setState(() {
      _failed = false;
      _loading = true;
      _authRequired = false;
      _handoffFailure = null;
    });
    await _start(handoff: true);
  }

  Future<void> _useDirectEntry() async {
    if (!mounted) return;
    _handoffAttempted = true;
    _entryNavigationEpoch++;
    setState(() {
      _failed = false;
      _loading = true;
      _authRequired = false;
      _handoffFailure = null;
    });
    await _web.loadRequest(widget.startUri);
  }

  Future<void> _start({bool handoff = false}) async {
    _handoffAttempted = handoff;
    final epoch = ++_entryNavigationEpoch;
    try {
      await _web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _chooser.attach(_web);
      // G1-03/G1-05: the trading page's floating orb (agent-orb.js, in the paw
      // repo) posts an `open-agent` intent here instead of opening an in-page
      // agent. The singleton sheet host consumes it; the payload carries the
      // G2 envelope placeholder fields (`context`). Orb-side JS is described
      // in `patch-paw-orb.md` for the lead to merge into the paw repo.
      if (!widget.workbench) {
        await _web.addJavaScriptChannel('PawAgentOpen', onMessageReceived: _onPawAgentOpen);
        await _web.addJavaScriptChannel('PawOwnerSession', onMessageReceived: _onOwnerSession);
      }
      await _web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) async {
            final epoch = request.isMainFrame ? ++_entryNavigationEpoch : _entryNavigationEpoch;
            if (widget.workbench && request.isMainFrame) {
              final uri = Uri.tryParse(request.url);
              if (uri != null && PawAppPage.workbenchSignInHosts.contains(uri.host)) {
                if (!_loginMode) setState(() => _loginMode = true);
              } else if (uri != null && uri.host == PawAppPage.workbenchEntry.host) {
                if (_loginMode || _authRequired) {
                  setState(() {
                    _loginMode = false;
                    _authRequired = false;
                  });
                }
              }
            }
            final decision = widget.workbench
                ? PawAppPage.workbenchNavigationPolicy(request)
                : PawAppPage.navigationPolicy(request);
            if (!widget.workbench &&
                request.isMainFrame &&
                decision == NavigationDecision.navigate &&
                !_handoffAttempted &&
                Uri.tryParse(request.url)?.path == '/v2/agent-ui/login') {
              // First use WebKit's existing PAW session. Only a real redirect
              // to Owner login needs a DSH host handoff; a slow/disconnected
              // host must not delay an already authenticated trading page.
              _handoffAttempted = true;
              final entry = await _resolveEntry();
              if (!mounted || epoch != _entryNavigationEpoch) return NavigationDecision.prevent;
              if (entry != widget.startUri) {
                try {
                  await _web.loadRequest(entry);
                } on Object {
                  if (mounted) {
                    setState(() {
                      _failed = true;
                      _loading = false;
                    });
                  }
                }
                return NavigationDecision.prevent;
              }
            }
            if (decision == NavigationDecision.prevent && request.isMainFrame) {
              _offerExternal(request.url);
            }
            return decision;
          },
          onPageStarted: (url) {
            if (!mounted) return;
            var uri = Uri.tryParse(url);
            // A one-time ticket lives only in the navigation URL. Drop its
            // query from retained state; the PAW server already consumed it.
            if (uri != null && uri.path == '/paw/sso/enter') uri = uri.replace(query: '');
            _mainUri = uri;
            _sessionProbeGeneration++;
            _chooser.invalidate();
            setState(() {
              _loading = true;
              _failed = false;
              _authRequired = false;
              _progress = 0;
            });
          },
          onProgress: (value) {
            if (mounted) {
              setState(() => _progress = value);
            }
          },
          onPageFinished: (_) {
            if (!mounted) return;
            final uri = _mainUri ?? widget.startUri;
            setState(() {
              _loading = false;
              if (widget.workbench && uri.host == PawAppPage.workbenchEntry.host) {
                _loginMode = false;
                _authRequired = false;
              }
            });
            if (!widget.workbench && _handoffFailure != null && PawAppPage._isPawUri(uri)) {
              unawaited(_checkOwnerSession());
            }
          },
          onHttpError: (error) {
            if (!mounted) return;
            // WKWebView reports navigation-response HTTP errors without a URI.
            // Other implementations provide the request/response URI, so
            // unrelated resource failures must not replace the current page.
            final failedUri = error.request?.uri ?? error.response?.uri;
            if (failedUri != null && failedUri != (_mainUri ?? widget.startUri)) return;
            if (failedUri == null && !_loading) return;
            final code = error.response?.statusCode;
            if (code == null || code < 400) return;
            setState(() {
              _loading = false;
              _failed = true;
              _authRequired = code == 401 || code == 403;
            });
          },
          onWebResourceError: (error) {
            // The iOS WebKit delegate forwards content-process termination
            // here as a main-frame error. Recovery is explicit, never an
            // automatic replay of the last order or request.
            if (!mounted || error.isForMainFrame == false) return;
            setState(() {
              _loading = false;
              _failed = true;
            });
          },
        ),
      );
      final entry = handoff ? await _resolveEntry() : widget.startUri;
      if (!mounted || epoch != _entryNavigationEpoch) return;
      await _web.loadRequest(entry);
    } on Object {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  // Use the WebView's existing HttpOnly session. Only a verified boolean
  // crosses the bridge; cookies and the session response remain in WebKit.
  Future<void> _checkOwnerSession() async {
    final generation = ++_sessionProbeGeneration;
    try {
      await _web.runJavaScript("""
        (() => {
          if (location.origin !== 'https://paw-43-106-15-201.sslip.io') return;
          const controller = new AbortController();
          const timer = setTimeout(() => controller.abort(), 5000);
          fetch('/api/agent-ui/file/v1/session', {
            credentials: 'same-origin', cache: 'no-store', signal: controller.signal
          }).then(async response => {
            if (!response.ok || response.redirected) return;
            const session = await response.json();
            if (session.ok === true && session.authMode === 'account' &&
                session.paired === true && session.scope === 'apps/paw-agent-ui') {
              PawOwnerSession.postMessage(JSON.stringify({
                generation: $generation, authenticated: true
              }));
            }
          }).catch(() => {}).finally(() => clearTimeout(timer));
        })();
      """);
    } on Object {
      // A failed probe preserves the original login guidance and retry action.
    }
  }

  void _onOwnerSession(JavaScriptMessage message) {
    if (!mounted || widget.workbench || _failed || _loading || !PawAppPage._isPawUri(_mainUri)) {
      return;
    }
    try {
      final value = jsonDecode(message.message);
      if (value is Map &&
          value['generation'] == _sessionProbeGeneration &&
          value['authenticated'] == true &&
          _handoffFailure != null) {
        setState(() => _handoffFailure = null);
      }
    } on FormatException {
      // Ignore malformed page messages.
    }
  }

  /// G1-03/G1-05: the orb's `open-agent` intent → the singleton sheet host.
  /// Malformed or foreign payloads are dropped; the host is idempotent, so a
  /// repeated intent focuses the existing sheet without stacking a window.
  void _onPawAgentOpen(JavaScriptMessage message) {
    final intent = PawAgentOpenIntent.tryParse(message.message);
    if (intent == null || !mounted) return;
    PawAgentSheetHost.deliverIntent(intent);
  }

  Future<_BackTarget> _backTarget() async {
    final uri = Uri.tryParse(await _web.currentUrl() ?? '');
    if (widget.workbench) {
      if (uri == null ||
          (uri.host != PawAppPage.workbenchEntry.host && !PawAppPage.workbenchSignInHosts.contains(uri.host))) {
        return _BackTarget.host;
      }
      if (uri.host != PawAppPage.workbenchEntry.host) return _BackTarget.host;
      return await _web.canGoBack() ? _BackTarget.documentHistory : _BackTarget.host;
    }
    if (uri == null || !PawAppPage._isPawUri(uri)) return _BackTarget.host;
    final path = uri.path.endsWith('/') ? uri.path.substring(0, uri.path.length - 1) : uri.path;
    if (path == '/v2/agent-ui/login') return _BackTarget.host;
    if (path == PawAppPage.entry.path || path == '/paw/mobile/index.html') {
      // The mobile shell pushes same-URL history for tabs, charts and dialogs.
      // Its depth zero is the boundary even when a login precedes it in WebKit.
      final depth = await _web.runJavaScriptReturningResult('Number(history.state?.pawMobileShell?.depth ?? -1)');
      if (depth is! num || depth < 0) throw StateError('PAW history is not ready');
      return depth > 0 ? _BackTarget.shellHistory : _BackTarget.host;
    }
    return await _web.canGoBack() ? _BackTarget.documentHistory : _BackTarget.host;
  }

  bool get _isCurrent => mounted && widget.active && ModalRoute.of(context)?.isCurrent == true;

  void _exit() {
    if (widget.onExit case final exit?) {
      exit();
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> _back() async {
    // G1-09: while the singleton sheet is visible it owns system back; the
    // trading history must not step at the same time (the sheet's PopScope
    // receives the same blocked pop and collapses itself).
    if (PawAgentSheetHost.isVisible) return;
    if (_handlingBack || !_isCurrent) return;
    final now = DateTime.now();
    final last = _lastBackAt;
    if (last != null && now.difference(last) < const Duration(milliseconds: 450)) return;
    _lastBackAt = now;
    _handlingBack = true;
    try {
      const timeout = Duration(seconds: 2);
      final target = await _backTarget().timeout(timeout);
      if (!_isCurrent) return;
      switch (target) {
        case _BackTarget.shellHistory:
          // Use the same History API as PAW's in-page back button: its
          // popstate listener restores the tab, chart and scroll position.
          await _web.runJavaScript('history.back()').timeout(timeout);
        case _BackTarget.documentHistory:
          await _web.goBack().timeout(timeout);
        case _BackTarget.host:
          _exit();
      }
    } on Object {
      // A busy WebView may still hold a trade draft. Closing the container
      // after a failed history query must be an explicit user choice.
      if (mounted && _isCurrent) {
        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(context.l10n.pawBackUnavailable),
            persist: false,
            action: SnackBarAction(
              label: context.l10n.commonClose,
              onPressed: () {
                if (_isCurrent) _exit();
              },
            ),
          ),
        );
      }
    } finally {
      _handlingBack = false;
    }
  }

  void _offerExternal(String raw) {
    final uri = Uri.tryParse(raw);
    if (!mounted || !widget.active || uri == null || uri.scheme != 'https') return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.pawExternalLink),
          persist: false,
          action: SnackBarAction(
            label: context.l10n.pawOpenBrowser,
            onPressed: () => unawaited(launchUrl(uri, mode: LaunchMode.externalApplication)),
          ),
        ),
      );
    });
  }

  @override
  void dispose() {
    _chooser.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope<void>(
      canPop: !widget.active,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && widget.active) unawaited(_back());
      },
      child: Scaffold(
        // PAW owns the entire visible page. Do not add a DSH toolbar above
        // its trading UI; the iOS leading-edge gesture and system back route
        // through the same history-aware handler.
        body: SafeArea(
          child: Column(
            children: [
              // Keep a stable notice slot so showing/clearing guidance resizes
              // the existing WebView without covering its tabs or recreating it.
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!widget.workbench && _handoffFailure != null && !_failed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      child: Material(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.pawTradingHandoffUnavailable,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                              TextButton(onPressed: () => unawaited(_retry()), child: Text(l10n.commonRetry)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (widget.workbench && _loginMode && !_failed)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      child: Material(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(l10n.worldWorkbenchLoginHint, style: Theme.of(context).textTheme.bodySmall),
                              ),
                              TextButton(
                                onPressed: () {
                                  setState(() => _loginMode = false);
                                  unawaited(_web.loadRequest(widget.startUri));
                                },
                                child: Text(l10n.worldWorkbenchReturn),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              Expanded(
                child: Stack(
                  children: [
                    if (!_failed) WebViewWidget(controller: _web),
                    if (_failed)
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _authRequired
                                  ? (widget.workbench
                                        ? l10n.worldWorkbenchLoginRequired
                                        : l10n.pawTradingHandoffUnavailable)
                                  : (widget.workbench ? l10n.worldWorkbenchLoadFailed : l10n.pawLoadFailed),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            if (widget.workbench) ...<Widget>[
                              FilledButton(
                                onPressed: () {
                                  setState(() {
                                    _failed = false;
                                    _loginMode = true;
                                  });
                                  unawaited(_web.loadRequest(Uri.parse('https://chatgpt.com/')));
                                },
                                child: Text(l10n.worldWorkbenchLogin),
                              ),
                              const SizedBox(height: 8),
                              FilledButton.tonal(
                                onPressed: () {
                                  setState(() {
                                    _failed = false;
                                    _loginMode = false;
                                    _authRequired = false;
                                  });
                                  unawaited(_web.loadRequest(widget.startUri));
                                },
                                child: Text(l10n.commonRetry),
                              ),
                              TextButton(
                                onPressed: () =>
                                    unawaited(launchUrl(widget.startUri, mode: LaunchMode.externalApplication)),
                                child: Text(l10n.pawOpenBrowser),
                              ),
                            ] else ...<Widget>[
                              // Trading: retry a fresh one-time handoff, or continue
                              // with PAW's own Owner sign-in. Both are explicit.
                              FilledButton(onPressed: () => unawaited(_retry()), child: Text(l10n.commonRetry)),
                              const SizedBox(height: 8),
                              FilledButton.tonal(
                                onPressed: () => unawaited(_useDirectEntry()),
                                child: Text(l10n.pawTradingLogin),
                              ),
                            ],
                          ],
                        ),
                      ),
                    if (_loading)
                      Align(
                        alignment: Alignment.topCenter,
                        child: LinearProgressIndicator(value: _progress == 0 ? null : _progress / 100, minHeight: 2),
                      ),
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: 20,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragStart: (_) => _edgeDragDistance = 0,
                        onHorizontalDragUpdate: (details) {
                          _edgeDragDistance += details.primaryDelta ?? 0;
                        },
                        onHorizontalDragEnd: (_) {
                          if (_edgeDragDistance >= 72) unawaited(_back());
                          _edgeDragDistance = 0;
                        },
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
