// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
//
// governance(mobile-s2): 绑定与 epoch（G2-02/03/04/05）+ 信封随消息固化账本
// （G2-11/12 的状态区分与按消息标识查回）+ 草稿 host+session 键（G2-10）。
//
// 与 TradingContextEnvelope v1（E1–E9）配套：绑定状态只在本文件内推进，
// 信封构造只读绑定状态，绝不反向推导。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'trading_context_envelope.dart';

/// G2-04/G2-05 强制重确认的载体：理由文案 + UI 确认回调接口。
///
/// 页面持有 pendingReconfirmation 时必须弹出确认界面；用户确认前绑定状态
/// 不切换、position_epoch 不递增，旧操作卡片不得静默继承新资格。
class PawBindingReconfirmation {
  const PawBindingReconfirmation({required this.reason, required this.confirm});

  /// 展示给用户的理由文案（如“账户已从 A 切换到 B，交易资格必须重新确认”）。
  final String reason;

  /// UI 确认回调接口：返回 true 才推进绑定（epoch++）；false/异常一律不推进。
  final Future<bool> Function() confirm;

  @override
  bool operator ==(Object other) => identical(this, other);
  @override
  int get hashCode => reason.hashCode;
}

/// 绑定状态（不可变）。positionEpoch 是 G2-E9 的绑定代次。
class PawTradingBinding {
  const PawTradingBinding({
    this.mode = TradingBindingMode.follow,
    this.modeExplicit = false,
    this.positionEpoch,
    this.confirmedIdentity,
    this.fixedPage,
    this.pendingReconfirmation,
  });

  /// G2-E8 绑定模式；缺省 follow。
  final TradingBindingMode mode;

  /// G2-E8：模式是否由用户显式选择。缺省 follow 时信封里显式标注
  /// binding_mode_defaulted（见 TradingContextEnvelope.bindingModeDefaulted）。
  final bool modeExplicit;

  /// G2-E9 绑定代次：null 表示从未确认过绑定；每次账户/环境确认切换后 +1。
  final int? positionEpoch;

  /// 最近一次确认的账户身份（原专业接口回读，见 PawAccountIdentity）。
  final PawAccountIdentity? confirmedIdentity;

  /// fixed 模式绑定时钉住的页面对象（G2-03：浏览其他页面不改变绑定）。
  final TradingPageSelection? fixedPage;

  /// 待确认的强制重确认（G2-04/G2-05）。非 null 时禁止一切资格沿用。
  final PawBindingReconfirmation? pendingReconfirmation;
}

/// G2-04/G2-05：账户或环境变化时推进绑定状态。确认前不生效。
class PawTradingBindingController extends Notifier<PawTradingBinding> {
  @override
  PawTradingBinding build() => const PawTradingBinding();

  /// 仅浏览页面（切图、翻页、换标的浏览）：不改变绑定、不改变 epoch（G2-03）。
  /// fixed 模式完全忽略浏览；follow 模式的页面字段由发送时的
  /// [TradingContextEnvelope.currentEnvelopeFrom] 直接读当前页面。
  void pageBrowsed(TradingPageSelection page) {
    // 浏览只更新页面快照来源（由 pawTradingPageSelectionProvider 保存），
    // 绑定状态与 epoch 不变。
    if (state.pendingReconfirmation != null) return;
    // follow 模式：无绑定级状态需要修改（信封每次发送时读取当前页面）。
    // fixed 模式：fixedPage 已在 setMode/确认时钉住，浏览不改。
  }

  /// G2-E8：follow ↔ fixed 只切换模式，不递增 epoch、不触发重确认。
  void setMode(TradingBindingMode mode) {
    if (mode == state.mode) return;
    state = PawTradingBinding(
      mode: mode,
      modeExplicit: true,
      positionEpoch: state.positionEpoch,
      confirmedIdentity: state.confirmedIdentity,
      fixedPage: mode == TradingBindingMode.fixed
          ? state.fixedPage ?? ref.read(pawTradingPageSelectionProvider)
          : null,
      pendingReconfirmation: state.pendingReconfirmation,
    );
  }

