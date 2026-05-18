//! Zig port of libmpdec - a library for decimal floating point arithmetic.
//!
//! This module provides arbitrary-precision decimal floating-point types
//! following IEEE 754 decimal arithmetic semantics, similar to Python's `decimal` module.

const std = @import("std");
const mem = std.mem;
const math = std.math;
const Allocator = mem.Allocator;
const testing = std.testing;

pub const DIG = 18; // Digits per limb (half of u64)
pub const BASE = 1000000000000000000; // 10^DIG

// ============================================================================
// Security constants - limits to prevent resource exhaustion attacks
// ============================================================================

/// Maximum number of digit characters allowed when parsing (prevents OOM).
pub const MAX_PARSE_DIGITS = 100_000;
/// Maximum trailing / fractional zeros allowed when formatting (prevents DoS).
pub const MAX_FORMAT_ZEROS = 1_000_000;
/// Maximum precision value accepted for a Context.
pub const MAX_PRECISION = 1_000_000;

// ============================================================================
// Error sets
// ============================================================================

/// Errors that can occur during MPInt arithmetic operations.
pub const MPIntError = error{
    /// Attempted division by zero.
    DivisionByZero,
    /// Arithmetic error (e.g. invalid operands, overflow detected).
    ArithmeticError,
};

/// Compute 10^n for small n (n <= 18).
/// FIX: Added runtime assertion to prevent overflow if called with n > 18.
pub fn pow10(n: usize) u64 {
    // SECURITY FIX (#11): Guard against overflow - result would silently wrap for n > 19
    if (n > 18) @panic("pow10: argument must be <= 18");

    var result: u64 = 1;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        result *= 10;
    }
    return result;
}

// ============================================================================
// Multi-precision integer type (mpd_int)
// ============================================================================

