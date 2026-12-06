import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/composer_insert.dart';
import '../../state/sessions_state.dart';
import '../theme/app_icons.dart';
import 'paw_agent_sheet_host.dart';
import 'paw_app_page.dart';
import 'paw_workbench_world.dart';

enum AppWorld { home, dsh, trading, workbench }

/// One native portal, with the visited worlds kept mounted. Switching never
/// restarts the DSH session or recreates an already opened PAW WebView.
class WorldPortal extends ConsumerStatefulWidget {
  const WorldPortal({
    super.key,
    required this.dsh,
    this.pawAgentRequested,
    this.pawAgentNewChatRequested,
    this.pawWorkbenchRequested,
    this.enableAgentIsland = false,
  });
  final Widget dsh;
  final ValueNotifier<bool>? pawAgentRequested;
  final ValueNotifier<bool>? pawAgentNewChatRequested;

  /// `dshgopaw://paw/workbench?route=#/...`: open the third world (and one
  /// exact page) without exiting the app or rebuilding the page graph.
  final ValueNotifier<String?>? pawWorkbenchRequested;
  final bool enableAgentIsland;

  static bool showHome(BuildContext context) {
    final portal = context.findAncestorStateOfType<_WorldPortalState>();
    if (portal == null) return false;
    portal._select(AppWorld.home);
    return true;
  }

  static bool showWorkbench(BuildContext context) {
    final portal = context.findAncestorStateOfType<_WorldPortalState>();
    if (portal == null) return false;
    portal._select(AppWorld.workbench);
    return true;
  }

  @override
  ConsumerState<WorldPortal> createState() => _WorldPortalState();
}

class _WorldPortalState extends ConsumerState<WorldPortal> {
  AppWorld _world = AppWorld.home;
  final Set<AppWorld> _visited = {AppWorld.dsh};
  final ValueNotifier<String?> _workbenchRoute = ValueNotifier<String?>(null);

  @override
  void initState() {
    super.initState();
    widget.pawAgentRequested?.addListener(_openAgent);
    widget.pawWorkbenchRequested?.addListener(_openWorkbench);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _openAgent();
        _openWorkbench();
      }
    });
  }

  @override
  void dispose() {
    widget.pawAgentRequested?.removeListener(_openAgent);
    widget.pawWorkbenchRequested?.removeListener(_openWorkbench);
    _workbenchRoute.dispose();
    super.dispose();
  }

  Future<void> _openAgent() async {
    final pending = widget.pawAgentRequested;
    if (!mounted || pending?.value != true) return;
    pending!.value = false;
    if (widget.enableAgentIsland) {
      const MethodChannel('dsh/notify')
          .invokeMethod<void>('pawIslandTrace', 'portal_selected')
          .catchError((Object _) {});
    }
    // G1-01/G1-05: both entry points (island, orb) raise the ONE singleton
    // sheet host inside this route. Never push a new route, never rebuild the
    // agent, never reload the retained trading page; a repeat trigger while
    // open is an idempotent focus, so no window stacks.
    // G1-02: `?new=1` arrives as `pawAgentNewChatRequested` and is forwarded
    // verbatim to the page; a plain open restores the existing
    // `pawAgentSelectionProvider` session (no new conversation).
    PawAgentSheetHost.open();
  }

  void _openWorkbench() {
    final pending = widget.pawWorkbenchRequested;
    if (!mounted || pending == null) return;
    final route = pending.value;
    if (route == null) return;
    pending.value = null;
    _workbenchRoute.value = route;
    _select(AppWorld.workbench);
  }

  void _select(AppWorld world) {
    if (_world == world) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _world = world;
      _visited.add(world);
    });
  }

  /// Composer hand-off: use the CURRENT DSH session (or the new-chat composer
  /// when none is selected), keep the existing draft and let the person send.
  Future<void> _discussObject(String text, String? pin) async {
    final prompt = _handoffPrompt(text, pin);
    if (!mounted) return;
    final sessionId = ref.read(currentSessionProvider);
    ref.read(composerInsertProvider.notifier).request(
      ComposerInsert(token: prompt, sessionId: sessionId),
    );
    _select(AppWorld.dsh);
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已把 PAW 对象放进当前 DSH 会话的输入框；确认后发送。'),
          action: SnackBarAction(label: '返回工作台', onPressed: () => _select(AppWorld.workbench)),
        ),
      );
  }

  String _handoffPrompt(String text, String? pin) {
    final buffer = StringBuffer()
      ..writeln('【PAW 工作台对象】')
      ..writeln('请使用名称以 mcp__paw_workbench__ 开头的只读工具，按下列原编号回读后回答。')
      ..writeln('若当前主机缺少这些工具，请说明无法回读。以只读工具返回的业务回执为准。')
      ..writeln();
    if (pin != null && pin.isNotEmpty) {
      try {
        final value = jsonDecode(pin);
        if (value is Map) {
          final known = <String>[
            if (value['kind'] != null) 'kind=${value['kind']}',
            if (value['conversation_id'] != null) 'project=${value['conversation_id']}',
            if (value['project_id'] is String) 'project_id=${value['project_id']}',
            if (value['revision'] is int) 'revision=${value['revision']}',
            if (value['task_id'] != null) 'task=${value['task_id']}',
            if (value['candidate_ref'] != null) 'candidate=${value['candidate_ref']}',
            if (value['candidate_digest'] != null) 'candidate_digest=${value['candidate_digest']}',
            if (value['logical_id'] != null) 'logical_id=${value['logical_id']}',
            if (value['version_id'] != null) 'version_id=${value['version_id']}',
            if (value['digest'] != null) 'digest=${value['digest']}',
            if (value['run_id'] != null) 'run_id=${value['run_id']}',
            if (value['panel'] != null) 'panel=${value['panel']}',
          ];
          buffer.writeln(known.isEmpty ? jsonEncode(value) : known.join(' · '));
        }
      } catch (_) {
        // Keep the original text below; a malformed pin is never invented.
      }
    }
    buffer.writeln(text.length > 2400 ? text.substring(0, 2400) : text);
    final prompt = buffer.toString();
    return prompt.length > 3500 ? prompt.substring(0, 3500) : prompt;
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
    // G1-03: the singleton sheet host is an overlay layer of THIS route —
    // no Navigator.push, and it outlives world switches so repeat triggers
    // focus the existing sheet (G1-05).
    return Stack(
      fit: StackFit.expand,
      children: [
        Column(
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
                        ? PawWorkbenchWorld(
                            active: _world == AppWorld.workbench,
                            onExit: () => _select(AppWorld.home),
                            onDiscuss: _discussObject,
                            routeRequested: _workbenchRoute,
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ],
        ),
        // G1-03: singleton sheet host overlay (same route, no push).
        PawAgentSheetHost(
          newChatRequested: widget.pawAgentNewChatRequested,
          onOpenOnlineAgent: () => Navigator.of(context).push<void>(
            MaterialPageRoute<void>(builder: (_) => const PawAppPage.onlineAgent()),
          ),
        ),
      ],
    );
  }
}
