// G3 B1/B2 — 期权四态与“不得冒充实盘”。
//
// 四态：① 可读（合约发现工具可用才显示真实合约字段）；② 预览
// （protection_preview 成功回执才显示预览结论）；③ 缺条件（显式列出
// 缺失字段并拒绝分析）；④ 模拟（一切 PAPER 结果必须标 PAPER_SIM，
// 历史成交标“历史 PAPER 证据”）。四态是 sealed 类型，互相不可转换、
// 不可冒充（B1）；任何状态都不得表述为实盘（B2）。

import 'package:flutter/material.dart';

import 'paw_card_reason_codes.dart';

/// 期权四态的基类型；sealed 保证只有这四种，杜绝互转冒充（G3 B1）。
sealed class PawOptionState {
  const PawOptionState();

  /// 展示态名称（用于卡片标题）。
  String get label;

  /// 是否允许渲染任何估价/结论。
  bool get mayRenderConclusion => false;
}

/// ① 可读：合约发现工具可用，才显示真实合约字段（G3 B1-①）。
class PawOptionReadable extends PawOptionState {
  const PawOptionReadable({
    required this.instrumentId,
    required this.expiryAt,
    required this.contracts,
    required this.contractUnitCoin,
    required this.contractSpecRef,
  });

  /// 真实合约字段，全部来自合约发现回执。
  final String instrumentId;
  final DateTime expiryAt;
  final String contracts;
  final String contractUnitCoin;
  final String contractSpecRef;

  @override
  String get label => '可读';
}

/// ② 预览：只有 protection_preview 成功回执才显示预览结论（G3 B1-②）。
///
/// 预览结论本身也只能是 PAPER 口径；本类不携带任何“生效保护”含义。
class PawOptionPreview extends PawOptionState {
  const PawOptionPreview({required this.previewReceipt, required this.conclusion});

  /// protection_preview 成功回执的 JSON 投影（只读）。
  final Map<String, Object?> previewReceipt;

  /// 预览结论文本（必须为模拟口径措辞）。
  final String conclusion;

  @override
  String get label => '预览';

  @override
  bool get mayRenderConclusion => true;
}

/// ③ 缺条件：显式列出缺失字段并拒绝分析，绝不显示为已生效保护
/// （G3 B1-③、A5）。
class PawOptionMissingConditions extends PawOptionState {
  const PawOptionMissingConditions({required this.missingFields});

  /// 具体缺什么：主仓 / 钱包 / 行情依据 / 合约规格（A5 字段级）。
  final List<String> missingFields;

  @override
  String get label => '缺条件';
}

/// ④ 模拟：一切 PAPER 结果必须标 PAPER_SIM；历史成交标
/// “历史 PAPER 证据”（G3 B1-④、A6、R12）。
class PawOptionSimulated extends PawOptionState {
  const PawOptionSimulated({
    required this.paperSim,
    required this.hasHistoricalFill,
    this.summary,
  });

  /// 是否为 PAPER 模拟口径（必须为 true 才允许构造本状态）。
  final bool paperSim;

  /// 是否包含历史 PAPER 成交证据（必须加“历史 PAPER 证据”标签）。
  final bool hasHistoricalFill;

  /// 模拟摘要（可选）。
  final String? summary;

  @override
  String get label => '模拟';

  @override
  bool get mayRenderConclusion => false;
}

/// 期权四态展示组件：四态互斥渲染，模拟必带标识，缺条件必列明细，
/// 任何一态都不出现“实盘/已生效保护”措辞（G3 B1/B2）。
class PawOptionStateView extends StatelessWidget {
  const PawOptionStateView({super.key, required this.state});

  final PawOptionState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return switch (state) {
      PawOptionReadable(
        :final instrumentId,
        :final expiryAt,
        :final contracts,
        :final contractUnitCoin,
        :final contractSpecRef,
      ) => _frame(
        context,
        badge: _Badge('可读', theme.colorScheme.primary),
        children: [
          Text('instrument_id：$instrumentId', style: theme.textTheme.bodySmall),
          Text('expiry_at：${expiryAt.toIso8601String()}', style: theme.textTheme.bodySmall),
          Text('contracts：$contracts', style: theme.textTheme.bodySmall),
          Text('contract_unit_coin：$contractUnitCoin', style: theme.textTheme.bodySmall),
          Text('contract_spec_ref：$contractSpecRef', style: theme.textTheme.bodySmall),
        ],
      ),
      PawOptionPreview(:final conclusion) => _frame(
        context,
        // 预览 ≠ 实盘：预览态也强制 PAPER 口径标识。
        badge: _Badge('预览 · PAPER_SIM', theme.colorScheme.tertiary),
        children: [Text(conclusion, style: theme.textTheme.bodyMedium)],
      ),
      PawOptionMissingConditions(:final missingFields) => _frame(
        context,
        badge: _Badge('缺条件 · 拒绝分析', theme.colorScheme.error),
        children: [
          Text('不满足分析条件，不渲染任何估价（G3 B1-③）', style: theme.textTheme.bodyMedium),
          const SizedBox(height: 4),
          Text(
            missingFields.isEmpty
                ? '缺失字段未列明（回执不完整）'
                : '具体缺失：${missingFields.join(' / ')}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
          ),
        ],
      ),
      PawOptionSimulated(:final hasHistoricalFill, :final summary, paperSim: final paperSim) => _frame(
        context,
        badge: _Badge(paperSim ? '模拟 · PAPER_SIM' : '状态不完整', theme.colorScheme.secondary),
        children: [
          if (hasHistoricalFill)
            _Badge('历史 PAPER 证据', theme.colorScheme.secondary),
          if (summary != null) ...[
            const SizedBox(height: 4),
            Text(summary!, style: theme.textTheme.bodyMedium),
          ],
          Text(
            '仅限模拟研究，不代表实盘、不代表已生效保护',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
          ),
        ],
      ),
    };
  }

  Widget _frame(BuildContext context, {required Widget badge, required List<Widget> children}) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('期权${state.label}态 · G3-B1', style: theme.textTheme.titleSmall),
                ),
                badge,
              ],
            ),
            const SizedBox(height: 8),
            ...children,
            // G3 B2：本组件只读，且永不表述实盘。
            Text(
              pawReadFailureSemantics,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text, this.color);

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}
