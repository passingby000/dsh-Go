// Wire model for the host-side "Goal-wide Android Shell authorization".
//
// Pure Dart (no package imports), so the protocol can be checked without the
// Flutter SDK: test/phone/goal_shell_scope_checks.dart runs under "dart run".
// Never import Flutter here.
//
// MethodChannel "dsh/goal-shell":
//   Dart -> native  status  -> {v, grants: [GoalShellGrant.toMap()]}
//                   revoke  {sessionId?} -> {v, removed}
//   native -> Dart  current {v, sessionId} -> GoalShellSnapshot.toMap() | null
//
// Everything crossing the channel is untrusted input: parse strictly and
// fail closed (null means "no Goal"; the native side then shows the normal
// one-off confirmation, it never silently allows).
/// Protocol version of every map on `dsh/goal-shell`.
const int goalShellProtocolVersion = 1;

/// Session ids are host-injected identifiers (PhoneCaller allows 1..256).
const int goalShellMaxSessionIdLength = 256;

/// Goal ids are host-generated; longer than this is a protocol violation.
const int goalShellMaxGoalIdLength = 512;

/// Objectives are shown, never interpreted: bound what we copy.
const int goalShellMaxObjectiveLength = 8000;

/// Backend names come from the fixed AndroidShellBackend enum.
const int goalShellMaxBackendLength = 16;

/// A session has at most one authorization record; more is a broken store.
const int goalShellMaxGrants = 64;

/// Longest goal id shown verbatim ("short id").
const int goalShellShortIdLength = 8;

/// Longest first line of an objective shown as a list title.
const int goalShellSummaryLength = 80;

/// The phase that keeps a Goal authorization usable.
const String goalShellPhaseActive = 'active';

/// Durable Goal phases reported by the Host; anything else is rejected.
const Set<String> goalShellPhases = <String>{'active', 'paused', 'blocked', 'complete'};

/// Process-local Goal activation values reported with a GoalView.
const Set<String> goalShellActivations = <String>{'armed', 'disarmed'};

/// One Goal fact as the Host reports it (`goals/get`), reduced to what the
/// native side may see. The native side never infers a Goal by itself.
class GoalShellSnapshot {
  const GoalShellSnapshot({
    required this.sessionId,
    required this.goalId,
    required this.revision,
    required this.objective,
    required this.phase,
    this.activation,
  });

  final String sessionId;
  final String goalId;
  final int revision;
  final String objective;
  final String phase;
  final String? activation;

  /// Whether the native side may inherit this authorization.
  bool get active => phase == goalShellPhaseActive && activation == 'armed';

  /// Short id for people: the first [goalShellShortIdLength] characters.
  String get shortGoalId => shortId(goalId);

  /// First line of the objective, clamped for a list title.
  String get summary => summarizeGrant(objective);

  static GoalShellSnapshot? parse(Object? value) => parseGoalSnapshot(value);

  Map<String, Object?> toMap() => encodeGoalSnapshot(this);

  @override
  bool operator ==(Object other) =>
      other is GoalShellSnapshot &&
      other.sessionId == sessionId &&
      other.goalId == goalId &&
      other.revision == revision &&
      other.objective == objective &&
      other.phase == phase &&
      other.activation == activation;

  @override
  int get hashCode => Object.hash(sessionId, goalId, revision, objective, phase, activation);

  @override
  String toString() => 'GoalShellSnapshot($goalId@$revision, $phase)';
}

/// Strictly parses a Host Goal snapshot map; null on any protocol violation.
GoalShellSnapshot? parseGoalSnapshot(Object? value) {
  final map = _asMap(value);
  if (map == null || map['v'] != goalShellProtocolVersion) return null;
  final sessionId = _identifier(map['sessionId'], goalShellMaxSessionIdLength);
  final goalId = _identifier(map['goalId'], goalShellMaxGoalIdLength);
  final revision = _nonNegativeInt(map['revision']);
  final objective = _boundedString(map['objective'], goalShellMaxObjectiveLength, allowEmpty: true);
  final phase = map['phase'];
  if (sessionId == null || goalId == null || revision == null || objective == null) return null;
  if (phase is! String || !goalShellPhases.contains(phase)) return null;
  final activation = map.containsKey('activation') ? map['activation'] : null;
  if (activation != null && (activation is! String || !goalShellActivations.contains(activation))) return null;
  return GoalShellSnapshot(
    sessionId: sessionId,
    goalId: goalId,
    revision: revision,
    objective: objective,
    phase: phase,
    activation: activation as String?,
  );
}

