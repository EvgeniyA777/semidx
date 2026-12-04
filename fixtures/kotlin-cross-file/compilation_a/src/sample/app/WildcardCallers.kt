package sample.app

import sample.lib.*

fun wildcardTypeRef(t: Token): Token = t

fun wildcardTopCall(): String = top()

fun wildcardParamCall(t: Token): String = t.value()
