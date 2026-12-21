/// Where in-app updates come from. Everything network-facing about updates is
/// configured here; the conventions and trade-offs are in `docs/release.md`.
///
/// Checks compare our own release feed and GitHub's manifest. Beta builds
/// also compare their channel ([UpdateChannel], `go.chimneys.ai/beta/update.json`).
/// The GitHub API backs up its manifest; public accelerators are a last resort.
///
/// Build-time overrides (no code change needed):
/// - `--dart-define=DSH_UPDATE_CHANNEL=run` locks the build to the public
///   preview track (`dl.chimneys.ai/run/update.json`, no GitHub or mirrors);
/// - `--dart-define=DSH_UPDATE_CHANNEL=side` with
///   `--dart-define=DSH_UPDATE_FEED=https://updates.example/side/update.json`
///   locks a Goal test build to its private side feed (no GitHub, mirrors or
///   beta); `DSH_SIDE_CHANNEL_TOKEN` optionally authenticates that feed;
/// - `--dart-define=DSH_BETA_CHANNEL_ORIGIN=https://example.com` moves the beta
///   channel;
/// - `--dart-define=DSH_UPDATE_MIRROR=https://example.com` moves the copy of
///   the release files (empty string = none);
/// - `--dart-define=DSH_UPDATE_FEED=https://example.com/dsh/update.json`
///   asks another manifest in place of the copy's (empty string = none);
/// - `--dart-define=DSH_UPDATE_MIRRORS=https://a.example/,https://b.example/`
///   replaces the public GitHub accelerator list (empty string = none).
library;

/// GitHub repository the releases live in.
const updateRepo = 'ccch1mneyyy/dsh-go';

/// `releases/latest` of the REST API: tag, notes, assets with sizes and
/// SHA-256 digests. Unauthenticated: 60 requests per hour per IP.
final githubLatestApi = Uri.parse('https://api.github.com/repos/$updateRepo/releases/latest');

/// The latest release's page, for "open in browser".
final githubReleasesPage = Uri.parse('https://github.com/$updateRepo/releases/latest');

/// A file attached to the latest release. github.com redirects to the asset
/// CDN; not rate limited like the API and reachable through download mirrors.
Uri githubLatestAsset(String name) => Uri.parse('https://github.com/$updateRepo/releases/latest/download/$name');

/// A file attached to the release tagged [tag].
Uri githubReleaseAsset(String tag, String name) =>
    Uri.parse('https://github.com/$updateRepo/releases/download/$tag/$name');

/// The share host (services/share-worker). It serves the beta channel under
/// `/beta/`; public files come from [updateDownloadOrigin].
const updateMirrorOrigin = 'https://go.chimneys.ai';

/// Our public copy of the release files (an R2 bucket): `/update.json`, the
/// latest public manifest with absolute asset URLs, and
/// `/download/<version>/<file>` for every file of every release.
const updateDownloadOrigin = 'https://dl.chimneys.ai';

/// Standalone preview track (`DSH Run`, package `...dsh_app.run`): serves its
/// own manifest at `/run/update.json` and files under `/run/<version>/`.
const runUpdateChannel = 'run';
const runUpdateFeedPath = '/run/$updateManifestName';

/// Goal test track (package `...dsh_app.test`): only its own feed, never the
/// official release. A private host serves `/side/update.json` with an optional
/// bearer token; the public fork uses its latest GitHub Release.
const sideUpdateChannel = 'side';
const sideUpdateFeedPath = '/side/$updateManifestName';
const githubSideRepo = 'passingby000/dsh-Go';
const githubSideFeedPath = '/$githubSideRepo/releases/latest/download/$updateManifestName';
const githubSideFeed = 'https://github.com$githubSideFeedPath';

/// The beta channel: `<origin>/beta/update.json` and `<origin>/beta/<version>/<file>`,
/// both behind `Authorization: Bearer <token>`. The token is compiled into beta
/// builds; it only ever goes to [origin] over HTTPS, under `/beta/` (dart:io
/// also drops it on a redirect to another origin).
class UpdateChannel {
  UpdateChannel._(this.origin, this.token);