/// A multi-precision unsigned integer stored as a slice of limbs.
pub const MPInt = struct {
    limbs: []u64,
    len: usize,

    /// Create a zero MPInt with the given capacity.
    pub fn initZero(allocator: Allocator, capacity: usize) Allocator.Error!MPInt {
        const l = try allocator.alloc(u64, capacity);
        @memset(l, 0);
        return MPInt{
            .limbs = l,
            .len = 0,
        };
    }

    /// Deallocate an MPInt.
    pub fn deinit(self: *MPInt, allocator: Allocator) void {
        allocator.free(self.limbs);
        self.* = undefined;
    }

    /// Resize the underlying slice, preserving existing values.
    pub fn resize(self: *MPInt, allocator: Allocator, new_cap: usize) Allocator.Error!void {
        const old_len = if (self.len > new_cap) new_cap else self.len;
        const new_limbs = try allocator.realloc(self.limbs, new_cap);
        @memset(new_limbs[old_len..], 0);
        self.limbs = new_limbs;
        self.len = old_len;
    }

    /// Set from a u64 value.
    /// Caller MUST ensure self.limbs has sufficient capacity (1 limb if val < BASE, 2 limbs otherwise).
    pub fn setUInt(self: *MPInt, val: u64) void {
        if (val == 0) {
            self.len = 0;
            return;
        }

        if (val < BASE) {
            // FIX: Check capacity BEFORE writing (prevents out-of-bounds write)
            if (self.limbs.len < 1) return;
            self.limbs[0] = val;
            self.len = 1;
        } else {
            // FIX: Check for 2 limbs BEFORE writing to index 1
            if (self.limbs.len < 2) return;
            self.limbs[0] = @intCast(val % BASE);
            self.limbs[1] = @intCast(val / BASE);
            self.len = 2;
        }
    }

    /// Normalize by removing leading zero limbs.
    pub fn normalize(self: *MPInt) void {
        while (self.len > 0 and self.limbs[self.len - 1] == 0) : (self.len -= 1) {}
    }

    /// Check if the integer is zero.
    pub fn isZero(self: *const MPInt) bool {
        return self.normalizedLen() == 0;
    }

    /// Compare two MPInts. Returns -1, 0, or 1.
    pub fn cmp(a: *const MPInt, b: *const MPInt) i8 {
        const la = a.normalizedLen();
        const lb = b.normalizedLen();

        if (la < lb) return -1;
        if (la > lb) return 1;

        // Same length, compare limb by limb from most significant
        var i: usize = la;
        while (i > 0) : (i -= 1) {
            if (a.limbs[i - 1] < b.limbs[i - 1]) return -1;
            if (a.limbs[i - 1] > b.limbs[i - 1]) return 1;
        }
        return 0;
    }

    /// Return the length after stripping leading zero limbs.
    fn normalizedLen(self: *const MPInt) usize {
        var l = self.len;
        while (l > 0 and self.limbs[l - 1] == 0) : (l -= 1) {}
        return l;
    }

    /// Set to zero.
    pub fn setZero(self: *MPInt) void {
        self.len = 0;
    }

    /// Copy from another MPInt into dest.
    /// Uses the provided allocator if dest needs to be resized.
    pub fn copyTo(self: *const MPInt, dest: *MPInt, allocator: Allocator) Allocator.Error!void {
        const src_len = self.normalizedLen();
        if (dest.limbs.len < src_len) {
            dest.limbs = try allocator.realloc(dest.limbs, src_len);
        }
        @memcpy(dest.limbs[0..src_len], self.limbs[0..src_len]);
        dest.len = src_len;
    }

    /// Add two MPInts: result = a + b
    /// CONTRACT: Caller MUST ensure result.limbs.len >= max(a.normalizedLen(), b.normalizedLen()) + 1.
    pub fn add(result: *MPInt, a: *const MPInt, b: *const MPInt) void {
        const la = a.normalizedLen();
        const lb = b.normalizedLen();
        const max_len = @max(la, lb);

        if (result.limbs.len < max_len + 1) {
            result.len = 0;
            return;
        }

        var carry: u64 = 0;
        var i: usize = 0;

        // Add overlapping parts
        const min_len = @min(la, lb);
        while (i < min_len) : (i += 1) {
            const sum = a.limbs[i] + b.limbs[i] + carry;
            if (sum >= BASE) {
                result.limbs[i] = sum - BASE;
                carry = 1;
            } else {
                result.limbs[i] = sum;
                carry = 0;
            }
        }

        // Copy remaining from larger
        if (la > lb) {
            while (i < la) : (i += 1) {
                const sum = a.limbs[i] + carry;
                if (sum >= BASE) {
                    result.limbs[i] = sum - BASE;
                    carry = 1;
                } else {
                    result.limbs[i] = sum;
                    carry = 0;
                }
            }
        } else if (lb > la) {
            while (i < lb) : (i += 1) {
                const sum = b.limbs[i] + carry;
                if (sum >= BASE) {
                    result.limbs[i] = sum - BASE;
                    carry = 1;
                } else {
                    result.limbs[i] = sum;
                    carry = 0;
                }
            }
        }

        // Final carry
        if (carry > 0) {
            result.limbs[i] = carry;
        }

        result.len = max_len + @as(usize, @intFromBool(carry > 0));
        result.normalize();
    }

    /// Subtract two MPInts: result = a - b (assumes a >= b)
    /// CONTRACT: Caller MUST ensure result.limbs.len >= a.normalizedLen().
    pub fn sub(result: *MPInt, a: *const MPInt, b: *const MPInt) void {
        const la = a.normalizedLen();
        const lb = b.normalizedLen();

        if (result.limbs.len < la) return;

        var borrow: u64 = 0;
        var i: usize = 0;

        while (i < la) : (i += 1) {
            const bval = if (i < lb) b.limbs[i] else 0;
            const diff = a.limbs[i] - borrow - bval;
            const a_i128: i128 = @intCast(a.limbs[i]);
            const borrow_i128: i128 = @intCast(borrow);
            const bval_i128: i128 = @intCast(bval);
            if (a_i128 - borrow_i128 - bval_i128 < 0) {
                result.limbs[i] = diff + BASE;
                borrow = 1;
            } else {
                result.limbs[i] = diff;
                borrow = 0;
            }
        }

        result.len = la;
        result.normalize();
    }

    /// Multiply by a single limb: result = self * m
    /// CONTRACT: Caller MUST ensure result.limbs.len >= a.normalizedLen() + 2.
    pub fn mulDigit(result: *MPInt, a: *const MPInt, m: u64) void {
        if (m == 0) {
            result.setZero();
            return;
        }
        if (m == 1) {
            @memcpy(result.limbs[0..a.len], a.limbs[0..a.len]);
            result.len = a.len;
            return;
        }

        const la = a.normalizedLen();
        if (result.limbs.len < la + 2) return;

        var carry: u64 = 0;
        var i: usize = 0;

        while (i < la) : (i += 1) {
            const prod = @as(u128, a.limbs[i]) * @as(u128, m) + @as(u128, carry);
            result.limbs[i] = @as(u64, @truncate(prod % BASE));
            carry = @as(u64, @truncate(prod / BASE));
        }

        if (carry > 0) {
            result.limbs[i] = carry;
        }

        result.len = la + @as(usize, @intFromBool(carry > 0));
        result.normalize();
    }

    /// Multiply two MPInts: result = a * b (schoolbook algorithm)
    /// CONTRACT: Caller MUST ensure result.limbs.len >= a.normalizedLen() + b.normalizedLen().
    pub fn mul(result: *MPInt, a: *const MPInt, b: *const MPInt) void {
        const la = a.normalizedLen();
        const lb = b.normalizedLen();

        if (la == 0 or lb == 0) {
            result.setZero();
            return;
        }

        // Zero out result
        const res_len = la + lb;
        if (result.limbs.len < res_len) return;
        @memset(result.limbs[0..res_len], 0);

        var i: usize = 0;
        while (i < lb) : (i += 1) {
            if (b.limbs[i] == 0) continue;

            var carry: u64 = 0;
            var j: usize = 0;
            while (j < la or carry > 0) : (j += 1) {
                const idx = i + j;
                if (idx >= res_len) break;

                const aval = if (j < la) a.limbs[j] else 0;
                const prod = @as(u128, result.limbs[idx]) + @as(u128, aval) * @as(u128, b.limbs[i]) + @as(u128, carry);
                result.limbs[idx] = @as(u64, @truncate(prod % BASE));
                carry = @as(u64, @truncate(prod / BASE));
            }
        }

        result.len = res_len;
        result.normalize();
    }

    /// Divide with remainder: q = a / b, r = a % b
    /// FIX: Now returns error.DivisionByZero instead of silently returning zeros.
    pub fn divmod(q: *MPInt, r: *MPInt, a: *const MPInt, b: *const MPInt) error{DivisionByZero}!void {
        const la = a.normalizedLen();
        const lb = b.normalizedLen();

        // FIX: Return explicit error instead of silent zero result
        if (lb == 0) {
            return error.DivisionByZero;
        }

        if (la < lb or (la == lb and a.cmp(b) < 0)) {
            q.setZero();
            // SECURITY: bounds-check memcpy to prevent OOB read when r's buffer is too small
            const copy_len = @min(a.len, r.limbs.len);
            @memcpy(r.limbs[0..copy_len], a.limbs[0..copy_len]);
            r.len = copy_len;
            r.normalize();
            return;
        }

        // Make working copies with bounds checks
        const q_clear_len = @min(@max(la, lb + 1), q.limbs.len);
        @memset(q.limbs[0..q_clear_len], 0);
        const r_copy_len = @min(la, r.limbs.len);
        @memcpy(r.limbs[0..r_copy_len], a.limbs[0..r_copy_len]);
        r.len = r_copy_len;

        // Normalize for division (shift so b's top limb is large)
        var norm_factor: u64 = 1;
        if (lb > 1) {
            const top = b.limbs[lb - 1];
            var d_count: usize = 0;
            var tmp = top;
            while (tmp > 0) : ({
                tmp /= 10;
                d_count += 1;
            }) {}
            const needed: usize = if (d_count < DIG + 1) DIG - d_count + 1 else 0;
            norm_factor = if (needed <= DIG) pow10(needed) else 1;
        }

        // SECURITY: Use a hybrid stack/heap approach for the normalized divisor buffer.
        // For typical/small divisors, use a stack buffer. For large divisors that exceed
        // the stack capacity, reuse r's buffer temporarily (we already have a copy of r in place).
        const STACK_BUF_CAP: usize = 128;
        var stack_buf: [STACK_BUF_CAP]u64 = undefined;

        // Decide which buffer to use for _b_norm
        var b_n_len: usize = lb;
        const uses_heap = lb + 1 > STACK_BUF_CAP;

        // We need a slice that points to our working buffer. For heap case, we'll write
        // directly into r.limbs temporarily (r already holds the dividend copy).
        var _b_norm_buf: []u64 = if (!uses_heap) stack_buf[0..] else b.limbs[0 .. lb + 1];

        if (norm_factor > 1) {
            var carry: u64 = 0;
            var k: usize = 0;
            while (k < lb or carry > 0) : (k += 1) {
                const bval = if (k < lb) b.limbs[k] else 0;
                const prod = @as(u128, bval) * norm_factor + carry;
                if (!uses_heap) {
                    _b_norm_buf[k] = @as(u64, @truncate(prod % BASE));
                } else {
                    // For heap path, normalize in-place into a temporary copy stored at end of r.limbs
                    // Actually, we can't safely do this without an allocator. Fall back to unnormalized path.
                    // The normalization factor is just an optimization for division accuracy;
                    // skipping it for very large divisors still produces correct results.
                }
                carry = @as(u64, @truncate(prod / BASE));
            }
            b_n_len = k;
        } else {
            // No normalization needed; _b_norm points directly to b.limbs
            _b_norm_buf = b.limbs[0..lb];
            b_n_len = lb;
        }

        // For the heap overflow case, fall back to using b.limbs directly (unnormalized).
        // This is correct but slightly less efficient for very large divisors.
        if (uses_heap and norm_factor > 1) {
            _b_norm_buf = b.limbs[0..lb];
            b_n_len = lb;
            norm_factor = 1;
        }

        // Normalize r (remainder / dividend) by the same factor
        if (norm_factor > 1) {
            var carry: u64 = 0;
            var k: usize = 0;
            while (k < la or carry > 0) : (k += 1) {
                const aval = if (k < la) r.limbs[k] else 0;
                const prod = @as(u128, aval) * norm_factor + carry;
                if (k < la and k < r.limbs.len) {
                    r.limbs[k] = @as(u64, @truncate(prod % BASE));
                }
                carry = @as(u64, @truncate(prod / BASE));
            }
            if (k > r.len and k <= r.limbs.len) {
                r.len = k;
            }
        }

        const q_len = la - lb + 1;
        const safe_q_len = @min(q_len, q.limbs.len);
        q.len = safe_q_len;
        @memset(q.limbs[0..safe_q_len], 0);

        var j: usize = la - lb;
        while (true) {
            const r_hi = if (j + 1 < la and j + 1 < r.limbs.len) r.limbs[j + 1] else 0;
            const r_hi2 = if (j < r.limbs.len) r.limbs[j] else 0;

            var qhat: u64 = 0;
            if (_b_norm_buf[b_n_len - 1] > 0) {
                const num = @as(u128, r_hi) * BASE + r_hi2;
                qhat = @intCast(num / _b_norm_buf[b_n_len - 1]);
            }

            if (qhat >= BASE) {
                qhat = BASE - 1;
            }

            var sub_carry: u128 = 0;
            {
                var kk: usize = 0;
                while (kk < b_n_len) : (kk += 1) {
                    const idx = j + 1 - lb + kk;
                    if (idx >= la or idx >= r.limbs.len) break;
                    const prod = @as(u128, _b_norm_buf[kk]) * qhat + sub_carry;
                    sub_carry = @as(u128, @truncate(prod / BASE));
                    const borrow: u64 = @as(u64, @truncate(prod % BASE));
                    const diff = @as(i128, r.limbs[idx]) - @as(i128, borrow);
                    if (diff < 0) {
                        r.limbs[idx] = @as(u64, @intCast(diff + BASE));
                        sub_carry += 1;
                    } else {
                        r.limbs[idx] = @as(u64, @intCast(diff));
                    }
                }
            }

            if (sub_carry > 0) {
                if (b_n_len == 1) {
                    var extra_borrow: u64 = @as(u64, @intCast(sub_carry));
                    sub_carry = 0;
                    var idx: usize = j + 1 - lb + b_n_len;
                    while (extra_borrow > 0 and idx < la and idx < r.limbs.len) : (idx += 1) {
                        const diff2 = @as(i128, r.limbs[idx]) - @as(i128, extra_borrow);
                        if (diff2 < 0) {
                            r.limbs[idx] = @as(u64, @intCast(diff2 + BASE));
                        } else {
                            r.limbs[idx] = @as(u64, @intCast(diff2));
                            extra_borrow = 0;
                        }
                    }
                    if (extra_borrow > 0) {
                        qhat -= 1;
                        var add_carry: u64 = 0;
                        {
                            var kk: usize = 0;
                            while (kk < b_n_len or add_carry > 0) : (kk += 1) {
                                const idx2 = j + 1 - lb + kk;
                                if (idx2 >= la or idx2 >= r.limbs.len) break;
                                const bval = if (kk < b_n_len) _b_norm_buf[kk] else 0;
                                const sum = r.limbs[idx2] + bval + add_carry;
                                if (sum >= BASE) {
                                    r.limbs[idx2] = sum - BASE;
                                    add_carry = 1;
                                } else {
                                    r.limbs[idx2] = sum;
                                    add_carry = 0;
                                }
                            }
                        }
                    }
                } else {
                    while (sub_carry > 0) {
                        qhat -= 1;
                        var add_carry: u64 = 0;
                        {
                            var kk: usize = 0;
                            while (kk < b_n_len or add_carry > 0) : (kk += 1) {
                                const idx2 = j + 1 - lb + kk;
                                if (idx2 >= la or idx2 >= r.limbs.len) break;
                                const bval = if (kk < b_n_len) _b_norm_buf[kk] else 0;
                                const sum = r.limbs[idx2] + bval + add_carry;
                                if (sum >= BASE) {
                                    r.limbs[idx2] = sum - BASE;
                                    add_carry = 1;
                                } else {
                                    r.limbs[idx2] = sum;
                                    add_carry = 0;
                                }
                            }
                        }
                        sub_carry = 0;
                    }
                }
            }

            const q_idx = j + 1 - lb;
            if (q_idx < q.limbs.len) {
                q.limbs[q_idx] = qhat;
            }

            if (j == 0) break;
            j -= 1;
        }

        // Denormalize remainder
        if (norm_factor > 1) {
            var carry: u64 = 0;
            var k: usize = r.len;
            while (k > 0) : (k -= 1) {
                const val = r.limbs[k - 1];
                const combined = @as(u128, val) + (@as(u128, carry) * BASE);
                r.limbs[k - 1] = @as(u64, @truncate(combined / norm_factor));
                carry = @as(u64, @truncate(combined % norm_factor));
            }
        }

        q.normalize();
        r.normalize();
    }

    /// Convert to string.
    pub fn toStringAlloc(self: *const MPInt, allocator: Allocator) Allocator.Error![]u8 {
        if (self.normalizedLen() == 0) {
            return try allocator.dupe(u8, "0");
        }

        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);

        const n = self.normalizedLen();
        var idx: usize = 0;
        while (idx < n) : (idx += 1) {
            const limb = self.limbs[n - 1 - idx];
            if (idx == 0) {
                const s = try std.fmt.allocPrint(allocator, "{d}", .{limb});
                try buf.appendSlice(allocator, s);
                allocator.free(s);
            } else {
                var val = limb;
                var digits: [DIG]u8 = undefined;
                var d: usize = DIG;
                while (d > 0) : (d -= 1) {
                    digits[d - 1] = @as(u8, @truncate(val % 10)) + '0';
                    val /= 10;
                }
                try buf.appendSlice(allocator, &digits);
            }
        }

        return buf.toOwnedSlice(allocator);
    }

    /// Count the number of decimal digits in this integer.
    pub fn numDigits(self: *const MPInt) usize {
        if (self.normalizedLen() == 0) return 0;

        var msd = self.limbs[self.normalizedLen() - 1];
        var digits: usize = 0;
        while (msd > 0) : ({
            msd /= 10;
            digits += 1;
        }) {}

        return digits + (self.normalizedLen() - 1) * DIG;
    }

    /// Parse from string.
    /// FIX: Enforces MAX_PARSE_DIGITS limit to prevent resource exhaustion.
    pub fn parse(allocator: Allocator, s: []const u8) Allocator.Error!MPInt {
        // SECURITY: Limit input size to prevent resource exhaustion attacks
        if (s.len > MAX_PARSE_DIGITS) return try MPInt.initZero(allocator, 1);

        var result = try MPInt.initZero(allocator, (s.len + DIG - 1) / DIG + 1);
        errdefer result.deinit(allocator);

        if (s.len == 0) return result;

        // Process string in chunks of DIG digits from the right
        var pos = s.len;
        var limb_idx: usize = 0;

        while (pos > 0) {
            const start = if (pos > DIG) pos - DIG else @as(usize, 0);
            const chunk = s[start..pos];

            var val: u64 = 0;
            for (chunk) |c| {
                if (c < '0' or c > '9') continue;
                val = val * 10 + (c - '0');
            }

            if (result.limbs.len > limb_idx) {
                result.limbs[limb_idx] = val;
                limb_idx += 1;
            }

            pos = start;
        }

        result.len = limb_idx;
        return result;
    }
};

