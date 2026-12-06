; Builtins that the Xe compiler adapter's runtime.igc64.bc does not define (Apple's BVH builder calls two)
; (using one gives "Xe compiler IGC compile status 8"). link.py links these into the functions that need them.

; shared exponent: three 9-bit mantissas, 5-bit exponent, value = mantissa * 2^(exponent - 15 - 9)
define <3 x float> @air.unpack.unorm.rgb9e5.v3f32(i32 %v) alwaysinline {
  %e = lshr i32 %v, 27
  %eb = add i32 %e, 103
  %sb = shl i32 %eb, 23
  %s = bitcast i32 %sb to float
  %m0 = and i32 %v, 511
  %v1 = lshr i32 %v, 9
  %m1 = and i32 %v1, 511
  %v2 = lshr i32 %v, 18
  %m2 = and i32 %v2, 511
  %f0 = uitofp i32 %m0 to float
  %f1 = uitofp i32 %m1 to float
  %f2 = uitofp i32 %m2 to float
  %r0 = fmul float %f0, %s
  %r1 = fmul float %f1, %s
  %r2 = fmul float %f2, %s
  %a = insertelement <3 x float> undef, float %r0, i32 0
  %b = insertelement <3 x float> %a, float %r1, i32 1
  %c = insertelement <3 x float> %b, float %r2, i32 2
  ret <3 x float> %c
}

; one unsigned small float: 5-bit exponent (bias 15), mantissa of 'bits' bits;  shift = 23 - bits, tiny = 2^(-14 - bits)
define internal float @__wex_small_float(i32 %x, i32 %bits, i32 %shift, float %tiny) alwaysinline {
  %one = shl i32 1, %bits
  %mask = sub i32 %one, 1
  %m = and i32 %x, %mask
  %e = lshr i32 %x, %bits
  %frac = shl i32 %m, %shift
  %eb = add i32 %e, 112
  %hi = shl i32 %eb, 23
  %nb = or i32 %hi, %frac
  %ib = or i32 2139095040, %frac
  %inf = icmp eq i32 %e, 31
  %bitsout = select i1 %inf, i32 %ib, i32 %nb
  %normal = bitcast i32 %bitsout to float
  %mf = uitofp i32 %m to float
  %denormal = fmul float %mf, %tiny
  %zero = icmp eq i32 %e, 0
  %r = select i1 %zero, float %denormal, float %normal
  ret float %r
}

define <3 x float> @air.unpack.unorm.rg11b10f.v3f32(i32 %v) alwaysinline {
  %x0 = and i32 %v, 2047
  %v1 = lshr i32 %v, 11
  %x1 = and i32 %v1, 2047
  %x2 = lshr i32 %v, 22
  %r0 = call float @__wex_small_float(i32 %x0, i32 6, i32 17, float 0x3EB0000000000000)
  %r1 = call float @__wex_small_float(i32 %x1, i32 6, i32 17, float 0x3EB0000000000000)
  %r2 = call float @__wex_small_float(i32 %x2, i32 5, i32 18, float 0x3EC0000000000000)
  %a = insertelement <3 x float> undef, float %r0, i32 0
  %b = insertelement <3 x float> %a, float %r1, i32 1
  %c = insertelement <3 x float> %b, float %r2, i32 2
  ret <3 x float> %c
}