  /// Null when [token] is empty or [origin] isn't an HTTPS origin (plain HTTP
  /// only for a loopback test server).
  static UpdateChannel? tryCreate({required String token, String origin = updateMirrorOrigin}) {
    final t = token.trim();
    final uri = Uri.tryParse(origin.trim().replaceFirst(RegExp(r'/+$'), ''));
    if (t.isEmpty || uri == null || uri.host.isEmpty || (uri.path.isNotEmpty && uri.path != '/')) return null;
    final loopback = uri.host == 'localhost' || uri.host == '127.0.0.1';
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && loopback)) return null;
    return UpdateChannel._(uri.replace(path: ''), t);
  }

  final Uri origin;
  final String token;

  static const endpointId = 'beta';

  Uri get manifest => origin.replace(path: '/beta/$updateManifestName');

  /// Whether [url] is one of the channel's files, i.e. may carry the token.
  bool covers(Uri url) =>
      url.scheme == origin.scheme &&
      url.host == origin.host &&
      url.port == origin.port &&
      url.path.startsWith('/beta/') &&
      !url.path.contains('/../');

  Map<String, String> get headers => {'authorization': 'Bearer $token'};

  @override
  String toString() => 'UpdateChannel <$origin>';
}

/// The Goal test feed. It has no fallback to official sources: a missing or
/// invalid feed leaves the build with no metadata endpoints. A private host
/// accepts only its `/side/` files and a token, and refuses redirects. The
/// public fork accepts only its GitHub Release assets, has no token, and
/// follows GitHub's anonymous download redirect to its asset CDN.
class SideUpdateChannel {
  SideUpdateChannel._(this.origin, this.token, {this.isGithubRelease = false});

  static const endpointId = 'side';

  static SideUpdateChannel? tryCreate({required String feed, String token = ''}) {
    final uri = Uri.tryParse(feed.trim());
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment || uri.hasAuthority && uri.host.contains('%')) return null;
    final t = token.trim();
    if (uri.scheme == 'https' && uri.host == 'github.com' && !uri.hasPort && uri.path == githubSideFeedPath) {
      if (t.isNotEmpty) return null;
      return SideUpdateChannel._(uri.replace(path: ''), t, isGithubRelease: true);
    }
    if (uri.host.toLowerCase() == 'github.com' || uri.path != sideUpdateFeedPath) return null;
    final loopback = uri.host == 'localhost' || uri.host == '127.0.0.1';
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && loopback)) return null;
    return SideUpdateChannel._(uri.replace(path: ''), t);
  }

  final Uri origin;
  final String token;

  final bool isGithubRelease;

  /// Only the anonymous GitHub Release feed follows the asset redirect.
  bool get followRedirects => isGithubRelease;

  Uri get manifest => isGithubRelease ? Uri.parse(githubSideFeed) : origin.replace(path: sideUpdateFeedPath);

  bool covers(Uri url) {
    if (url.scheme != origin.scheme || url.host != origin.host || url.port != origin.port || url.userInfo.isNotEmpty || url.hasQuery || url.hasFragment) {
      return false;
    }
    if (url.path.contains('\\') || url.path.contains('%') || url.host.contains('%')) return false;
    if (url.pathSegments.any((segment) => segment.isEmpty || segment == '.' || segment == '..')) return false;
    if (isGithubRelease) {
      final repo = githubSideRepo.split('/');
      final s = url.pathSegments;
      return s.length == 6 && s[0] == repo[0] && s[1] == repo[1] && s[2] == 'releases' &&
          ((s[3] == 'latest' && s[4] == 'download') || (s[3] == 'download' && s[4].isNotEmpty));
    }
    return url.path.startsWith('/side/');
  }

  Map<String, String> get headers => token.isEmpty ? const {} : {'authorization': 'Bearer $token'};

  @override
  String toString() => 'SideUpdateChannel <$origin>';
}