/// Encodes a Goal snapshot for the native side; the reverse of
/// [parseGoalSnapshot] for every field it keeps.
Map<String, Object?> encodeGoalSnapshot(GoalShellSnapshot snapshot) => <String, Object?>{
  'v': goalShellProtocolVersion,
  'sessionId': snapshot.sessionId,
  'goalId': snapshot.goalId,
  'revision': snapshot.revision,
  'objective': snapshot.objective,
  'phase': snapshot.phase,
  if (snapshot.activation != null) 'activation': snapshot.activation,
};

/// One persisted Goal authorization, as the native store reports it (display
/// only: the native side enforces the grant).
class GoalShellGrant {
  const GoalShellGrant({
    required this.sessionId,
    required this.goalId,
    required this.revision,
    required this.objective,
    required this.backend,
    required this.uid,
    required this.createdAtMs,
    required this.lastUsedMs,
  });

  final String sessionId;
  final String goalId;
  final int revision;
  final String objective;
  final String backend;
  final int uid;
  final int createdAtMs;
  final int lastUsedMs;

  String get shortGoalId => shortId(goalId);

  String get summary => summarizeGrant(objective);

  DateTime get createdAt => DateTime.fromMillisecondsSinceEpoch(createdAtMs);

  DateTime get lastUsed => DateTime.fromMillisecondsSinceEpoch(lastUsedMs);

  static GoalShellGrant? parse(Object? value) {
    final map = _asMap(value);
    if (map == null) return null;
    final sessionId = _identifier(map['sessionId'], goalShellMaxSessionIdLength);
    final goalId = _identifier(map['goalId'], goalShellMaxGoalIdLength);
    final revision = _nonNegativeInt(map['revision']);
    final objective = _boundedString(map['objective'], goalShellMaxObjectiveLength, allowEmpty: true);
    final backend = _boundedString(map['backend'], goalShellMaxBackendLength);
    final uid = _nonNegativeInt(map['uid']);
    final createdAtMs = _nonNegativeInt(map['createdAtMs']);
    final lastUsedMs = _nonNegativeInt(map['lastUsedMs']);
    if (sessionId == null ||
        goalId == null ||
        revision == null ||
        objective == null ||
        backend == null ||
        uid == null ||
        createdAtMs == null ||
        lastUsedMs == null) {
      return null;
    }
    return GoalShellGrant(
      sessionId: sessionId,
      goalId: goalId,
      revision: revision,
      objective: objective,
      backend: backend,
      uid: uid,
      createdAtMs: createdAtMs,
      lastUsedMs: lastUsedMs,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
    'sessionId': sessionId,
    'goalId': goalId,
    'revision': revision,
    'objective': objective,
    'backend': backend,
    'uid': uid,
    'createdAtMs': createdAtMs,
    'lastUsedMs': lastUsedMs,
  };

  @override
  bool operator ==(Object other) =>
      other is GoalShellGrant &&
      other.sessionId == sessionId &&
      other.goalId == goalId &&
      other.revision == revision &&
      other.objective == objective &&
      other.backend == backend &&
      other.uid == uid &&
      other.createdAtMs == createdAtMs &&
      other.lastUsedMs == lastUsedMs;

  @override
  int get hashCode => Object.hash(sessionId, goalId, revision, objective, backend, uid, createdAtMs, lastUsedMs);
}

/// The answer of native `status`: every stored authorization.
class GoalShellStatus {
  const GoalShellStatus(this.grants, {this.available = true});

  /// The native side is missing or answered garbage: nothing to show.
  const GoalShellStatus.unavailable() : grants = const <GoalShellGrant>[], available = false;

  final List<GoalShellGrant> grants;

  /// False when native is unavailable or the reply failed validation.
  final bool available;

