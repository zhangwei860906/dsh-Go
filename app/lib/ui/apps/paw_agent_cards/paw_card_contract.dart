// G3 A 组 — 七类专业卡片的固定四要素契约：
//
//   来源（venue/instrument/接口）+ 时间（数据时点，非渲染时点）
//   + 账户（account_id/environment）+ 缺失项（显式列出，不冒充）。
//
// 每类卡片只能渲染此契约内的字段；失败时渲染 reason_code 直译
// （paw_card_reason_codes.dart），绝不渲染“空列表=无持仓”或“窗口=全量”。
//
// 输入是 GAR/MCP 只读回执的 JSON 投影：本层不联网、不触发任何工具调用，
// 只消费调用方已经拿到的回执投影（G3 能力矩阵 §0 的 LIVE/PARTIAL/BLOCKED
// 状态即由这些投影携带）。

import 'package:flutter/foundation.dart';

import 'paw_card_reason_codes.dart';

/// G3 A 四要素之一：来源（venue/instrument/接口）。
///
/// 任一字段缺失时保留 null，卡片显式显示“缺失”，不得补默认值（G3 A1）。
@immutable
class PawCardSource {
  const PawCardSource({this.venue, this.instrument, this.interface});

  /// 交易场所，如 okx / binance / hyperliquid。
  final String? venue;

  /// 品种，如 BTC-USDT-SWAP。
  final String? instrument;

  /// 回执来源接口名，如 POSITION_INSPECT / protection_preview。
  final String? interface;

  bool get isMissing => venue == null && instrument == null && interface == null;

  List<String> missingFields() => [
    if (venue == null) 'venue',
    if (instrument == null) 'instrument',
    if (interface == null) 'interface',
  ];
}

/// G3 A 四要素之一：时间（数据时点，非渲染时点）。
@immutable
class PawCardTime {
  const PawCardTime({this.dataAt, this.fresh});

  /// 数据时点（回执里的时间戳），不是本卡片的渲染时间。
  final DateTime? dataAt;

  /// 回执声明 FRESH（如 MCP freshness）；null = 回执未声明。
  final bool? fresh;

  bool get isMissing => dataAt == null;
}

/// G3 A 四要素之一：账户（account_id / environment）。
///
/// environment 只允许 PAPER_SIM / LIVE / 未知；模拟账户必须带
/// PAPER_SIM 标识（G3 B1/B2），绝不与实盘混称。
@immutable
class PawCardAccount {
  const PawCardAccount({this.accountId, this.environment});

  final String? accountId;
  final String? environment;

  bool get isPaper => environment == 'PAPER_SIM';
  bool get isMissing => accountId == null || environment == null;

  List<String> missingFields() => [
    if (accountId == null) 'account_id',
    if (environment == null) 'environment',
  ];
}

/// G3 A 四要素之一：缺失项（显式列出，不冒充）。
@immutable
class PawCardMissingItem {
  const PawCardMissingItem(this.field, {this.note});

  /// 缺失字段名（对 A5 期权卡片：instrument_id / expiry_at / contracts /
  /// contract_unit_coin / contract_spec_ref）。
  final String field;

  /// 可选的简短说明；没有说明时只列字段。
  final String? note;
}

/// G3 能力矩阵 §0 的读取状态：卡片只能渲染此矩阵状态（R5）。
enum PawCardStatus {
  /// 读取成功（对应能力矩阵 LIVE / 可展示）。
  live,

  /// 部分读取（对应 PARTIAL：只展示两路差异/缺失，不得合成单一口径）。
  partial,

  /// 读取被阻断（对应 BLOCKED：直译 reason_code，不渲染任何结果）。
  blocked,

  /// 读取失败（reason_code 直译 + “读取失败≠没有风险/没有数据”）。
  failed,
}

/// G3 A 组卡片的标准信封：四要素 + 状态 + reason_code + 缺失项。
///
/// 每类卡片（A1–A7）都从同一个信封渲染，保证四要素在每一类上都有落点。
@immutable
class PawCardEnvelope {
  const PawCardEnvelope({
    required this.kind,
    required this.status,
    this.source = const PawCardSource(),
    this.time = const PawCardTime(),
    this.account = const PawCardAccount(),
    this.reasonCode,
    this.missingItems = const [],
    this.raw,
  });

