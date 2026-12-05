package sample.lib

class Token {
    fun value(): String = "lib-a-token"
    private fun secret(): String = "lib-a-private-secret"
    fun pick(n: Int): String = "lib-a-member-int-$n"
    fun dup(): String = "lib-a-dup0"
    fun dup(x: Int): String = "lib-a-dup1-$x"
    @Deprecated("compat", level = DeprecationLevel.HIDDEN)
    fun hiddenMember(): String = "lib-a-hidden-member"
    suspend fun suspendMember(): String = "lib-a-suspend-member"
    fun <X> genMember(): String = "lib-a-gen-member"
    fun withDefault(x: Int = 1): String = "lib-a-default-$x"
    fun withVararg(vararg x: Int): String = "lib-a-vararg-${x.size}"
}

final class ExplicitFinal {
    fun ping(): String = "lib-a-explicit-final"
}

internal class InternalToken {
    internal fun internalValue(): String = "lib-a-internal-member"
}

interface ServiceIface {
    fun value(): String
}

object ConfigObj {
    fun value(): String = "lib-a-obj"
}

open class OpenBox {
    open fun value(): String = "lib-a-open"
}

data class DataBox(val x: Int) {
    fun value(): String = "lib-a-data-$x"
}

class WithSuper : ServiceIface {
    override fun value(): String = "lib-a-super"
}

class WithCompanion {
    companion object {
        fun helper(): String = "lib-a-comp-helper"
    }
    fun value(): String = "lib-a-with-companion"
}

class WithNested {
    class Inner {
        fun inner(): String = "inner"
    }
    fun value(): String = "lib-a-with-nested"
}

private class PrivateLibType {
    fun value(): String = "lib-a-private-type"
}

typealias AliasType = Token

fun top(): String = "lib-a-top"

internal fun internalTop(): String = "lib-a-internal-top"

fun withDefaultTop(x: Int = 1): String = "lib-a-default-top-$x"

fun withVarargTop(vararg x: Int): String = "lib-a-vararg-top-${x.size}"

fun <X> genTop(): String = "lib-a-gen-top"

suspend fun suspendTop(): String = "lib-a-suspend-top"

@Deprecated("compat", level = DeprecationLevel.HIDDEN)
fun hiddenTop(): String = "lib-a-hidden-top"

fun overloadedTop(): String = "lib-a-ov0"

fun overloadedTop(x: Int): String = "lib-a-ov1-$x"

val compProp: () -> String = { "lib-a-prop-val" }

fun compProp(): String = "lib-a-prop-fun"

class CompCtor {
    fun tag(): String = "lib-a-ctor"
}

fun shared(): String = "lib-a-shared"
