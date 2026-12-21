package io.github.ccch1mneyyy.dsh_app.phone

import io.github.ccch1mneyyy.dsh_app.phone.goal.GoalShellGrants
import io.github.ccch1mneyyy.dsh_app.phone.goal.GoalSnapshot
import io.github.ccch1mneyyy.dsh_app.phone.goal.ShellCommandPolicy
import io.github.ccch1mneyyy.dsh_app.phone.goal.ShellRisk

/** The native backend is selected only by App settings, never by model arguments. */
fun interface PhoneShellExecutor {
    fun execute(ownerId: Long, command: String, timeoutMs: Long, stillWanted: () -> Boolean,
                confirm: (String, Int) -> Decision): Map<String, Any?>
}

/**
 * Everything a shell call needs to honor a Goal-scope authorization (design §6.3): the Host-injected
 * session id, the stored grants, and a query for the Host's current goal projection of that session.
 * Null context = no Goal bridge (behaves exactly like before the feature).
 */
data class ShellGoalContext(
    /** Injected by the process (engine _meta), never taken from tool arguments. */
    val sessionId: String?,
    val grants: GoalShellGrants,
    /** Host goal facts; null when there is no readable goal or the bridge failed. */
    val goal: (String) -> GoalSnapshot?,
)

/** A separate grant: UI app/task waivers deliberately have no effect here. */
object PhoneAndroidShell {
    const val MAX_COMMAND_BYTES = 2048
    const val DEFAULT_TIMEOUT_MS = 30_000L
    const val MAX_TIMEOUT_MS = 60_000L

    /** 本轮允许 key for shell commands (they have no target app). */
    const val GRANT = "android-shell"

    /** Result field telling the caller which authority let this command run. */
    const val AUTHORIZATION = "authorization"

    data class Request(val command: String, val timeoutMs: Long)

    fun parse(args: Args): Request? {
        if (!args.onlyKeys("command", "timeout_ms")) return null
        val command = args.strictText("command") ?: return null
        if (!validCommand(command)) return null
        val timeout = if (args.provided("timeout_ms")) args.strictInt("timeout_ms")?.toLong() ?: return null
            else DEFAULT_TIMEOUT_MS
        if (timeout !in 100L..MAX_TIMEOUT_MS) return null
        return Request(command, timeout)
    }

    fun validCommand(command: String): Boolean = command.isNotBlank() &&
        command.toByteArray(Charsets.UTF_8).size <= MAX_COMMAND_BYTES && command.none {
            (it.code < 32 && it !in "\n\r\t") || it.code in 0x7f..0x9f ||
                it.code == 0x061c || it.code in 0x200e..0x200f || it.code in 0x202a..0x202e || it.code in 0x2066..0x2069
        }

    fun failure(code: String): Map<String, Any?> = linkedMapOf(
        "started" to false, "backend" to null, "uid" to null, "exitCode" to null,
        "stdout" to "", "stderr" to "", "timedOut" to false, "cancelled" to (code == "cancelled"),
        "truncated" to false, "errorCode" to code,
    )

    /** Shell grants are per command; unavailable or unanswered UI is not a user denial. */
    fun confirmationError(decision: Decision): String? = when (decision) {
        Decision.ALLOW_ONCE, Decision.ALLOW_APP_FOR_TASK, Decision.ALLOW_GOAL -> null
        Decision.UNAVAILABLE -> "confirmationUnavailable"
        Decision.TIMEOUT -> "confirmationTimeout"
        Decision.STOP -> "cancelled"
        else -> "confirmationDenied"
    }

