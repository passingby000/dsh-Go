package io.github.ccch1mneyyy.dsh_app.phone.goal

import java.util.Base64

/** Commands outside this deliberately small gesture set use ordinary confirmation. */
enum class ShellRisk { LOW, HIGH }

/**
 * A Goal grant is for routine input, not arbitrary shell. Accept the complete command in a
 * literal shape; no quoting, shell operators, file paths, free-form text or random event streams.
 * Use the phone screen tool for observation rather than letting a shell write screenshot files.
 */
object ShellCommandPolicy {
    private const val COORD = "[0-9]{1,5}"
    private val tap = Regex("input (?:touchscreen )?tap $COORD $COORD")
    private val swipe = Regex("input (?:touchscreen )?swipe $COORD $COORD $COORD $COORD(?: [0-9]{1,4})?")
    private val key = Regex("input keyevent (?:3|4|19|20|21|22|23|224|KEYCODE_(?:HOME|BACK|DPAD_(?:UP|DOWN|LEFT|RIGHT|CENTER)|WAKEUP))")

    fun risk(command: String): ShellRisk =
        if (tap.matches(command) || swipe.matches(command) || key.matches(command) ||
            command == "wm size" || command == "wm density") ShellRisk.LOW else ShellRisk.HIGH
}

/** Host-reported facts about one session's goal; native never infers or edits these. */
data class GoalSnapshot(
    val sessionId: String,
    val goalId: String,
    val revision: Long,
    val objective: String,
    /** Host phase name: active / paused / blocked / complete. */
    val phase: String,
    val activation: String? = null,
) {
    val active: Boolean get() = phase == "active" && activation == "armed"

    val shortId: String get() = if (goalId.length <= 8) goalId else goalId.substring(0, 8)

    /** First line of the objective, clipped for a button/sentence. */
    fun label(): String = objective.lineSequence().firstOrNull()?.trim()?.take(80).orEmpty()
}

/**
 * The single stored authorization: this session's active goal, this backend and this real UID.
 * Revision and objective are the version of the Goal the user approved.
 */
data class GoalShellGrant(
    val sessionId: String,
    val goalId: String,
    val revision: Long,
    val objective: String,
    val backend: String,
    val uid: Int,
    val createdAtMs: Long,
    val lastUsedMs: Long,
)

/** Verbatim record storage, one encoded record per sessionId. The native adapter uses prefs. */
interface GrantStore {
    fun load(): Map<String, String>
    fun save(records: Map<String, String>)
}

/** A grant record as the `status` reply carries it (design §5). */
fun GoalShellGrant.toWireMap(): Map<String, Any?> = linkedMapOf(
    "sessionId" to sessionId,
    "goalId" to goalId,
    "revision" to revision,
    "objective" to objective,
    "backend" to backend,
    "uid" to uid,
    "createdAtMs" to createdAtMs,
    "lastUsedMs" to lastUsedMs,
)

/**
 * The stored goal-scope authorization (design §4).
 *
 * One record per session. Every read validates the record; a corrupt, truncated or contradictory
 * record is treated as absent (fail closed), never repaired into authority. Server-side truth is
 * supplied by the caller as [GoalSnapshot]s, so this class is pure Kotlin and JVM-testable.
 */
