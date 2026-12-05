package sample.app

import sample.lib.Token

fun main() {
    val t = Token()
    val p = PeerFinal()
    println("b-r2-alias=${rule2ImportAlias()}")
    println("b-r2-peer=${rule2SamePackage()}")
    println("b-r3-alias=${rule3AliasFinalParam(t)}")
    println("b-r3-peer=${rule3SamePackageFinalParam(p)}")
}