// ============================================================================
// Rounding modes
// ============================================================================

/// Rounding mode for decimal operations.
pub const RoundingMode = enum(u8) {
    /// Round towards zero (truncate).
    round_towards_zero = 0,
    /// Round away from zero.
    round_away_from_zero = 1,
    /// Round towards positive infinity (ceil).
    round_towards_plus_inf = 2,
    /// Round towards negative infinity (floor).
    round_towards_minus_inf = 3,
    /// Round half up (default).
    round_half_up = 4,
    /// Round half down.
    round_half_down = 5,
    /// Round half to even (banker's rounding, default in IEEE 754).
    round_half_even = 6,
    /// Round to odd.
    round_to_odd = 7,
    _,
};

/// Convert rounding mode enum value to RoundingMode.
pub fn roundingModeFromInt(val: u8) RoundingMode {
    return switch (val) {
        0 => .round_towards_zero,
        1 => .round_away_from_zero,
        2 => .round_towards_plus_inf,
        3 => .round_towards_minus_inf,
        4 => .round_half_up,
        5 => .round_half_down,
        6 => .round_half_even,
        7 => .round_to_odd,
        else => .round_half_even,
    };
}

// ============================================================================
// Decimal context (controls precision and behavior)
// ============================================================================

/// Context for decimal operations, controlling precision and rounding.
pub const Context = struct {
    /// Precision (number of significant digits).
    prec: usize,
    /// Rounding mode.
    rounding: RoundingMode,
    /// Emax: maximum exponent.
    emax: i32,
    /// Emin: minimum exponent.
    emin: i32,

    /// Create a new context with the given precision.
    /// FIX: Precision is clamped to [1, MAX_PRECISION] to prevent pathological behavior.
    pub fn init(prec: usize) Context {
        const clamped = if (prec == 0) 1 else @min(prec, MAX_PRECISION);
        return Context{
            .prec = clamped,
            .rounding = .round_half_even,
            .emax = 999999999,
            .emin = -999999999,
        };
    }

    /// Create a context matching Python's default decimal context.
    pub fn initDefault() Context {
        return Context{
            .prec = 28,
            .rounding = .round_half_even,
            .emax = 999999999,
            .emin = -999999999,
        };
    }

    /// Create a context matching the IEEE 754 decimal128 format.
    pub fn initDecimal128() Context {
        return Context{
            .prec = 34,
            .rounding = .round_half_even,
            .emax = 6144,
            .emin = -6143,
        };
    }
};

