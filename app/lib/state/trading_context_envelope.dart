// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
//
// governance(mobile-s2): TradingContextEnvelope v1 —— G2 上下文信封 E1–E9 冻结。
//
// 每次发送前由当前页面对象做最小读取构造信封，随后随消息元数据固化：
// 缺项显式记 null，绝不猜测、绝不沿用上一条消息的残留值（G2-01）。
// 旧消息保留旧绑定：同一会话内不同消息的信封各自独立固化（G2-02）。

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// G2-E5 交易环境。枚举只含 PAPER_SIM / LIVE；未知一律 null，任何分析不得默认实盘。
enum TradingEnvironment { paperSim, live }

/// G2-E6 页面对象：持仓 / 订单 / 期权合约 / 页面（其余）。未知时记 `page` 或 null。
enum TradingPageObject { positions, orders, optionContracts, page }

/// G2-E8 绑定模式：follow（跟随页面）/ fixed（固定绑定对象）。缺省 follow 并显式标注。
enum TradingBindingMode { follow, fixed }

String? tradingEnvironmentName(TradingEnvironment? value) => switch (value) {
  TradingEnvironment.paperSim => 'PAPER_SIM',
  TradingEnvironment.live => 'LIVE',
  null => null,
};

TradingEnvironment? tradingEnvironmentFromName(String? name) => switch (name) {
  'PAPER_SIM' => TradingEnvironment.paperSim,
  'LIVE' => TradingEnvironment.live,
  _ => null,
};

String? tradingPageObjectName(TradingPageObject? value) => switch (value) {
  TradingPageObject.positions => 'positions',
  TradingPageObject.orders => 'orders',
  TradingPageObject.optionContracts => 'option_contracts',
  TradingPageObject.page => 'page',
  null => null,
};

TradingPageObject? tradingPageObjectFromName(String? name) => switch (name) {
  'positions' => TradingPageObject.positions,
  'orders' => TradingPageObject.orders,
  'option_contracts' => TradingPageObject.optionContracts,
  'page' => TradingPageObject.page,
  _ => null,
};

String tradingBindingModeName(TradingBindingMode value) =>
    value == TradingBindingMode.fixed ? 'fixed' : 'follow';

TradingBindingMode? tradingBindingModeFromName(String? name) => switch (name) {
  'follow' => TradingBindingMode.follow,
  'fixed' => TradingBindingMode.fixed,
  _ => null,
};

/// 当前交易页对象的最小只读快照（G2-E3/E6/E7 的页面来源）。
///
/// 只能由页面状态直接填写：market/exchange/symbol/product_type、page_object、
/// chart_period。绝不允许用模型推测补位；没有就是 null。
class TradingPageSelection {
  const TradingPageSelection({
    this.market,
    this.exchange,
    this.symbol,
    this.productType,
    this.pageObject,
    this.chartPeriod,
  });

  /// G2-E3 市场（如 crypto）。未知 null。
  final String? market;

  /// G2-E3 交易所（如 okx）。未知 null。
  final String? exchange;

  /// G2-E3 标的（如 BTC-USDT-SWAP）。未知 null。
  final String? symbol;

  /// G2-E3 产品类型（如 swap / spot / option）。未知 null。
  final String? productType;

  /// G2-E6 页面对象。null 表示页面上下文中没有具体交易对象。
  final TradingPageObject? pageObject;

  /// G2-E7 图表周期（如 1m / 5m / 1H）。未知 null。
  final String? chartPeriod;

  static const empty = TradingPageSelection();
}

/// 由原专业接口回读的账户身份（G2-E4/E5 的来源）。
///
/// 注意：accountId 必须由原专业接口回读，不得由页面缓存或模型推测；
/// 本类型只是回读结果的载体（依赖 S1 的账户回读接口）。
class PawAccountIdentity {
  const PawAccountIdentity({required this.accountId, required this.environment});

  /// G2-E4 当前账户 id。未知记 null（账户未知）。
  final String? accountId;

  /// G2-E5 环境。未知记 null。
  final TradingEnvironment? environment;
}

/// 信封随消息固化后的发送状态（G2-11/G2-12 的状态区分）。
enum TradingEnvelopeSendState { sending, sent, failed, uncertain }

/// 按消息标识回查主机得到的结果（G2-12：结果不确定时按消息标识查回，不重发）。
enum TradingMessageResolution {
  /// 主机转写里存在同 requestId 的用户消息：已送达，绝不重发。
  sentOnHost,

  /// 已读范围内的主机转写没有同 requestId 的消息。
  notFound,

  /// 主机暂时读不到（离线/会话不可用），不代表没送达；不得据此重发。
  unavailable,
}

/// TradingContextEnvelope v1（G2-01 信封 schema 冻结）。
///
/// E1 dsh_host、E2 session_id、E3 market/exchange/symbol/product_type、
/// E4 account_id、E5 environment、E6 page_object、E7 chart_period、
/// E8 binding_mode（+ binding_mode_defaulted 显式标注）、E9 position_epoch。
/// 缺项显式记 null；canonical JSON 永远包含全部键，键序固定（字典序），
/// 便于 sha 摘要与逐字节回执核对。
class TradingContextEnvelope {
  const TradingContextEnvelope({
    required this.dshHost,
    required this.sessionId,
    required this.market,
    required this.exchange,
    required this.symbol,
    required this.productType,
    required this.accountId,
    required this.environment,
    required this.pageObject,
    required this.chartPeriod,
    required this.bindingMode,
    required this.bindingModeDefaulted,
    required this.positionEpoch,
  });

  /// 信封 schema 版本：v1。任何字段语义变更都必须先升版并冻结（G2-01）。
  static const schemaVersion = 1;
  static const schemaVersionKey = 'schema_version';