/// A way to reach github.com release files. [prefix] null is GitHub itself;
/// otherwise a "prefix + full URL" accelerator (`https://ghfast.top/https://github.com/…`).
/// With [releases] it is a copy of the release files instead:
/// `…/releases/download/v<version>/<file>` → `<releases><version>/<file>`.
class UpdateMirror {
  const UpdateMirror({required this.id, required this.label, this.prefix, this.releases});

  final String id;

  /// Shown under the download progress ("经由 ghfast.top").
  final String label;
  final String? prefix;

  /// Base URL of a self-hosted copy of tagged release files, ending in `/`.
  final String? releases;

  static const github = UpdateMirror(id: 'github', label: 'GitHub');

  /// The app's own mirror at [origin] (default [updateDownloadOrigin]).
  static UpdateMirror selfHosted([String origin = updateDownloadOrigin]) {
    final base = origin.endsWith('/') ? origin.substring(0, origin.length - 1) : origin;
    return UpdateMirror(id: 'dshgo', label: Uri.tryParse(base)?.host ?? base, releases: '$base/download/');
  }

  /// Rewrites a github.com URL to go through this mirror. URLs on other hosts
  /// (a self-hosted CDN) are not touched: the result is null. A copy of the
  /// release files only has tagged releases' files (not `releases/latest`).
  Uri? rewrite(Uri url) {
    if (url.host != 'github.com') return null;
    if (releases case final base?) {
      final segments = url.pathSegments;
      final repo = updateRepo.split('/');
      final tagged =
          segments.length == 6 &&
          segments[0] == repo[0] &&
          segments[1] == repo[1] &&
          segments[2] == 'releases' &&
          segments[3] == 'download' &&
          segments[4].startsWith('v') &&
          segments[4].length > 1;
      if (!tagged) return null;
      return Uri.parse('$base${Uri.encodeComponent(segments[4].substring(1))}/${Uri.encodeComponent(segments[5])}');
    }
    if (prefix == null) return url;
    return Uri.parse('$prefix$url');
  }
}

/// Public GitHub accelerators, tried in order after our copy and GitHub
/// itself. They come and go (domains change every few months, and some answer
/// 403 to whole networks); everything they serve is checked against the
/// release's SHA-256 and, at install time, against the installed app's
/// signing key.
const publicMirrors = [
  UpdateMirror(id: 'ghfast', label: 'ghfast.top', prefix: 'https://ghfast.top/'),
  UpdateMirror(id: 'gh-proxy', label: 'gh-proxy.com', prefix: 'https://gh-proxy.com/'),
];

const _unset = '\u0000';
const _mirrorDefine = String.fromEnvironment('DSH_UPDATE_MIRROR', defaultValue: updateDownloadOrigin);
const _feedDefine = String.fromEnvironment('DSH_UPDATE_FEED', defaultValue: _unset);
const _mirrorsDefine = String.fromEnvironment('DSH_UPDATE_MIRRORS', defaultValue: _unset);
const _channelDefine = String.fromEnvironment('DSH_UPDATE_CHANNEL');
const _betaTokenDefine = String.fromEnvironment('DSH_BETA_CHANNEL_TOKEN');
const _betaOriginDefine = String.fromEnvironment('DSH_BETA_CHANNEL_ORIGIN', defaultValue: updateMirrorOrigin);
const _sideTokenDefine = String.fromEnvironment('DSH_SIDE_CHANNEL_TOKEN');
const _sideMetadataOnly = bool.fromEnvironment('DSH_SIDE_METADATA_ONLY');

/// Whether this build is pinned to the standalone `DSH Run` preview track.
bool get isRunUpdateChannel => _channelDefine.trim().toLowerCase() == runUpdateChannel;

/// Whether this build is pinned to the private Goal test feed.
bool get isSideUpdateChannel => _channelDefine.trim().toLowerCase() == sideUpdateChannel;

/// The configuration the app ships with (see the library comment for overrides).
UpdateSources defaultUpdateSources() => buildUpdateSources(
  mirror: _mirrorDefine,
  feed: _feedDefine == _unset ? null : _feedDefine,
  accelerators: _mirrorsDefine == _unset ? null : _mirrorsDefine,
  updateChannel: _channelDefine,
  channelToken: isSideUpdateChannel ? _sideTokenDefine : _betaTokenDefine,
  channelOrigin: _betaOriginDefine,
);

