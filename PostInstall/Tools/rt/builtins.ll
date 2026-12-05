; Builtins that Apple's BVH builder calls and the Xe compiler adapter's runtime.igc64.bc does not define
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