class GoalShellGrants(
    private val store: GrantStore,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    /**
     * Serializes every read-modify-write. Shell calls run on phone-control workers while the
     * settings page revokes on the main thread: without this lock a revoke that lands between an
     * accept's load and its save could be overwritten by the stale record again.
     */
    private val lock = Any()

    /** Stores (or replaces) this session's grant for exactly this goal. */
    fun authorize(goal: GoalSnapshot, backend: String, uid: Int): GoalShellGrant = synchronized(lock) {
        val now = clock()
        val previous = records()[goal.sessionId]
        val record = GoalShellGrant(
            sessionId = goal.sessionId,
            goalId = goal.goalId,
            revision = goal.revision,
            objective = goal.objective,
            backend = backend,
            uid = uid,
            // A re-authorization of the same goal keeps its original creation time.
            createdAtMs = previous?.takeIf { it.goalId == goal.goalId }?.createdAtMs ?: now,
            lastUsedMs = now,
        )
        if (valid(record)) {
            val records = records().toMutableMap()
            records[record.sessionId] = record
            persist(records)
        }
        record
    }

    fun grant(sessionId: String): GoalShellGrant? = synchronized(lock) { records()[sessionId] }

    fun all(): List<GoalShellGrant> = synchronized(lock) { records().values.sortedBy { it.createdAtMs } }

    fun revoke(sessionId: String): Boolean = synchronized(lock) {
        val records = records()
        if (records.remove(sessionId) == null) return false
        persist(records)
        true
    }

    fun revokeAll(): Int = synchronized(lock) {
        val records = records()
        if (records.isNotEmpty()) persist(emptyMap())
        records.size
    }

    /**
     * True when this exact goal, backend and real UID still hold the stored authorization.
     * An edited, replaced or inactive Goal and any backend identity change invalidate the record.
     */
    fun accept(goal: GoalSnapshot, backend: String, uid: Int): Boolean = synchronized(lock) {
        val record = records()[goal.sessionId] ?: return false
        if (record.goalId != goal.goalId || record.revision != goal.revision ||
            record.objective != goal.objective || !goal.active || record.backend != backend || record.uid != uid) {
            revoke(goal.sessionId)
            return false
        }
        val updated = record.copy(lastUsedMs = clock())
        if (valid(updated)) {
            val records = records().toMutableMap()
            records[updated.sessionId] = updated
            persist(records)
        }
        true
    }

    /**
     * Drops records the Host positively contradicts: another goal id, or a known non-active phase.
     * A null [current] result means "unknown" (no goal, a failed or timed-out bridge, or the engine
     * gone) and an exception means the same, so both keep the record; [accept] still refuses to
     * grant anything without a matching active snapshot. Returns the number of removed records.
     */
    fun reconcile(current: (String) -> GoalSnapshot?): Int = synchronized(lock) {
        val records = records()
        val kept = LinkedHashMap<String, GoalShellGrant>()
        for ((sessionId, record) in records) {
            val snapshot = try {
                current(sessionId)
            } catch (_: RuntimeException) {
                kept[sessionId] = record
                continue
            }
            val contradicted = snapshot != null &&
                (snapshot.sessionId != sessionId || snapshot.goalId != record.goalId ||
                    snapshot.revision != record.revision || snapshot.objective != record.objective || !snapshot.active)
            if (!contradicted) kept[sessionId] = record
        }
        val removed = records.size - kept.size
        if (removed > 0) persist(kept)
        removed
    }

    // ── storage codec ───────────────────────────────────────────────────────────
    // One record is one line: v1 <US> sessionId <US> goalId <US> revision <US> Base64(objective)
    // <US> backend <US> uid <US> createdAtMs <US> lastUsedMs. Any parse error drops the record.

    private fun records(): MutableMap<String, GoalShellGrant> {
        val out = LinkedHashMap<String, GoalShellGrant>()
        for ((key, encoded) in store.load()) {
            val record = decode(encoded) ?: continue
            if (record.sessionId != key) continue
            out[record.sessionId] = record
        }
        return out
    }

    private fun persist(records: Map<String, GoalShellGrant>) {
        val encoded = LinkedHashMap<String, String>()
        for ((sessionId, record) in records) if (valid(record)) encoded[sessionId] = encode(record)
        store.save(encoded)
    }

    private fun encode(record: GoalShellGrant): String = listOf(
        FORMAT,
        record.sessionId,
        record.goalId,
        record.revision.toString(),
        Base64.getEncoder().encodeToString(record.objective.toByteArray(Charsets.UTF_8)),
        record.backend,
        record.uid.toString(),
        record.createdAtMs.toString(),
        record.lastUsedMs.toString(),
    ).joinToString(SEPARATOR.toString())

    private fun decode(encoded: String?): GoalShellGrant? {
        if (encoded == null || encoded.length > MAX_RECORD_CHARS) return null
        val parts = encoded.split(SEPARATOR)
        if (parts.size != FIELD_COUNT || parts[0] != FORMAT) return null
        val sessionId = parts[1]
        val goalId = parts[2]
        val revision = parts[3].toLongOrNull() ?: return null
        val objective = try {
            String(Base64.getDecoder().decode(parts[4]), Charsets.UTF_8)
        } catch (_: IllegalArgumentException) {
            return null
        }
        val backend = parts[5]
        val uid = parts[6].toIntOrNull() ?: return null
        val createdAtMs = parts[7].toLongOrNull() ?: return null
        val lastUsedMs = parts[8].toLongOrNull() ?: return null
        val record = GoalShellGrant(sessionId, goalId, revision, objective, backend, uid, createdAtMs, lastUsedMs)
        return record.takeIf { valid(it) }
    }

    private fun valid(record: GoalShellGrant): Boolean =
        record.sessionId.isNotBlank() && record.sessionId.length <= MAX_ID_CHARS && !record.sessionId.contains(SEPARATOR) &&
            record.goalId.isNotBlank() && record.goalId.length <= MAX_ID_CHARS && !record.goalId.contains(SEPARATOR) &&
            record.revision >= 0 &&
            record.objective.length <= MAX_OBJECTIVE_CHARS &&
            record.backend.isNotBlank() && record.backend.length <= MAX_BACKEND_CHARS && !record.backend.contains(SEPARATOR) &&
            record.uid >= 0 && record.createdAtMs >= 0 && record.lastUsedMs >= 0

    companion object {
        private const val FORMAT = "v1"
        private const val SEPARATOR = '\u0001'
        private const val FIELD_COUNT = 9
        private const val MAX_ID_CHARS = 512
        private const val MAX_OBJECTIVE_CHARS = 8_000
        private const val MAX_BACKEND_CHARS = 32
        private const val MAX_RECORD_CHARS = 64_000
    }
}