  static GoalShellStatus? parse(Object? value) {
    final map = _asMap(value);
    if (map == null || map['v'] != goalShellProtocolVersion) return null;
    final raw = map['grants'];
    if (raw is! List || raw.length > goalShellMaxGrants) return null;
    final grants = <GoalShellGrant>[];
    for (final item in raw) {
      final grant = GoalShellGrant.parse(item);
      // One corrupt record means the store (or our read) is not trustworthy.
      if (grant == null) return null;
      grants.add(grant);
    }
    return GoalShellStatus(List.unmodifiable(grants));
  }
}

/// The answer of native `revoke`; [removed] is the number of deleted records.
class GoalShellRevokeResult {
  const GoalShellRevokeResult(this.removed, {this.ok = true});

  const GoalShellRevokeResult.unavailable() : removed = 0, ok = false;

  final int removed;
  final bool ok;

  static GoalShellRevokeResult? parse(Object? value) {
    final map = _asMap(value);
    if (map == null || map['v'] != goalShellProtocolVersion) return null;
    final removed = _nonNegativeInt(map['removed']);
    if (removed == null) return null;
    return GoalShellRevokeResult(removed);
  }
}

/// Whether a stored authorization still covers the current Goal and identity.
enum GoalShellGrantState {
  /// The record matches the current active Goal and executing identity.
  active,

  /// The session has no Goal any more (completed, cleared, expired).
  goalEnded,

  /// Another Goal is current in the session.
  goalReplaced,

  /// The same Goal exists but is not running (paused/blocked/complete).
  goalInactive,

  /// The Android Shell backend or its UID differs from the record.
  identityChanged,

  /// The Goal could not be read (offline/unsupported): fail closed.
  unverified,
}

/// Compares a stored record with the facts read now. The native side repeats
/// this check on every shell call; this one only feeds the settings page.
GoalShellGrantState goalShellGrantState({
  required GoalShellGrant grant,
  required GoalShellSnapshot? goal,
  bool goalAvailable = true,
  String? backend,
  int? uid,
}) {
  if (!goalAvailable) return GoalShellGrantState.unverified;
  if (goal == null) return GoalShellGrantState.goalEnded;
  if (goal.goalId != grant.goalId) return GoalShellGrantState.goalReplaced;
  if (!goal.active || goal.revision != grant.revision || goal.objective != grant.objective) {
    return GoalShellGrantState.goalInactive;
  }
  if (backend != null && backend != grant.backend) return GoalShellGrantState.identityChanged;
  if (uid != null && uid != grant.uid) return GoalShellGrantState.identityChanged;
  return GoalShellGrantState.active;
}

/// First [goalShellShortIdLength] characters of a Goal id (or the whole id).
String shortId(String id, {int maxLength = goalShellShortIdLength}) {
  if (id.length <= maxLength) return id;
  var end = maxLength;
  // Never split a surrogate pair: the list title must stay printable.
  final unit = id.codeUnitAt(end - 1);
  if (unit >= 0xd800 && unit <= 0xdbff) end -= 1;
  return id.substring(0, end);
}

/// First non-empty line of a Goal objective, trimmed and clamped. Empty when
/// the objective has no visible text.
String summarizeGrant(String objective, {int maxLength = goalShellSummaryLength}) {
  for (final line in objective.split(String.fromCharCode(10))) {
    final text = line.trim();
    if (text.isEmpty) continue;
    if (text.length <= maxLength) return text;
    var end = maxLength;
    final unit = text.codeUnitAt(end - 1);
    if (unit >= 0xd800 && unit <= 0xdbff) end -= 1;
    return '${text.substring(0, end)}…';
  }
  return '';
}

Map<Object?, Object?>? _asMap(Object? value) => value is Map ? value.cast<Object?, Object?>() : null;

int? _nonNegativeInt(Object? value) => value is int && value >= 0 ? value : null;

String? _boundedString(Object? value, int maxLength, {bool allowEmpty = false}) {
  if (value is! String || value.length > maxLength) return null;
  if (!allowEmpty && value.isEmpty) return null;
  return value;
}

/// A host-injected identifier: non-empty, bounded, no control characters
/// (same rule as the native PhoneCaller).
String? _identifier(Object? value, int maxLength) {
  final text = _boundedString(value, maxLength);
  if (text == null) return null;
  for (final unit in text.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return null;
  }
  return text;
}
