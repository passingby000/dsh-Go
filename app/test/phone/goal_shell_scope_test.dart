// Flutter wrapper for the pure-Dart dsh/goal-shell checks, plus the
// GoalView -> wire snapshot mapping (that mapping needs dsh_client and lives
// in phone/goal_shell_bridge.dart, which imports Flutter).
//
//   flutter test test/phone/goal_shell_scope_test.dart
import 'package:dsh_app/phone/goal_shell_bridge.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'goal_shell_scope_checks.dart' as checks;

void main() {
  test('goal shell wire format (pure Dart checks)', checks.runGoalShellScopeChecks);

  group('goal shell snapshot mapping', () {
    GoalView view({
      String id = 'goal-1',
      int revision = 2,
      String objective = 'finish the run',
      GoalPhase phase = GoalPhase.active,
      GoalActivation? activation = GoalActivation.armed,
    }) => GoalView(
      projection: GoalProjection(
        goal: GoalSnapshot(id: id, revision: revision, objective: objective, phase: phase, maxGoalRounds: 60),
      ),
      activation: activation,
    );

    test('maps the host goal projection onto the wire snapshot', () {
      final snapshot = goalShellSnapshotFromView('session-1', view());
      expect(snapshot, isNotNull);
      expect(snapshot!.sessionId, 'session-1');
      expect(snapshot.goalId, 'goal-1');
      expect(snapshot.revision, 2);
      expect(snapshot.objective, 'finish the run');
      expect(snapshot.phase, 'active');
      expect(snapshot.activation, 'armed');
      expect(snapshot.active, isTrue);
    });

    test('keeps a non-active phase verbatim', () {
      final snapshot = goalShellSnapshotFromView('session-1', view(phase: GoalPhase.paused));
      expect(snapshot!.phase, 'paused');
      expect(snapshot.active, isFalse);
    });

    test('a disarmed goal reports its activation without granting scope', () {
      final snapshot = goalShellSnapshotFromView('session-1', view(activation: GoalActivation.disarmed));
      expect(snapshot!.active, isFalse);
      expect(snapshot.activation, 'disarmed');
    });

    test('unknown activation maps to null', () {
      final snapshot = goalShellSnapshotFromView('session-1', view(activation: null));
      expect(snapshot!.activation, isNull);
    });

    test('no goal view maps to null', () {
      expect(goalShellSnapshotFromView('session-1', null), isNull);
    });

    test('invalid ids fail closed', () {
      expect(goalShellSnapshotFromView('', view()), isNull);
      expect(goalShellSnapshotFromView(_repeat('s', 257), view()), isNull);
      expect(goalShellSnapshotFromView('session-1', view(id: '')), isNull);
      expect(goalShellSnapshotFromView('session-1', view(id: _repeat('g', 513))), isNull);
    });

    test('an over-long objective is clamped and still maps', () {
      final snapshot = goalShellSnapshotFromView('session-1', view(objective: _repeat('x', 20000)));
      expect(snapshot, isNotNull);
      expect(snapshot!.objective.length, 8000);
    });
  });
}

String _repeat(String unit, int count) => List.filled(count, unit).join();