  /// E1 承载会话的 DSH 主机（按 DSH home 键控 pawAgentHostKey）。
  final String? dshHost;

  /// E2 当前宿主会话 id。
  final String? sessionId;

  /// E3 市场。缺省 null；卡片不得冒充有标的。
  final String? market;

  /// E3 交易所。
  final String? exchange;

  /// E3 标的。
  final String? symbol;

  /// E3 产品类型。
  final String? productType;

  /// E4 当前账户 id（原专业接口回读；未回读即 null，展示“账户未知”）。
  final String? accountId;

  /// E5 环境 PAPER_SIM / LIVE；未知 null。
  final TradingEnvironment? environment;

  /// E6 页面对象。
  final TradingPageObject? pageObject;

  /// E7 图表周期。
  final String? chartPeriod;

  /// E8 绑定模式；缺省 follow。
  final TradingBindingMode bindingMode;

  /// E8 缺省 follow 时显式标注（“缺项显式 null 并带 schema 版本”之外，
  /// G2 表要求 binding_mode 缺失时“记 follow 并显式标注”）。
  final bool bindingModeDefaulted;

  /// E9 绑定代次：账户或环境每确认切换一次递增。null 表示从未确认过绑定，
  /// 任何历史结论不得沿用。
  final int? positionEpoch;

  /// E1/E2 缺失时禁止发送专业动作（G2-E1/E2 的发送前门；聊天消息仍可固化信封）。
  bool get professionalActionsAllowed => dshHost != null && sessionId != null;

  /// 对当前页面对象做最小读取构造（G2-01）。
  ///
  /// - [dshHostKey] / [sessionId]：宿主与宿主会话，直接取当前值；
  /// - [page]：当前页面对象的最小只读快照；
  /// - [account]：原专业接口回读的账户身份（未回读传 null，绝不由模型推测）；
  /// - [bindingMode] / [positionEpoch]：当前绑定状态（未确认过绑定时 epoch 为 null）；
  /// - [fixedPage]：fixed 模式绑定时钉住的页面对象（仅浏览不改变绑定，G2-03）。
  ///
  /// 纯数据到数据的映射，函数体内没有任何推测/补位逻辑。
  factory TradingContextEnvelope.currentEnvelopeFrom({
    required String? dshHostKey,
    required String? sessionId,
    required TradingPageSelection page,
    required PawAccountIdentity? account,
    required TradingBindingMode bindingMode,
    required int? positionEpoch,
    TradingPageSelection? fixedPage,
    bool bindingModeDefaulted = false,
  }) {
    // G2-03 fixed 行为：仅浏览页面（切图、翻页）不改变绑定对象。
    final effective = bindingMode == TradingBindingMode.fixed && fixedPage != null ? fixedPage : page;
    return TradingContextEnvelope(
      dshHost: dshHostKey,
      sessionId: sessionId,
      market: effective.market,
      exchange: effective.exchange,
      symbol: effective.symbol,
      productType: effective.productType,
      accountId: account?.accountId,
      environment: account?.environment,
      pageObject: effective.pageObject ?? TradingPageObject.page,
      chartPeriod: effective.chartPeriod,
      bindingMode: bindingMode,
      bindingModeDefaulted: bindingModeDefaulted,
      positionEpoch: positionEpoch,
    );
  }

  /// E9 规范 JSON：全部键按字典序固定出现，缺项为显式 null。
  Map<String, Object?> toCanonicalMap() => {
    // 键序即字典序：account_id, binding_mode, binding_mode_defaulted,
    // chart_period, dsh_host, environment, exchange, market, page_object,
    // position_epoch, product_type, schema_version, session_id, symbol。
    'account_id': accountId,
    'binding_mode': tradingBindingModeName(bindingMode),
    'binding_mode_defaulted': bindingModeDefaulted,
    'chart_period': chartPeriod,
    'dsh_host': dshHost,
    'environment': tradingEnvironmentName(environment),
    'exchange': exchange,
    'market': market,
    'page_object': tradingPageObjectName(pageObject),
    'position_epoch': positionEpoch,
    'product_type': productType,
    'schema_version': schemaVersion,
    'session_id': sessionId,
    'symbol': symbol,
  };

  /// E9 规范 JSON 文本。
  String toCanonicalJson() => jsonEncode(toCanonicalMap());

  /// E9 规范 JSON 的 SHA-256 摘要（十六进制，小写）。回执逐字节核对该值。
  String sha256Digest() => sha256.convert(utf8.encode(toCanonicalJson())).toString();

  /// 从固化元数据读回（宽容但保留 null；schema 版本不符时抛 [FormatException]，
  /// 防止旧版本字段被新代码静默误解）。
  factory TradingContextEnvelope.fromJson(Map<String, Object?> json) {
    final version = json[schemaVersionKey];
    if (version is int && version != schemaVersion) {
      throw FormatException('unsupported envelope schema_version: $version');
    }
    return TradingContextEnvelope(
      dshHost: json['dsh_host'] as String?,
      sessionId: json['session_id'] as String?,
      market: json['market'] as String?,
      exchange: json['exchange'] as String?,
      symbol: json['symbol'] as String?,
      productType: json['product_type'] as String?,
      accountId: json['account_id'] as String?,
      environment: tradingEnvironmentFromName(json['environment'] as String?),
      pageObject: tradingPageObjectFromName(json['page_object'] as String?),
      chartPeriod: json['chart_period'] as String?,
      bindingMode: tradingBindingModeFromName(json['binding_mode'] as String?) ?? TradingBindingMode.follow,
      bindingModeDefaulted: json['binding_mode_defaulted'] == true,
      positionEpoch: json['position_epoch'] as int?,
    );
  }
}
