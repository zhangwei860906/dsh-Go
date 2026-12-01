import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../l10n/l10n.dart';
import '../theme/theme.dart';
import 'paw_app_page.dart';

/// PAW's one market entry, rendered read-only.
///
/// This is not a second market page: the document is the same PAW mobile entry
/// the trading world already loads ([PawAppPage.entry]), asked for its market
/// route (`?show=market-list`), so the quote list, search, chart hand-off and
/// every market world (coin, CNF, stock) stay PAW's single surface. There is no
/// per-market native page and no second catalog.
///
/// The only native work is the part a WebView cannot state for itself:
///
/// * why trading stays unavailable (no trading-agent role on this host);
/// * the gateway's own read-provider discovery. The probe reads
///   `/api/paw-trading/v1/market/providers` inside the authenticated document,
///   with the same origin/cookies the market surface uses, and reports the
///   result by name. It registers nothing, evaluates no provider code and never
///   invents a quote: an unreachable registry is shown as unreachable.
///
/// No session, order, account selection, paper run or write of any kind leaves
/// this view.
class PawMarketReadView extends StatefulWidget {
  const PawMarketReadView({super.key, required this.onRecheckRole, required this.onClose});

  /// Asks the caller to re-verify the trading-agent role. It never forces a
  /// role into place; if the host still has none, this view stays.
  final VoidCallback onRecheckRole;
  final VoidCallback onClose;

  /// The market route of the unified mobile entry — one URL for every market
  /// world, never a market-specific native destination.
  static final Uri entry = PawAppPage.entry.replace(queryParameters: const {'show': 'market-list'});

  @override
  State<PawMarketReadView> createState() => _PawMarketReadViewState();
}

class _PawMarketReadViewState extends State<PawMarketReadView> {
  late final WebViewController _web = WebViewController();
  bool _loading = true;
  bool _failed = false;
  bool _login = false;
  /// -1: discovery not answered yet; >=0: manifests the gateway reported.
  int _providers = -1;
  String _providerIds = '';
  String? _providerError;