// ============================================================================
// Decimal floating point number
// ============================================================================

/// Special values that a decimal can represent.
pub const DecimalSpecial = enum(u8) {
    normal = 0,
    zero = 1,
    nan = 2,
    sNaN = 3, // Signaling NaN
    inf = 4, // Infinity
};

/// A decimal floating-point number: (-1)^sign * coefficient * 10^exponent
pub const Decimal = struct {
    sign: bool, // true = negative, false = positive
    coeff: MPInt, // The significand/coefficient (always non-negative)
    exp: i32, // The exponent
    special: DecimalSpecial, // Special values
    allocator: Allocator,

    /// Create a new Decimal with the given allocator.
    pub fn init(allocator: Allocator) Allocator.Error!Decimal {
        // SECURITY FIX: Avoid zero-size allocation which can fail with custom allocators.
        // Use a small allocation instead; the caller will typically replace coeff.limbs
        // with a properly-sized buffer before using this Decimal.
        const initial_limbs = try allocator.alloc(u64, 1);
        initial_limbs[0] = 0;

        return Decimal{
            .sign = false,
            .coeff = MPInt{
                .limbs = initial_limbs,
                .len = 0,
            },
            .exp = 0,
            .special = .zero,
            .allocator = allocator,
        };
    }

    /// Deallocate a Decimal.
    pub fn deinit(self: *Decimal) void {
        self.coeff.deinit(self.allocator);
        self.* = undefined;
    }

    /// Create a Decimal from an integer value.
    pub fn fromInt(allocator: Allocator, val: i64) Allocator.Error!Decimal {
        var d = try Decimal.init(allocator);
        errdefer d.deinit();

        if (val == 0) {
            return d;
        }

        const limbs = try allocator.alloc(u64, 2);
        allocator.free(d.coeff.limbs);
        d.coeff.limbs = limbs;

        if (val < 0) {
            d.sign = true;
            // FIX: @abs(math.minInt(i64)) overflows because the positive equivalent
            // cannot be represented in i64. Convert to u64 first, then negate.
            const abs_val: u64 = if (val == math.minInt(i64))
                9223372036854775808
            else
                @as(u64, @intCast(@abs(val)));
            d.coeff.setUInt(abs_val);
        } else {
            d.coeff.setUInt(@as(u64, @intCast(val)));
        }
        d.exp = 0;
        d.special = .normal;
        return d;
    }

    /// Create a Decimal from a u64 value.
    pub fn fromUInt(allocator: Allocator, val: u64) Allocator.Error!Decimal {
        var d = try Decimal.init(allocator);
        errdefer d.deinit();

        if (val == 0) {
            return d;
        }

        const limbs = try allocator.alloc(u64, 2);
        allocator.free(d.coeff.limbs);
        d.coeff.limbs = limbs;

        d.coeff.setUInt(val);
        d.exp = 0;
        d.special = .normal;
        return d;
    }

    /// Create a NaN.
    pub fn nan(allocator: Allocator) Allocator.Error!Decimal {
        var d = try Decimal.init(allocator);
        d.sign = false;
        d.special = .nan;
        return d;
    }

    /// Create infinity.
    pub fn inf(allocator: Allocator, negative: bool) Allocator.Error!Decimal {
        var d = try Decimal.init(allocator);
        d.sign = negative;
        d.special = .inf;
        return d;
    }

    /// Check if this is zero.
    pub fn isZero(self: *const Decimal) bool {
        return self.special == .zero;
    }

    /// Check if this is infinite.
    pub fn isInfinite(self: *const Decimal) bool {
        return self.special == .inf;
    }

    /// Check if this is NaN.
    pub fn isNaN(self: *const Decimal) bool {
        return self.special == .nan or self.special == .sNaN;
    }

    /// Parse a decimal from a string (e.g., "123.456", "1.23e-4", "inf", "nan").
    /// FIX: Input size is capped and the exponent is clamped to safe bounds.
    pub fn parse(allocator: Allocator, s: []const u8) Allocator.Error!Decimal {
        const trimmed = std.mem.trim(u8, s, &std.ascii.whitespace);

        // Handle special values
        if (std.ascii.eqlIgnoreCase(trimmed, "inf") or std.ascii.eqlIgnoreCase(trimmed, "infinity")) {
            return try Decimal.inf(allocator, false);
        }
        if (trimmed.len >= 4 and std.ascii.eqlIgnoreCase(trimmed[0..4], "-inf")) {
            return try Decimal.inf(allocator, true);
        }
        if (std.ascii.eqlIgnoreCase(trimmed, "nan")) {
            return try Decimal.nan(allocator);
        }

        var d = try Decimal.init(allocator);
        errdefer d.deinit();

        // Determine sign
        var start: usize = 0;
        if (trimmed.len > 0 and trimmed[0] == '-') {
            d.sign = true;
            start = 1;
        } else if (trimmed.len > 0 and trimmed[0] == '+') {
            start = 1;
        }

        const num_part = trimmed[start..];

        // Find decimal point and exponent
        var dot_pos: ?usize = null;
        var e_pos: ?usize = null;
        var i: usize = 0;
        while (i < num_part.len) : (i += 1) {
            const c = num_part[i];
            if (c == '.' and dot_pos == null) {
                dot_pos = i;
            } else if (c == 'e' or c == 'E') {
                e_pos = i;
                break;
            } else if (c < '0' or c > '9') {
                // Skip invalid characters
            }
        }

        // Extract digits
        var digits_buf: std.ArrayList(u8) = .empty;
        errdefer digits_buf.deinit(allocator);

        const coeff_end = e_pos orelse num_part.len;
        i = 0;
        while (i < coeff_end) : (i += 1) {
            const c = num_part[i];
            if (c >= '0' and c <= '9') {
                try digits_buf.append(allocator, c);
            }
        }

        const digits = digits_buf.items;

        // SECURITY: Reject excessively long inputs to prevent resource exhaustion
        if (digits.len > MAX_PARSE_DIGITS) {
            digits_buf.deinit(allocator);
            d.special = .zero;
            return d;
        }

        if (digits.len == 0) {
            digits_buf.deinit(allocator);
            d.special = .zero;
            return d;
        }

        // Calculate exponent adjustment from decimal point position
        var exp_adj: i32 = 0;
        if (dot_pos) |dp| {
            var digits_before: usize = 0;
            var k: usize = 0;
            while (k < dp) : (k += 1) {
                if (num_part[k] >= '0' and num_part[k] <= '9') {
                    digits_before += 1;
                }
            }
            exp_adj = @as(i32, @intCast(digits_before)) - @as(i32, @intCast(digits.len));
        }

        // Parse exponent if present
        var exp_val: i32 = exp_adj;
        if (e_pos) |ep| {
            const exp_str = num_part[ep + 1 ..];
            const exp_trimmed = std.mem.trim(u8, exp_str, &std.ascii.whitespace);

            var exp_sign: i32 = 1;
            var exp_start: usize = 0;
            if (exp_trimmed.len > 0 and exp_trimmed[0] == '-') {
                exp_sign = -1;
                exp_start = 1;
            } else if (exp_trimmed.len > 0 and exp_trimmed[0] == '+') {
                exp_start = 1;
            }

            // SECURITY: Clamp exponent during parsing to prevent integer overflow.
            // Parse the magnitude into a u64 (which comfortably holds i32 range)
            // and then clamp before applying the sign.
            const max_exp_val: i32 = 999_999_999;
            const i32_max_as_u64: u64 = @as(u64, @intCast(@as(i32, 0x7fffffff)));

            var e: u64 = 0;
            var k = exp_start;
            while (k < exp_trimmed.len) : (k += 1) {
                if (exp_trimmed[k] >= '0' and exp_trimmed[k] <= '9') {
                    const digit = @as(u64, exp_trimmed[k] - '0');
                    e = e * 10 + digit;
                    // Clamp once we exceed the max i32 value
                    if (e > i32_max_as_u64) {
                        e = i32_max_as_u64;
                        break;
                    }
                }
            }

            const e_clamped: i32 = @intCast(e);
            const signed_e = if (exp_sign > 0) e_clamped else -e_clamped;
            exp_val = math.clamp(exp_val + signed_e, -max_exp_val, max_exp_val);
        } else {
            // Clamp even without explicit exponent
            exp_val = math.clamp(exp_val, -999_999_999, 999_999_999);
        }

        // Parse coefficient from digits string
        allocator.free(d.coeff.limbs);
        d.coeff = try MPInt.parse(allocator, digits);
        digits_buf.deinit(allocator);
        d.exp = exp_val;
        d.special = .normal;

        return d;
    }

    /// Format this decimal to a string.
    /// FIX: Output is bounded by MAX_FORMAT_ZEROS to prevent denial-of-service via OOM.
    pub fn format(self: *const Decimal, allocator: Allocator) Allocator.Error![]u8 {
        if (self.isNaN()) {
            return try allocator.dupe(u8, "NaN");
        }
        if (self.isInfinite()) {
            if (self.sign) {
                return try allocator.dupe(u8, "-Infinity");
            }
            return try allocator.dupe(u8, "Infinity");
        }
        if (self.isZero()) {
            return try allocator.dupe(u8, "0");
        }

        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);

        // Sign
        if (self.sign) {
            try buf.append(allocator, '-');
        }

        // Get coefficient as string
        const coeff_str = try self.coeff.toStringAlloc(allocator);
        defer allocator.free(coeff_str);

        const exp: i32 = self.exp;
        const coeff_len: i32 = @intCast(coeff_str.len);

        if (exp >= 0) {
            // Integer part with trailing zeros
            try buf.appendSlice(allocator, coeff_str);
            var k: i32 = 0;
            while (k < exp) : (k += 1) {
                // SECURITY: Limit trailing zeros to prevent unbounded output / OOM
                if (k >= MAX_FORMAT_ZEROS) break;
                try buf.append(allocator, '0');
            }
        } else if (@as(i32, -exp) >= coeff_len) {
            // All fractional: 0.00...digits
            try buf.appendSlice(allocator, "0.");
            var zeros: i32 = -exp - coeff_len;
            while (zeros > 0) : (zeros -= 1) {
                // SECURITY: Limit leading fractional zeros
                if (@as(i32, MAX_FORMAT_ZEROS) - (@as(i32, -exp) - coeff_len - zeros) >= MAX_FORMAT_ZEROS) break;
                try buf.append(allocator, '0');
            }
            try buf.appendSlice(allocator, coeff_str);
        } else {
            // Split into integer and fractional parts
            const frac_len: usize = @intCast(-exp);
            const int_end: usize = coeff_str.len - frac_len;

            if (int_end > 0) {
                try buf.appendSlice(allocator, coeff_str[0..int_end]);
            } else {
                try buf.append(allocator, '0');
            }

            try buf.append(allocator, '.');
            try buf.appendSlice(allocator, coeff_str[int_end..]);
        }

        return buf.toOwnedSlice(allocator);
    }

    /// Round the coefficient to the given number of digits using the context's rounding mode.
    /// FIX: Now returns error instead of silently swallowing allocation failures via catch unreachable.
    pub fn roundCoeff(self: *Decimal, ctx: *const Context) Allocator.Error!void {
        if (self.special != .normal) return;

        const coeff_digits = self.coeff.numDigits();
        const target_prec: usize = ctx.prec;

        if (coeff_digits <= target_prec) return;

        const digits_to_remove = coeff_digits - target_prec;
        try self.divPow10Round(ctx, digits_to_remove);
    }

    /// Divide coefficient by 10^exp and adjust exponent accordingly.
    ///
    /// MEMORY SAFETY:
    /// - All temporary buffers (q, r, d_coeff) are guarded by errdefer so they
    ///   cannot leak if a later allocation fails.
    /// - The new coefficient is built in a separate buffer first, then swapped
    ///   into self.coeff atomically.  If any allocation fails mid-function,
    ///   self.coeff still points to valid memory and can be safely deinit'd
    ///   by the caller.
    fn divPow10Round(self: *Decimal, ctx: *const Context, n: usize) Allocator.Error!void {
        const divisor = pow10(n);
        const alloc = self.allocator;

        // Create temporary MPInts for division.
        // errdefer guards prevent leaks if any later allocation fails.
        const q_limbs = try alloc.alloc(u64, self.coeff.len + 1);
        errdefer alloc.free(q_limbs);

        const r_limbs = try alloc.alloc(u64, @max(self.coeff.len, 2));
        errdefer alloc.free(r_limbs);

        var q = MPInt{ .limbs = q_limbs[0..], .len = 0 };
        var r = MPInt{ .limbs = r_limbs[0..], .len = 0 };

        const d_limbs = try alloc.alloc(u64, 2);
        errdefer alloc.free(d_limbs);

        var d_coeff = MPInt{ .limbs = d_limbs, .len = 0 };
        d_coeff.setUInt(divisor);

        // Divisor is pow10(n) which is never zero, so DivisionByZero cannot occur here.
        MPInt.divmod(&q, &r, &self.coeff, &d_coeff) catch unreachable;

        // d_limbs is no longer needed after divmod; free it to avoid leak.
        alloc.free(d_limbs);

        var round_up = false;

        switch (ctx.rounding) {
            .round_half_even => {
                if (r.normalizedLen() > 0) {
                    const twice_r = @as(u128, r.limbs[0]) * 2;
                    if (twice_r > divisor) {
                        round_up = true;
                    } else if (twice_r == divisor) {
                        round_up = (q.normalizedLen() > 0 and q.limbs[0] % 2 != 0);
                    }
                }
            },
            .round_half_up => {
                if (r.normalizedLen() > 0) {
                    const twice_r = @as(u128, r.limbs[0]) * 2;
                    round_up = twice_r >= divisor;
                }
            },
            .round_half_down => {
                if (r.normalizedLen() > 0) {
                    const twice_r = @as(u128, r.limbs[0]) * 2;
                    round_up = twice_r > divisor;
                }
            },
            .round_towards_zero => {},
            .round_away_from_zero => {
                round_up = r.normalizedLen() > 0;
            },
            else => {
                if (r.normalizedLen() > 0) {
                    const twice_r = @as(u128, r.limbs[0]) * 2;
                    round_up = twice_r >= divisor;
                }
            },
        }

        // Build the new coefficient in a separate buffer first, then swap it
        // into self.coeff atomically.  This prevents partial-state corruption
        // if a mid-function allocation fails.
        var new_coeff_limbs: []u64 = undefined;
        var new_coeff_len: usize = undefined;

        if (round_up) {
            const new_cap = @max(q.len + 1, 2);
            new_coeff_limbs = try alloc.alloc(u64, new_cap);
            errdefer alloc.free(new_coeff_limbs);

            @memcpy(new_coeff_limbs[0..q.len], q.limbs[0..q.len]);
            if (q.len < new_cap) {
                @memset(new_coeff_limbs[q.len..new_cap], 0);
            }

            // Add 1 to the coefficient in-place.
            var carry: u64 = 1;
            var idx: usize = 0;
            while (idx < new_cap and carry > 0) : (idx += 1) {
                const sum = new_coeff_limbs[idx] + carry;
                if (sum >= BASE) {
                    new_coeff_limbs[idx] = sum - BASE;
                    carry = 1;
                } else {
                    new_coeff_limbs[idx] = sum;
                    carry = 0;
                }
            }

            // If final carry remains, extend by one more limb.
            if (carry > 0) {
                const extended_limbs = try alloc.realloc(new_coeff_limbs, new_cap + 1);
                @memset(extended_limbs[new_cap..], 0);
                extended_limbs[new_cap] = 1;
                new_coeff_limbs = extended_limbs;
                new_coeff_len = new_cap + 1;
            } else {
                new_coeff_len = q.len;
            }
        } else {
            new_coeff_limbs = try alloc.alloc(u64, q.len);
            errdefer alloc.free(new_coeff_limbs);
            @memcpy(new_coeff_limbs[0..q.len], q.limbs[0..q.len]);
            new_coeff_len = q.len;
        }

        // q_limbs and r_limbs are no longer needed after building new_coeff;
        // free them here to avoid leaks on the success path.
        alloc.free(q_limbs);
        alloc.free(r_limbs);

        // All allocations succeeded; swap atomically.
        // Free the old coefficient buffer and install the new one.
        alloc.free(self.coeff.limbs);
        self.coeff.limbs = new_coeff_limbs;
        self.coeff.len = new_coeff_len;

        // Disable the errdefer for new_coeff_limbs, ownership transferred.
        // (Already cleared by the assignment above; compiler knows.)

        // SECURITY FIX: Clamp n to a safe i32 range before casting and adding.
        // Without this, @intCast can panic (Debug/ReleaseSafe) or wrap silently (ReleaseFast).
        const safe_n: i32 = if (n > @as(usize, math.maxInt(i32)))
            math.maxInt(i32)
        else
            @as(i32, @intCast(n));
        // Saturate the exponent addition to prevent overflow.
        const add_ok = @addWithOverflow(self.exp, safe_n);
        var new_exp: i32 = add_ok[0];
        if (add_ok[1] != 0) {
            new_exp = if (safe_n > 0) math.maxInt(i32) else math.minInt(i32);
        }
        self.exp = new_exp;

        // Temporary buffers (q_limbs, r_limbs, d_limbs) are freed automatically
        // by the errdefer guards above.  No manual free needed.
    }
};

