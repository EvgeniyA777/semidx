//! Plan 032 fixture: `begin` reaches `finish.arrive` through `middle.relay`
//! in two calls, and through `detour.wander` only in three.

const middle = @import("middle.zig");
const detour = @import("detour.zig");

pub fn begin() void {
    detour.wander();
    middle.relay();
}
