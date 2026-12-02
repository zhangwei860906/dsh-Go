// G3 A1–A7 — 七类专业卡片骨架。
//
// 每张卡片由 PawCardFrame 统一渲染四要素（来源/时间/账户/缺失项），
// 内容区只放各自契约允许的字段；失败/阻断时渲染 reason_code 直译与
// “读取失败≠没有风险/没有数据”语义。骨架只做渲染，不联网、不触发读取
// （R5：展示层只渲染能力矩阵状态）。

import 'package:flutter/material.dart';

import 'paw_card_contract.dart';
import 'paw_card_reason_codes.dart';

/// 统一卡片框架：标题（卡片类型 + G3 编号）、四要素头、内容、缺失项、
/// 失败语义脚注。A1–A7 全部经由它渲染，保证四要素在每类卡片上都有落点。
class PawCardFrame extends StatelessWidget {
  const PawCardFrame({
    super.key,
    required this.envelope,
    required this.children,
    this.statusBadge,
  });

  final PawCardEnvelope envelope;

  /// 内容区（每类卡片的专属字段）。
  final List<Widget> children;

  /// 可选状态徽标（如 PAPER_SIM），显示在标题右侧。
  final Widget? statusBadge;

  String _formatTime(DateTime t) {
    final u = t.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${u.year}-${two(u.month)}-${two(u.day)} ${two(u.hour)}:${two(u.minute)} UTC';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = envelope.source;
    final time = envelope.time;
    final account = envelope.account;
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
                  child: Text(
                    '${envelope.kind.label}卡片 · ${envelope.kind.gate}',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (statusBadge != null) statusBadge!,
              ],
            ),
            const SizedBox(height: 8),
            // G3 A：四要素固定展示，缺一不可。
            _Pair('来源',
              source.isMissing
                  ? pawMissingValueText
                  : [
                    if (source.venue != null) source.venue!,
                    if (source.instrument != null) source.instrument!,
                    if (source.interface != null) source.interface!,
                  ].join(' · '),
            ),
            _Pair(
              '时间',
              time.isMissing
                  ? pawMissingValueText
                  : '${_formatTime(time.dataAt!)}${time.fresh == true ? ' · FRESH' : ''}',
            ),
            _Pair(
              '账户',
              account.isMissing
                  ? pawMissingValueText
                  : '${account.accountId} · ${account.environment ?? pawMissingValueText}',
            ),
            const Divider(height: 16),
            ...children,
            if (envelope.missingItems.isNotEmpty) ...[
              const SizedBox(height: 8),
              _MissingItems(items: envelope.missingItems),
            ],
            if (envelope.status == PawCardStatus.failed ||
                envelope.status == PawCardStatus.blocked ||
                envelope.reasonCode != null) ...[
              const SizedBox(height: 8),
              _ReasonLine(envelope: envelope),
            ],
          ],
        ),
      ),
    );
  }
}

class _Pair extends StatelessWidget {
  const _Pair(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            child: Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor)),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}

/// G3 A4/A5：缺失项显式列出，绝不冒充有值。
class _MissingItems extends StatelessWidget {
  const _MissingItems({required this.items});

  final List<PawCardMissingItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('缺失项', style: theme.textTheme.labelSmall?.copyWith(color: theme.hintColor)),
          const SizedBox(height: 2),
          for (final item in items)
            Text(
              item.note == null ? '· ${item.field}' : '· ${item.field}（${item.note}）',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

/// G3 §0：reason_code 直译（已登记）或原样回显（未登记），
/// 并固定附加“读取失败≠没有风险/没有数据”语义。
class _ReasonLine extends StatelessWidget {
  const _ReasonLine({required this.envelope});

  final PawCardEnvelope envelope;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final translated = pawReasonCodeText(envelope.reasonCode);
    final line = translated ?? envelope.reasonCode ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          translated != null ? '读取失败：$line' : '读取失败（未登记代码，原样回显）：$line',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
        ),
        Text(
          pawReadFailureSemantics,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
        ),
      ],
    );
  }
}

/// G3 A1 — 行情卡片。
///
/// 契约：venue+instrument、FRESH 时间戳、last 价；任一字段缺失显式 null，
/// 不得补默认值。能力矩阵行情读取=LIVE（BTC 59438 @14:17:22Z FRESH）。
class PawMarketCard extends StatelessWidget {
  const PawMarketCard({super.key, required this.envelope, this.lastPrice})
    : assert(envelope.kind == PawCardKind.market, '卡片类型与信封不一致');

  final PawCardEnvelope envelope;

