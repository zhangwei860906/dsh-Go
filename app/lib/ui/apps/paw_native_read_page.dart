import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../l10n/l10n.dart';
import 'paw_native_document.dart';
import 'paw_native_release.g.dart';
import 'paw_read_transport.dart';

/// A new, isolated WebView only for verified canonical bytes. Never attach its
/// native channel to the original external website or to the trading WebView.
class PawNativeReadPage extends StatefulWidget {
  const PawNativeReadPage({
    super.key,
    required this.connection,
    required this.onExit,
    required this.isAuthorized,
    this.active = true,
  });
  final DshConnection connection;
  final VoidCallback onExit;
  final bool Function() isAuthorized;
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
  PawReadTransport? _transport;
  PawNativeDocument? _document;
  WebViewController? _web;
  String? _error;
  bool _loading = true;
  int _epoch = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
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
      _fail("PAW_SCOPE_CHANGED");
      return;
    }
    final epoch = _epoch;
    setState(() {
      _loading = true;
      _error = null;
    });
    final transport = _transport = PawReadTransport(
      widget.connection,
      expectedVersion: pawExpectedVersion,
      expectedSha256: pawExpectedSiteSha256,
    );
    try {
      await transport.discover();
      final bytes = await transport.loadArtifact();
      if (!_current(epoch)) return;
      final doc = _document = PawNativeDocument.verified(bytes, transport.available);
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
    } on PawHostException catch (e) {
      if (_current(epoch)) _fail(e.code);
    } on Object {
      if (_current(epoch)) _fail('DSH_HOST_READ_UNAVAILABLE');
    }
  }

  Future<void> _request(
    int epoch,
    WebViewController web,
    PawNativeDocument doc,
    PawReadTransport transport,
    String wire,
  ) async {
    if (!_current(epoch)) return;
    final m = doc.accept(wire);
    if (m == null) return;
    final id = m['id'] as int;
    String? script;
    try {
      final result = await transport.read(m['action'] as String, m['args'] as Map<String, Object?>);
      if (!_current(epoch)) return;
      script = doc.reply(id, payload: result);
    } on PawHostException catch (e) {
      if (!_current(epoch)) return;
      if ([401, 403, 503].contains(e.status) && !transport.available.contains(m['action'])) {
        _fail(e.code);
        return;
      }
      script = doc.reply(id, code: e.code);
    } on Object {
      if (_current(epoch)) script = doc.reply(id, code: 'DSH_ORIGINAL_READ_FAILED');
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
  void dispose() {
    _retire();
    super.dispose();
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
              TextButton(onPressed: widget.onExit, child: Text(context.l10n.worldWorkbenchOriginalSite)),
            ],
          ),
        ),
      );
    }
    return WebViewWidget(controller: _web!);
  }
}
