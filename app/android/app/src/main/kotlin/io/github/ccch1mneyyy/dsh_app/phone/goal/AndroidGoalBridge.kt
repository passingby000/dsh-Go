package io.github.ccch1mneyyy.dsh_app.phone.goal

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * [GrantStore] backed by a private SharedPreferences file, so an authorization outlives turns,
 * context compaction and an app restart. One key per session; values are opaque encoded records
 * (see [GoalShellGrants]); a read never trusts a stored value without decoding it again.
 */
class PrefsGrantStore(context: Context) : GrantStore {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    override fun load(): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for ((key, value) in prefs.all) {
            if (!key.startsWith(KEY_PREFIX)) continue
            if (value is String) out[key.substring(KEY_PREFIX.length)] = value
        }
        return out
    }

    override fun save(records: Map<String, String>) {
        val edit = prefs.edit()
        for (key in prefs.all.keys) if (key.startsWith(KEY_PREFIX)) edit.remove(key)
        for ((sessionId, value) in records) edit.putString(KEY_PREFIX + sessionId, value)
        // Synchronous commit: a grant the person just made must not die with the process.
        edit.commit()
    }

    private companion object {
        const val PREFS = "goal-shell-grants-v1"
        const val KEY_PREFIX = "grant:"
    }
}

/**
 * The native side of MethodChannel `dsh/goal-shell` (design §5).
 *
 * Dart → native: `status` and `revoke` (handled here, on the platform main thread).
 * native → Dart: `current` asks the Host for one session's goal projection. That call is posted to
 * the main thread and the worker that needs it waits on a latch for at most [CURRENT_TIMEOUT_MS];
 * any missing engine, channel error, malformed or contradictory reply yields null
 * ("no goal", design §2.4 fail-closed).
 *
 * [attach]/[detach] are called from [io.github.ccch1mneyyy.dsh_app.phone.PhonePlugin] on the main
 * thread; [current] is called from phone-control workers only.
 */
class AndroidGoalBridge(
    private val grants: GoalShellGrants,
    private val main: Handler = Handler(Looper.getMainLooper()),
) : MethodChannel.MethodCallHandler {
    @Volatile private var channel: MethodChannel? = null

    /** Binds this bridge to a freshly created channel; called once per engine attach. */
    fun attach(channel: MethodChannel) {
        this.channel = channel
        channel.setMethodCallHandler(this)
    }

    /** Removes the Dart↔native handler; a later [current] returns null instead of calling into Dart. */
    fun detach() {
        val previous = channel
        channel = null
        previous?.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(statusReply())
            "revoke" -> {
                val arguments = call.arguments
                if (arguments != null && arguments !is Map<*, *>) {
                    result.error("invalidArguments", "revoke expects a map", null)
                    return
                }
                val sessionId = (arguments as? Map<*, *>)?.get("sessionId") as? String
                val removed = if (sessionId == null) grants.revokeAll() else if (grants.revoke(sessionId)) 1 else 0
                result.success(linkedMapOf("v" to GoalSnapshotWire.VERSION, "removed" to removed))
            }
            else -> result.notImplemented()
        }
    }

    /** The stored authorizations, for the settings section and its 撤销 button. */
    fun statusReply(): Map<String, Any?> = linkedMapOf(
        "v" to GoalSnapshotWire.VERSION,
        "grants" to grants.all().map { it.toWireMap() },
    )

    /**
     * Asks Dart for the Host's goal projection of one session. Worker threads only: the reply is
     * delivered on the main thread, where this method must never block. Null when the engine is
     * gone, the call throws or does not answer within [CURRENT_TIMEOUT_MS].
     */
    fun current(sessionId: String?): GoalSnapshot? {
        if (sessionId.isNullOrBlank()) return null
        val target = channel ?: return null
        // Blocking the main thread on a reply that must be delivered on it would deadlock.
        if (Looper.myLooper() == Looper.getMainLooper()) return null
        val latch = CountDownLatch(1)
        val reply = AtomicReference<Any?>(null)
        val posted = main.post {
            try {
                target.invokeMethod("current", GoalSnapshotWire.request(sessionId), object : MethodChannel.Result {
                    override fun success(value: Any?) {
                        reply.set(value)
                        latch.countDown()
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        latch.countDown()
                    }

                    override fun notImplemented() {
                        latch.countDown()
                    }
                })
            } catch (_: Throwable) {
                latch.countDown()
            }
        }
        if (!posted) return null
        val answered = try {
            latch.await(CURRENT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        if (!answered) return null
        return GoalSnapshotWire.parse(reply.get(), expectedSessionId = sessionId)
    }

    companion object {
        /** Dart must answer in 2500 ms; native gives up a little later (design §5). */
        const val CURRENT_TIMEOUT_MS = 3_000L
    }
}
