import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../l10n/l10n.dart';
import 'paw_native_document.dart';
import 'paw_native_release.g.dart';
import 'paw_workbench_transport.dart';

/// A new, isolated WebView only for verified canonical bytes. Never attach its
/// native channel to the original external website or to the trading WebView.
/// The parent owns authorization, storage and the DSH hand-off; the child has
/// no network and no arbitrary RPC.
class PawNativeReadPage extends StatefulWidget {
  const PawNativeReadPage({
    super.key,
    required this.connection,
    required this.onExit,
    required this.isAuthorized,
    required this.storage,
    required this.onStorageChanged,
    required this.onDiscuss,
    this.onOriginalSite,
    this.routeRequested,
    this.initialRoute,
    this.onRouteChanged,
    this.active = true,
  });
  final DshConnection connection;
  final VoidCallback onExit;
  final bool Function() isAuthorized;
  final Map<String, Map<String, String>> storage;
  final void Function(String storage, String op, String key, String? value) onStorageChanged;
  final Future<void> Function(String text, String? pin) onDiscuss;
  final VoidCallback? onOriginalSite;
  final ValueNotifier<String?>? routeRequested;
  final String? initialRoute;
  final ValueChanged<String>? onRouteChanged;
  final bool active;

  static NavigationDecision navigationPolicy(NavigationRequest request) {
    final u = Uri.tryParse(request.url);
    return u != null && u.scheme == 'about' && (u.path == 'blank' || u.path == 'srcdoc')
        ? NavigationDecision.navigate
        : NavigationDecision.prevent;
  }

  @override
  State<PawNativeReadPage> createState() => _PawNativeReadPageState();
}

class _PawNativeReadPageState extends State<PawNativeReadPage> {
  PawWorkbenchTransport? _transport;
  PawNativeDocument? _document;
  WebViewController? _web;
  String? _error;
  bool _loading = true;
  int _epoch = 0;
  String? _pendingRoute;
  String? _lastRoute;

  @override
  void initState() {
    super.initState();
    widget.routeRequested?.addListener(_onRoute);
    _lastRoute = widget.initialRoute;
    unawaited(_start());
  }

  @override
  void dispose() {
    widget.routeRequested?.removeListener(_onRoute);
    _retire();
    super.dispose();
  }

  void _onRoute() {
    final next = widget.routeRequested?.value;
    if (next == null || !isPawWorkbenchRoute(next)) return;
    _lastRoute = next;
    final web = _web;
    final doc = _document;
    if (web == null || doc == null) {
      _pendingRoute = next;
      return;
    }
    unawaited(web.runJavaScript(doc.route(next)).catchError((Object _) {}));
  }

  bool _current(int epoch) => mounted && epoch == _epoch && widget.isAuthorized();

  void _retire() {
    _epoch++;
    _document?.close();
    _transport?.close();
    _document = null;
    _transport = null;
    _web = null;
  }

  void _fail(String code) {
    _retire();
    if (mounted) {
      setState(() {
        _loading = false;
        _error = code;
      });
    }
  }

  Future<void> _start() async {
    _retire();
    if (!widget.isAuthorized()) {
      _fail('PAW_SCOPE_CHANGED');
      return;
    }
    final epoch = _epoch;
    setState(() {
      _loading = true;
      _error = null;
    });
    final transport = _transport = PawWorkbenchTransport(
      widget.connection,
      expectedVersion: pawExpectedVersion,
      expectedSha256: pawExpectedSiteSha256,
    );
    try {
      final status = await transport.discover();
      final bytes = await transport.loadArtifact();
      if (!_current(epoch)) return;
      final initialRoute = _lastRoute;
      _pendingRoute = null;
      final doc = _document = PawNativeDocument.verified(
        bytes,
        reads: transport.available,
        writes: transport.writes,
        readOnly: status['read_only'] == true,
        storage: widget.storage,
        initialRoute: initialRoute,
      );
      final web = WebViewController();
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: PawNativeReadPage.navigationPolicy,
          onWebResourceError: (error) {
            if (_current(epoch) && error.isForMainFrame != false) _fail('DSH_WEBVIEW_CLOSED');
          },
        ),
      );
      await web.addJavaScriptChannel(
        'PawHostNative',
        onMessageReceived: (m) => unawaited(_request(epoch, web, doc, transport, m.message)),
      );
      if (!_current(epoch)) return;
      await web.loadHtmlString(doc.html);
      if (!_current(epoch)) return;
      setState(() {
        _web = web;
        _loading = false;
      });
      final route = _pendingRoute;
      if (route != null) {
        _pendingRoute = null;
        unawaited(web.runJavaScript(doc.route(route)).catchError((Object _) {}));
      }
    } on PawHostException catch (e) {
      if (_current(epoch)) _fail(e.code);
    } on Object {
      if (_current(epoch)) _fail('DSH_HOST_UNAVAILABLE');
    }
  }

  Future<void> _request(
    int epoch,
    WebViewController web,
    PawNativeDocument doc,
    PawWorkbenchTransport transport,
    String wire,
  ) async {
    if (!_current(epoch)) return;
    final m = doc.accept(wire);
    if (m == null) return;
    if (m.op == 'route') {
      final hash = m.value!;
      if (_pendingRoute == null || _pendingRoute == hash) {
        _lastRoute = hash;
        widget.onRouteChanged?.call(hash);
      }
      return;
    }
    if (m.op == 'storage') {
      widget.onStorageChanged(m.storage!, m.storageOp!, m.key!, m.value);
      return;
    }
    final id = m.id!;
    String? script;
    try {
      switch (m.op) {
        case 'discuss':
          await widget.onDiscuss(m.text!, m.pin);
          if (!_current(epoch)) return;
          script = doc.reply(id, payload: const {'accepted': true});
        case 'write':
          final result = await transport.write(m.action!, m.args!);
          if (!_current(epoch)) return;
          script = result['unknown'] == true
              ? doc.reply(id, payload: {'unknown': true, 'code': result['code'] ?? 'PAW_WRITE_RESULT_UNKNOWN'})
              : doc.reply(id, payload: result);
        default:
          final result = await transport.read(m.action!, m.args!);
          if (!_current(epoch)) return;
          script = doc.reply(id, payload: result);
      }
    } on PawHostException catch (e) {
      if (!_current(epoch)) return;
      if (e.code == 'PAW_SCOPE_CHANGED' || e.code == 'PAW_SCOPE_NOT_AUTHORIZED' || e.code == 'DSH_ORIGINAL_CONNECTION_REQUIRED') {
        _fail(e.code);
        return;
      }
      script = doc.reply(id, code: e.code, unknown: e.unknown);
    } on Object {
      if (_current(epoch)) script = doc.reply(id, code: m.op == 'write' ? 'PAW_ORIGINAL_WRITE_REFUSED' : 'PAW_ORIGINAL_READ_FAILED');
    }
    if (_current(epoch) && script != null) {
      try {
        await web.runJavaScript(script);
      } on Object {
        if (_current(epoch)) _fail('DSH_WEBVIEW_CLOSED');
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !widget.active,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && widget.active) widget.onExit();
    },
    child: _body(context),
  );

  Widget _body(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error case final e?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(context.l10n.worldWorkbenchLoadFailed, textAlign: TextAlign.center),
              const SizedBox(height: 8),
              Text(e, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              FilledButton(onPressed: _start, child: Text(context.l10n.commonRetry)),
              TextButton(onPressed: widget.onExit, child: Text(context.l10n.worldHome)),
            ],
          ),
        ),
      );
    }
    return WebViewWidget(controller: _web!);
  }
}
