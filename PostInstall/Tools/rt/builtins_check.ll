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

; the integer atomics the float ones are made of, for the CPU
define i32 @air.atomic.global.load.i32(i32 addrspace(1)* %p, i32 %o, i32 %s, i1 %v) {
  %r = load atomic i32, i32 addrspace(1)* %p seq_cst, align 4
  ret i32 %r
}
define void @air.atomic.global.store.i32(i32 addrspace(1)* %p, i32 %x, i32 %o, i32 %s, i1 %v) {
  store atomic i32 %x, i32 addrspace(1)* %p seq_cst, align 4
  ret void
}
define i32 @air.atomic.global.xchg.i32(i32 addrspace(1)* %p, i32 %x, i32 %o, i32 %s, i1 %v) {
  %r = atomicrmw xchg i32 addrspace(1)* %p, i32 %x seq_cst
  ret i32 %r
}
define i32 @air.atomic.global.cmpxchg.weak.i32(i32 addrspace(1)* %p, i32* %e, i32 %x, i32 %a, i32 %b, i32 %s, i1 %v) {
  %old = load i32, i32* %e
  %pair = cmpxchg i32 addrspace(1)* %p, i32 %old, i32 %x seq_cst seq_cst
  %found = extractvalue { i32, i1 } %pair, 0
  store i32 %found, i32* %e
  ret i32 %found
}
declare float @air.atomic.global.add.f32(float addrspace(1)*, float, i32, i32, i1)
declare float @air.atomic.global.sub.f32(float addrspace(1)*, float, i32, i32, i1)
declare float @air.atomic.global.load.f32(float addrspace(1)*, i32, i32, i1)
declare void @air.atomic.global.store.f32(float addrspace(1)*, float, i32, i32, i1)
declare float @air.atomic.global.xchg.f32(float addrspace(1)*, float, i32, i32, i1)
declare float @air.atomic.global.cmpxchg.weak.f32(float addrspace(1)*, float*, float, i32, i32, i32, i1)
; on a plain float, for the C check
define float @w.atomics(float* %c, float %v, i32 %what, float* %expected) {
  %p = addrspacecast float* %c to float addrspace(1)*
  switch i32 %what, label %cas [ i32 0, label %add  i32 1, label %sub  i32 2, label %load  i32 3, label %store  i32 4, label %xchg ]
add:
  %a = call float @air.atomic.global.add.f32(float addrspace(1)* %p, float %v, i32 0, i32 2, i1 true)
  ret float %a
sub:
  %b = call float @air.atomic.global.sub.f32(float addrspace(1)* %p, float %v, i32 0, i32 2, i1 true)
  ret float %b
load:
  %d = call float @air.atomic.global.load.f32(float addrspace(1)* %p, i32 0, i32 2, i1 true)
  ret float %d
store:
  call void @air.atomic.global.store.f32(float addrspace(1)* %p, float %v, i32 0, i32 2, i1 true)
  ret float 0.0
xchg:
  %x = call float @air.atomic.global.xchg.f32(float addrspace(1)* %p, float %v, i32 0, i32 2, i1 true)
  ret float %x
cas:
  %r = call float @air.atomic.global.cmpxchg.weak.f32(float addrspace(1)* %p, float* %expected, float %v, i32 0, i32 0, i32 2, i1 true)
  ret float %r
}
