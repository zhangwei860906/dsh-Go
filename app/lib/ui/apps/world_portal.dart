import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../theme/app_icons.dart';
import 'paw_app_page.dart';
import 'paw_dsh_agent_page.dart';
import 'paw_workbench_world.dart';

enum AppWorld { home, dsh, trading, workbench }

/// One native portal, with the visited worlds kept mounted. Switching never
/// restarts the DSH session or recreates an already opened PAW WebView.
class WorldPortal extends StatefulWidget {
  const WorldPortal({
    super.key,
    required this.dsh,
    this.pawAgentRequested,
    this.pawAgentNewChatRequested,
    this.enableAgentIsland = false,
  });
  final Widget dsh;
  final ValueNotifier<bool>? pawAgentRequested;
  final ValueNotifier<bool>? pawAgentNewChatRequested;
  final bool enableAgentIsland;

  static bool showHome(BuildContext context) {
    final portal = context.findAncestorStateOfType<_WorldPortalState>();
    if (portal == null) return false;
    portal._select(AppWorld.home);
    return true;
  }

  @override
  State<WorldPortal> createState() => _WorldPortalState();
}

class _WorldPortalState extends State<WorldPortal> {
  AppWorld _world = AppWorld.home;
  final Set<AppWorld> _visited = {AppWorld.dsh};
  bool _agentRouteOpen = false;

  @override
  void initState() {
    super.initState();
    widget.pawAgentRequested?.addListener(_openAgent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openAgent();
    });
  }

  @override
  void dispose() {
    widget.pawAgentRequested?.removeListener(_openAgent);
    super.dispose();
  }

  Future<void> _openAgent() async {
    final pending = widget.pawAgentRequested;
    if (!mounted || pending?.value != true) return;
    pending!.value = false;
    if (_agentRouteOpen) return;
    _agentRouteOpen = true;
    try {
      if (widget.enableAgentIsland) {
        const MethodChannel('dsh/notify')
            .invokeMethod<void>('pawIslandTrace', 'portal_selected')
            .catchError((Object _) {});
      }
      // A separate, dismissible native route. Never select or navigate a
      // retained PAW trading world, nor replace its document or trade draft.
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => PawDshAgentPage(newChatRequested: widget.pawAgentNewChatRequested)),
      );
    } finally {
      _agentRouteOpen = false;
    }
  }

  void _select(AppWorld world) {
    if (_world == world) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _world = world;
      _visited.add(world);
    });
  }

  String _title(BuildContext context, AppWorld world) => switch (world) {
    AppWorld.home => context.l10n.worldHome,
    AppWorld.dsh => 'DSH Go',
    AppWorld.trading => context.l10n.pawTrading,
    AppWorld.workbench => context.l10n.worldWorkbench,
  };

  IconData _icon(AppWorld world) => switch (world) {
    AppWorld.home => AppIcons.apps,
    AppWorld.dsh => AppIcons.terminal,
    AppWorld.trading => AppIcons.chart,
    AppWorld.workbench => AppIcons.plugin,
  };

  Widget _landing(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final cards = [
      (AppWorld.dsh, l10n.worldDshDescription),
      (AppWorld.trading, l10n.worldTradingDescription),
      (AppWorld.workbench, l10n.worldWorkbenchDescription),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
      children: [
        Text('DSH Go', style: theme.textTheme.headlineMedium),
        const SizedBox(height: 8),
        Text(l10n.worldChoose, style: theme.textTheme.bodyLarge),
        const SizedBox(height: 24),
        for (final (world, description) in cards)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: ValueKey('world-card-${world.name}'),
                onTap: () => _select(world),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Row(
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Icon(_icon(world), color: theme.colorScheme.onPrimaryContainer, size: 28),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_title(context, world), style: theme.textTheme.titleLarge),
                            const SizedBox(height: 6),
                            Text(description, style: theme.textTheme.bodyMedium),
                          ],
                        ),
                      ),
                      const Icon(AppIcons.disclosure),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _retained(AppWorld world, Widget child) => TickerMode(
    enabled: _world == world,
    child: ExcludeFocus(excluding: _world != world, child: child),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      children: [
        if (_world != AppWorld.home)
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('world-home'),
                  tooltip: l10n.worldHome,
                  onPressed: () => _select(AppWorld.home),
                  icon: const Icon(AppIcons.apps),
                ),
                Expanded(child: Text(_title(context, _world), style: Theme.of(context).textTheme.titleMedium)),
                PopupMenuButton<AppWorld>(
                  key: const ValueKey('world-switch'),
                  tooltip: l10n.worldSwitch,
                  onSelected: _select,
                  itemBuilder: (_) => [
                    for (final world in AppWorld.values)
                      if (world != _world)
                        PopupMenuItem(
                          value: world,
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(_icon(world)),
                            title: Text(_title(context, world)),
                          ),
                        ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [const Icon(AppIcons.swap, size: 18), const SizedBox(width: 6), Text(l10n.worldSwitch)],
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: IndexedStack(
            index: _world.index,
            sizing: StackFit.expand,
            children: [
              _retained(AppWorld.home, _landing(context)),
              _retained(AppWorld.dsh, widget.dsh),
              _retained(
                AppWorld.trading,
                _visited.contains(AppWorld.trading)
                    ? PawAppPage(active: _world == AppWorld.trading, onExit: () => _select(AppWorld.home))
                    : const SizedBox.shrink(),
              ),
              _retained(
                AppWorld.workbench,
                _visited.contains(AppWorld.workbench)
                    ? PawWorkbenchWorld(active: _world == AppWorld.workbench, onExit: () => _select(AppWorld.home))
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