; The other packed pixel types: the runtime has no 8 bit scalar and pair, no 16 bit scalar and quad, and no
; rg11b10f / rgb9e5 pack.
; Round to nearest even of 0 <= x < 2^23, on the bits of x. Done with float operations (x - floor(x)) the compiler
; fused the caller's multiplication into the subtraction, so ties of the rounded product went up (r8unorm, on the GPU).
define internal i32 @__wex_rte(float %x) alwaysinline {
  %bits = bitcast float %x to i32
  %e = lshr i32 %bits, 23
  %any = icmp uge i32 %e, 126
  %frac = and i32 %bits, 8388607
  %m = or i32 %frac, 8388608
  %sh0 = sub i32 150, %e
  %sh = select i1 %any, i32 %sh0, i32 24
  %less = add i32 %sh, -1
  %h = shl i32 1, %less
  %h1 = add i32 %h, -1
  %q = lshr i32 %m, %sh
  %odd = and i32 %q, 1
  %s1 = add i32 %m, %h1
  %s2 = add i32 %s1, %odd
  %up = lshr i32 %s2, %sh
  %r = select i1 %any, i32 %up, i32 0
  ret i32 %r
}
define internal i32 @__wex_unorm(float %x, float %scale) alwaysinline {
  %pos = fcmp ogt float %x, 0.000000e+00
  %a = select i1 %pos, float %x, float 0.000000e+00
  %lt = fcmp olt float %a, 1.000000e+00
  %c = select i1 %lt, float %a, float 1.000000e+00
  %m = fmul float %c, %scale
  %r = call i32 @__wex_rte(float %m)
  ret i32 %r
}
define internal i32 @__wex_snorm(float %x, float %scale) alwaysinline {
  %bits = bitcast float %x to i32
  %abits = and i32 %bits, 2147483647
  %a = bitcast i32 %abits to float
  %u = call i32 @__wex_unorm(float %a, float %scale)
  %n = sub i32 0, %u
  %neg = icmp slt i32 %bits, 0
  %r = select i1 %neg, i32 %n, i32 %u
  ret i32 %r
}
define internal float @__wex_from_snorm(i32 %v, float %scale) alwaysinline {
  %f = sitofp i32 %v to float
  %q = fdiv float %f, %scale
  %low = fcmp olt float %q, -1.000000e+00
  %r = select i1 %low, float -1.000000e+00, float %q
  ret float %r
}

