import 'release.dart';
import 'version.dart';

const pawIosFeed = String.fromEnvironment('DSH_PAW_IOS_RELEASE_FEED');
const pawIosBundleId = 'com.zhangwei.dshgo.pawtest';
const pawIosTeamId = 'G7SD32B8B5';

Uri? pawIosReleaseFeed(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.path != '/paw-ios-release.json') {
    return null;
  }
  return uri;
}

ReleaseInfo? parsePawIosRelease(Object? data, Uri feed, AppVersion current) {
  if (data is! Map || data['schema'] != 1) {
    throw const FormatException('Invalid PAW iOS release feed');
  }
  if (data['state'] != 'ready') return null;
  final rawVersion = data['version'];
  final version = rawVersion is String ? AppVersion.tryParse(rawVersion) : null;
  final sha = normalizeSha256(data['ipa_sha256']);
  if (data['bundle_id'] != pawIosBundleId ||
      data['team_id'] != pawIosTeamId ||
      version == null ||
      version.toString() != rawVersion ||
      version.isPreRelease ||
      version.build == null ||
      version.build! <= 0 ||
      sha == null) {
    throw const FormatException('PAW iOS release identity mismatch');
  }
  if (current.build == null || version.build! <= current.build! || !version.isNewerThan(current)) return null;

  // The feed cannot choose a download origin or replace an immutable manifest.
  final manifest = feed.replace(path: '/paw-ios/${version.build}/$sha/manifest.plist');
  return ReleaseInfo(
    version: version,
    tag: 'v' + version.name,
    apks: const {},
    notes: data['notes'] is String ? data['notes'] as String : '',
    pageUrl: manifest,
  );
}

Uri pawIosInstallerUri(Uri manifest) => Uri(
  scheme: 'itms-services',
  host: '',
  queryParameters: {'action': 'download-manifest', 'url': manifest.toString()},
);
