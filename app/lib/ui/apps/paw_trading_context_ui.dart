// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
//
// governance(mobile-s2): G2 上下文连续性的 UI 确认接口与文案组件。
// - G2-06 恢复旧对话与当前页面不一致横幅；
// - G2-04/G2-05 账户/环境切换强制重确认对话框（理由文案 + 确认回调）；
// - G2-13 删除双语义选择与确认（本地缓存 vs 主机正式历史）；
// - G2-08/G2-09 “仅本地缓存”搜索范围角标。

import 'package:flutter/material.dart';

import '../../state/paw_agent_sessions.dart';
import '../../state/paw_trading_context.dart';

/// G2-06：恢复旧对话与当前页面不一致 → 明确横幅
/// “此对话讨论 X，当前页面为 Y”。
class PawContextMismatchBanner extends StatelessWidget {
  const PawContextMismatchBanner({
    super.key,
    required this.conversationSymbol,
    required this.currentSymbol,
    this.onDismiss,
  });

  final String conversationSymbol;
  final String? currentSymbol;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: const Color(0xff4a3520),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.swap_horiz_rounded, size: 16, color: colors.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                pawContextMismatchText(conversationSymbol, currentSymbol ?? '未知'),
                key: const ValueKey('paw-context-mismatch-banner'),
                style: TextStyle(fontSize: 12, color: colors.onSurface),
              ),
            ),
            if (onDismiss != null)
              IconButton(
                key: const ValueKey('paw-context-mismatch-dismiss'),
                visualDensity: VisualDensity.compact,
                onPressed: onDismiss,
                icon: const Icon(Icons.close_rounded, size: 16),
              ),
          ],
        ),
      ),
    );
  }
}

/// G2-04/G2-05：账户/环境切换强制重确认对话框。
///
/// 返回 true 仅代表用户确认；绑定推进（epoch++）由 [PawTradingBindingController]
/// 在确认回调里完成。false 或异常一律不推进。
Future<bool> showPawBindingReconfirmation(BuildContext context, {required String reason}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('交易资格需重新确认'),
      content: Text(reason, key: const ValueKey('paw-binding-reconfirm-reason')),
      actions: [
        TextButton(
          key: const ValueKey('paw-binding-reconfirm-cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('paw-binding-reconfirm-ok'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('确认'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// G2-13：删除双语义选择。返回 null 表示取消；scope 由调用方执行对应删除。
Future<PawDeleteScope?> showPawHistoryDeleteSheet(BuildContext context) async {
  return showModalBottomSheet<PawDeleteScope>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Text('删除此对话', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          ListTile(
            key: const ValueKey('paw-history-delete-local'),
            leading: const Icon(Icons.phone_android_rounded),
            title: const Text('删除本地缓存'),
            subtitle: const Text(pawDeleteLocalCacheConfirmText),
            onTap: () => Navigator.of(context).pop(PawDeleteScope.localCache),
          ),
          ListTile(
            key: const ValueKey('paw-history-delete-host'),
            leading: const Icon(Icons.dns_rounded),
            title: const Text('删除主机正式历史'),
            subtitle: const Text(pawDeleteHostHistoryConfirmText),
            onTap: () => Navigator.of(context).pop(PawDeleteScope.hostHistory),
          ),
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        ],
      ),
    ),
  );
}

/// G2-08/G2-09：搜索范围角标。localCacheOnly 时必须出现在搜索框下方。
class PawLocalCacheScopeBadge extends StatelessWidget {
  const PawLocalCacheScopeBadge({super.key, required this.visible});

  final bool visible;

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        key: const ValueKey('paw-history-local-scope-badge'),
        children: [
          Icon(Icons.info_outline_rounded, size: 12, color: colors.onSurfaceVariant),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              pawLocalCacheScopeNote,
              style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
