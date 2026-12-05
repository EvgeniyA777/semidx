//! Which Python identifiers keep their spelling when CPython reads them.
//!
//! CPython compares identifiers after NFKC normalization, so U+212A KELVIN SIGN
//! and `K` are one name. This frontend compares bytes. The two agree as long as
//! no identifier changes under NFKC, which is what `keepsSpelling` answers.

const std = @import("std");

/// Inclusive ranges in which every assigned identifier character is its own NFKC
/// form, starts a new combining sequence, and never composes with a character
/// before it. Any text made of these characters and ASCII is already normalized.
/// Chosen for scripts common in source and checked against the Unicode 15.0 and
/// 16.0 data of CPython 3.12 and 3.14. A character outside them may still be
/// stable. Reporting it as changeable only withholds facts.
const stable = [_][2]u21{
    .{ 0x00C0, 0x0131 }, .{ 0x0134, 0x013E }, .{ 0x0141, 0x0148 },   .{ 0x014A, 0x017E },
    .{ 0x0180, 0x01C3 }, .{ 0x01CD, 0x01F0 }, .{ 0x01F4, 0x02AF },   .{ 0x0386, 0x0386 },
    .{ 0x0388, 0x038A }, .{ 0x038C, 0x038C }, .{ 0x038E, 0x03A1 },   .{ 0x03A3, 0x03CF },
    .{ 0x03FA, 0x0482 }, .{ 0x0488, 0x052F }, .{ 0x0531, 0x0556 },   .{ 0x0559, 0x0586 },
    .{ 0x05D0, 0x05EA }, .{ 0x0620, 0x064A }, .{ 0x0679, 0x06D5 },   .{ 0x10D0, 0x10FB },
    .{ 0x1E00, 0x1E99 }, .{ 0x1E9C, 0x1EFF }, .{ 0x3041, 0x3096 },   .{ 0x30A0, 0x30FE },
    .{ 0x3400, 0x9FFF }, .{ 0xAC00, 0xD7A3 }, .{ 0x20000, 0x2A6DF },
};

/// Whether `name` is certainly the same text after NFKC.
pub fn keepsSpelling(name: []const u8) bool {
    var i: usize = 0;
    while (i < name.len) {
        if (name[i] < 0x80) {
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(name[i]) catch return false;
        if (i + len > name.len) return false;
        const codepoint = std.unicode.utf8Decode(name[i..][0..len]) catch return false;
        for (stable) |range| {
            if (codepoint >= range[0] and codepoint <= range[1]) break;
        } else return false;
        i += len;
    }
    return true;
}
