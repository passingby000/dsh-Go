package io.github.ccch1mneyyy.dsh_app.phone.goal

import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Pure-JVM checks for the Goal-scope shell authorization (design §3/§4, T01–T13).
 *
 * No JUnit: run through toolchain/run-kotlin-tests.sh, or through [GoalShellGrantsTest] under
 * Gradle. A failed check throws and the process exits non-zero.
 */
fun main() {
    GoalShellGrantsChecks.run()
}

object GoalShellGrantsChecks {
    private const val US = "\u0001"
    private const val DOLLAR = "\u0024"
    private const val TICK = "\u0060"

    private class MemoryStore : GrantStore {
        var records: Map<String, String> = emptyMap()
        override fun load(): Map<String, String> = records
        override fun save(records: Map<String, String>) {
            this.records = records
        }
    }

    /**
     * A store that can hold one save() open, so a revoke can be interleaved between an
     * accept's load and its save (T09: "撤销后下一次调用重新审批").
     */
    private class BlockingStore : GrantStore {
        @Volatile var records: Map<String, String> = emptyMap()
        @Volatile var blockNextSave = false
        val saveEntered = CountDownLatch(1)
        val releaseSave = CountDownLatch(1)
        override fun load(): Map<String, String> = records
        override fun save(records: Map<String, String>) {
            if (blockNextSave) {
                blockNextSave = false
                saveEntered.countDown()
                releaseSave.await(5, TimeUnit.SECONDS)
            }
            this.records = records
        }
    }

    private fun fail(message: String): Nothing = throw AssertionError(message)

    private fun expect(condition: Boolean, message: String) {
        if (!condition) fail(message)
    }

    private fun <T> expectEquals(expected: T, actual: T, message: String) {
        if (expected != actual) fail(message + ": expected <" + expected + "> but was <" + actual + ">")
    }

    private fun snap(sessionId: String = "session-1", goalId: String = "goal-1",
                     phase: String = "active", revision: Long = 1L,
                     objective: String = "finish the task"): GoalSnapshot =
        GoalSnapshot(sessionId, goalId, revision, objective, phase, "armed")

    @JvmStatic
    fun run() {
        goalSnapshots()
        riskWhitelist()
        riskRefusals()
        authorizationLifecycle()
        grantValidation()
        concurrentRevoke()
        serialization()
        goalWire()
        println("GoalShellGrantsChecks: all checks passed")
    }

    // GoalSnapshot

    private fun goalSnapshots() {
        val goal = snap(goalId = "0123456789abcdef", objective = "  first line  " + "\n" + "second line")
        expect(goal.active, "active and armed")
        expect(!goal.copy(activation = "disarmed").active, "disarmed does not inherit")
        expect(!goal.copy(activation = null).active, "missing activation does not inherit")
        expect(!goal.copy(phase = "paused").active, "paused is not active")
        expect(!goal.copy(phase = "complete").active, "complete is not active")
        expect(!goal.copy(phase = "blocked").active, "blocked is not active")
        expectEquals("01234567", goal.shortId, "short id is the first 8 chars")
        expectEquals("goal-1", snap().shortId, "short id keeps an already short id")
        expectEquals("first line", goal.label(), "label is the trimmed first line")
        expectEquals(80, snap(objective = "x".repeat(200)).label().length, "label is capped at 80 chars")
        expectEquals("", snap(objective = "").label(), "empty objective label")
    }

    // ShellCommandPolicy: LOW

    private fun lowCase(command: String) =
        expectEquals(ShellRisk.LOW, ShellCommandPolicy.risk(command), "expected LOW: " + command)

    private fun riskWhitelist() {
        lowCase("input keyevent 3")
        lowCase("input keyevent KEYCODE_BACK")
        lowCase("input tap 100 200")
        lowCase("input touchscreen tap 10 20")
        lowCase("input swipe 1 2 3 4")
        lowCase("input touchscreen swipe 1 2 3 4 500")
        lowCase("wm size")
        lowCase("wm density")
    }

    // ShellCommandPolicy: HIGH

    private fun highCase(command: String) =
        expectEquals(ShellRisk.HIGH, ShellCommandPolicy.risk(command), "expected HIGH: " + command)

