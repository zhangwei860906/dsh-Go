import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/voice_state.dart';
import 'package:dsh_app/ui/apps/paw_agent_mobile_shell.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/chat/model_sheet.dart';
import 'package:dsh_app/ui/chat/widgets/attachments.dart';
import 'package:dsh_app/ui/chat/voice/voice_bridge.dart';
import 'package:dsh_app/ui/chat/voice/voice_widgets.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../chat/support/composer_fakes.dart';
import '../../chat/support/harness.dart';
import '../../chat/support/sample_chat.dart' show user, assistant;

final clock = DateTime(2026, 11, 30, 12);
SessionSummary row(String id, String title, Duration age) => SessionSummary(
  sessionId: id,
  updatedAt: clock.subtract(age),
  running: false,
  blank: false,
  agentAvailable: true,
  projections: SessionProjections(1, {'title': title}),
);
final history = [
  row('old', '期权保护方案', const Duration(hours: 18)),
  row('eth', 'ETH 行情分析', const Duration(minutes: 3)),
  row('btc', 'BTC 风险检查', const Duration(minutes: 20)),
  row('risk', '仓位风险复盘', const Duration(hours: 29)),
];

const model = ModelSelection(provider: 'deepseek-official', model: 'deepseek-v4-pro', reasoningEffort: 'high');
ChatHarness fixture({FakeVoiceBridge? voice}) => ChatHarness(
  session: 'eth',
  extra: [voiceBridgeProvider.overrideWithValue(voice ?? FakeVoiceBridge())],
  states: {
    'eth': ChatState(
      loading: false,
      title: 'ETH 行情分析',
      model: model,
      items: [
        user(1, '请核查当前 ETH 持仓及风险。'),
        assistant(
          2,
          '这是界面验收示例，不代表真实行情或账户数据。\n\n**分析步骤**\n\n- 读取原账户、持仓及行情。\n- 核对风险预算和保护条件。\n- 输出可追溯依据，不执行交易。',
          isFinalAnswer: true,
        ),
      ],
    ),
    'btc': ChatState(
      loading: false,
      title: 'BTC 风险检查',
      model: model,
      items: [user(1, '检查风险。'), assistant(2, '验收示例：等待权威数据。', isFinalAnswer: true)],
    ),
  },
);

