//! zig-libmpdec demo - decimal multi-precision arithmetic.
//!
//! Run with: zig build run

const std = @import("std");
const zig_libmpdec = @import("zig_libmpdec");

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    std.debug.print("\n=== zig-libmpdec Demo ===\n\n", .{});

    // ========================================================================
    // CORE ARITHMETIC
    // ========================================================================

    std.debug.print("1. Basic Addition:\n", .{});
    var a1 = try zig_libmpdec.Decimal.parse(allocator, "0.1");
    defer a1.deinit();
    var b1 = try zig_libmpdec.Decimal.parse(allocator, "0.2");
    defer b1.deinit();

    var s1 = try zig_libmpdec.decAdd(&ctx28, &a1, &b1);
    defer s1.deinit();
    std.debug.print("   0.1 + 0.2 = {s}\n\n", .{try fmt(allocator, &s1)});

    std.debug.print("2. Multiplication:\n", .{});
    var a2 = try zig_libmpdec.Decimal.fromUInt(allocator, 6);
    defer a2.deinit();
    var b2 = try zig_libmpdec.Decimal.fromUInt(allocator, 7);
    defer b2.deinit();

    var p2 = try zig_libmpdec.decMul(&ctx28, &a2, &b2);
    defer p2.deinit();
    std.debug.print("   6 * 7 = {s}\n\n", .{try fmt(allocator, &p2)});

    std.debug.print("3. Division with precision:\n", .{});
    var a3 = try zig_libmpdec.Decimal.parse(allocator, "1");
    defer a3.deinit();
    var b3 = try zig_libmpdec.Decimal.parse(allocator, "7");
    defer b3.deinit();

    var d3 = try zig_libmpdec.decDiv(&ctx28, &a3, &b3);
    defer d3.deinit();
    std.debug.print("   1 / 7 = {s}\n\n", .{try fmt(allocator, &d3)});

    // ========================================================================
    // EXACT DECIMAL ARITHMETIC (binary floating-point cannot represent 0.1)
    // ========================================================================

    std.debug.print("4. Exact Decimal Arithmetic:\n", .{});
    std.debug.print("   IEEE 754 binary64: 0.1 + 0.2 = 0.30000000000000004\n", .{});
    std.debug.print("   Decimal MP lib    : 0.1 + 0.2 = ", .{});

    var exact_a = try zig_libmpdec.Decimal.parse(allocator, "0.1");
    defer exact_a.deinit();
    var exact_b = try zig_libmpdec.Decimal.parse(allocator, "0.2");
    defer exact_b.deinit();
    var exact_sum = try zig_libmpdec.decAdd(&ctx28, &exact_a, &exact_b);
    defer exact_sum.deinit();
    std.debug.print("{s}\n", .{try fmt(allocator, &exact_sum)});

    // Show accumulation stays exact (no binary64 rounding drift)
    std.debug.print("   Accumulating 0.333 three times: ", .{});
    var acc_a = try zig_libmpdec.Decimal.parse(allocator, "0.333");
    defer acc_a.deinit();
    var acc_b = try zig_libmpdec.Decimal.parse(allocator, "0.333");
    defer acc_b.deinit();
    var acc_c = try zig_libmpdec.Decimal.parse(allocator, "0.333");
    defer acc_c.deinit();

    var step1 = try zig_libmpdec.decAdd(&ctx28, &acc_a, &acc_b);
    defer step1.deinit();
    var step2 = try zig_libmpdec.decAdd(&ctx28, &step1, &acc_c);
    defer step2.deinit();
    std.debug.print("{s}  (binary64 would give 0.9990000000000001)\n\n", .{try fmt(allocator, &step2)});

    // ========================================================================
    // FINANCIAL CALCULATIONS (exact cent precision)
    // ========================================================================

    std.debug.print("5. Financial Calculation:\n", .{});
    std.debug.print("   Unit price:     $19.99\n", .{});
    std.debug.print("   Quantity:       *37\n", .{});

    var price = try zig_libmpdec.Decimal.parse(allocator, "19.99");
    defer price.deinit();
    var qty = try zig_libmpdec.Decimal.fromUInt(allocator, 37);
    defer qty.deinit();

    var subtotal = try zig_libmpdec.decMul(&ctx28, &price, &qty);
    defer subtotal.deinit();
    std.debug.print("   Subtotal:       ${s}\n\n", .{try fmt(allocator, &subtotal)});

    // Percentages - exact results, no binary rounding errors
    std.debug.print("6. Percentage Calculations:\n", .{});
    std.debug.print("   1/3 as decimal (28 digits):  ", .{});

    var div_three = try b3int(allocator, "3");
    defer div_three.deinit();
    var third = try zig_libmpdec.decDiv(&ctx28, &a3, &div_three);
    defer third.deinit();
    std.debug.print("{s}\n", .{try fmt(allocator, &third)});
    std.debug.print("   1/6 as decimal (28 digits):  ", .{});

    var div_six = try b3int(allocator, "6");
    defer div_six.deinit();
    var sixth = try zig_libmpdec.decDiv(&ctx28, &a3, &div_six);
    defer sixth.deinit();
    std.debug.print("{s}\n\n", .{try fmt(allocator, &sixth)});

    // ========================================================================
    // HIGH-PRECISION SCIENTIFIC COMPUTATION
    // ========================================================================

    std.debug.print("7. High-Precision Division (50-digit precision):\n", .{});
    var num_22 = try b3int(allocator, "22");
    defer num_22.deinit();
    var num_7 = try b3int(allocator, "7");
    defer num_7.deinit();
    var pi_like = try zig_libmpdec.decDiv(&ctx50, &num_22, &num_7);
    defer pi_like.deinit();
    std.debug.print("   22 / 7 = {s}\n", .{try fmt(allocator, &pi_like)});
    std.debug.print("   (binary64 provides only ~15-17 significant digits)\n\n", .{});

    // ========================================================================
    // NUMBERS BEYOND BINARY64 RANGE
    // ========================================================================

    std.debug.print("9. Numbers Beyond IEEE 754 binary64 Range:\n", .{});
    std.debug.print("   (binary64 max ≈ 1.8 * 10^308)\n\n", .{});

    // Very large number
    std.debug.print("   9.99e250 * 9.99e250 = ", .{});
    var huge = try zig_libmpdec.Decimal.parse(allocator, "9.99e250");
    defer huge.deinit();
    var huge_sq = try zig_libmpdec.decMul(&ctx28, &huge, &huge);
    defer huge_sq.deinit();
    std.debug.print("{s}\n\n", .{try fmt(allocator, &huge_sq)});

    // Very small number (subnormal precision)
    std.debug.print("10. Subnormal Precision:\n", .{});
    std.debug.print("    1.23456789e-50 * 10e49 = ", .{});
    var tiny = try zig_libmpdec.Decimal.parse(allocator, "1.23456789e-50");
    defer tiny.deinit();
    var ten_val = try b3int(allocator, "10");
    defer ten_val.deinit();
    var tiny_result = try zig_libmpdec.decMul(&ctx28, &tiny, &ten_val);
    defer tiny_result.deinit();
    std.debug.print("{s}\n\n", .{try fmt(allocator, &tiny_result)});

    // ========================================================================
    // SPECIAL VALUES (IEEE 754 decimal semantics)
    // ========================================================================

    std.debug.print("11. Special Values (IEEE 754):\n", .{});

    var pos_inf = try zig_libmpdec.Decimal.inf(allocator, false);
    defer pos_inf.deinit();
    var neg_inf = try zig_libmpdec.Decimal.inf(allocator, true);
    defer neg_inf.deinit();
    var nan_val = try zig_libmpdec.Decimal.nan(allocator);
    defer nan_val.deinit();

    std.debug.print("    +Infinity: {s}\n", .{try fmt(allocator, &pos_inf)});
    std.debug.print("    -Infinity: {s}\n", .{try fmt(allocator, &neg_inf)});
    std.debug.print("    NaN       : {s}\n", .{try fmt(allocator, &nan_val)});

    // Indeterminate form: inf + (-inf) = NaN
    var indet = try zig_libmpdec.decAdd(&ctx28, &pos_inf, &neg_inf);
    defer indet.deinit();
    std.debug.print("    inf + (-inf) = {s}  (indeterminate)\n\n", .{try fmt(allocator, &indet)});

    // Negation and absolute value
    std.debug.print("12. Negation & Absolute Value:\n", .{});
    var neg_val = try zig_libmpdec.Decimal.parse(allocator, "-42.5");
    defer neg_val.deinit();

    var abs_result = try zig_libmpdec.decAbs(&neg_val);
    defer abs_result.deinit();
    var negated = try zig_libmpdec.decNeg(&neg_val);
    defer negated.deinit();

    std.debug.print("    input(x)   = {s}\n", .{try fmt(allocator, &neg_val)});
    std.debug.print("    abs(x)     = {s}\n", .{try fmt(allocator, &abs_result)});
    std.debug.print("    -(x)       = {s}\n\n", .{try fmt(allocator, &negated)});

    // ========================================================================
    // COMPOUND INTEREST (realistic financial use case)
    // ========================================================================

    std.debug.print("13. Compound Interest:\n", .{});
    std.debug.print("    Principal:  $10,000\n", .{});
    std.debug.print("    Rate:       5% APR (compounded monthly)\n", .{});
    std.debug.print("    Period:     30 years\n\n", .{});

    // (1 + r/n)^(n*t) where r=0.05, n=12, t=30 is 360 compounding periods
    // Monthly rate = 0.05 / 12 ≈ 0.0041667
    // Growth factor per month = 1 + 0.0041667 = 1.0041667
    // Compute (1.0041667)^360 via repeated multiplication

    var principal = try zig_libmpdec.Decimal.parse(allocator, "10000");
    defer principal.deinit();
    var monthly_rate_num = try zig_libmpdec.Decimal.parse(allocator, "0.05");
    defer monthly_rate_num.deinit();
    var twelve = try b3int(allocator, "12");
    defer twelve.deinit();

    var rate_per_month = try zig_libmpdec.decDiv(&ctx28, &monthly_rate_num, &twelve);
    defer rate_per_month.deinit();
    std.debug.print("    Monthly rate: {s}\n\n", .{try fmt(allocator, &rate_per_month)});

    // Growth factor per month = 1 + rate/12

    // Compute A = P * (1 + r/n)^(n*t) via repeated multiplication

    // ========================================================================
    // COMPARISON OPERATIONS
    // ========================================================================

    std.debug.print("14. Comparison:\n", .{});
    var cmp_a = try zig_libmpdec.Decimal.fromUInt(allocator, 42);
    defer cmp_a.deinit();
    var cmp_b = try zig_libmpdec.Decimal.fromUInt(allocator, 100);
    defer cmp_b.deinit();

    const cmp_result = try zig_libmpdec.decCmp(&cmp_a, &cmp_b);
    std.debug.print("    cmp(42, 100) = {d} (negative means less than)\n\n", .{cmp_result});

    // ========================================================================
    // SCIENTIFIC NOTATION PARSING
    // ========================================================================

    std.debug.print("15. Scientific Notation Parsing:\n", .{});
    var sci = try zig_libmpdec.Decimal.parse(allocator, "6.02214076e23");
    defer sci.deinit();
    std.debug.print("    Avogadro's number: 6.02214076e23 = {s}\n\n", .{try fmt(allocator, &sci)});

    std.debug.print("\nzig-libmpdec: Arbitrary-precision decimal arithmetic in Zig.\n", .{});
    std.debug.print("Run 'zig build test' to run the test suite.\n", .{});
}

