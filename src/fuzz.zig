//! Fuzzing tests for zig-libmpdec using Zig's std.testing.fuzz API.
//!
//! Run with: zig build test -- --fuzz <iterations>
//!
//! These tests feed adversarial inputs into all public APIs to catch:
//! - Buffer overflows / out-of-bounds access
//! - Integer overflows in exponent arithmetic
//! - Memory leaks / use-after-free
//! - Unhandled edge cases that cause panics

const std = @import("std");
const testing = std.testing;
const Smith = testing.Smith;
const libmpdec = @import("libmpdec.zig");

/// Generate a random decimal string from arbitrary bytes.
/// Maps input bytes to valid decimal characters, special values, and edge cases.
fn generateDecimalString(s: *Smith) []u8 {
    var buf: [128]u8 = undefined;
    var idx: usize = 0;

    // Occasionally generate special values to ensure those paths are exercised
    const special_choice = s.valueRangeAtMost(u8, 0, 9);
    if (special_choice == 0) {
        const specials = [_][]const u8{ "inf", "-inf", "infinity", "-infinity", "nan", "NaN", "INFINITY" };
        const sel = s.index(specials.len);
        @memcpy(buf[0..specials[sel].len], specials[sel]);
        idx = specials[sel].len;
        return buf[0..idx];
    }

    // Sign
    const sign_choice = s.valueRangeAtMost(u8, 0, 4);
    if (sign_choice == 0) {
        buf[idx] = '-';
        idx += 1;
    } else if (sign_choice == 1) {
        buf[idx] = '+';
        idx += 1;
    }

    // Generate digits with optional decimal point and exponent
    var digit_count: usize = 0;
    const max_digits: usize = s.valueRangeAtMost(u64, 1, 60);

    while (digit_count < max_digits and idx < buf.len - 4) : (digit_count += 1) {
        // Insert decimal point at random position
        if (digit_count > 0 and s.boolWeighted(9, 1) and digit_count < max_digits - 2) {
            buf[idx] = '.';
            idx += 1;
        }

        buf[idx] = @as(u8, @intCast(s.valueRangeAtMost(u8, '0', '9')));
        idx += 1;
    }

    // Add exponent with random sign and magnitude
    if (digit_count > 0 and idx < buf.len - 6) {
        buf[idx] = 'e';
        idx += 1;

        const exp_sign = s.valueRangeAtMost(u8, 0, 4);
        if (exp_sign == 0) {
            buf[idx] = '-';
            idx += 1;
        } else if (exp_sign == 1) {
            buf[idx] = '+';
            idx += 1;
        }

        // Generate exponent digits
        const exp_digits: usize = s.valueRangeAtMost(u64, 1, 3);
        var e: usize = 0;
        while (e < exp_digits and idx < buf.len - 1) : (e += 1) {
            buf[idx] = @as(u8, @intCast(s.valueRangeAtMost(u8, '0', '9')));
            idx += 1;
        }
    }

    return buf[0..idx];
}

// ============================================================================
// Fuzz test implementations - each as a top-level function for comptime passing
// ============================================================================

// Fuzz Decimal.parse with arbitrary byte sequences mapped to decimal strings.
fn fuzzTestDecimalParse(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const decimal_str = generateDecimalString(s);

    // Parsing should never panic, even with adversarial input
    var d = libmpdec.Decimal.parse(alloc, decimal_str) catch |err| switch (err) {
        error.OutOfMemory => unreachable, // Testing allocator shouldn't fail
    };
    defer d.deinit();

    // If parsing produced a normal value, formatting should also not crash
    if (d.special == .normal) {
        const formatted = d.format(alloc) catch |err| switch (err) {
            error.OutOfMemory => unreachable,
        };
        _ = formatted;
    }
}

// Fuzz Decimal.parse with raw bytes to test edge cases where non-numeric
// characters are present in the input string.
fn fuzzTestDecimalParseRaw(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var buf: [256]u8 = undefined;
    s.bytes(&buf);

    // Feed raw bytes directly - the parser should handle any byte sequence gracefully
    const len: usize = @intCast(s.valueRangeAtMost(u64, 0, buf.len));
    var d = libmpdec.Decimal.parse(alloc, buf[0..len]) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    defer d.deinit();
}

// Fuzz MPInt.parse with arbitrary byte sequences.
fn fuzzTestMPIntParse(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var buf: [512]u8 = undefined;
    s.bytes(&buf);

    const len: usize = @intCast(s.valueRangeAtMost(u64, 0, buf.len));
    var m = libmpdec.MPInt.parse(alloc, buf[0..len]) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    defer m.deinit(alloc);

    // toStringAlloc should not crash on any parsed value
    const str = m.toStringAlloc(alloc) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    _ = str;
}

