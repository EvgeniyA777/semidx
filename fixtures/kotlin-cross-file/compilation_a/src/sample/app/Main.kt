package sample.app

import sample.lib.DataBox
import sample.lib.ExplicitFinal
import sample.lib.InternalToken
import sample.lib.OpenBox
import sample.lib.Token
import sample.lib.WithCompanion
import sample.lib.WithNested
import sample.lib.WithSuper

fun main() {
    val t = Token()
    val p = PeerFinal()
    println("r2-alias=${rule2ImportAlias()}")
    println("r2-peer=${rule2SamePackage()}")
    println("r2-internal=${rule2Internal()}")
    println("r2-shared=${rule2ExplicitBeatsSamePackage()}")
    println("r2-shadow=${rule2LocalShadow()}")
    println("r2-default=${rule2WithDefault()}")
    println("r2-vararg=${rule2WithVararg()}")
    println("r2-overloaded=${rule2Overloaded()}")
    println("r2-prop=${rule2CompetingProp()}")
    println("r2-ctor=${rule2ConstructorCall().tag()}")
    println("r2-hidden=${rule2HiddenDeprecated()}")
    println("r2-lambda=${rule2NestedLambda()}")
    println("r3-alias=${rule3AliasFinalParam(t)}")
    println("r3-peer=${rule3SamePackageFinalParam(p)}")
    println("r3-explicit-final=${rule3ExplicitFinalParam(ExplicitFinal())}")
    println("r3-internal=${rule3InternalFinalParam(InternalToken())}")
    println("r3-ext-pick=${rule3ExtensionWinsOverIntMember(t)}")
    println("r3-ext-secret=${rule3PrivateMemberLostToExt(t)}")
    println("r3-ext-typearg=${rule3TypeArgLostToExt(t)}")
    println("r3-ext-lambda=${rule3TrailingLambdaLostToExt(t)}")
    println("r3-ext-hidden=${rule3HiddenMemberLostToExt(t)}")
    println("r3-open=${rule3OpenClassParam(OpenBox())}")
    println("r3-data=${rule3DataClassParam(DataBox(7))}")
    println("r3-super=${rule3WithSuperParam(WithSuper())}")
    println("r3-comp=${rule3WithCompanionParam(WithCompanion())}")
    println("r3-nested=${rule3WithNestedParam(WithNested())}")
    println("r3-shadow=${rule3ShadowedParam(t)}")
    println("r3-dup=${rule3OverloadedMember(t)}")
    println("r3-default=${rule3DefaultMember(t)}")
    println("r3-vararg=${rule3VarargMember(t)}")
    println("wc-top=${wildcardTopCall()}")
    println("wc-param=${wildcardParamCall(t)}")
}