  // The same discovery envelope the Web market surface reads
  // (`market-provider-bootstrap.js`, contract `paw.market.provider-registry.v1`).
  // Read-only: GET, same-origin credentials, no evaluation of manifest code.
  static const _discover = """
    (async () => {
      try {
        const response = await fetch('/api/paw-trading/v1/market/providers',
          {method: 'GET', credentials: 'same-origin', cache: 'no-store'});
        if (!response.ok) return 'PROVIDERS_HTTP_' + response.status;
        const body = await response.json();
        const ids = (body && Array.isArray(body.manifests) ? body.manifests : [])
          .map((manifest) => String((manifest && manifest.id) || '?')).slice(0, 8);
        return 'PROVIDERS_OK ' + ids.length + ' ' + ids.join(',');
      } catch (error) {
        return 'PROVIDERS_UNREACHABLE';
      }
    })()
  """;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      await _web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _web.setNavigationDelegate(
        NavigationDelegate(
          // The same origin policy the PAW trading world uses: the market
          // surface may navigate inside its own document only.
          onNavigationRequest: PawAppPage.navigationPolicy,
          onPageStarted: (_) {
            if (!mounted) return;
            setState(() {
              _loading = true;
              _failed = false;
              _login = false;
            });
          },
          onPageFinished: (raw) => unawaited(_finished(raw)),
          onWebResourceError: (error) {
            if (!mounted || error.isForMainFrame == false) return;
            setState(() {
              _loading = false;
              _failed = true;
            });
          },
        ),
      );
      await _web.loadRequest(PawMarketReadView.entry);
    } on Object {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _finished(String raw) async {
    if (!mounted) return;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme != 'https' || uri.host != PawMarketReadView.entry.host) {
      setState(() {
        _loading = false;
        _failed = true;
      });
      return;
    }
    // The Owner gate is PAW's own login page. It is reported, never bypassed:
    // this view does not carry credentials, cookies of its own or a retry that
    // skips the gate.
    if (uri.path == '/v2/agent-ui/login') {
      setState(() {
        _loading = false;
        _failed = false;
        _login = true;
      });
      return;
    }
    setState(() => _loading = false);
    await _discoverProviders();
  }

  Future<void> _discoverProviders() async {
    String result;
    try {
      // iOS answers a JS string as a JSON literal; other engines answer raw.
      result = (await _web.runJavaScriptReturningResult(_discover)).toString().replaceAll('"', '');
    } on Object {
      result = 'PROVIDERS_UNREACHABLE';
    }
    if (!mounted) return;
    setState(() {
      if (result.startsWith('PROVIDERS_OK ')) {
        final parts = result.substring('PROVIDERS_OK '.length).trim().split(' ');
        _providers = int.tryParse(parts.isNotEmpty ? parts.first : '') ?? 0;
        _providerIds = parts.length > 1 ? parts[1] : '';
        _providerError = null;
      } else {
        _providers = -1;
        _providerIds = '';
        _providerError = result.startsWith('PROVIDERS_HTTP_')
            ? 'HTTP ${result.substring('PROVIDERS_HTTP_'.length)}'
            : 'NETWORK';
      }
    });
  }

  void _reload() => unawaited(_web.loadRequest(PawMarketReadView.entry));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = buildDarkTheme(accent: AppAccent.turquoise);
    final discovery = _providerError != null
        ? l10n.pawMarketProvidersUnavailable(_providerError!)
        : _providers >= 0
        ? l10n.pawMarketProvidersFound(_providers, _providerIds.isEmpty ? '—' : _providerIds)
        : l10n.pawMarketProvidersChecking;
    return Theme(
      data: theme,
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              // The same compact header the trading-agent shell uses: one PAW
              // surface family, and no Material AppBar tint of its own.
              _MarketHeader(onClose: widget.onClose, onRecheckRole: widget.onRecheckRole),
              // The reason is stated in the native chrome, not inside the page:
              // the phone must explain why trade and order entry are missing
              // before the Web document is read.
              _ReadOnlyReason(discovery: discovery),
              Expanded(
                child: Stack(
                  children: [
                    if (!_failed && !_login) WebViewWidget(controller: _web),
                    if (_failed)
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 24),
                              child: Text(l10n.pawLoadFailed, textAlign: TextAlign.center),
                            ),
                            const SizedBox(height: 12),
                            FilledButton(onPressed: _reload, child: Text(l10n.commonRetry)),
                          ],
                        ),
                      ),
                    if (_login)
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 24),
                              child: Text(l10n.pawMarketLoginRequired, textAlign: TextAlign.center),
                            ),
                            const SizedBox(height: 12),
                            FilledButton(onPressed: _reload, child: Text(l10n.commonRetry)),
                          ],
                        ),
                      ),
                    if (_loading)
                      const Align(alignment: Alignment.topCenter, child: LinearProgressIndicator(minHeight: 2)),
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

class _MarketHeader extends StatelessWidget {
  const _MarketHeader({required this.onClose, required this.onRecheckRole});

  final VoidCallback onClose;
  final VoidCallback onRecheckRole;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('paw-market-close'),
            tooltip: l10n.commonClose,
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded, size: 22),
          ),
          Expanded(
            child: Text(
              l10n.pawMarketReadOnly,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            key: const ValueKey('paw-market-recheck-role'),
            tooltip: l10n.pawMarketRecheckRole,
            onPressed: onRecheckRole,
            icon: const Icon(Icons.manage_accounts_outlined, size: 22),
          ),
        ],
      ),
    );
  }
}

class _ReadOnlyReason extends StatelessWidget {
  const _ReadOnlyReason({required this.discovery});

  final String discovery;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: const Color(0xff10252e),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.pawMarketReadOnlyHint,
              key: const ValueKey('paw-market-read-only-reason'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            Text(
              discovery,
              key: const ValueKey('paw-market-provider-discovery'),
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant.withValues(alpha: .82)),
            ),
          ],
        ),
      ),
    );
  }
}
