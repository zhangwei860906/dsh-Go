import 'dart:convert';

/// G1-03 / G1-05：浮球（agent-orb.js）投递的 `open-agent` 原生意图。
///
/// 这是 S1 的信封**占位**。字段与 G2 的 `TradingContextEnvelope v1` E1–E9 对齐；
/// S2 在发送链路冻结 schema 后才消费这些字段，S1 只透传、不猜测、不落盘。
/// 缺项必须显式保持 `null`（G2 规则：不得猜测、不得沿用上一条消息的残留值）。
class PawAgentOpenIntent {
  const PawAgentOpenIntent({
    required this.intent,
    this.dshHost,
    this.sessionId,
    this.market,
    this.exchange,
    this.symbol,
    this.productType,
    this.accountId,
    this.environment,
    this.pageObject,
    this.chartPeriod,
    this.bindingMode,
    this.positionEpoch,
  });

  /// 固定为 `open-agent`；其他值一律丢弃（不是本通道的动作）。
  final String intent;

  // --- G2 信封占位字段（E1–E9，缺失即 null） ---
  final String? dshHost; // E1 承载会话的 DSH 主机
  final String? sessionId; // E2 单例宿主会话 id
  final String? market; // E3 交易页对象
  final String? exchange;
  final String? symbol;
  final String? productType;
  final String? accountId; // E4 账户 id（须由原专业接口回读，不信任页面缓存）
  final String? environment; // E5 PAPER_SIM / LIVE
  final String? pageObject; // E6 持仓 / 订单 / 期权合约 / 页面
  final String? chartPeriod; // E7 图表周期
  final String? bindingMode; // E8 follow / fixed
  final String? positionEpoch; // E9 绑定代次

  /// 宽松解析：结构不合法或意图不符返回 null；字段缺失保持 null，绝不补默认业务值。
  static PawAgentOpenIntent? tryParse(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final map = decoded;
    if (map['intent'] != 'open-agent') return null;
    String? text(Object? v) => v is String && v.isNotEmpty ? v : null;
    return PawAgentOpenIntent(
      intent: 'open-agent',
      dshHost: text(map['dsh_host']),
      sessionId: text(map['session_id']),
      market: text(map['market']),
      exchange: text(map['exchange']),
      symbol: text(map['symbol']),
      productType: text(map['product_type']),
      accountId: text(map['account_id']),
      environment: text(map['environment']),
      pageObject: text(map['page_object']),
      chartPeriod: text(map['chart_period']),
      bindingMode: text(map['binding_mode']),
      positionEpoch: text(map['position_epoch']),
    );
  }
}