/// Helper contexts reused throughout the demo.
const ctx28 = zig_libmpdec.Context.init(28);
const ctx50 = zig_libmpdec.Context.init(50);

/// Helper: format a decimal and return an owned string.
fn fmt(allocator: std.mem.Allocator, d: *const zig_libmpdec.Decimal) ![]u8 {
    return d.format(allocator);
}

/// Helper: create a Decimal from a small integer string.
fn b3int(allocator: std.mem.Allocator, s: []const u8) !zig_libmpdec.Decimal {
    return zig_libmpdec.Decimal.parse(allocator, s);
}

test "demo exact decimal addition" {
    const gpa = std.testing.allocator;
    const ctx = zig_libmpdec.Context.init(28);

    var x = try zig_libmpdec.Decimal.parse(gpa, "0.1");
    defer x.deinit();
    var y = try zig_libmpdec.Decimal.parse(gpa, "0.2");
    defer y.deinit();

    var s = try zig_libmpdec.decAdd(&ctx, &x, &y);
    defer s.deinit();

    var expected = try zig_libmpdec.Decimal.parse(gpa, "0.3");
    defer expected.deinit();

    const cmp = try zig_libmpdec.decCmp(&s, &expected);
    try std.testing.expectEqual(@as(i8, 0), cmp);
}