  /// 最后成交价；null = 缺失（显式显示，不补默认值）。
  final num? lastPrice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PawCardFrame(
      envelope: envelope,
      children: [
        Text(
          lastPrice == null ? '最新价：$pawMissingValueText' : '最新价：${lastPrice!}',
          style: theme.textTheme.bodyLarge,
        ),
        if (envelope.source.missingFields().isNotEmpty)
          Text(
            '来源字段缺失：${envelope.source.missingFields().join(' / ')}（显式 null，未补默认值）',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
          ),
      ],
    );
  }
}

/// G3 A2 — 持仓卡片。
///
/// 契约：account_id、方向/数量、environment(PAPER_SIM/LIVE)；读取失败显示
/// “持仓未知”而非空列表。
class PawPositionCard extends StatelessWidget {
  const PawPositionCard({super.key, required this.envelope, this.side, this.quantity})
    : assert(envelope.kind == PawCardKind.position, '卡片类型与信封不一致');

  final PawCardEnvelope envelope;

  /// 方向（LONG/SHORT）；null 表示回执缺失。
  final String? side;

  /// 数量；null 表示回执缺失。
  final num? quantity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // G3 A2：读取失败/阻断 = “持仓未知”，绝不渲染成空列表。
    final unknown = envelope.status == PawCardStatus.failed || envelope.status == PawCardStatus.blocked;
    return PawCardFrame(
      envelope: envelope,
      statusBadge: envelope.account.isPaper
          ? _Badge(text: 'PAPER_SIM', color: theme.colorScheme.tertiary)
          : null,
      children: [
        if (unknown)
          Text(pawPositionUnknownText, style: theme.textTheme.bodyLarge)
        else
          Text(
            side == null || quantity == null
                ? '方向/数量：$pawMissingValueText'
                : '${side} · ${quantity}',
            style: theme.textTheme.bodyLarge,
          ),
      ],
    );
  }
}

/// G3 A3 — 订单/成交卡片。
///
/// 契约：显示账户与窗口受限标注（如“仅显示最近 5 条 / 共 191 条”），
/// 不得把窗口当全量。
class PawOrderFillCard extends StatelessWidget {
  const PawOrderFillCard({super.key, required this.envelope, required this.shown, required this.total})
    : assert(envelope.kind == PawCardKind.orderFill, '卡片类型与信封不一致');

  final PawCardEnvelope envelope;

  /// 本次窗口实际返回条数。
  final int shown;

  /// 回执声明的总条数（如 scoped 回执的 191）。
  final int total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PawCardFrame(
      envelope: envelope,
      children: [
        // G3 A3：窗口受限标注必须常驻，窗口永远不等于全量。
        Text(
          '窗口受限：仅显示最近 $shown 条 / 共 $total 条',
          style: theme.textTheme.bodyMedium,
        ),
        Text(
          '窗口非全量，历史订单以原回执分页为准',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
        ),
      ],
    );
  }
}

/// G3 A4 — 风控卡片。
///
/// 契约：区分“已知风险 / 依据 / 缺失数据”三段；equity/margin 缺失时显式
/// 展示“缺失数据”条目；读取失败 ≠ 没有风险。
class PawRiskCard extends StatelessWidget {
  const PawRiskCard({super.key, required this.envelope, this.knownRisks = const [], this.equity, this.margin, this.basis})
    : assert(envelope.kind == PawCardKind.risk, '卡片类型与信封不一致');

  final PawCardEnvelope envelope;

  /// 已知风险条目（可为空列表 = 本次读取未见已知风险）。
  final List<String> knownRisks;

  /// equity；null = 缺失数据。
  final num? equity;

  /// margin；null = 缺失数据。
  final num? margin;

  /// 风险依据说明（接口/回执证据）。
  final String? basis;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final missing = <String>[
      if (equity == null) 'equity',
      if (margin == null) 'margin',
    ];
    return PawCardFrame(
      envelope: envelope,
      children: [
        _SectionTitle('已知风险'),
        if (knownRisks.isEmpty)
          Text('本次读取未见已知风险', style: theme.textTheme.bodyMedium)
        else
          for (final risk in knownRisks) Text('· $risk', style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        _SectionTitle('依据'),
        Text(basis ?? pawMissingValueText, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        // G3 A4：缺失数据单列一段，与“已知风险”绝不混同。
        _SectionTitle('缺失数据'),
        Text(
          missing.isEmpty ? '无' : missing.map((f) => '$f：$pawMissingValueText').join('；'),
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.hintColor),
        ),
      ],
    );
  }
}

/// G3 A5 — 期权卡片。
///
/// 契约：缺条件时显式列出缺失字段 instrument_id / expiry_at / contracts /
/// contract_unit_coin / contract_spec_ref；不渲染任何估价。
class PawOptionCard extends StatelessWidget {
  const PawOptionCard({super.key, required this.envelope})
    : assert(envelope.kind == PawCardKind.option, '卡片类型与信封不一致');

