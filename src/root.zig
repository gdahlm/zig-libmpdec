//! zig-libmpdec - A Zig port of libmpdec for arbitrary-precision decimal arithmetic.
//!
//! This package provides decimal floating-point types following IEEE 754 semantics,
//! similar to Python's `decimal` module.
//!
//! ```zig
//! const libmpdec = @import("zig_libmpdec");
//! const ctx = libmpdec.Context.init(28);
//! var a = try libmpdec.Decimal.parse(arena, "1.5");
//! var b = try libmpdec.Decimal.parse(arena, "2.5");
//! const sum = libmpdec.decAdd(&ctx, &a, &b);
//! // sum == "4"
//! ```

const std = @import("std");
const libmpdec = @import("libmpdec.zig");

// Re-export all public types and functions from libmpdec
pub const MPInt = libmpdec.MPInt;
pub const Decimal = libmpdec.Decimal;
pub const DecimalSpecial = libmpdec.DecimalSpecial;
pub const Context = libmpdec.Context;
pub const RoundingMode = libmpdec.RoundingMode;
pub const DIG = libmpdec.DIG;
pub const BASE = libmpdec.BASE;

pub const roundingModeFromInt = libmpdec.roundingModeFromInt;
pub const pow10 = libmpdec.pow10;

// Decimal arithmetic operations
pub const decAdd = libmpdec.decAdd;
pub const decSub = libmpdec.decSub;
pub const decMul = libmpdec.decMul;
pub const decDiv = libmpdec.decDiv;
pub const decNeg = libmpdec.decNeg;
pub const decAbs = libmpdec.decAbs;
pub const decCmp = libmpdec.decCmp;
pub const decCopy = libmpdec.decCopy;

test {
    // Run all tests from libmpdec module
    std.testing.refAllDecls(@This());
    // Run fuzz tests (when invoked with --fuzz flag)
    std.testing.refAllDecls(@import("fuzz.zig"));
}