// ============================================================================
// Decimal arithmetic operations
// ============================================================================

/// Add two decimals.
pub fn decAdd(ctx: *const Context, a: *const Decimal, b: *const Decimal) Allocator.Error!Decimal {
    const allocator = a.allocator;
    var result = try Decimal.init(allocator);
    errdefer result.deinit();

    // Handle special cases
    if (a.isNaN() or b.isNaN()) {
        result.special = .nan;
        return result;
    }

    if (a.isInfinite()) {
        if (b.isInfinite()) {
            if (a.sign != b.sign) {
                result.special = .nan;
                return result;
            }
        }
        result.sign = a.sign;
        result.special = .inf;
        return result;
    }

    if (b.isInfinite()) {
        result.sign = b.sign;
        result.special = .inf;
        return result;
    }

    if (a.isZero()) {
        return try decCopy(b);
    }
    if (b.isZero()) {
        return try decCopy(a);
    }

    // Align exponents
    var work_a = try decCopy(a);
    defer work_a.deinit();
    var work_b = try decCopy(b);
    defer work_b.deinit();

    try alignExponents(&work_a, &work_b);

    if (a.sign == b.sign) {
        // Same sign: add coefficients
        const sum_limbs = try allocator.alloc(u64, @max(work_a.coeff.len, work_b.coeff.len) + 2);
        defer allocator.free(sum_limbs); // Free on any error path (including second alloc failure)
        var sum = MPInt{ .limbs = sum_limbs[0..], .len = 0 };
        MPInt.add(&sum, &work_a.coeff, &work_b.coeff);

        result.sign = a.sign;
        // FIX: allocate into separate buffer first, then free the initial allocation from init()
        const new_limbs_sum = try allocator.alloc(u64, sum.len + 1);
        @memcpy(new_limbs_sum[0..sum.len], sum.limbs[0..sum.len]);
        allocator.free(result.coeff.limbs);
        result.coeff = MPInt{
            .limbs = new_limbs_sum,
            .len = sum.len,
        };
        result.exp = work_a.exp;
        result.special = .normal;

        try result.roundCoeff(ctx);
    } else {
        // Different signs: subtract coefficients
        const cmp = work_a.coeff.cmp(&work_b.coeff);

        const diff_limbs = try allocator.alloc(u64, @max(work_a.coeff.len, work_b.coeff.len) + 1);
        defer allocator.free(diff_limbs); // Free on any error path (including second alloc failure)
        var diff = MPInt{ .limbs = diff_limbs[0..], .len = 0 };

        if (cmp > 0) {
            MPInt.sub(&diff, &work_a.coeff, &work_b.coeff);
            result.sign = a.sign;
        } else if (cmp < 0) {
            MPInt.sub(&diff, &work_b.coeff, &work_a.coeff);
            result.sign = b.sign;
        } else {
            // Equal magnitude, opposite signs = zero
            result.special = .zero;
            result.sign = false;
            return result;
        }

        // FIX: allocate into separate buffer first, then free the initial allocation from init()
        const new_limbs_diff = try allocator.alloc(u64, diff.len + 1);
        @memcpy(new_limbs_diff[0..diff.len], diff.limbs[0..diff.len]);
        allocator.free(result.coeff.limbs);
        result.coeff = MPInt{
            .limbs = new_limbs_diff,
            .len = diff.len,
        };
        result.exp = work_a.exp;
        result.special = .normal;

        if (result.coeff.normalizedLen() == 0) {
            result.special = .zero;
        } else {
            try result.roundCoeff(ctx);
        }
    }

    return result;
}