define i8 @air.pack.unorm1x8.f32(float %v) alwaysinline {
  %i0 = call i32 @__wex_unorm(float %v, float 255.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i8
  ret i8 %x0
}

define float @air.unpack.unorm1x8.f32(i8 %v) alwaysinline {
  %f0 = uitofp i8 %v to float
  %q0 = fdiv float %f0, 255.0
  ret float %q0
}

define i8 @air.pack.unorm1x8.f16(half %v) alwaysinline {
  %w0 = fpext half %v to float
  %i0 = call i32 @__wex_unorm(float %w0, float 255.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i8
  ret i8 %x0
}

define half @air.unpack.unorm1x8.f16(i8 %v) alwaysinline {
  %f0 = uitofp i8 %v to float
  %q0 = fdiv float %f0, 255.0
  %h0 = fptrunc float %q0 to half
  ret half %h0
}

define i16 @air.pack.unorm2x8.v2f32(<2 x float> %v) alwaysinline {
  %e0 = extractelement <2 x float> %v, i32 0
  %i0 = call i32 @__wex_unorm(float %e0, float 255.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i16
  %e1 = extractelement <2 x float> %v, i32 1
  %i1 = call i32 @__wex_unorm(float %e1, float 255.0)
  %m1 = and i32 %i1, 255
  %x1 = trunc i32 %m1 to i16
  %s1 = shl i16 %x1, 8
  %o1 = or i16 %x0, %s1
  ret i16 %o1
}

define <2 x float> @air.unpack.unorm2x8.v2f32(i16 %v) alwaysinline {
  %c0 = trunc i16 %v to i8
  %f0 = uitofp i8 %c0 to float
  %q0 = fdiv float %f0, 255.0
  %s1 = lshr i16 %v, 8
  %c1 = trunc i16 %s1 to i8
  %f1 = uitofp i8 %c1 to float
  %q1 = fdiv float %f1, 255.0
  %r0 = insertelement <2 x float> undef, float %q0, i32 0
  %r1 = insertelement <2 x float> %r0, float %q1, i32 1
  ret <2 x float> %r1
}

define i16 @air.pack.unorm2x8.v2f16(<2 x half> %v) alwaysinline {
  %e0 = extractelement <2 x half> %v, i32 0
  %w0 = fpext half %e0 to float
  %i0 = call i32 @__wex_unorm(float %w0, float 255.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i16
  %e1 = extractelement <2 x half> %v, i32 1
  %w1 = fpext half %e1 to float
  %i1 = call i32 @__wex_unorm(float %w1, float 255.0)
  %m1 = and i32 %i1, 255
  %x1 = trunc i32 %m1 to i16
  %s1 = shl i16 %x1, 8
  %o1 = or i16 %x0, %s1
  ret i16 %o1
}

define <2 x half> @air.unpack.unorm2x8.v2f16(i16 %v) alwaysinline {
  %c0 = trunc i16 %v to i8
  %f0 = uitofp i8 %c0 to float
  %q0 = fdiv float %f0, 255.0
  %s1 = lshr i16 %v, 8
  %c1 = trunc i16 %s1 to i8
  %f1 = uitofp i8 %c1 to float
  %q1 = fdiv float %f1, 255.0
  %h0 = fptrunc float %q0 to half
  %h1 = fptrunc float %q1 to half
  %r0 = insertelement <2 x half> undef, half %h0, i32 0
  %r1 = insertelement <2 x half> %r0, half %h1, i32 1
  ret <2 x half> %r1
}

define i16 @air.pack.unorm1x16.f32(float %v) alwaysinline {
  %i0 = call i32 @__wex_unorm(float %v, float 65535.0)
  %m0 = and i32 %i0, 65535
  %x0 = trunc i32 %m0 to i16
  ret i16 %x0
}

define float @air.unpack.unorm1x16.f32(i16 %v) alwaysinline {
  %f0 = uitofp i16 %v to float
  %q0 = fdiv float %f0, 65535.0
  ret float %q0
}

define i64 @air.pack.unorm4x16.v4f32(<4 x float> %v) alwaysinline {
  %e0 = extractelement <4 x float> %v, i32 0
  %i0 = call i32 @__wex_unorm(float %e0, float 65535.0)
  %m0 = and i32 %i0, 65535
  %x0 = zext i32 %m0 to i64
  %e1 = extractelement <4 x float> %v, i32 1
  %i1 = call i32 @__wex_unorm(float %e1, float 65535.0)
  %m1 = and i32 %i1, 65535
  %x1 = zext i32 %m1 to i64
  %s1 = shl i64 %x1, 16
  %o1 = or i64 %x0, %s1
  %e2 = extractelement <4 x float> %v, i32 2
  %i2 = call i32 @__wex_unorm(float %e2, float 65535.0)
  %m2 = and i32 %i2, 65535
  %x2 = zext i32 %m2 to i64
  %s2 = shl i64 %x2, 32
  %o2 = or i64 %o1, %s2
  %e3 = extractelement <4 x float> %v, i32 3
  %i3 = call i32 @__wex_unorm(float %e3, float 65535.0)
  %m3 = and i32 %i3, 65535
  %x3 = zext i32 %m3 to i64
  %s3 = shl i64 %x3, 48
  %o3 = or i64 %o2, %s3
  ret i64 %o3
}

define <4 x float> @air.unpack.unorm4x16.v4f32(i64 %v) alwaysinline {
  %c0 = trunc i64 %v to i16
  %f0 = uitofp i16 %c0 to float
  %q0 = fdiv float %f0, 65535.0
  %s1 = lshr i64 %v, 16
  %c1 = trunc i64 %s1 to i16
  %f1 = uitofp i16 %c1 to float
  %q1 = fdiv float %f1, 65535.0
  %s2 = lshr i64 %v, 32
  %c2 = trunc i64 %s2 to i16
  %f2 = uitofp i16 %c2 to float
  %q2 = fdiv float %f2, 65535.0
  %s3 = lshr i64 %v, 48
  %c3 = trunc i64 %s3 to i16
  %f3 = uitofp i16 %c3 to float
  %q3 = fdiv float %f3, 65535.0
  %r0 = insertelement <4 x float> undef, float %q0, i32 0
  %r1 = insertelement <4 x float> %r0, float %q1, i32 1
  %r2 = insertelement <4 x float> %r1, float %q2, i32 2
  %r3 = insertelement <4 x float> %r2, float %q3, i32 3
  ret <4 x float> %r3
}

define i8 @air.pack.snorm1x8.f32(float %v) alwaysinline {
  %i0 = call i32 @__wex_snorm(float %v, float 127.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i8
  ret i8 %x0
}

define float @air.unpack.snorm1x8.f32(i8 %v) alwaysinline {
  %x0 = sext i8 %v to i32
  %q0 = call float @__wex_from_snorm(i32 %x0, float 127.0)
  ret float %q0
}

define i8 @air.pack.snorm1x8.f16(half %v) alwaysinline {
  %w0 = fpext half %v to float
  %i0 = call i32 @__wex_snorm(float %w0, float 127.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i8
  ret i8 %x0
}

define half @air.unpack.snorm1x8.f16(i8 %v) alwaysinline {
  %x0 = sext i8 %v to i32
  %q0 = call float @__wex_from_snorm(i32 %x0, float 127.0)
  %h0 = fptrunc float %q0 to half
  ret half %h0
}

define i16 @air.pack.snorm2x8.v2f32(<2 x float> %v) alwaysinline {
  %e0 = extractelement <2 x float> %v, i32 0
  %i0 = call i32 @__wex_snorm(float %e0, float 127.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i16
  %e1 = extractelement <2 x float> %v, i32 1
  %i1 = call i32 @__wex_snorm(float %e1, float 127.0)
  %m1 = and i32 %i1, 255
  %x1 = trunc i32 %m1 to i16
  %s1 = shl i16 %x1, 8
  %o1 = or i16 %x0, %s1
  ret i16 %o1
}

define <2 x float> @air.unpack.snorm2x8.v2f32(i16 %v) alwaysinline {
  %c0 = trunc i16 %v to i8
  %x0 = sext i8 %c0 to i32
  %q0 = call float @__wex_from_snorm(i32 %x0, float 127.0)
  %s1 = lshr i16 %v, 8
  %c1 = trunc i16 %s1 to i8
  %x1 = sext i8 %c1 to i32
  %q1 = call float @__wex_from_snorm(i32 %x1, float 127.0)
  %r0 = insertelement <2 x float> undef, float %q0, i32 0
  %r1 = insertelement <2 x float> %r0, float %q1, i32 1
  ret <2 x float> %r1
}

define i16 @air.pack.snorm2x8.v2f16(<2 x half> %v) alwaysinline {
  %e0 = extractelement <2 x half> %v, i32 0
  %w0 = fpext half %e0 to float
  %i0 = call i32 @__wex_snorm(float %w0, float 127.0)
  %m0 = and i32 %i0, 255
  %x0 = trunc i32 %m0 to i16
  %e1 = extractelement <2 x half> %v, i32 1
  %w1 = fpext half %e1 to float
  %i1 = call i32 @__wex_snorm(float %w1, float 127.0)
  %m1 = and i32 %i1, 255
  %x1 = trunc i32 %m1 to i16
  %s1 = shl i16 %x1, 8
  %o1 = or i16 %x0, %s1
  ret i16 %o1
}

define <2 x half> @air.unpack.snorm2x8.v2f16(i16 %v) alwaysinline {
  %c0 = trunc i16 %v to i8
  %x0 = sext i8 %c0 to i32
  %q0 = call float @__wex_from_snorm(i32 %x0, float 127.0)
  %s1 = lshr i16 %v, 8
  %c1 = trunc i16 %s1 to i8
  %x1 = sext i8 %c1 to i32
  %q1 = call float @__wex_from_snorm(i32 %x1, float 127.0)
  %h0 = fptrunc float %q0 to half
  %h1 = fptrunc float %q1 to half
  %r0 = insertelement <2 x half> undef, half %h0, i32 0
  %r1 = insertelement <2 x half> %r0, half %h1, i32 1
  ret <2 x half> %r1
}

define i16 @air.pack.snorm1x16.f32(float %v) alwaysinline {
  %i0 = call i32 @__wex_snorm(float %v, float 32767.0)
  %m0 = and i32 %i0, 65535
  %x0 = trunc i32 %m0 to i16
  ret i16 %x0
}

define float @air.unpack.snorm1x16.f32(i16 %v) alwaysinline {
  %x0 = sext i16 %v to i32
  %q0 = call float @__wex_from_snorm(i32 %x0, float 32767.0)
  ret float %q0
}

define i64 @air.pack.snorm4x16.v4f32(<4 x float> %v) alwaysinline {
  %e0 = extractelement <4 x float> %v, i32 0
  %i0 = call i32 @__wex_snorm(float %e0, float 32767.0)
  %m0 = and i32 %i0, 65535
  %x0 = zext i32 %m0 to i64
  %e1 = extractelement <4 x float> %v, i32 1
  %i1 = call i32 @__wex_snorm(float %e1, float 32767.0)
  %m1 = and i32 %i1, 65535
  %x1 = zext i32 %m1 to i64
  %s1 = shl i64 %x1, 16
  %o1 = or i64 %x0, %s1
  %e2 = extractelement <4 x float> %v, i32 2
  %i2 = call i32 @__wex_snorm(float %e2, float 32767.0)
  %m2 = and i32 %i2, 65535
  %x2 = zext i32 %m2 to i64
  %s2 = shl i64 %x2, 32
  %o2 = or i64 %o1, %s2
  %e3 = extractelement <4 x float> %v, i32 3
  %i3 = call i32 @__wex_snorm(float %e3, float 32767.0)
  %m3 = and i32 %i3, 65535
  %x3 = zext i32 %m3 to i64
  %s3 = shl i64 %x3, 48
  %o3 = or i64 %o2, %s3
  ret i64 %o3
}

define <4 x float> @air.unpack.snorm4x16.v4f32(i64 %v) alwaysinline {
  %c0 = trunc i64 %v to i16
  %x0 = sext i16 %c0 to i32
  %q0 = call float @__wex_from_snorm(i32 %x0, float 32767.0)
  %s1 = lshr i64 %v, 16
  %c1 = trunc i64 %s1 to i16
  %x1 = sext i16 %c1 to i32
  %q1 = call float @__wex_from_snorm(i32 %x1, float 32767.0)
  %s2 = lshr i64 %v, 32
  %c2 = trunc i64 %s2 to i16
  %x2 = sext i16 %c2 to i32
  %q2 = call float @__wex_from_snorm(i32 %x2, float 32767.0)
  %s3 = lshr i64 %v, 48
  %c3 = trunc i64 %s3 to i16
  %x3 = sext i16 %c3 to i32
  %q3 = call float @__wex_from_snorm(i32 %x3, float 32767.0)
  %r0 = insertelement <4 x float> undef, float %q0, i32 0
  %r1 = insertelement <4 x float> %r0, float %q1, i32 1
  %r2 = insertelement <4 x float> %r1, float %q2, i32 2
  %r3 = insertelement <4 x float> %r2, float %q3, i32 3
  ret <4 x float> %r3
}

; float to an unsigned small float: negative gives 0, infinity and NaN stay, too large clamps to the largest finite
; value. mbits mantissa bits; shift = 23 - mbits; grain = 2^(14 + mbits)
define internal i32 @__wex_to_small(float %x, i32 %mbits, i32 %shift, float %grain) alwaysinline {
  %bits = bitcast float %x to i32
  %half = add i32 %shift, -1
  %h = shl i32 1, %half
  %h1 = add i32 %h, -1
  %odd0 = lshr i32 %bits, %shift
  %odd = and i32 %odd0, 1
  %b1 = add i32 %bits, %h1
  %b2 = add i32 %b1, %odd
  %b3 = lshr i32 %b2, %shift
  %bias = shl i32 112, %mbits
  %normal = sub i32 %b3, %bias
  %top = shl i32 31, %mbits
  %largest = add i32 %top, -1
  %over = icmp sge i32 %normal, %top
  %n = select i1 %over, i32 %largest, i32 %normal
  %small = fcmp olt float %x, 0x3F10000000000000
  %pos = fcmp ogt float %x, 0.000000e+00
  %sx = select i1 %small, float %x, float 0.000000e+00
  %sp = select i1 %pos, float %sx, float 0.000000e+00
  %sm = fmul float %sp, %grain
  %d = call i32 @__wex_rte(float %sm)
  %f = select i1 %small, i32 %d, i32 %n
  %f1 = select i1 %pos, i32 %f, i32 0
  %inf = icmp eq i32 %bits, 2139095040
  %f2 = select i1 %inf, i32 %top, i32 %f1
  %mag = and i32 %bits, 2147483647
  %nan = icmp ugt i32 %mag, 2139095040
  %qn = or i32 %top, 1
  %f3 = select i1 %nan, i32 %qn, i32 %f2
  ret i32 %f3
}
define internal float @__wex_e5_clamp(float %x) alwaysinline {
  %pos = fcmp ogt float %x, 0.000000e+00
  %a = select i1 %pos, float %x, float 0.000000e+00
  %lt = fcmp olt float %a, 6.540800e+04
  %r = select i1 %lt, float %a, float 6.540800e+04
  ret float %r
}
define internal i32 @__wex_e5_scaled(float %x, i32 %e) alwaysinline {
  %eb = sub i32 151, %e
  %sb = shl i32 %eb, 23
  %s = bitcast i32 %sb to float
  %m = fmul float %x, %s
  %h = fadd float %m, 5.000000e-01
  %r = fptoui float %h to i32
  ret i32 %r
}

define i32 @air.pack.unorm.rg11b10f.v3f32(<3 x float> %v) alwaysinline {
  %e0 = extractelement <3 x float> %v, i32 0
  %e1 = extractelement <3 x float> %v, i32 1
  %e2 = extractelement <3 x float> %v, i32 2
  %c0 = call i32 @__wex_to_small(float %e0, i32 6, i32 17, float 1048576.0)
  %c1 = call i32 @__wex_to_small(float %e1, i32 6, i32 17, float 1048576.0)
  %c2 = call i32 @__wex_to_small(float %e2, i32 5, i32 18, float 524288.0)
  %s1 = shl i32 %c1, 11
  %s2 = shl i32 %c2, 22
  %o1 = or i32 %c0, %s1
  %o2 = or i32 %o1, %s2
  ret i32 %o2
}

define i32 @air.pack.unorm.rgb9e5.v3f32(<3 x float> %v) alwaysinline {
  %e0 = extractelement <3 x float> %v, i32 0
  %e1 = extractelement <3 x float> %v, i32 1
  %e2 = extractelement <3 x float> %v, i32 2
  %c0 = call float @__wex_e5_clamp(float %e0)
  %c1 = call float @__wex_e5_clamp(float %e1)
  %c2 = call float @__wex_e5_clamp(float %e2)
  %g = fcmp ogt float %c0, %c1
  %m01 = select i1 %g, float %c0, float %c1
  %g2 = fcmp ogt float %m01, %c2
  %max = select i1 %g2, float %m01, float %c2
  %mb = bitcast float %max to i32
  %me = lshr i32 %mb, 23
  %le = add i32 %me, -111
  %lp = icmp sgt i32 %le, 0
  %ex = select i1 %lp, i32 %le, i32 0
  %top = call i32 @__wex_e5_scaled(float %max, i32 %ex)
  %full = icmp eq i32 %top, 512
  %inc = zext i1 %full to i32
  %e = add i32 %ex, %inc
  %q0 = call i32 @__wex_e5_scaled(float %c0, i32 %e)
  %q1 = call i32 @__wex_e5_scaled(float %c1, i32 %e)
  %q2 = call i32 @__wex_e5_scaled(float %c2, i32 %e)
  %s1 = shl i32 %q1, 9
  %s2 = shl i32 %q2, 18
  %s3 = shl i32 %e, 27
  %o1 = or i32 %q0, %s1
  %o2 = or i32 %o1, %s2
  %o3 = or i32 %o2, %s3
  ret i32 %o3
}

define i32 @air.pack.unorm.rg11b10f.v3f16(<3 x half> %v) alwaysinline {
  %e0 = extractelement <3 x half> %v, i32 0
  %w0 = fpext half %e0 to float
  %e1 = extractelement <3 x half> %v, i32 1
  %w1 = fpext half %e1 to float
  %e2 = extractelement <3 x half> %v, i32 2
  %w2 = fpext half %e2 to float
  %c0 = call i32 @__wex_to_small(float %w0, i32 6, i32 17, float 1048576.0)
  %c1 = call i32 @__wex_to_small(float %w1, i32 6, i32 17, float 1048576.0)
  %c2 = call i32 @__wex_to_small(float %w2, i32 5, i32 18, float 524288.0)
  %s1 = shl i32 %c1, 11
  %s2 = shl i32 %c2, 22
  %o1 = or i32 %c0, %s1
  %o2 = or i32 %o1, %s2
  ret i32 %o2
}

define i32 @air.pack.unorm.rgb9e5.v3f16(<3 x half> %v) alwaysinline {
  %e0 = extractelement <3 x half> %v, i32 0
  %w0 = fpext half %e0 to float
  %e1 = extractelement <3 x half> %v, i32 1
  %w1 = fpext half %e1 to float
  %e2 = extractelement <3 x half> %v, i32 2
  %w2 = fpext half %e2 to float
  %c0 = call float @__wex_e5_clamp(float %w0)
  %c1 = call float @__wex_e5_clamp(float %w1)
  %c2 = call float @__wex_e5_clamp(float %w2)
  %g = fcmp ogt float %c0, %c1
  %m01 = select i1 %g, float %c0, float %c1
  %g2 = fcmp ogt float %m01, %c2
  %max = select i1 %g2, float %m01, float %c2
  %mb = bitcast float %max to i32
  %me = lshr i32 %mb, 23
  %le = add i32 %me, -111
  %lp = icmp sgt i32 %le, 0
  %ex = select i1 %lp, i32 %le, i32 0
  %top = call i32 @__wex_e5_scaled(float %max, i32 %ex)
  %full = icmp eq i32 %top, 512
  %inc = zext i1 %full to i32
  %e = add i32 %ex, %inc
  %q0 = call i32 @__wex_e5_scaled(float %c0, i32 %e)
  %q1 = call i32 @__wex_e5_scaled(float %c1, i32 %e)
  %q2 = call i32 @__wex_e5_scaled(float %c2, i32 %e)
  %s1 = shl i32 %q1, 9
  %s2 = shl i32 %q2, 18
  %s3 = shl i32 %e, 27
  %o1 = or i32 %q0, %s1
  %o2 = or i32 %o1, %s2
  %o3 = or i32 %o2, %s3
  ret i32 %o3
}

define <3 x half> @air.unpack.unorm.rgb9e5.v3f16(i32 %v) alwaysinline {
  %f = call <3 x float> @air.unpack.unorm.rgb9e5.v3f32(i32 %v)
  %h = fptrunc <3 x float> %f to <3 x half>
  ret <3 x half> %h
}

define <3 x half> @air.unpack.unorm.rg11b10f.v3f16(i32 %v) alwaysinline {
  %f = call <3 x float> @air.unpack.unorm.rg11b10f.v3f32(i32 %v)
  %h = fptrunc <3 x float> %f to <3 x half>
  ret <3 x half> %h
}

; 32-bit float atomics: this GPU has none, so they are made of the integer ones (the same bits, compared as integers)
declare i32 @air.atomic.global.load.i32(i32 addrspace(1)*, i32, i32, i1)
declare void @air.atomic.global.store.i32(i32 addrspace(1)*, i32, i32, i32, i1)
declare i32 @air.atomic.global.xchg.i32(i32 addrspace(1)*, i32, i32, i32, i1)
declare i32 @air.atomic.global.cmpxchg.weak.i32(i32 addrspace(1)*, i32*, i32, i32, i32, i32, i1)

define float @air.atomic.global.load.f32(float addrspace(1)* %p, i32 %order, i32 %scope, i1 %vol) alwaysinline {
  %q = bitcast float addrspace(1)* %p to i32 addrspace(1)*
  %r = call i32 @air.atomic.global.load.i32(i32 addrspace(1)* %q, i32 %order, i32 %scope, i1 %vol)
  %f = bitcast i32 %r to float
  ret float %f
}

define void @air.atomic.global.store.f32(float addrspace(1)* %p, float %v, i32 %order, i32 %scope, i1 %vol) alwaysinline {
  %q = bitcast float addrspace(1)* %p to i32 addrspace(1)*
  %i = bitcast float %v to i32
  call void @air.atomic.global.store.i32(i32 addrspace(1)* %q, i32 %i, i32 %order, i32 %scope, i1 %vol)
  ret void
}

define float @air.atomic.global.xchg.f32(float addrspace(1)* %p, float %v, i32 %order, i32 %scope, i1 %vol) alwaysinline {
  %q = bitcast float addrspace(1)* %p to i32 addrspace(1)*
  %i = bitcast float %v to i32
  %r = call i32 @air.atomic.global.xchg.i32(i32 addrspace(1)* %q, i32 %i, i32 %order, i32 %scope, i1 %vol)
  %f = bitcast i32 %r to float
  ret float %f
}

; Like the integer one in runtime.igc64.bc, this returns the value found, not whether it swapped: the caller (metal_atomic)
; compares it with what it expected. When they differ, the value found is also put in *expected.
define float @air.atomic.global.cmpxchg.weak.f32(float addrspace(1)* %p, float* %expected, float %v, i32 %success, i32 %failure, i32 %scope, i1 %vol) alwaysinline {
  %q = bitcast float addrspace(1)* %p to i32 addrspace(1)*
  %e = bitcast float* %expected to i32*
  %i = bitcast float %v to i32
  %r = call i32 @air.atomic.global.cmpxchg.weak.i32(i32 addrspace(1)* %q, i32* %e, i32 %i, i32 %success, i32 %failure, i32 %scope, i1 %vol)
  %f = bitcast i32 %r to float
  ret float %f
}

define float @air.atomic.global.add.f32(float addrspace(1)* %p, float %v, i32 %order, i32 %scope, i1 %vol) alwaysinline {
entry:
  %q = bitcast float addrspace(1)* %p to i32 addrspace(1)*
  %e = alloca i32, align 4
  %first = call i32 @air.atomic.global.load.i32(i32 addrspace(1)* %q, i32 0, i32 %scope, i1 %vol)
  store i32 %first, i32* %e, align 4
  br label %again
again:
  %seen = load i32, i32* %e, align 4
  %old = bitcast i32 %seen to float
  %new = fadd float %old, %v
  %i = bitcast float %new to i32
  %r = call i32 @air.atomic.global.cmpxchg.weak.i32(i32 addrspace(1)* %q, i32* %e, i32 %i, i32 %order, i32 0, i32 %scope, i1 %vol)
  %done = icmp eq i32 %r, %seen
  br i1 %done, label %out, label %again
out:
  ret float %old
}

define float @air.atomic.global.sub.f32(float addrspace(1)* %p, float %v, i32 %order, i32 %scope, i1 %vol) alwaysinline {
entry:
  %q = bitcast float addrspace(1)* %p to i32 addrspace(1)*
  %e = alloca i32, align 4
  %first = call i32 @air.atomic.global.load.i32(i32 addrspace(1)* %q, i32 0, i32 %scope, i1 %vol)
  store i32 %first, i32* %e, align 4
  br label %again
again:
  %seen = load i32, i32* %e, align 4
  %old = bitcast i32 %seen to float
  %new = fsub float %old, %v
  %i = bitcast float %new to i32
  %r = call i32 @air.atomic.global.cmpxchg.weak.i32(i32 addrspace(1)* %q, i32* %e, i32 %i, i32 %order, i32 0, i32 %scope, i1 %vol)
  %done = icmp eq i32 %r, %seen
  br i1 %done, label %out, label %again
out:
  ret float %old
}
