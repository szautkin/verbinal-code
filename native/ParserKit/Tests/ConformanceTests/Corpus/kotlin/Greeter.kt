// Greeter.kt — Kotlin string templates, raw strings and lambdas. Kotlin is
// highlighting-only (no diagnostics), so all the FP-bait below stays clean.
package com.acme.greet

data class User(val name: String, val visits: Int)

class Greeter(private val locale: String = "en") {

    // String template with $var and ${expr}; the braces inside ${} are not a
    // delimiter the highlighter should track.
    fun greet(user: User): String =
        "Hello, ${user.name.trim()}! You've visited ${user.visits} time(s)."

    // Raw (triple-quoted) string: $ interpolation, lone " quotes, and unbalanced
    // { [ ( inside are all literal until the closing triple quote.
    val help: String = """
        usage: greet [--locale=$locale] NAME
          note: a lone " quote and { [ ( unbalanced delimiters are fine,
          and it's okay to have an apostrophe here too.
        """.trimIndent()

    // Char literals containing delimiter and escape characters.
    private val open = '{'
    private val close = '}'
    private val tick = '\''
    private val slash = '\\'

    fun render(users: List<User>): String =
        users.joinToString(separator = "\n") { u ->
            val tag = if (u.visits > 10) "[vip]" else "[new]"
            "$tag ${greet(u)} $open$close"
        }

    companion object {
        const val MILLION = 1_000_000
        const val MASK = 0xDEAD_BEEFL
    }
}

fun main() {
    val g = Greeter()
    val users = listOf(User("Ada", 12), User("Alan", 1))
    println(g.render(users))
    println(g.help)
}