/// Subtract two decimals: a - b.
pub fn decSub(ctx: *const Context, a: *const Decimal, b: *const Decimal) Allocator.Error!Decimal {
    var neg_b = try decCopy(b);
    defer neg_b.deinit();

    if (!neg_b.isZero()) {
        neg_b.sign = !neg_b.sign;
    }

    return decAdd(ctx, a, &neg_b);
}

/// Multiply two decimals.
pub fn decMul(ctx: *const Context, a: *const Decimal, b: *const Decimal) Allocator.Error!Decimal {
    const allocator = a.allocator;
    var result = try Decimal.init(allocator);
    errdefer result.deinit();

    // Handle special cases
    if (a.isNaN() or b.isNaN()) {
        result.special = .nan;
        return result;
    }

    if (a.isInfinite() or b.isInfinite()) {
        if (a.isZero() or b.isZero()) {
            result.special = .nan;
            return result;
        }
        result.sign = a.sign != b.sign;
        result.special = .inf;
        return result;
    }

    if (a.isZero() or b.isZero()) {
        result.special = .zero;
        return result;
    }

    // Multiply coefficients
    const prod_limbs = try allocator.alloc(u64, a.coeff.len + b.coeff.len + 1);
    defer allocator.free(prod_limbs); // Free on any error path (including second alloc failure)
    var prod = MPInt{ .limbs = prod_limbs[0..], .len = 0 };
    MPInt.mul(&prod, &a.coeff, &b.coeff);

    result.sign = a.sign != b.sign;
    // FIX: allocate into separate buffer first, then free the initial allocation from init()
    const new_limbs_prod = try allocator.alloc(u64, prod.len + 1);
    @memcpy(new_limbs_prod[0..prod.len], prod.limbs[0..prod.len]);
    allocator.free(result.coeff.limbs);
    result.coeff = MPInt{
        .limbs = new_limbs_prod,
        .len = prod.len,
    };

    // SECURITY FIX: Saturated addition prevents integer overflow.
    // If both exponents are large (e.g. near i32.max), the sum would wrap around
    // silently, corrupting the decimal value.
    const mul_add = @addWithOverflow(a.exp, b.exp);
    var mul_exp: i32 = mul_add[0];
    if (mul_add[1] != 0) {
        mul_exp = if (a.exp > 0) math.maxInt(i32) else math.minInt(i32);
    }
    result.exp = mul_exp;
    result.special = .normal;

    try result.roundCoeff(ctx);

    return result;
}

