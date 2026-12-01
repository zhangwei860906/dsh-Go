import 'dart:convert';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/ui/update/update_sheet.dart';
import 'package:dsh_app/update/paw_ios_release.dart';
import 'package:flutter/material.dart';
import 'package:dsh_app/update/version.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support.dart';

const feedUrl = 'https://private.example:9443/paw-ios-release.json';
final feed = pawIosReleaseFeed(feedUrl)!;
final digest = List.filled(64, 'a').join();

Map<String, Object> release({String status = 'ready', String version = '1.3.1+14'}) => {
  'schema': 1,
  'state': status,
  'bundle_id': pawIosBundleId,
  'team_id': pawIosTeamId,
  'version': version,
  'ipa_sha256': digest,
};

class _ReadyOffer extends AppUpdateController {
  _ReadyOffer(this.keepOffer);
  final bool keepOffer;
  int checks = 0;

  @override
  AppUpdateState build() {
    final current = AppVersion.tryParse('1.3.0+13')!;
    return AppUpdateState(
      current: current,
      loaded: true,
      installable: false,
      noticeOnly: true,
      latest: parsePawIosRelease(release(), feed, current),
      check: UpdateCheckPhase.available,
    );
  }

  @override
  Future<UpdateCheckPhase> check() async {
    checks++;
    if (!keepOffer) state = state.copyWith(latest: () => null, check: UpdateCheckPhase.upToDate);
    return state.check;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only a ready, strictly newer whole build yields an immutable iOS installation URL', () {
    final current = AppVersion.tryParse('1.3.0+13')!;
    final offer = parsePawIosRelease(release(), feed, current)!;
    final expected = 'https://private.example:9443/paw-ios/14/$digest/manifest.plist';
    expect(offer.pageUrl.toString(), expected);
    expect(pawIosInstallerUri(offer.pageUrl!).scheme, 'itms-services');
    expect(pawIosInstallerUri(offer.pageUrl!).queryParameters, {'action': 'download-manifest', 'url': expected});
    expect(parsePawIosRelease(release(version: '1.4.0+13'), feed, current), isNull);
    expect(parsePawIosRelease(release(status: 'candidate'), feed, current), isNull);
    expect(() => parsePawIosRelease({...release(), 'team_id': 'WRONG'}, feed, current), throwsFormatException);
    expect(pawIosReleaseFeed('http://private.example/paw-ios-release.json'), isNull);
    expect(pawIosReleaseFeed('https://owner@private.example/paw-ios-release.json'), isNull);
  });

  test('iOS checks only the private feed and revocation removes its install offer', () async {
    SharedPreferences.setMockInitialValues({
      'update_latest': jsonEncode({'version': '9.9.9+99', 'page': 'https://unrelated.example/'}),
    });
    const usage = MethodChannel('dsh/usage');
    final platform = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    platform.setMockMethodCallHandler(usage, (_) async => {'versionName': '1.3.0', 'versionCode': 13});
    addTearDown(() => platform.setMockMethodCallHandler(usage, null));
    final http = FakeHttp();
    http.routes[feedUrl] = (_, _) => textResponse(jsonEncode(release()));
    final container = ProviderContainer(
      overrides: [
        operatingSystemProvider.overrideWithValue('ios'),
        pawIosUpdateFeedProvider.overrideWithValue(feed),
        updateHttpProvider.overrideWithValue(http),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(appUpdateProvider.notifier);
    await controller.ready;
    expect(container.read(appUpdateProvider).noticePage, isNull);
    expect(await controller.autoCheckIfDue(), isTrue);
    expect(container.read(appUpdateProvider).installable, isFalse);
    expect(container.read(appUpdateProvider).asset, isNull);
    expect(container.read(appUpdateProvider).noticePage, isNotNull);
    http.routes[feedUrl] = (_, _) => textResponse(jsonEncode(release(status: 'candidate')));
    expect(await controller.check(), UpdateCheckPhase.upToDate);
    expect(container.read(appUpdateProvider).noticePage, isNull);
    expect(http.urls, [feedUrl, feedUrl]);
  });
  for (final keepOffer in [true, false]) {
    testWidgets('only a user tap launches the still-current install URL: $keepOffer', (tester) async {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      final controller = _ReadyOffer(keepOffer);
      usePhoneSurface(tester);
      await tester.pumpWidget(
        goldenApp(
          home: const Scaffold(body: SingleChildScrollView(child: UpdateSheet())),
          brightness: Brightness.light,
          overrides: [
            localRuntimeProvider.overrideWith(
              () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
            ),
            settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
            appUpdateProvider.overrideWith(() => controller),
            pawIosUpdateFeedProvider.overrideWithValue(feed),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(controller.checks, 0);
      final button = find.text(lookupL10n(AppLocale.zhCN).pawIosUpdateInstall);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(controller.checks, 1);
      if (!keepOffer) {
        expect(calls, isEmpty);
        return;
      }
      expect(calls, hasLength(1));
      final target = Uri.parse((calls.single.arguments as Map)['url'] as String);
      expect(target.scheme, 'itms-services');
      expect(target.queryParameters['url'], 'https://private.example:9443/paw-ios/14/$digest/manifest.plist');
    });
  }
}
