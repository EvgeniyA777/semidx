package sample.app

import sample.lib.AliasType
import sample.lib.AltI
import sample.lib.CompCtor
import sample.lib.ConfigObj
import sample.lib.DataBox
import sample.lib.ExplicitFinal
import sample.lib.InternalToken
import sample.lib.OpenBox
import sample.lib.ServiceIface
import sample.lib.Token as Alias
import sample.lib.WithCompanion
import sample.lib.WithNested
import sample.lib.WithSuper
import sample.lib.compProp
import sample.lib.ensureAltI
import sample.lib.hiddenMember
import sample.lib.hiddenTop
import sample.lib.internalTop
import sample.lib.overloadedTop
import sample.lib.pick
import sample.lib.secret
import sample.lib.shared
import sample.lib.top as work
import sample.lib.value
import sample.lib.withDefaultTop
import sample.lib.withVarargTop

// Rule 1 positives: signature type references (explicit alias, explicit import,
// same-package, interface, object, internal)
fun rule1ImportedAlias(t: Alias): Alias = t

fun rule1SamePackage(p: PeerFinal): PeerFinal = p

fun rule1InterfaceAndObject(s: ServiceIface, c: ConfigObj): ExplicitFinal = ExplicitFinal()

internal fun rule1Internal(i: InternalToken): InternalToken = i

// Rule 1 negatives: type parameter shadowing, typealias, classpath/stdlib, nullable
fun <Alias> rule1TypeParamShadow(x: Alias): Alias = x

fun rule1TypeAlias(a: AliasType): AliasType = a

fun rule1Stdlib(s: String): Int = s.length

fun rule1Nullable(t: Alias?): Alias? = t

// Rule 2 positives: top-level calls (import alias, same-package, internal,
// explicit import beating same-package `shared`)
fun rule2ImportAlias(): String = work()

fun rule2SamePackage(): String = peerTop()

fun rule2Internal(): String = internalTop()

fun rule2ExplicitBeatsSamePackage(): String = shared()

// Rule 2 negatives: local binding shadow, default/vararg, overloaded,
// competing property/constructor, hidden deprecation, nested callable
fun rule2LocalShadow(): String {
    val work = { "local-work" }
    return work()
}

fun rule2WithDefault(): String = withDefaultTop()

fun rule2WithVararg(): String = withVarargTop()

fun rule2Overloaded(): String = overloadedTop()

fun rule2CompetingProp(): String = compProp()

fun rule2ConstructorCall(): CompCtor = CompCtor()

fun rule2HiddenDeprecated(): String = hiddenTop()

fun rule2NestedLambda(): String {
    val f = { work() }
    return f()
}

// Rule 3 positives: calls on explicitly typed final parameters
fun rule3AliasFinalParam(token: Alias): String = token.value()

fun rule3SamePackageFinalParam(peer: PeerFinal): String = peer.ping()

fun rule3ExplicitFinalParam(ef: ExplicitFinal): String = ef.ping()

internal fun rule3InternalFinalParam(itok: InternalToken): String = itok.internalValue()

// Rule 3 negatives: extension beating inapplicable member, private member vs extension,
// type arg & trailing lambda -> extension, hidden member -> extension,
// non-final / data / supertypes / companion / nested / nullable / shadowed param / overloaded member
fun rule3ExtensionWinsOverIntMember(token: Alias): String = token.pick("x")

fun rule3PrivateMemberLostToExt(token: Alias): String = token.secret()

fun rule3TypeArgLostToExt(token: Alias): String = token.value<String>()

fun rule3TrailingLambdaLostToExt(token: Alias): String = token.value() {}

fun rule3HiddenMemberLostToExt(token: Alias): String = token.hiddenMember()

fun rule3OpenClassParam(box: OpenBox): String = box.value()

fun rule3InterfaceParam(svc: ServiceIface): String = svc.value()

fun rule3DataClassParam(box: DataBox): String = box.value()

fun rule3WithSuperParam(box: WithSuper): String = box.value()

fun rule3WithCompanionParam(box: WithCompanion): String = box.value()

fun rule3WithNestedParam(box: WithNested): String = box.value()

fun rule3NullableParam(token: Alias?): String? = token?.value()

fun rule3ShadowedParam(token: Alias): String {
    val token = OpenBox()
    return token.value()
}

fun rule3OverloadedMember(token: Alias): String = token.dup()

fun rule3DefaultMember(token: Alias): String = token.withDefault()

fun rule3VarargMember(token: Alias): String = token.withVararg()

// Rule 3 compiler-oracle refinement checks on a final class parameter `token: Alias`:
// does kotlinc redirect `token.value()` to `AltI.value()` after `token as AltI`,
// `token.ensureAltI()`, or `token == alt`?
fun rule3ParamCastRefinement(token: Alias): String {
    token as AltI
    return token.value()
}

fun rule3ParamContractRefinement(token: Alias): String {
    token.ensureAltI()
    return token.value()
}

fun rule3ParamEqualityRefinement(token: Alias, alt: AltI): String {
    if (token == alt) {
        return token.value()
    }
    return "no"
}

// Rule 1 nullable controls (operator decision, 2026-12-04): `T` and `T?` use
// one lookup and name one declaration; `rule1Nullable` above is the
// explicit-import twin of `rule1ImportedAlias`.
fun rule1SamePackageNullable(p: PeerFinal?): PeerFinal? = p

// Rule 1 negative: a type parameter named like a same-package class shadows it,
// nullable or not.
fun <PeerFinal> rule1TypeParamShadowNullable(x: PeerFinal?): PeerFinal? = x

// Rule 1 nested-classifier precedence: a superclass's nested classifier wins
// over a same-package class and over an explicit import inside a subclass.
open class NestedHolder {
    class PeerFinal
    class ConfigObj
}

class InheritsNested : NestedHolder() {
    fun rule1InheritedNestedShadow(p: PeerFinal): PeerFinal = p

    fun rule1InheritedNestedBeatsImport(c: ConfigObj): ConfigObj = c

    fun rule1InheritedChainPositive(t: Alias?): ExplicitFinal = ExplicitFinal()
}

// Rule 1 negative: a superclass outside the closed root may declare a nested
// classifier of any name, so the lookup stays unresolved even where the
// compiler selects the same-package class.
class OutsideSuper : Exception() {
    fun rule1OutsideSuperclass(p: PeerFinal): PeerFinal = p
}