  /// G2-04/G2-05：账户/环境变化一律强制重确认。
  ///
  /// 调用后页面必须展示 [pendingReconfirmation.reason] 并等待
  /// [confirmReconfirmation]；期间绑定不切换。
  void requireReconfirmation({
    required PawAccountIdentity? next,
    required String reason,
    required Future<bool> Function() confirm,
  }) {
    state = PawTradingBinding(
      mode: state.mode,
      modeExplicit: state.modeExplicit,
      positionEpoch: state.positionEpoch,
      confirmedIdentity: state.confirmedIdentity,
      fixedPage: state.fixedPage,
      pendingReconfirmation: PawBindingReconfirmation(
        reason: reason,
        confirm: () async {
          final ok = await confirm();
          if (ok) {
            // G2-04/G2-05：确认后才切换并生成新 epoch。
            final epoch = (state.positionEpoch ?? 0) + 1;
            state = PawTradingBinding(
              mode: state.mode,
              modeExplicit: state.modeExplicit,
              positionEpoch: epoch,
              confirmedIdentity: next,
              fixedPage: state.mode == TradingBindingMode.fixed
                  ? state.fixedPage ?? ref.read(pawTradingPageSelectionProvider)
                  : null,
              pendingReconfirmation: null,
            );
          }
          return ok;
        },
      ),
    );
  }

  /// 取消当前强制重确认（用户拒绝）：绑定保持原状，资格沿用维持阻断语义。
  void cancelReconfirmation() {
    if (state.pendingReconfirmation == null) return;
    state = PawTradingBinding(
      mode: state.mode,
      modeExplicit: state.modeExplicit,
      positionEpoch: state.positionEpoch,
      confirmedIdentity: state.confirmedIdentity,
      fixedPage: state.fixedPage,
      pendingReconfirmation: null,
    );
  }
}

final pawTradingBindingProvider =
    NotifierProvider<PawTradingBindingController, PawTradingBinding>(PawTradingBindingController.new);

/// 当前交易页对象的最小只读快照来源（G2-E3/E6/E7）。页面状态直接写入。
class PawTradingPageSelectionController extends Notifier<TradingPageSelection> {
  @override
  TradingPageSelection build() => TradingPageSelection.empty;

  void set(TradingPageSelection page) {
    state = page;
    ref.read(pawTradingBindingProvider.notifier).pageBrowsed(page);
  }
}

final pawTradingPageSelectionProvider = NotifierProvider<PawTradingPageSelectionController, TradingPageSelection>(
  PawTradingPageSelectionController.new,
);

/// G2-E4：原专业接口的账户回读入口（依赖 S1 的账户接口）。
/// 默认 null → 信封 account_id/environment 显式 null（“账户未知”），
/// 任何分析不得默认实盘（G2-E5）。
typedef PawAccountReadback = Future<PawAccountIdentity?> Function();

final pawTradingAccountReadbackProvider = Provider<PawAccountReadback?>((ref) => null);

/// G2-10：草稿按 host+session 保存。
///
/// 新对话草稿沿用 ChatSessionScope.newDraftKey（已按 host 键控）；
/// 已有会话的草稿用本函数把 host 键并入 DraftStore 键。
String pawAgentDraftKey(String hostKey, String sessionId) => 'paw-trading-$hostKey-$sessionId';

// ---------------------------------------------------------------------------
// 信封随消息固化账本（G2-02 旧消息保留旧绑定 / G2-11 发送状态 / G2-12 查回）
// ---------------------------------------------------------------------------

/// 一条消息的固化信封记录（消息元数据）。
class PawTradingEnvelopeRecord {
  const PawTradingEnvelopeRecord({
    required this.hostKey,
    required this.sessionId,
    required this.requestId,
    required this.envelope,
    required this.state,
    required this.at,
  });

  final String hostKey;
  final String sessionId;
  final String requestId;
  final TradingContextEnvelope envelope;
  final TradingEnvelopeSendState state;
  final DateTime at;

  /// G2-11：未发送（failed）/已发送（sent）/发送中（sending）/不确定（uncertain）
  /// 的状态区分；uncertain 必须按消息标识查回（G2-12），不重发。
  PawTradingEnvelopeRecord settle(TradingEnvelopeSendState next) =>
      PawTradingEnvelopeRecord(
        hostKey: hostKey,
        sessionId: sessionId,
        requestId: requestId,
        envelope: envelope,
        state: next,
        at: at,
      );
}

