// A private Goal test feed has no official fallback: the token only goes to
// same-origin /side/ files, and cached offers/check times are scoped per feed.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/update/checker.dart';
import 'package:dsh_app/update/downloader.dart';
import 'package:dsh_app/update/installer.dart';
import 'package:dsh_app/update/release.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:dsh_app/update/update_http.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

const _token = 'side-private-token';
const _feed = 'https://updates.example/side/update.json';
const _apkUrl = 'https://updates.example/side/dsh-go-test-2.2.0-goal.1-arm64.apk';
const _apkName = 'dsh-go-test-2.2.0-goal.1-arm64.apk';
final _bytes = utf8.encode('PK private Goal test 2.2.0-goal.1 arm64');

String _manifest({String version = '2.2.0-goal.1', String? url = _apkName, List<int>? bytes}) => jsonEncode({
  'schema': 1,
  'version': '$version+12211733',
  'tag': 'v$version',
  'notes': 'Goal update',
  'assets': {
    'arm64': {
      'name': _apkName,
      'url': ?url,
      'size': (bytes ?? _bytes).length,
      'sha256': sha256.convert(bytes ?? _bytes).toString(),
    },
  },
});

final _sources = buildUpdateSources(updateChannel: 'side', feed: _feed, channelToken: _token);
const _officialSources = UpdateSources(mirrors: [UpdateMirror.github]);

Route _guarded(Route inner) => (url, headers) {
  if (headers['authorization'] != 'Bearer $_token') return textResponse('Unauthorized', status: 401);
  return inner(url, headers);
};

void _expectPrivateOnly(FakeHttp http) {
  for (final (url, headers) in http.requests) {
    expect(url.scheme, 'https');
    expect(url.host, 'updates.example');
    expect(url.path.startsWith('/side/'), isTrue, reason: '$url');
    expect(headers['authorization'], 'Bearer $_token', reason: '$url');
  }
}