  final PawCardEnvelope envelope;

  /// A5 契约要求的五个字段（缺失项由 envelope.missingItems 携带）。
  static const List<String> requiredFields = [
    'instrument_id',
    'expiry_at',
    'contracts',
    'contract_unit_coin',
    'contract_spec_ref',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final missing = {
      for (final item in envelope.missingItems) item.field,
    };
    final missingRequired = requiredFields.where(missing.contains).toList();
    final blocked = missingRequired.isNotEmpty;
    return PawCardFrame(
      envelope: envelope,
      children: [
        if (blocked) ...[
          // G3 A5/B1：缺条件 = 拒绝分析，绝不渲染任何估价。
          Text('缺条件，拒绝分析（不渲染任何估价）', style: theme.textTheme.bodyMedium),
          Text(
            '缺少：${missingRequired.join(' / ')}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
          ),
        ] else
          Text('合约可读，字段由合约发现回执渲染', style: theme.textTheme.bodyMedium),
      ],
    );
  }
}

/// G3 A6 — 主仓保护卡片。
///
/// 契约：失败直译 PROTECTION_PREVIEW_MAIN_PAPER_UNAVAILABLE /
/// PROTECTION_LIFECYCLE_DB_MISSING；历史 R13/R14 只能标“历史 PAPER 证据”，
/// 不得称“当前保护闭环可用/实盘保护已生效”。
class PawProtectionCard extends StatelessWidget {
  const PawProtectionCard({super.key, required this.envelope, this.evidence})
    : assert(envelope.kind == PawCardKind.protection, '卡片类型与信封不一致');

  final PawCardEnvelope envelope;

  /// 历史保护证据回执；只允许以“历史 PAPER 证据”标签出现。
  final PawCardEnvelope? evidence;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PawCardFrame(
      envelope: envelope,
      children: [
        if (evidence != null) ...[
          // G3 A6/R12：历史证据只带“历史 PAPER 证据”标签，不带现状结论。
          _Badge(text: '历史 PAPER 证据', color: theme.colorScheme.secondary),
          const SizedBox(height: 4),
        ],
        Text(
          envelope.status == PawCardStatus.live || envelope.status == PawCardStatus.partial
              ? '本卡只陈述读取状态，不宣称“当前保护闭环可用”或“实盘保护已生效”'
              : '保护读取未可用（见下方失败直译）',
          style: theme.textTheme.bodyMedium,
        ),
      ],
    );
  }
}

/// G3 A7 — 历史复盘卡片。
///
/// 契约：强制三标签 历史/当前/实盘（R12）；账户分离：独立期权账户
/// `paw-option-paper-independent-20261122` 与保护账户
/// `paw-option-paper-protection-20261125` 不得张冠李戴。
class PawHistoryReviewCard extends StatelessWidget {
  const PawHistoryReviewCard({
    super.key,
    required this.envelope,
    required this.optionAccountId,
    required this.protectionAccountId,
    required this.optionEra,
    required this.protectionEra,
  }) : assert(envelope.kind == PawCardKind.historyReview, '卡片类型与信封不一致');

  final PawCardEnvelope envelope;

  final String? optionAccountId;
  final String? protectionAccountId;

  /// 两份证据各自的三标签落位；调用方必须显式给出。
  final PawEvidenceEra optionEra;
  final PawEvidenceEra protectionEra;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // G3 A7：账户分离校验——混用即显式报错展示，不静默合并。
    final mixed = PawAuditAccounts.areSeparate(optionAccountId, protectionAccountId) == false &&
        optionAccountId != null &&
        protectionAccountId != null;
    return PawCardFrame(
      envelope: envelope,
      children: [
        _EraRow(label: '独立期权账户', accountId: optionAccountId, era: optionEra),
        _EraRow(label: '保护账户', accountId: protectionAccountId, era: protectionEra),
        if (mixed)
          Text(
            '账户分离校验失败：两个账户回执不得合并展示',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
          ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(text, style: theme.textTheme.labelMedium?.copyWith(color: theme.hintColor));
  }
}

class _EraRow extends StatelessWidget {
  const _EraRow({required this.label, required this.accountId, required this.era});

  final String label;
  final String? accountId;
  final PawEvidenceEra era;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '$label：${accountId ?? pawMissingValueText}',
              style: theme.textTheme.bodySmall,
            ),
          ),
          // G3 A7/R12 三标签：历史/当前/实盘，显式落位。
          _Badge(text: era.label, color: theme.colorScheme.primary),
        ],
      ),
    );
  }
}

/// 状态徽标（如 PAPER_SIM / 历史 PAPER 证据 / 三标签）。
class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color});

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