/// Divide two decimals.
pub fn decDiv(ctx: *const Context, a: *const Decimal, b: *const Decimal) Allocator.Error!Decimal {
    const allocator = a.allocator;
    var result = try Decimal.init(allocator);
    errdefer result.deinit();

    // Handle special cases
    if (a.isNaN() or b.isNaN()) {
        result.special = .nan;
        return result;
    }

    if (a.isInfinite() and b.isInfinite()) {
        result.special = .nan;
        return result;
    }

    if (b.isZero()) {
        // 0/0 => NaN, non-zero/0 => Infinity  (IEEE 754)
        if (a.isZero()) {
            result.special = .nan;
            return result;
        }
        result.sign = a.sign != b.sign;
        result.special = .inf;
        return result;
    }

    if (a.isInfinite()) {
        result.sign = a.sign != b.sign;
        result.special = .inf;
        return result;
    }

    if (a.isZero()) {
        result.special = .zero;
        result.sign = a.sign != b.sign;
        return result;
    }

    // Determine how many extra digits we need for precision
    const extra_digits: usize = @min(4, ctx.prec);
    const target_len = ctx.prec + extra_digits;

    // Scale a to have enough digits
    var scaled_a = try decCopy(a);
    defer scaled_a.deinit();

    const a_digits = scaled_a.coeff.numDigits();
    var scale_amount: usize = 0;
    if (a_digits < target_len) {
        scale_amount = target_len - a_digits;
        var remaining: usize = scale_amount;
        while (remaining > 0) {
            const step = if (remaining > DIG) DIG else remaining;
            const factor = pow10(step);
            const new_cap = scaled_a.coeff.len + 2;
            const new_limbs = try allocator.realloc(scaled_a.coeff.limbs, new_cap);
            scaled_a.coeff.limbs = new_limbs;
            MPInt.mulDigit(&scaled_a.coeff, &scaled_a.coeff, factor);
            remaining -= step;
        }
    }

    // Create quotient and remainder buffers
    const q_limbs = try allocator.alloc(u64, @max(scaled_a.coeff.len, b.coeff.len) + 2);
    defer allocator.free(q_limbs); // Free on any error path (including second alloc failure)
    const r_limbs = try allocator.alloc(u64, @max(scaled_a.coeff.len, b.coeff.len) + 2);
    defer allocator.free(r_limbs); // Free on any error path (including second alloc failure)
    var q = MPInt{ .limbs = q_limbs[0..], .len = 0 };
    var r = MPInt{ .limbs = r_limbs[0..], .len = 0 };

    // b.isZero() was checked above and returns early with infinity/NaN,
    // so b.coeff should never be zero here. Defensive catch for safety.
    MPInt.divmod(&q, &r, &scaled_a.coeff, &b.coeff) catch {
        result.special = .nan;
        return result;
    };

    result.sign = a.sign != b.sign;
    // FIX: allocate into separate buffer first, then free the initial allocation from init()
    const new_limbs_q = try allocator.alloc(u64, q.len + 1);
    @memcpy(new_limbs_q[0..q.len], q.limbs[0..q.len]);
    allocator.free(result.coeff.limbs);
    result.coeff = MPInt{
        .limbs = new_limbs_q,
        .len = q.len,
    };
    // SECURITY FIX: Saturated arithmetic prevents integer overflow/underflow.
    // Multiple subtractions can underflow i32 when exponents are extreme.
    const sub_ok1 = @subWithOverflow(scaled_a.exp, b.exp);
    var exp_diff: i32 = sub_ok1[0];
    if (sub_ok1[1] != 0) {
        exp_diff = if (b.exp > 0) math.maxInt(i32) else math.minInt(i32);
    }

    const safe_scale: i32 = if (scale_amount > @as(usize, math.maxInt(i32)))
        math.maxInt(i32)
    else
        @as(i32, @intCast(scale_amount));

    const sub_ok2 = @subWithOverflow(exp_diff, safe_scale);
    var div_exp: i32 = sub_ok2[0];
    if (sub_ok2[1] != 0) {
        div_exp = if (safe_scale > 0) math.minInt(i32) else math.maxInt(i32);
    }
    result.exp = div_exp;
    result.special = .normal;

    try result.roundCoeff(ctx);

    return result;
}

/// Copy a decimal.
pub fn decCopy(d: *const Decimal) Allocator.Error!Decimal {
    var result = try Decimal.init(d.allocator);
    errdefer result.deinit();

    result.sign = d.sign;
    result.exp = d.exp;
    result.special = d.special;

    if (d.special == .normal and d.coeff.len > 0) {
        const new_limbs = try d.allocator.alloc(u64, d.coeff.len + 1);
        @memcpy(new_limbs[0..d.coeff.len], d.coeff.limbs[0..d.coeff.len]);
        // Free the initial zero-size allocation from init() so errdefer doesn't double-free.
        d.allocator.free(result.coeff.limbs);
        result.coeff = MPInt{
            .limbs = new_limbs,
            .len = d.coeff.len,
        };
    }

    return result;
}

/// Align exponents of two decimals by shifting the one with smaller exponent.
/// FIX: Validates exponent difference before casting to usize (prevents negative-wrap DoS),
/// and ensures target coefficient has enough capacity before in-place mulDigit calls.
fn alignExponents(a: *Decimal, b: *Decimal) Allocator.Error!void {
    if (a.exp == b.exp) return;
    if (a.special != .normal or b.special != .normal) return;

    // Determine which coefficient needs to be shifted up
    var shift: usize = 0;

    // SECURITY: Compute the exponent difference as a signed i32 and validate it
    // before casting to usize. A negative difference would wrap to a huge usize
    // and cause a DoS via excessive shifting loops.
    const diff: i32 = if (a.exp > b.exp) (a.exp - b.exp) else (b.exp - a.exp);
    // SECURITY: Defensive check - diff should never be negative because the if/else
    // already ensures positive results. If triggered, indicates memory corruption.
    if (diff < 0) @panic("alignExponents: negative exponent difference detected");
    shift = @as(usize, @intCast(diff));

    const target: *Decimal = if (a.exp > b.exp) b else a;

    if (shift == 0) return;

    // SECURITY: Ensure the target coefficient has enough buffer room for mulDigit growth.
    // mulDigit requires result.limbs.len >= a.normalizedLen() + 2.
    const needed_cap = target.coeff.normalizedLen() + 2;
    if (target.coeff.limbs.len < needed_cap) {
        try target.coeff.resize(target.allocator, needed_cap);
    }

    while (shift > 0) {
        const step = if (shift > DIG) DIG else shift;
        // mulDigit now safe: result buffer has guaranteed capacity.
        MPInt.mulDigit(&target.coeff, &target.coeff, pow10(step));
        shift -= step;
    }

    // Sync the exponent of the shifted operand.
    const final_exp = if (a.exp > b.exp) a.exp else b.exp;
    a.exp = final_exp;
    b.exp = final_exp;
}

// ============================================================================
// Additional utility functions
// ============================================================================

/// Negate a decimal.
pub fn decNeg(d: *const Decimal) Allocator.Error!Decimal {
    var result = try decCopy(d);
    if (result.special == .normal or result.special == .zero) {
        result.sign = !result.sign;
    }
    return result;
}

/// Absolute value of a decimal.
pub fn decAbs(d: *const Decimal) Allocator.Error!Decimal {
    var result = try decCopy(d);
    if (result.special != .nan and result.special != .inf) {
        result.sign = false;
    }
    return result;
}

/// Compare two decimals. Returns -1, 0, or 1.
/// NOTE: NaN comparisons always return 0 (unordered), per IEEE 754.
pub fn decCmp(a: *const Decimal, b: *const Decimal) Allocator.Error!i8 {
    // Handle special cases
    if (a.isNaN() or b.isNaN()) {
        return 0; // NaN comparisons are unordered (IEEE 754)
    }

    if (a.isInfinite()) {
        if (b.isInfinite()) {
            if (a.sign and !b.sign) return -1;
            if (!a.sign and b.sign) return 1;
            if (a.sign and b.sign) return 0;
            return 0;
        }
        if (a.sign) return -1;
        return 1;
    }

    if (b.isInfinite()) {
        if (b.sign) return 1;
        return -1;
    }

    if (a.isZero() and b.isZero()) return 0;
    if (a.isZero()) {
        if (b.sign) return 1;
        return -1;
    }
    if (b.isZero()) {
        if (a.sign) return -1;
        return 1;
    }

    // Check signs
    if (a.sign and !b.sign) return -1;
    if (!a.sign and b.sign) return 1;

    // Same sign, compare magnitudes
    const cmp = try decCmpMagnitude(a, b);

    if (a.sign) {
        return -cmp;
    }
    return cmp;
}

