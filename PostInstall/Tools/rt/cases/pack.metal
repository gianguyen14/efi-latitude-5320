#include <metal_stdlib>
using namespace metal;
kernel void k0(device float4 *a [[buffer(0)]], device r8unorm<float> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float(a[i].x); a[i].x = float(float(p[i+1])); }
kernel void k1(device float4 *a [[buffer(0)]], device r8unorm<half> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half(a[i].x); a[i].x = float(half(p[i+1])); }
kernel void k2(device float4 *a [[buffer(0)]], device r8snorm<float> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float(a[i].x); a[i].x = float(float(p[i+1])); }
kernel void k3(device float4 *a [[buffer(0)]], device r8snorm<half> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half(a[i].x); a[i].x = float(half(p[i+1])); }
kernel void k4(device float4 *a [[buffer(0)]], device r16unorm<float> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float(a[i].x); a[i].x = float(float(p[i+1])); }
kernel void k5(device float4 *a [[buffer(0)]], device r16snorm<float> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float(a[i].x); a[i].x = float(float(p[i+1])); }
kernel void k6(device float4 *a [[buffer(0)]], device rg8unorm<float2> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float2(a[i].xy); a[i].xy = float2(float2(p[i+1])); }
kernel void k7(device float4 *a [[buffer(0)]], device rg8unorm<half2> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half2(a[i].xy); a[i].xy = float2(half2(p[i+1])); }
kernel void k8(device float4 *a [[buffer(0)]], device rg8snorm<float2> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float2(a[i].xy); a[i].xy = float2(float2(p[i+1])); }
kernel void k9(device float4 *a [[buffer(0)]], device rg8snorm<half2> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half2(a[i].xy); a[i].xy = float2(half2(p[i+1])); }
kernel void k10(device float4 *a [[buffer(0)]], device rg16unorm<float2> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float2(a[i].xy); a[i].xy = float2(float2(p[i+1])); }
kernel void k11(device float4 *a [[buffer(0)]], device rg16snorm<float2> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float2(a[i].xy); a[i].xy = float2(float2(p[i+1])); }
kernel void k12(device float4 *a [[buffer(0)]], device rgba8unorm<float4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float4(a[i].xyzw); a[i].xyzw = float4(float4(p[i+1])); }
kernel void k13(device float4 *a [[buffer(0)]], device rgba8unorm<half4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half4(a[i].xyzw); a[i].xyzw = float4(half4(p[i+1])); }
kernel void k14(device float4 *a [[buffer(0)]], device srgba8unorm<float4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float4(a[i].xyzw); a[i].xyzw = float4(float4(p[i+1])); }
kernel void k15(device float4 *a [[buffer(0)]], device srgba8unorm<half4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half4(a[i].xyzw); a[i].xyzw = float4(half4(p[i+1])); }
kernel void k16(device float4 *a [[buffer(0)]], device rgba8snorm<float4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float4(a[i].xyzw); a[i].xyzw = float4(float4(p[i+1])); }
kernel void k17(device float4 *a [[buffer(0)]], device rgba8snorm<half4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half4(a[i].xyzw); a[i].xyzw = float4(half4(p[i+1])); }
kernel void k18(device float4 *a [[buffer(0)]], device rgba16unorm<float4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float4(a[i].xyzw); a[i].xyzw = float4(float4(p[i+1])); }
kernel void k19(device float4 *a [[buffer(0)]], device rgba16snorm<float4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float4(a[i].xyzw); a[i].xyzw = float4(float4(p[i+1])); }
kernel void k20(device float4 *a [[buffer(0)]], device rgb10a2<float4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float4(a[i].xyzw); a[i].xyzw = float4(float4(p[i+1])); }
kernel void k21(device float4 *a [[buffer(0)]], device rgb10a2<half4> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half4(a[i].xyzw); a[i].xyzw = float4(half4(p[i+1])); }
kernel void k22(device float4 *a [[buffer(0)]], device rg11b10f<float3> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float3(a[i].xyz); a[i].xyz = float3(float3(p[i+1])); }
kernel void k23(device float4 *a [[buffer(0)]], device rg11b10f<half3> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half3(a[i].xyz); a[i].xyz = float3(half3(p[i+1])); }
kernel void k24(device float4 *a [[buffer(0)]], device rgb9e5<float3> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = float3(a[i].xyz); a[i].xyz = float3(float3(p[i+1])); }
kernel void k25(device float4 *a [[buffer(0)]], device rgb9e5<half3> *p [[buffer(1)]], uint i [[thread_position_in_grid]]) { p[i] = half3(a[i].xyz); a[i].xyz = float3(half3(p[i+1])); }