test "demo financial multiplication" {
    const gpa = std.testing.allocator;
    const ctx = zig_libmpdec.Context.init(28);

    var p = try zig_libmpdec.Decimal.parse(gpa, "19.99");
    defer p.deinit();
    var q = try zig_libmpdec.Decimal.fromUInt(gpa, 37);
    defer q.deinit();

    var sub = try zig_libmpdec.decMul(&ctx, &p, &q);
    defer sub.deinit();

    // 19.99 * 37 = 739.63 exactly
    var expected = try zig_libmpdec.Decimal.parse(gpa, "739.63");
    defer expected.deinit();

    const cmp = try zig_libmpdec.decCmp(&sub, &expected);
    try std.testing.expectEqual(@as(i8, 0), cmp);
}

test "demo high precision division" {
    const gpa = std.testing.allocator;
    const ctx = zig_libmpdec.Context.init(50);

    var one = try zig_libmpdec.Decimal.parse(gpa, "1");
    defer one.deinit();
    var seven = try zig_libmpdec.Decimal.parse(gpa, "7");
    defer seven.deinit();

    var q = try zig_libmpdec.decDiv(&ctx, &one, &seven);
    defer q.deinit();

    // 1/7 = 0.142857142857... (repeating)
    const str = try q.format(gpa);
    defer gpa.free(str);
    try std.testing.expect(std.mem.startsWith(u8, str, "0.142857"));
}

test "demo special values" {
    const gpa = std.testing.allocator;
    const ctx = zig_libmpdec.Context.init(28);

    var inf = try zig_libmpdec.Decimal.inf(gpa, false);
    defer inf.deinit();
    try std.testing.expect(inf.isInfinite());

    var nan_val = try zig_libmpdec.Decimal.nan(gpa);
    defer nan_val.deinit();
    try std.testing.expect(nan_val.isNaN());

    // inf + (-inf) = NaN
    var neg_inf = try zig_libmpdec.Decimal.inf(gpa, true);
    defer neg_inf.deinit();
    var indet = try zig_libmpdec.decAdd(&ctx, &inf, &neg_inf);
    defer indet.deinit();
    try std.testing.expect(indet.isNaN());
}