// Fuzz decimal addition with randomly generated operands.
fn fuzzTestDecAdd(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = libmpdec.Context.init(@as(usize, @intCast(s.valueRangeAtMost(u64, 1, 1000))));

    const str_a = generateDecimalString(s);
    const str_b = generateDecimalString(s);

    var a = libmpdec.Decimal.parse(alloc, str_a) catch unreachable;
    defer a.deinit();

    var b = libmpdec.Decimal.parse(alloc, str_b) catch unreachable;
    defer b.deinit();

    // Addition should never crash
    var sum = libmpdec.decAdd(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    defer sum.deinit();

    // Format the result to exercise the formatting code path
    if (sum.special == .normal) {
        const str = sum.format(alloc) catch unreachable;
        _ = str;
    }

    // Verify commutativity: a + b == b + a
    var sum_ba = libmpdec.decAdd(&ctx, &b, &a) catch unreachable;
    defer sum_ba.deinit();

    const cmp = libmpdec.decCmp(&sum, &sum_ba) catch unreachable;
    std.testing.expectEqual(0, cmp) catch unreachable;
}

// Fuzz decimal subtraction with randomly generated operands.
fn fuzzTestDecSub(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = libmpdec.Context.init(@as(usize, @intCast(s.valueRangeAtMost(u64, 1, 1000))));

    const str_a = generateDecimalString(s);
    const str_b = generateDecimalString(s);

    var a = libmpdec.Decimal.parse(alloc, str_a) catch unreachable;
    defer a.deinit();

    var b = libmpdec.Decimal.parse(alloc, str_b) catch unreachable;
    defer b.deinit();

    // Subtraction should never crash
    var diff = libmpdec.decSub(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    defer diff.deinit();

    // Verify: a - b == -(b - a)
    var diff_rev = libmpdec.decSub(&ctx, &b, &a) catch unreachable;
    defer diff_rev.deinit();
    var neg_diff_rev = libmpdec.decNeg(&diff_rev) catch unreachable;
    defer neg_diff_rev.deinit();

    const cmp = libmpdec.decCmp(&diff, &neg_diff_rev) catch unreachable;
    std.testing.expectEqual(0, cmp) catch unreachable;
}

// Fuzz decimal multiplication with randomly generated operands.
fn fuzzTestDecMul(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = libmpdec.Context.init(@as(usize, @intCast(s.valueRangeAtMost(u64, 1, 1000))));

    const str_a = generateDecimalString(s);
    const str_b = generateDecimalString(s);

    var a = libmpdec.Decimal.parse(alloc, str_a) catch unreachable;
    defer a.deinit();

    var b = libmpdec.Decimal.parse(alloc, str_b) catch unreachable;
    defer b.deinit();

    // Multiplication should never crash
    var prod = libmpdec.decMul(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    defer prod.deinit();

    // Verify commutativity: a * b == b * a
    var prod_ba = libmpdec.decMul(&ctx, &b, &a) catch unreachable;
    defer prod_ba.deinit();

    const cmp = libmpdec.decCmp(&prod, &prod_ba) catch unreachable;
    std.testing.expectEqual(0, cmp) catch unreachable;
}

// Fuzz decimal division with randomly generated operands.
fn fuzzTestDecDiv(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = libmpdec.Context.init(@as(usize, @intCast(s.valueRangeAtMost(u64, 1, 1000))));

    const str_a = generateDecimalString(s);
    const str_b = generateDecimalString(s);

    var a = libmpdec.Decimal.parse(alloc, str_a) catch unreachable;
    defer a.deinit();

    var b = libmpdec.Decimal.parse(alloc, str_b) catch unreachable;
    defer b.deinit();

    // Division should never crash (returns inf/nan for division by zero)
    var quot = libmpdec.decDiv(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    defer quot.deinit();

    // Verify: (a / b) * b ≈ a (within precision limits)
    if (quot.special == .normal and a.special == .normal and b.special == .normal) {
        var reconstructed = libmpdec.decMul(&ctx, &quot, &b) catch unreachable;
        defer reconstructed.deinit();

        // We just verify no crash occurred during the reconstruction.
        _ = reconstructed.special;
    }
}

// Fuzz all rounding modes with random inputs.
fn fuzzTestRoundingModes(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const mode = libmpdec.roundingModeFromInt(s.valueRangeAtMost(u8, 0, 7));
    var ctx = libmpdec.Context.init(@as(usize, @intCast(s.valueRangeAtMost(u64, 1, 100))));
    ctx.rounding = mode;

    const str_a = generateDecimalString(s);

    var a = libmpdec.Decimal.parse(alloc, str_a) catch unreachable;
    defer a.deinit();

    // Perform operations that trigger rounding (high precision division)
    if (a.special == .normal) {
        // Create a small divisor to force many digits in the quotient
        var one = libmpdec.Decimal.fromUInt(alloc, 1) catch unreachable;
        defer one.deinit();
        one.exp = -( @as(i32, @intCast(s.valueRangeAtMost(u64, 0, 50))) );

        var result = libmpdec.decDiv(&ctx, &a, &one) catch |err| switch (err) {
            error.OutOfMemory => unreachable,
        };
        defer result.deinit();

        // Format should not crash after rounding
        if (result.special == .normal) {
            const str = result.format(alloc) catch unreachable;
            _ = str;
        }
    }
}

// Fuzz with extreme exponent values to test overflow protection.
fn fuzzTestExtremeExponents(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = libmpdec.Context.init(28);

    // Create decimals with extreme exponents directly (bypass parser clamping)
    var a = libmpdec.Decimal.fromUInt(alloc, s.value(u64)) catch unreachable;
    defer a.deinit();
    a.exp = s.value(i32);

    var b = libmpdec.Decimal.fromUInt(alloc, s.value(u64)) catch unreachable;
    defer b.deinit();
    b.exp = s.value(i32);

    // Operations with extreme exponents should not overflow/crash
    _ = libmpdec.decAdd(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };

    _ = libmpdec.decSub(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };

    var prod = libmpdec.decMul(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };
    defer prod.deinit();

    _ = libmpdec.decDiv(&ctx, &a, &b) catch |err| switch (err) {
        error.OutOfMemory => unreachable,
    };

    // Comparison should handle extreme exponents correctly
    const cmp = libmpdec.decCmp(&a, &b) catch unreachable;
    std.testing.expect(cmp >= -1 and cmp <= 1) catch unreachable;
}

// Fuzz MPInt arithmetic operations with randomly generated inputs.
fn fuzzTestMPIntArithmetic(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var buf_a: [256]u8 = undefined;
    s.bytes(&buf_a);
    var buf_b: [256]u8 = undefined;
    s.bytes(&buf_b);

    // Parse two MPInts from random bytes
    const len_a: usize = @intCast(s.valueRangeAtMost(u64, 0, buf_a.len));
    var a = libmpdec.MPInt.parse(alloc, buf_a[0..len_a]) catch unreachable;
    defer a.deinit(alloc);

    const len_b: usize = @intCast(s.valueRangeAtMost(u64, 0, buf_b.len));
    var b = libmpdec.MPInt.parse(alloc, buf_b[0..len_b]) catch unreachable;
    defer b.deinit(alloc);

    // Addition - result needs max(len_a, len_b) + 1 limbs
    const add_cap = @max(a.len, b.len) + 2;
    var sum = libmpdec.MPInt.initZero(alloc, add_cap) catch unreachable;
    defer sum.deinit(alloc);
    libmpdec.MPInt.add(&sum, &a, &b);

    // Verify commutativity
    var sum_ba = libmpdec.MPInt.initZero(alloc, add_cap) catch unreachable;
    defer sum_ba.deinit(alloc);
    libmpdec.MPInt.add(&sum_ba, &b, &a);
    std.testing.expectEqual(sum.cmp(&sum_ba), 0) catch unreachable;

    // Subtraction - only valid when a >= b (assumes unsigned)
    const cmp = a.cmp(&b);
    if (cmp >= 0) {
        var diff = libmpdec.MPInt.initZero(alloc, a.len + 1) catch unreachable;
        defer diff.deinit(alloc);
        libmpdec.MPInt.sub(&diff, &a, &b);
        _ = diff.isZero();
    }

    // Multiplication - result needs len_a + len_b limbs
    const mul_cap = a.len + b.len + 1;
    var prod = libmpdec.MPInt.initZero(alloc, mul_cap) catch unreachable;
    defer prod.deinit(alloc);
    libmpdec.MPInt.mul(&prod, &a, &b);

    // Division - skip if b is zero to avoid DivisionByZero error
    if (b.len > 0 and !b.isZero()) {
        var q = libmpdec.MPInt.initZero(alloc, @max(a.len, b.len) + 2) catch unreachable;
        defer q.deinit(alloc);
        var r = libmpdec.MPInt.initZero(alloc, @max(a.len, b.len) + 2) catch unreachable;
        defer r.deinit(alloc);

        _ = libmpdec.MPInt.divmod(&q, &r, &a, &b) catch |err| switch (err) {
            error.DivisionByZero => {}, // Expected if b is actually zero after normalization
        };

        // Verify: q * b + r == a (when division succeeded)
        if (q.len > 0 or r.len > 0) {
            var qb = libmpdec.MPInt.initZero(alloc, q.len + b.len + 1) catch unreachable;
            defer qb.deinit(alloc);
            libmpdec.MPInt.mul(&qb, &q, &b);

            var qb_plus_r = libmpdec.MPInt.initZero(alloc, @max(qb.len, r.len) + 2) catch unreachable;
            defer qb_plus_r.deinit(alloc);
            libmpdec.MPInt.add(&qb_plus_r, &qb, &r);

            const verify_cmp = qb_plus_r.cmp(&a);
            std.testing.expectEqual(@as(i8, 0), verify_cmp) catch unreachable;
        }
    }
}

// Fuzz decimal negation and absolute value.
fn fuzzTestDecNegAbs(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const str = generateDecimalString(s);

    var d = libmpdec.Decimal.parse(alloc, str) catch unreachable;
    defer d.deinit();

    // Double negation should return original sign
    var neg = libmpdec.decNeg(&d) catch unreachable;
    defer neg.deinit();
    var neg_neg = libmpdec.decNeg(&neg) catch unreachable;
    defer neg_neg.deinit();

    const cmp = libmpdec.decCmp(&d, &neg_neg) catch unreachable;
    std.testing.expectEqual(0, cmp) catch unreachable;

    // abs(-x) == abs(x)
    var abs_d = libmpdec.decAbs(&d) catch unreachable;
    defer abs_d.deinit();
    var abs_neg = libmpdec.decAbs(&neg) catch unreachable;
    defer abs_neg.deinit();

    const abs_cmp = libmpdec.decCmp(&abs_d, &abs_neg) catch unreachable;
    std.testing.expectEqual(0, abs_cmp) catch unreachable;
}

// Fuzz decCopy with random inputs to ensure deep copying works correctly.
fn fuzzTestDecCopy(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const str = generateDecimalString(s);

    var d = libmpdec.Decimal.parse(alloc, str) catch unreachable;
    defer d.deinit();

    // Copy should produce an equal value
    var copy = libmpdec.decCopy(&d) catch unreachable;
    defer copy.deinit();

    const cmp = libmpdec.decCmp(&d, &copy) catch unreachable;
    std.testing.expectEqual(0, cmp) catch unreachable;
}

// Fuzz parse-format-parse roundtrip to ensure formatting preserves values.
fn fuzzTestParseFormatRoundtrip(_: void, s: *Smith) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const str = generateDecimalString(s);

    var d1 = libmpdec.Decimal.parse(alloc, str) catch unreachable;
    defer d1.deinit();

    if (d1.special == .normal) {
        const formatted = d1.format(alloc) catch unreachable;

        var d2 = libmpdec.Decimal.parse(alloc, formatted) catch unreachable;
        defer d2.deinit();

        // After roundtrip, values should be equal
        const cmp = libmpdec.decCmp(&d1, &d2) catch unreachable;
        std.testing.expectEqual(0, cmp) catch unreachable;
    }
}

// ============================================================================
// Test block registrations - each invokes std.testing.fuzz with the function
// ============================================================================

test "fuzz: Decimal.parse" {
    try std.testing.fuzz({}, fuzzTestDecimalParse, .{});
}

test "fuzz: Decimal.parse raw bytes" {
    try std.testing.fuzz({}, fuzzTestDecimalParseRaw, .{});
}

test "fuzz: MPInt.parse" {
    try std.testing.fuzz({}, fuzzTestMPIntParse, .{});
}

test "fuzz: decAdd" {
    try std.testing.fuzz({}, fuzzTestDecAdd, .{});
}

test "fuzz: decSub" {
    try std.testing.fuzz({}, fuzzTestDecSub, .{});
}

test "fuzz: decMul" {
    try std.testing.fuzz({}, fuzzTestDecMul, .{});
}

test "fuzz: decDiv" {
    try std.testing.fuzz({}, fuzzTestDecDiv, .{});
}

test "fuzz: rounding modes" {
    try std.testing.fuzz({}, fuzzTestRoundingModes, .{});
}

test "fuzz: extreme exponents" {
    try std.testing.fuzz({}, fuzzTestExtremeExponents, .{});
}

test "fuzz: MPInt arithmetic" {
    try std.testing.fuzz({}, fuzzTestMPIntArithmetic, .{});
}

test "fuzz: decNeg/decAbs" {
    try std.testing.fuzz({}, fuzzTestDecNegAbs, .{});
}

test "fuzz: decCopy" {
    try std.testing.fuzz({}, fuzzTestDecCopy, .{});
}

test "fuzz: parse-format roundtrip" {
    try std.testing.fuzz({}, fuzzTestParseFormatRoundtrip, .{});
}