/// [defaultUpdateSources] from the defines' values: [mirror] is the origin of
/// a copy of the release files ('' = none); [feed] another manifest to ask
/// (null = the mirror's, '' = none); [accelerators] a comma list replacing
/// [publicMirrors] (null = keep them); [updateChannel] `'run'` pins updates
/// strictly to `<mirror>/run/update.json` (no GitHub, no mirrors, no beta
/// token); `'side'` locks it to the private [feed] under `/side/` (optional
/// [channelToken], never an official fallback); otherwise [channelToken] turns
/// on the beta channel at [channelOrigin] ('' = off).
UpdateSources buildUpdateSources({
  String mirror = updateDownloadOrigin,
  String? feed,
  String? accelerators,
  String updateChannel = '',
  String channelToken = '',
  String channelOrigin = updateMirrorOrigin,
}) {
  final origin = mirror.trim().replaceFirst(RegExp(r'/+$'), '');
  final channelName = updateChannel.trim().toLowerCase();
  if (channelName == sideUpdateChannel) {
    final side = SideUpdateChannel.tryCreate(feed: feed ?? '', token: channelToken);
    return UpdateSources(
      sideChannel: side,
      feed: null,
      useGithubApi: false,
      mirrors: const [],
      sourceScope: 'side:${side?.manifest ?? 'invalid'}',
      metadataOnly: _sideMetadataOnly,
    );
  }
  if (channelName == runUpdateChannel) {
    final runFeedUrl = feed ?? (origin.isEmpty ? '' : '$origin$runUpdateFeedPath');
    return UpdateSources(
      channel: null,
      feed: runFeedUrl.isEmpty ? null : Uri.tryParse(runFeedUrl),
      useGithubApi: false,
      mirrors: const [],
    );
  }
  final own = origin.isEmpty ? null : UpdateMirror.selfHosted(origin);
  final public = accelerators == null
      ? publicMirrors
      : [
          for (final (i, prefix) in accelerators.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).indexed)
            UpdateMirror(id: 'custom$i', label: Uri.tryParse(prefix)?.host ?? prefix, prefix: prefix),
        ];
  final feedUrl = feed ?? (origin.isEmpty ? '' : '$origin/$updateManifestName');
  return UpdateSources(
    channel: UpdateChannel.tryCreate(token: channelToken, origin: channelOrigin),
    feed: feedUrl.isEmpty ? null : Uri.tryParse(feedUrl),
    mirrors: [?own, UpdateMirror.github, ...public],
  );
}

/// How a metadata endpoint answers.
enum EndpointKind {
  /// GitHub REST `releases/latest` JSON.
  githubApi,

  /// An `update.json` manifest (release asset or self-hosted feed).
  manifest,
}

/// One place to ask "what is the latest release?".
class UpdateEndpoint {
  const UpdateEndpoint({
    required this.id,
    required this.kind,
    required this.url,
    required this.mirrorId,
    this.headers = const {},
  });

  /// Stable id, used to remember a working accelerator for equal versions.
  final String id;
  final EndpointKind kind;
  final Uri url;

  /// Mirror the endpoint goes through; downloads prefer the same one.
  final String? mirrorId;

  /// Sent with the request (the beta channel's token). Never printed.
  final Map<String, String> headers;

  bool get isAccelerator => mirrorId != null && mirrorId != UpdateMirror.github.id;

  @override
  String toString() => '$id <$url>';
}

/// The ordered list of update sources.
///
/// Metadata ties prefer the beta channel, then our feed, then GitHub, then
/// accelerators. A previously selected accelerator wins ties among accelerators.
/// Downloads use the asset URL and its configured mirrors as before.
class UpdateSources {
  const UpdateSources({
    this.channel,
    this.sideChannel,
    this.feed,
    this.useGithubApi = true,
    this.mirrors = const [UpdateMirror.github],
    this.sourceScope,
    this.metadataOnly = false,
  });

  final UpdateChannel? channel;

