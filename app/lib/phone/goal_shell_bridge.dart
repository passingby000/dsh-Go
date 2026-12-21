// The Dart side of the host-side Goal-wide Android Shell authorization.
//
// Channel "dsh/goal-shell" (see phone/goal_shell_scope.dart for the wire
// format): native asks "current" with the session id it got from the host's
// MCP _meta; we answer with the Host's Goal projection
// (DshClient.goal(sessionId) -> goals/get) or null. The native side never
// trusts model output, tool arguments or prompt text for a Goal.
//
// Registered once for the app lifetime from app.dart (the same place the
// phone-operator bridge is attached); the settings page uses it for status()
// and revoke().
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/connection_state.dart';
import 'goal_shell_scope.dart';

/// The channel PhonePlugin.kt serves on the native side.
const String goalShellChannelName = 'dsh/goal-shell';

/// Native waits 3000 ms for an answer; reply (or fail) before that.
const Duration goalShellReplyTimeout = Duration(milliseconds: 2000);

/// One read of a session's Goal for the settings page. [available] tells
/// "this session has no Goal" (true, snapshot null) from "the Goal could not
/// be read" (false) so a page never claims an authorization is dead because
/// the engine was offline.
class GoalShellGoalRead {
  const GoalShellGoalRead({required this.available, this.snapshot});

  /// No client, no goals/get support, or the call failed/timed out.
  const GoalShellGoalRead.unavailable() : available = false, snapshot = null;

  /// goals/get answered: the session has no current Goal.
  const GoalShellGoalRead.noGoal() : available = true, snapshot = null;

  final bool available;
  final GoalShellSnapshot? snapshot;
}

/// Maps the Host's Goal projection (goals/get) onto the minimal wire snapshot.
/// Null when the view carries no Goal or values the native side may not act
/// on (over-long ids would be rejected there, so fail closed here).
GoalShellSnapshot? goalShellSnapshotFromView(String sessionId, GoalView? view) {
  if (view == null) return null;
  if (sessionId.isEmpty || sessionId.length > goalShellMaxSessionIdLength) return null;
  final goal = view.goal;
  if (goal.id.isEmpty || goal.id.length > goalShellMaxGoalIdLength) return null;
  return GoalShellSnapshot(
    sessionId: sessionId,
    goalId: goal.id,
    revision: goal.revision,
    objective: _clampObjective(goal.objective),
    phase: goal.phase.name,
    activation: view.activation?.name,
  );
}

String _clampObjective(String objective) {
  if (objective.length <= goalShellMaxObjectiveLength) return objective;
  var end = goalShellMaxObjectiveLength;
  // Never split a surrogate pair: the standard codec rejects invalid UTF-16.
  final unit = objective.codeUnitAt(end - 1);
  if (unit >= 0xd800 && unit <= 0xdbff) end -= 1;
  return objective.substring(0, end);
}

/// The Dart end of "dsh/goal-shell". One instance per client: [attach] and
/// [dispose] only toggle the method-call handler, so the settings page can
/// keep using an instance while native is absent (status is then unavailable).
class GoalShellBridge {
  GoalShellBridge({this.client, MethodChannel? channel, this.timeout = goalShellReplyTimeout})
    : _channel = channel ?? const MethodChannel(goalShellChannelName);

  /// The on-device engine's client; null while disconnected (fail closed).
  final DshClient? client;

  /// Budget for one goals/get while answering native.
  final Duration timeout;

  final MethodChannel _channel;
  bool _attached = false;

  /// Installs the native->Dart handler. Called once by the provider.
  void attach() {
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler(_receive);
  }

  /// Removes the handler; a later native call then gets MissingPluginException
  /// (the native side treats that as "no Goal").
  void dispose() {
    if (!_attached) return;
    _attached = false;
    _channel.setMethodCallHandler(null);
  }

  /// Native's "current". Replies a GoalShellSnapshot map or null; an exception
  /// escaping here would break the channel for the native caller, so nothing
  /// throws: every failure is a null reply (fail closed).
  Future<Object?> _receive(MethodCall call) async {
    try {
      if (call.method != 'current') return null;
      final args = call.arguments;
      if (args is! Map) return null;
      final version = args['v'];
      final sessionId = args['sessionId'];
      if (version != goalShellProtocolVersion || sessionId is! String) return null;
      final read = await readGoal(sessionId);
      final snapshot = read.snapshot;
      return snapshot == null ? null : encodeGoalSnapshot(snapshot);
    } on Object catch (error) {
      debugPrint('goal-shell current: $error');
      return null;
    }
  }

  /// Reads one session's Goal for native or for the settings page.
  Future<GoalShellGoalRead> readGoal(String sessionId) async {
    final client = this.client;
    if (client == null || !client.canReadGoal) return const GoalShellGoalRead.unavailable();
    if (!_validSessionId(sessionId)) return const GoalShellGoalRead.unavailable();
    try {
      final view = await client.goal(sessionId).timeout(timeout);
      if (view == null) return const GoalShellGoalRead.noGoal();
      final snapshot = goalShellSnapshotFromView(sessionId, view);
      return snapshot == null
          ? const GoalShellGoalRead.unavailable()
          : GoalShellGoalRead(available: true, snapshot: snapshot);
    } on Object catch (error) {
      debugPrint('goal-shell goals/get: $error');
      return const GoalShellGoalRead.unavailable();
    }
  }

  /// Native "status": every stored authorization (display only).
  Future<GoalShellStatus> status() async {
    try {
      final value = await _channel.invokeMethod<Object?>('status');
      return GoalShellStatus.parse(value) ?? const GoalShellStatus.unavailable();
    } on Object catch (error) {
      debugPrint('goal-shell status: $error');
      return const GoalShellStatus.unavailable();
    }
  }

  /// Native "revoke": deletes one session's record, or all when [sessionId] is
  /// omitted. Returns [GoalShellRevokeResult.ok] false when native is absent.
  Future<GoalShellRevokeResult> revoke({String? sessionId}) async {
    try {
      final value = await _channel.invokeMethod<Object?>('revoke', <String, Object?>{
        'sessionId': ?sessionId,
      });
      return GoalShellRevokeResult.parse(value) ?? const GoalShellRevokeResult.unavailable();
    } on Object catch (error) {
      debugPrint('goal-shell revoke: $error');
      return const GoalShellRevokeResult.unavailable();
    }
  }
}

bool _validSessionId(String value) {
  if (value.isEmpty || value.length > goalShellMaxSessionIdLength) return false;
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return false;
  }
  return true;
}

/// Registers the native->Dart handler once for the app lifetime, following the
/// on-device connection. The phone caller always belongs to the local engine
/// (its MCP _meta is injected there), even while the user views a remote
/// conversation, so this deliberately watches the local connection.
final goalShellBridgeProvider = Provider<GoalShellBridge>((ref) {
  final client = ref.watch(localConnectionProvider.select((connection) => connection.value?.client));
  final bridge = GoalShellBridge(client: client);
  bridge.attach();
  ref.onDispose(bridge.dispose);
  return bridge;
});