class PawTradingEnvelopeLedgerState {
  const PawTradingEnvelopeLedgerState({this.records = const {}, this.sessionLatest = const {}});

  /// ledgerKey → 记录。
  final Map<String, PawTradingEnvelopeRecord> records;

  /// 'hostKey|sessionId' → 该会话最近一条记录的 ledgerKey。
  final Map<String, String> sessionLatest;

  PawTradingEnvelopeRecord? entry(String hostKey, String sessionId, String requestId) =>
      records[ledgerKey(hostKey, sessionId, requestId)];

  PawTradingEnvelopeRecord? latestForSession(String hostKey, String sessionId) {
    final key = sessionLatest['$hostKey|$sessionId'];
    return key == null ? null : records[key];
  }

  /// G2-06/G2-07：该会话最近一次信封中的标的（本地缓存口径）。
  String? symbolForSession(String hostKey, String sessionId) =>
      latestForSession(hostKey, sessionId)?.envelope.symbol;

  /// G2-07 搜索用：本机缓存的 会话 → 最近标的 映射。
  Map<String, String> localSymbols(String hostKey) => {
    for (final entry in sessionLatest.entries)
      if (entry.key.startsWith('$hostKey|'))
        if (records[entry.value]?.envelope.symbol case final symbol?)
          entry.key.substring(hostKey.length + 1): symbol,
  };

  /// G2-11：该会话内尚未明确送达的消息（sending / uncertain）。
  List<PawTradingEnvelopeRecord> unsettled(String hostKey, String sessionId) => [
    for (final record in records.values)
      if (record.hostKey == hostKey &&
          record.sessionId == sessionId &&
          (record.state == TradingEnvelopeSendState.sending ||
              record.state == TradingEnvelopeSendState.uncertain))
        record,
  ];

  static String ledgerKey(String hostKey, String sessionId, String requestId) =>
      '$hostKey|$sessionId|$requestId';
}

/// G2-02：信封随消息固化。发送前记 sending，发送后 settle；
/// 状态不确定（uncertain）时由 resolveMessageStateById 按消息标识查回（G2-12）。
/// 记录只增不改语义（每次 settle 换新记录），旧消息保留旧绑定。
class PawTradingEnvelopeLedger extends Notifier<PawTradingEnvelopeLedgerState> {
  static const preferenceKey = 'paw_trading_envelope_ledger_v1';
  static const limit = 300;

  @override
  PawTradingEnvelopeLedgerState build() {
    ref.onDispose(() => _write?.cancel());
    unawaited(_restore());
    return const PawTradingEnvelopeLedgerState();
  }

