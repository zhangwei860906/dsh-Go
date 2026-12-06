import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../speech/read_aloud.dart';
import '../../state/paw_agent_intent.dart';
import 'paw_dsh_agent_page.dart';

/// G1-03：单例 Sheet 宿主。
///
/// 半屏（约 60% 屏高）与全屏在**同一 State 内**切换，不 push 新路由；
/// 宿主不重建智能体、不重新加载交易页。收起后卸载页面本身，但会话指针
/// （`pawAgentSelectionProvider`）与草稿（DraftStore）都在 provider 中，
/// 再次打开原样恢复 —— 见 G1-06 / G1-09。
///
/// G1-05：已打开时再次触发 = 聚焦（幂等），不叠窗口、不建重复会话。
/// G1-12：灵动岛/浮球两入口重复触发不产生孤儿窗口。
enum PawAgentSheetPhase { hidden, half, full }

class PawAgentSheetHost extends ConsumerStatefulWidget {
  const PawAgentSheetHost({super.key, this.newChatRequested, this.onOpenOnlineAgent});

  final VoidCallback? onOpenOnlineAgent;

  /// G1-02：灵动岛「新建对话」（`?new=1`）显式携带；页面仅在该标记为真时
  /// 走新建路径，普通打开恢复既有 `pawAgentSelectionProvider` 会话。
  final ValueNotifier<bool>? newChatRequested;

  /// 半屏高度占屏高比例（用户方案口径：六成）。
  static const double halfFraction = 0.6;

  /// 是否有 Sheet 处于可见（半屏/全屏）状态。系统返回分流用：交易页在
  /// Sheet 可见时不得消费返回（G1-09）。
  static bool get isVisible {
    final state = _PawAgentSheetHostState.active;
    return state != null && state.phase != PawAgentSheetPhase.hidden;
  }

  /// 唤起宿主：已打开则幂等聚焦（G1-05）；隐藏则展开到半屏（G1-03）。
  static bool open() {
    final state = _PawAgentSheetHostState.active;
    if (state == null) return false;
    state.open();
    return true;
  }

  /// 收起（半屏/全屏 → 隐藏），保留会话与草稿（G1-06）。
  static bool dismiss() {
    final state = _PawAgentSheetHostState.active;
    if (state == null) return false;
    state.dismiss();
    return true;
  }

  /// 浮球 `open-agent` 意图 → 唤起宿主（G1-03 / G1-05）。
  /// S1 仅透传 G2 信封占位；S2 冻结 schema 后消费。
  static bool deliverIntent(PawAgentOpenIntent intent) {
    final state = _PawAgentSheetHostState.active;
    if (state == null) return false;
    state.acceptIntent(intent);
    return true;
  }

  /// G2 占位：最近一次 orb 意图信封。S1 只保存不透传进消息；
  /// S2 冻结 `TradingContextEnvelope v1` 后由发送链路消费。
  static PawAgentOpenIntent? get lastIntent => _PawAgentSheetHostState.active?._lastIntent;

  @override
  ConsumerState<PawAgentSheetHost> createState() => _PawAgentSheetHostState();
}

class _PawAgentSheetHostState extends ConsumerState<PawAgentSheetHost> {
  /// 单例注册表：WorldPortal 挂载一个宿主，浮球/灵动岛/页面代码都经它聚焦。
  static _PawAgentSheetHostState? active;

  PawAgentSheetPhase phase = PawAgentSheetPhase.hidden;

  /// G2 占位：最近一次 orb 意图信封；S1 不消费，S2 冻结 schema 后使用。
  PawAgentOpenIntent? _lastIntent;

  @override
  void initState() {
    super.initState();
    active = this;
  }

  @override
  void dispose() {
    if (identical(active, this)) active = null;
    super.dispose();
  }

  /// G1-05：幂等。已打开时不做任何窗口动作（单例覆盖层本就在最前）。
  void open() {
    if (!mounted || phase != PawAgentSheetPhase.hidden) return;
    setState(() => phase = PawAgentSheetPhase.half);
  }

  /// G1-03 / G1-04：半屏 ↔ 全屏在同一 State 内切换，页面子树不重建。
  void toggle() {
    if (!mounted || phase == PawAgentSheetPhase.hidden) return;
    setState(() {
      phase = phase == PawAgentSheetPhase.full
          ? PawAgentSheetPhase.half
          : PawAgentSheetPhase.full;
    });
  }

