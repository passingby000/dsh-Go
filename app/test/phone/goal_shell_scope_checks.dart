// Pure-Dart checks for lib/phone/goal_shell_scope.dart (the dsh/goal-shell
// wire format). They need no Flutter SDK and no package:test:
//
//   dart run app/test/phone/goal_shell_scope_checks.dart
//   flutter test app/test/phone/goal_shell_scope_test.dart   (wrapper)
//
// Failures are thrown, not asserted, so a plain "dart run" (asserts off)
// still catches them. This file must not import Flutter.
//
// ignore_for_file: avoid_print, avoid_relative_lib_imports
import '../../lib/phone/goal_shell_scope.dart';

void main() {
  runGoalShellScopeChecks();
}

/// Runs every check and throws [StateError] on the first failure.
void runGoalShellScopeChecks() {
  var count = 0;
  void check(bool value, String label) {
    count++;
    if (!value) throw StateError('goal-shell scope check failed: $label');
  }

  void same(Object? actual, Object? expected, String label) {
    count++;
    if (!_same(actual, expected)) {
      throw StateError('goal-shell scope check failed: $label (got $actual, want $expected)');
    }
  }

  GoalShellSnapshot snapshot({
    String sessionId = 'session-1',
    String goalId = 'goal-abcdef1234567890',
    int revision = 3,
    String objective = 'finish the game run',
    String phase = 'active',
    String? activation = 'armed',
  }) => GoalShellSnapshot(
    sessionId: sessionId,
    goalId: goalId,
    revision: revision,
    objective: objective,
    phase: phase,
    activation: activation,
  );

  Map<String, Object?> validMap() => <String, Object?>{
    'v': 1,
    'sessionId': 'session-1',
    'goalId': 'goal-abcdef1234567890',
    'revision': 3,
    'objective': 'finish the game run',
    'phase': 'active',
    'activation': 'armed',
  };

  GoalShellGrant grant({
    String sessionId = 'session-1',
    String goalId = 'goal-abcdef1234567890',
    int revision = 3,
    String objective = 'finish the game run',
    String backend = 'shizuku',
    int uid = 2000,
    int createdAtMs = 1700000000000,
    int lastUsedMs = 1700000001000,
  }) => GoalShellGrant(
    sessionId: sessionId,
    goalId: goalId,
    revision: revision,
    objective: objective,
    backend: backend,
    uid: uid,
    createdAtMs: createdAtMs,
    lastUsedMs: lastUsedMs,
  );

  // ---- constants and the valid payload --------------------------------
  same(goalShellProtocolVersion, 1, 'protocol version');
  check(goalShellPhases.contains('active'), 'active is a known phase');
  check(!goalShellPhases.contains('cancelled'), 'unknown phases are not whitelisted');

  final parsed = parseGoalSnapshot(validMap());
  check(parsed != null, 'valid snapshot parses');
  same(parsed!.sessionId, 'session-1', 'snapshot session id');
  same(parsed.goalId, 'goal-abcdef1234567890', 'snapshot goal id');
  same(parsed.revision, 3, 'snapshot revision');
  same(parsed.objective, 'finish the game run', 'snapshot objective');
  same(parsed.phase, 'active', 'snapshot phase');
  same(parsed.activation, 'armed', 'snapshot activation');
  check(parsed.active, 'active and armed means usable');
  check(!snapshot(activation: 'disarmed').active, 'disarmed is not usable');
  same(parsed.shortGoalId, 'goal-abc', 'snapshot short id uses 8 chars');
  same(parsed.summary, 'finish the game run', 'snapshot summary');
  same(GoalShellSnapshot.parse(validMap())?.goalId, parsed.goalId, 'static parse delegates');
  same(parsed.toMap(), validMap(), 'toMap mirrors the input map');

  final noActivation = <String, Object?>{...validMap()}..remove('activation');
  final parsedNoActivation = parseGoalSnapshot(noActivation);
  check(parsedNoActivation != null, 'snapshot without activation parses');
  same(parsedNoActivation!.activation, null, 'missing activation is null');
  check(!parsedNoActivation.active, 'missing activation is not usable');
  check(!parseGoalSnapshot(noActivation)!.toMap().containsKey('activation'), 'null activation is omitted');
  same(encodeGoalSnapshot(parsed), validMap(), 'encode round-trips a parsed snapshot');

  for (final phase in goalShellPhases) {
    final map = validMap()..['phase'] = phase;
    check(parseGoalSnapshot(map)?.phase == phase, 'phase $phase is accepted');
  }
  same(parseGoalSnapshot(validMap()..['phase'] = 'cancelled'), null, 'unknown phase rejected');
  same(parseGoalSnapshot(validMap()..['phase'] = null), null, 'null phase rejected');
  same(parseGoalSnapshot(validMap()..['phase'] = 1), null, 'int phase rejected');

  // ---- strict rejection: version and field types ----------------------
  same(parseGoalSnapshot(null), null, 'null payload rejected');
  same(parseGoalSnapshot('not a map'), null, 'non-map payload rejected');
  same(parseGoalSnapshot(<Object?, Object?>{}), null, 'missing version rejected');
  same(parseGoalSnapshot(validMap()..['v'] = 2), null, 'wrong protocol version rejected');
  same(parseGoalSnapshot(validMap()..['v'] = '1'), null, 'string version rejected');
  same(parseGoalSnapshot(validMap()..['sessionId'] = ''), null, 'empty session id rejected');
  same(parseGoalSnapshot(validMap()..['sessionId'] = null), null, 'null session id rejected');
  same(parseGoalSnapshot(validMap()..['sessionId'] = 7), null, 'int session id rejected');
  same(parseGoalSnapshot(validMap()..['sessionId'] = _repeat('a', 257)), null, 'over-long session id rejected');
  same(parseGoalSnapshot(validMap()..['sessionId'] = 'a\nb'), null, 'control char in session id rejected');
  same(parseGoalSnapshot(validMap()..['goalId'] = ''), null, 'empty goal id rejected');
  same(parseGoalSnapshot(validMap()..['goalId'] = _repeat('g', 513)), null, 'over-long goal id rejected');
  same(parseGoalSnapshot(validMap()..['revision'] = -1), null, 'negative revision rejected');
  same(parseGoalSnapshot(validMap()..['revision'] = 1.5), null, 'double revision rejected');
  same(parseGoalSnapshot(validMap()..['revision'] = '3'), null, 'string revision rejected');
  same(parseGoalSnapshot(validMap()..['revision'] = null), null, 'null revision rejected');
  same(parseGoalSnapshot(validMap()..['objective'] = null), null, 'null objective rejected');
  same(parseGoalSnapshot(validMap()..['objective'] = 3), null, 'int objective rejected');
  same(parseGoalSnapshot(validMap()..['objective'] = _repeat('o', 8001)), null, 'over-long objective rejected');
  check(parseGoalSnapshot(validMap()..['objective'] = '') != null, 'empty objective is accepted (display only)');
  same(parseGoalSnapshot(validMap()..['activation'] = 'sleeping'), null, 'unknown activation rejected');
  same(parseGoalSnapshot(validMap()..['activation'] = 1), null, 'int activation rejected');
  check(parseGoalSnapshot(validMap()..['activation'] = null) != null, 'explicit null activation is accepted');

  // Long but legal values stay intact.
  final longObjective = _repeat('x', 8000);
  same(parseGoalSnapshot(validMap()..['objective'] = longObjective)!.objective.length, 8000, 'max objective accepted');

  // ---- grants and status ---------------------------------------------
  final grantMap = grant().toMap();
  final parsedGrant = GoalShellGrant.parse(grantMap);
  check(parsedGrant != null, 'valid grant parses');
  same(parsedGrant!.uid, 2000, 'grant uid');
  same(parsedGrant.backend, 'shizuku', 'grant backend');
  same(parsedGrant.createdAtMs, 1700000000000, 'grant created time');
  same(parsedGrant.lastUsedMs, 1700000001000, 'grant last used time');
  same(parsedGrant.shortGoalId, 'goal-abc', 'grant short id');
  same(parsedGrant.summary, 'finish the game run', 'grant summary');
  same(parsedGrant.toMap(), grantMap, 'grant map round-trips');
  same(GoalShellGrant.parse(grantMap..['uid'] = -1), null, 'negative grant uid rejected');
  same(GoalShellGrant.parse(grantMap..['uid'] = null), null, 'missing grant uid rejected');
  same(GoalShellGrant.parse(grantMap..['backend'] = ''), null, 'empty grant backend rejected');
  same(GoalShellGrant.parse(<Object?, Object?>{}), null, 'empty grant map rejected');
  same(GoalShellGrant.parse('grant'), null, 'non-map grant rejected');

  final emptyStatus = GoalShellStatus.parse(<String, Object?>{'v': 1, 'grants': <Object?>[]});
  check(emptyStatus != null, 'empty status parses');
  same(emptyStatus!.grants.length, 0, 'empty status has no grants');
  check(emptyStatus.available, 'parsed status is available');

  final fullStatus = GoalShellStatus.parse(<String, Object?>{
    'v': 1,
    'grants': <Object?>[grant().toMap(), grant(sessionId: 'session-2', goalId: 'goal-2').toMap()],
  });
  check(fullStatus != null, 'status with grants parses');
  same(fullStatus!.grants.length, 2, 'status keeps every grant');
  same(fullStatus.grants[1].sessionId, 'session-2', 'status keeps grant order');

  same(GoalShellStatus.parse(<String, Object?>{'v': 2, 'grants': <Object?>[]}), null, 'wrong status version rejected');
  same(GoalShellStatus.parse(<String, Object?>{'v': 1, 'grants': 'none'}), null, 'non-list grants rejected');
  same(
    GoalShellStatus.parse(<String, Object?>{
      'v': 1,
      'grants': <Object?>[grant().toMap(), 'corrupt'],
    }),
    null,
    'one corrupt grant rejects the whole status (fail closed)',
  );
  same(
    GoalShellStatus.parse(<String, Object?>{
      'v': 1,
      'grants': <Object?>[for (var i = 0; i < goalShellMaxGrants + 1; i++) grant(goalId: 'goal-$i').toMap()],
    }),
    null,
    'too many grants rejected',
  );
  same(GoalShellStatus.unavailable().available, false, 'unavailable status is not available');
  same(GoalShellStatus.unavailable().grants.length, 0, 'unavailable status has no grants');

  final revoked = GoalShellRevokeResult.parse(<String, Object?>{'v': 1, 'removed': 2});
  check(revoked != null, 'revoke result parses');
  same(revoked!.removed, 2, 'revoke removed count');
  check(revoked.ok, 'parsed revoke is ok');
  same(GoalShellRevokeResult.parse(<String, Object?>{'v': 1, 'removed': 0})!.removed, 0, 'zero revokes parse');
  same(GoalShellRevokeResult.parse(<String, Object?>{'v': 1, 'removed': -1}), null, 'negative revoke count rejected');
  same(GoalShellRevokeResult.parse(<String, Object?>{'v': 2, 'removed': 1}), null, 'wrong revoke version rejected');
  same(GoalShellRevokeResult.unavailable().ok, false, 'unavailable revoke is not ok');

  // ---- short id and summary formatting --------------------------------
  same(shortId('short'), 'short', 'short id keeps short values');
  same(shortId('goal-abcdef1234567890'), 'goal-abc', 'short id clamps to 8 characters');
  same(shortId('exactly8'), 'exactly8', 'short id keeps exactly 8 characters');
  same(shortId('1234567\u{1F600}'), '1234567', 'short id never splits a surrogate pair');
  same(shortId('abcdefghij', maxLength: 4), 'abcd', 'short id honours a custom limit');

  same(summarizeGrant('  do the thing  '), 'do the thing', 'summary trims');
  same(summarizeGrant('\n\nfirst line\nsecond line'), 'first line', 'summary uses the first line');
  same(summarizeGrant('windows\r\nsecond'), 'windows', 'summary handles CRLF');
  same(summarizeGrant('   '), '', 'blank summary is empty');
  same(summarizeGrant(''), '', 'empty summary is empty');
  same(summarizeGrant(_repeat('a', 100)).length, goalShellSummaryLength + 1, 'long summary is clamped plus ellipsis');
  check(summarizeGrant(_repeat('a', 100)).endsWith('…'), 'clamped summary ends with an ellipsis');
  same(
    summarizeGrant(_repeat('b', goalShellSummaryLength)),
    _repeat('b', goalShellSummaryLength),
    'summary at the limit is untouched',
  );
  final surrogateSummary = summarizeGrant(_repeat('c', 79) + String.fromCharCode(0x1F600));
  same(surrogateSummary.length, 80, 'summary never splits a surrogate pair');
  check(surrogateSummary.startsWith(_repeat('c', 79)), 'surrogate summary keeps the visible characters');
  check(surrogateSummary.endsWith('…'), 'surrogate summary keeps the ellipsis');

  // ---- grant state (what the settings page shows) ---------------------
  final current = snapshot();
  same(
    goalShellGrantState(grant: grant(), goal: current, backend: 'shizuku', uid: 2000),
    GoalShellGrantState.active,
    'matching goal and identity is active',
  );
  same(
    goalShellGrantState(grant: grant(), goal: current),
    GoalShellGrantState.active,
    'unknown identity skips the identity comparison',
  );
  same(
    goalShellGrantState(grant: grant(), goal: null),
    GoalShellGrantState.goalEnded,
    'no current goal means the grant ended',
  );
  same(
    goalShellGrantState(grant: grant(), goal: current, goalAvailable: false),
    GoalShellGrantState.unverified,
    'an unreadable goal is unverified, never active',
  );
  same(
    goalShellGrantState(
      grant: grant(goalId: 'goal-other'),
      goal: current,
    ),
    GoalShellGrantState.goalReplaced,
    'a different goal id means replaced',
  );
  same(
    goalShellGrantState(
      grant: grant(),
      goal: snapshot(phase: 'paused'),
    ),
    GoalShellGrantState.goalInactive,
    'a paused goal is not inherited',
  );
  for (final phase in <String>['paused', 'blocked', 'complete']) {
    same(
      goalShellGrantState(
        grant: grant(),
        goal: snapshot(phase: phase),
      ),
      GoalShellGrantState.goalInactive,
      'phase $phase is not inherited',
    );
  }
  same(
    goalShellGrantState(grant: grant(), goal: current, backend: 'adb'),
    GoalShellGrantState.identityChanged,
    'a different backend invalidates the grant',
  );
  same(
    goalShellGrantState(grant: grant(), goal: current, uid: 0),
    GoalShellGrantState.identityChanged,
    'a different uid invalidates the grant',
  );

  print('goal-shell scope checks: $count passed');
}

String _repeat(String unit, int count) => List.filled(count, unit).join();

bool _same(Object? actual, Object? expected) {
  if (actual is Map && expected is Map) {
    if (actual.length != expected.length) return false;
    for (final key in actual.keys) {
      if (!expected.containsKey(key) || !_same(actual[key], expected[key])) return false;
    }
    return true;
  }
  if (actual is List && expected is List) {
    if (actual.length != expected.length) return false;
    for (var i = 0; i < actual.length; i++) {
      if (!_same(actual[i], expected[i])) return false;
    }
    return true;
  }
  if (actual is Set && expected is Set) return _same(actual.toList(), expected.toList());
  return actual == expected;
}
