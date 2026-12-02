// G3 §0 — reason_code 直译表（固定，不得美化、不得改义）。
//
// 卡片层的失败展示只允许三种来源：本表已登记代码的直译、未登记代码的
// 原样回显（附“读取失败≠没有风险/没有数据”语义）、以及结构化的缺失项清单。
// 任何卡片都不得把读取失败渲染成“没有风险”或“没有数据”，也不得把窗口
// 受限结果渲染成全量结果（G3 A3、A4、R5）。

/// G3 §0 登记的 8 个审计实测 reason_code 与其中文直译。
///
/// 文案与治理门禁文件 `G3-专业卡片与真机.md` §0 的直译表逐字一致，
/// 是治理固定文案：改这里 = 改验收基线，必须回到门禁文件同步修改。
enum PawAuditReasonCode {
  /// G3 §0：交易事实源当前不可用。
  nexusAuthorityUnavailable('NEXUS_AUTHORITY_UNAVAILABLE', '交易事实源当前不可用'),

  /// G3 §0 / A6：保护预览：主仓模拟服务不可达。
  protectionPreviewMainPaperUnavailable(
    'PROTECTION_PREVIEW_MAIN_PAPER_UNAVAILABLE',
    '保护预览：主仓模拟服务不可达',
  ),

  /// G3 §0 / A6：保护生命周期：数据记录缺失。
  protectionLifecycleDbMissing('PROTECTION_LIFECYCLE_DB_MISSING', '保护生命周期：数据记录缺失'),

  /// G3 §0：上游数据通道传输错误（如 GAR 纸面账本两路之一）。
  upstreamTransportError('UPSTREAM_TRANSPORT_ERROR', '上游数据通道传输错误'),

  /// G3 §0：代码索引运行时缺失。
  codeIndexRuntimeMissing('CODE_INDEX_RUNTIME_MISSING', '代码索引运行时缺失'),

  /// G3 §0：技能库未配置（当前 0 项）。
  registryNotProvisioned('REGISTRY_NOT_PROVISIONED', '技能库未配置（当前 0 项）'),

  /// G3 §0 补充（审计实测）：标的当前不受支持，无法读取。
  symbolUnsupported('SYMBOL_UNSUPPORTED', '标的当前不受支持，无法读取'),

  /// G3 §0 补充（审计实测）：必要输入缺失，无法执行分析。
  missingInput('MISSING_INPUT', '必要输入缺失，无法执行分析');

  const PawAuditReasonCode(this.code, this.text);

  /// 审计回执里的原始代码。
  final String code;

  /// 直译 UI 文案（固定）。
  final String text;
}

/// 按原始代码查直译；未登记的代码返回 null，由调用方原样回显。
String? pawReasonCodeText(String? code) {
  for (final entry in PawAuditReasonCode.values) {
    if (entry.code == code) return entry.text;
  }
  return null;
}

/// G3 A4/B1 语义固定声明：读取失败 ≠ 没有风险，≠ 没有数据。
///
/// 渲染在每一张“失败/缺失”卡片底部；不得以“无数据显示”替代。
const String pawReadFailureSemantics = '读取失败 ≠ 没有风险 / 没有数据：以上仅代表本次读取结果。';

/// G3 A1 语义：字段缺失只显示显式 null，不得补默认值。
const String pawMissingValueText = '缺失';

/// G3 A2 语义：持仓读取失败显示“持仓未知”，不得渲染为空列表。
const String pawPositionUnknownText = '持仓未知';