  /// G1-06 / G1-09：收起。会话与草稿保留在 provider，不销毁会话。
  void dismiss() {
    if (!mounted || phase == PawAgentSheetPhase.hidden) return;
    ref.read(readAloudProvider.notifier).stop();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => phase = PawAgentSheetPhase.hidden);
  }

  void acceptIntent(PawAgentOpenIntent intent) {
    _lastIntent = intent;
    open();
  }

  /// G1-09：系统返回/边缘手势 —— 全屏态先回半屏，再返回才收起；
  /// 半屏态直接收起；不退出宿主所在页面、不销毁会话。
  void handleBack() {
    switch (phase) {
      case PawAgentSheetPhase.full:
        setState(() => phase = PawAgentSheetPhase.half);
      case PawAgentSheetPhase.half:
        dismiss();
      case PawAgentSheetPhase.hidden:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (phase == PawAgentSheetPhase.hidden) {
      // 隐藏时只保留一个不拦截返回的占位（G1-09：收起后返回归交易页/门户）。
      return PopScope<void>(canPop: true, child: const SizedBox.shrink());
    }
    final full = phase == PawAgentSheetPhase.full;
    final fraction = full ? 1.0 : PawAgentSheetHost.halfFraction;
    // G1-08：键盘弹起时输入区贴键盘 —— ChatScreen 自带 Scaffold
    // （resizeToAvoidBottomInset）按 MediaQuery.viewInsets 抬升输入区，
    // Sheet 高度以屏幕为基准，不与键盘叠加冲突。
    final screenHeight = MediaQuery.sizeOf(context).height;
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // G1-09: every PopScope on this route receives the same blocked pop in
        // one synchronous loop. Defer the phase change so the trading page's
        // handler still sees the sheet as visible and yields (PawAppPage._back
        // checks PawAgentSheetHost.isVisible); collapse happens after the frame.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) handleBack();
        });
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 半透明遮罩：点击 = 收起（保留会话与草稿）。
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('paw-agent-sheet-scrim'),
              behavior: HitTestBehavior.opaque,
              onTap: dismiss,
              child: const ColoredBox(color: Color(0x8A000000)),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: AnimatedContainer(
              key: const ValueKey('paw-agent-sheet'),
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              width: double.infinity,
              height: screenHeight * fraction,
              decoration: const BoxDecoration(
                color: Color(0xff081820),
                borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  _PawAgentSheetHandle(
                    full: full,
                    onOpenOnlineAgent: widget.onOpenOnlineAgent,
                    onToggle: toggle,
                    onDragDirection: (up) {
                      // G1-03：拖拽把手也可在半屏/全屏间切换（同一 State）。
                      if (up && !full) {
                        setState(() => phase = PawAgentSheetPhase.full);
                      } else if (!up && full) {
                        setState(() => phase = PawAgentSheetPhase.half);
                      }
                    },
                  ),
                  Expanded(
                    // 同一 PawDshAgentPage / 同一 ChatSessionScope（G1-01）。
                    child: PawDshAgentPage(
                      newChatRequested: widget.newChatRequested,
                      onCloseRequested: dismiss,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 把手行：拖动方向 + 半屏/全屏切换按钮（G1-03）。
class _PawAgentSheetHandle extends StatelessWidget {
  const _PawAgentSheetHandle({
    required this.full,
    required this.onToggle,
    this.onOpenOnlineAgent,
    required this.onDragDirection,
  });

  final bool full;
  final VoidCallback? onOpenOnlineAgent;
  final VoidCallback onToggle;
  final ValueChanged<bool> onDragDirection;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: onOpenOnlineAgent == null ? 30 : 48,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: (details) {
          final velocity = details.primaryVelocity ?? 0;
          if (velocity.abs() < 160) return;
          onDragDirection(velocity < 0);
        },
        child: Row(
          children: [
            const SizedBox(width: 12),
            if (onOpenOnlineAgent != null)
              TextButton(
                key: const ValueKey('paw-online-agent-entry'),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                onPressed: onOpenOnlineAgent,
                child: Text(context.l10n.pawOnlineAgent),
              ),
            Expanded(
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('paw-agent-sheet-toggle'),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 30, height: 30),
              tooltip: full ? '半屏' : '全屏',
              onPressed: onToggle,
              icon: Icon(
                full ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                size: 17,
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 10),
          ],
        ),
      ),
    );
  }
}