    private fun riskRefusals() {
        highCase("")
        highCase("   ")
        highCase("pm list packages")
        highCase("input text hello")
        highCase("input keyevent 26")
        highCase("input keyevent 3; input keyevent 4")
        highCase("input swipe 1 2 3 4 12345")
        highCase("input -d 0 tap 10 20")
        highCase("screencap -p /sdcard/shot.png")
        highCase("dumpsys battery")
        highCase("cat /sdcard/a")
        highCase("monkey -p com.example.app 100")
        highCase("am start -a android.intent.action.VIEW")
        highCase("cmd statusbar expand-notifications")
        highCase("settings put global x 1")
        highCase("setprop x y")
        highCase("svc wifi enable")
        highCase("content query --uri content://x")
        highCase("sqlite3 /data/x")
        highCase("rm -rf /sdcard/x")
        highCase("mv a b")
        highCase("cp a b")
        highCase("mkdir /sdcard/x")
        highCase("chmod 777 /sdcard/x")
        highCase("chown 0 0 /x")
        highCase("dd if=/dev/zero of=/x")
        highCase("ln -s a b")
        highCase("mount")
        highCase("reboot")
        highCase("su -c id")
        highCase("sh -c id")
        highCase("bash -c id")
        highCase("toybox id")
        highCase("eval id")
        highCase("install a b")
        highCase("uninstall com.x")
        highCase("clear")
        highCase("force-stop com.x")
        highCase("input keyevent 3 & input keyevent 4")
        highCase("input keyevent 3" + "\n" + "input keyevent 4")
        highCase("echo " + DOLLAR + "(rm -rf /)")
        highCase("echo " + TICK + "id" + TICK)
        highCase("echo " + DOLLAR + "{HOME}")
        highCase("echo \"" + DOLLAR + "(id)\"")
        highCase("echo \"" + TICK + "id" + TICK + "\"")
        highCase("cat /x > /sdcard/out")
        highCase("cat /x >> /dev/null")
        highCase("cat < /x")
        highCase("cat 2>&1")
        highCase("cat 1>/dev/null")
        highCase("ls; rm -rf /")
        highCase("ls && rm x")
        highCase("ls | rm x")
        highCase("unknowncmd")
        highCase("/system/bin/screencap -p /x")
        highCase("input shell id")
        highCase("top -n 2")
        highCase("wm size 1080x1920")
        highCase("settings get")
        highCase("screencap -p")
        highCase("monkey -p com.x")
        highCase("monkey -p com.x -s 42 10")
        highCase("monkey --throttle 100 10")
        highCase("monkey 100")
        highCase("screencap")
        highCase("screencap -p shot.png")
        highCase("screencap -p /data/data/com.x/shot.png")
        highCase("screencap -p /sdcard/../data/x.png")
        highCase("screencap -p /storage/emulated/0/../../data/x.png")
        highCase("screencap -p /sdcard/dir/../shot.png")
        highCase("screencap -p /sdcard/*.png")
        highCase("screencap -p /sdcard/{..,x}/y.png")
        highCase("echo 'unterminated")
        highCase("echo \"unterminated")
        highCase("cat /x 1>/dev/null")
        highCase("eval")
        highCase("input")
        highCase("echo hi " + "\\")
        highCase("ls |& grep foo")
    }

    // authorize / accept / revoke

