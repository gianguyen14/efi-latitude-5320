; float wrappers around the half builtins, so the C check does not depend on how a half vector is passed (generated once)
declare i8 @air.pack.unorm1x8.f16(half)
define i8 @w.air.pack.unorm1x8.f16(float %v) {
  %a = fptrunc float %v to half
  %r = call i8 @air.pack.unorm1x8.f16(half %a)
  ret i8 %r
}
declare half @air.unpack.unorm1x8.f16(i8)
define float @w.air.unpack.unorm1x8.f16(i8 %v) {
  %r = call half @air.unpack.unorm1x8.f16(i8 %v)
  %x = fpext half %r to float
  ret float %x
}
declare i16 @air.pack.unorm2x8.v2f16(<2 x half>)
define i16 @w.air.pack.unorm2x8.v2f16(<2 x float> %v) {
  %a = fptrunc <2 x float> %v to <2 x half>
  %r = call i16 @air.pack.unorm2x8.v2f16(<2 x half> %a)
  ret i16 %r
}
declare <2 x half> @air.unpack.unorm2x8.v2f16(i16)
define <2 x float> @w.air.unpack.unorm2x8.v2f16(i16 %v) {
  %r = call <2 x half> @air.unpack.unorm2x8.v2f16(i16 %v)
  %x = fpext <2 x half> %r to <2 x float>
  ret <2 x float> %x
}
declare i8 @air.pack.snorm1x8.f16(half)
define i8 @w.air.pack.snorm1x8.f16(float %v) {
  %a = fptrunc float %v to half
  %r = call i8 @air.pack.snorm1x8.f16(half %a)
  ret i8 %r
}
declare half @air.unpack.snorm1x8.f16(i8)
define float @w.air.unpack.snorm1x8.f16(i8 %v) {
  %r = call half @air.unpack.snorm1x8.f16(i8 %v)
  %x = fpext half %r to float
  ret float %x
}
declare i16 @air.pack.snorm2x8.v2f16(<2 x half>)
define i16 @w.air.pack.snorm2x8.v2f16(<2 x float> %v) {
  %a = fptrunc <2 x float> %v to <2 x half>
  %r = call i16 @air.pack.snorm2x8.v2f16(<2 x half> %a)
  ret i16 %r
}
declare <2 x half> @air.unpack.snorm2x8.v2f16(i16)
define <2 x float> @w.air.unpack.snorm2x8.v2f16(i16 %v) {
  %r = call <2 x half> @air.unpack.snorm2x8.v2f16(i16 %v)
  %x = fpext <2 x half> %r to <2 x float>
  ret <2 x float> %x
}
declare i32 @air.pack.unorm.rg11b10f.v3f16(<3 x half>)
define i32 @w.air.pack.unorm.rg11b10f.v3f16(<3 x float> %v) {
  %a = fptrunc <3 x float> %v to <3 x half>
  %r = call i32 @air.pack.unorm.rg11b10f.v3f16(<3 x half> %a)
  ret i32 %r
}
declare i32 @air.pack.unorm.rgb9e5.v3f16(<3 x half>)
define i32 @w.air.pack.unorm.rgb9e5.v3f16(<3 x float> %v) {
  %a = fptrunc <3 x float> %v to <3 x half>
  %r = call i32 @air.pack.unorm.rgb9e5.v3f16(<3 x half> %a)
  ret i32 %r
}
declare <3 x half> @air.unpack.unorm.rgb9e5.v3f16(i32)
define <3 x float> @w.air.unpack.unorm.rgb9e5.v3f16(i32 %v) {
  %r = call <3 x half> @air.unpack.unorm.rgb9e5.v3f16(i32 %v)
  %x = fpext <3 x half> %r to <3 x float>
  ret <3 x float> %x
}
declare <3 x half> @air.unpack.unorm.rg11b10f.v3f16(i32)
define <3 x float> @w.air.unpack.unorm.rg11b10f.v3f16(i32 %v) {
  %r = call <3 x half> @air.unpack.unorm.rg11b10f.v3f16(i32 %v)
  %x = fpext <3 x half> %r to <3 x float>
  ret <3 x float> %x
}
