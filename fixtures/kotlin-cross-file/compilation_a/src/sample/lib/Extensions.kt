package sample.lib

import kotlin.contracts.ExperimentalContracts
import kotlin.contracts.contract

fun Token.pick(s: String): String = "ext-pick-$s"

fun Any.secret(): String = "ext-secret"

fun <X> Any.value(): String = "ext-gen-value"

fun Any.value(block: () -> Unit): String = "ext-lambda-value"

fun Any.hiddenMember(): String = "ext-hidden-member"

interface AltI {
    fun value(): String
}

@OptIn(ExperimentalContracts::class)
fun Any.ensureAltI() {
    contract {
        returns() implies (this@ensureAltI is AltI)
    }
    if (this !is AltI) throw RuntimeException("not AltI")
}
