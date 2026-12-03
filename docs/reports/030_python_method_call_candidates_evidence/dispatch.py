"""Synthetic method dispatch scenarios for Plan 030.

Prints, for each scenario, the `m` whose body ran, or the exception. A result
establishes only the call observed in that run.
"""

import platform
import sys


class C:
    def m(self): pass


class Other:
    def m(self): pass


class Override(C):
    def m(self): pass


class Inherits(C):
    pass


class Left(C):
    def m(self): pass


class Right(C):
    def m(self): pass


class Diamond(Left, Right):
    pass


class DataFirst:
    m = Other().m


class DataThenMethod(DataFirst, C):
    pass


class Duplicate:
    def m(self): pass
    first = m
    def m(self): pass


class NewReturnsOther:
    def __new__(cls): return Other()
    def m(self): pass


class Meta(type):
    def __call__(cls): return Other()


class MetaCall(metaclass=Meta):
    def m(self): pass


class InstanceAttribute:
    def __init__(self): self.m = Other().m
    def m(self): pass


class GetAttribute:
    def __getattribute__(self, name): return Other().m
    def m(self): pass


class Private:
    def __m(self): pass


def annotated(x: C): x.m()


def annotated_rebound(x: C):
    x = Other()
    x.m()


def constructed(cls):
    x = cls()
    x.m()


def constructed_rebound():
    x = C()
    x = Other()
    x.m()


def patched():
    original = C.m
    C.m = Other.m
    try:
        x = C()
        x.m()
    finally:
        C.m = original


def private_from_outside():
    x = Private()
    x.__m()


SCENARIOS = [
    ("annotated parameter, exact class", lambda: annotated(C())),
    ("annotated parameter, overriding subclass", lambda: annotated(Override())),
    ("annotated parameter, unrelated object", lambda: annotated(Other())),
    ("annotated parameter, rebound", lambda: annotated_rebound(C())),
    ("constructor, own method", lambda: constructed(C)),
    ("constructor, inherited method", lambda: constructed(Inherits)),
    ("constructor, diamond", lambda: constructed(Diamond)),
    ("constructor, rebound", constructed_rebound),
    ("constructor, earlier data binding", lambda: constructed(DataThenMethod)),
    ("constructor, duplicate declaration", lambda: constructed(Duplicate)),
    ("constructor, __new__ returns another object", lambda: constructed(NewReturnsOther)),
    ("constructor, metaclass __call__", lambda: constructed(MetaCall)),
    ("constructor, instance attribute", lambda: constructed(InstanceAttribute)),
    ("constructor, __getattribute__", lambda: constructed(GetAttribute)),
    ("constructor, patched class", patched),
    ("private name from outside the class", private_from_outside),
]


def observe(run):
    called = []

    def profile(frame, event, _):
        if event == "call" and frame.f_code.co_name in ("m", "__m"):
            called.append(f"{frame.f_code.co_qualname}:{frame.f_code.co_firstlineno}")

    sys.setprofile(profile)
    try:
        run()
    except AttributeError as error:
        called.append(f"AttributeError: {error.name}")
    finally:
        sys.setprofile(None)
    return ", ".join(called)


if __name__ == "__main__":
    print(platform.python_implementation(), platform.python_version())
    for name, run in SCENARIOS:
        print(f"{name}\t{observe(run)}")