    private fun authorizationLifecycle() {
        var now = 1_000L
        val store = MemoryStore()
        val grants = GoalShellGrants(store, clock = { now })
        val goal = snap()

        expect(!grants.accept(goal, "shizuku", 2000), "no grant yet")
        expectEquals(null, grants.grant(goal.sessionId), "no grant recorded")

        val record = grants.authorize(goal, "shizuku", 2000)
        expectEquals("session-1", record.sessionId, "authorized session")
        expectEquals("goal-1", record.goalId, "authorized goal")
        expectEquals(1_000L, record.createdAtMs, "createdAt from clock")
        expectEquals(record, grants.grant(goal.sessionId), "grant round-trips in memory")
        expectEquals(listOf(record), grants.all(), "all() lists the record")

        // A second authorization of the same session replaces (never adds) its record.
        now = 1_100L
        grants.authorize(goal.copy(revision = 2L, objective = "edited"), "shizuku", 2000)
        expectEquals(1, grants.all().size, "one record per session")
        expectEquals(1_000L, grants.grant(goal.sessionId)?.createdAtMs, "same goal keeps createdAt")
        expectEquals(2L, grants.grant(goal.sessionId)?.revision, "revision refreshed")

        // Happy path: matching goal + identity, lastUsed advances.
        now = 2_000L
        val edited = goal.copy(revision = 2L, objective = "edited")
        expect(grants.accept(edited, "shizuku", 2000), "matching grant accepts")
        expectEquals(2_000L, grants.grant(goal.sessionId)?.lastUsedMs, "lastUsed advanced")

        // Once invalidated, returning to the previous identity/version does not revive a grant.
        for ((backend, uid) in listOf("adb" to 2000, "shizuku" to 0)) {
            grants.authorize(edited, "shizuku", 2000)
            expect(!grants.accept(edited, backend, uid), "other backend or UID refuses")
            expectEquals(null, grants.grant(goal.sessionId), "identity mismatch removes the grant")
        }
        for (changed in listOf(edited.copy(revision = 3L), edited.copy(objective = "changed"),
                edited.copy(activation = "disarmed"), edited.copy(activation = null))) {
            grants.authorize(edited, "shizuku", 2000)
            expect(!grants.accept(changed, "shizuku", 2000), "invalid Goal version or activation")
            expectEquals(null, grants.grant(goal.sessionId), "Goal change removes the grant")
        }
        grants.authorize(goal, "shizuku", 2000)

        // Every non-active phase refuses and drops the record.
        for (phase in listOf("paused", "blocked", "complete")) {
            val phaseStore = MemoryStore()
            val phaseGrants = GoalShellGrants(phaseStore, clock = { 1L })
            phaseGrants.authorize(goal, "shizuku", 2000)
            expect(!phaseGrants.accept(goal.copy(phase = phase), "shizuku", 2000), "phase " + phase + " refuses")
            expectEquals(null, phaseGrants.grant(goal.sessionId), "phase " + phase + " drops the record")
        }

        // A changed goal id refuses and drops the record.
        val replacedStore = MemoryStore()
        val replaced = GoalShellGrants(replacedStore, clock = { 1L })
        replaced.authorize(goal, "shizuku", 2000)
        expect(!replaced.accept(goal.copy(goalId = "goal-2"), "shizuku", 2000), "replaced goal refuses")
        expectEquals(null, replaced.grant(goal.sessionId), "replaced goal drops the record")

        // Another session never inherits.
        val sessionStore = MemoryStore()
        val sessionGrants = GoalShellGrants(sessionStore, clock = { 1L })
        sessionGrants.authorize(goal, "shizuku", 2000)
        expect(!sessionGrants.accept(goal.copy(sessionId = "session-2", goalId = "goal-2"), "shizuku", 2000),
            "other session refuses")
        expect(sessionGrants.grant(goal.sessionId) != null, "other session keeps the first record")

        // Revoke.
        expect(!sessionGrants.revoke("session-2"), "revoke unknown returns false")
        expect(sessionGrants.revoke("session-1"), "revoke known returns true")
        expectEquals(null, sessionGrants.grant("session-1"), "revoked record is gone")

        // revokeAll counts every record.
        val manyStore = MemoryStore()
        val many = GoalShellGrants(manyStore, clock = { 1L })
        many.authorize(goal, "shizuku", 2000)
        many.authorize(goal.copy(sessionId = "session-2", goalId = "goal-2"), "shizuku", 2000)
        expectEquals(2, many.revokeAll(), "revokeAll counts records")
        expectEquals(0, many.all().size, "revokeAll empties the store")
        expectEquals(0, many.revokeAll(), "revokeAll on empty is zero")
    }

    // reconcile and fail-closed validation

    /**
     * A revoke that lands during an in-flight accept must win. Without the store lock, accept's
     * stale (pre-revoke) snapshot is saved after revoke and the authorization comes back to life.
     */
    private fun concurrentRevoke() {
        val store = BlockingStore()
        val grants = GoalShellGrants(store) { 42L }
        grants.authorize(snap(), "shizuku", 2000)
        store.blockNextSave = true
        val acceptThread = Thread {
            expect(grants.accept(snap(), "shizuku", 2000), "accept hits before the revoke")
        }.apply { isDaemon = true; start() }
        expect(store.saveEntered.await(5, TimeUnit.SECONDS), "accept reached its save")
        val revokeThread = Thread { grants.revoke("session-1") }.apply { isDaemon = true; start() }
        // Give an unsynchronized revoke time to finish inside the held-open save.
        Thread.sleep(150)
        store.releaseSave.countDown()
        acceptThread.join(5_000)
        revokeThread.join(5_000)
        expectEquals(null, grants.grant("session-1"), "a revoke during an in-flight accept stays effective")
    }

