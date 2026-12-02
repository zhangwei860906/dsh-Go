// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
//
// governance(mobile-s2) G2-01：TradingContextEnvelope v1 schema 校验用例。
// 测试名（G2 表要求 S2 填充）：
//   - `envelope v1 schema freezes with explicit nulls`（E1–E9 全键、缺项显式 null）
//   - `envelope v1 canonical json is key-sorted and digestable`（E9 规范 JSON + sha）
//   - `envelope v1 rejects a different schema version on readback`
//   - `envelope v1 follow reads the current page, fixed keeps the pinned page`
// 注：本环境遵守“不跑 flutter test/analyze”纪律，未执行；由验收执行者运行。

import 'dart:convert';

import 'package:dsh_app/state/trading_context_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('envelope v1 schema freezes with explicit nulls', () {
    const envelope = TradingContextEnvelope(
      dshHost: null,
      sessionId: null,
      market: null,
      exchange: null,
      symbol: null,
      productType: null,
      accountId: null,
      environment: null,
      pageObject: null,
      chartPeriod: null,
      bindingMode: TradingBindingMode.follow,
      bindingModeDefaulted: true,
      positionEpoch: null,
    );
    final json = envelope.toCanonicalMap();
    // E1–E9 + schema_version 全键固定出现；缺项显式 null，不猜测。
    expect(json.length, 14);
    for (final key in const [
      'account_id', 'binding_mode_defaulted', 'chart_period',
      'dsh_host', 'environment', 'exchange', 'market', 'page_object',
      'position_epoch', 'product_type', 'session_id', 'symbol',
    ]) {
      expect(json.containsKey(key), isTrue, reason: key);
      expect(json[key], isNull, reason: key);
    }
    expect(json.containsKey('binding_mode'), isTrue);
    expect(json.containsKey('schema_version'), isTrue);
    expect(json['binding_mode'], 'follow');
    expect(json['binding_mode_defaulted'], isTrue);
    expect(json['schema_version'], 1);
    // E1/E2 缺失时禁止专业动作。
    expect(envelope.professionalActionsAllowed, isFalse);
  });

  test('envelope v1 canonical json is key-sorted and digestable', () {
    final envelope = TradingContextEnvelope.currentEnvelopeFrom(
      dshHostKey: 'home-key',
      sessionId: 'sess-1',
      page: const TradingPageSelection(
        market: 'crypto',
        exchange: 'okx',
        symbol: 'BTC-USDT-SWAP',
        productType: 'swap',
        pageObject: TradingPageObject.positions,
        chartPeriod: '5m',
      ),
      account: const PawAccountIdentity(accountId: 'acc-1', environment: TradingEnvironment.paperSim),
      bindingMode: TradingBindingMode.follow,
      positionEpoch: 3,
    );
    final text = envelope.toCanonicalJson();
    // 键序字典序：account_id 在 binding_mode 之前，symbol 在最后。
    expect(text.indexOf('"account_id"') < text.indexOf('"binding_mode"'), isTrue);
    expect(text.indexOf('"schema_version"') < text.indexOf('"session_id"'), isTrue);
    expect(text.endsWith('"symbol":"BTC-USDT-SWAP"}'), isTrue);
    // E9 sha 摘要：16 进制 64 位。
    final digest = envelope.sha256Digest();
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(digest), isTrue);
    // 同一规范 JSON 往返读回字段一致。
    final readBack = TradingContextEnvelope.fromJson(
      (jsonDecode(text) as Map).cast<String, Object?>(),
    );
    expect(readBack.symbol, 'BTC-USDT-SWAP');
    expect(readBack.positionEpoch, 3);
    expect(readBack.accountId, 'acc-1');
  });

  test('envelope v1 rejects a different schema version on readback', () {
    expect(
      () => TradingContextEnvelope.fromJson({'schema_version': 2}),
      throwsFormatException,
    );
  });

  test('envelope v1 follow reads the current page, fixed keeps the pinned page', () {
    const current = TradingPageSelection(symbol: 'ETH-USDT-SWAP', chartPeriod: '1m');
    const pinned = TradingPageSelection(symbol: 'BTC-USDT-SWAP', chartPeriod: '5m');
    final follow = TradingContextEnvelope.currentEnvelopeFrom(
      dshHostKey: 'h',
      sessionId: 's',
      page: current,
      account: null,
      bindingMode: TradingBindingMode.follow,
      positionEpoch: 1,
    );
    final fixed = TradingContextEnvelope.currentEnvelopeFrom(
      dshHostKey: 'h',
      sessionId: 's',
      page: current,
      account: null,
      bindingMode: TradingBindingMode.fixed,
      positionEpoch: 1,
      fixedPage: pinned,
    );
    // G2-02：follow 跟随当前页面；G2-03：fixed 只浏览不改变绑定对象。
    expect(follow.symbol, 'ETH-USDT-SWAP');
    expect(fixed.symbol, 'BTC-USDT-SWAP');
  });
}