void main() {
  group('source configuration', () {
    test('validates an exclusive HTTPS /side/update.json, with an optional token', () {
      final withoutToken = buildUpdateSources(updateChannel: 'side', feed: _feed);
      expect(withoutToken.sideChannel!.headers, isEmpty);
      expect(withoutToken.sourceScope, 'side:$_feed');
      for (final bad in [
        '', 'http://updates.example/side/update.json', 'https://updates.example/run/update.json',
        'https://updates.example/side/other.json', 'https://updates.example/side/update.json?x=1',
        'https://updates.example/side/update.json#x', 'https://user:pass@updates.example/side/update.json',
      ]) {
        final invalid = buildUpdateSources(updateChannel: 'side', feed: bad, channelToken: _token);
        expect(invalid.sideChannel, isNull, reason: bad);
        expect(invalid.metadataEndpoints(), isEmpty, reason: bad);
        expect(invalid.downloadUrls([Uri.parse(_apkUrl)]), isEmpty, reason: bad);
        expect(invalid.sourceScope, 'side:invalid');
      }
      expect(_sources.downloadUrls([Uri.parse('https://updates.example/side/a\\..\\beta/x.apk')]).every((d) => d.url.path.startsWith('/side/')), isTrue);
      expect(_sources.sideChannel.toString(), isNot(contains(_token)));
      expect(_sources.metadataEndpoints().single.headers, {'authorization': 'Bearer $_token'});
    });

    test('only same-origin /side/ files are eligible and carry the token', () {
      expect(_sources.metadataEndpoints().single.url.toString(), _feed);
      expect(_sources.metadataEndpoints().map((e) => e.id), ['side']);
      expect(_sources.downloadUrls([
        Uri.parse(_apkUrl), Uri.parse('$_feed/SHA256SUMS'),
      ]).map((d) => d.headers), everyElement({'authorization': 'Bearer $_token'}));
      for (final bad in [
        'http://updates.example/side/x.apk', 'https://updates.example:8443/side/x.apk',
        'https://other.example/side/x.apk', 'https://updates.example/beta/x.apk',
        'https://updates.example/side/../beta/x.apk', 'https://updates.example/side/%2e%2e/beta/x.apk',
        'https://updates.example/side/%2e%2e/beta/x.apk',
        'https://updates.example/side/a%5c..%5cbeta/x.apk',
        'https://github.com/ccch1mneyyy/dsh-go/releases/download/v2.2.0/dsh-go-2.2.0-arm64.apk',
        'https://ghfast.top/https://github.com/x', 'https://dl.chimneys.ai/side/x.apk',
      ]) {
        expect(_sources.downloadUrls([Uri.parse(bad)]), isEmpty, reason: bad);
      }
    });

    test('ordinary builds keep their existing sources and token scoping', () {
      final beta = buildUpdateSources(channelToken: _token);
      expect(beta.sourceScope, isNull);
      expect(beta.sideChannel, isNull);
      expect(beta.metadataEndpoints().first.id, 'beta');
      expect(beta.metadataEndpoints().any((e) => e.id == 'side'), isFalse);
      expect(_officialSources.metadataEndpoints().map((e) => e.id), contains('api'));
      expect(_officialSources.sourceScope, isNull);
    });
  });

  group('metadata and files', () {
    test('the private manifest is the only metadata request and supplies relative asset URLs', () async {
      final http = FakeHttp({_feed: _guarded((_, _) => textResponse(_manifest()))});
      final result = await UpdateChecker(http: http, sources: _sources).check(preferred: 'api');
      final found = result as CheckFound;
      expect(found.endpoint.id, 'side');
      expect(found.release.version.toString(), '2.2.0-goal.1+12211733');
      expect(found.release.apks[ApkFlavor.arm64]!.url.toString(), _apkUrl);
      expect(found.release.apks.keys, [ApkFlavor.arm64]);
      expect(http.urls, [_feed]);
      _expectPrivateOnly(http);
    });

    test('missing, revoked, malformed or official manifests never fall back', () async {
      for (final route in <Route?>[null, (_, _) => textResponse('no', status: 404),
        (_, _) => textResponse('Unauthorized', status: 401), (_, _) => textResponse('not json')]) {
        final http = FakeHttp({_feed: ?route});
        expect(await UpdateChecker(http: http, sources: _sources).check(), isA<CheckFailed>());
        expect(http.urls, [_feed]);
        _expectPrivateOnly(http);
      }
    });

    test('an absolute URL pointing away from /side/ is rejected before download', () async {
      for (final bad in ['https://evil.example/side/x.apk', 'https://updates.example/beta/x.apk']) {
        final http = FakeHttp({_feed: _guarded((_, _) => textResponse(_manifest(url: bad)))});
        final found = await UpdateChecker(http: http, sources: _sources).check() as CheckFound;
        expect(_sources.downloadUrls([found.release.apks[ApkFlavor.arm64]!.url]), isEmpty);
      }
    });

    test('download resumes with the same private authorization and rejects a wrong digest', () async {
      final dir = Directory.systemTemp.createTempSync('dsh_side_download');
      addTearDown(() => dir.deleteSync(recursive: true));
      var calls = 0;
      final full = fileRoute(_bytes);
      final dropping = fileRoute(_bytes, dropAfter: 12);
      final http = FakeHttp({_apkUrl: _guarded((url, headers) => calls++ == 0 ? dropping(url, headers) : full(url, headers))});
      final urls = _sources.downloadUrls([Uri.parse(_apkUrl)]);
      final done = await ApkDownloader(http: http, directory: dir).download(
        fileName: _apkName, sha256: sha256.convert(_bytes).toString(), urls: urls, expectedSize: _bytes.length,
      );
      expect(done, isA<DownloadDone>());
      expect(await (done as DownloadDone).file.readAsBytes(), _bytes);
      expect(http.requests.last.$2['range'], 'bytes=12-');
      _expectPrivateOnly(http);
      final rejected = await ApkDownloader(http: http, directory: dir).download(
        fileName: 'bad.apk', sha256: '0' * 64, urls: urls, expectedSize: _bytes.length,
      );
      expect(rejected, isA<DownloadFailed>());
      expect((rejected as DownloadFailed).failure, DownloadFailure.checksum);
    });
  });

  group('real loopback HTTP', () {
    late HttpServer server;
    late List<HttpRequest> requests;

    setUp(() async {
      requests = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requests.add(request);
        final p = request.uri.path;
        if (p == '/side/update.json') {
          request.response.headers.set(HttpHeaders.locationHeader, '/side/elsewhere.json');
          request.response.statusCode = HttpStatus.found;
        } else if (p == '/side/elsewhere.json') {
          request.response.write(_manifest());
        } else if (p == '/side/file.apk') {
          request.response.headers.set(HttpHeaders.locationHeader, '/outside.apk');
          request.response.statusCode = HttpStatus.found;
        } else if (p == '/outside.apk') {
          request.response.add(_bytes);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    UpdateSources sources() {
      final feed = 'http://127.0.0.1:${server.port}/side/update.json';
      return buildUpdateSources(updateChannel: 'side', feed: feed, channelToken: _token);
    }

    test('a redirected private feed or download is not followed and sends no token', () async {
      final side = sources();
      expect(side.metadataEndpoints().single.url.scheme, 'http');
      final container = ProviderContainer(overrides: [updateSourcesProvider.overrideWithValue(side)]);
      addTearDown(container.dispose);
      final http = container.read(updateHttpProvider);
      final dir = Directory.systemTemp.createTempSync('dsh_side_loopback');
      addTearDown(() => dir.deleteSync(recursive: true));
      final check = await UpdateChecker(http: http, sources: side).check() as CheckFailed;
      expect(check.attempts.single.$1, 'side');
      expect(check.attempts.single.$2, CheckFailure.badResponse);
      final apk = Uri.parse('http://127.0.0.1:${server.port}/side/file.apk');
      final downloaded = await ApkDownloader(http: http, directory: dir)
        .download(fileName: 'a.apk', sha256: sha256.convert(_bytes).toString(), urls: side.downloadUrls([apk]), expectedSize: _bytes.length);
      expect(downloaded, isA<DownloadFailed>());
      expect(requests.map((r) => r.uri.path), ['/side/update.json', '/side/file.apk']);
      expect(requests.every((r) => r.headers.value(HttpHeaders.authorizationHeader) == 'Bearer $_token'), isTrue);
    });

    test('ordinary update HTTP still follows redirects while the side provider does not', () async {
      final ordinary = ProviderContainer(overrides: [updateSourcesProvider.overrideWithValue(_officialSources)]);
      addTearDown(ordinary.dispose);
      expect((ordinary.read(updateHttpProvider) as IoUpdateHttp).followRedirects, isTrue);
      final followed = await IoUpdateHttp().get(Uri.parse('http://127.0.0.1:${server.port}/side/update.json'));
      expect(followed.status, HttpStatus.ok);
      expect(await followed.text(), _manifest());
      expect(requests.map((r) => r.uri.path), ['/side/update.json', '/side/elsewhere.json']);
      expect(requests.every((r) => r.headers.value(HttpHeaders.authorizationHeader) == null), isTrue);
    });
  });

  group('app controller', () {
    late Directory dir;
    late FakeHttp http;
    late FakeInstaller installer;
    late DateTime now;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('dsh_side_state');
      http = FakeHttp({
        _feed: _guarded((_, _) => textResponse(_manifest())),
        _apkUrl: _guarded(fileRoute(_bytes)),
      });
      installer = FakeInstaller();
      now = DateTime(2026, 12, 21, 18);
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(() => dir.deleteSync(recursive: true));

    ProviderContainer container({UpdateSources? sources, FakeInstaller? native}) {
      final c = ProviderContainer(overrides: [
        updateHttpProvider.overrideWithValue(http),
        updateInstallerProvider.overrideWithValue(native ?? installer),
        updateSourcesProvider.overrideWithValue(sources ?? _sources),
        updateClockProvider.overrideWithValue(() => now),
        updateFlavorNameProvider.overrideWithValue('arm64'),
        updateDirectoryProvider.overrideWithValue(() async => dir),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    Future<AppUpdateController> ready(ProviderContainer c) async {
      final controller = c.read(appUpdateProvider.notifier);
      await controller.ready;
      return controller;
    }

    test('automatic check, download and install stay on the private feed', () async {
      final c = container();
      final controller = await ready(c);
      expect(await controller.autoCheckIfDue(), isTrue);
      expect(c.read(appUpdateProvider).latest!.version.toString(), '2.2.0-goal.1+12211733');
      await controller.startDownload();
      expect(c.read(appUpdateProvider).task, UpdateTaskPhase.ready);
      expect(c.read(appUpdateProvider).source, 'updates.example');
      await controller.install();
      expect(installer.calls, containsAllInOrder(['inspect', 'install']));
      expect(http.urls, [_feed, _apkUrl]);
      _expectPrivateOnly(http);
    });

    test('a cached offer re-downloads with the private token; no official request', () async {
      final first = container();
      final original = await ready(first);
      await original.check();
      http.requests.clear();
      final second = container();
      final again = await ready(second);
      expect(second.read(appUpdateProvider).hasUpdate, isTrue);
      await again.startDownload();
      expect(second.read(appUpdateProvider).task, UpdateTaskPhase.ready);
      expect(http.urls, [_apkUrl]);
      _expectPrivateOnly(http);
    });

    test('a private offer or skipped version cannot affect an ordinary build', () async {
      final private = container();
      final first = await ready(private);
      await first.check();
      await first.skipLatest();
      final ordinaryHttp = FakeHttp({
        'https://github.com/ccch1mneyyy/dsh-go/releases/latest/download/update.json': (_, _) => textResponse(_manifest(version: '2.1.0')),
      });
      final ordinary = ProviderContainer(overrides: [
        updateHttpProvider.overrideWithValue(ordinaryHttp),
        updateInstallerProvider.overrideWithValue(installer),
        updateSourcesProvider.overrideWithValue(_officialSources),
        updateClockProvider.overrideWithValue(() => now),
        updateFlavorNameProvider.overrideWithValue('arm64'),
        updateDirectoryProvider.overrideWithValue(() async => dir),
      ]);
      addTearDown(ordinary.dispose);
      final other = await ready(ordinary);
      expect(ordinary.read(appUpdateProvider).latest, isNull);
      expect(ordinary.read(appUpdateProvider).skippedVersion, isNull);
      expect(await other.autoCheckIfDue(), isTrue);
      expect(ordinaryHttp.requests.every((r) => r.$2['authorization'] == null), isTrue);
      expect(ordinary.read(appUpdateProvider).latest, isNotNull);
      expect(ordinaryHttp.urls, contains('https://github.com/ccch1mneyyy/dsh-go/releases/latest/download/update.json'));
    });

    test('a first-install metadata-only build checks the private feed but cannot download or install', () async {
      final sources = UpdateSources(sideChannel: _sources.sideChannel, sourceScope: _sources.sourceScope, metadataOnly: true);
      expect(sources.metadataEndpoints().single.id, 'side');
      expect(sources.downloadUrls([Uri.parse(_apkUrl)]), isEmpty);
      final c = container(sources: sources);
      final controller = await ready(c);
      await controller.check();
      expect(c.read(appUpdateProvider).latest, isNotNull);
      expect(http.urls, [_feed]);
      await controller.startDownload();
      expect(c.read(appUpdateProvider).task, UpdateTaskPhase.idle);
      expect(installer.calls, isEmpty);
      expect(http.urls, [_feed]);
    });

    test('an invalid side feed never checks, downloads or falls back', () async {
      final sources = buildUpdateSources(updateChannel: 'side', feed: 'https://updates.example/other/update.json', channelToken: _token);
      final c = container(sources: sources);
      final controller = await ready(c);
      await controller.check();
      expect(c.read(appUpdateProvider).check, UpdateCheckPhase.unavailable);
      expect(c.read(appUpdateProvider).hasUpdate, isFalse);
      await controller.startDownload();
      expect(http.requests, isEmpty);
      expect(sources.downloadUrls([Uri.parse(_apkUrl)]), isEmpty);
    });

    test('same-package and signature gates still reject a foreign APK', () async {
      for (final inspection in const [
        ApkInspection(valid: true, packageName: 'io.github.ccch1mneyyy.dsh_app', samePackage: false, signatureMatches: true),
        ApkInspection(valid: true, packageName: 'io.github.ccch1mneyyy.dsh_app.test', signatureMatches: false),
      ]) {
        installer = FakeInstaller(inspection: inspection);
        final c = container();
        final controller = await ready(c);
        await controller.check();
        await controller.startDownload();
        await controller.install();
        expect(c.read(appUpdateProvider).problem, inspection.samePackage ? UpdateProblem.signature : UpdateProblem.notDsh);
        expect(installer.calls, isNot(contains('install')));
      }
    });
  });

group('public GitHub fork release', () {
  const repo = githubSideRepo;
  const asset = 'dsh-go-test-2.2.0-goal.1-arm64.apk';
  final githubSources = buildUpdateSources(updateChannel: 'side', feed: githubSideFeed);
  Uri assetAt(String tag, [String file = asset]) => Uri.parse('https://github.com/$repo/releases/download/$tag/$file');
  final manifest = jsonEncode({
    'schema': 1, 'version': '2.2.0-goal.1+12211733', 'tag': 'v2.2.0-goal.1',
    'assets': {'arm64': {
      'name': asset, 'url': assetAt('v2.2.0-goal.1').toString(),
      'size': _bytes.length, 'sha256': sha256.convert(_bytes).toString(),
    }},
  });

  test('canonical feed has no token, follows GitHub redirects and stays exclusive', () {
    final side = githubSources.sideChannel!;
    expect(side.manifest.toString(), 'https://github.com/passingby000/dsh-Go/releases/latest/download/update.json');
    expect(side.followRedirects, isTrue);
    final endpoints = githubSources.metadataEndpoints(preferred: 'api');
    expect(endpoints.map((e) => e.id), ['side']);
    expect(endpoints.single.headers, isEmpty);
    expect(githubSources.sourceScope, startsWith('side:https://github.com/'));
    expect(githubSources.downloadUrls([assetAt('v2.2.0-goal.1')]).single.headers, isEmpty);
    final c = ProviderContainer(overrides: [updateSourcesProvider.overrideWithValue(githubSources)]);
    addTearDown(c.dispose);
    expect((c.read(updateHttpProvider) as IoUpdateHttp).followRedirects, isTrue);
    for (final bad in [
      '$githubSideFeed?x=1', '$githubSideFeed#x', 'http://github.com$githubSideFeedPath',
      'https://github.com:8443$githubSideFeedPath', 'https://user@github.com$githubSideFeedPath',
      'https://github.com/passingby000/dsh-Go/releases/tag/v2.2.0-goal.1',
      'https://github.com/passingby000/dsh-go$githubSideFeedPath',
      'https://github.com/passingby000/dsh-Go/release/latest/download/update.json',
    ]) {
      expect(SideUpdateChannel.tryCreate(feed: bad), isNull, reason: bad);
    }
    expect(SideUpdateChannel.tryCreate(feed: githubSideFeed, token: _token), isNull);
    expect(SideUpdateChannel.tryCreate(feed: 'https://github.com/other/dsh-Go/side/update.json', token: _token), isNull);
  });

  test('only fork release asset paths are eligible: no official, mirror, tag traversal or query', () {
    expect(githubSources.downloadUrls([
      assetAt('v2.2.0-goal.1'), assetAt('v2.2.0-goal.1', 'SHA256SUMS'),
    ]).map((d) => d.url), [assetAt('v2.2.0-goal.1'), assetAt('v2.2.0-goal.1', 'SHA256SUMS')]);
    final assetUrl = assetAt('v2.2.0-goal.1').toString();
    final assetPath = assetAt('v2.2.0-goal.1').path;
    for (final bad in [
      'https://github.com/ccch1mneyyy/dsh-go/releases/download/v2.2.0/dsh-go-2.2.0-arm64.apk',
      '$assetUrl?token=x', '$assetUrl#x',
      'http://github.com$assetPath', 'https://github.com:8443$assetPath',
      'https://ghfast.top/https://github.com/passingby000/dsh-Go/releases/download/v1/a.apk',
      'https://github.com/passingby000/dsh-Go/releases/download/.%2e/update.json',
      'https://github.com/passingby000/dsh-Go/releases/download/v1/..',
      'https://github.com/passingby000/dsh-Go/releases/download//a.apk',
      'https://github.com/passingby000/dsh-Go/releases/latest/download/extra/a.apk',
      'https://github.com/passingby000/dsh-Go/releases/tag/v1',
    ]) {
      expect(githubSources.downloadUrls([Uri.parse(bad)]), isEmpty, reason: bad);
    }
  });

  test('automatic check, download and install follow only the fork release', () async {
    final dir = Directory.systemTemp.createTempSync('dsh_github_side');
    addTearDown(() => dir.deleteSync(recursive: true));
    final apk = assetAt('v2.2.0-goal.1');
    final http = FakeHttp({githubSideFeed: (_, _) => textResponse(manifest), apk.toString(): fileRoute(_bytes)});
    final installer = FakeInstaller();
    final c = ProviderContainer(overrides: [
      updateHttpProvider.overrideWithValue(http),
      updateInstallerProvider.overrideWithValue(installer),
      updateSourcesProvider.overrideWithValue(githubSources),
      updateClockProvider.overrideWithValue(() => DateTime(2026, 12, 21, 19)),
      updateFlavorNameProvider.overrideWithValue('arm64'),
      updateDirectoryProvider.overrideWithValue(() async => dir),
    ]);
    addTearDown(c.dispose);
    SharedPreferences.setMockInitialValues({});
    final controller = c.read(appUpdateProvider.notifier);
    await controller.ready;
    expect(await controller.autoCheckIfDue(), isTrue);
    await controller.startDownload();
    expect(c.read(appUpdateProvider).task, UpdateTaskPhase.ready);
    await controller.install();
    expect(installer.calls, containsAllInOrder(['inspect', 'install']));
    expect(http.urls, [githubSideFeed, apk.toString()]);
    expect(http.requests.every((r) => r.$2['authorization'] == null), isTrue);
  });

  test('invalid or unavailable public feed does not fall back', () async {
    final invalid = buildUpdateSources(updateChannel: 'side', feed: 'https://example.org/side/update.json');
    expect(invalid.metadataEndpoints().single.url, Uri.parse('https://example.org/side/update.json'));
    final invalidGithub = buildUpdateSources(updateChannel: 'side', feed: githubSideFeed, channelToken: _token);
    expect(invalidGithub.metadataEndpoints(), isEmpty);
    expect(invalidGithub.downloadUrls([assetAt('v2.2.0-goal.1')]), isEmpty);
    for (final route in <Route?>[null, (_, _) => textResponse('no', status: 404), (_, _) => textResponse('not json')]) {
      final http = FakeHttp({githubSideFeed: ?route});
      expect(await UpdateChecker(http: http, sources: githubSources).check(), isA<CheckFailed>());
      expect(http.urls, [githubSideFeed]);
    }
  });
});
}
