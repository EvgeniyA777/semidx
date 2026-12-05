package sample.app

import sample.lib.Token as Alias
import sample.lib.top as work

fun rule1ImportedAlias(t: Alias): Alias = t

fun rule2ImportAlias(): String = work()

fun rule2SamePackage(): String = peerTop()

fun rule3AliasFinalParam(token: Alias): String = token.value()

fun rule3SamePackageFinalParam(peer: PeerFinal): String = peer.ping()