  /// Private Goal test feed; exclusive with official metadata and downloads.
  final SideUpdateChannel? sideChannel;

  final Uri? feed;
  final bool useGithubApi;
  final List<UpdateMirror> mirrors;

  /// Identifies a dedicated feed whose cached offer must not leak into another
  /// source. Null keeps the existing shared cache for ordinary builds.
  final String? sourceScope;

  /// Private side builds used for the first same-signing install can check
  /// the feed without offering an APK. Other channels keep downloading.
  final bool metadataOnly;

  List<UpdateEndpoint> metadataEndpoints({String? preferred}) {
    if (sideChannel case final side?) {
      return [
        UpdateEndpoint(
          id: SideUpdateChannel.endpointId,
          kind: EndpointKind.manifest,
          url: side.manifest,
          mirrorId: null,
          headers: side.headers,
        ),
      ];
    }
    final manifests = [
      if (feed case final feed?) UpdateEndpoint(id: 'feed', kind: EndpointKind.manifest, url: feed, mirrorId: null),
      for (final mirror in mirrors)
        if (mirror.rewrite(githubLatestAsset(updateManifestName)) case final url?)
          UpdateEndpoint(id: 'manifest:${mirror.id}', kind: EndpointKind.manifest, url: url, mirrorId: mirror.id),
    ];
    return [
      if (channel case final channel?)
        UpdateEndpoint(
          id: UpdateChannel.endpointId,
          kind: EndpointKind.manifest,
          url: channel.manifest,
          mirrorId: null,
          headers: channel.headers,
        ),
      ...manifests.where((e) => !e.isAccelerator),
      if (useGithubApi)
        UpdateEndpoint(id: 'api', kind: EndpointKind.githubApi, url: githubLatestApi, mirrorId: UpdateMirror.github.id),
      ..._preferFirst(manifests.where((e) => e.isAccelerator).toList(), (e) => e.id == preferred),
    ];
  }

  /// Where to download [urls] from (the asset's own URL first, then any
  /// fallbacks), expanded through the mirrors with [preferredMirror] first.
  /// Non-GitHub URLs are used as they are; the beta channel's carry its token.
  List<DownloadUrl> downloadUrls(List<Uri> urls, {String? preferredMirror}) {
    final side = sideChannel;
    if (metadataOnly || (side == null && (sourceScope?.startsWith('side:') ?? false))) return const [];
    final ordered = side != null ? const <UpdateMirror>[] : _preferFirst(mirrors, (m) => m.id == preferredMirror);
    final seen = <Uri>{};
    final out = <DownloadUrl>[];
    for (final url in urls) {
      if (side != null) {
        if (side.covers(url) && seen.add(url)) {
          out.add(DownloadUrl(url, mirrorId: null, label: url.host, headers: side.headers));
        }
        continue;
      }
      if (url.host != 'github.com') {
        if (seen.add(url)) {
          final channel = this.channel;
          final headers = channel != null && channel.covers(url) ? channel.headers : const <String, String>{};
          out.add(DownloadUrl(url, mirrorId: null, label: url.host, headers: headers));
        }
        continue;
      }
      for (final mirror in ordered) {
        final rewritten = mirror.rewrite(url);
        if (rewritten != null && seen.add(rewritten)) {
          out.add(DownloadUrl(rewritten, mirrorId: mirror.id, label: mirror.label));
        }
      }
    }
    return out;
  }

  static List<T> _preferFirst<T>(List<T> list, bool Function(T) test) {
    final i = list.indexWhere(test);
    if (i <= 0) return List.of(list);
    return [list[i], ...list.sublist(0, i), ...list.sublist(i + 1)];
  }
}

/// One candidate URL for a file download.
class DownloadUrl {
  const DownloadUrl(this.url, {required this.mirrorId, required this.label, this.headers = const {}});

  final Uri url;
  final String? mirrorId;
  final String label;

  /// Sent with every request for it (the beta channel's token). Never printed.
  final Map<String, String> headers;

  @override
  String toString() => url.toString();
}

/// Release asset names (docs/release.md).
const updateManifestName = 'update.json';
const checksumsName = 'SHA256SUMS';
