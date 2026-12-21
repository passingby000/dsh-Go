package io.github.ccch1mneyyy.dsh_app.phone.goal

import org.junit.Test

/**
 * JUnit entry point for the pure Goal-scope checks, so Gradle runs them like every other test.
 * The assertions themselves live in [GoalShellGrantsChecks] and are also runnable on a plain JVM.
 */
class GoalShellGrantsTest {
    @Test
    fun goalShellGrantChecks() = GoalShellGrantsChecks.run()
}