class _Candidate extends ConsumerWidget {
  const _Candidate({required this.onClose});
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PawAgentMobileShell(
      history: history,
      selectedId: ref.watch(currentSessionProvider),
      onSelect: (id) => ref.read(currentSessionProvider.notifier).select(id),
      onNew: () => ref.read(currentSessionProvider.notifier).select(null),
      onClose: onClose,
      clock: () => clock,
      chatBuilder: (header) => ChatScreen(backdrop: false, headerBuilder: header),
    );
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('real DSH chat components, compact timestamped history, exit', (tester) async {
    usePhoneView(tester);
    final h = fixture();
    var exited = false;
    await tester.pumpWidget(
      testApp(
        _Candidate(onClose: () => exited = true),
        brightness: Brightness.dark,
        overrides: h.overrides,
      ),
    );
    await pumpFrames(tester, 12);
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(find.byType(Composer), findsOneWidget);
    expect(find.byType(ModelChip), findsOneWidget);
    expect(find.byType(AttachButton), findsOneWidget);
    expect(find.text('交易智能体'), findsOneWidget);
    expect(find.byKey(const ValueKey('paw-agent-session-eth')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('paw-agent-history')));
    await pumpFrames(tester, 6);
    expect(find.text('3 分钟前'), findsOneWidget);
    expect(find.text('20 分钟前'), findsOneWidget);
    expect(find.text('18 小时前'), findsOneWidget);
    expect(tester.getRect(find.byKey(const ValueKey('paw-agent-session-eth'))).width, lessThan(230));
    expect(
      tester.getRect(find.byKey(const ValueKey('paw-agent-session-eth'))).top,
      lessThan(tester.getRect(find.byKey(const ValueKey('paw-agent-session-btc'))).top),
    );
    await tester.enterText(find.byKey(const ValueKey('paw-agent-history-search')), 'BTC');
    await pumpFrames(tester, 3);
    expect(find.byKey(const ValueKey('paw-agent-session-eth')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('paw-agent-session-btc')));
    await pumpFrames(tester, 8);
    expect(find.text('检查风险。'), findsOneWidget);
    expect(find.byKey(const ValueKey('paw-agent-session-btc')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('paw-agent-close')));
    expect(exited, isTrue);
    expect(h.controllers.values.every((c) => c.sent.isEmpty), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('portrait shell reuses actual model picker and attachment plus panel', (tester) async {
    usePhoneView(tester);
    final h = fixture();
    await tester.pumpWidget(
      testApp(
        _Candidate(onClose: () {}),
        brightness: Brightness.dark,
        overrides: h.overrides,
      ),
    );
    await pumpFrames(tester, 10);
    await tester.tap(find.byType(ModelChip));
    await pumpFrames(tester, 8);
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.text('V41 Flash'), findsOneWidget);
    await tester.tap(find.text('V41 Flash'));
    await pumpFrames(tester, 4);
    expect(h.controllers['eth']!.models.single.model, 'deepseek-flash');
    await tester.tapAt(const Offset(15, 100));
    await pumpFrames(tester, 7);
    await tester.tap(find.byType(AttachButton));
    await pumpFrames(tester, 8);
    expect(find.text('相册'), findsOneWidget);
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('文件'), findsOneWidget);
    expect(h.controllers['eth']!.sent, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('original voice dictation streams and is cancelled on exit; no automatic send', (tester) async {
    usePhoneView(tester);
    final voice = FakeVoiceBridge();
    final h = fixture(voice: voice);
    await tester.pumpWidget(
      testApp(
        _Candidate(onClose: () {}),
        brightness: Brightness.dark,
        overrides: h.overrides,
      ),
    );
    await pumpFrames(tester, 10);
    await tester.tap(find.byIcon(AppIcons.voice));
    await pumpFrames(tester, 4);
    expect(voice.calls, contains('recognizer'));
    expect(find.byType(VoiceWaveform), findsOneWidget);
    voice.emit(const VoicePartial('风险分析'));
    await tester.pump();
    final editor = find.descendant(of: find.byType(Composer), matching: find.byType(TextField));
    expect(tester.widget<TextField>(editor).controller!.text, '风险分析');
    expect(h.controllers['eth']!.sent, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(voice.calls, contains('cancel'));
  });

  testWidgets('narrow screens keep close, model, history and composer accessible', (tester) async {
    usePhoneView(tester);
    for (final width in [320.0, 390.0, 430.0]) {
      tester.view.physicalSize = Size(width * 2, 844 * 2);
      final h = fixture();
      await tester.pumpWidget(
        testApp(
          _Candidate(onClose: () {}),
          brightness: Brightness.dark,
          overrides: h.overrides,
        ),
      );
      await pumpFrames(tester, 8);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('paw-agent-close')).hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('paw-agent-history')).hitTestable(), findsOneWidget);
      expect(find.byType(ModelChip).hitTestable(), findsOneWidget);
      expect(find.byType(Composer), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets('portrait and landscape candidate captures from actual widgets', (tester) async {
    usePhoneView(tester);
    final h = fixture();
    await tester.pumpWidget(
      testApp(
        _Candidate(onClose: () {}),
        brightness: Brightness.dark,
        overrides: h.overrides,
      ),
    );
    await pumpFrames(tester, 12);
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(PawAgentMobileShell), matchesGoldenFile('goldens/paw-agent-shell-portrait.png'));
    await tester.tap(find.byKey(const ValueKey('paw-agent-history')));
    await pumpFrames(tester, 7);
    await expectLater(find.byType(PawAgentMobileShell), matchesGoldenFile('goldens/paw-agent-shell-history.png'));
    tester.view.physicalSize = const Size(1688, 780);
    tester.view.padding = const FakeViewPadding(left: 48, right: 48, bottom: 32);
    tester.view.viewPadding = tester.view.padding;
    await pumpFrames(tester, 8);
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(PawAgentMobileShell), matchesGoldenFile('goldens/paw-agent-shell-landscape.png'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