  /// 卡片类型（行情/持仓/订单成交/风控/期权/主仓保护/历史复盘）。
  final PawCardKind kind;

  final PawCardStatus status;
  final PawCardSource source;
  final PawCardTime time;
  final PawCardAccount account;

  /// 原始 reason_code；未知代码原样回显，已知代码直译。
  final String? reasonCode;

  /// 显式缺失项，渲染为列表；不得被“无数据”一笔带过。
  final List<PawCardMissingItem> missingItems;

  /// 构造此信封的回执投影原文（可选，供调试；不得包含敏感正文）。
  final Object? raw;

  /// 失败/阻断时统一展示的 reason_code 文案（直译或原样）。
  String get reasonText => pawReasonCodeText(reasonCode) ?? reasonCode ?? '';
}

/// 七类卡片（G3 A1–A7）。
enum PawCardKind {
  market('行情', 'G3-A1'),
  position('持仓', 'G3-A2'),
  orderFill('订单成交', 'G3-A3'),
  risk('风控', 'G3-A4'),
  option('期权', 'G3-A5'),
  protection('主仓保护', 'G3-A6'),
  historyReview('历史复盘', 'G3-A7');

  const PawCardKind(this.label, this.gate);

  final String label;
  final String gate;
}

/// GAR/MCP 只读回执的 JSON 投影（抽象接口）。
///
/// 实现方把已经拿到的 GAR / MCP 回执 JSON 原样包进来；本层只做字段
/// 投影，绝不联网、绝不发起新的读取（R5：展示层只渲染能力矩阵状态）。
abstract class PawReceiptProjection {
  /// 回执 JSON（只读视图）。
  Map<String, Object?> get json;

  /// 按路径取值：'data.last' 或 'account_id' 之类的点分路径。
  Object? field(String path) {
    Object? current = json;
    for (final part in path.split('.')) {
      if (current is! Map) return null;
      current = current[part];
    }
    return current;
  }

  /// 原始 reason_code（如 'UPSTREAM_TRANSPORT_ERROR'）。
  String? get reasonCode {
    final value = field('reason_code') ?? field('reasonCode');
    return value is String && value.isNotEmpty ? value : null;
  }

  /// 数据时点：优先 'as_of' / 'data_at' / 'timestamp'（毫秒或 ISO 字符串）。
  DateTime? get dataAt {
    for (final key in const ['as_of', 'data_at', 'timestamp', 'observed_at']) {
      final value = field(key);
      if (value is num) {
        final micros = value.toDouble();
        // 微秒级（>1e15）与毫秒级（>1e11）分开处理。
        final ms = micros > 1e14 ? micros / 1000 : micros;
        return DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true);
      }
      if (value is String) {
        final parsed = DateTime.tryParse(value);
        if (parsed != null) return parsed;
      }
    }
    return null;
  }
}

/// GAR 只读回执投影。
class GarReceiptProjection extends PawReceiptProjection {
  GarReceiptProjection(this._json);

  final Map<String, Object?> _json;

  @override
  Map<String, Object?> get json => Map.unmodifiable(_json);
}

/// MCP 只读回执投影。
class McpReceiptProjection extends PawReceiptProjection {
  McpReceiptProjection(this._json);

  final Map<String, Object?> _json;

  @override
  Map<String, Object?> get json => Map.unmodifiable(_json);
}

/// G3 A7/R12 三标签：历史 / 当前 / 实盘。
///
/// 任何复盘/保护结论必须显式落位到其中一个标签；历史 PAPER 证据不得
/// 冠以“当前”或“实盘”标签。
enum PawEvidenceEra {
  history('历史'),
  current('当前'),
  live('实盘');

  const PawEvidenceEra(this.label);

  final String label;
}

/// G3 A7 账户分离常量：独立期权账户与保护账户不得张冠李戴。
abstract final class PawAuditAccounts {
  /// 独立期权模拟账户（历史 PAPER 证据）。
  static const String optionIndependent = 'paw-option-paper-independent-20261122';

  /// 主仓保护模拟账户。
  static const String protection = 'paw-option-paper-protection-20261125';

  /// A7 校验：两个账户的回执必须分别展示，返回 false 表示发生了混用。
  static bool areSeparate(String? a, String? b) => a != null && b != null && a != b;
}
