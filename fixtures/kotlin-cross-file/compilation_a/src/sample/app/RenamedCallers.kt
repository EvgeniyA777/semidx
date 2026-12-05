package sample.app

import sample.app.PeerFinal as RenamedPeer
import sample.app.Shell as AppShell
import sample.app.peerTop as renamedTop
import sample.app.renamedLocal as localAlias
import sample.stars.*

// A renaming import hides the original name of its declaration in this
// file, so these original spellings reach the wildcard import instead.

open class Shell

class Mark

fun renamedLocal(): String = "app-a-renamed-local"

fun renamedOriginalCall(): String = peerTop()

fun renamedAliasCall(): String = renamedTop()

fun renamedLocalOriginalCall(): String = renamedLocal()

fun renamedLocalAliasCall(): String = localAlias()

fun renamedOriginalType(p: PeerFinal): PeerFinal = p

fun renamedAliasType(p: RenamedPeer): RenamedPeer = p

fun renamedShell(s: AppShell): AppShell = s

class RenamedHolder : Shell() {
    fun take(m: Mark): Mark = m
}