    private fun grantValidation() {
        val store = MemoryStore()
        val grants = GoalShellGrants(store, clock = { 5L })
        grants.authorize(snap(), "shizuku", 2000)
        grants.authorize(snap(sessionId = "session-2", goalId = "goal-2"), "adb", 2000)
        grants.authorize(snap(sessionId = "session-3", goalId = "goal-3"), "shizuku", 2000)

        // Matching active host fact keeps the record; a null answer and an exception are both
        // "unknown" (a failed bridge must not delete a grant the person just made) and keep it too.
        val removed = grants.reconcile { sessionId ->
            when (sessionId) {
                "session-1" -> snap()
                "session-2" -> null
                else -> throw IllegalStateException("bridge down")
            }
        }
        expectEquals(0, removed, "reconcile keeps records when the Host answer is unknown")
        expect(grants.grant("session-1") != null, "reconcile keeps matching active goal")
        expect(grants.grant("session-2") != null, "null Host answer is unknown, not a contradiction")
        expect(grants.grant("session-3") != null, "reconcile keeps records when the query throws")

        // Another goal id for the same session is a contradiction.
        val movedStore = MemoryStore()
        val moved = GoalShellGrants(movedStore, clock = { 5L })
        moved.authorize(snap(), "shizuku", 2000)
        expectEquals(1, moved.reconcile { snap(goalId = "goal-9") }, "reconcile removes a replaced goal")
        expectEquals(null, moved.grant("session-1"), "replaced goal record is gone")

        // Non-active host phase is a contradiction.
        val pausedStore = MemoryStore()
        val paused = GoalShellGrants(pausedStore, clock = { 5L })
        paused.authorize(snap(), "shizuku", 2000)
        expectEquals(1, paused.reconcile { snap(phase = "complete") }, "reconcile removes a completed goal")
        expectEquals(null, paused.grant("session-1"), "completed goal record is gone")

        // A snapshot naming another session is a contradiction too.
        val otherStore = MemoryStore()
        val other = GoalShellGrants(otherStore, clock = { 5L })
        other.authorize(snap(), "shizuku", 2000)
        expectEquals(1, other.reconcile { snap(sessionId = "session-9") }, "reconcile removes a foreign session")
        expectEquals(null, other.grant("session-1"), "foreign session record is gone")

        // Invalid records are never stored (fail closed).
        val invalidStore = MemoryStore()
        val invalid = GoalShellGrants(invalidStore, clock = { 5L })
        invalid.authorize(snap(sessionId = ""), "shizuku", 2000)
        invalid.authorize(snap(goalId = "g", objective = "x".repeat(8_001)), "shizuku", 2000)
        invalid.authorize(snap(), "shizuku", -1)
        invalid.authorize(snap(), "", 2000)
        expectEquals(0, invalid.all().size, "invalid grants are not persisted")
    }

    // serialization

    private fun serialization() {
        val store = MemoryStore()
        val grants = GoalShellGrants(store, clock = { 10L })
        val objective = "目标：赚钱" + "\n" + "second line" + "\t" + "with tab"
        val record = grants.authorize(snap(objective = objective, revision = 7L), "shizuku", 2000)
        expectEquals(1, store.records.size, "one encoded record")
        val raw = store.records.getValue("session-1")
        expect(!raw.contains('\n'), "record is a single line")

        val reopened = GoalShellGrants(store, clock = { 20L })
        val loaded = reopened.grant("session-1") ?: fail("stored record decodes")
        expectEquals(record, loaded, "decoded record equals the authorized one")
        expectEquals(objective, loaded.objective, "unicode objective round-trips")
        expectEquals("shizuku", loaded.backend, "backend round-trips")
        expectEquals(2000, loaded.uid, "uid round-trips")

        fun corrupt(mutate: (List<String>) -> List<String>): Map<String, String> {
            val parts = raw.split(US)
            return mapOf("session-1" to mutate(parts).joinToString(US))
        }

        val validParts = raw.split(US)
        val corruptions = listOf(
            mapOf("session-1" to "garbage"),
            mapOf("session-1" to ""),
            corrupt { it.dropLast(1) },
            corrupt { it + "extra" },
            corrupt { listOf("v2") + it.drop(1) },
            corrupt { listOf(it[0], "", it[2], it[3], it[4], it[5], it[6], it[7], it[8]) },
            corrupt { listOf(it[0], it[1], it[2], "notanumber", it[4], it[5], it[6], it[7], it[8]) },
            corrupt { listOf(it[0], it[1], it[2], it[3], "!!!notbase64!!!", it[5], it[6], it[7], it[8]) },
            corrupt { listOf(it[0], it[1], it[2], it[3], Base64.getEncoder().encodeToString(ByteArray(9_000)), it[5], it[6], it[7], it[8]) },
            corrupt { listOf(it[0], it[1], it[2], it[3], it[4], "", it[6], it[7], it[8]) },
            corrupt { listOf(it[0], it[1], it[2], it[3], it[4], it[5], "-1", it[7], it[8]) },
            corrupt { listOf(it[0], it[1], it[2], it[3], it[4], it[5], it[6], "-5", it[8]) },
            mapOf("different-session" to validParts.joinToString(US)),
            mapOf("session-1" to "v1".padEnd(70_000, 'x')),
        )
        for (corruption in corruptions) {
            val corruptStore = MemoryStore()
            corruptStore.records = corruption
            val reopenedCorrupt = GoalShellGrants(corruptStore, clock = { 1L })
            expectEquals(0, reopenedCorrupt.all().size, "corrupt record is dropped: " + corruption.keys)
            expectEquals(null, reopenedCorrupt.grant("session-1"), "corrupt record grants nothing")
            expect(!reopenedCorrupt.accept(snap(), "shizuku", 2000), "corrupt record cannot authorize")
        }
    }