  Timer? _write;

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(preferenceKey);
      if (raw == null) return;
      final data = jsonDecode(raw) as Map<String, Object?>;
      final records = <String, PawTradingEnvelopeRecord>{};
      final latest = <String, String>{};
      data.forEach((key, value) {
        if (value is! Map) return;
        final parts = key.split('|');
        if (parts.length != 3) return;
        try {
          final envelope = TradingContextEnvelope.fromJson((value['envelope'] as Map).cast<String, Object?>());
          records[key] = PawTradingEnvelopeRecord(
            hostKey: parts[0],
            sessionId: parts[1],
            requestId: parts[2],
            envelope: envelope,
            state: TradingEnvelopeSendState.values.firstWhere(
              (s) => s.name == value['state'],
              orElse: () => TradingEnvelopeSendState.uncertain,
            ),
            at: DateTime.fromMillisecondsSinceEpoch((value['at'] as num?)?.toInt() ?? 0),
          );
          latest['${parts[0]}|${parts[1]}'] = key;
        } catch (_) {
          // 单条损坏不拖垮整个账本（诚实降级，G2-14）。
        }
      });
      state = PawTradingEnvelopeLedgerState(records: records, sessionLatest: latest);
    } catch (_) {
      // 读不到缓存不等于没有历史（G2-14）：账本留空，UI 不得冒充全量。
    }
  }

  void _persist() {
    _write?.cancel();
    _write = Timer(const Duration(milliseconds: 400), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final snapshot = {
          for (final entry in state.records.entries)
            entry.key: {
              'envelope': entry.value.envelope.toCanonicalMap(),
              'state': entry.value.state.name,
              'at': entry.value.at.millisecondsSinceEpoch,
            },
        };
        await prefs.setString(preferenceKey, jsonEncode(snapshot));
      } catch (_) {
        // 缓存写失败不阻塞发送链路（G2-14）。
      }
    });
  }

  void record(String hostKey, String sessionId, String requestId, TradingContextEnvelope envelope,
      TradingEnvelopeSendState state) {
    final key = PawTradingEnvelopeLedgerState.ledgerKey(hostKey, sessionId, requestId);
    final records = {
      ...this.state.records,
      key: PawTradingEnvelopeRecord(hostKey: hostKey, sessionId: sessionId, requestId: requestId, envelope: envelope, state: state, at: DateTime.now()),
    };
    final sessionLatest = {...this.state.sessionLatest, '$hostKey|$sessionId': key};
    this.state = PawTradingEnvelopeLedgerState(records: records, sessionLatest: sessionLatest);
    _persist();
  }

  void settle(String hostKey, String sessionId, String requestId, TradingEnvelopeSendState next) {
    final current = state.entry(hostKey, sessionId, requestId);
    if (current == null) return;
    final key = PawTradingEnvelopeLedgerState.ledgerKey(hostKey, sessionId, requestId);
    state = PawTradingEnvelopeLedgerState(
      records: {...state.records, key: current.settle(next)},
      sessionLatest: state.sessionLatest,
    );
    _persist();
  }

  /// G2-13 删除双语义（本地缓存侧）：只清本机账本，主机正式历史不动。
  void removeSessionLocal(String hostKey, String sessionId) {
    final records = {
      for (final entry in state.records.entries)
        if (entry.value.hostKey != hostKey || entry.value.sessionId != sessionId) entry.key: entry.value,
    };
    final sessionLatest = {
      for (final entry in state.sessionLatest.entries)
        if (entry.key != '$hostKey|$sessionId') entry.key: entry.value,
    };
    state = PawTradingEnvelopeLedgerState(records: records, sessionLatest: sessionLatest);
    _persist();
  }

  /// G2-12：结果不确定时先查回再决定；查回是读，绝不触发重发。
  void resolveLocally(String hostKey, String sessionId, String requestId, TradingEnvelopeSendState resolved) {
    settle(hostKey, sessionId, requestId, resolved);
  }
}

final pawTradingEnvelopeLedgerProvider =
    NotifierProvider<PawTradingEnvelopeLedger, PawTradingEnvelopeLedgerState>(PawTradingEnvelopeLedger.new);

// ---------------------------------------------------------------------------
// G2 文案常量（UI 确认接口的理由文案，见 paw_trading_context_ui.dart）
// ---------------------------------------------------------------------------

/// G2-04 账户切换强制重确认理由文案。
String pawAccountSwitchReason(String? from, String? to) =>
    '账户已从 ${from ?? '未知'} 切换到 ${to ?? '未知'}。交易资格必须重新确认，'
    '旧操作卡片的结论不得沿用。';

/// G2-05 模式（PAPER_SIM ↔ LIVE）切换强制重确认理由文案。
String pawEnvironmentSwitchReason(TradingEnvironment? from, TradingEnvironment? to) {
  final fromLabel = tradingEnvironmentName(from) ?? '未知';
  final toLabel = tradingEnvironmentName(to) ?? '未知';
  return '交易环境从 $fromLabel 切换到 $toLabel。模拟结论不得带入实盘上下文，'
      '请重新确认资格后继续。';
}

/// G2-06 恢复旧对话与当前页面不一致的横幅文案。
String pawContextMismatchText(String conversationSymbol, String currentSymbol) =>
    '此对话讨论 $conversationSymbol，当前页面为 $currentSymbol';

/// G2-08/G2-09 只搜本地缓存的搜索范围声明。
const pawLocalCacheScopeNote = '仅本地缓存：未检索 DSH 主机正式历史';

/// G2-13 删除双语义确认文案。
const pawDeleteLocalCacheConfirmText = '删除本地缓存：仅清除本机的信封/摘要缓存，'
    '不删除 DSH 主机上的正式历史。';
const pawDeleteHostHistoryConfirmText = '删除主机正式历史：将归档 DSH 主机上的会话历史，'
    '本机缓存也会一并清除。此操作不可撤销。';