/** Strict codec for the native→Dart `current` request and Dart→native reply (design §5). */
object GoalSnapshotWire {
    const val VERSION = 1

    /** Phase names accepted from the Host; anything else is treated as "no goal". */
    private val PHASES = setOf("active", "paused", "blocked", "complete")
    private val ACTIVATIONS = setOf("armed", "disarmed")

    fun request(sessionId: String): Map<String, Any?> = linkedMapOf(
        "v" to VERSION,
        "sessionId" to sessionId,
    )

    /** Parses a Dart reply, dropping anything that is not exactly one well-formed snapshot. */
    fun parse(payload: Any?, expectedSessionId: String? = null): GoalSnapshot? {
        val map = payload as? Map<*, *> ?: return null
        val version = when (val raw = map["v"]) {
            is Int -> raw
            is Long -> if (raw in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong()) raw.toInt() else return null
            else -> return null
        }
        if (version != VERSION) return null
        val sessionId = text(map["sessionId"], 512) ?: return null
        val goalId = text(map["goalId"], 512) ?: return null
        val revision = when (val raw = map["revision"]) {
            is Int -> raw.toLong()
            is Long -> raw
            else -> return null
        }
        if (revision < 0) return null
        val objective = text(map["objective"], 8_000) ?: return null
        val phase = text(map["phase"], 32) ?: return null
        if (phase !in PHASES) return null
        val activation = when (val raw = map["activation"]) {
            null -> null
            is String -> raw.takeIf { it in ACTIVATIONS } ?: return null
            else -> return null
        }
        if (expectedSessionId != null && sessionId != expectedSessionId) return null
        return GoalSnapshot(sessionId, goalId, revision, objective, phase, activation)
    }

    private fun text(value: Any?, max: Int): String? = (value as? String)
        ?.takeIf { it.isNotBlank() && it.length <= max && !it.contains('\u0001') }
}