    /**
     * Runs one command under the ordinary confirmation rules (design §6.3):
     *  a) HIGH risk is never silently allowed and never offers the Goal option;
     *  b) an existing 本轮 allow keeps its priority;
     *  c) LOW + active Host goal + a valid stored grant → run without a card (authorization=goal);
     *  d) otherwise ask, offering 当前 Goal 全程允许 only for LOW + active goal; the choice stores the
     *     grant (when the Host fact still holds) and runs this command;
     *  e) the result names the authority in [AUTHORIZATION] ("once" | "turn" | "goal").
     */
    fun run(request: Request, owner: PhoneTasks.Owner, tasks: PhoneTasks, scope: SerialWorker.Scope,
            executor: PhoneShellExecutor?, enabled: () -> Boolean, locked: () -> Boolean,
            gate: () -> UserGate?, ui: PhoneUiText, goalShell: ShellGoalContext? = null): Map<String, Any?> {
        fun live() = tasks.isCurrent(owner) && !tasks.isPaused && enabled() && !locked() &&
            !Thread.currentThread().isInterrupted
        // 通道未开启 / 锁屏 / 本轮已结束 refuse this one command; they never end the turn.
        if (!enabled()) return failure("disabled")
        if (locked()) return failure("locked")
        if (!tasks.isCurrent(owner) || tasks.isPaused || Thread.currentThread().isInterrupted) return failure("stopped")
        if (executor == null) return failure("unsupported")
        val risk = ShellCommandPolicy.risk(request.command)
        val context = goalShell?.takeIf { !it.sessionId.isNullOrBlank() }
        var authorization: String? = null
        var goalQueried = false
        var hostFact: GoalSnapshot? = null
        fun hostGoal(): GoalSnapshot? {
            if (!goalQueried) {
                goalQueried = true
                val bound = context
                val sessionId = bound?.sessionId
                if (risk == ShellRisk.LOW && bound != null && sessionId != null) {
                    hostFact = try { bound.goal(sessionId) } catch (_: RuntimeException) { null }
                }
            }
            return hostFact
        }
        val result = executor.execute(owner.taskId, request.command, request.timeoutMs, ::live) { backend, uid ->
            val grantName = "$GRANT:$backend:$uid"
            val goalIdentity = backend == "shizuku" && uid == 2000
            if (!live()) return@execute Decision.STOP
            if (!goalIdentity && context != null) context.grants.revoke(checkNotNull(context.sessionId))
            if (!live()) Decision.STOP
            else if (!io.github.ccch1mneyyy.dsh_app.phone.shell.ShellProtocol.validUid(backend, uid)) Decision.DENY
            else if (tasks.hasGrant(null, grantName)) {
                authorization = "turn"
                Decision.ALLOW_ONCE
            } else {
                val bound = context
                val goal = if (bound != null && goalIdentity) hostGoal()?.takeIf { it.sessionId == bound.sessionId } else null
                if (risk == ShellRisk.LOW && bound != null && goal != null && bound.grants.accept(goal, backend, uid)) {
                    authorization = "goal"
                    Decision.ALLOW_ONCE
                } else {
                    val active = goal?.takeIf { it.active }
                    val sentence = if (active != null) {
                        ui.get("phone_shell_confirm_goal",
                            "执行 Android 系统命令（%1\$s，UID %2\$s）。「当前 Goal 全程允许」只放行这个 Goal（%3\$s）的固定点击、滑动、少量按键和屏幕尺寸查询；其他 Shell 命令遵循原确认设置。修改、暂停或结束 Goal 后需重新授权。\n\n%4\$s",
                            backend, uid.toString(), active.shortId, request.command) // l10n:keep test default
                    } else {
                        ui.get("phone_shell_confirm",
                            "执行 Android 系统命令（%1\$s，UID %2\$s）。这可能修改系统或应用数据；屏幕操作的免确认不适用：\n\n%3\$s",
                            backend, uid.toString(), request.command) // l10n:keep test default
                    }
                    val prompt = ConfirmRequest(sentence, appLabel = null, packageName = null, firstInApp = false, owner = owner,
                        goal = active?.let { ConfirmGoal(it.sessionId, it.goalId, it.shortId, it.objective) })
                    val decision = scope.userWait { if (live()) gate()?.confirm(prompt) ?: Decision.UNAVAILABLE else Decision.STOP }
                    if (!live()) return@execute Decision.STOP
                    when (decision) {
                        Decision.ALLOW_APP_FOR_TASK -> {
                            tasks.confirmIfCurrent(owner, grant = PhoneTasks.grantKey(null, grantName))
                            authorization = "turn"
                        }
                        Decision.ALLOW_GOAL -> {
                            if (bound == null || active == null) return@execute Decision.DENY
                            val current = try { bound.goal(active.sessionId) } catch (_: RuntimeException) { null }
                            if (current != active || !live()) return@execute Decision.STOP
                            bound.grants.authorize(active, backend, uid)
                            authorization = "goal"
                        }
                        Decision.ALLOW_ONCE -> authorization = "once"
                        else -> Unit
                    }
                    if (live()) decision else Decision.STOP
                }
            }
        }
        val attributed = if (authorization == null) result else result + (AUTHORIZATION to authorization)
        return if (attributed["errorCode"] == "confirmationTimeout")
            attributed + ("message" to "用户未回应确认卡；命令没有执行。") else attributed // l10n:keep agent tool result
    }
}
