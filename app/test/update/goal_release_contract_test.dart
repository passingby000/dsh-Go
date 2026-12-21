// The published Goal release is the updater's input, not a hand-written fixture.
// The first test pins the real manifest; controller tests replace only its
// digest/size so small synthetic bytes can pass the download gate.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/state/update_state.dart';
import 'package:dsh_app/update/checker.dart';
import 'package:dsh_app/update/installer.dart';
import 'package:dsh_app/update/release.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

const _goal2 = InstalledApp(versionName: '2.2.0-goal.2', versionCode: 12211920, abi: 'arm64', freeBytes: 8 << 30);
const _goal3 = InstalledApp(versionName: '2.2.0-goal.3', versionCode: 12212008, abi: 'arm64', freeBytes: 8 << 30);
const _goal3Apk = 'dsh-go-test-2.2.0-goal.3-arm64.apk';
final _bytes = utf8.encode('PK Goal test updater contract');
final _goal3Sources = buildUpdateSources(updateChannel: 'side', feed: githubSideFeed);

String _goal3ManifestForSyntheticApk() {
  final manifest = jsonDecode(fixture('goal_3_update.json')) as Map<String, dynamic>;
  final arm64 = manifest['assets']['arm64'] as Map<String, dynamic>;
  arm64['sha256'] = sha256.convert(_bytes).toString();
  arm64['size'] = _bytes.length;
  return jsonEncode(manifest);
}

void main() {
  test('the real goal.3 manifest yields its tagged fork asset and digest', () async {
    final published = fixture('goal_3_update.json');
    final parsed = parseUpdateManifest(jsonDecode(published));
    expect(parsed.version.toString(), '2.2.0-goal.3+12212008');
    expect(parsed.tag, 'v2.2.0-goal.3');
    final arm64 = parsed.apks[ApkFlavor.arm64]!;
    expect(arm64.name, _goal3Apk);
    expect(arm64.size, 287296274);
    expect(arm64.sha256, '86eb9030826e4390e4385758ec3edc0af79bd8a31d2fc2e49a41c26597b97968');
    final expectedUrl = 'https://github.com/passingby000/dsh-Go/releases/download/v2.2.0-goal.3/$_goal3Apk';
    expect(arm64.url.toString(), expectedUrl);
    expect(_goal3Sources.downloadUrls([arm64.url]).single.url.toString(), expectedUrl);
    final http = FakeHttp({githubSideFeed: (_, _) => textResponse(published)});
    final found = await UpdateChecker(http: http, sources: _goal3Sources).check() as CheckFound;
    expect(found.release.version.toString(), parsed.version.toString());
    expect(found.release.apks[ApkFlavor.arm64]!.sha256, arm64.sha256);
    expect(http.urls, [githubSideFeed]);
    expect(http.requests.single.$2.containsKey('authorization'), isFalse);
  });

  group('installed version transition against the published release', () {
    late Directory dir;
    late FakeHttp http;
    late FakeInstaller installer;
    late String manifest;
    late Uri apkUrl;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      dir = Directory.systemTemp.createTempSync('dsh_goal_release');
      manifest = _goal3ManifestForSyntheticApk();
      apkUrl = Uri.parse((jsonDecode(manifest)['assets']['arm64'] as Map<String, dynamic>)['url'] as String);
      http = FakeHttp({githubSideFeed: (_, _) => textResponse(manifest), apkUrl.toString(): fileRoute(_bytes)});
      installer = FakeInstaller(app: _goal2, inspection: const ApkInspection(
        valid: true, packageName: 'io.github.ccch1mneyyy.dsh_app.test',
        versionName: '2.2.0-goal.3', versionCode: 12212008, signatureMatches: true,
      ));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    ProviderContainer container() {
      final c = ProviderContainer(overrides: [
        updateHttpProvider.overrideWithValue(http),
        updateInstallerProvider.overrideWithValue(installer),
        updateSourcesProvider.overrideWithValue(_goal3Sources),
        updateClockProvider.overrideWithValue(() => DateTime(2026, 12, 21, 21)),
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

    test('goal.2 checks, downloads and hands goal.3 to the same-package installer', () async {
      final c = container();
      final controller = await ready(c);
      expect(c.read(appUpdateProvider).current.toString(), '2.2.0-goal.2+12211920');
      expect(await controller.autoCheckIfDue(), isTrue);
      expect(c.read(appUpdateProvider).latest!.version.toString(), '2.2.0-goal.3+12212008');
      expect(c.read(appUpdateProvider).asset!.name, _goal3Apk);
      await controller.startDownload();
      expect(c.read(appUpdateProvider).task, UpdateTaskPhase.ready);
      final downloaded = File('${dir.path}/$_goal3Apk');
      expect(await downloaded.readAsBytes(), _bytes);
      await controller.install();
      expect(installer.calls, containsAllInOrder(['inspect', 'install']));
      expect(installer.installed.single, downloaded.path);
      expect(c.read(appUpdateProvider).problem, isNull);
      expect(http.urls, [githubSideFeed, apkUrl.toString()]);
      expect(http.requests.every((r) => r.$2['authorization'] == null), isTrue);
    });

    test('an already installed goal.3 sees no offer and makes no download request', () async {
      installer.app = _goal3;
      final c = container();
      final controller = await ready(c);
      await controller.check();
      expect(c.read(appUpdateProvider).check, UpdateCheckPhase.upToDate);
      expect(c.read(appUpdateProvider).latest, isNull);
      await controller.startDownload();
      expect(http.urls, [githubSideFeed]);
      expect(installer.calls, isEmpty);
    });

    test('an APK reporting the old goal.2 version is not handed to the installer', () async {
      installer.inspection = const ApkInspection(
        valid: true, packageName: 'io.github.ccch1mneyyy.dsh_app.test',
        versionName: '2.2.0-goal.2', versionCode: 12211920, signatureMatches: true,
      );
      final c = container();
      final controller = await ready(c);
      await controller.check();
      await controller.startDownload();
      await controller.install();
      expect(c.read(appUpdateProvider).problem, UpdateProblem.checksum);
      expect(installer.calls, isNot(contains('install')));
      expect(installer.calls, contains('inspect'));
      expect(installer.installed, isEmpty);
    });
  });
}