    // native-to-Dart goal codec

    private fun goalWire() {
        expectEquals(linkedMapOf<String, Any?>("v" to 1, "sessionId" to "s1"),
            GoalSnapshotWire.request("s1"), "current request shape")

        val wire = linkedMapOf<String, Any?>(
            "v" to 1, "sessionId" to "s1", "goalId" to "g1", "revision" to 3,
            "objective" to "do it", "phase" to "active", "activation" to "armed",
        )
        val parsed = GoalSnapshotWire.parse(wire) ?: fail("valid payload parses")
        expectEquals(GoalSnapshot("s1", "g1", 3L, "do it", "active", "armed"), parsed, "parsed snapshot")

        expect(GoalSnapshotWire.parse(wire, expectedSessionId = "s1") != null, "matching session parses")
        expectEquals(null, GoalSnapshotWire.parse(wire, expectedSessionId = "s2"), "other session is rejected")

        val withoutActivation = wire.toMutableMap().apply { remove("activation") }
        expectEquals(null, GoalSnapshotWire.parse(withoutActivation)?.activation, "activation may be absent")

        for (phase in listOf("active", "paused", "blocked", "complete"))
            expect(GoalSnapshotWire.parse(wire + ("phase" to phase)) != null, "phase " + phase + " parses")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("phase" to "stopped")), "unknown phase is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("activation" to "idle")), "unknown activation is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("v" to 2)), "other wire version is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("v" to "1")), "string version is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("revision" to "3")), "string revision is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("revision" to -1)), "negative revision is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("sessionId" to 1)), "non-string session is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("goalId" to "")), "blank goal id is rejected")
        expectEquals(null, GoalSnapshotWire.parse(wire + ("objective" to "x".repeat(8_001))), "oversized objective is rejected")
        expectEquals(null, GoalSnapshotWire.parse(null), "null reply is no goal")
        expectEquals(null, GoalSnapshotWire.parse(listOf(wire)), "list reply is no goal")
        expectEquals(null, GoalSnapshotWire.parse(emptyMap<String, Any?>()), "empty reply is no goal")
        expectEquals(3L, GoalSnapshotWire.parse(wire + ("revision" to 3L))?.revision, "long revision parses")

        val wireMap = GoalShellGrant("s1", "g1", 3L, "do it", "shizuku", 2000, 10L, 20L).toWireMap()
        expectEquals("s1", wireMap["sessionId"], "wire session")
        expectEquals("g1", wireMap["goalId"], "wire goal")
        expectEquals(3L, wireMap["revision"], "wire revision")
        expectEquals("do it", wireMap["objective"], "wire objective")
        expectEquals("shizuku", wireMap["backend"], "wire backend")
        expectEquals(2000, wireMap["uid"], "wire uid")
        expectEquals(10L, wireMap["createdAtMs"], "wire createdAt")
        expectEquals(20L, wireMap["lastUsedMs"], "wire lastUsed")
    }
}
