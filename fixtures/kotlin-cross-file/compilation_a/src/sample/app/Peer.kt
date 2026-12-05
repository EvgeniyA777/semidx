package sample.app

class PeerFinal {
    fun ping(): String = "peer-a-ping"
}

fun peerTop(): String = "peer-a-top"

fun shared(): String = "app-a-shared"

fun hiddenTop(): String = "app-a-visible-hidden-fallback"
