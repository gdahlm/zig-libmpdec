//! Persistent fuzz targets for zig-libmpdec.
//!
//! These are designed for use with libFuzzer via `zig build fuzz`.
//! They implement the `zig_fuzz_target` export that libFuzzer calls with
//! crafted inputs to maximize code coverage and find edge cases.
//!
//! Usage:
//!   zig build fuzz                    # Run until bug found
//!   zig build fuzz -- -max_total_time=60  # Run for 60 seconds
//!   zig build fuzz -- -print_final_stats=1  # Print statistics on exit

const std = @import("std");
const libmpdec = @import("zig_libmpdec");

/// Generate a random decimal string from arbitrary bytes.
fn generateDecimalString(input: []const u8) []const u8 {
    var buf: [128]u8 = undefined;
    const max_len = @min(input.len, buf.len - 1);

    var idx: usize = 0;

    // Occasionally generate special values
    if (input.len > 0 and input[0] % 10 == 0) {
        const specials = [_][]const u8{ "inf", "-inf", "infinity", "-infinity", "nan", "NaN", "INFINITY" };
        return specials[input.len % specials.len];
    }

    // Sign
    if (input.len > 0 and input[0] % 3 == 0) {
        buf[idx] = '-';
        idx += 1;
    } else if (input.len > 0 and input[0] % 5 == 0) {
        buf[idx] = '+';
        idx += 1;
    }

    // Generate digits with optional decimal point and exponent
    var digit_count: usize = 0;
    const max_digits = @min(max_len - idx - 4, 60);

    var i: usize = 1;
    while (i < input.len and digit_count < max_digits and idx < buf.len - 4) : ({
        i += 1;
        digit_count += 1;
    }) {
        if (digit_count == 3 and input[i] % 7 == 0 and digit_count < max_digits - 2) {
            buf[idx] = '.';
            idx += 1;
        }

        buf[idx] = @as(u8, @intCast((input[i] % 10) + '0'));
        idx += 1;
    }

    // Add exponent with random sign and magnitude
    if (digit_count > 0 and idx < buf.len - 6 and (input.len > 2)) {
        buf[idx] = 'e';
        idx += 1;

        if (input[2] % 3 == 0) {
            buf[idx] = '-';
            idx += 1;
        } else if (input[2] % 5 == 0) {
            buf[idx] = '+';
            idx += 1;
        }

        const exp_digits = @min(3, buf.len - idx - 1);
        var e: usize = 0;
        while (e < exp_digits and idx < buf.len - 1) : ({
            e += 1;
            i += 1;
        }) {
            buf[idx] = @as(u8, @intCast((input[i] % 10) + '0'));
            idx += 1;
        }
    }

    return buf[0..idx];
}

/// libFuzzer entry point.
/// This function is called repeatedly with different inputs to find bugs.
export fn zig_fuzz_target(input: [*]const u8, input_len: usize) void {
    // Use an arena allocator for efficient per-call allocation
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Convert raw pointer + length to a slice for easier use
    const input_slice: []const u8 = input[0..input_len];

    // Split input into segments for different operations
    const mid = input_len / 2;
    const part_a = if (mid > 0) input_slice[0..mid] else input_slice;
    const part_b = if (mid < input_len) input_slice[mid..] else input_slice;

    // Parse two decimals from the input segments
    const str_a = generateDecimalString(part_a);
    const str_b = generateDecimalString(part_b);

    var a = libmpdec.Decimal.parse(alloc, str_a) catch return;
    defer a.deinit();

    var b = libmpdec.Decimal.parse(alloc, str_b) catch return;
    defer b.deinit();

    // Test with various precision settings based on input bytes
    const prec: usize = if (input_len > 0) (@as(usize, input_slice[0]) % 1000) + 1 else 28;
    const ctx = libmpdec.Context.init(prec);

    // Exercise all arithmetic operations
    var add_result = libmpdec.decAdd(&ctx, &a, &b) catch return;
    defer add_result.deinit();
    _ = add_result.format(alloc) catch return;

    var sub_result = libmpdec.decSub(&ctx, &a, &b) catch return;
    defer sub_result.deinit();
    _ = sub_result.format(alloc) catch return;

    var mul_result = libmpdec.decMul(&ctx, &a, &b) catch return;
    defer mul_result.deinit();
    _ = mul_result.format(alloc) catch return;

    var div_result = libmpdec.decDiv(&ctx, &a, &b) catch return;
    defer div_result.deinit();
    _ = div_result.format(alloc) catch return;

    // Test negation and absolute value
    var neg = libmpdec.decNeg(&a) catch return;
    defer neg.deinit();
    var abs_val = libmpdec.decAbs(&a) catch return;
    defer abs_val.deinit();

    // Test comparison
    _ = libmpdec.decCmp(&a, &b) catch return;

    // Test copy
    var copy = libmpdec.decCopy(&a) catch return;
    defer copy.deinit();

    // Also parse raw bytes to test edge cases in the parser
    var raw_a = libmpdec.Decimal.parse(alloc, part_a) catch return;
    defer raw_a.deinit();
    if (raw_a.special == .normal) {
        _ = raw_a.format(alloc) catch return;
    }

    // Parse MPInts from raw bytes
    var mpint_a = libmpdec.MPInt.parse(alloc, part_a) catch return;
    defer mpint_a.deinit(alloc);
    var mpint_b = libmpdec.MPInt.parse(alloc, part_b) catch return;
    defer mpint_b.deinit(alloc);

    // Test MPInt operations if buffers are large enough
    const add_cap = @max(mpint_a.len, mpint_b.len) + 2;
    var mpint_sum = libmpdec.MPInt.initZero(alloc, add_cap) catch return;
    defer mpint_sum.deinit(alloc);
    libmpdec.MPInt.add(&mpint_sum, &mpint_a, &mpint_b);

    if (mpint_b.len > 0 and !mpint_b.isZero()) {
        var q = libmpdec.MPInt.initZero(alloc, @max(mpint_a.len, mpint_b.len) + 2) catch return;
        defer q.deinit(alloc);
        var r = libmpdec.MPInt.initZero(alloc, @max(mpint_a.len, mpint_b.len) + 2) catch return;
        defer r.deinit(alloc);

        _ = libmpdec.MPInt.divmod(&q, &r, &mpint_a, &mpint_b) catch {};
    }

    // Test multiplication
    const mul_cap = mpint_a.len + mpint_b.len + 1;
    var prod = libmpdec.MPInt.initZero(alloc, mul_cap) catch return;
    defer prod.deinit(alloc);
    libmpdec.MPInt.mul(&prod, &mpint_a, &mpint_b);

    // Test toStringAlloc on MPInt result
    _ = mpint_a.toStringAlloc(alloc) catch return;
}