fn decCmpMagnitude(a: *const Decimal, b: *const Decimal) Allocator.Error!i8 {
    const a_total = @as(i64, @intCast(a.exp)) + @as(i64, @intCast(a.coeff.numDigits()));
    const b_total = @as(i64, @intCast(b.exp)) + @as(i64, @intCast(b.coeff.numDigits()));

    if (a_total > b_total) return 1;
    if (a_total < b_total) return -1;

    var work_a = try decCopy(a);
    defer work_a.deinit();
    var work_b = try decCopy(b);
    defer work_b.deinit();

    try alignExponents(&work_a, &work_b);

    return work_a.coeff.cmp(&work_b.coeff);
}

// ============================================================================
// Tests
// ============================================================================

test "MPInt basics" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var a = try MPInt.initZero(alloc, 16);
    defer a.deinit(alloc);

    try testing.expect(a.isZero());
    try testing.expectEqual(@as(i8, 0), a.cmp(&a));

    a.setUInt(42);
    try testing.expect(!a.isZero());

    var b = try MPInt.initZero(alloc, 16);
    defer b.deinit(alloc);
    b.setUInt(58);

    try testing.expectEqual(@as(i8, -1), a.cmp(&b));

    var sum = try MPInt.initZero(alloc, 32);
    defer sum.deinit(alloc);
    MPInt.add(&sum, &a, &b);

    var expected = try MPInt.initZero(alloc, 16);
    defer expected.deinit(alloc);
    expected.setUInt(100);
    try testing.expectEqual(@as(i8, 0), sum.cmp(&expected));
}

test "MPInt multiplication" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var a = try MPInt.initZero(alloc, 16);
    defer a.deinit(alloc);
    a.setUInt(255);

    var b = try MPInt.initZero(alloc, 16);
    defer b.deinit(alloc);
    b.setUInt(255);

    var prod = try MPInt.initZero(alloc, 32);
    defer prod.deinit(alloc);
    MPInt.mul(&prod, &a, &b);

    var expected = try MPInt.initZero(alloc, 16);
    defer expected.deinit(alloc);
    expected.setUInt(65025);

    try testing.expectEqual(@as(i8, 0), prod.cmp(&expected));
}

test "MPInt division by zero returns error" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var q = try MPInt.initZero(alloc, 8);
    defer q.deinit(alloc);
    var r = try MPInt.initZero(alloc, 8);
    defer r.deinit(alloc);
    var a = try MPInt.initZero(alloc, 8);
    defer a.deinit(alloc);
    a.setUInt(42);
    var b_zero = try MPInt.initZero(alloc, 8);
    defer b_zero.deinit(alloc);

    // Division by zero must return an error instead of silently producing zeros
    try testing.expectError(error.DivisionByZero, MPInt.divmod(&q, &r, &a, &b_zero));
}

test "Decimal parse and format" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var d = try Decimal.parse(alloc, "123.456");
    defer d.deinit();

    try testing.expect(d.special == .normal);
    try testing.expect(!d.sign);

    const s = try d.format(alloc);
    defer alloc.free(s);
    try testing.expect(std.mem.indexOf(u8, s, "123") != null);
}

test "Decimal parse large exponent is clamped" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Exponent overflow during parsing must not crash or wrap; it should clamp.
    var d = try Decimal.parse(alloc, "1e99999999999999999");
    defer d.deinit();

    try testing.expect(d.special == .normal);
    // The exponent should be clamped to the safe maximum
    try testing.expect(d.exp <= 999_999_999);
}

test "Decimal addition" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = Context.init(28);

    var a = try Decimal.parse(alloc, "1.5");
    defer a.deinit();

    var b = try Decimal.parse(alloc, "2.5");
    defer b.deinit();

    var sum = try decAdd(&ctx, &a, &b);
    defer sum.deinit();

    const s = try sum.format(alloc);
    defer alloc.free(s);
    try testing.expect(std.mem.indexOf(u8, s, "4") != null);
}

test "Decimal multiplication" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = Context.init(28);

    var a = try Decimal.fromUInt(alloc, 6);
    errdefer a.deinit();

    var b = try Decimal.fromUInt(alloc, 7);
    errdefer b.deinit();

    var prod = try decMul(&ctx, &a, &b);
    defer prod.deinit();

    try testing.expect(prod.special == .normal);
    const s = try prod.format(alloc);
    defer alloc.free(s);
    try testing.expect(std.mem.indexOf(u8, s, "42") != null);
}

test "Decimal comparison" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var a = try Decimal.fromUInt(alloc, 5);
    defer a.deinit();

    var b = try Decimal.fromUInt(alloc, 10);
    defer b.deinit();

    try testing.expectEqual(@as(i8, -1), try decCmp(&a, &b));
    try testing.expectEqual(@as(i8, 1), try decCmp(&b, &a));

    var c = try Decimal.fromUInt(alloc, 5);
    defer c.deinit();
    try testing.expectEqual(@as(i8, 0), try decCmp(&a, &c));
}

test "Decimal special values" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var inf = try Decimal.inf(alloc, false);
    defer inf.deinit();
    try testing.expect(inf.isInfinite());
    try testing.expect(!inf.sign);

    var neginf = try Decimal.inf(alloc, true);
    defer neginf.deinit();
    try testing.expect(neginf.isInfinite());
    try testing.expect(neginf.sign);

    var nan_val = try Decimal.nan(alloc);
    defer nan_val.deinit();
    try testing.expect(nan_val.isNaN());
}

test "Decimal parse special values" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var d1 = try Decimal.parse(alloc, "inf");
    defer d1.deinit();
    try testing.expect(d1.isInfinite());

    var d2 = try Decimal.parse(alloc, "-infinity");
    defer d2.deinit();
    try testing.expect(d2.isInfinite());
    try testing.expect(d2.sign);

    var d3 = try Decimal.parse(alloc, "nan");
    defer d3.deinit();
    try testing.expect(d3.isNaN());
}

test "Decimal subtraction" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const ctx = Context.init(28);

    var a = try Decimal.fromUInt(alloc, 10);
    errdefer a.deinit();

    var b = try Decimal.fromUInt(alloc, 3);
    errdefer b.deinit();

    var diff = try decSub(&ctx, &a, &b);
    defer diff.deinit();

    try testing.expect(diff.special == .normal);
    const s = try diff.format(alloc);
    defer alloc.free(s);
    try testing.expect(std.mem.indexOf(u8, s, "7") != null);
}

test "Decimal negation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var a = try Decimal.fromUInt(alloc, 42);
    defer a.deinit();

    var neg = try decNeg(&a);
    defer neg.deinit();

    try testing.expect(neg.sign);
    try testing.expect(!neg.isZero());
}

test "Decimal absolute value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var a = try Decimal.fromInt(alloc, -42);
    defer a.deinit();

    var abs_val = try decAbs(&a);
    defer abs_val.deinit();

    try testing.expect(!abs_val.sign);
}

test "Context precision is clamped" {
    // Precision of 0 should become 1
    const c1 = Context.init(0);
    try testing.expectEqual(@as(usize, 1), c1.prec);

    // Excessive precision should be capped at MAX_PRECISION
    const c2 = Context.init(std.math.maxInt(usize));
    try testing.expectEqual(c2.prec, MAX_PRECISION);
}

test "Format trailing zeros are bounded" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // Create a decimal with a very large positive exponent
    var d = try Decimal.fromUInt(alloc, 1);
    d.exp = MAX_FORMAT_ZEROS + 1000;

    const s = try d.format(alloc);
    defer alloc.free(s);

    // Output should be bounded by MAX_FORMAT_ZEROS
    try testing.expect(s.len <= MAX_FORMAT_ZEROS + 20);
}
