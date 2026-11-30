import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../chat/chat_header.dart';
import '../chat/chat_screen.dart';
import '../common/status_dot.dart';
import '../theme/theme.dart';

/// Native presentation only. A caller MUST supply the verified trading-role
/// session inventory and selection; this shell never looks up or switches the
/// global DSH conversation, never creates an engine and never executes trades.
/// Keep the old PawAppPage and the installed island route outside this widget.
class PawAgentMobileShell extends StatefulWidget {
  const PawAgentMobileShell({
    super.key,
    required this.history,
    required this.selectedId,
    required this.onSelect,
    required this.onNew,
    required this.onClose,
    required this.chatBuilder,
    this.clock = DateTime.now,
  });

  final List<SessionSummary> history;
  final String? selectedId;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;
  final VoidCallback onClose;
  final Widget Function(ChatHeaderBuilder headerBuilder) chatBuilder;
  final DateTime Function() clock;

  @override
  State<PawAgentMobileShell> createState() => _PawAgentMobileShellState();
}

class _PawAgentMobileShellState extends State<PawAgentMobileShell> {
  bool _history = false;
  final _query = TextEditingController();
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _history) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _toggle() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _history = !_history);
  }

  void _select(String id, bool wide) {
    widget.onSelect(id);
    if (!wide) setState(() => _history = false);
  }

  @override
  Widget build(BuildContext context) {
    // Reuse DSH's tested type scale, glass, composer, bubbles and semantic
    // colors; the special theme is local to the assistant route only.
    final base = buildDarkTheme(accent: AppAccent.turquoise);
    final theme = base.copyWith(
      scaffoldBackgroundColor: const Color(0xff081820),
      colorScheme: base.colorScheme.copyWith(
        surface: const Color(0xff10252e),
        surfaceContainer: const Color(0xff122c34),
        surfaceContainerLow: const Color(0xff10232b),
        surfaceContainerHighest: const Color(0xff1c3740),
        outlineVariant: const Color(0xff284b54),
      ),
    );
    return Theme(
      data: theme,
      child: Material(
        color: const Color(0xff081820),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final wide = bounds.maxWidth >= 720;
            final width = math.min(240.0, bounds.maxWidth * (wide ? .28 : .58));
            final chatWidth = bounds.maxWidth - (wide && _history ? width : 0);
            final l10n = context.l10n;
            final chat = DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xff0e2b35), Color(0xff081820), Color(0xff0c2029)],
                  stops: [0, .52, 1],
                ),
              ),
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(size: Size(chatWidth, bounds.maxHeight)),
                child: widget.chatBuilder((context, original) {
                  return _AgentHeader(
                    original: original,
                    onClose: widget.onClose,
                    onHistory: _toggle,
                    historyOpen: _history,
                  );
                }),
              ),
            );
            Widget history() => SizedBox(
              width: width,
              child: _AgentHistory(
                history: widget.history,
                selectedId: widget.selectedId,
                query: _query,
                now: widget.clock(),
                onClose: _toggle,
                onSelect: (id) => _select(id, wide),
                onNew: () {
                  widget.onNew();
                  if (!wide) setState(() => _history = false);
                },
              ),
            );
            if (wide) {
              return Row(
                children: [
                  if (_history) history(),
                  Expanded(child: chat),
                ],
              );
            }
            return Stack(
              children: [
                Positioned.fill(child: chat),
                if (_history) ...[
                  Positioned.fill(
                    left: width,
                    child: Semantics(
                      button: true,
                      label: l10n.commonClose,
                      child: GestureDetector(
                        onTap: _toggle,
                        child: const ColoredBox(color: Color(0x88030c10)),
                      ),
                    ),
                  ),
                  Positioned(top: 0, bottom: 0, left: 0, child: history()),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _AgentHeader extends StatelessWidget {
  const _AgentHeader({
    required this.original,
    required this.onClose,
    required this.onHistory,
    required this.historyOpen,
  });

  final ChatHeader original;
  final VoidCallback onClose;
  final VoidCallback onHistory;
  final bool historyOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final top = MediaQuery.paddingOf(context).top;
    final barHeight = ChatHeader.barHeightOf(context);
    // The native header owns a page-coloured fade that appears once content
    // scrolls under it. Replacing the header here must keep it, or the title
    // and status draw straight over the conversation.
    final scrolledUnder = original.scrolledUnder;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (scrolledUnder != null)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: ValueListenableBuilder<double>(
              valueListenable: scrolledUnder,
              builder: (context, t, child) => Opacity(opacity: t, child: child),
              child: TopFade(height: top + barHeight + 12),
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(6, top, 8, 0),
          child: SizedBox(
            height: barHeight,
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('paw-agent-close'),
                  tooltip: l10n.pawAgentClose,
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded, size: 24),
                ),
                IconButton(
                  key: const ValueKey('paw-agent-history'),
                  tooltip: l10n.pawAgentHistory,
                  onPressed: onHistory,
                  icon: Icon(historyOpen ? Icons.view_sidebar : Icons.menu_open_rounded, size: 22),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        l10n.pawAgentTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          StatusDot(tone: original.status.tone, size: 6),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              'DSH · ${original.status.label}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (original.onCall != null && MediaQuery.sizeOf(context).width >= 360)
                  IconButton(
                    key: const ValueKey('paw-agent-voice-call'),
                    tooltip: l10n.pawAgentCall,
                    onPressed: original.onCall,
                    constraints: const BoxConstraints.tightFor(width: 36, height: 44),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.graphic_eq_rounded, size: 20),
                  ),
                if (original.trailing != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width < 360 ? 110 : 142),
                    child: original.trailing!,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Updated-at from the host; no locally invented conversation times.
/// Relative time is based on elapsed time, not the calendar day boundary.
String pawAgentHistoryTime(BuildContext context, DateTime updatedAt, DateTime now) {
  final l10n = context.l10n;
  final local = updatedAt.toLocal();
  final here = now.toLocal();
  final age = here.difference(local);
  if (age.isNegative) return MaterialLocalizations.of(context).formatCompactDate(local);
  if (age.inMinutes < 1) return l10n.pawAgentNow;
  if (age.inHours < 1) return l10n.pawAgentMinutesAgo(age.inMinutes);
  if (age.inHours < 24) return l10n.pawAgentHoursAgo(age.inHours);
  final time = MaterialLocalizations.of(context)
      .formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: true);
  final yesterday = DateTime(here.year, here.month, here.day - 1);
  if (local.year == yesterday.year && local.month == yesterday.month && local.day == yesterday.day) {
    return l10n.pawAgentYesterday(time);
  }
  return '${MaterialLocalizations.of(context).formatCompactDate(local)} $time';
}

class _AgentHistory extends StatelessWidget {
  const _AgentHistory({
    required this.history,
    required this.selectedId,
    required this.query,
    required this.now,
    required this.onClose,
    required this.onSelect,
    required this.onNew,
  });
  final List<SessionSummary> history;
  final String? selectedId;
  final TextEditingController query;
  final DateTime now;
  final VoidCallback onClose;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: const Color(0xff10252e),
      child: SafeArea(
        right: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 9, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.pawAgentHistory,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  IconButton(onPressed: onClose, tooltip: l10n.commonClose, icon: const Icon(Icons.chevron_left)),
                ],
              ),
              OutlinedButton.icon(
                onPressed: onNew,
                icon: const Icon(Icons.add, size: 19),
                label: Text(
                  l10n.pawAgentNewChat,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('paw-agent-history-search'),
                controller: query,
                style: const TextStyle(fontSize: 12),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: l10n.pawAgentHistorySearch,
                  prefixIcon: const Icon(Icons.search, size: 17),
                  prefixIconConstraints: const BoxConstraints(minWidth: 30),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: query,
                  builder: (context, value, _) {
                    final needle = value.text.trim().toLowerCase();
                    final rows =
                        history
                            .where(
                              (s) =>
                                  !s.isSubagent &&
                                  (needle.isEmpty || (s.title ?? l10n.pawAgentNewChat).toLowerCase().contains(needle)),
                            )
                            .toList()
                          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
                    if (rows.isEmpty) {
                      return Center(
                        child: Text(
                          l10n.pawAgentNoHistory,
                          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
                        ),
                      );
                    }
                    return ListView.separated(
                      itemCount: rows.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 4),
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        final selected = row.sessionId == selectedId;
                        return Material(
                          color: selected ? const Color(0xff17443f) : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            key: ValueKey('paw-agent-session-${row.sessionId}'),
                            onTap: () => onSelect(row.sessionId),
                            borderRadius: BorderRadius.circular(10),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 9),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.chat_bubble_outline,
                                    size: 15,
                                    color: selected ? colors.primary : colors.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          row.title ?? l10n.pawAgentNewChat,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          pawAgentHistoryTime(context, row.updatedAt, now),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (row.running) Icon(Icons.circle, size: 7, color: colors.primary),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
