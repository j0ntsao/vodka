// be6ce5d849d51127, compute: cascadeshadows_rendering:CS_ShadowRenderTiledCascadesCB_9945271c_Wrapped. The checkerboard form of
// CS_ShadowRenderTiledCascades (191ecaed66eea3b1): one group per tile of 16 x 16 pixels in the title's tile list,
// 8 x 16 threads, each taking one pixel of the tile's checkerboard (x = the tile's x + thread y; y = the tile's y +
// 2 thread x + ((thread y + A+0x140 dword 0x5f0) & 1)) in a first pass and the other pixel of its pair in a second.
// Between the passes the program takes the least and the greatest of a depth ratio over the console wave and, where
// they are close or the pixel's own are, skips the second pass's work for the pixel.
//
// The code: the console program (its disassembly; addresses below are the console's) run for one lane, made the
// way 191ecaed66eea3b1's file was, by a lifter (wave64-rewrites\lifter\lift.py, emit.py; gen_cb.py made this
// file): one statement per instruction, the registers as variables, v<n> and s<n> their 32 bits, m<n> this lane's
// bit of the lane mask in s[n:n+1], vcc and ex this lane's bit of VCC and EXEC; a VALU write where ex holds; a
// forward branch clears `live` up to its target, whose flag j_<address> sets it again (and is cleared there, so a
// target inside a loop is entered once per pass). The lifter, run on 191ecaed66eea3b1's listing, gives that file's
// statement at each of its 5,046 lifted addresses (the same, or the same once constants as bits, pmax / vmax and
// its hoisted constant reads are folded), and the same 355 branch points and targets.
// What is new here against that file:
// - two loops (0x4808-0x4c90, 0x8410-0x8898): a backward branch on SCC (a scalar counter, 4 passes) is a [loop] for (;;) around the
//   instructions from its target to it, left where the lane's own branch does not go back. No branch inside a
//   loop leaves it past its back edge, and no exchange (below) is in a loop (both checked by emit.py).
// - v_mbcnt of all lanes: the lane's index in its console wave (gi & 63).
// - every float operation keeps the console's form where the sign of a zero could come out (vmax, vmin), also
//   where 191ecaed66eea3b1's file found it cannot (pmax, pmin there).
//
// The wave. The console wave is threads 64 w .. 64 w + 63 of the group (x fastest: eight rows of 8), two waves a
// group. Where the program uses the wave, its value is made through group memory at the top level of main
// (every thread reaches each barrier: they are outside every `if (live)` and every loop):
// - 9 s_bcnt1 of a lane mask (VCC, or a mask made from VCC and EXEC): the count of the console wave's lanes
//   at that point (live and ex) with the bit set, each such thread adding 1 to its wave's word (xcount).
//   s_cbranch_scc on it, and s_cselect on it, are then the console's for every lane.
// - 4 v_readfirstlane of a value that differs between lanes, each the start of a test whether every lane's
//   value equals the first lane's (v_cmp_eq_f32, s_xor_b64 with EXEC, s_bcnt1, s_cbranch_scc0 past the block that
//   filters it): the least lane of the console wave with live and ex (xfirst), and its value (xval). With the count
//   after it, the test and the skip are the console's.
// - the least and the greatest over the console wave (0x8980-0x8a28): s_or_saveexec_b64 with -1, DPP8, row_mirror,
//   v_permlanex16 and v_readlane 32 and 0, over the lanes in EXEC (the others give +inf / -inf): here an atomic
//   min and max of an order-preserving key of the float (xmin, xmax). -0 orders below +0, as v_min_f32 and
//   v_max_f32 order it; a NaN is passed over, as they pass over a NaN beside a number. The scratch registers v2 and
//   v3 are not read after it.
// - every other v_readfirstlane reads a value made from scalar registers and constants alone (each traced back
//   to them, slice.py): the lane's own value.
// - the first lane's work at 0x8ab8-0x8b1c (s_ff1 of EXEC, v_cmpx with the lane index): it reads one texel of table 1
//   +0xa0 at the tile, the same for every lane, whose bit 6 v_readfirstlane gives to the wave; here every lane is
//   its own first lane and reads it itself.
// - the tile: read as 191ecaed66eea3b1's file reads it (the prologue, by hand), and marked as it marks it (bit 14,
//   the epilogue, by hand: an atomic OR by the first thread of each host wave with a marking lane).
//
// The interface is the translation's (README "The one rule"), the same as 191ecaed66eea3b1's: user data b0 space0,
// 8 dwords (4: table 0, 5: table 1, 7: Other(260)); t252 and t253 space1; the five immediate samplers in the
// translation's order (the same five words as 191ecaed66eea3b1's); views from the heap typed as the translation's
// handles; table 1 +0xa0 a texture, which 191ecaed66eea3b1 does not read. [numthreads(128, 1, 1)] for the
// translation's 8 x 16, the console's thread from the index. Views, bounds and arithmetic as 191ecaed66eea3b1's
// file has them (its header: "Arithmetic", "Views and bounds"), and its helpers.
//
// Not established:
// - Not compiled or run when written: build it, then compare its shadows with the translation's on a captured
//   frame (moving camera, shadow edges, the checkerboard's two pixels) before shipping.
// - The reduction's result does not depend on its order: the key orders every pair of values as v_min_f32 /
//   v_max_f32 do, zeros of opposite sign included; that the console's DPP passes over a NaN as the key's skip does
//   is read from the ISA, not measured.
// - Everything 191ecaed66eea3b1's header lists under "Not established" holds here.


// ---------------------------------------------------------------------------------------------------
// Bindings: the translation's interface (README "Bindings").

cbuffer UserData : register(b0, space0) { uint4 ud[2]; };   // ud[1].x table 0, .y table 1, .w Other(260)

// The lists of host view slots the tables are read through, and the bytes (0, 4, 8, 12) the raw view at
// each slot begins before the console's view.
ByteAddressBuffer table_lists : register(t252, space1);
ByteAddressBuffer view_shifts : register(t253, space1);

// The immediate samplers, from the console's words (s[0:3] of each sample), numbered in the order the
// translation numbers them.
SamplerState samp_0 : register(s0, space0);               // 0x0, 0x00c00000, 0x18500000, 0 (table 0 +0x2c0)
SamplerState samp_1 : register(s1, space0);               // 0x92, 0x00c00000, 0x14500000, 0
SamplerState samp_2 : register(s2, space0);               // 0x92, 0x00c00000, 0x14000000, 0
SamplerComparisonState samp_3 : register(s3, space0);     // 0x3092, 0x00c00000, 0x18500000, 0 (the compares)
SamplerState samp_4 : register(s4, space0);               // 0x1b6, 0x00c00000, 0x14000000, 0
#define SAMPLER_00000000_00c00000_18500000_00000000 samp_0
#define SAMPLER_00000092_00c00000_14500000_00000000 samp_1
#define SAMPLER_00000092_00c00000_14000000_00000000 samp_2
#define SAMPLER_00003092_00c00000_18500000_00000000 samp_3
#define SAMPLER_000001b6_00c00000_14000000_00000000 samp_4

static const uint NULL_SLOT = 999999u;        // the heap's null slot
static const uint TITLE_SLOTS_END = 606782u;  // the null slot that ends the title's slots
static const uint HEAP_VIEW_SLOT = 606783u;   // the raw view of the title's graphics heap
static const uint MAX_BYTE = 2147483584u;     // the translation's bound on a raw byte offset
static const uint MAX_INDEX = 134217727u;     // and on a typed element index

// The exchanges' words (the header: "The wave"), per site and console wave; cleared at the start, before a
// barrier. xval: each thread's value at a first-lane read.
groupshared uint xcount[18];
groupshared uint xfirst[8];
groupshared uint xmin[2];
groupshared uint xmax[2];
groupshared uint xval[128];

// An order-preserving key of a float, and back: -0 below +0.
uint fkey(float f) { uint b = asuint(f); return (b & 0x80000000u) != 0u ? ~b : (b | 0x80000000u); }
uint funkey(uint k) { return (k & 0x80000000u) != 0u ? (k & 0x7fffffffu) : ~k; }


// ---------------------------------------------------------------------------------------------------
// Views. A view is named by its table (0: user data 4, 1: user data 5) and the byte offset of its
// descriptor in the table, as the console loads it (s_load_dwordx4/x8 from s[4:5] or s[80:81]).

uint table_base(uint t) { return t == 0u ? ud[1].x : ud[1].y; }
// The word of the table's list for that descriptor (t252). No bound: the offset is below 2^29 by its
// arithmetic and the list's view is a bounded one.
uint list_word(uint t, uint b) { return table_lists.Load(((table_base(t) + b) >> 5u) << 2u); }
// The bytes (0, 4, 8, 12) the raw view at a slot begins before the console's view (t253, a root view:
// its index bounded).
uint view_shift(uint e) { return view_shifts.Load(min(e, 2097151u) << 2u); }

ByteAddressBuffer heap_bab(uint i) { ByteAddressBuffer r = ResourceDescriptorHeap[i]; return r; }
Buffer<uint> heap_buffer(uint i) { Buffer<uint> r = ResourceDescriptorHeap[i]; return r; }
RWBuffer<uint> heap_rwbuffer(uint i) { RWBuffer<uint> r = ResourceDescriptorHeap[i]; return r; }
Texture2D<float4> heap_texture(uint i) { Texture2D<float4> r = ResourceDescriptorHeap[i]; return r; }
Texture2DArray<float4> heap_texture_array(uint i) { Texture2DArray<float4> r = ResourceDescriptorHeap[i]; return r; }
RWTexture2D<float4> heap_rwtexture(uint i) { RWTexture2D<float4> r = ResourceDescriptorHeap[i]; return r; }

// Where the dwords of a read through a buffer view lie: (the heap slot, the dword index of the first).
// e is the view's list word. A constant view (table 1 +0xc0, +0xe0, +0x100, +0x120; table 0 +0x840 ..
// +0x8a0): with the word's top bit set its constants lie in the heap view at the word's low bits times
// 16, else at byte 0 of the raw view at that slot. Every s_buffer_load in the program has a constant
// offset (at most 1856): the byte offset is bounded only where it is added to the word's.
uint2 cbv_at(uint e, uint off)
{
    bool placed = (e >> 31u) != 0u;
    return uint2(min(placed ? HEAP_VIEW_SLOT : e, NULL_SLOT), (placed ? min((e << 4u) + off, MAX_BYTE) : off) >> 2u);
}
// A constant view read by an element index (buffer_load idxen at 0x168c, 0x4d14): the byte offset rounded
// down to a dword, bounded.
uint2 cbv_at_index(uint e, uint off)
{
    bool placed = (e >> 31u) != 0u;
    return uint2(min(placed ? HEAP_VIEW_SLOT : e, NULL_SLOT), min((placed ? (e << 4u) : 0u) + (off & 0xfffffffcu), MAX_BYTE) >> 2u);
}
// A raw buffer view (table 1 +0x0, +0x20, +0x80; table 0 +0x60, +0x120, +0x140, +0x1e0, +0x220,
// +0x260), sh its shift. At a byte offset the listing bounds (a constant, at most 1856; the tile list's
// at 0x98-0xa0, at most 248): the offset plus the shift, which neither wraps nor reaches the bound.
uint2 raw_const(uint e, uint sh, uint off) { return uint2(min(e, NULL_SLOT), (off + sh) >> 2u); }
// At an offset made from a lane's value (buffer_load idxen): the wrap test and the bound as translated.
uint2 raw_at(uint e, uint sh, uint off)
{
    uint x = off + sh;
    return uint2(min(e, NULL_SLOT), min(x < sh ? off : x, MAX_BYTE) >> 2u);
}
uint view_dword(uint2 w, uint k) { return heap_bab(w.x).Load((w.y + k) << 2u); }

// The element strides of the views read by index, as the translation takes them (the program's
// resource list).
static const uint STRIDE_0_60 = 32u;
static const uint STRIDE_0_1e0 = 32u;
static const uint STRIDE_0_220 = 4u;
static const uint STRIDE_0_260 = 48u;

// Typed views: table 0 +0xa0 (read), +0x780 (read and written).
uint typed_x(uint e, uint i) { return heap_buffer(min(e, NULL_SLOT)).Load(min(i, MAX_INDEX)); }
// The tile list is R32_UINT; its coordinates and flags are packed bits.
uint typed_rw_x(uint e, uint i) { return heap_rwbuffer(min(e, NULL_SLOT))[min(i, MAX_INDEX)]; }
void mark_tile(uint e, uint i) { InterlockedOr(heap_rwbuffer(min(e, NULL_SLOT))[min(i, MAX_INDEX)], 0x4000u); }

// Textures from a table, and from the heap at a byte offset the code computes (s_load from s[6:7] at
// 0x30f0, 0x6774: a constant of table 0 +0x880 shifted left 5 at 0x30ec, 0x6770): one bound on the slot.
Texture2D<float4> tex(uint e) { return heap_texture(min(e, NULL_SLOT)); }
Texture2DArray<float4> tex_array(uint e) { return heap_texture_array(min(e, NULL_SLOT)); }
RWTexture2D<float4> rwtex(uint e) { return heap_rwtexture(min(e, NULL_SLOT)); }
Texture2D<float4> heap_tex(uint x) { return heap_texture(min(x >> 5u, TITLE_SLOTS_END)); }

// ---------------------------------------------------------------------------------------------------
// The console's operations, as the translation computes them (larp-shader emit/lower.rs).

float fadd(float a, float b) { precise float r = a + b; return r; }
float fsub(float a, float b) { precise float r = a - b; return r; }
float fmul(float a, float b) { precise float r = a * b; return r; }
float fneg(float a) { precise float r = -0.0f - a; return r; }
float fmad(float a, float b, float c) { precise float r = mad(a, b, c); return r; }
// v_mul_legacy_f32: 0 times anything is +0.
float mul_legacy(float a, float b) { precise float p = a * b; return (a == 0.0f || b == 0.0f) ? 0.0f : p; }
// v_max_f32 / v_min_f32: -0 orders below +0.
float vmax(float a, float b)
{
    precise float r = max(a, b);
    uint ia = asuint(a), ib = asuint(b);
    return ((ia | ib) & 0x7fffffffu) == 0u ? asfloat(ia & ib) : r;
}
float vmin(float a, float b)
{
    precise float r = min(a, b);
    uint ia = asuint(a), ib = asuint(b);
    return ((ia | ib) & 0x7fffffffu) == 0u ? asfloat(ia | ib) : r;
}
// Where the two zeros of opposite sign cannot both come (0x...: the header, "Float forms").
float pmax(float a, float b) { precise float r = max(a, b); return r; }
float pmin(float a, float b) { precise float r = min(a, b); return r; }
// v_max_f32 of +0 and x: +0 for -0, +0, a NaN and every x below 0.
float max_zero(float x) { precise float r = x > 0.0f ? x : 0.0f; return r; }
bool is_nan(float x) { return (asuint(x) & 0x7fffffffu) > 0x7f800000u; }
// v_med3_f32: with a NaN among them, the least of the three.
float med3_f32(float a, float b, float c)
{
    precise float lo = min(a, b);
    precise float hi = max(a, b);
    precise float median = max(lo, min(hi, c));
    precise float least = min(lo, c);
    return (is_nan(a) || is_nan(b) || is_nan(c)) ? least : median;
}
float rcp_(float a) { precise float r = 1.0f / a; return r; }
float rsq_(float a) { precise float r = rsqrt(a); return r; }
float sqrt_(float a) { precise float r = sqrt(a); return r; }
float exp2_(float a) { precise float r = exp2(a); return r; }
float log2_(float a) { precise float r = log2(a); return r; }
float trunc_(float a) { precise float r = trunc(a); return r; }
// v_fract_f32: never 1.0.
float fract_(float a) { precise float r = frac(a); return r >= 1.0f ? asfloat(0x3f7fffffu) : r; }
// v_sin_f32 / v_cos_f32 of an angle in turns.
float sin_turns(float x)
{
    precise float part = (x == 0.0f) ? x : x - round(x);
    precise float r = sin(part * 6.28318548f);
    return abs(part) == 0.5f ? 0.0f : r;
}
float cos_turns(float x)
{
    precise float part = (x == 0.0f) ? x : x - round(x);
    precise float r = cos(part * 6.28318548f);
    return abs(part) == 0.25f ? 0.0f : r;
}
uint bfe_u32(uint a, uint off, uint w)
{
    uint m = w >= 32u ? 0xffffffffu : ((1u << (w & 31u)) - 1u);
    return (a >> (off & 31u)) & m;
}
int med3_i32_(int a, int b, int c) { int lo = min(a, b), hi = max(a, b); return max(lo, min(hi, c)); }
uint med3_i32(uint a, uint b, uint c) { return uint(med3_i32_(int(a), int(b), int(c))); }
uint mul_hi_u32(uint a, uint b) { return uint((uint64_t(a) * uint64_t(b)) >> 32u); }


[numthreads(128, 1, 1)]
void main(uint3 group_id : SV_GroupID, uint gi : SV_GroupIndex)
{
    // The console's registers (the header: "The code").
    uint v0 = 0u, v1 = 0u, v2 = 0u, v3 = 0u, v4 = 0u, v5 = 0u, v6 = 0u, v7 = 0u, v8 = 0u, v9 = 0u, v10 = 0u,
        v11 = 0u, v12 = 0u, v13 = 0u, v14 = 0u, v15 = 0u, v16 = 0u, v17 = 0u, v18 = 0u, v19 = 0u, v20 = 0u,
        v21 = 0u, v22 = 0u, v23 = 0u, v24 = 0u, v25 = 0u, v26 = 0u, v27 = 0u, v28 = 0u, v29 = 0u, v30 = 0u,
        v31 = 0u, v32 = 0u, v33 = 0u, v34 = 0u, v35 = 0u, v36 = 0u, v37 = 0u, v38 = 0u, v39 = 0u, v40 = 0u,
        v41 = 0u, v42 = 0u, v43 = 0u, v44 = 0u, v45 = 0u, v46 = 0u, v47 = 0u, v48 = 0u, v49 = 0u, v50 = 0u,
        v51 = 0u, v52 = 0u, v53 = 0u, v54 = 0u, v55 = 0u, v56 = 0u, v57 = 0u, v58 = 0u, v59 = 0u, v60 = 0u,
        v61 = 0u, v62 = 0u, v63 = 0u, v64 = 0u, v65 = 0u, v66 = 0u, v67 = 0u, v68 = 0u, v69 = 0u, v70 = 0u,
        v71 = 0u;
    uint s0 = 0u, s1 = 0u, s2 = 0u, s3 = 0u, s7 = 0u, s8 = 0u, s9 = 0u, s10 = 0u, s11 = 0u, s12 = 0u, s13 = 0u,
        s14 = 0u, s15 = 0u, s16 = 0u, s17 = 0u, s18 = 0u, s19 = 0u, s20 = 0u, s21 = 0u, s22 = 0u, s23 = 0u,
        s24 = 0u, s25 = 0u, s26 = 0u, s27 = 0u, s28 = 0u, s29 = 0u, s30 = 0u, s31 = 0u, s32 = 0u, s33 = 0u,
        s34 = 0u, s35 = 0u, s36 = 0u, s37 = 0u, s38 = 0u, s39 = 0u, s40 = 0u, s41 = 0u, s42 = 0u, s43 = 0u,
        s44 = 0u, s45 = 0u, s46 = 0u, s47 = 0u, s48 = 0u, s49 = 0u, s50 = 0u, s51 = 0u, s52 = 0u, s53 = 0u,
        s54 = 0u, s55 = 0u, s58 = 0u, s59 = 0u, s66 = 0u, s67 = 0u, s68 = 0u, s69 = 0u, s70 = 0u, s71 = 0u,
        s72 = 0u, s73 = 0u, s74 = 0u, s75 = 0u, s76 = 0u, s77 = 0u, s78 = 0u, s79 = 0u, s80 = 0u, s81 = 0u,
        s82 = 0u, s83 = 0u, s84 = 0u, s86 = 0u, s87 = 0u, s88 = 0u, s89 = 0u, s90 = 0u, s91 = 0u, s92 = 0u;
    bool m0 = false, m2 = false, m6 = false, m8 = false, m10 = false, m12 = false, m14 = false, m16 = false,
        m18 = false, m20 = false, m22 = false, m24 = false, m26 = false, m28 = false, m30 = false, m32 = false,
        m34 = false, m36 = false, m38 = false, m40 = false, m42 = false, m44 = false, m46 = false, m48 = false,
        m50 = false, m52 = false, m54 = false, m56 = false, m58 = false, m60 = false, m62 = false, m64 = false,
        m66 = false, m68 = false, m70 = false, m72 = false, m78 = false, m84 = false;
    bool ex = true, vcc = false, scc = false, live = true;
    bool j_000fc = false, j_00628 = false, j_009b4 = false, j_009f0 = false, j_009f4 = false, j_00a3c = false,
        j_00a44 = false, j_00a50 = false, j_00a5c = false, j_00a60 = false, j_00dc0 = false, j_00f38 = false,
        j_00f48 = false, j_00f50 = false, j_00ff4 = false, j_01000 = false, j_0105c = false, j_01068 = false,
        j_012c0 = false, j_012f4 = false, j_0142c = false, j_01550 = false, j_015c8 = false, j_015d4 = false,
        j_01638 = false, j_016a4 = false, j_01714 = false, j_01b34 = false, j_01b58 = false, j_01bac = false,
        j_01c10 = false, j_01cb4 = false, j_01cfc = false, j_01db4 = false, j_01dc4 = false, j_02410 = false,
        j_0241c = false, j_024f8 = false, j_02508 = false, j_02b3c = false, j_02b48 = false, j_02b4c = false,
        j_02b94 = false, j_02bf8 = false, j_02c38 = false, j_02c50 = false, j_02ca4 = false, j_030a4 = false,
        j_030d8 = false, j_030e0 = false, j_031ac = false, j_031d4 = false, j_03204 = false, j_03228 = false,
        j_03250 = false, j_03264 = false, j_03290 = false, j_032bc = false, j_0332c = false, j_03364 = false,
        j_033bc = false, j_03420 = false, j_03478 = false, j_034bc = false, j_03530 = false, j_037cc = false,
        j_038d8 = false, j_039e8 = false, j_03af8 = false, j_03c24 = false, j_03d44 = false, j_03e64 = false,
        j_03f84 = false, j_040a4 = false, j_041c4 = false, j_042e4 = false, j_043f4 = false, j_04424 = false,
        j_0448c = false, j_04584 = false, j_04680 = false, j_0477c = false, j_04808 = false, j_048e8 = false,
        j_04a08 = false, j_04b28 = false, j_04c48 = false, j_04c94 = false, j_04cc0 = false, j_04d04 = false,
        j_04d08 = false, j_04ec8 = false, j_04efc = false, j_05034 = false, j_05158 = false, j_051d0 = false,
        j_051dc = false, j_05240 = false, j_052ac = false, j_0531c = false, j_0573c = false, j_05760 = false,
        j_057b4 = false, j_05818 = false, j_058bc = false, j_05904 = false, j_059bc = false, j_059cc = false,
        j_06018 = false, j_06024 = false, j_06100 = false, j_06110 = false, j_06744 = false, j_06750 = false,
        j_06754 = false, j_0679c = false, j_06800 = false, j_06840 = false, j_06858 = false, j_068ac = false,
        j_06cac = false, j_06ce0 = false, j_06ce8 = false, j_06db4 = false, j_06ddc = false, j_06e0c = false,
        j_06e30 = false, j_06e58 = false, j_06e6c = false, j_06e98 = false, j_06ec4 = false, j_06f34 = false,
        j_06f6c = false, j_06fc4 = false, j_07028 = false, j_07080 = false, j_070c4 = false, j_07138 = false,
        j_073d4 = false, j_074e0 = false, j_075f0 = false, j_07700 = false, j_0782c = false, j_0794c = false,
        j_07a6c = false, j_07b8c = false, j_07cac = false, j_07dcc = false, j_07eec = false, j_07ffc = false,
        j_0802c = false, j_08094 = false, j_0818c = false, j_08288 = false, j_08384 = false, j_08410 = false,
        j_084f0 = false, j_08610 = false, j_08730 = false, j_08850 = false, j_0889c = false, j_088c8 = false,
        j_0890c = false, j_08918 = false, j_08a80 = false, j_08b18 = false, j_08b2c = false, j_08f90 = false,
        j_09290 = false, j_092cc = false, j_092d0 = false, j_09318 = false, j_09320 = false, j_0932c = false,
        j_09338 = false, j_0933c = false, j_09694 = false, j_0980c = false, j_0981c = false, j_09824 = false,
        j_098c8 = false, j_098d4 = false, j_09930 = false, j_09938 = false, j_09b58 = false, j_09b8c = false,
        j_09c94 = false, j_09dc4 = false, j_09e3c = false, j_09e48 = false, j_09eac = false, j_09f18 = false,
        j_09f80 = false, j_0a3ac = false, j_0a3d0 = false, j_0a424 = false, j_0a488 = false, j_0a524 = false,
        j_0a560 = false, j_0a5ec = false, j_0a5fc = false, j_0ac48 = false, j_0ac50 = false, j_0ad18 = false,
        j_0ad28 = false, j_0b374 = false, j_0b37c = false, j_0b380 = false, j_0b3dc = false, j_0b3fc = false,
        j_0b450 = false, j_0b834 = false, j_0b868 = false, j_0b870 = false, j_0b938 = false, j_0b960 = false,
        j_0b990 = false, j_0b9b4 = false, j_0b9dc = false, j_0b9f0 = false, j_0ba1c = false, j_0ba48 = false,
        j_0bab8 = false, j_0baf0 = false, j_0bb4c = false, j_0bbb4 = false, j_0bc0c = false, j_0bc50 = false,
        j_0bcc4 = false, j_0bf70 = false, j_0c07c = false, j_0c18c = false, j_0c29c = false, j_0c3c8 = false,
        j_0c4e8 = false, j_0c608 = false, j_0c728 = false, j_0c848 = false, j_0c968 = false, j_0ca88 = false,
        j_0cb90 = false, j_0cbc0 = false, j_0cc28 = false, j_0cd20 = false, j_0ce1c = false, j_0cf18 = false,
        j_0d060 = false, j_0d168 = false, j_0d270 = false, j_0d378 = false, j_0d480 = false, j_0d588 = false,
        j_0d690 = false, j_0d788 = false, j_0d7b4 = false, j_0d7dc = false, j_0d800 = false, j_0d804 = false,
        j_0d9b8 = false, j_0d9ec = false, j_0daf8 = false, j_0dc28 = false, j_0dca0 = false, j_0dcac = false,
        j_0dd04 = false, j_0dd6c = false, j_0ddcc = false, j_0e1f8 = false, j_0e21c = false, j_0e270 = false,
        j_0e2d4 = false, j_0e370 = false, j_0e3ac = false, j_0e438 = false, j_0e448 = false, j_0ea94 = false,
        j_0ea9c = false, j_0eb64 = false, j_0eb74 = false, j_0f1c0 = false, j_0f1c8 = false, j_0f1cc = false,
        j_0f228 = false, j_0f248 = false, j_0f29c = false, j_0f680 = false, j_0f6b0 = false, j_0f6b8 = false,
        j_0f780 = false, j_0f7a8 = false, j_0f7d8 = false, j_0f7fc = false, j_0f824 = false, j_0f838 = false,
        j_0f864 = false, j_0f88c = false, j_0f8fc = false, j_0f934 = false, j_0f990 = false, j_0f9f8 = false,
        j_0fa50 = false, j_0fa94 = false, j_0fb08 = false, j_0fda0 = false, j_0fea0 = false, j_0ffa4 = false,
        j_100a8 = false, j_101c8 = false, j_102dc = false, j_103f0 = false, j_10504 = false, j_10618 = false,
        j_1072c = false, j_10840 = false, j_1093c = false, j_1096c = false, j_109d4 = false, j_10ac0 = false,
        j_10bb0 = false, j_10ca0 = false, j_10ddc = false, j_10ed8 = false, j_10fd4 = false, j_110d0 = false,
        j_111cc = false, j_112c8 = false, j_113c4 = false, j_114b0 = false, j_114dc = false, j_11504 = false,
        j_11528 = false, j_11628 = false, j_1162c = false, j_11654 = false;
    uint heap0 = 0u, heap1 = 0u, heap2 = 0u, heap3 = 0u, heap4 = 0u, heap5 = 0u, heap6 = 0u, heap7 = 0u,
        heap8 = 0u, heap9 = 0u, heap10 = 0u, heap11 = 0u, heap12 = 0u, heap13 = 0u, heap14 = 0u, heap15 = 0u,
        heap16 = 0u, heap17 = 0u, heap18 = 0u, heap19 = 0u, heap20 = 0u, heap21 = 0u, heap22 = 0u, heap23 = 0u,
        heap24 = 0u, heap25 = 0u, heap26 = 0u, heap27 = 0u, heap28 = 0u, heap29 = 0u, heap30 = 0u, heap31 = 0u,
        heap32 = 0u, heap33 = 0u, heap34 = 0u, heap35 = 0u, heap36 = 0u, heap37 = 0u, heap38 = 0u, heap39 = 0u,
        heap40 = 0u, heap41 = 0u, heap42 = 0u, heap43 = 0u, heap44 = 0u, heap45 = 0u, heap46 = 0u, heap47 = 0u,
        heap48 = 0u, heap49 = 0u, heap50 = 0u, heap51 = 0u, heap52 = 0u, heap53 = 0u, heap54 = 0u, heap55 = 0u,
        heap56 = 0u, heap57 = 0u, heap58 = 0u, heap59 = 0u, heap60 = 0u, heap61 = 0u;

    // The list words of the views (table, byte offset of the descriptor), each read once.
    uint e_0_60 = list_word(0u, 0x60u);
    uint e_0_a0 = list_word(0u, 0xa0u);
    uint e_0_120 = list_word(0u, 0x120u);
    uint e_0_140 = list_word(0u, 0x140u);
    uint e_0_1e0 = list_word(0u, 0x1e0u);
    uint e_0_220 = list_word(0u, 0x220u);
    uint e_0_260 = list_word(0u, 0x260u);
    uint e_0_2c0 = list_word(0u, 0x2c0u);
    uint e_0_320 = list_word(0u, 0x320u);
    uint e_0_340 = list_word(0u, 0x340u);
    uint e_0_360 = list_word(0u, 0x360u);
    uint e_0_380 = list_word(0u, 0x380u);
    uint e_0_3c0 = list_word(0u, 0x3c0u);
    uint e_0_3e0 = list_word(0u, 0x3e0u);
    uint e_0_420 = list_word(0u, 0x420u);
    uint e_0_440 = list_word(0u, 0x440u);
    uint e_0_480 = list_word(0u, 0x480u);
    uint e_0_4a0 = list_word(0u, 0x4a0u);
    uint e_0_4c0 = list_word(0u, 0x4c0u);
    uint e_0_4e0 = list_word(0u, 0x4e0u);
    uint e_0_520 = list_word(0u, 0x520u);
    uint e_0_540 = list_word(0u, 0x540u);
    uint e_0_560 = list_word(0u, 0x560u);
    uint e_0_5e0 = list_word(0u, 0x5e0u);
    uint e_0_680 = list_word(0u, 0x680u);
    uint e_0_6a0 = list_word(0u, 0x6a0u);
    uint e_0_6e0 = list_word(0u, 0x6e0u);
    uint e_0_720 = list_word(0u, 0x720u);
    uint e_0_740 = list_word(0u, 0x740u);
    uint e_0_760 = list_word(0u, 0x760u);
    uint e_0_780 = list_word(0u, 0x780u);
    uint e_0_7c0 = list_word(0u, 0x7c0u);
    uint e_0_7e0 = list_word(0u, 0x7e0u);
    uint e_0_840 = list_word(0u, 0x840u);
    uint e_0_860 = list_word(0u, 0x860u);
    uint e_0_880 = list_word(0u, 0x880u);
    uint e_0_8a0 = list_word(0u, 0x8a0u);
    uint e_1_0 = list_word(1u, 0x0u);
    uint e_1_20 = list_word(1u, 0x20u);
    uint e_1_80 = list_word(1u, 0x80u);
    uint e_1_a0 = list_word(1u, 0xa0u);
    uint e_1_c0 = list_word(1u, 0xc0u);
    uint e_1_e0 = list_word(1u, 0xe0u);
    uint e_1_100 = list_word(1u, 0x100u);
    uint e_1_120 = list_word(1u, 0x120u);
    uint sh_0_140 = view_shift(e_0_140);
    uint sh_1_80 = view_shift(e_1_80);
    uint sh_1_20 = view_shift(e_1_20);
    uint sh_0_1e0 = view_shift(e_0_1e0);
    uint sh_1_0 = view_shift(e_1_0);
    uint sh_0_120 = view_shift(e_0_120);
    uint sh_0_60 = view_shift(e_0_60);
    uint sh_0_260 = view_shift(e_0_260);
    uint sh_0_220 = view_shift(e_0_220);

    // ---- 0x00-0x120: the tile. The console's first lane reads it and passes it to the wave (v_readfirstlane at
    // 0xcc, 0x114-0x120); its address is the same for every thread, which reads it itself. ----
    v0 = gi & 7u;                                     // the console's thread id x
    v1 = gi >> 3u;                                    // and y (the group is 8 x 16)
    {
        uint group = group_id.x + ud[1].w;            // s20 (0x54), with Other(260)
        uint2 w0 = cbv_at(e_1_c0, 0u);                // 0x84
        uint k = (view_dword(w0, 0u) & 31u) << 3u;    // 0xa0, 0xa8
        uint2 w1 = raw_const(e_1_20, sh_1_20, k);     // 0xac
        uint tile = typed_rw_x(e_0_780, view_dword(w1, 0u) + group); // 0xb8, 0xc0
        s87 = ((tile >> 8u) & 0xffu) << 4u;           // 0xd8, 0xe8 (v5, 0x114)
        s86 = (tile & 0xffu) << 4u;                   // 0xd0, 0xec (v6, 0x118)
        s84 = tile >> 16u;                            // 0xe0 (v4, 0x120): the tile's flags
    }
    // The exchanges' words cleared (xfirst: no lane yet; xmin / xmax: +inf / -inf keys), before a barrier.
    if (gi < 18u) xcount[gi] = 0u;
    if (gi < 8u) xfirst[gi] = 0xffffffffu;
    if (gi < 2u) { xmin[gi] = 0xff800000u; xmax[gi] = 0x007fffffu; }
    GroupMemoryBarrierWithGroupSync();

    live = live || j_000fc; j_000fc = false; // 000fc
    if (live) {
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s76 = view_dword(w, 0u); s77 = view_dword(w, 1u); s78 = view_dword(w, 2u); s79 = view_dword(w, 3u); } // 00104
        { uint2 w = raw_const(e_0_140, sh_0_140, 1520u); s88 = view_dword(w, 0u); } // 0010c
        if (ex) v6 = v0 << (0x1u & 31u); // 0011c
        s7 = 0x0u; // 00124
        if (ex) v0 = s87 + v1; // 00128
        if (ex) v5 = asuint(float(v0)); // 0012c
        vcc = ex && (asfloat(s77) > asfloat(v5)); // 00134
        if (ex) v1 = s88 + v1; // 00138
        if (ex) v16 = (v1 & 0x1u) | v6; // 0013c
        if (ex) v1 = s86 + v16; // 00144
        if (ex) v5 = asuint(float(v1)); // 00148
        m0 = ex && (asfloat(s76) > asfloat(v5)); // 0014c
        m0 = vcc && m0; scc = m0; // 00154
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 00158
        j_11654 = j_11654 || (!ex); live = !(!ex); // 0015c
    }
    if (live) {
        if (ex) v38 = asuint(float(int(v1))); // 00178
        if (ex) v6 = asuint(float(int(v0))); // 0017c
        if (ex) v36 = uint(asfloat(v38)); // 00198
        if (ex) v5 = uint(asfloat(v6)); // 0019c
        { uint2 w = raw_const(e_0_140, sh_0_140, 308u); s89 = view_dword(w, 0u); } // 001b0
        s16 = s84 & 0x2004u; scc = s16 != 0u; // 001b8
        if (ex) v4 = asuint(fadd(0.5f, asfloat(v38))); // 001c0
        scc = s16 == 0x0u; // 001c4
        if (ex) v15 = asuint(fadd(0.5f, asfloat(v6))); // 001c8
        if (ex) v26 = 0x0u; // 001cc
        if (ex) v10 = asuint(fmul(asfloat(s78), asfloat(v4))); // 001d0
        { uint2 w = cbv_at(e_1_e0, 32u); s72 = view_dword(w, 0u); s73 = view_dword(w, 1u); s74 = view_dword(w, 2u); s75 = view_dword(w, 3u); } // 001d8
        { uint2 w = cbv_at(e_1_120, 64u); s82 = view_dword(w, 0u); s83 = view_dword(w, 1u); } // 001e0
        if (ex) { float4 t = tex(e_0_680).Load(int3(uint2(v36, v5), 0)); v11 = asuint(t.x); v12 = asuint(t.y); v13 = asuint(t.z); v14 = asuint(t.w); } // 001e8
        { uint2 w = cbv_at(e_1_e0, 0u); s40 = view_dword(w, 0u); s41 = view_dword(w, 1u); s42 = view_dword(w, 2u); s43 = view_dword(w, 3u); s44 = view_dword(w, 4u); s45 = view_dword(w, 5u); s46 = view_dword(w, 6u); s47 = view_dword(w, 7u); } // 001f4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 00200
        if (ex) { float4 t = tex(e_0_3c0).Load(int3(uint2(v36, v5), 0)); v17 = asuint(t.w); } // 00208
        if (ex) { float4 t = tex(e_0_560).Load(int3(uint2(v36, v5), 0)); v7 = asuint(t.x); v8 = asuint(t.z); v9 = asuint(t.w); } // 00214
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v36, v5), 0)); v19 = asuint(t.x); } // 00220
        if (ex) v4 = asuint(fmul(asfloat(s79), asfloat(v15))); // 0022c
        if (ex) v20 = asuint(fadd(fmul(asfloat(v10), 2.0f), -1.0f)); // 00230
        if (ex) { float4 t = tex(e_0_440).Load(int3(uint2(v36, v5), 0)); v49 = asuint(t.y); v50 = asuint(t.z); v51 = asuint(t.w); } // 00238
        if (ex) { float4 t = tex(e_0_320).Load(int3(uint2(v36, v5), 0)); v31 = asuint(t.y); } // 00244
        if (ex) v21 = asuint(fmul(asfloat(s89), 0.5f)); // 00250
        if (ex) v18 = asuint(fadd(fmul(asfloat(v15), asfloat(s79)), asfloat(v4))); // 00258
        m56 = scc ? ex : false; // 00260
        s0 = s84 & 0x8u; scc = s0 != 0u; // 00264
        s90 = v21; // v_readfirstlane: this lane (made from scalars) // 00268
        scc = s0 == 0x0u; // 0026c
        m0 = ex; // 00270
        m58 = scc ? ex : false; // 00274
        if (ex) v15 = asuint(fadd(asfloat(s82), asfloat(v20))); // 0027c
        if (ex) v20 = asuint(fadd(fmul(asfloat(v4), 2.0f), -1.0f)); // 00280
        if (ex) v23 = asuint(fmul(5.759042f, asfloat(s90))); // 00288
        if (ex) v15 = asuint(fmul(asfloat(s11), asfloat(v15))); // 00294
        if (ex) v20 = asuint(fsub(asfloat(s83), asfloat(v20))); // 00298
        if (ex) v21 = asuint(fmul(asfloat(s8), asfloat(v15))); // 0029c
        if (ex) v20 = asuint(fmul(asfloat(s15), asfloat(v20))); // 002a0
        if (ex) v22 = asuint(fmul(asfloat(s9), asfloat(v15))); // 002a4
        if (ex) v15 = asuint(fmul(asfloat(s10), asfloat(v15))); // 002a8
        if (ex) v21 = asuint(fadd(fmul(asfloat(s12), asfloat(v20)), asfloat(v21))); // 002ac
        if (ex) v22 = asuint(fadd(fmul(asfloat(s13), asfloat(v20)), asfloat(v22))); // 002b0
        if (ex) v15 = asuint(fadd(fmul(asfloat(s14), asfloat(v20)), asfloat(v15))); // 002b4
        if (ex) v41 = asuint(fsub(asfloat(v21), asfloat(s16))); // 002b8
        if (ex) v43 = asuint(fsub(asfloat(v22), asfloat(s17))); // 002bc
        if (ex) v40 = asuint(fsub(asfloat(v15), asfloat(s18))); // 002c0
        if (ex) v46 = asuint(fmul(asfloat(s40), asfloat(v41))); // 002c4
        if (ex) v47 = asuint(fmul(asfloat(s41), asfloat(v41))); // 002c8
        if (ex) v45 = asuint(fmul(asfloat(s42), asfloat(v41))); // 002cc
        if (ex) v46 = asuint(fadd(fmul(asfloat(s44), asfloat(v43)), asfloat(v46))); // 002d0
        if (ex) v47 = asuint(fadd(fmul(asfloat(s45), asfloat(v43)), asfloat(v47))); // 002d4
        if (ex) v45 = asuint(fadd(fmul(asfloat(s46), asfloat(v43)), asfloat(v45))); // 002d8
        if (ex) v46 = asuint(fadd(fmul(asfloat(s72), asfloat(v40)), asfloat(v46))); // 002dc
        if (ex) v47 = asuint(fadd(fmul(asfloat(s73), asfloat(v40)), asfloat(v47))); // 002e0
        if (ex) v45 = asuint(fadd(fmul(asfloat(s74), asfloat(v40)), asfloat(v45))); // 002e4
        if (ex) v12 = asuint(fmul(255.0f, asfloat(v12))); // 002ec
        if (ex) v13 = asuint(fmul(255.0f, asfloat(v13))); // 002f4
        if (ex) v17 = asuint(fmul(255.0f, asfloat(v17))); // 00300
        if (ex) v8 = asuint(fmul(255.0f, asfloat(v8))); // 0030c
        if (ex) v12 = uint(asfloat(v12)); // 00314
        if (ex) v13 = uint(asfloat(v13)); // 00318
        if (ex) v9 = asuint(fmul(255.0f, asfloat(v9))); // 0031c
        if (ex) v20 = asuint(fadd(fmul(asfloat(v7), 2.0f), -1.0f)); // 00324
        if (ex) v8 = uint(asfloat(v8)); // 0032c
        if (ex) v17 = uint(asfloat(v17)); // 00330
        if (ex) v12 = (v13 << (0x8u & 31u)) | v12; // 00334
        if (ex) v13 = asuint(fmul(255.0f, asfloat(v14))); // 0033c
        if (ex) v9 = uint(asfloat(v9)); // 00344
        if (ex) v20 = asuint(fmul(asfloat(v20), abs(asfloat(v20)))); // 00348
        if (ex) v44 = 0x1fu & v17; // 00350
        if (ex) v13 = uint(asfloat(v13)); // 00354
        if (ex) v42 = (v9 << (0x8u & 31u)) | v8; // 00358
        if (ex) v48 = asuint(fmul(asfloat(v20), asfloat(v23))); // 00360
        if (ex) v13 = (v13 << (0x10u & 31u)) | v12; // 00364
        if (ex) v12 = 0xfffu & v12; // 0036c
        if (ex) v13 = bfe_u32(v13, 0xcu, 0xcu); // 00374
        if (ex) v12 = asuint(float(v12)); // 0037c
        if (ex) v13 = asuint(float(v13)); // 00380
        if (ex) v12 = asuint(fmul(0.00024420026f, asfloat(v12))); // 00384
        if (ex) v13 = asuint(fmul(0.00024420026f, asfloat(v13))); // 0038c
        if (ex) v12 = asuint(fadd(fmul(asfloat(v12), 2.0f), -1.0f)); // 00394
        if (ex) v13 = asuint(fadd(fmul(asfloat(v13), 2.0f), -1.0f)); // 0039c
        if (ex) v14 = asuint(fsub(1.0f, abs(asfloat(v12)))); // 003a4
        vcc = ex && (0.0f <= asfloat(v13)); // 003ac
        if (ex) v14 = asuint(fsub(asfloat(v14), abs(asfloat(v13)))); // 003b0
        if (ex) v8 = asuint(saturate(vmax(fneg(asfloat(v14)), fneg(asfloat(v14))))); // 003b8
        if (ex) v23 = vcc ? asuint(fneg(asfloat(v8))) : asuint(asfloat(v8)); // 003c0
        vcc = ex && (0.0f <= asfloat(v12)); // 003c8
        if (ex) v9 = asuint(fadd(asfloat(v13), asfloat(v23))); // 003cc
        if (ex) v23 = vcc ? asuint(fneg(asfloat(v8))) : asuint(asfloat(v8)); // 003d0
        if (ex) v8 = 0x7fffffffu & v19; // 003dc
        if (ex) v13 = asuint(fsub(0.0f, asfloat(s18))); // 003e4
        if (ex) v23 = asuint(fadd(asfloat(v12), asfloat(v23))); // 003ec
        if (ex) v12 = asuint(fmul(asfloat(v9), asfloat(v9))); // 003f0
        if (ex) v12 = asuint(fadd(fmul(asfloat(v23), asfloat(v23)), asfloat(v12))); // 003f4
        if (ex) v12 = asuint(fadd(fmul(asfloat(v14), asfloat(v14)), asfloat(v12))); // 003f8
        if (ex) v12 = asuint(rsq_(asfloat(v12))); // 003fc
        if (ex) v24 = asuint(fmul(asfloat(v14), asfloat(v12))); // 00400
        if (ex) v23 = asuint(fmul(asfloat(v23), asfloat(v12))); // 00404
        if (ex) v25 = asuint(fmul(asfloat(v9), asfloat(v12))); // 00408
        if (ex) v14 = asuint(fsub(0.0f, asfloat(s16))); // 0040c
        if (ex) v12 = asuint(fsub(0.0f, asfloat(s17))); // 00414
        ex = ex && (0x0u != v44); // 0041c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00420
    }
    if (live) {
        if (ex) v26 = 0x1u; // 00424
        m2 = ex; // 00428
        ex = ex && (0x1u != v44); // 0042c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00430
    }
    if (live) {
        if (ex) v26 = 0x4u; // 00434
        m8 = ex; // 00438
        ex = ex && (0x2u != v44); // 0043c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00440
    }
    if (live) {
        if (ex) v26 = 0x2u; // 00444
        m10 = ex; // 00448
        ex = ex && (0x3u != v44); // 0044c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00450
    }
    if (live) {
        if (ex) v26 = 0x40u; // 00454
        m12 = ex; // 00458
        ex = ex && (0x4u != v44); // 0045c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00460
    }
    if (live) {
        if (ex) v26 = 0x10u; // 00464
        m14 = ex; // 00468
        ex = ex && (0x5u != v44); // 0046c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00470
    }
    if (live) {
        if (ex) v26 = 0x80u; // 00474
        m16 = ex; // 0047c
        ex = ex && (0x6u != v44); // 00480
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00484
    }
    if (live) {
        if (ex) v26 = 0x8u; // 00488
        m18 = ex; // 0048c
        ex = ex && (0x7u != v44); // 00490
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00494
    }
    if (live) {
        if (ex) v26 = 0x1000u; // 00498
        m20 = ex; // 004a0
        ex = ex && (0x8u != v44); // 004a4
        j_00628 = j_00628 || (!ex); live = !(!ex); // 004a8
    }
    if (live) {
        if (ex) v26 = 0x200u; // 004ac
        m22 = ex; // 004b4
        ex = ex && (0x9u != v44); // 004b8
        j_00628 = j_00628 || (!ex); live = !(!ex); // 004bc
    }
    if (live) {
        if (ex) v26 = 0x4000u; // 004c0
        m24 = ex; // 004c8
        ex = ex && (0xau != v44); // 004cc
        j_00628 = j_00628 || (!ex); live = !(!ex); // 004d0
    }
    if (live) {
        if (ex) v26 = 0x8000u; // 004d4
        m26 = ex; // 004dc
        ex = ex && (0xbu != v44); // 004e0
        j_00628 = j_00628 || (!ex); live = !(!ex); // 004e4
    }
    if (live) {
        if (ex) v26 = 0x18000u; // 004e8
        m28 = ex; // 004f0
        ex = ex && (0xcu != v44); // 004f4
        j_00628 = j_00628 || (!ex); live = !(!ex); // 004f8
    }
    if (live) {
        if (ex) v26 = 0x40000u; // 004fc
        m30 = ex; // 00504
        ex = ex && (0x1cu != v44); // 00508
        j_00628 = j_00628 || (!ex); live = !(!ex); // 0050c
    }
    if (live) {
        if (ex) v26 = 0x2020u; // 00510
        m32 = ex; // 00518
        ex = ex && (0x1du != v44); // 0051c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00520
    }
    if (live) {
        if (ex) v26 = 0x5u; // 00524
        m34 = ex; // 00528
        ex = ex && (0xdu != v44); // 0052c
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00530
    }
    if (live) {
        if (ex) v26 = 0x8001u; // 00534
        m36 = ex; // 0053c
        ex = ex && (0xeu != v44); // 00540
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00544
    }
    if (live) {
        if (ex) v26 = 0x18001u; // 00548
        m38 = ex; // 00550
        ex = ex && (0xfu != v44); // 00554
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00558
    }
    if (live) {
        if (ex) v26 = 0x3u; // 0055c
        m40 = ex; // 00560
        ex = ex && (0x10u != v44); // 00564
        j_00628 = j_00628 || (!ex); live = !(!ex); // 00568
    }
    if (live) {
        if (ex) v26 = 0x1001u; // 0056c
        m42 = ex; // 00574
        ex = ex && (0x11u != v44); // 00578
        j_00628 = j_00628 || (!ex); live = !(!ex); // 0057c
    }
    if (live) {
        if (ex) v26 = 0xcu; // 00580
        m44 = ex; // 00584
        ex = ex && (0x12u != v44); // 00588
        j_00628 = j_00628 || (!ex); live = !(!ex); // 0058c
    }
    if (live) {
        if (ex) v26 = 0x2cu; // 00590
        m46 = ex; // 00594
        ex = ex && (0x13u != v44); // 00598
        j_00628 = j_00628 || (!ex); live = !(!ex); // 0059c
    }
    if (live) {
        if (ex) v26 = 0xau; // 005a0
        m48 = ex; // 005a4
        ex = ex && (0x14u != v44); // 005a8
        j_00628 = j_00628 || (!ex); live = !(!ex); // 005ac
    }
    if (live) {
        if (ex) v26 = 0x422u; // 005b0
        m50 = ex; // 005b8
        ex = ex && (0x15u != v44); // 005bc
        j_00628 = j_00628 || (!ex); live = !(!ex); // 005c0
    }
    if (live) {
        if (ex) v26 = 0x622u; // 005c4
        m52 = ex; // 005cc
        ex = ex && (0x16u != v44); // 005d0
        j_00628 = j_00628 || (!ex); live = !(!ex); // 005d4
    }
    if (live) {
        if (ex) v26 = 0x240u; // 005d8
        m54 = ex; // 005e0
        ex = ex && (0x17u != v44); // 005e4
        j_00628 = j_00628 || (!ex); live = !(!ex); // 005e8
    }
    if (live) {
        if (ex) v26 = 0x8040u; // 005ec
        m60 = ex; // 005f4
        ex = ex && (0x18u != v44); // 005f8
        if (ex) v26 = 0x8200u; // 005fc
        m62 = ex; // 00604
        ex = ex && (0x19u != v44); // 00608
        vcc = ex && (0x1bu == v44); // 0060c
        if (ex) v9 = vcc ? 0x21010u : 0x0u; // 00610
        vcc = ex && (0x1au != v44); // 0061c
        if (ex) v26 = vcc ? v9 : 0x21000u; // 00620
    }
    live = live || j_00628; j_00628 = false; // 00628
    if (live) {
        ex = m0; // 00628
        if (ex) v9 = asuint(fadd(asfloat(s76), -1.0f)); // 0062c
        if (ex) v15 = asuint(float(int(v5))); // 00634
        if (ex) v21 = asuint(fadd(asfloat(s77), -1.0f)); // 00638
        if (ex) v22 = asuint(float(int(v36))); // 00640
        s92 = v9; // v_readfirstlane: this lane (made from scalars) // 0064c
        if (ex) v52 = v51; // 00654
        vcc = ex && (asfloat(v15) == asfloat(v21)); // 00658
        if (ex) v9 = uint(int(asfloat(v21))); // 0065c
        m24 = ex; // 00660
        if (ex) v19 = uint(int(asfloat(s92))); // 00664
        if (ex) v17 = vcc ? 0xffffffffu : 0x1u; // 00668
        vcc = ex && (asfloat(s92) == asfloat(v22)); // 00670
        if (ex) v20 = med3_i32(v5, 0x0u, v9); // 00674
        s77 = v19; // v_readfirstlane: this lane (made from scalars) // 0067c
        if (ex) v21 = v17 + v5; // 00680
        if (ex) v30 = vcc ? 0xffffffffu : 0x1u; // 00684
        if (ex) v28 = asuint(float(int(v17))); // 0068c
        if (ex) v19 = med3_i32(v21, 0x0u, v9); // 00690
        if (ex) v27 = v30 + v36; // 00698
        if (ex) v21 = med3_i32(v36, 0x0u, s77); // 0069c
        if (ex) v29 = asuint(float(int(v30))); // 006a4
        if (ex) v33 = asuint(fadd(asfloat(v28), asfloat(v28))); // 006a8
        vcc = ex && (v30 != v17); // 006ac
        if (ex) v9 = med3_i32(v27, 0x0u, s77); // 006b0
        if (ex) v28 = asuint(fadd(asfloat(v29), asfloat(v29))); // 006b8
        if (ex) v30 = vcc ? asuint(-1.0f) : asuint(1.0f); // 006bc
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v9, v20), 0)); v9 = asuint(t.x); } // 006c8
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v21, v19), 0)); v27 = asuint(t.x); } // 006d4
        if (ex) v21 = asuint(fadd(0.5f, asfloat(v15))); // 006e8
        if (ex) v15 = asuint(fadd(0.5f, asfloat(v22))); // 006ec
        if (ex) v22 = asuint(fmul(asfloat(s79), asfloat(v21))); // 006f0
        if (ex) v15 = asuint(fmul(asfloat(s78), asfloat(v15))); // 006f4
        if (ex) v22 = asuint(fadd(fmul(asfloat(v22), -2.0f), 1.0f)); // 006f8
        if (ex) v15 = asuint(fadd(fmul(asfloat(v15), 2.0f), -1.0f)); // 00700
        if (ex) v29 = asuint(fadd(fmul(0.0f, asfloat(s79)), asfloat(v22))); // 00708
        if (ex) v34 = asuint(fadd(fmul(fneg(asfloat(s78)), 0.0f), asfloat(v15))); // 00710
        if (ex) v22 = asuint(fadd(fmul(asfloat(s79), fneg(asfloat(v33))), asfloat(v22))); // 00718
        if (ex) v15 = asuint(fadd(fmul(asfloat(s78), asfloat(v28)), asfloat(v15))); // 00720
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 00728
        { uint2 w = raw_const(e_1_80, sh_1_80, 40u); s48 = view_dword(w, 0u); s49 = view_dword(w, 1u); s50 = view_dword(w, 2u); s51 = view_dword(w, 3u); } // 00730
        if (ex) v32 = asuint(fadd(asfloat(s9), 1.0f)); // 0073c
        if (ex) v28 = asuint(fmul(asfloat(s11), asfloat(v29))); // 00744
        if (ex) v35 = asuint(fmul(asfloat(s11), asfloat(v22))); // 00748
        if (ex) v37 = asuint(fmul(asfloat(s14), asfloat(v22))); // 0074c
        if (ex) v22 = asuint(fmul(asfloat(s49), asfloat(v22))); // 00750
        s91 = v32; // v_readfirstlane: this lane (made from scalars) // 00754
        if (ex) v32 = asuint(fmul(asfloat(s14), asfloat(v29))); // 00758
        if (ex) v29 = asuint(fmul(asfloat(s49), asfloat(v29))); // 0075c
        if (ex) v28 = asuint(fadd(fmul(asfloat(s10), asfloat(v15)), asfloat(v28))); // 00760
        if (ex) v35 = asuint(fadd(fmul(asfloat(s10), asfloat(v34)), asfloat(v35))); // 00764
        if (ex) v8 = asuint(fsub(asfloat(s91), asfloat(v8))); // 00768
        if (ex) v32 = asuint(fadd(fmul(asfloat(s13), asfloat(v15)), asfloat(v32))); // 0076c
        if (ex) v29 = asuint(fadd(fmul(asfloat(s48), asfloat(v15)), asfloat(v29))); // 00770
        if (ex) v37 = asuint(fadd(fmul(asfloat(s13), asfloat(v34)), asfloat(v37))); // 00774
        if (ex) v22 = asuint(fadd(fmul(asfloat(s48), asfloat(v34)), asfloat(v22))); // 00778
        if (ex) v8 = asuint(rcp_(asfloat(v8))); // 0077c
        if (ex) v35 = asuint(fadd(asfloat(s12), asfloat(v35))); // 00780
        if (ex) v34 = asuint(fadd(asfloat(s50), asfloat(v29))); // 00784
        if (ex) v32 = asuint(fadd(asfloat(s15), asfloat(v32))); // 00788
        if (ex) v22 = asuint(fadd(asfloat(s50), asfloat(v22))); // 0078c
        if (ex) v37 = asuint(fadd(asfloat(s15), asfloat(v37))); // 00790
        if (ex) v9 = asuint(fsub(asfloat(s91), abs(asfloat(v9)))); // 00798
        if (ex) v27 = asuint(fsub(asfloat(s91), abs(asfloat(v27)))); // 007a4
        if (ex) v15 = asuint(rcp_(asfloat(v9))); // 007ac
        if (ex) v9 = asuint(fmul(asfloat(s8), asfloat(v8))); // 007b0
        if (ex) v8 = asuint(fadd(asfloat(s12), asfloat(v28))); // 007b4
        if (ex) v39 = asuint(rcp_(asfloat(v27))); // 007b8
        if (ex) v28 = asuint(fadd(fmul(asfloat(v41), asfloat(v9)), 0.0f)); // 007bc
        if (ex) v27 = asuint(fadd(fmul(asfloat(v40), asfloat(v9)), 0.0f)); // 007c4
        if (ex) v29 = asuint(fadd(fmul(asfloat(v43), asfloat(v9)), 0.0f)); // 007cc
        if (ex) v15 = asuint(fmul(asfloat(s8), asfloat(v15))); // 007d4
        if (ex) v39 = asuint(fmul(asfloat(s8), asfloat(v39))); // 007d8
        if (ex) v34 = asuint(fadd(fmul(asfloat(v15), asfloat(v34)), fneg(asfloat(v27)))); // 007dc
        if (ex) v8 = asuint(fadd(fmul(asfloat(v15), asfloat(v8)), fneg(asfloat(v28)))); // 007e4
        if (ex) v15 = asuint(fadd(fmul(asfloat(v15), asfloat(v32)), fneg(asfloat(v29)))); // 007ec
        if (ex) v35 = asuint(fadd(fmul(asfloat(v39), asfloat(v35)), fneg(asfloat(v28)))); // 007f4
        if (ex) v22 = asuint(fadd(fmul(asfloat(v39), asfloat(v22)), fneg(asfloat(v27)))); // 007fc
        if (ex) v37 = asuint(fadd(fmul(asfloat(v39), asfloat(v37)), fneg(asfloat(v29)))); // 00804
        if (ex) v32 = asuint(fmul(asfloat(v34), asfloat(v35))); // 0080c
        if (ex) v39 = asuint(fmul(asfloat(v15), asfloat(v22))); // 00810
        if (ex) v22 = asuint(fadd(fmul(asfloat(v8), asfloat(v22)), fneg(asfloat(v32)))); // 00814
        if (ex) v8 = asuint(fmul(asfloat(v8), asfloat(v37))); // 0081c
        if (ex) v32 = asuint(fadd(fmul(asfloat(v34), asfloat(v37)), fneg(asfloat(v39)))); // 00820
        if (ex) v39 = asuint(fsub(1.0f, asfloat(v11))); // 00828
        if (ex) v11 = 0x80u & v26; // 0082c
        if (ex) v34 = asuint(fmul(asfloat(v22), asfloat(v22))); // 00834
        if (ex) v8 = asuint(fadd(fmul(asfloat(v15), asfloat(v35)), fneg(asfloat(v8)))); // 00838
        if (ex) v34 = asuint(fadd(fmul(asfloat(v32), asfloat(v32)), asfloat(v34))); // 00840
        if (ex) v34 = asuint(fadd(fmul(asfloat(v8), asfloat(v8)), asfloat(v34))); // 00844
        if (ex) v15 = asuint(rsq_(asfloat(v34))); // 00848
        if (ex) v22 = asuint(fmul(asfloat(v15), asfloat(v22))); // 0084c
        if (ex) v32 = asuint(fmul(asfloat(v15), asfloat(v32))); // 00850
        if (ex) v8 = asuint(fmul(asfloat(v15), asfloat(v8))); // 00854
        if (ex) v34 = asuint(fmul(asfloat(v30), asfloat(v22))); // 00858
        if (ex) v15 = asuint(fmul(asfloat(v30), asfloat(v32))); // 0085c
        if (ex) v8 = asuint(fmul(asfloat(v30), asfloat(v8))); // 00860
        if (ex) v22 = asuint(fmul(asfloat(v34), asfloat(v34))); // 00864
        if (ex) v22 = asuint(fadd(fmul(asfloat(v15), asfloat(v15)), asfloat(v22))); // 00868
        if (ex) v22 = asuint(fadd(fmul(asfloat(v8), asfloat(v8)), asfloat(v22))); // 0086c
        if (ex) v30 = asuint(rsq_(asfloat(v22))); // 00870
        if (ex) v22 = asuint(fmul(asfloat(s79), asfloat(v33))); // 00874
        if (ex) v33 = asuint(fmul(asfloat(v30), asfloat(v34))); // 00878
        if (ex) v35 = asuint(fmul(asfloat(v30), asfloat(v15))); // 0087c
        if (ex) v34 = asuint(fmul(asfloat(v30), asfloat(v8))); // 00880
        ex = ex && (0x0u == v11); // 00884
        j_01068 = j_01068 || (!ex); live = !(!ex); // 00888
    }
    if (live) {
        if (ex) v8 = 0x2400u & v26; // 0088c
        m26 = ex; // 00894
        ex = ex && (0x0u == v8); // 00898
        j_00a60 = j_00a60 || (!ex); live = !(!ex); // 0089c
    }
    if (live) {
        if (ex) v8 = 0x5u & v26; // 008a0
        if (ex) v7 = 0x0u; // 008a4
        m8 = ex; // 008a8
        ex = ex && (0x5u != v8); // 008ac
        j_00a5c = j_00a5c || (!ex); live = !(!ex); // 008b0
    }
    if (live) {
        if (ex) v7 = 0x8001u & v26; // 008b4
        if (ex) v8 = 0x3u & v26; // 008bc
        if (ex) v11 = 0x1001u & v26; // 008c0
        m2 = ex && (0x8001u == v7); // 008c8
        vcc = ex && (0x3u == v8); // 008d4
        m0 = ex && (0x1001u == v11); // 008d8
        if (ex) v7 = 0x0u; // 008e4
        m2 = m2 || vcc; scc = m2; // 008e8
        m0 = m0 || m2; scc = m0; // 008ec
        m0 = m0 != true; scc = m0; // 008f0
        { bool t = m0; m2 = ex; ex = ex && t; scc = ex; } // 008f4
        j_00a5c = j_00a5c || (!ex); live = !(!ex); // 008f8
    }
    if (live) {
        if (ex) v7 = 0xcu & v26; // 008fc
        m10 = ex; // 00900
        ex = ex && (0xcu == v7); // 00904
        if (ex) v7 = 0x10u | v26; // 00908
        vcc = ex && (0.0f < asfloat(v51)); // 0090c
        if (ex) v8 = vcc ? v7 : v26; // 00910
        ex = m10 && !ex; scc = ex; // 00914
        j_00a50 = j_00a50 || (!ex); live = !(!ex); // 00918
    }
    if (live) {
        if (ex) v7 = 0xau & v26; // 0091c
        m12 = ex; // 00920
        ex = ex && (0xau == v7); // 00924
        if (ex) v7 = 0x10u | v26; // 00928
        vcc = ex && (0.0f < asfloat(v51)); // 0092c
        if (ex) v8 = vcc ? v7 : v26; // 00930
        ex = m12 && !ex; scc = ex; // 00934
        j_00a50 = j_00a50 || (!ex); live = !(!ex); // 00938
    }
    if (live) {
        if (ex) v8 = 0x8040u & v26; // 0093c
        if (ex) v7 = 0x0u; // 00944
        m14 = ex; // 00948
        ex = ex && (0x8040u != v8); // 0094c
        j_00a44 = j_00a44 || (!ex); live = !(!ex); // 00954
    }
    if (live) {
        if (ex) v7 = 0x1000u & v26; // 00958
        m16 = ex; // 00960
        ex = ex && (0x0u == v7); // 00964
        j_009f4 = j_009f4 || (!ex); live = !(!ex); // 00968
    }
    if (live) {
        if (ex) v7 = 0x10u & v26; // 0096c
        m18 = ex; // 00970
        ex = ex && (0x0u == v7); // 00974
        j_009b4 = j_009b4 || (!ex); live = !(!ex); // 00978
    }
    if (live) {
        if (ex) v11 = 0x4201u & v26; // 0097c
        if (ex) v7 = 0x0u; // 00984
        if (ex) v8 = v26; // 00988
        m20 = ex; // 0098c
        ex = ex && (0x0u == v11); // 00990
        vcc = ex && (0x0u != v26); // 00994
        m0 = ex && (0.0f < asfloat(v51)); // 00998
        if (ex) v8 = 0x10u | v26; // 009a0
        vcc = m0 && vcc; scc = vcc; // 009a4
        if (ex) v7 = vcc ? v51 : 0x0u; // 009a8
        if (ex) v8 = vcc ? v8 : v26; // 009ac
        ex = m20; // 009b0
    }
    live = live || j_009b4; j_009b4 = false; // 009b4
    if (live) {
        ex = m18 && !ex; scc = ex; // 009b4
        j_009f0 = j_009f0 || (!ex); live = !(!ex); // 009b8
    }
    if (live) {
        m0 = ex; // 009bc
        ex = ex && (0x1bu == v44); // 009c0
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v51))); // 009c4
        if (ex) v7 = uint(asfloat(v7)); // 009cc
        if (ex) v7 = bfe_u32(v7, 0x4u, 0x4u); // 009d0
        if (ex) v7 = asuint(float(v7 & 0xffu)); // 009d8
        if (ex) v52 = asuint(fmul(0.06666667f, asfloat(v7))); // 009dc
        ex = m0; // 009e4
        if (ex) v8 = v26; // 009e8
        if (ex) v7 = v52; // 009ec
    }
    live = live || j_009f0; j_009f0 = false; // 009f0
    if (live) {
        ex = m18; // 009f0
    }
    live = live || j_009f4; j_009f4 = false; // 009f4
    if (live) {
        ex = m16 && !ex; scc = ex; // 009f4
        j_00a3c = j_00a3c || (!ex); live = !(!ex); // 009f8
    }
    if (live) {
        if (ex) v8 = 0x20010u & v26; // 009fc
        if (ex) v7 = 0x0u; // 00a04
        m0 = ex; // 00a08
        ex = ex && (0x20010u == v8); // 00a0c
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v51))); // 00a14
        if (ex) v7 = uint(asfloat(v7)); // 00a1c
        if (ex) v7 = bfe_u32(v7, 0x4u, 0x4u); // 00a20
        if (ex) v7 = asuint(float(v7 & 0xffu)); // 00a28
        if (ex) v7 = asuint(fmul(0.06666667f, asfloat(v7))); // 00a2c
        ex = m0; // 00a34
        if (ex) v8 = v26; // 00a38
    }
    live = live || j_00a3c; j_00a3c = false; // 00a3c
    if (live) {
        ex = m16; // 00a3c
        if (ex) v26 = v8; // 00a40
    }
    live = live || j_00a44; j_00a44 = false; // 00a44
    if (live) {
        ex = m14; // 00a44
        if (ex) v8 = v26; // 00a48
        if (ex) v52 = v7; // 00a4c
    }
    live = live || j_00a50; j_00a50 = false; // 00a50
    if (live) {
        ex = m10; // 00a50
        if (ex) v26 = v8; // 00a54
        if (ex) v7 = v52; // 00a58
    }
    live = live || j_00a5c; j_00a5c = false; // 00a5c
    if (live) {
        ex = m8; // 00a5c
    }
    live = live || j_00a60; j_00a60 = false; // 00a60
    if (live) {
        ex = m26 && !ex; scc = ex; // 00a60
        j_0105c = j_0105c || (!ex); live = !(!ex); // 00a64
    }
    if (live) {
        if (ex) v8 = asuint(float(v5)); // 00a80
        if (ex) v11 = asuint(float(v36)); // 00a84
        if (ex) v11 = asuint(fadd(fmul(asfloat(s76), asfloat(v8)), asfloat(v11))); // 00a88
        if (ex) v8 = uint(asfloat(v11)); // 00a8c
        if (ex) v11 = v8 >> (0x5u & 31u); // 00a90
        if (ex) v8 = 0x1u << (v8 & 31u); // 00a94
        if (ex) { float4 t = tex(e_0_480).Load(int3(uint2(v36, v5), 0)); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 00aa0
        m16 = ex; // 00ab0
        if (ex) v37 = typed_x(e_0_a0, v11); // 00ab4
        if (ex) { float4 t = tex(e_0_740).Load(int3(uint2(v36, v5), 0)); v51 = asuint(t.x); v52 = asuint(t.y); v53 = asuint(t.z); v54 = asuint(t.w); } // 00abc
        if (ex) v11 = asuint(fmul(255.0f, asfloat(v55))); // 00acc
        if (ex) v15 = asuint(fmul(255.0f, asfloat(v56))); // 00ad4
        if (ex) v30 = asuint(fmul(255.0f, asfloat(v57))); // 00adc
        if (ex) v57 = 0x2000u & v26; // 00ae4
        if (ex) v8 = v8 & v37; // 00af0
        if (ex) v11 = uint(asfloat(v11)); // 00af4
        if (ex) v15 = uint(asfloat(v15)); // 00af8
        if (ex) v30 = uint(asfloat(v30)); // 00afc
        if (ex) v11 = (v15 << (0x8u & 31u)) | v11; // 00b00
        if (ex) v15 = (v30 << (0x10u & 31u)) | v11; // 00b08
        if (ex) v11 = 0xfffu & v11; // 00b10
        if (ex) v15 = bfe_u32(v15, 0xcu, 0xcu); // 00b18
        if (ex) v11 = asuint(float(v11)); // 00b20
        if (ex) v15 = asuint(float(v15)); // 00b24
        if (ex) v11 = asuint(fmul(0.00024420026f, asfloat(v11))); // 00b28
        if (ex) v15 = asuint(fmul(0.00024420026f, asfloat(v15))); // 00b30
        if (ex) v11 = asuint(fadd(fmul(asfloat(v11), 2.0f), -1.0f)); // 00b38
        if (ex) v15 = asuint(fadd(fmul(asfloat(v15), 2.0f), -1.0f)); // 00b40
        if (ex) v30 = asuint(fsub(1.0f, abs(asfloat(v11)))); // 00b48
        vcc = ex && (0.0f <= asfloat(v15)); // 00b50
        if (ex) v30 = asuint(fsub(asfloat(v30), abs(asfloat(v15)))); // 00b54
        if (ex) v32 = asuint(saturate(vmax(fneg(asfloat(v30)), fneg(asfloat(v30))))); // 00b5c
        if (ex) v55 = vcc ? asuint(fneg(asfloat(v32))) : asuint(asfloat(v32)); // 00b64
        vcc = ex && (0.0f <= asfloat(v11)); // 00b6c
        if (ex) v55 = asuint(fadd(asfloat(v15), asfloat(v55))); // 00b70
        if (ex) v32 = vcc ? asuint(fneg(asfloat(v32))) : asuint(asfloat(v32)); // 00b74
        if (ex) v15 = asuint(fmul(asfloat(v55), asfloat(v55))); // 00b7c
        if (ex) v11 = asuint(fadd(asfloat(v11), asfloat(v32))); // 00b80
        if (ex) v15 = asuint(fadd(fmul(asfloat(v11), asfloat(v11)), asfloat(v15))); // 00b84
        if (ex) v15 = asuint(fadd(fmul(asfloat(v30), asfloat(v30)), asfloat(v15))); // 00b88
        if (ex) v56 = asuint(rsq_(asfloat(v15))); // 00b8c
        if (ex) v15 = asuint(fsub(1.0f, asfloat(v58))); // 00b90
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v56))); // 00b94
        if (ex) v32 = asuint(fmul(asfloat(v55), asfloat(v56))); // 00b98
        if (ex) v30 = asuint(fmul(asfloat(v30), asfloat(v56))); // 00b9c
        ex = ex && (0x0u == v57); // 00ba0
        j_00f50 = j_00f50 || (!ex); live = !(!ex); // 00ba4
    }
    if (live) {
        if (ex) v37 = v26 >> (0xau & 31u); // 00ba8
        if (ex) v55 = 0x0u; // 00bac
        m18 = ex; // 00bb0
        if (ex) v54 = 0x1u & v37; // 00bb8
        if (ex) v37 = 0x0u; // 00bbc
        ex = ex && (0x1u == v54); // 00bc0
        j_00f48 = j_00f48 || (!ex); live = !(!ex); // 00bc4
    }
    if (live) {
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v7))); // 00bc8
        if (ex) v48 = asuint(fmul(255.0f, asfloat(v52))); // 00bd0
        if (ex) v58 = 0x0u; // 00bd8
        if (ex) v60 = 0x3f800000u; // 00bdc
        if (ex) v61 = v24; // 00be0
        if (ex) v37 = uint(asfloat(v7)); // 00be4
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v51))); // 00be8
        if (ex) v51 = uint(asfloat(v48)); // 00bf0
        if (ex) v56 = v60; // 00bf4
        if (ex) v55 = v58; // 00bf8
        if (ex) v37 = bfe_u32(v37, 0x6u, 0x1u); // 00bfc
        if (ex) v7 = uint(asfloat(v7)); // 00c04
        if (ex) v48 = v51 << (0x8u & 31u); // 00c08
        if (ex) v54 = v58; // 00c0c
        if (ex) v59 = v58; // 00c10
        if (ex) v57 = v58; // 00c14
        if (ex) v52 = v60; // 00c18
        if (ex) v48 = (v48 & 0x700u) | v7; // 00c1c
        if (ex) v7 = 0x8u & v51; // 00c28
        if (ex) v51 = v58; // 00c2c
        if (ex) v62 = v25; // 00c30
        if (ex) v63 = v23; // 00c34
        m20 = ex; // 00c38
        vcc = ex && (0x0u == v7); // 00c3c
        if (ex) v7 = vcc ? v53 : 0x0u; // 00c40
        ex = ex && (0x7ffu != v48); // 00c44
        j_00dc0 = j_00dc0 || (!ex); live = !(!ex); // 00c4c
    }
    if (live) {
        if (ex) v61 = v24; // 00c58
        if (ex) v62 = v25; // 00c5c
        if (ex) v63 = v23; // 00c60
        m22 = ex; // 00c64
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v48 * STRIDE_0_1e0 + 0u); v58 = view_dword(w, 0u); v59 = view_dword(w, 1u); v60 = view_dword(w, 2u); } // 00c6c
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v48 * STRIDE_0_1e0 + 12u); v54 = view_dword(w, 0u); v55 = view_dword(w, 1u); v56 = view_dword(w, 2u); } // 00c74
        if (ex) v51 = asuint(fmul(asfloat(v59), asfloat(v55))); // 00c80
        if (ex) v51 = asuint(fadd(fmul(asfloat(v58), asfloat(v54)), asfloat(v51))); // 00c84
        if (ex) v51 = asuint(fadd(fmul(asfloat(v60), asfloat(v56)), asfloat(v51))); // 00c88
        if (ex) v57 = asuint(fadd(fmul(fneg(asfloat(v55)), asfloat(v51)), asfloat(v59))); // 00c8c
        if (ex) v64 = asuint(fadd(fmul(fneg(asfloat(v54)), asfloat(v51)), asfloat(v58))); // 00c94
        if (ex) v51 = asuint(fadd(fmul(fneg(asfloat(v56)), asfloat(v51)), asfloat(v60))); // 00c9c
        if (ex) v52 = asuint(fmul(asfloat(v57), asfloat(v57))); // 00ca4
        if (ex) v52 = asuint(fadd(fmul(asfloat(v64), asfloat(v64)), asfloat(v52))); // 00ca8
        if (ex) v52 = asuint(fadd(fmul(asfloat(v51), asfloat(v51)), asfloat(v52))); // 00cac
        if (ex) v65 = asuint(rsq_(asfloat(v52))); // 00cb0
        if (ex) v52 = asuint(fmul(asfloat(v64), asfloat(v65))); // 00cb4
        if (ex) v57 = asuint(fmul(asfloat(v57), asfloat(v65))); // 00cb8
        if (ex) v51 = asuint(fmul(asfloat(v51), asfloat(v65))); // 00cbc
        if (ex) v65 = asuint(fmul(asfloat(v58), asfloat(v56))); // 00cc0
        if (ex) v64 = asuint(fmul(asfloat(v60), asfloat(v55))); // 00cc4
        if (ex) v60 = asuint(fadd(fmul(asfloat(v60), asfloat(v54)), fneg(asfloat(v65)))); // 00cc8
        if (ex) v64 = asuint(fadd(fmul(asfloat(v59), asfloat(v56)), fneg(asfloat(v64)))); // 00cd0
        if (ex) v59 = asuint(fmul(asfloat(v59), asfloat(v54))); // 00cd8
        if (ex) v65 = asuint(fmul(asfloat(v60), asfloat(v60))); // 00cdc
        if (ex) v58 = asuint(fadd(fmul(asfloat(v58), asfloat(v55)), fneg(asfloat(v59)))); // 00ce0
        if (ex) v65 = asuint(fadd(fmul(asfloat(v64), asfloat(v64)), asfloat(v65))); // 00ce8
        if (ex) v65 = asuint(fadd(fmul(asfloat(v58), asfloat(v58)), asfloat(v65))); // 00cec
        if (ex) v65 = asuint(rsq_(asfloat(v65))); // 00cf0
        if (ex) v59 = asuint(fmul(asfloat(v65), asfloat(v64))); // 00cf4
        if (ex) v60 = asuint(fmul(asfloat(v65), asfloat(v60))); // 00cf8
        if (ex) v58 = asuint(fmul(asfloat(v65), asfloat(v58))); // 00cfc
        ex = ex && (1.0f > asfloat(v53)); // 00d00
        j_00dc0 = j_00dc0 || (!ex); live = !(!ex); // 00d04
    }
    if (live) {
        if (ex) v53 = asuint(fsub(1.0f, asfloat(v53))); // 00d10
        { uint2 w = cbv_at(e_0_840, 56u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); } // 00d18
        s0 = 0x0u; // 00d28
        s1 = 0xc00000u; // 00d2c
        s2 = 0x18500000u; // 00d34
        s3 = 0x0u; // 00d3c
        if (ex) v61 = asuint(fmul(asfloat(s29), asfloat(v49))); // 00d44
        if (ex) v62 = asuint(fmul(asfloat(s29), asfloat(v50))); // 00d48
        if (ex) { float4 t = tex(e_0_2c0).SampleLevel(SAMPLER_00000000_00c00000_18500000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v61 = asuint(t.x); v62 = asuint(t.y); } // 00d4c
        if (ex) v62 = asuint(fadd(fmul(asfloat(v62), 2.0f), -1.0f)); // 00d5c
        if (ex) v61 = asuint(fadd(fmul(asfloat(v61), 2.0f), -1.0f)); // 00d64
        if (ex) v62 = asuint(fmul(asfloat(s28), asfloat(v62))); // 00d6c
        if (ex) v61 = asuint(fmul(asfloat(s28), asfloat(v61))); // 00d70
        if (ex) v63 = asuint(fmul(asfloat(v60), asfloat(v62))); // 00d74
        if (ex) v64 = asuint(fmul(asfloat(v59), asfloat(v62))); // 00d78
        if (ex) v62 = asuint(fmul(asfloat(v58), asfloat(v62))); // 00d7c
        if (ex) v63 = asuint(fadd(fmul(asfloat(v57), asfloat(v61)), asfloat(v63))); // 00d80
        if (ex) v64 = asuint(fadd(fmul(asfloat(v52), asfloat(v61)), asfloat(v64))); // 00d84
        if (ex) v62 = asuint(fadd(fmul(asfloat(v51), asfloat(v61)), asfloat(v62))); // 00d88
        if (ex) v65 = asuint(fadd(fmul(asfloat(v53), asfloat(v63)), asfloat(v25))); // 00d8c
        if (ex) v61 = asuint(fadd(fmul(asfloat(v53), asfloat(v64)), asfloat(v23))); // 00d94
        if (ex) v53 = asuint(fadd(fmul(asfloat(v53), asfloat(v62)), asfloat(v24))); // 00d9c
        if (ex) v63 = asuint(fmul(asfloat(v65), asfloat(v65))); // 00da4
        if (ex) v63 = asuint(fadd(fmul(asfloat(v61), asfloat(v61)), asfloat(v63))); // 00da8
        if (ex) v63 = asuint(fadd(fmul(asfloat(v53), asfloat(v53)), asfloat(v63))); // 00dac
        if (ex) v64 = asuint(rsq_(asfloat(v63))); // 00db0
        if (ex) v63 = asuint(fmul(asfloat(v64), asfloat(v61))); // 00db4
        if (ex) v62 = asuint(fmul(asfloat(v64), asfloat(v65))); // 00db8
        if (ex) v61 = asuint(fmul(asfloat(v64), asfloat(v53))); // 00dbc
    }
    live = live || j_00dc0; j_00dc0 = false; // 00dc0
    if (live) {
        ex = m20; // 00dc0
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v62))); // 00dc4
        if (ex) v11 = asuint(fsub(asfloat(v11), asfloat(v63))); // 00dc8
        if (ex) v30 = asuint(fsub(asfloat(v30), asfloat(v61))); // 00dcc
        vcc = ex && (0x7ffu != v48); // 00dd0
        m0 = ex && (0.019607844f < asfloat(v7)); // 00dd8
        if (ex) v62 = asuint(fadd(fmul(asfloat(v15), asfloat(v32)), asfloat(v62))); // 00de4
        if (ex) v63 = asuint(fadd(fmul(asfloat(v15), asfloat(v11)), asfloat(v63))); // 00de8
        if (ex) v61 = asuint(fadd(fmul(asfloat(v15), asfloat(v30)), asfloat(v61))); // 00dec
        if (ex) v48 = 0x1u | v26; // 00df0
        m0 = m0 && vcc; scc = m0; // 00df4
        if (ex) v11 = asuint(fmul(asfloat(v62), asfloat(v62))); // 00df8
        if (ex) v11 = asuint(fadd(fmul(asfloat(v63), asfloat(v63)), asfloat(v11))); // 00dfc
        if (ex) v11 = asuint(fadd(fmul(asfloat(v61), asfloat(v61)), asfloat(v11))); // 00e00
        if (ex) v30 = asuint(rsq_(asfloat(v11))); // 00e04
        if (ex) v11 = asuint(fmul(asfloat(v63), asfloat(v30))); // 00e08
        if (ex) v32 = asuint(fmul(asfloat(v62), asfloat(v30))); // 00e0c
        if (ex) v30 = asuint(fmul(asfloat(v61), asfloat(v30))); // 00e10
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 00e14
        j_00f38 = j_00f38 || (!ex); live = !(!ex); // 00e18
    }
    if (live) {
        if (ex) v39 = asuint(fadd(fmul(asfloat(v50), 2.0f), -1.0f)); // 00e24
        if (ex) v48 = asuint(fadd(fmul(asfloat(v49), 2.0f), -1.0f)); // 00e2c
        if (ex) v49 = asuint(fmul(asfloat(v39), asfloat(v60))); // 00e34
        if (ex) v50 = asuint(fmul(asfloat(v39), asfloat(v39))); // 00e38
        if (ex) v53 = asuint(fmul(asfloat(v39), asfloat(v59))); // 00e3c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v58))); // 00e40
        if (ex) v49 = asuint(fadd(fmul(asfloat(v48), asfloat(v57)), asfloat(v49))); // 00e44
        if (ex) v50 = asuint(fadd(fmul(asfloat(v48), asfloat(v48)), asfloat(v50))); // 00e48
        if (ex) v53 = asuint(fadd(fmul(asfloat(v48), asfloat(v52)), asfloat(v53))); // 00e4c
        if (ex) v39 = asuint(fadd(fmul(asfloat(v48), asfloat(v51)), asfloat(v39))); // 00e50
        if (ex) v52 = asuint(fmul(asfloat(v49), asfloat(v49))); // 00e54
        if (ex) v50 = asuint(sqrt_(asfloat(v50))); // 00e58
        { uint2 w = cbv_at(e_0_840, 64u); s10 = view_dword(w, 0u); } // 00e60
        { uint2 w = cbv_at(e_0_840, 80u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 00e68
        if (ex) v52 = asuint(fadd(fmul(asfloat(v53), asfloat(v53)), asfloat(v52))); // 00e70
        if (ex) v52 = asuint(fadd(fmul(asfloat(v39), asfloat(v39)), asfloat(v52))); // 00e74
        if (ex) v48 = asuint(saturate(fmul(asfloat(v50), asfloat(s0)))); // 00e7c
        if (ex) v50 = asuint(rsq_(asfloat(v52))); // 00e84
        if (ex) v48 = asuint(log2_(asfloat(v48))); // 00e88
        if (ex) v49 = asuint(fadd(fmul(asfloat(v49), fneg(asfloat(v50))), fneg(asfloat(v55)))); // 00e8c
        if (ex) v51 = asuint(fadd(fmul(asfloat(v53), fneg(asfloat(v50))), fneg(asfloat(v54)))); // 00e94
        if (ex) v39 = asuint(fadd(fmul(asfloat(v39), fneg(asfloat(v50))), fneg(asfloat(v56)))); // 00e9c
        if (ex) v48 = asuint(fmul(asfloat(s2), asfloat(v48))); // 00ea4
        if (ex) v49 = asuint(fadd(fmul(asfloat(s1), asfloat(v49)), asfloat(v55))); // 00ea8
        if (ex) v50 = asuint(fadd(fmul(asfloat(s1), asfloat(v51)), asfloat(v54))); // 00eb0
        if (ex) v39 = asuint(fadd(fmul(asfloat(s1), asfloat(v39)), asfloat(v56))); // 00eb8
        if (ex) v48 = asuint(exp2_(asfloat(v48))); // 00ec0
        if (ex) v51 = asuint(fsub(asfloat(v55), asfloat(v49))); // 00ec4
        if (ex) v52 = asuint(fsub(asfloat(v54), asfloat(v50))); // 00ec8
        if (ex) v49 = asuint(fadd(fmul(asfloat(v51), asfloat(v48)), asfloat(v49))); // 00ecc
        if (ex) v51 = asuint(fsub(asfloat(v56), asfloat(v39))); // 00ed0
        if (ex) v50 = asuint(fadd(fmul(asfloat(v52), asfloat(v48)), asfloat(v50))); // 00ed4
        if (ex) v52 = asuint(fmul(asfloat(v49), asfloat(v49))); // 00ed8
        if (ex) v39 = asuint(fadd(fmul(asfloat(v51), asfloat(v48)), asfloat(v39))); // 00edc
        if (ex) v52 = asuint(fadd(fmul(asfloat(v50), asfloat(v50)), asfloat(v52))); // 00ee0
        if (ex) v52 = asuint(fadd(fmul(asfloat(v39), asfloat(v39)), asfloat(v52))); // 00ee4
        if (ex) v48 = asuint(rsq_(asfloat(v52))); // 00ee8
        if (ex) v49 = asuint(fadd(fmul(asfloat(v49), asfloat(v48)), fneg(asfloat(v25)))); // 00eec
        if (ex) v50 = asuint(fadd(fmul(asfloat(v50), asfloat(v48)), fneg(asfloat(v23)))); // 00ef4
        if (ex) v39 = asuint(fadd(fmul(asfloat(v39), asfloat(v48)), fneg(asfloat(v24)))); // 00efc
        if (ex) v25 = asuint(fadd(fmul(asfloat(v7), asfloat(v49)), asfloat(v25))); // 00f04
        if (ex) v23 = asuint(fadd(fmul(asfloat(v7), asfloat(v50)), asfloat(v23))); // 00f08
        if (ex) v24 = asuint(fadd(fmul(asfloat(v7), asfloat(v39)), asfloat(v24))); // 00f0c
        if (ex) v39 = s10; // 00f10
        if (ex) v48 = asuint(fmul(asfloat(v25), asfloat(v25))); // 00f14
        if (ex) v48 = asuint(fadd(fmul(asfloat(v23), asfloat(v23)), asfloat(v48))); // 00f18
        if (ex) v48 = asuint(fadd(fmul(asfloat(v24), asfloat(v24)), asfloat(v48))); // 00f1c
        if (ex) v7 = asuint(rsq_(asfloat(v48))); // 00f20
        if (ex) v48 = 0x805u | v26; // 00f24
        if (ex) v23 = asuint(fmul(asfloat(v7), asfloat(v23))); // 00f2c
        if (ex) v25 = asuint(fmul(asfloat(v7), asfloat(v25))); // 00f30
        if (ex) v24 = asuint(fmul(asfloat(v7), asfloat(v24))); // 00f34
    }
    live = live || j_00f38; j_00f38 = false; // 00f38
    if (live) {
        ex = m8; // 00f38
        if (ex) v26 = v48; // 00f3c
        if (ex) v55 = v15; // 00f40
        if (ex) v48 = 0x0u; // 00f44
    }
    live = live || j_00f48; j_00f48 = false; // 00f48
    if (live) {
        ex = m18; // 00f48
        if (ex) v7 = 0x0u; // 00f4c
    }
    live = live || j_00f50; j_00f50 = false; // 00f50
    if (live) {
        ex = m16 && !ex; scc = ex; // 00f50
        j_01000 = j_01000 || (!ex); live = !(!ex); // 00f54
    }
    if (live) {
        if (ex) v37 = asuint(fmul(255.0f, asfloat(v51))); // 00f5c
        vcc = ex && (0x0u != v8); // 00f64
        if (ex) v26 = 0x10u | v26; // 00f68
        m0 = ex; // 00f6c
        if (ex) v37 = uint(asfloat(v37)); // 00f70
        if (ex) v48 = vcc ? v15 : 0x0u; // 00f74
        if (ex) v49 = (v37 & 0x80u) | v8; // 00f78
        if (ex) v37 = 0x0u; // 00f84
        ex = ex && (0x0u != v49); // 00f88
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v7))); // 00f8c
        if (ex) v7 = uint(asfloat(v7)); // 00f94
        if (ex) v37 = bfe_u32(v7, 0x6u, 0x1u); // 00f98
        ex = m0; // 00fa0
        if (ex) v55 = 0x0u; // 00fa4
        { bool t = vcc; m0 = ex; ex = ex && t; scc = ex; } // 00fa8
        j_00ff4 = j_00ff4 || (!ex); live = !(!ex); // 00fac
    }
    if (live) {
        if (ex) v7 = asuint(fsub(asfloat(v32), asfloat(v25))); // 00fb0
        if (ex) v11 = asuint(fsub(asfloat(v11), asfloat(v23))); // 00fb4
        if (ex) v30 = asuint(fsub(asfloat(v30), asfloat(v24))); // 00fb8
        if (ex) v55 = v15; // 00fbc
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v48)), asfloat(v25))); // 00fc0
        if (ex) v11 = asuint(fadd(fmul(asfloat(v11), asfloat(v48)), asfloat(v23))); // 00fc8
        if (ex) v30 = asuint(fadd(fmul(asfloat(v30), asfloat(v48)), asfloat(v24))); // 00fd0
        if (ex) v32 = asuint(fmul(asfloat(v7), asfloat(v7))); // 00fd8
        if (ex) v32 = asuint(fadd(fmul(asfloat(v11), asfloat(v11)), asfloat(v32))); // 00fdc
        if (ex) v32 = asuint(fadd(fmul(asfloat(v30), asfloat(v30)), asfloat(v32))); // 00fe0
        if (ex) v48 = asuint(rsq_(asfloat(v32))); // 00fe4
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v48))); // 00fe8
        if (ex) v32 = asuint(fmul(asfloat(v7), asfloat(v48))); // 00fec
        if (ex) v30 = asuint(fmul(asfloat(v30), asfloat(v48))); // 00ff0
    }
    live = live || j_00ff4; j_00ff4 = false; // 00ff4
    if (live) {
        ex = m0; // 00ff4
        if (ex) v48 = 0x0u; // 00ff8
        if (ex) v7 = v54; // 00ffc
    }
    live = live || j_01000; j_01000 = false; // 01000
    if (live) {
        ex = m16; // 01000
        if (ex) v8 = (v26 & 0x400u) | v8; // 01004
        m0 = ex && (0x0u != v37); // 01010
        vcc = ex && (0x0u != v8); // 01018
        m0 = vcc && m0; scc = m0; // 0101c
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 01020
        j_0105c = j_0105c || (!ex); live = !(!ex); // 01024
    }
    if (live) {
        if (ex) v8 = asuint(fsub(asfloat(v32), asfloat(v25))); // 01028
        if (ex) v11 = asuint(fsub(asfloat(v11), asfloat(v23))); // 0102c
        if (ex) v25 = asuint(fadd(fmul(asfloat(v8), asfloat(v55)), asfloat(v25))); // 01030
        if (ex) v8 = asuint(fsub(asfloat(v30), asfloat(v24))); // 01034
        if (ex) v23 = asuint(fadd(fmul(asfloat(v11), asfloat(v55)), asfloat(v23))); // 01038
        if (ex) v11 = asuint(fmul(asfloat(v25), asfloat(v25))); // 0103c
        if (ex) v24 = asuint(fadd(fmul(asfloat(v8), asfloat(v55)), asfloat(v24))); // 01040
        if (ex) v11 = asuint(fadd(fmul(asfloat(v23), asfloat(v23)), asfloat(v11))); // 01044
        if (ex) v11 = asuint(fadd(fmul(asfloat(v24), asfloat(v24)), asfloat(v11))); // 01048
        if (ex) v8 = asuint(rsq_(asfloat(v11))); // 0104c
        if (ex) v23 = asuint(fmul(asfloat(v23), asfloat(v8))); // 01050
        if (ex) v25 = asuint(fmul(asfloat(v25), asfloat(v8))); // 01054
        if (ex) v24 = asuint(fmul(asfloat(v24), asfloat(v8))); // 01058
    }
    live = live || j_0105c; j_0105c = false; // 0105c
    if (live) {
        ex = m26; // 0105c
        if (ex) v52 = v7; // 01064
    }
    live = live || j_01068; j_01068 = false; // 01068
    if (live) {
        ex = m24; // 01068
        if (ex) v37 = 0x7u & v31; // 0106c
        m60 = ex; // 01070
        ex = ex && (0x7u == v37); // 01074
        if (ex) v8 = 0x0u; // 01078
        if (ex) v7 = 0x0u; // 0107c
        if (ex) v9 = v8; // 01080
        if (ex) v10 = v8; // 01084
        if (ex) v15 = v8; // 01088
        if (ex) v11 = v8; // 0108c
        ex = m60 && !ex; scc = ex; // 01090
        j_08918 = j_08918 || (!ex); live = !(!ex); // 01094
    }
    if (live) {
        if (ex) v7 = 0x490u & v26; // 01098
        m62 = ex; // 010a0
        ex = ex && (0x0u == v7); // 010a4
        j_04d08 = j_04d08 || (!ex); live = !(!ex); // 010a8
    }
    if (live) {
        m64 = ex; // 010b4
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 010bc
        if (ex) v8 = asuint(fmul(asfloat(s1), asfloat(v25))); // 010c8
        if (ex) v7 = asuint(fadd(fmul(asfloat(v23), fneg(asfloat(s0))), fneg(asfloat(v8)))); // 010cc
        if (ex) v8 = 0x0u; // 010d4
        if (ex) v7 = asuint(fadd(fmul(asfloat(s2), fneg(asfloat(v24))), asfloat(v7))); // 010d8
        if (ex) v32 = v8; // 010e0
        if (ex) v30 = v8; // 010e4
        if (ex) v15 = v8; // 010e8
        if (ex) v11 = v8; // 010ec
        if (ex) v49 = asuint(fadd(0.01f, asfloat(v7))); // 010f0
        if (ex) v7 = 0x0u; // 010f8
        ex = ex && (!(0.0f > asfloat(v49))); // 010fc
        j_04d04 = j_04d04 || (!ex); live = !(!ex); // 01100
    }
    if (live) {
        if (ex) v7 = v26 >> (0x6u & 31u); // 0110c
        vcc = ex && (0.0f == asfloat(v39)); // 01128
        if (ex) v7 = 0x1u & v7; // 0112c
        if (ex) v11 = 0x3f800000u; // 01130
        m0 = ex && (0x1u == v7); // 01138
        vcc = vcc && m0; scc = vcc; // 01140
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v36, v5), 0)); v7 = asuint(t.x); } // 01148
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s2 = view_dword(w, 0u); } // 01154
        { uint2 w = cbv_at(e_1_120, 280u); s28 = view_dword(w, 0u); } // 0115c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 01168
        s3 = s28 >> (0x1u & 31u); scc = s3 != 0u; // 01174
        s3 = 0x1u & s3; scc = s3 != 0u; // 01178
        scc = s3 == 0x1u; // 0117c
        m66 = scc ? ex : false; // 01180
        if (ex) v7 = asuint(fsub(asfloat(s91), asfloat(v7))); // 01188
        if (ex) v7 = asuint(rcp_(asfloat(v7))); // 0118c
        if (ex) v7 = asuint(fmul(asfloat(s2), asfloat(v7))); // 01190
        if (ex) v39 = vcc ? v7 : v9; // 01194
        vcc = ex && !m58; scc = vcc; // 01198
        if (ex) v7 = asuint(fadd(fmul(asfloat(v41), asfloat(v39)), asfloat(s20))); // 0119c
        if (ex) v8 = asuint(fadd(fmul(asfloat(v43), asfloat(v39)), asfloat(s21))); // 011a4
        if (ex) v15 = asuint(fadd(fmul(asfloat(v40), asfloat(v39)), asfloat(s22))); // 011ac
        if (ex) v54 = asuint(fadd(0.0f, asfloat(v7))); // 011b4
        if (ex) v55 = asuint(fadd(0.0f, asfloat(v8))); // 011b8
        if (ex) v56 = asuint(fadd(0.0f, asfloat(v15))); // 011bc
        j_012f4 = j_012f4 || (!vcc); live = !(!vcc); // 011c0
    }
    if (live) {
        if (ex) v49 = 0x0u; // 011d4
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 011dc
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 011e4
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 011ec
        if (ex) v7 = asuint(fmul(asfloat(s8), asfloat(v54))); // 011f8
        if (ex) v11 = asuint(fmul(asfloat(s12), asfloat(v54))); // 011fc
        if (ex) v15 = asuint(fmul(asfloat(s0), asfloat(v54))); // 01200
        if (ex) v7 = asuint(fadd(fmul(asfloat(s9), asfloat(v55)), asfloat(v7))); // 01204
        if (ex) v11 = asuint(fadd(fmul(asfloat(s13), asfloat(v55)), asfloat(v11))); // 01208
        if (ex) v15 = asuint(fadd(fmul(asfloat(s1), asfloat(v55)), asfloat(v15))); // 0120c
        if (ex) v7 = asuint(fadd(fmul(asfloat(s10), asfloat(v56)), asfloat(v7))); // 01210
        if (ex) v11 = asuint(fadd(fmul(asfloat(s14), asfloat(v56)), asfloat(v11))); // 01214
        if (ex) v15 = asuint(fadd(fmul(asfloat(s2), asfloat(v56)), asfloat(v15))); // 01218
        if (ex) v8 = asuint(fadd(asfloat(s11), asfloat(v7))); // 0121c
        if (ex) v11 = asuint(fadd(asfloat(s15), asfloat(v11))); // 01220
        if (ex) v7 = asuint(fadd(asfloat(s3), asfloat(v15))); // 01224
        if (ex) v15 = 0x3f800000u; // 01228
        if (ex) v50 = asuint(fadd(fmul(asfloat(v8), 2.0f), -1.0f)); // 0122c
        if (ex) v51 = asuint(fadd(fmul(asfloat(v11), 2.0f), -1.0f)); // 01234
        m0 = ex && (!(abs(asfloat(v50)) > 1.0f)); // 01240
        m2 = ex && (!(abs(asfloat(v51)) > 1.0f)); // 01248
        if (ex) v30 = 0x7fffffffu & v50; // 01250
        if (ex) v32 = 0x7fffffffu & v51; // 01258
        if (ex) v50 = v49; // 01260
        if (ex) v51 = v49; // 01264
        m0 = m0 && m2; scc = m0; // 01268
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 0126c
        j_012c0 = j_012c0 || (!ex); live = !(!ex); // 01270
    }
    if (live) {
        if (ex) v15 = 0x3f800000u; // 0127c
        s0 = 0x92u; // 01280
        s1 = 0xc00000u; // 01284
        s2 = 0x14500000u; // 0128c
        s3 = 0x0u; // 01294
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v8), asfloat(v11)), asfloat(v15)); v49 = asuint(t.x); v50 = asuint(t.y); v51 = asuint(t.z); } // 0129c
        if (ex) v8 = asuint(vmax(asfloat(v30), asfloat(v32))); // 012a8
        if (ex) v8 = asuint(fadd(-0.9f, asfloat(v8))); // 012ac
        if (ex) v15 = asuint(saturate(fmul(10.0f, asfloat(v8)))); // 012b4
    }
    live = live || j_012c0; j_012c0 = false; // 012c0
    if (live) {
        ex = m18; // 012c0
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v50)), fneg(asfloat(v49)))); // 012c8
        if (ex) v8 = asuint(vmax(0.0f, asfloat(v7))); // 012d0
        if (ex) v7 = asuint(vmin(asfloat(v51), asfloat(v8))); // 012d4
        if (ex) v7 = asuint(fmul(-1.442695f, asfloat(v7))); // 012d8
        if (ex) v7 = asuint(exp2_(asfloat(v7))); // 012e0
        if (ex) v11 = asuint(saturate(fadd(asfloat(s17), asfloat(v7)))); // 012e4
        if (ex) v8 = asuint(fsub(asfloat(s16), asfloat(v11))); // 012ec
        if (ex) v11 = asuint(fadd(fmul(asfloat(v15), asfloat(v8)), asfloat(v11))); // 012f0
    }
    live = live || j_012f4; j_012f4 = false; // 012f4
    if (live) {
        if (ex) v7 = uint(int(asfloat(v38))); // 012fc
        if (ex) v53 = uint(int(asfloat(v6))); // 01300
        if (ex) v8 = 0x0u; // 01304
        if (ex) v57 = asuint(fmul(asfloat(v47), asfloat(v39))); // 01310
        if (ex) v50 = 0x3fu & v7; // 01314
        if (ex) v49 = 0x3fu & v53; // 01318
        s51 = s28 & 0x2u; scc = s51 != 0u; // 0131c
        vcc = ex && (0x0u == v37); // 01320
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v39))); // 01324
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v50, v49, v8), 0)); v15 = asuint(t.x); } // 0132c
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 0133c
        if (ex) v30 = asuint(float(s8 & 0xffu)); // 01340
        { uint2 w = cbv_at(e_1_e0, 136u); s68 = view_dword(w, 0u); s69 = view_dword(w, 1u); } // 01344
        { uint2 w = cbv_at(e_1_e0, 336u); s52 = view_dword(w, 0u); s53 = view_dword(w, 1u); s54 = view_dword(w, 2u); s55 = view_dword(w, 3u); } // 0134c
        { uint2 w = cbv_at(e_1_e0, 452u); s0 = view_dword(w, 0u); } // 01354
        if (ex) v51 = asuint(fmul(0.25f, asfloat(s55))); // 01360
        scc = s0 != 0x0u; // 0136c
        m0 = ex && (0.0f < asfloat(v52)); // 01370
        m84 = scc ? ex : false; // 01378
        scc = s68 != 0x0u; // 0137c
        s53 = v51; // v_readfirstlane: this lane (made from scalars) // 01380
        m70 = scc ? ex : false; // 01384
        m2 = vcc && m0; scc = m2; // 01388
        if (ex) v15 = asuint(fadd(fmul(0.618034f, asfloat(v30)), asfloat(v15))); // 01390
        if (ex) v30 = asuint(fmul(0.618034f, asfloat(v30))); // 01398
        if (ex) v38 = asuint(fract_(asfloat(v15))); // 013a0
        s55 = v30; // v_readfirstlane: this lane (made from scalars) // 013a4
        if (ex) v15 = asuint(fadd(asfloat(v38), asfloat(v38))); // 013a8
        if (ex) v15 = asuint(fmul(3.1415927f, asfloat(v15))); // 013ac
        if (ex) v32 = asuint(fmul(0.15915494f, asfloat(v15))); // 013b4
        if (ex) v32 = asuint(trunc_(asfloat(v32))); // 013b8
        if (ex) v15 = asuint(fadd(fmul(asfloat(v15), 0.15915494f), fneg(asfloat(v32)))); // 013bc
        if (ex) v32 = asuint(fmul(asfloat(v45), asfloat(v39))); // 013c4
        if (ex) v47 = asuint(sin_turns(asfloat(v15))); // 013c8
        if (ex) v51 = asuint(cos_turns(asfloat(v15))); // 013cc
        if (ex) v15 = v8; // 013d0
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 013d4
        j_0142c = j_0142c || (!ex); live = !(!ex); // 013d8
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v42 * STRIDE_0_260 + 12u); v8 = view_dword(w, 0u); } // 013f0
        if (ex) v8 = v8 >> (0x10u & 31u); // 013fc
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v8 * STRIDE_0_60 + 24u); v8 = view_dword(w, 0u); } // 01400
        if (ex) v30 = 0x300000u & v8; // 0140c
        if (ex) v15 = bfe_u32(v8, 0x14u, 0x1u); // 01414
        vcc = ex && (0x200000u == v30); // 0141c
        if (ex) v8 = vcc ? 0x1u : 0x0u; // 01424
    }
    live = live || j_0142c; j_0142c = false; // 0142c
    if (live) {
        ex = m2; // 0142c
        m2 = ex && (0x0u != v15); // 01438
        if (ex) v30 = 0x3f800000u; // 01440
        if (ex) v42 = 0x0u; // 01444
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 0144c
        scc = s8 != 0x0u; // 01458
        j_02c38 = j_02c38 || (!scc); live = !(!scc); // 0145c
    }
    if (live) {
        if (ex) v15 = asuint(fmul(asfloat(v25), asfloat(v43))); // 01468
        if (ex) v30 = asuint(vmin(abs(asfloat(v48)), asfloat(s90))); // 0146c
        vcc = ex && (0x6u != v44); // 01474
        if (ex) v15 = asuint(fadd(fmul(asfloat(v23), fneg(asfloat(v41))), fneg(asfloat(v15)))); // 01478
        if (ex) v30 = asuint(fmul(0.5f, asfloat(v30))); // 01480
        if (ex) v15 = asuint(fadd(fmul(asfloat(v40), fneg(asfloat(v24))), asfloat(v15))); // 01484
        if (ex) v40 = asuint(fmul(asfloat(s89), -0.5f)); // 0148c
        if (ex) v30 = vcc ? v30 : 0x0u; // 01494
        vcc = ex && m84; scc = vcc; // 01498
        if (ex) v15 = asuint(fmul(asfloat(v48), asfloat(v15))); // 0149c
        { uint2 w = cbv_at(e_1_e0, 80u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); } // 014a4
        { uint2 w = cbv_at(e_1_e0, 144u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 014ac
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 014b8
        if (ex) v15 = asuint(med3_f32(asfloat(v15), asfloat(v40), asfloat(s90))); // 014c0
        if (ex) v40 = asuint(fmul(asfloat(s75), asfloat(v38))); // 014c8
        m14 = ex && (0x0u != v8); // 014cc
        if (ex) v41 = asuint(fadd(fmul(1.5f, abs(asfloat(v15))), asfloat(v30))); // 014d4
        if (ex) v30 = asuint(fadd(fmul(asfloat(s54), asfloat(s33)), asfloat(v40))); // 014e0
        if (ex) v44 = asuint(fadd(fmul(asfloat(s54), asfloat(s34)), asfloat(v40))); // 014e8
        if (ex) v8 = asuint(fadd(fmul(asfloat(s54), asfloat(s32)), asfloat(v40))); // 014f0
        if (ex) v40 = asuint(fadd(fmul(asfloat(s8), asfloat(v46)), asfloat(s16))); // 014fc
        if (ex) v42 = asuint(fadd(fmul(asfloat(s9), asfloat(v57)), asfloat(s17))); // 01504
        if (ex) v45 = s32; // 0150c
        if (ex) v43 = asuint(fadd(fmul(asfloat(s10), asfloat(v32)), asfloat(s18))); // 01510
        if (ex) v15 = asuint(fsub(0.5f, asfloat(v8))); // 01518
        if (ex) v30 = asuint(fsub(0.5f, asfloat(v30))); // 0151c
        if (ex) v44 = asuint(fsub(0.5f, asfloat(v44))); // 01520
        if (ex) v8 = asuint(vmax(abs(asfloat(v40)), abs(asfloat(v42)))); // 01524
        j_01550 = j_01550 || (!vcc); live = !(!vcc); // 0152c
    }
    if (live) {
        if (ex) v48 = asuint(fadd(-0.5f, asfloat(v43))); // 01530
        if (ex) v48 = asuint(fadd(-0.4f, abs(asfloat(v48)))); // 01534
        if (ex) v48 = asuint(vmax(0.0f, asfloat(v48))); // 01540
        if (ex) v48 = asuint(fmul(5.0000005f, asfloat(v48))); // 01544
        if (ex) v8 = asuint(vmax(asfloat(v48), asfloat(v8))); // 0154c
    }
    live = live || j_01550; j_01550 = false; // 01550
    if (live) {
        if (ex) v61 = 0x8u; // 01550
        m12 = ex; // 01554
        ex = ex && (asfloat(v8) < asfloat(v15)); // 01558
        j_015d4 = j_015d4 || (!ex); live = !(!ex); // 0155c
    }
    if (live) {
        if (ex) v15 = 0xffffffffu; // 01568
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 01570
        scc = s8 != 0x3f800000u; // 0157c
        j_015c8 = j_015c8 || (!scc); live = !(!scc); // 01580
    }
    if (live) {
        if (ex) v15 = uint(asfloat(s76)); // 01584
        if (ex) v15 = v15 * v53; // 01590
        if (ex) v15 = v15 + v7; // 01598
        if (ex) v48 = v15 >> (0x5u & 31u); // 0159c
        if (ex) v15 = 0x1u << (v15 & 31u); // 015a0
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v48 * STRIDE_0_220 + 0u); v48 = view_dword(w, 0u); } // 015ac
        if (ex) v15 = v15 & v48; // 015b8
        vcc = ex && (0x0u != v15); // 015bc
        if (ex) v15 = vcc ? 0xffffffffu : 0x0u; // 015c0
    }
    live = live || j_015c8; j_015c8 = false; // 015c8
    if (live) {
        vcc = ex && (0xffffffffu == v15); // 015c8
        if (ex) v61 = vcc ? 0x9u : 0x8u; // 015cc
    }
    live = live || j_015d4; j_015d4 = false; // 015d4
    if (live) {
        ex = m12; // 015d4
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 015d8
        { uint2 w = cbv_at(e_1_e0, 208u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); s28 = view_dword(w, 4u); s29 = view_dword(w, 5u); s30 = view_dword(w, 6u); s31 = view_dword(w, 7u); s32 = view_dword(w, 8u); s33 = view_dword(w, 9u); s34 = view_dword(w, 10u); s35 = view_dword(w, 11u); s36 = view_dword(w, 12u); s37 = view_dword(w, 13u); s38 = view_dword(w, 14u); s39 = view_dword(w, 15u); } // 015e4
        vcc = ex && m84; scc = vcc; // 015ec
        if (ex) v48 = asuint(fadd(fmul(asfloat(v46), asfloat(s20)), asfloat(s28))); // 015f4
        if (ex) v52 = asuint(fadd(fmul(asfloat(v57), asfloat(s21)), asfloat(s29))); // 015fc
        if (ex) v58 = asuint(fadd(fmul(asfloat(v32), asfloat(s22)), asfloat(s30))); // 01604
        if (ex) v15 = asuint(vmax(abs(asfloat(v48)), abs(asfloat(v52)))); // 0160c
        j_01638 = j_01638 || (!vcc); live = !(!vcc); // 01614
    }
    if (live) {
        if (ex) v59 = asuint(fadd(-0.5f, asfloat(v58))); // 01618
        if (ex) v59 = asuint(fadd(-0.4f, abs(asfloat(v59)))); // 0161c
        if (ex) v59 = asuint(vmax(0.0f, asfloat(v59))); // 01628
        if (ex) v59 = asuint(fmul(5.0000005f, asfloat(v59))); // 0162c
        if (ex) v15 = asuint(vmax(asfloat(v59), asfloat(v15))); // 01634
    }
    live = live || j_01638; j_01638 = false; // 01638
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 01638
        { uint2 w = cbv_at(e_1_e0, 208u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); s36 = view_dword(w, 8u); s37 = view_dword(w, 9u); s38 = view_dword(w, 10u); s39 = view_dword(w, 11u); s40 = view_dword(w, 12u); s41 = view_dword(w, 13u); s42 = view_dword(w, 14u); s43 = view_dword(w, 15u); } // 01644
        if (ex) v62 = 0x2u | v61; // 0164c
        vcc = ex && (asfloat(v15) < asfloat(v30)); // 01650
        if (ex) v63 = vcc ? v62 : v61; // 01654
        vcc = ex && m84; scc = vcc; // 01658
        if (ex) v59 = asuint(fadd(fmul(asfloat(v46), asfloat(s24)), asfloat(s36))); // 01660
        if (ex) v60 = asuint(fadd(fmul(asfloat(v57), asfloat(s25)), asfloat(s37))); // 01668
        if (ex) v61 = asuint(fadd(fmul(asfloat(v32), asfloat(s26)), asfloat(s38))); // 01670
        if (ex) v30 = asuint(vmax(abs(asfloat(v59)), abs(asfloat(v60)))); // 01678
        j_016a4 = j_016a4 || (!vcc); live = !(!vcc); // 01680
    }
    if (live) {
        if (ex) v62 = asuint(fadd(-0.5f, asfloat(v61))); // 01684
        if (ex) v62 = asuint(fadd(-0.4f, abs(asfloat(v62)))); // 01688
        if (ex) v62 = asuint(vmax(0.0f, asfloat(v62))); // 01694
        if (ex) v62 = asuint(fmul(5.0000005f, asfloat(v62))); // 01698
        if (ex) v30 = asuint(vmax(asfloat(v62), asfloat(v30))); // 016a0
    }
    live = live || j_016a4; j_016a4 = false; // 016a4
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 016a4
        { uint2 w = cbv_at(e_1_e0, 208u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 016ac
        if (ex) v64 = 0x4u | v63; // 016b4
        m8 = ex && (asfloat(v30) < asfloat(v44)); // 016b8
        vcc = ex && m84; scc = vcc; // 016c0
        if (ex) v44 = m8 ? v64 : v63; // 016c4
        if (ex) v62 = s46; // 016d0
        if (ex) v46 = asuint(fadd(fmul(asfloat(v46), asfloat(s28)), asfloat(s44))); // 016d4
        if (ex) v57 = asuint(fadd(fmul(asfloat(v57), asfloat(s29)), asfloat(s45))); // 016dc
        if (ex) v62 = asuint(fadd(fmul(asfloat(s30), asfloat(v32)), asfloat(v62))); // 016e4
        if (ex) v32 = asuint(vmax(abs(asfloat(v46)), abs(asfloat(v57)))); // 016e8
        j_01714 = j_01714 || (!vcc); live = !(!vcc); // 016f0
    }
    if (live) {
        if (ex) v63 = asuint(fadd(-0.5f, asfloat(v62))); // 016f4
        if (ex) v63 = asuint(fadd(-0.4f, abs(asfloat(v63)))); // 016f8
        if (ex) v63 = asuint(vmax(0.0f, asfloat(v63))); // 01704
        if (ex) v63 = asuint(fmul(5.0000005f, asfloat(v63))); // 01708
        if (ex) v32 = asuint(vmax(asfloat(v63), asfloat(v32))); // 01710
    }
    live = live || j_01714; j_01714 = false; // 01714
    if (live) {
        if (ex) v64 = firstbitlow(v44); // 01724
        if (ex) v65 = asuint(fadd(-35.0f, asfloat(v39))); // 01730
        if (ex) v69 = asuint(rcp_(asfloat(s52))); // 01738
        if (ex) v44 = 0x9u + v64; // 0173c
        m12 = ex && (0x2u == v64); // 01740
        if (ex) v65 = asuint(saturate(fmul(-0.05f, asfloat(v65)))); // 01748
        if (ex) v68 = asuint(float(int(v64))); // 01754
        vcc = ex && (0x3u == v64); // 01758
        if (ex) v65 = asuint(fadd(asfloat(v65), asfloat(v65))); // 0175c
        if (ex) v65 = asuint(fadd(fmul(asfloat(v68), asfloat(v65)), 1.0f)); // 01760
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 0176c
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v44 * 16u + 8u); v44 = view_dword(w, 0u); } // 01774
        { uint2 w = cbv_at(e_1_120, 292u); s31 = view_dword(w, 0u); } // 01780
        { uint2 w = cbv_at(e_1_e0, 272u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 01788
        { uint2 w = cbv_at(e_1_e0, 304u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 01790
        m10 = ex && (0x1u == v64); // 0179c
        if (ex) v40 = m10 ? v48 : v40; // 017a4
        if (ex) v58 = m10 ? v58 : v43; // 017ac
        if (ex) v42 = m10 ? v52 : v42; // 017b4
        if (ex) v48 = asuint(rcp_(asfloat(v65))); // 017bc
        if (ex) v40 = m12 ? v59 : v40; // 017c0
        if (ex) v58 = m12 ? v61 : v58; // 017c8
        if (ex) v42 = m12 ? v60 : v42; // 017d0
        if (ex) v59 = asuint(fadd(0.5f, asfloat(v68))); // 017d8
        if (ex) v63 = asuint(fmul(asfloat(s29), asfloat(v25))); // 017dc
        if (ex) v61 = vcc ? v46 : v40; // 017e0
        if (ex) v58 = vcc ? v62 : v58; // 017e4
        if (ex) v42 = vcc ? v57 : v42; // 017e8
        if (ex) v66 = s21; // 017f0
        if (ex) v63 = asuint(fadd(fmul(asfloat(s28), asfloat(v23)), asfloat(v63))); // 017f4
        if (ex) v67 = s17; // 017f8
        if (ex) v70 = s25; // 017fc
        if (ex) v40 = asuint(fmul(0.25f, asfloat(v59))); // 01800
        if (ex) v66 = m10 ? v66 : s20; // 01808
        if (ex) v63 = asuint(fadd(fmul(asfloat(s30), asfloat(v24)), asfloat(v63))); // 01810
        if (ex) v67 = m10 ? v67 : s16; // 01814
        if (ex) v70 = m10 ? v70 : s24; // 0181c
        if (ex) v57 = asuint(fmul(asfloat(v41), asfloat(v48))); // 01824
        if (ex) v66 = m12 ? s22 : v66; // 01828
        if (ex) v71 = asuint(saturate(fadd(asfloat(v63), 1.0f))); // 01830
        if (ex) v67 = m12 ? s18 : v67; // 01838
        if (ex) v52 = m12 ? s26 : v70; // 01840
        m8 = ex && (0.0f < asfloat(v63)); // 01848
        if (ex) v65 = vcc ? s23 : v66; // 01850
        if (ex) v66 = asuint(fmul(asfloat(v71), asfloat(v69))); // 01858
        if (ex) v43 = vcc ? s19 : v67; // 0185c
        if (ex) v52 = vcc ? s27 : v52; // 01864
        m16 = ex && (0x0u == v64); // 0186c
        scc = s31 != 0x0u; // 01874
        if (ex) v40 = asuint(fadd(fmul(0.25f, asfloat(v42)), asfloat(v40))); // 01878
        if (ex) v60 = asuint(fadd(fmul(asfloat(v65), asfloat(v66)), asfloat(v43))); // 01880
        if (ex) v41 = asuint(fadd(0.5f, asfloat(v61))); // 01888
        m40 = scc ? ex : false; // 0188c
        m14 = m14 && m8; scc = m14; // 01890
        if (ex) v46 = asuint(vmin(asfloat(v60), asfloat(v52))); // 01894
        if (ex) v52 = v43; // 01898
        m14 = m16 && m14; scc = m14; // 0189c
        if (ex) v48 = asuint(fmul(asfloat(v38), asfloat(v46))); // 018a0
        if (ex) v42 = asuint(fadd(fmul(fneg(asfloat(v57)), asfloat(v44)), asfloat(v58))); // 018a8
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 018b0
        if (ex) v52 = asuint(fsub(1.0f, abs(asfloat(v63)))); // 018b4
        if (ex) v52 = asuint(fadd(fmul(7.0f, asfloat(v52)), 2.0f)); // 018bc
        if (ex) v48 = asuint(fadd(fmul(asfloat(v46), asfloat(v52)), asfloat(v48))); // 018c8
        if (ex) v52 = asuint(fmul(asfloat(v43), asfloat(v52))); // 018cc
        ex = m14; // 018d0
        if (ex) v46 = asuint(fadd(asfloat(v52), asfloat(v48))); // 018e4
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v11))); // 018e8
        if (ex) v42 = asuint(fsub(asfloat(v42), asfloat(v46))); // 018ec
        if (ex) v46 = asuint(saturate(fmul(1.3333334f, asfloat(v48)))); // 018f0
        { uint2 w = cbv_at(e_0_860, 1852u); s42 = view_dword(w, 0u); } // 01900
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 01908
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 01910
        s14 = s42 & 0x3u; scc = s14 != 0u; // 0191c
        if (ex) v48 = asuint(fsub(asfloat(v56), asfloat(s18))); // 01920
        scc = s14 != 0x0u; // 01924
        m18 = scc ? ex : false; // 01928
        m14 = ex && (asfloat(s31) > asfloat(v48)); // 0192c
        m14 = m14 && m18; scc = m14; // 01934
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 01938
        j_01c10 = j_01c10 || (!ex); live = !(!ex); // 0193c
    }
    if (live) {
        if (ex) v56 = s30; // 01948
        if (ex) v58 = s29; // 0194c
        if (ex) v60 = s28; // 01950
        s18 = s42 & 0x8u; scc = s18 != 0u; // 01954
        scc = s18 != 0x0u; // 01958
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 01960
        if (ex) v52 = s34; // 0196c
        if (ex) v57 = s33; // 01970
        if (ex) v59 = s32; // 01974
        j_01b34 = j_01b34 || (!scc); live = !(!scc); // 01978
    }
    if (live) {
        if (ex) v52 = asuint(fsub(asfloat(v54), asfloat(s16))); // 0197c
        if (ex) v58 = asuint(fsub(asfloat(v55), asfloat(s17))); // 01980
        s44 = 0x92u; // 0198c
        s45 = 0xc00000u; // 01990
        s46 = 0x14500000u; // 01998
        s47 = 0x0u; // 019a0
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 019a8
        if (ex) v54 = asuint(fmul(asfloat(s22), 0.5f)); // 019b4
        if (ex) v55 = asuint(fmul(asfloat(s23), 0.5f)); // 019bc
        if (ex) v56 = asuint(fadd(fmul(0.5f, asfloat(s22)), asfloat(s20))); // 019c4
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(s23)), asfloat(s21))); // 019cc
        if (ex) v59 = asuint(rcp_(asfloat(s18))); // 019d4
        if (ex) v56 = asuint(fsub(asfloat(v52), asfloat(v56))); // 019d8
        if (ex) v57 = asuint(fsub(asfloat(v58), asfloat(v57))); // 019dc
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 019e0
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 019e4
        if (ex) v54 = asuint(saturate(fmul(abs(asfloat(v56)), asfloat(v54)))); // 019e8
        if (ex) v56 = asuint(rcp_(asfloat(s22))); // 019f0
        if (ex) v55 = asuint(saturate(fmul(abs(asfloat(v57)), asfloat(v55)))); // 019f4
        if (ex) v62 = asuint(vmax(asfloat(v54), asfloat(v55))); // 019fc
        if (ex) v54 = asuint(fsub(asfloat(v52), asfloat(s20))); // 01a00
        if (ex) v55 = asuint(fsub(asfloat(v58), asfloat(s21))); // 01a04
        if (ex) v52 = asuint(fsub(asfloat(v52), asfloat(s16))); // 01a08
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(s17))); // 01a0c
        if (ex) v62 = asuint(fadd(-0.8f, asfloat(v62))); // 01a10
        if (ex) v63 = asuint(fmul(asfloat(v54), asfloat(v56))); // 01a18
        if (ex) v54 = asuint(rcp_(asfloat(s23))); // 01a1c
        if (ex) v52 = asuint(fmul(asfloat(v52), asfloat(v59))); // 01a28
        if (ex) v62 = asuint(saturate(fmul(5.0000005f, asfloat(v62)))); // 01a2c
        if (ex) v59 = asuint(rcp_(asfloat(s19))); // 01a38
        if (ex) v65 = asuint(fadd(fmul(fneg(asfloat(v58)), asfloat(v59)), 1.0f)); // 01a3c
        if (ex) v66 = asuint(fadd(fmul(-2.0f, asfloat(v62)), 3.0f)); // 01a44
        if (ex) v64 = asuint(fadd(fmul(fneg(asfloat(v55)), asfloat(v54)), 1.0f)); // 01a4c
        if (ex) v66 = asuint(fmul(asfloat(v62), asfloat(v66))); // 01a54
        if (ex) v62 = asuint(fmul(asfloat(v62), asfloat(v66))); // 01a58
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v54 = asuint(t.x); v55 = asuint(t.y); v56 = asuint(t.z); v57 = asuint(t.w); } // 01a60
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v52), asfloat(v65)), 0.0f); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); v61 = asuint(t.w); } // 01a7c
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(v54))); // 01a98
        if (ex) v59 = asuint(fsub(asfloat(v59), asfloat(v55))); // 01a9c
        if (ex) v60 = asuint(fsub(asfloat(v60), asfloat(v56))); // 01aa0
        if (ex) v61 = asuint(fsub(asfloat(v61), asfloat(v57))); // 01aa4
        if (ex) v66 = asuint(fadd(fmul(asfloat(v58), asfloat(v62)), asfloat(v54))); // 01aa8
        if (ex) v67 = asuint(fadd(fmul(asfloat(v59), asfloat(v62)), asfloat(v55))); // 01ab0
        if (ex) v68 = asuint(fadd(fmul(asfloat(v60), asfloat(v62)), asfloat(v56))); // 01ab8
        if (ex) v69 = asuint(fadd(fmul(asfloat(v61), asfloat(v62)), asfloat(v57))); // 01ac0
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v54 = asuint(t.x); v55 = asuint(t.y); v56 = asuint(t.z); v57 = asuint(t.w); } // 01acc
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v52), asfloat(v65)), 0.0f); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); v61 = asuint(t.w); } // 01ae8
        if (ex) v52 = asuint(fsub(asfloat(v58), asfloat(v54))); // 01af8
        if (ex) v58 = asuint(fsub(asfloat(v59), asfloat(v55))); // 01afc
        if (ex) v59 = asuint(fsub(asfloat(v60), asfloat(v56))); // 01b00
        if (ex) v60 = asuint(fsub(asfloat(v61), asfloat(v57))); // 01b04
        if (ex) v54 = asuint(fadd(fmul(asfloat(v52), asfloat(v62)), asfloat(v54))); // 01b08
        if (ex) v55 = asuint(fadd(fmul(asfloat(v58), asfloat(v62)), asfloat(v55))); // 01b0c
        if (ex) v56 = asuint(fadd(fmul(asfloat(v59), asfloat(v62)), asfloat(v56))); // 01b10
        if (ex) v61 = asuint(fadd(fmul(asfloat(v60), asfloat(v62)), asfloat(v57))); // 01b14
        if (ex) v59 = asuint(fmul(asfloat(v66), asfloat(v69))); // 01b1c
        if (ex) v57 = asuint(fmul(asfloat(v67), asfloat(v69))); // 01b20
        if (ex) v52 = asuint(fmul(asfloat(v68), asfloat(v69))); // 01b24
        if (ex) v60 = asuint(fmul(asfloat(v54), asfloat(v61))); // 01b28
        if (ex) v58 = asuint(fmul(asfloat(v55), asfloat(v61))); // 01b2c
        if (ex) v56 = asuint(fmul(asfloat(v56), asfloat(v61))); // 01b30
    }
    live = live || j_01b34; j_01b34 = false; // 01b34
    if (live) {
        s16 = s42 & 0x28u; scc = s16 != 0u; // 01b34
        scc = s16 == 0x28u; // 01b38
        j_01b58 = j_01b58 || (!scc); live = !(!scc); // 01b3c
    }
    if (live) {
        if (ex) v59 = asuint(fmul(asfloat(s32), asfloat(v59))); // 01b40
        if (ex) v57 = asuint(fmul(asfloat(s33), asfloat(v57))); // 01b44
        if (ex) v52 = asuint(fmul(asfloat(s34), asfloat(v52))); // 01b48
        if (ex) v60 = asuint(fmul(asfloat(s28), asfloat(v60))); // 01b4c
        if (ex) v58 = asuint(fmul(asfloat(s29), asfloat(v58))); // 01b50
        if (ex) v56 = asuint(fmul(asfloat(s30), asfloat(v56))); // 01b54
    }
    live = live || j_01b58; j_01b58 = false; // 01b58
    if (live) {
        s16 = s42 & 0x10u; scc = s16 != 0u; // 01b58
        scc = s16 != 0x0u; // 01b5c
        j_01bac = j_01bac || (!scc); live = !(!scc); // 01b60
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 01b70
        if (ex) v54 = asuint(fsub(asfloat(s16), asfloat(v59))); // 01b7c
        if (ex) v55 = asuint(fsub(asfloat(s17), asfloat(v57))); // 01b80
        if (ex) v61 = asuint(fsub(asfloat(s18), asfloat(v52))); // 01b84
        if (ex) v62 = asuint(fsub(asfloat(s20), asfloat(v60))); // 01b88
        if (ex) v63 = asuint(fsub(asfloat(s21), asfloat(v58))); // 01b8c
        if (ex) v64 = asuint(fsub(asfloat(s22), asfloat(v56))); // 01b90
        if (ex) v59 = asuint(fadd(fmul(asfloat(s19), asfloat(v54)), asfloat(v59))); // 01b94
        if (ex) v57 = asuint(fadd(fmul(asfloat(s19), asfloat(v55)), asfloat(v57))); // 01b98
        if (ex) v52 = asuint(fadd(fmul(asfloat(s19), asfloat(v61)), asfloat(v52))); // 01b9c
        if (ex) v60 = asuint(fadd(fmul(asfloat(s19), asfloat(v62)), asfloat(v60))); // 01ba0
        if (ex) v58 = asuint(fadd(fmul(asfloat(s19), asfloat(v63)), asfloat(v58))); // 01ba4
        if (ex) v56 = asuint(fadd(fmul(asfloat(s19), asfloat(v64)), asfloat(v56))); // 01ba8
    }
    live = live || j_01bac; j_01bac = false; // 01bac
    if (live) {
        if (ex) v54 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 01bb4
        if (ex) v55 = asuint(vmax(asfloat(v60), asfloat(v59))); // 01bc0
        if (ex) v57 = asuint(vmax(asfloat(v58), asfloat(v57))); // 01bc4
        if (ex) v48 = asuint(fsub(asfloat(s31), asfloat(v48))); // 01bc8
        if (ex) v52 = asuint(vmax(asfloat(v56), asfloat(v52))); // 01bcc
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 01bd0
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v54))); // 01bd4
        if (ex) v54 = asuint(fadd(asfloat(v55), asfloat(v57))); // 01bd8
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 01be0
        if (ex) v48 = asuint(vmax(0.0f, asfloat(v48))); // 01be8
        if (ex) v52 = asuint(fadd(asfloat(v54), asfloat(v52))); // 01bec
        if (ex) v48 = asuint(fmul(asfloat(v52), asfloat(v48))); // 01bf0
        if (ex) v48 = asuint(fmul(asfloat(s16), asfloat(v48))); // 01bf8
        if (ex) v48 = asuint(fmul(-1.442695f, asfloat(v48))); // 01bfc
        if (ex) v48 = asuint(exp2_(asfloat(v48))); // 01c04
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v48))); // 01c08
        if (ex) v46 = asuint(vmax(asfloat(v46), asfloat(v48))); // 01c0c
    }
    live = live || j_01c10; j_01c10 = false; // 01c10
    if (live) {
        ex = m14; // 01c10
        if (ex) v46 = asuint(saturate(vmax(asfloat(v46), asfloat(v46)))); // 01c24
        if (ex) v54 = 0x8u & v31; // 01c2c
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 01c34
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 01c3c
        if (ex) v48 = s24; // 01c48
        if (ex) v45 = m10 ? s21 : v45; // 01c4c
        if (ex) v46 = asuint(fadd(fmul(asfloat(s17), asfloat(v46)), asfloat(s16))); // 01c54
        if (ex) v48 = m10 ? s25 : v48; // 01c5c
        if (ex) v45 = m12 ? s22 : v45; // 01c64
        m10 = ex; // 01c6c
        if (ex) v52 = m12 ? s26 : v48; // 01c70
        if (ex) v48 = vcc ? s23 : v45; // 01c78
        if (ex) v45 = vcc ? s27 : v52; // 01c80
        if (ex) v52 = asuint(fmul(asfloat(v45), asfloat(v46))); // 01c88
        if (ex) v45 = 0x3f800000u; // 01c8c
        ex = ex && (0x0u == v54); // 01c90
        j_01cb4 = j_01cb4 || (!ex); live = !(!ex); // 01c94
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v7, v53), 0)); v45 = asuint(t.x); } // 01ca8
    }
    live = live || j_01cb4; j_01cb4 = false; // 01cb4
    if (live) {
        ex = m10; // 01cb4
        if (ex) v46 = 0x0u; // 01cb8
        m10 = ex; // 01cbc
        ex = ex && (0.0f < asfloat(v45)); // 01cc4
        j_01cfc = j_01cfc || (!ex); live = !(!ex); // 01cc8
    }
    if (live) {
        if (ex) v46 = v45; // 01cd4
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 01cdc
        if (ex) v7 = asuint(fadd(asfloat(s14), -1.0f)); // 01ce8
        if (ex) v7 = asuint(fadd(fmul(asfloat(v45), asfloat(v7)), 1.0f)); // 01cf0
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v7))); // 01cf8
    }
    live = live || j_01cfc; j_01cfc = false; // 01cfc
    if (live) {
        ex = m10; // 01cfc
        s20 = 0x92u; // 01d08
        s21 = 0xc00000u; // 01d0c
        s22 = 0x14000000u; // 01d14
        s23 = 0x0u; // 01d18
        m10 = ex && (2.0f > asfloat(v48)); // 01d1c
        m26 = vcc || m10; scc = m26; // 01d24
        vcc = ex && m40; scc = vcc; // 01d28
        if (ex) v54 = m26 ? 0x1u : 0x0u; // 01d2c
        if (ex) v56 = v54; // 01d34
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v45 = asuint(t.x); } // 01d3c
        j_01dc4 = j_01dc4 || (!vcc); live = !(!vcc); // 01d48
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 01d4c
        m10 = m26 != true; scc = m10; // 01d50
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 01d54
        j_01db4 = j_01db4 || (!ex); live = !(!ex); // 01d58
    }
    if (live) {
        s20 = 0x92u; // 01d64
        s21 = 0xc00000u; // 01d68
        s22 = 0x14000000u; // 01d70
        s23 = 0x0u; // 01d74
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); } // 01d7c
        if (ex) v7 = asuint(fsub(asfloat(v42), asfloat(v55))); // 01d8c
        if (ex) v53 = asuint(fadd(fmul(0.5f, asfloat(v44)), asfloat(v56))); // 01d90
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 01d98
        vcc = ex && (asfloat(v42) > asfloat(v53)); // 01d9c
        m10 = ex && (!(2.0f < asfloat(v7))); // 01da0
        m10 = m10 || vcc; scc = m10; // 01da8
        if (ex) v7 = m10 ? 0xffffffffu : 0x0u; // 01dac
    }
    live = live || j_01db4; j_01db4 = false; // 01db4
    if (live) {
        ex = m24; // 01db4
        vcc = ex && (0xffffffffu == v7); // 01db8
        if (ex) v56 = vcc ? 0x1u : 0x0u; // 01dbc
    }
    live = live || j_01dc4; j_01dc4 = false; // 01dc4
    if (live) {
        if (ex) v53 = asuint(fadd(asfloat(s54), asfloat(s54))); // 01dc4
        if (ex) v71 = asuint(fadd(asfloat(s53), asfloat(s53))); // 01dd4
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v71))); // 01ddc
        s32 = v53; // v_readfirstlane: this lane (made from scalars) // 01de0
        if (ex) v58 = asuint(fmul(asfloat(v51), asfloat(v71))); // 01de4
        if (ex) v57 = v41; // 01de8
        if (ex) v55 = asuint(fadd(0.0f, asfloat(v42))); // 01dec
        if (ex) v61 = asuint(fadd(fmul(asfloat(v51), asfloat(v71)), asfloat(v40))); // 01df0
        if (ex) v53 = asuint(fmul(asfloat(s32), asfloat(v51))); // 01df8
        if (ex) v59 = asuint(fmul(asfloat(s32), asfloat(v47))); // 01dfc
        if (ex) v60 = asuint(fadd(fmul(asfloat(v47), asfloat(s32)), asfloat(v41))); // 01e00
        if (ex) v7 = asuint(fadd(fmul(0.5f, asfloat(v7)), asfloat(v40))); // 01e08
        s23 = 0x0u; // 01e10
        if (ex) v53 = asuint(fadd(fmul(fneg(asfloat(v53)), 0.5f), asfloat(v41))); // 01e14
        s22 = 0x18500000u; // 01e1c
        s21 = 0xc00000u; // 01e24
        s20 = 0x3092u; // 01e2c
        if (ex) v57 = asuint(fadd(fmul(0.25f, asfloat(v59)), asfloat(v57))); // 01e30
        if (ex) v58 = asuint(fadd(fmul(0.25f, fneg(asfloat(v58))), asfloat(v40))); // 01e38
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v53), asfloat(v7)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 01e48
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v60), asfloat(v61)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v53 = asuint(t.x); } // 01e54
        m28 = ex; // 01e60
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v57), asfloat(v58)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v57 = asuint(t.x); } // 01e64
        if (ex) v7 = asuint(fadd(asfloat(v53), asfloat(v7))); // 01e74
        if (ex) v53 = asuint(fadd(asfloat(v7), asfloat(v57))); // 01e7c
        if (ex) v7 = 0x0u; // 01e80
        if (ex) v53 = asuint(fmul(0.33333334f, asfloat(v53))); // 01e84
        ex = ex && (0x0u == v56); // 01e8c
        j_0241c = j_0241c || (!ex); live = !(!ex); // 01e90
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v53))); // 01e94
        if (ex) v56 = 0x0u; // 01e9c
        m10 = m8 != true; scc = m10; // 01ea0
        m10 = m10 || vcc; scc = m10; // 01ea4
        { bool t = m10; m30 = ex; ex = ex && t; scc = ex; } // 01ea8
        j_02410 = j_02410 || (!ex); live = !(!ex); // 01eac
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v48))); // 01eb0
        if (ex) v47 = asuint(fmul(asfloat(v51), asfloat(v48))); // 01eb4
        if (ex) v51 = v41; // 01ec0
        if (ex) v58 = v40; // 01ec4
        if (ex) v56 = asuint(fmul(asfloat(s54), asfloat(v7))); // 01ec8
        if (ex) v57 = asuint(fmul(asfloat(s53), asfloat(v47))); // 01ecc
        if (ex) v47 = asuint(fmul(asfloat(s54), asfloat(v47))); // 01ed0
        if (ex) v7 = asuint(fmul(asfloat(s53), asfloat(v7))); // 01ed4
        s20 = 0x92u; // 01ed8
        if (ex) v59 = asuint(fmul(-0.9238795f, asfloat(v56))); // 01edc
        if (ex) v60 = asuint(fmul(0.9238795f, asfloat(v57))); // 01ee4
        if (ex) v62 = asuint(fmul(-0.9238795f, asfloat(v47))); // 01eec
        if (ex) v63 = asuint(fmul(0.92387974f, asfloat(v47))); // 01ef4
        s21 = 0xc00000u; // 01efc
        if (ex) v59 = asuint(fadd(fmul(0.38268343f, asfloat(v47)), asfloat(v59))); // 01f04
        if (ex) v60 = asuint(fadd(fmul(0.38268343f, asfloat(v7)), asfloat(v60))); // 01f0c
        s22 = 0x14000000u; // 01f14
        s23 = 0x0u; // 01f18
        if (ex) v61 = v41; // 01f1c
        if (ex) v51 = asuint(fadd(fmul(0.081189886f, asfloat(v59)), asfloat(v51))); // 01f20
        if (ex) v58 = asuint(fadd(fmul(0.081189886f, asfloat(v60)), asfloat(v58))); // 01f28
        if (ex) v59 = asuint(fmul(-0.9238795f, asfloat(v7))); // 01f30
        if (ex) v60 = v63; // 01f38
        if (ex) v62 = asuint(fadd(fmul(0.38268343f, asfloat(v56)), asfloat(v62))); // 01f3c
        if (ex) v66 = v41; // 01f44
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v58)), 0.0f); v51 = asuint(t.x); } // 01f4c
        if (ex) v58 = asuint(fmul(-0.38268298f, asfloat(v57))); // 01f58
        if (ex) v60 = asuint(fadd(fmul(0.38268298f, asfloat(v56)), asfloat(v60))); // 01f60
        if (ex) v61 = asuint(fadd(fmul(0.17469282f, asfloat(v62)), asfloat(v61))); // 01f68
        if (ex) v59 = asuint(fadd(fmul(-0.38268343f, asfloat(v57)), asfloat(v59))); // 01f70
        if (ex) v62 = v40; // 01f78
        if (ex) v58 = asuint(fadd(fmul(0.92387974f, asfloat(v7)), asfloat(v58))); // 01f7c
        if (ex) v67 = v40; // 01f84
        if (ex) v65 = asuint(fmul(0.3826839f, asfloat(v7))); // 01f88
        if (ex) v64 = asuint(fmul(0.3826839f, asfloat(v47))); // 01f90
        if (ex) v62 = asuint(fadd(fmul(0.17469282f, asfloat(v59)), asfloat(v62))); // 01f98
        if (ex) v66 = asuint(fadd(fmul(0.28937906f, asfloat(v60)), asfloat(v66))); // 01fa0
        if (ex) v67 = asuint(fadd(fmul(0.28937906f, asfloat(v58)), asfloat(v67))); // 01fa8
        if (ex) v58 = asuint(fmul(-0.38268384f, asfloat(v47))); // 01fb0
        if (ex) v68 = asuint(fadd(fmul(-0.9238793f, asfloat(v56)), fneg(asfloat(v64)))); // 01fb8
        if (ex) v69 = v41; // 01fc4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v59 = asuint(t.x); } // 01fc8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v66), asfloat(v67)), 0.0f); v60 = asuint(t.x); } // 01fd4
        if (ex) v61 = asuint(fmul(-0.38268384f, asfloat(v7))); // 01fe0
        if (ex) v65 = asuint(fadd(fmul(0.9238793f, asfloat(v57)), fneg(asfloat(v65)))); // 01fe8
        if (ex) v70 = v40; // 01ff4
        if (ex) v66 = asuint(fmul(0.3826839f, asfloat(v57))); // 01ff8
        if (ex) v69 = asuint(fadd(fmul(0.421875f, asfloat(v68)), asfloat(v69))); // 02000
        if (ex) v58 = asuint(fadd(fmul(0.9238794f, asfloat(v56)), asfloat(v58))); // 02008
        if (ex) v67 = v41; // 02010
        if (ex) v70 = asuint(fadd(fmul(0.421875f, asfloat(v65)), asfloat(v70))); // 02014
        if (ex) v65 = asuint(fmul(-0.3826839f, asfloat(v56))); // 0201c
        if (ex) v61 = asuint(fadd(fmul(-0.9238794f, asfloat(v57)), asfloat(v61))); // 02024
        if (ex) v68 = v40; // 0202c
        if (ex) v67 = asuint(fadd(fmul(0.5700449f, asfloat(v58)), asfloat(v67))); // 02030
        if (ex) v58 = asuint(fmul(-0.92387974f, asfloat(v7))); // 02038
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v69), asfloat(v70)), 0.0f); v62 = asuint(t.x); } // 02040
        if (ex) v65 = asuint(fadd(fmul(0.9238793f, asfloat(v47)), asfloat(v65))); // 0204c
        if (ex) v47 = v41; // 02054
        if (ex) v68 = asuint(fadd(fmul(0.5700449f, asfloat(v61)), asfloat(v68))); // 02058
        if (ex) v66 = asuint(fadd(fmul(0.9238793f, asfloat(v7)), asfloat(v66))); // 02060
        if (ex) v69 = v40; // 02068
        if (ex) v61 = asuint(fadd(fmul(-0.38268295f, asfloat(v56)), fneg(asfloat(v63)))); // 0206c
        if (ex) v63 = v41; // 02078
        if (ex) v47 = asuint(fadd(fmul(0.7323776f, asfloat(v65)), asfloat(v47))); // 0207c
        if (ex) v58 = asuint(fadd(fmul(0.38268295f, asfloat(v57)), asfloat(v58))); // 02084
        if (ex) v69 = asuint(fadd(fmul(0.7323776f, asfloat(v66)), asfloat(v69))); // 0208c
        if (ex) v65 = v40; // 02094
        if (ex) v57 = asuint(fmul(-0.9238793f, asfloat(v57))); // 02098
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v67), asfloat(v68)), 0.0f); v66 = asuint(t.x); } // 020a0
        if (ex) v64 = asuint(fadd(fmul(0.9238793f, asfloat(v56)), asfloat(v64))); // 020ac
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v47), asfloat(v69)), 0.0f); v47 = asuint(t.x); } // 020b4
        if (ex) v63 = asuint(fadd(fmul(0.90773046f, asfloat(v61)), asfloat(v63))); // 020c0
        if (ex) v65 = asuint(fadd(fmul(0.90773046f, asfloat(v58)), asfloat(v65))); // 020c8
        if (ex) v57 = asuint(fadd(fmul(0.3826839f, asfloat(v7)), asfloat(v57))); // 020d0
        if (ex) v7 = v41; // 020d8
        if (ex) v56 = v40; // 020dc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v65)), 0.0f); v58 = asuint(t.x); } // 020e0
        if (ex) v7 = asuint(fadd(fmul(1.0952f, asfloat(v64)), asfloat(v7))); // 020ec
        if (ex) v56 = asuint(fadd(fmul(1.0952f, asfloat(v57)), asfloat(v56))); // 020f4
        if (ex) v57 = asuint(fadd(fmul(asfloat(v46), 0.5f), 0.5f)); // 020fc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v7), asfloat(v56)), 0.0f); v7 = asuint(t.x); } // 02104
        if (ex) v56 = asuint(fadd(asfloat(v43), asfloat(v43))); // 02110
        if (ex) v56 = asuint(fmul(asfloat(v57), asfloat(v56))); // 02114
        if (ex) v56 = asuint(fmul(asfloat(v48), asfloat(v56))); // 02118
        if (ex) v57 = asuint(fadd(fmul(0.081189886f, fneg(asfloat(v56))), asfloat(v42))); // 0211c
        if (ex) v61 = asuint(fadd(fmul(0.17469282f, fneg(asfloat(v56))), asfloat(v42))); // 02128
        if (ex) v63 = asuint(fadd(fmul(0.421875f, fneg(asfloat(v56))), asfloat(v42))); // 02134
        if (ex) v65 = asuint(fadd(fmul(0.5700449f, fneg(asfloat(v56))), asfloat(v42))); // 02140
        if (ex) v67 = asuint(fadd(fmul(0.7323776f, fneg(asfloat(v56))), asfloat(v42))); // 0214c
        if (ex) v68 = asuint(fadd(fmul(0.90773046f, fneg(asfloat(v56))), asfloat(v42))); // 02158
        m18 = ex && (asfloat(v57) > asfloat(v51)); // 02168
        if (ex) v57 = asuint(fadd(fmul(0.28937906f, fneg(asfloat(v56))), asfloat(v42))); // 02170
        if (ex) v56 = asuint(fadd(fmul(1.0952f, fneg(asfloat(v56))), asfloat(v42))); // 0217c
        vcc = ex && (asfloat(v61) > asfloat(v59)); // 0218c
        if (ex) v61 = m18 ? 0x3f6b3724u : 0x0u; // 02190
        m16 = ex && (asfloat(v57) > asfloat(v60)); // 021a0
        if (ex) v64 = vcc ? 0x3f534755u : 0x0u; // 021a8
        if (ex) v57 = asuint(fadd(0.0f, asfloat(v61))); // 021b4
        if (ex) v51 = asuint(fadd(fmul(asfloat(v51), asfloat(v61)), 0.0f)); // 021b8
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v64))); // 021c0
        if (ex) v51 = asuint(fadd(fmul(asfloat(v59), asfloat(v64)), asfloat(v51))); // 021c4
        m10 = ex && (asfloat(v63) > asfloat(v62)); // 021cc
        if (ex) v63 = m16 ? 0x3f35eb41u : 0x0u; // 021d4
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v63))); // 021e0
        if (ex) v51 = asuint(fadd(fmul(asfloat(v60), asfloat(v63)), asfloat(v51))); // 021e4
        m12 = ex && (asfloat(v65) > asfloat(v66)); // 021ec
        if (ex) v65 = m10 ? 0x3f140000u : 0x0u; // 021f4
        m14 = ex && (asfloat(v67) > asfloat(v47)); // 02204
        if (ex) v67 = m12 ? 0x3edc2314u : 0x0u; // 0220c
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v65))); // 02218
        if (ex) v61 = m14 ? 0x3e8905ceu : 0x0u; // 0221c
        if (ex) v51 = asuint(fadd(fmul(asfloat(v62), asfloat(v65)), asfloat(v51))); // 02228
        m20 = ex && (asfloat(v68) > asfloat(v58)); // 02230
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v67))); // 02238
        if (ex) v51 = asuint(fadd(fmul(asfloat(v66), asfloat(v67)), asfloat(v51))); // 0223c
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v61))); // 02240
        m22 = ex && (asfloat(v56) > asfloat(v7)); // 02248
        if (ex) v56 = m20 ? 0x3dbcf7d0u : 0x0u; // 02250
        if (ex) v51 = asuint(fadd(fmul(asfloat(v47), asfloat(v61)), asfloat(v51))); // 0225c
        if (ex) v59 = m22 ? 0xbdc2f830u : 0x0u; // 02260
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v56))); // 0226c
        if (ex) v51 = asuint(fadd(fmul(asfloat(v58), asfloat(v56)), asfloat(v51))); // 02270
        if (ex) v56 = asuint(fmul(0.0009765625f, asfloat(v53))); // 02274
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v59))); // 0227c
        if (ex) v51 = asuint(fadd(fmul(asfloat(v7), asfloat(v59)), asfloat(v51))); // 02280
        if (ex) v56 = m8 ? 0x3a800000u : v56; // 02284
        if (ex) v47 = asuint(vmax(1e-05f, asfloat(v57))); // 02290
        m24 = ex && (!(0.0f == asfloat(v57))); // 02298
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 022a0
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v47)), asfloat(v51)), asfloat(v42))); // 022a4
        if (ex) v47 = asuint(rcp_(asfloat(v48))); // 022ac
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 022b0
        if (ex) v7 = m24 ? v7 : 0x0u; // 022b4
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v47)))); // 022bc
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 022c4
        if (ex) v47 = asuint(fmul(asfloat(v7), asfloat(v7))); // 022cc
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 022d0
        if (ex) v51 = asuint(vmin(0.0065917973f, asfloat(v47))); // 022dc
        if (ex) v57 = asuint(vmin(0.030517584f, asfloat(v47))); // 022e4
        if (ex) v58 = asuint(vmin(0.08374024f, asfloat(v47))); // 022ec
        if (ex) v59 = asuint(vmin(0.17797852f, asfloat(v47))); // 022f4
        if (ex) v7 = asuint(fmul(asfloat(v46), asfloat(v7))); // 022fc
        if (ex) v51 = asuint(saturate(fadd(-0.0009765625f, asfloat(v51)))); // 02300
        if (ex) v57 = asuint(saturate(fadd(-0.0065917973f, asfloat(v57)))); // 0230c
        if (ex) v58 = asuint(saturate(fadd(-0.030517584f, asfloat(v58)))); // 02318
        if (ex) v59 = asuint(saturate(fadd(-0.08374024f, asfloat(v59)))); // 02324
        if (ex) v51 = m18 ? 0x0u : v51; // 02330
        if (ex) v57 = vcc ? 0x0u : v57; // 02338
        if (ex) v58 = m16 ? 0x0u : v58; // 02340
        if (ex) v59 = m10 ? 0x0u : v59; // 02348
        if (ex) v51 = asuint(fadd(asfloat(v56), asfloat(v51))); // 02350
        if (ex) v56 = asuint(vmin(0.32495117f, asfloat(v47))); // 02354
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v57))); // 0235c
        if (ex) v57 = asuint(vmin(0.53637695f, asfloat(v47))); // 02360
        if (ex) v56 = asuint(saturate(fadd(-0.17797852f, asfloat(v56)))); // 02368
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v58))); // 02374
        if (ex) v58 = asuint(vmin(0.8239746f, asfloat(v47))); // 02378
        if (ex) v57 = asuint(saturate(fadd(-0.32495117f, asfloat(v57)))); // 02380
        if (ex) v56 = m12 ? 0x0u : v56; // 0238c
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v59))); // 02394
        if (ex) v58 = asuint(saturate(fadd(-0.53637695f, asfloat(v58)))); // 02398
        if (ex) v59 = asuint(vmin(1.1994629f, asfloat(v47))); // 023a4
        if (ex) v57 = m14 ? 0x0u : v57; // 023ac
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 023b4
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v56))); // 023b8
        if (ex) v58 = m20 ? 0x0u : v58; // 023bc
        if (ex) v56 = asuint(saturate(fadd(-0.8239746f, asfloat(v59)))); // 023c4
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v57))); // 023d0
        if (ex) v56 = m22 ? 0x0u : v56; // 023d4
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v58))); // 023dc
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v56))); // 023e0
        if (ex) v47 = asuint(fmul(asfloat(v51), asfloat(v47))); // 023e4
        if (ex) v51 = asuint(fmul(asfloat(v53), asfloat(v47))); // 023e8
        if (ex) v47 = m8 ? v51 : v47; // 023ec
        if (ex) v51 = 0x40400000u; // 023f4
        if (ex) v56 = asuint(fmul(asfloat(v47), asfloat(v47))); // 023fc
        if (ex) v51 = asuint(fadd(fmul(-2.0f, asfloat(v47)), asfloat(v51))); // 02400
        if (ex) v47 = asuint(fadd(fmul(asfloat(v56), asfloat(v51)), fneg(asfloat(v56)))); // 02404
        if (ex) v56 = asuint(fadd(fmul(asfloat(v7), asfloat(v47)), asfloat(v56))); // 0240c
    }
    live = live || j_02410; j_02410 = false; // 02410
    if (live) {
        ex = m30; // 02410
        if (ex) v7 = 0x1u; // 02414
        if (ex) v53 = v56; // 02418
    }
    live = live || j_0241c; j_0241c = false; // 0241c
    if (live) {
        ex = m28; // 0241c
    }
    // ---- exchange first 0: v_readfirstlane at 02420 (the test that all lanes' v53 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[0u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v53;
    GroupMemoryBarrierWithGroupSync();
    uint xf_0 = xval[(gi & ~63u) + min(xfirst[0u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s10 = xf_0; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 0) // 02420
        if (ex) v47 = v53; // 02424
        vcc = ex && (asfloat(s10) == asfloat(v53)); // 02428
        m10 = vcc != ex; scc = m10; // 0242c
    }
    // ---- exchange count 0: s_bcnt1 of s[10:11] at 02430. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m10) InterlockedAdd(xcount[0u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_0 = xcount[0u * 2u + (gi >> 6u)];
    if (live) {
        s10 = xc_0; scc = s10 != 0u; // s_bcnt1 over the console wave: exchange count 0 // 02430
        j_02b4c = j_02b4c || (!scc); live = !(!scc); // 02434
    }
    if (live) {
        if (ex) v7 = 0x1u ^ v50; // 02440
        if (ex) v47 = 0x0u; // 02444
        vcc = ex && m40; scc = vcc; // 02448
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v7, v49, v47), 0)); v7 = asuint(t.x); } // 02450
        if (ex) v7 = asuint(fadd(asfloat(s55), asfloat(v7))); // 02460
        if (ex) v7 = asuint(fract_(asfloat(v7))); // 02464
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v7))); // 02468
        if (ex) v7 = asuint(fmul(3.1415927f, asfloat(v7))); // 0246c
        if (ex) v47 = asuint(fmul(0.15915494f, asfloat(v7))); // 02474
        if (ex) v47 = asuint(trunc_(asfloat(v47))); // 02478
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), 0.15915494f), fneg(asfloat(v47)))); // 0247c
        if (ex) v49 = asuint(sin_turns(asfloat(v7))); // 02484
        if (ex) v50 = asuint(cos_turns(asfloat(v7))); // 02488
        j_02508 = j_02508 || (!vcc); live = !(!vcc); // 0248c
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 02490
        m10 = m26 != true; scc = m10; // 02494
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 02498
        j_024f8 = j_024f8 || (!ex); live = !(!ex); // 0249c
    }
    if (live) {
        s20 = 0x92u; // 024a8
        s21 = 0xc00000u; // 024ac
        s22 = 0x14000000u; // 024b4
        s23 = 0x0u; // 024b8
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v56 = asuint(t.x); v57 = asuint(t.y); } // 024c0
        if (ex) v7 = asuint(fsub(asfloat(v42), asfloat(v56))); // 024d0
        if (ex) v44 = asuint(fadd(fmul(0.5f, asfloat(v44)), asfloat(v57))); // 024d4
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 024dc
        vcc = ex && (asfloat(v42) > asfloat(v44)); // 024e0
        m10 = ex && (!(2.0f < asfloat(v7))); // 024e4
        m10 = m10 || vcc; scc = m10; // 024ec
        if (ex) v7 = m10 ? 0xffffffffu : 0x0u; // 024f0
    }
    live = live || j_024f8; j_024f8 = false; // 024f8
    if (live) {
        ex = m24; // 024f8
        vcc = ex && (0xffffffffu == v7); // 024fc
        if (ex) v54 = vcc ? 0x1u : 0x0u; // 02500
    }
    live = live || j_02508; j_02508 = false; // 02508
    if (live) {
        if (ex) v56 = asuint(fmul(asfloat(s32), asfloat(v50))); // 02510
        if (ex) v57 = asuint(fmul(asfloat(v71), asfloat(v49))); // 02514
        if (ex) v7 = asuint(fmul(asfloat(s32), asfloat(v49))); // 02518
        if (ex) v58 = v41; // 0251c
        if (ex) v44 = asuint(fmul(asfloat(v71), asfloat(v50))); // 02520
        if (ex) v47 = asuint(fadd(fmul(asfloat(s32), asfloat(v49)), asfloat(v41))); // 02524
        if (ex) v51 = asuint(fadd(fmul(asfloat(v71), asfloat(v50)), asfloat(v40))); // 0252c
        if (ex) v56 = asuint(fadd(fmul(fneg(asfloat(v56)), 0.5f), asfloat(v41))); // 02534
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(v57)), asfloat(v40))); // 0253c
        s20 = 0x3092u; // 02544
        s21 = 0xc00000u; // 02548
        s22 = 0x18500000u; // 02550
        s23 = 0x0u; // 02558
        if (ex) v58 = asuint(fadd(fmul(0.25f, asfloat(v7)), asfloat(v58))); // 0255c
        if (ex) v7 = asuint(fadd(fmul(0.25f, fneg(asfloat(v44))), asfloat(v40))); // 02564
        m26 = ex; // 02570
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v47), asfloat(v51)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v44 = asuint(t.x); } // 02578
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v56), asfloat(v57)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v47 = asuint(t.x); } // 02584
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v58), asfloat(v7)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 02590
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v47))); // 025a0
        if (ex) v7 = asuint(fadd(asfloat(v44), asfloat(v7))); // 025a8
        if (ex) v47 = asuint(fmul(0.33333334f, asfloat(v7))); // 025ac
        if (ex) v7 = 0x0u; // 025b4
        ex = ex && (0x0u == v54); // 025b8
        j_02b48 = j_02b48 || (!ex); live = !(!ex); // 025bc
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v47))); // 025c0
        if (ex) v44 = 0x0u; // 025c8
        m10 = m8 != true; scc = m10; // 025cc
        m10 = m10 || vcc; scc = m10; // 025d0
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 025d4
        j_02b3c = j_02b3c || (!ex); live = !(!ex); // 025d8
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v48), asfloat(v49))); // 025dc
        if (ex) v44 = asuint(fmul(asfloat(v48), asfloat(v50))); // 025e0
        if (ex) v49 = v41; // 025ec
        if (ex) v54 = v40; // 025f0
        if (ex) v50 = asuint(fmul(asfloat(s54), asfloat(v7))); // 025f4
        if (ex) v51 = asuint(fmul(asfloat(s53), asfloat(v44))); // 025f8
        if (ex) v44 = asuint(fmul(asfloat(s54), asfloat(v44))); // 025fc
        if (ex) v7 = asuint(fmul(asfloat(s53), asfloat(v7))); // 02600
        s20 = 0x92u; // 02604
        if (ex) v55 = asuint(fmul(-0.9238795f, asfloat(v50))); // 02608
        if (ex) v56 = asuint(fmul(0.9238795f, asfloat(v51))); // 02610
        if (ex) v58 = asuint(fmul(-0.9238795f, asfloat(v44))); // 02618
        if (ex) v59 = asuint(fmul(0.92387974f, asfloat(v44))); // 02620
        s21 = 0xc00000u; // 02628
        if (ex) v55 = asuint(fadd(fmul(0.38268343f, asfloat(v44)), asfloat(v55))); // 02630
        if (ex) v56 = asuint(fadd(fmul(0.38268343f, asfloat(v7)), asfloat(v56))); // 02638
        s22 = 0x14000000u; // 02640
        s23 = 0x0u; // 02644
        if (ex) v57 = v41; // 02648
        if (ex) v49 = asuint(fadd(fmul(0.081189886f, asfloat(v55)), asfloat(v49))); // 0264c
        if (ex) v54 = asuint(fadd(fmul(0.081189886f, asfloat(v56)), asfloat(v54))); // 02654
        if (ex) v55 = asuint(fmul(-0.9238795f, asfloat(v7))); // 0265c
        if (ex) v56 = v59; // 02664
        if (ex) v58 = asuint(fadd(fmul(0.38268343f, asfloat(v50)), asfloat(v58))); // 02668
        if (ex) v62 = v41; // 02670
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v49), asfloat(v54)), 0.0f); v49 = asuint(t.x); } // 02678
        if (ex) v54 = asuint(fmul(-0.38268298f, asfloat(v51))); // 02684
        if (ex) v56 = asuint(fadd(fmul(0.38268298f, asfloat(v50)), asfloat(v56))); // 0268c
        if (ex) v57 = asuint(fadd(fmul(0.17469282f, asfloat(v58)), asfloat(v57))); // 02694
        if (ex) v55 = asuint(fadd(fmul(-0.38268343f, asfloat(v51)), asfloat(v55))); // 0269c
        if (ex) v58 = v40; // 026a4
        if (ex) v54 = asuint(fadd(fmul(0.92387974f, asfloat(v7)), asfloat(v54))); // 026a8
        if (ex) v63 = v40; // 026b0
        if (ex) v61 = asuint(fmul(0.3826839f, asfloat(v7))); // 026b4
        if (ex) v60 = asuint(fmul(0.3826839f, asfloat(v44))); // 026bc
        if (ex) v58 = asuint(fadd(fmul(0.17469282f, asfloat(v55)), asfloat(v58))); // 026c4
        if (ex) v62 = asuint(fadd(fmul(0.28937906f, asfloat(v56)), asfloat(v62))); // 026cc
        if (ex) v63 = asuint(fadd(fmul(0.28937906f, asfloat(v54)), asfloat(v63))); // 026d4
        if (ex) v54 = asuint(fmul(-0.38268384f, asfloat(v44))); // 026dc
        if (ex) v64 = asuint(fadd(fmul(-0.9238793f, asfloat(v50)), fneg(asfloat(v60)))); // 026e4
        if (ex) v65 = v41; // 026f0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v58)), 0.0f); v55 = asuint(t.x); } // 026f4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v56 = asuint(t.x); } // 02700
        if (ex) v57 = asuint(fmul(-0.38268384f, asfloat(v7))); // 0270c
        if (ex) v61 = asuint(fadd(fmul(0.9238793f, asfloat(v51)), fneg(asfloat(v61)))); // 02714
        if (ex) v66 = v40; // 02720
        if (ex) v62 = asuint(fmul(0.3826839f, asfloat(v51))); // 02724
        if (ex) v65 = asuint(fadd(fmul(0.421875f, asfloat(v64)), asfloat(v65))); // 0272c
        if (ex) v54 = asuint(fadd(fmul(0.9238794f, asfloat(v50)), asfloat(v54))); // 02734
        if (ex) v63 = v41; // 0273c
        if (ex) v66 = asuint(fadd(fmul(0.421875f, asfloat(v61)), asfloat(v66))); // 02740
        if (ex) v61 = asuint(fmul(-0.3826839f, asfloat(v50))); // 02748
        if (ex) v57 = asuint(fadd(fmul(-0.9238794f, asfloat(v51)), asfloat(v57))); // 02750
        if (ex) v64 = v40; // 02758
        if (ex) v63 = asuint(fadd(fmul(0.5700449f, asfloat(v54)), asfloat(v63))); // 0275c
        if (ex) v54 = asuint(fmul(-0.92387974f, asfloat(v7))); // 02764
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v58 = asuint(t.x); } // 0276c
        if (ex) v61 = asuint(fadd(fmul(0.9238793f, asfloat(v44)), asfloat(v61))); // 02778
        if (ex) v44 = v41; // 02780
        if (ex) v64 = asuint(fadd(fmul(0.5700449f, asfloat(v57)), asfloat(v64))); // 02784
        if (ex) v62 = asuint(fadd(fmul(0.9238793f, asfloat(v7)), asfloat(v62))); // 0278c
        if (ex) v65 = v40; // 02794
        if (ex) v57 = asuint(fadd(fmul(-0.38268295f, asfloat(v50)), fneg(asfloat(v59)))); // 02798
        if (ex) v59 = v41; // 027a4
        if (ex) v44 = asuint(fadd(fmul(0.7323776f, asfloat(v61)), asfloat(v44))); // 027a8
        if (ex) v54 = asuint(fadd(fmul(0.38268295f, asfloat(v51)), asfloat(v54))); // 027b0
        if (ex) v65 = asuint(fadd(fmul(0.7323776f, asfloat(v62)), asfloat(v65))); // 027b8
        if (ex) v61 = v40; // 027c0
        if (ex) v51 = asuint(fmul(-0.9238793f, asfloat(v51))); // 027c4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v62 = asuint(t.x); } // 027cc
        if (ex) v60 = asuint(fadd(fmul(0.9238793f, asfloat(v50)), asfloat(v60))); // 027d8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v65)), 0.0f); v44 = asuint(t.x); } // 027e0
        if (ex) v59 = asuint(fadd(fmul(0.90773046f, asfloat(v57)), asfloat(v59))); // 027ec
        if (ex) v61 = asuint(fadd(fmul(0.90773046f, asfloat(v54)), asfloat(v61))); // 027f4
        if (ex) v51 = asuint(fadd(fmul(0.3826839f, asfloat(v7)), asfloat(v51))); // 027fc
        if (ex) v7 = v41; // 02804
        if (ex) v50 = v40; // 02808
        if (ex) v43 = asuint(fadd(asfloat(v43), asfloat(v43))); // 0280c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v61)), 0.0f); v54 = asuint(t.x); } // 02810
        if (ex) v7 = asuint(fadd(fmul(1.0952f, asfloat(v60)), asfloat(v7))); // 0281c
        if (ex) v50 = asuint(fadd(fmul(1.0952f, asfloat(v51)), asfloat(v50))); // 02824
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v7), asfloat(v50)), 0.0f); v7 = asuint(t.x); } // 0282c
        if (ex) v50 = asuint(fadd(fmul(asfloat(v46), 0.5f), 0.5f)); // 02838
        if (ex) v43 = asuint(fmul(asfloat(v50), asfloat(v43))); // 02840
        if (ex) v43 = asuint(fmul(asfloat(v48), asfloat(v43))); // 02844
        if (ex) v50 = asuint(fadd(fmul(0.081189886f, fneg(asfloat(v43))), asfloat(v42))); // 02848
        if (ex) v51 = asuint(fadd(fmul(0.17469282f, fneg(asfloat(v43))), asfloat(v42))); // 02854
        if (ex) v57 = asuint(fadd(fmul(0.421875f, fneg(asfloat(v43))), asfloat(v42))); // 02860
        if (ex) v60 = asuint(fadd(fmul(0.5700449f, fneg(asfloat(v43))), asfloat(v42))); // 0286c
        if (ex) v61 = asuint(fadd(fmul(0.7323776f, fneg(asfloat(v43))), asfloat(v42))); // 02878
        if (ex) v63 = asuint(fadd(fmul(0.90773046f, fneg(asfloat(v43))), asfloat(v42))); // 02884
        m18 = ex && (asfloat(v50) > asfloat(v49)); // 02894
        if (ex) v50 = asuint(fadd(fmul(0.28937906f, fneg(asfloat(v43))), asfloat(v42))); // 0289c
        if (ex) v43 = asuint(fadd(fmul(1.0952f, fneg(asfloat(v43))), asfloat(v42))); // 028a8
        vcc = ex && (asfloat(v51) > asfloat(v55)); // 028b8
        if (ex) v51 = m18 ? 0x3f6b3724u : 0x0u; // 028bc
        m16 = ex && (asfloat(v50) > asfloat(v56)); // 028cc
        if (ex) v59 = vcc ? 0x3f534755u : 0x0u; // 028d4
        if (ex) v50 = asuint(fadd(0.0f, asfloat(v51))); // 028e0
        if (ex) v49 = asuint(fadd(fmul(asfloat(v49), asfloat(v51)), 0.0f)); // 028e4
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v59))); // 028ec
        if (ex) v49 = asuint(fadd(fmul(asfloat(v55), asfloat(v59)), asfloat(v49))); // 028f0
        m10 = ex && (asfloat(v57) > asfloat(v58)); // 028f8
        if (ex) v57 = m16 ? 0x3f35eb41u : 0x0u; // 02900
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v57))); // 0290c
        if (ex) v49 = asuint(fadd(fmul(asfloat(v56), asfloat(v57)), asfloat(v49))); // 02910
        m12 = ex && (asfloat(v60) > asfloat(v62)); // 02918
        if (ex) v60 = m10 ? 0x3f140000u : 0x0u; // 02920
        m14 = ex && (asfloat(v61) > asfloat(v44)); // 02930
        if (ex) v61 = m12 ? 0x3edc2314u : 0x0u; // 02938
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v60))); // 02944
        if (ex) v51 = m14 ? 0x3e8905ceu : 0x0u; // 02948
        if (ex) v49 = asuint(fadd(fmul(asfloat(v58), asfloat(v60)), asfloat(v49))); // 02954
        m20 = ex && (asfloat(v63) > asfloat(v54)); // 0295c
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v61))); // 02964
        if (ex) v49 = asuint(fadd(fmul(asfloat(v62), asfloat(v61)), asfloat(v49))); // 02968
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v51))); // 0296c
        m22 = ex && (asfloat(v43) > asfloat(v7)); // 02974
        if (ex) v43 = m20 ? 0x3dbcf7d0u : 0x0u; // 0297c
        if (ex) v49 = asuint(fadd(fmul(asfloat(v44), asfloat(v51)), asfloat(v49))); // 02988
        if (ex) v55 = m22 ? 0xbdc2f830u : 0x0u; // 0298c
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v43))); // 02998
        if (ex) v49 = asuint(fadd(fmul(asfloat(v54), asfloat(v43)), asfloat(v49))); // 0299c
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v55))); // 029a0
        if (ex) v49 = asuint(fadd(fmul(asfloat(v7), asfloat(v55)), asfloat(v49))); // 029a4
        if (ex) v44 = asuint(vmax(1e-05f, asfloat(v50))); // 029a8
        m24 = ex && (!(0.0f == asfloat(v50))); // 029b0
        if (ex) v43 = asuint(rcp_(asfloat(v44))); // 029b8
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v43)), asfloat(v49)), asfloat(v42))); // 029bc
        if (ex) v43 = asuint(rcp_(asfloat(v48))); // 029c4
        if (ex) v48 = asuint(fmul(0.0009765625f, asfloat(v47))); // 029c8
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 029d0
        if (ex) v48 = m8 ? 0x3a800000u : v48; // 029d4
        if (ex) v7 = m24 ? v7 : 0x0u; // 029e0
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v43)))); // 029e8
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 029f0
        if (ex) v43 = asuint(fmul(asfloat(v7), asfloat(v7))); // 029f8
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 029fc
        if (ex) v44 = asuint(vmin(0.0065917973f, asfloat(v43))); // 02a08
        if (ex) v49 = asuint(vmin(0.030517584f, asfloat(v43))); // 02a10
        if (ex) v50 = asuint(vmin(0.08374024f, asfloat(v43))); // 02a18
        if (ex) v51 = asuint(vmin(0.17797852f, asfloat(v43))); // 02a20
        if (ex) v7 = asuint(fmul(asfloat(v46), asfloat(v7))); // 02a28
        if (ex) v44 = asuint(saturate(fadd(-0.0009765625f, asfloat(v44)))); // 02a2c
        if (ex) v49 = asuint(saturate(fadd(-0.0065917973f, asfloat(v49)))); // 02a38
        if (ex) v50 = asuint(saturate(fadd(-0.030517584f, asfloat(v50)))); // 02a44
        if (ex) v51 = asuint(saturate(fadd(-0.08374024f, asfloat(v51)))); // 02a50
        if (ex) v44 = m18 ? 0x0u : v44; // 02a5c
        if (ex) v49 = vcc ? 0x0u : v49; // 02a64
        if (ex) v50 = m16 ? 0x0u : v50; // 02a6c
        if (ex) v51 = m10 ? 0x0u : v51; // 02a74
        if (ex) v44 = asuint(fadd(asfloat(v48), asfloat(v44))); // 02a7c
        if (ex) v48 = asuint(vmin(0.32495117f, asfloat(v43))); // 02a80
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v49))); // 02a88
        if (ex) v49 = asuint(vmin(0.53637695f, asfloat(v43))); // 02a8c
        if (ex) v48 = asuint(saturate(fadd(-0.17797852f, asfloat(v48)))); // 02a94
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v50))); // 02aa0
        if (ex) v50 = asuint(vmin(0.8239746f, asfloat(v43))); // 02aa4
        if (ex) v49 = asuint(saturate(fadd(-0.32495117f, asfloat(v49)))); // 02aac
        if (ex) v48 = m12 ? 0x0u : v48; // 02ab8
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v51))); // 02ac0
        if (ex) v50 = asuint(saturate(fadd(-0.53637695f, asfloat(v50)))); // 02ac4
        if (ex) v51 = asuint(vmin(1.1994629f, asfloat(v43))); // 02ad0
        if (ex) v49 = m14 ? 0x0u : v49; // 02ad8
        if (ex) v43 = asuint(rcp_(asfloat(v43))); // 02ae0
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v48))); // 02ae4
        if (ex) v50 = m20 ? 0x0u : v50; // 02ae8
        if (ex) v48 = asuint(saturate(fadd(-0.8239746f, asfloat(v51)))); // 02af0
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v49))); // 02afc
        if (ex) v48 = m22 ? 0x0u : v48; // 02b00
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v50))); // 02b08
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v48))); // 02b0c
        if (ex) v43 = asuint(fmul(asfloat(v44), asfloat(v43))); // 02b10
        if (ex) v44 = asuint(fmul(asfloat(v47), asfloat(v43))); // 02b14
        if (ex) v47 = 0x40400000u; // 02b18
        if (ex) v43 = m8 ? v44 : v43; // 02b20
        if (ex) v44 = asuint(fmul(asfloat(v43), asfloat(v43))); // 02b28
        if (ex) v47 = asuint(fadd(fmul(-2.0f, asfloat(v43)), asfloat(v47))); // 02b2c
        if (ex) v43 = asuint(fadd(fmul(asfloat(v44), asfloat(v47)), fneg(asfloat(v44)))); // 02b30
        if (ex) v44 = asuint(fadd(fmul(asfloat(v7), asfloat(v43)), asfloat(v44))); // 02b38
    }
    live = live || j_02b3c; j_02b3c = false; // 02b3c
    if (live) {
        ex = m28; // 02b3c
        if (ex) v7 = 0x1u; // 02b40
        if (ex) v47 = v44; // 02b44
    }
    live = live || j_02b48; j_02b48 = false; // 02b48
    if (live) {
        ex = m26; // 02b48
    }
    live = live || j_02b4c; j_02b4c = false; // 02b4c
    if (live) {
        if (ex) v50 = 0x3f800000u; // 02b4c
        m20 = ex; // 02b50
        if (ex) v49 = v50; // 02b54
        if (ex) v48 = v50; // 02b58
        ex = ex && (asfloat(v45) < asfloat(v42)); // 02b5c
        j_02b94 = j_02b94 || (!ex); live = !(!ex); // 02b60
    }
    if (live) {
        s16 = 0x92u; // 02b6c
        s17 = 0xc00000u; // 02b70
        s18 = 0x14500000u; // 02b78
        s19 = 0x0u; // 02b80
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v48 = asuint(t.x); v49 = asuint(t.y); v50 = asuint(t.z); } // 02b88
    }
    live = live || j_02b94; j_02b94 = false; // 02b94
    if (live) {
        ex = m20; // 02b94
        if (ex) v40 = 0x0u; // 02b98
        if (ex) v42 = 0x3f800000u; // 02b9c
        vcc = ex && m70; scc = vcc; // 02ba0
        j_02bf8 = j_02bf8 || (!vcc); live = !(!vcc); // 02ba4
    }
    if (live) {
        if (ex) v8 = asuint(vmin(vmin(asfloat(v8), asfloat(v15)), asfloat(v30))); // 02ba8
        if (ex) v15 = uint(int(asfloat(s69))); // 02bb0
        if (ex) v8 = asuint(vmin(1.0f, asfloat(v8))); // 02bb4
        s8 = v15; // v_readfirstlane: this lane (made from scalars) // 02bb8
        if (ex) v15 = asuint(vmin(asfloat(v8), asfloat(v32))); // 02bbc
        scc = s8 == 0x3u; // 02bc0
        m8 = scc ? ex : false; // 02bc4
        if (ex) v8 = m8 ? v8 : v15; // 02bc8
        s8 = 0x41855556u; // 02bd0
        if (ex) v8 = asuint(fadd(fmul(asfloat(v8), asfloat(s8)), -7.0f)); // 02bd8
        if (ex) v15 = asuint(saturate(vmax(asfloat(v8), asfloat(v8)))); // 02be4
        if (ex) v42 = asuint(saturate(fadd(asfloat(v8), 1.0f))); // 02bec
        if (ex) v40 = asuint(fmul(asfloat(v15), asfloat(v15))); // 02bf4
    }
    live = live || j_02bf8; j_02bf8 = false; // 02bf8
    if (live) {
        if (ex) v15 = asuint(saturate(fadd(asfloat(v53), asfloat(v40)))); // 02bf8
        if (ex) v41 = asuint(saturate(fadd(asfloat(v40), 1.0f))); // 02c00
        if (ex) v43 = asuint(saturate(fadd(asfloat(v47), asfloat(v40)))); // 02c08
        if (ex) v8 = asuint(saturate(fadd(asfloat(v40), asfloat(v48)))); // 02c14
        if (ex) v32 = asuint(saturate(fadd(asfloat(v40), asfloat(v49)))); // 02c1c
        if (ex) v30 = asuint(saturate(fadd(asfloat(v40), asfloat(v50)))); // 02c24
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v41))); // 02c2c
        if (ex) v40 = asuint(fmul(asfloat(v41), asfloat(v43))); // 02c30
        j_02c50 = j_02c50 || (true); live = !(true); // 02c34
    }
    live = live || j_02c38; j_02c38 = false; // 02c38
    if (live) {
        if (ex) v8 = v30; // 02c38
        if (ex) v32 = v30; // 02c3c
        if (ex) v15 = v42; // 02c40
        if (ex) v40 = v42; // 02c44
        if (ex) v7 = 0x0u; // 02c48
    }
    live = live || j_02c50; j_02c50 = false; // 02c50
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 02c50
        j_02ca4 = j_02ca4 || (!ex); live = !(!ex); // 02c54
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 02c64
        if (ex) v41 = asuint(fmul(asfloat(s9), asfloat(v25))); // 02c70
        if (ex) v41 = asuint(fadd(fmul(asfloat(s8), asfloat(v23)), asfloat(v41))); // 02c74
        if (ex) v41 = asuint(fadd(fmul(asfloat(s10), asfloat(v24)), asfloat(v41))); // 02c78
        if (ex) v41 = asuint(saturate(fmul(5.0f, asfloat(v41)))); // 02c7c
        if (ex) v43 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 02c88
        if (ex) v43 = asuint(fmul(asfloat(v41), asfloat(v43))); // 02c90
        if (ex) v41 = asuint(saturate(fadd(fmul(fneg(asfloat(v41)), asfloat(v43)), 1.0f))); // 02c94
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v41))); // 02c9c
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v41))); // 02ca0
    }
    live = live || j_02ca4; j_02ca4 = false; // 02ca4
    if (live) {
        ex = m2; // 02ca4
        vcc = ex && (0.0001f < asfloat(v15)); // 02ca8
        m2 = ex && (0.0001f < asfloat(v40)); // 02cb0
        if (ex) v41 = asuint(fmul(asfloat(v11), asfloat(v15))); // 02cbc
        if (ex) v43 = asuint(fmul(asfloat(v11), asfloat(v40))); // 02cc0
        vcc = vcc || m2; scc = vcc; // 02cc4
        if (ex) v11 = vcc ? v41 : v15; // 02cc8
        if (ex) v15 = vcc ? v43 : v40; // 02ccc
        vcc = ex && (0.0001f < asfloat(v11)); // 02cd0
        m2 = ex && (0.0001f < asfloat(v15)); // 02cd8
        m2 = vcc || m2; scc = m2; // 02ce4
        { bool t = m2; m28 = ex; ex = ex && t; scc = ex; } // 02ce8
        j_04cc0 = j_04cc0 || (!ex); live = !(!ex); // 02cec
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v42))); // 02cf0
        vcc = ex && !m56; scc = vcc; // 02cf4
        j_030e0 = j_030e0 || (!vcc); live = !(!vcc); // 02cf8
    }
    if (live) {
        if (ex) v41 = m66 ? 0x0u : v40; // 02cfc
        scc = s51 == 0x0u; // 02d04
        j_030a4 = j_030a4 || (!scc); live = !(!scc); // 02d08
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 02d18
        if (ex) v42 = s3 + v5; // 02d24
        if (ex) v43 = s2 + v36; // 02d28
        m2 = ex; // 02d2c
        if (ex) v42 = asuint(float(v42)); // 02d30
        if (ex) v43 = asuint(float(v43)); // 02d34
        if (ex) v42 = asuint(fmul(0.33333334f, asfloat(v42))); // 02d38
        if (ex) v43 = asuint(fmul(0.33333334f, asfloat(v43))); // 02d40
        if (ex) v44 = asuint(fract_(asfloat(v42))); // 02d48
        vcc = ex && (asfloat(v42) >= fneg(asfloat(v42))); // 02d4c
        if (ex) v42 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 02d54
        if (ex) v44 = asuint(fract_(asfloat(v43))); // 02d5c
        vcc = ex && (asfloat(v43) >= fneg(asfloat(v43))); // 02d60
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 02d68
        if (ex) v43 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 02d70
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 02d78
        if (ex) v42 = asuint(fadd(fmul(3.0f, asfloat(v43)), asfloat(v42))); // 02d80
        if (ex) v42 = uint(int(asfloat(v42))); // 02d88
        if (ex) v42 = s88 + v42; // 02d8c
        if (ex) v43 = mul_hi_u32(0x38e38e39u, v42); // 02d90
        if (ex) v43 = v43 >> (0x1u & 31u); // 02d9c
        if (ex) v43 = (v43 << (0x3u & 31u)) + v43; // 02da0
        if (ex) v43 = v42 - v43; // 02da8
        if (ex) v42 = 0x3f666666u; // 02dac
        ex = ex && (0x0u != v43); // 02db4
        if (ex) v42 = (v43 << (0x2u & 31u)) + 0x1cu; // 02db8
        if (ex) v42 = 0x1cu & v42; // 02dc0
        if (ex) v42 = bfe_u32(0x18476352u, v42, 0x4u); // 02dc4
        if (ex) v42 = asuint(float(v42 & 0xffu)); // 02dd0
        if (ex) v42 = asuint(fmul(0.1f, asfloat(v42))); // 02dd4
        ex = m2; // 02ddc
        if (ex) v42 = asuint(fmul(3.1415927f, asfloat(v42))); // 02de0
        if (ex) v44 = asuint(float(v5)); // 02de8
        if (ex) v51 = v5 >> (0x1u & 31u); // 02dfc
        if (ex) v43 = asuint(fmul(0.15915494f, asfloat(v42))); // 02e00
        if (ex) v46 = v44; // 02e04
        if (ex) v48 = v44; // 02e08
        if (ex) v43 = asuint(trunc_(asfloat(v43))); // 02e0c
        if (ex) v42 = asuint(fadd(fmul(asfloat(v42), 0.15915494f), fneg(asfloat(v43)))); // 02e10
        if (ex) v43 = asuint(float(v36)); // 02e18
        if (ex) v36 = v36 >> (0x1u & 31u); // 02e1c
        if (ex) v45 = asuint(cos_turns(asfloat(v42))); // 02e20
        if (ex) v47 = v43; // 02e24
        if (ex) v42 = asuint(sin_turns(asfloat(v42))); // 02e28
        if (ex) v46 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v46))); // 02e2c
        if (ex) v49 = asuint(fadd(fmul(1.05f, fneg(asfloat(v45))), asfloat(v43))); // 02e34
        if (ex) v43 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v43))); // 02e40
        if (ex) v47 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v47))); // 02e48
        if (ex) v48 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v48))); // 02e50
        if (ex) v46 = uint(asfloat(v46)); // 02e58
        if (ex) v42 = asuint(fadd(fmul(1.05f, fneg(asfloat(v42))), asfloat(v44))); // 02e5c
        if (ex) v44 = uint(asfloat(v49)); // 02e68
        if (ex) v47 = uint(asfloat(v47)); // 02e6c
        if (ex) v45 = uint(asfloat(v48)); // 02e70
        if (ex) v46 = v46 >> (0x1u & 31u); // 02e74
        if (ex) v43 = uint(asfloat(v43)); // 02e78
        if (ex) v42 = uint(asfloat(v42)); // 02e7c
        if (ex) v47 = v47 >> (0x1u & 31u); // 02e80
        if (ex) v45 = v45 >> (0x1u & 31u); // 02e84
        if (ex) v44 = v44 >> (0x1u & 31u); // 02e88
        if (ex) v43 = v43 >> (0x1u & 31u); // 02e8c
        if (ex) v42 = v42 >> (0x1u & 31u); // 02e90
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v47, v46), 0)); v48 = asuint(t.x); } // 02e98
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v45), 0)); v49 = asuint(t.x); } // 02ea4
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v43, v42), 0)); v50 = asuint(t.x); } // 02eb0
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v47, v46), 0)); v46 = asuint(t.x); } // 02ebc
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v42), 0)); v47 = asuint(t.x); } // 02ec8
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v45), 0)); v45 = asuint(t.x); } // 02ed4
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v43, v42), 0)); v43 = asuint(t.x); } // 02ee0
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v42), 0)); v42 = asuint(t.x); } // 02eec
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v36, v51), 0)); v36 = asuint(t.x); } // 02ef8
        if (ex) v44 = asuint(rcp_(abs(asfloat(v48)))); // 02f08
        if (ex) v48 = asuint(rcp_(abs(asfloat(v49)))); // 02f14
        if (ex) v51 = bfe_u32(v45, 0xdu, 0x1u); // 02f20
        if (ex) v45 = asuint(float(v45 & 0xffu)); // 02f28
        if (ex) v53 = bfe_u32(v43, 0xdu, 0x1u); // 02f30
        if (ex) v44 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 02f38
        if (ex) v49 = asuint(rcp_(abs(asfloat(v50)))); // 02f40
        if (ex) v51 = asuint(float(v51 & 0xffu)); // 02f48
        if (ex) v43 = asuint(float(v43 & 0xffu)); // 02f4c
        if (ex) v45 = asuint(fmul(0.003921569f, asfloat(v45))); // 02f50
        m2 = ex && (0.075f > abs(asfloat(v44))); // 02f58
        if (ex) v44 = asuint(rcp_(abs(asfloat(v47)))); // 02f64
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v48)), 1.0f)); // 02f6c
        if (ex) v47 = asuint(float(v46 & 0xffu)); // 02f74
        if (ex) v46 = bfe_u32(v46, 0xdu, 0x1u); // 02f78
        if (ex) v50 = m2 ? 0x3f800000u : 0x0u; // 02f80
        m2 = ex && (0.075f > abs(asfloat(v48))); // 02f88
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v49)), 1.0f)); // 02f94
        if (ex) v47 = asuint(fmul(0.003921569f, asfloat(v47))); // 02f9c
        if (ex) v52 = asuint(fadd(0.0f, asfloat(v50))); // 02fa4
        if (ex) v39 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 02fa8
        if (ex) v49 = m2 ? 0x3f800000u : 0x0u; // 02fb0
        m2 = ex && (0.075f > abs(asfloat(v48))); // 02fb8
        if (ex) v46 = asuint(float(v46 & 0xffu)); // 02fc4
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v47))); // 02fc8
        if (ex) v48 = asuint(fadd(asfloat(v52), asfloat(v49))); // 02fcc
        if (ex) v44 = m2 ? 0x3f800000u : 0x0u; // 02fd0
        m2 = ex && (0.075f > abs(asfloat(v39))); // 02fd8
        if (ex) v52 = bfe_u32(v42, 0xdu, 0x1u); // 02fe8
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 02ff0
        if (ex) v51 = asuint(float(v53 & 0xffu)); // 02ff4
        if (ex) v39 = asuint(float(v42 & 0xffu)); // 02ff8
        if (ex) v42 = asuint(fmul(0.003921569f, asfloat(v43))); // 02ffc
        if (ex) v43 = asuint(fmul(asfloat(v45), asfloat(v45))); // 03004
        if (ex) v45 = asuint(fadd(fmul(asfloat(v50), asfloat(v47)), 0.0f)); // 03008
        if (ex) v47 = m2 ? 0x3f800000u : 0x0u; // 03010
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v44))); // 03018
        if (ex) v50 = v36 >> (0xdu & 31u); // 03020
        if (ex) v52 = asuint(float(v52 & 0xffu)); // 03024
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 03028
        if (ex) v36 = asuint(float(v36 & 0xffu)); // 0302c
        if (ex) v39 = asuint(fmul(0.003921569f, asfloat(v39))); // 03030
        if (ex) v45 = asuint(fadd(fmul(asfloat(v49), asfloat(v43)), asfloat(v45))); // 03038
        if (ex) v42 = asuint(fmul(asfloat(v42), asfloat(v42))); // 0303c
        if (ex) v43 = asuint(fadd(asfloat(v48), asfloat(v47))); // 03040
        if (ex) v48 = 0x1u & v50; // 03044
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v52))); // 03048
        if (ex) v36 = asuint(fmul(0.003921569f, asfloat(v36))); // 0304c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v44), asfloat(v42)), asfloat(v45))); // 03054
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v39))); // 03058
        if (ex) v42 = asuint(rcp_(asfloat(v43))); // 0305c
        vcc = ex && (0x1u == v48); // 03060
        m2 = ex && (0.0f < asfloat(v46)); // 03064
        if (ex) v36 = asuint(fmul(asfloat(v36), asfloat(v36))); // 0306c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v47), asfloat(v39)), asfloat(v45))); // 03070
        vcc = vcc || m2; scc = vcc; // 03074
        m2 = ex && (0.0f == asfloat(v43)); // 03078
        if (ex) v36 = vcc ? 0x0u : v36; // 03080
        if (ex) v39 = asuint(fmul(asfloat(v42), asfloat(v45))); // 03088
        if (ex) v36 = m2 ? v36 : v39; // 0308c
        if (ex) v39 = asuint(saturate(fadd(asfloat(v41), asfloat(v36)))); // 03094
        if (ex) v41 = vcc ? v36 : v39; // 0309c
        j_030d8 = j_030d8 || (true); live = !(true); // 030a0
    }
    live = live || j_030a4; j_030a4 = false; // 030a4
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v36, v5), 0)); v36 = asuint(t.x); } // 030b0
        if (ex) v36 = asuint(float(v36 & 0xffu)); // 030c0
        if (ex) v36 = asuint(fmul(0.003921569f, asfloat(v36))); // 030c4
        if (ex) v41 = asuint(saturate(fadd(fmul(asfloat(v36), asfloat(v36)), asfloat(v41)))); // 030cc
    }
    live = live || j_030d8; j_030d8 = false; // 030d8
    if (live) {
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v41))); // 030d8
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v41))); // 030dc
    }
    live = live || j_030e0; j_030e0 = false; // 030e0
    if (live) {
        vcc = ex && (0.0001f < asfloat(v11)); // 030e0
        m2 = ex && (0.0001f < asfloat(v15)); // 030e8
        m2 = vcc || m2; scc = m2; // 030f4
        { bool t = m2; m30 = ex; ex = ex && t; scc = ex; } // 030f8
        j_04cc0 = j_04cc0 || (!ex); live = !(!ex); // 030fc
    }
    if (live) {
        if (ex) v36 = v31 >> (0x3u & 31u); // 03110
        if (ex) v39 = asuint(saturate(fadd(asfloat(v40), asfloat(v40)))); // 03114
        if (ex) v41 = 0x3u & v31; // 0311c
        if (ex) v42 = asuint(fmul(asfloat(v9), asfloat(v23))); // 03120
        if (ex) v36 = 0x1u & v36; // 03124
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v39))); // 03128
        vcc = ex && (0x1u == v41); // 0312c
        if (ex) v39 = asuint(fmul(asfloat(v9), asfloat(v24))); // 03130
        m2 = ex && (0.0f == asfloat(v40)); // 03134
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 03140
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 03148
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 03150
        m8 = ex && (0x1u == v36); // 0315c
        if (ex) v36 = asuint(fmul(asfloat(v9), asfloat(v25))); // 03164
        m10 = vcc || m8; scc = m10; // 03168
        vcc = m10 && m2; scc = vcc; // 0316c
        if (ex) v28 = asuint(fadd(fmul(asfloat(s19), asfloat(v42)), asfloat(v28))); // 03174
        if (ex) v29 = asuint(fadd(fmul(asfloat(s19), asfloat(v36)), asfloat(v29))); // 03178
        if (ex) v27 = asuint(fadd(fmul(asfloat(s19), asfloat(v39)), asfloat(v27))); // 0317c
        scc = s20 != 0x0u; // 03180
        m32 = scc ? ex : false; // 03184
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 03188
        j_031ac = j_031ac || (!ex); live = !(!ex); // 0318c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 0319c
        if (ex) v36 = s15; // 031a8
    }
    live = live || j_031ac; j_031ac = false; // 031ac
    if (live) {
        ex = m10 && !ex; scc = ex; // 031ac
        j_031d4 = j_031d4 || (!ex); live = !(!ex); // 031b0
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 031c0
        if (ex) v36 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(s17))); // 031cc
    }
    live = live || j_031d4; j_031d4 = false; // 031d4
    if (live) {
        ex = m10; // 031d4
        if (ex) v41 = s16; // 031d8
        if (ex) v42 = s18; // 031dc
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 031e0
        j_03204 = j_03204 || (!ex); live = !(!ex); // 031e4
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 031f4
        if (ex) v42 = s15; // 03200
    }
    live = live || j_03204; j_03204 = false; // 03204
    if (live) {
        ex = m10 && !ex; scc = ex; // 03204
        j_03228 = j_03228 || (!ex); live = !(!ex); // 03208
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 03218
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v42))); // 03224
    }
    live = live || j_03228; j_03228 = false; // 03228
    if (live) {
        ex = m10; // 03228
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 03238
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 03240
        j_03250 = j_03250 || (!ex); live = !(!ex); // 03244
    }
    if (live) {
        if (ex) v39 = s18; // 0324c
    }
    live = live || j_03250; j_03250 = false; // 03250
    if (live) {
        ex = m10 && !ex; scc = ex; // 03250
        j_03264 = j_03264 || (!ex); live = !(!ex); // 03254
    }
    if (live) {
        if (ex) v39 = asuint(fadd(fmul(asfloat(v40), asfloat(s17)), asfloat(s16))); // 0325c
    }
    live = live || j_03264; j_03264 = false; // 03264
    if (live) {
        ex = m10; // 03264
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 03268
        j_03290 = j_03290 || (!ex); live = !(!ex); // 0326c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 03280
        if (ex) v43 = s15; // 0328c
    }
    live = live || j_03290; j_03290 = false; // 03290
    if (live) {
        ex = m10 && !ex; scc = ex; // 03290
        j_032bc = j_032bc || (!ex); live = !(!ex); // 03294
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 032a8
        if (ex) v43 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v41))); // 032b4
    }
    live = live || j_032bc; j_032bc = false; // 032bc
    if (live) {
        ex = m10; // 032bc
        m10 = m2 != true; scc = m10; // 032c0
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 032c4
        j_0332c = j_0332c || (!ex); live = !(!ex); // 032c8
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 032d8
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 032e0
        if (ex) v41 = asuint(fsub(asfloat(s17), asfloat(s16))); // 032ec
        if (ex) v44 = asuint(fsub(asfloat(v9), asfloat(s16))); // 032f4
        if (ex) v45 = asuint(fsub(asfloat(s18), asfloat(v39))); // 032f8
        if (ex) v46 = asuint(fsub(asfloat(s19), asfloat(v43))); // 032fc
        if (ex) v47 = asuint(fsub(asfloat(s15), asfloat(v42))); // 03300
        if (ex) v41 = asuint(rcp_(asfloat(v41))); // 03304
        if (ex) v41 = asuint(saturate(fmul(asfloat(v44), asfloat(v41)))); // 03308
        if (ex) v44 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 03310
        if (ex) v44 = asuint(fmul(asfloat(v41), asfloat(v44))); // 03318
        if (ex) v41 = asuint(fmul(asfloat(v41), asfloat(v44))); // 0331c
        if (ex) v42 = asuint(fadd(fmul(asfloat(v41), asfloat(v47)), asfloat(v42))); // 03320
        if (ex) v43 = asuint(fadd(fmul(asfloat(v41), asfloat(v46)), asfloat(v43))); // 03324
        if (ex) v39 = asuint(fadd(fmul(asfloat(v45), asfloat(v41)), asfloat(v39))); // 03328
    }
    live = live || j_0332c; j_0332c = false; // 0332c
    if (live) {
        ex = m10; // 0332c
        if (ex) v41 = 0x3f666666u; // 03330
        m8 = m8 != true; scc = m8; // 03338
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 03340
        j_03364 = j_03364 || (!ex); live = !(!ex); // 03344
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 03354
        if (ex) v41 = s8; // 03360
    }
    live = live || j_03364; j_03364 = false; // 03364
    if (live) {
        ex = m16; // 03364
        if (ex) v31 = v31 >> (0x6u & 31u); // 03368
        if (ex) v31 = 0x1u & v31; // 0336c
        m8 = ex && (0x1u == v31); // 03370
        m8 = m8 || vcc; scc = m8; // 03378
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0337c
        j_033bc = j_033bc || (!ex); live = !(!ex); // 03380
    }
    if (live) {
        if (ex) v31 = asuint(fmul(asfloat(v33), asfloat(v25))); // 03384
        if (ex) v44 = 0x3ba3d70au; // 03388
        if (ex) v31 = asuint(fadd(fmul(asfloat(v35), asfloat(v23)), asfloat(v31))); // 03390
        if (ex) v44 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v44))); // 03394
        if (ex) v31 = asuint(fadd(fmul(asfloat(v34), asfloat(v24)), asfloat(v31))); // 0339c
        if (ex) v31 = asuint(fmul(asfloat(v31), asfloat(v31))); // 033a0
        if (ex) v31 = asuint(saturate(fadd(fmul(fneg(asfloat(v31)), asfloat(v31)), 1.0f))); // 033a4
        if (ex) v31 = asuint(fmul(asfloat(v44), asfloat(v31))); // 033ac
        if (ex) v28 = asuint(fadd(fmul(asfloat(v35), asfloat(v31)), asfloat(v28))); // 033b0
        if (ex) v29 = asuint(fadd(fmul(asfloat(v33), asfloat(v31)), asfloat(v29))); // 033b4
        if (ex) v27 = asuint(fadd(fmul(asfloat(v34), asfloat(v31)), asfloat(v27))); // 033b8
    }
    live = live || j_033bc; j_033bc = false; // 033bc
    if (live) {
        ex = m16 && !ex; scc = ex; // 033bc
        j_03420 = j_03420 || (!ex); live = !(!ex); // 033c0
    }
    if (live) {
        if (ex) v26 = 0xc20u & v26; // 033c4
        m10 = ex && (0x5u != v37); // 033cc
        m8 = ex && (0x0u == v26); // 033d4
        m0 = m0 && m8; scc = m0; // 033dc
        m0 = m0 && m10; scc = m0; // 033e0
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 033e4
        if (ex) v26 = asuint(fmul(asfloat(v33), asfloat(v25))); // 033e8
        if (ex) v31 = 0x3ba3d70au; // 033ec
        if (ex) v26 = asuint(fadd(fmul(asfloat(v35), asfloat(v23)), asfloat(v26))); // 033f4
        if (ex) v31 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v31))); // 033f8
        if (ex) v26 = asuint(fadd(fmul(asfloat(v34), asfloat(v24)), asfloat(v26))); // 03400
        if (ex) v26 = asuint(fmul(asfloat(v26), asfloat(v26))); // 03404
        if (ex) v26 = asuint(saturate(fadd(fmul(fneg(asfloat(v26)), asfloat(v26)), 1.0f))); // 03408
        if (ex) v26 = asuint(fmul(asfloat(v31), asfloat(v26))); // 03410
        if (ex) v28 = asuint(fadd(fmul(asfloat(v35), asfloat(v26)), asfloat(v28))); // 03414
        if (ex) v29 = asuint(fadd(fmul(asfloat(v33), asfloat(v26)), asfloat(v29))); // 03418
        if (ex) v27 = asuint(fadd(fmul(asfloat(v34), asfloat(v26)), asfloat(v27))); // 0341c
    }
    live = live || j_03420; j_03420 = false; // 03420
    if (live) {
        ex = m16; // 03420
        if (ex) v26 = 0x3ecccccdu; // 0342c
        if (ex) v26 = vcc ? v26 : 0x40200000u; // 03434
        if (ex) v26 = asuint(vmax(asfloat(v9), asfloat(v26))); // 0343c
        if (ex) v31 = asuint(fmul(asfloat(v43), asfloat(v26))); // 03440
        if (ex) v26 = asuint(sqrt_(asfloat(v42))); // 03444
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 0344c
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 03454
        j_03478 = j_03478 || (!ex); live = !(!ex); // 03458
    }
    if (live) {
        if (ex) v33 = 0x3e4ccccdu; // 0345c
        if (ex) v33 = vcc ? v33 : 0x41000000u; // 03464
        if (ex) v34 = asuint(vmin(asfloat(v33), asfloat(v31))); // 0346c
        if (ex) v33 = s8; // 03474
    }
    live = live || j_03478; j_03478 = false; // 03478
    if (live) {
        ex = m2 && !ex; scc = ex; // 03478
        j_034bc = j_034bc || (!ex); live = !(!ex); // 0347c
    }
    if (live) {
        if (ex) v33 = asuint(fadd(fmul(0.65f, asfloat(v40)), 1.0f)); // 03480
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 03490
        if (ex) v34 = s0; // 03498
        m0 = ex && (asfloat(v40) > asfloat(v38)); // 0349c
        if (ex) v31 = asuint(fadd(fmul(asfloat(v33), asfloat(v31)), -8.0f)); // 034a4
        if (ex) v33 = m0 ? v34 : s8; // 034ac
        if (ex) v34 = asuint(fadd(fmul(asfloat(v40), asfloat(v31)), 8.0f)); // 034b4
    }
    live = live || j_034bc; j_034bc = false; // 034bc
    if (live) {
        ex = m2; // 034bc
        if (ex) v35 = asuint(fmul(asfloat(s13), asfloat(v25))); // 034c0
        if (ex) v25 = asuint(fmul(asfloat(s12), asfloat(v34))); // 034c4
        if (ex) v31 = asuint(fmul(asfloat(s13), asfloat(v34))); // 034c8
        if (ex) v34 = asuint(fmul(asfloat(s14), asfloat(v34))); // 034cc
        m8 = vcc != true; scc = m8; // 034d4
        if (ex) v35 = asuint(fadd(fmul(asfloat(s12), asfloat(v23)), asfloat(v35))); // 034d8
        if (ex) v23 = 0xfffffffdu + v37; // 034dc
        if (ex) v35 = asuint(fadd(fmul(asfloat(s14), asfloat(v24)), asfloat(v35))); // 034e0
        m0 = ex && (0x1u < v23); // 034e4
        if (ex) v24 = 0x3c4ccccdu; // 034ec
        m2 = ex && (-0.0f > asfloat(v35)); // 034f4
        m0 = m0 && m8; scc = m0; // 03500
        if (ex) v23 = m2 ? 0x3f800000u : 0x0u; // 03504
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 0350c
        j_03530 = j_03530 || (!ex); live = !(!ex); // 03510
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 03520
        if (ex) v24 = s0; // 0352c
    }
    live = live || j_03530; j_03530 = false; // 03530
    if (live) {
        ex = m8; // 03530
        if (ex) v35 = 0x3f933333u; // 0354c
        if (ex) v40 = asuint(fsub(asfloat(v28), asfloat(v25))); // 03554
        if (ex) v37 = 0x40c00000u; // 03558
        if (ex) v31 = asuint(fsub(asfloat(v29), asfloat(v31))); // 03560
        if (ex) v34 = asuint(fsub(asfloat(v27), asfloat(v34))); // 03564
        if (ex) v25 = vcc ? v35 : 0x3fa00000u; // 03568
        if (ex) v45 = m32 ? 0x40000000u : 0x3f800000u; // 03570
        if (ex) v35 = vcc ? v37 : 0x42000000u; // 03578
        if (ex) v44 = v33 >> (0x2u & 31u); // 03580
        if (ex) v46 = v33 >> (0x9u & 31u); // 03584
        if (ex) v46 = 0x1u & v46; // 03588
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 03590
        { uint2 w = cbv_at(e_1_100, 360u); s34 = view_dword(w, 0u); s35 = view_dword(w, 1u); } // 03598
        { uint2 w = cbv_at(e_1_100, 376u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); } // 035a0
        if (ex) v37 = asuint(fmul(asfloat(s9), asfloat(v40))); // 035ac
        if (ex) v42 = asuint(fmul(asfloat(s11), asfloat(v40))); // 035b0
        if (ex) v43 = asuint(fmul(asfloat(s8), asfloat(v40))); // 035b4
        if (ex) v50 = asuint(fmul(asfloat(s35), asfloat(v28))); // 035b8
        if (ex) v28 = asuint(fmul(asfloat(s34), asfloat(v28))); // 035bc
        if (ex) v37 = asuint(fadd(fmul(asfloat(s13), asfloat(v31)), asfloat(v37))); // 035c0
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v31)), asfloat(v42))); // 035c4
        if (ex) v43 = asuint(fadd(fmul(asfloat(s12), asfloat(v31)), asfloat(v43))); // 035c8
        { uint2 w = cbv_at(e_1_100, 392u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 035cc
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); } // 035d4
        if (ex) v37 = asuint(fadd(fmul(asfloat(s17), asfloat(v34)), asfloat(v37))); // 035dc
        if (ex) v42 = asuint(fadd(fmul(asfloat(s19), asfloat(v34)), asfloat(v42))); // 035e0
        if (ex) v43 = asuint(fadd(fmul(asfloat(s16), asfloat(v34)), asfloat(v43))); // 035e4
        { uint2 w = cbv_at(e_1_100, 408u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 035e8
        if (ex) v50 = asuint(fadd(fmul(asfloat(s33), asfloat(v29)), asfloat(v50))); // 035f0
        if (ex) v37 = asuint(fadd(asfloat(s21), asfloat(v37))); // 035f4
        if (ex) v42 = asuint(fadd(asfloat(s23), asfloat(v42))); // 035f8
        if (ex) v28 = asuint(fadd(fmul(asfloat(s32), asfloat(v29)), asfloat(v28))); // 035fc
        if (ex) v47 = asuint(fmul(-0.5f, asfloat(v37))); // 03600
        if (ex) v48 = asuint(rcp_(asfloat(v42))); // 03604
        if (ex) v49 = asuint(fmul(0.5f, asfloat(v42))); // 03608
        if (ex) v47 = asuint(fadd(fmul(0.5f, asfloat(v42)), asfloat(v47))); // 0360c
        if (ex) v37 = asuint(rcp_(asfloat(v35))); // 03610
        if (ex) v35 = asuint(fadd(asfloat(s20), asfloat(v43))); // 03614
        if (ex) v50 = asuint(fadd(fmul(asfloat(s9), asfloat(v27)), asfloat(v50))); // 0361c
        if (ex) v28 = asuint(fadd(fmul(asfloat(s8), asfloat(v27)), asfloat(v28))); // 03620
        if (ex) v49 = asuint(fadd(fmul(0.5f, asfloat(v35)), asfloat(v49))); // 03624
        if (ex) v35 = asuint(fadd(fmul(asfloat(v47), asfloat(v48)), fneg(asfloat(v4)))); // 03628
        if (ex) v29 = asuint(fadd(asfloat(s1), asfloat(v50))); // 03630
        if (ex) v28 = asuint(fadd(asfloat(s0), asfloat(v28))); // 03634
        m0 = ex; // 03638
        if (ex) v43 = asuint(fadd(fmul(asfloat(v49), asfloat(v48)), fneg(asfloat(v10)))); // 0363c
        if (ex) v42 = asuint(fmul(asfloat(v35), asfloat(v37))); // 03644
        if (ex) v35 = asuint(fmul(asfloat(s10), asfloat(v40))); // 03648
        if (ex) v27 = asuint(rcp_(asfloat(v29))); // 0364c
        if (ex) v29 = 0x1u & v44; // 03650
        if (ex) v43 = asuint(fmul(asfloat(v43), asfloat(v37))); // 03654
        if (ex) v40 = asuint(fmul(asfloat(s13), asfloat(v42))); // 03658
        if (ex) v35 = asuint(fadd(fmul(asfloat(s14), asfloat(v31)), asfloat(v35))); // 0365c
        vcc = ex && (0x1u == v29); // 03660
        if (ex) v31 = asuint(fmul(asfloat(s12), asfloat(v43))); // 03664
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v40))); // 03668
        if (ex) v35 = asuint(fadd(fmul(asfloat(s18), asfloat(v34)), asfloat(v35))); // 0366c
        if (ex) v34 = asuint(fmul(asfloat(v47), asfloat(v48))); // 03670
        if (ex) v40 = asuint(fadd(fmul(asfloat(v31), asfloat(v31)), asfloat(v40))); // 03674
        if (ex) v44 = asuint(fadd(asfloat(s22), asfloat(v35))); // 03678
        if (ex) v35 = asuint(fmul(asfloat(v49), asfloat(v48))); // 0367c
        if (ex) v49 = asuint(fmul(asfloat(v45), asfloat(v42))); // 03680
        if (ex) v31 = asuint(sqrt_(asfloat(v40))); // 03684
        if (ex) v40 = asuint(fmul(asfloat(v28), asfloat(v27))); // 03688
        if (ex) v28 = vcc ? v39 : v36; // 0368c
        if (ex) v27 = 0x3f800000u; // 03690
        if (ex) v29 = asuint(fadd(fmul(asfloat(v44), asfloat(v48)), fneg(asfloat(v40)))); // 03694
        if (ex) v44 = asuint(fmul(asfloat(v44), asfloat(v48))); // 0369c
        if (ex) v31 = asuint(rcp_(asfloat(v31))); // 036a0
        if (ex) v39 = asuint(fmul(asfloat(v29), asfloat(v37))); // 036a4
        if (ex) v29 = vcc ? v41 : v26; // 036a8
        if (ex) v41 = asuint(fmul(asfloat(v45), asfloat(v43))); // 036ac
        if (ex) v45 = asuint(fmul(asfloat(v45), asfloat(v39))); // 036b0
        if (ex) v10 = asuint(fadd(fmul(asfloat(v41), asfloat(v31)), asfloat(v10))); // 036b4
        if (ex) v41 = asuint(fadd(fmul(asfloat(v49), asfloat(v31)), asfloat(v4))); // 036b8
        if (ex) v40 = asuint(fadd(fmul(asfloat(v45), asfloat(v31)), asfloat(v40))); // 036c0
        if (ex) v31 = 0xffffffffu; // 036c4
        ex = ex && (0x1u == v46); // 036c8
        if (ex) v27 = asuint(fsub(asfloat(v44), asfloat(v40))); // 036cc
        if (ex) v31 = asuint(fsub(asfloat(v40), asfloat(v27))); // 036d0
        if (ex) v27 = asuint(vmax(abs(asfloat(v27)), asfloat(v31))); // 036d4
        if (ex) v31 = 0x0u; // 036dc
        ex = m0; // 036e0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v10))); // 036ec
        if (ex) v46 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v41))); // 036f4
        if (ex) v47 = 0x20u & v33; // 036fc
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v40))); // 03700
        m24 = ex; // 03708
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 03710
        s1 = 0xc00000u; // 03718
        s2 = 0x14000000u; // 03720
        s3 = 0x0u; // 03724
        s32 = s0 << (0x5u & 31u); scc = s32 != 0u; // 0372c
        s0 = 0x1b6u; // 03730
        heap0 = s32; // the heap view at that byte offset // 03734
        if (ex) { float4 t = heap_tex(heap0).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v46)), 0.0f); v44 = asuint(t.x); } // 03740
        vcc = ex && (0.0f > asfloat(v44)); // 03750
        if (ex) v46 = 0x7fffffffu & v44; // 03754
        if (ex) v44 = vcc ? v26 : v29; // 0375c
        ex = ex && (0x0u == v47); // 03760
        j_04424 = j_04424 || (!ex); live = !(!ex); // 03764
    }
    if (live) {
        m26 = ex; // 03768
        ex = ex && (0xffffffffu == v31); // 0376c
        j_037cc = j_037cc || (!ex); live = !(!ex); // 03770
    }
    if (live) {
        if (ex) v34 = asuint(fsub(1.0f, asfloat(v46))); // 0377c
        if (ex) v35 = vcc ? v28 : v36; // 03780
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v45))); // 03784
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0378c
        m2 = ex; // 03794
        if (ex) v34 = asuint(fadd(asfloat(s23), asfloat(v34))); // 0379c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 037a0
        if (ex) v35 = asuint(fmul(asfloat(v35), asfloat(v34))); // 037a4
        if (ex) v34 = 0x3f800000u; // 037a8
        ex = ex && (asfloat(v47) < asfloat(v35)); // 037ac
        m0 = ex && (asfloat(v46) < asfloat(v45)); // 037b0
        if (ex) v34 = m0 ? asuint(0.0f) : asuint(-1.0f); // 037b8
        if (ex) v34 = asuint(fadd(fmul(asfloat(v44), asfloat(v34)), 1.0f)); // 037c0
        ex = m2; // 037c8
    }
    live = live || j_037cc; j_037cc = false; // 037cc
    if (live) {
        ex = m26 && !ex; scc = ex; // 037cc
        if (ex) v34 = asuint(fsub(asfloat(v45), asfloat(v46))); // 037d0
        if (ex) v35 = asuint(fmul(asfloat(v37), asfloat(v27))); // 037d4
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 037d8
        if (ex) v34 = asuint(fadd(fmul(asfloat(v37), asfloat(v27)), asfloat(v34))); // 037dc
        m0 = ex && (abs(asfloat(v34)) < asfloat(v35)); // 037e0
        if (ex) v34 = m0 ? v44 : 0x3f800000u; // 037e8
        ex = m26; // 037f0
        heap1 = s32; // the heap view at that byte offset // 037f4
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v10))); // 037fc
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 03800
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 03804
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v42))); // 03808
        s0 = 0x1b6u; // 0380c
        s1 = 0xc00000u; // 03810
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v35))); // 03818
        s2 = 0x14000000u; // 03820
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 03824
        s3 = 0x0u; // 0382c
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v40))); // 03830
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v39))); // 03834
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 03838
        if (ex) { float4 t = heap_tex(heap1).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 03844
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v37))); // 03850
        m2 = ex; // 03854
        m0 = ex && (0.0f > asfloat(v42)); // 0385c
        if (ex) v42 = 0x7fffffffu & v42; // 03864
        if (ex) v37 = m0 ? v26 : v29; // 0386c
        ex = ex && (0xffffffffu == v31); // 03874
        j_038d8 = j_038d8 || (!ex); live = !(!ex); // 03878
    }
    if (live) {
        if (ex) v46 = asuint(fsub(1.0f, asfloat(v42))); // 03884
        if (ex) v47 = m0 ? v28 : v36; // 03888
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v39))); // 03890
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 03898
        m8 = ex; // 038a4
        if (ex) v46 = asuint(fadd(asfloat(s23), asfloat(v46))); // 038a8
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 038ac
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v46))); // 038b0
        if (ex) v46 = 0x3f800000u; // 038b4
        ex = ex && (asfloat(v48) < asfloat(v47)); // 038b8
        m0 = ex && (asfloat(v42) < asfloat(v39)); // 038bc
        if (ex) v39 = m0 ? asuint(0.0f) : asuint(-1.0f); // 038c4
        if (ex) v46 = asuint(fadd(fmul(asfloat(v37), asfloat(v39)), 1.0f)); // 038cc
        ex = m8; // 038d4
    }
    live = live || j_038d8; j_038d8 = false; // 038d8
    if (live) {
        ex = m2 && !ex; scc = ex; // 038d8
        if (ex) v39 = asuint(fsub(asfloat(v39), asfloat(v42))); // 038dc
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 038e0
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 038e4
        if (ex) v39 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v39))); // 038e8
        m0 = ex && (abs(asfloat(v39)) < asfloat(v42)); // 038ec
        if (ex) v46 = m0 ? v37 : 0x3f800000u; // 038f4
        ex = m2; // 038fc
        heap2 = s32; // the heap view at that byte offset // 03900
        if (ex) v39 = asuint(fadd(asfloat(v44), asfloat(v41))); // 03908
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v44))); // 0390c
        if (ex) v37 = asuint(fadd(asfloat(v43), asfloat(v35))); // 03910
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 03914
        s0 = 0x1b6u; // 03918
        s1 = 0xc00000u; // 0391c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v39))); // 03924
        s2 = 0x14000000u; // 0392c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 03930
        s3 = 0x0u; // 03938
        if (ex) v40 = asuint(fadd(asfloat(v45), asfloat(v40))); // 0393c
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v45))); // 03940
        if (ex) { float4 t = heap_tex(heap2).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v41)), 0.0f); v41 = asuint(t.x); } // 03948
        if (ex) v35 = asuint(fmul(asfloat(v34), asfloat(v46))); // 03954
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v10))); // 03958
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 0395c
        m2 = ex; // 03964
        m0 = ex && (0.0f > asfloat(v41)); // 0396c
        if (ex) v41 = 0x7fffffffu & v41; // 03974
        if (ex) v10 = m0 ? v26 : v29; // 0397c
        ex = ex && (0xffffffffu == v31); // 03984
        j_039e8 = j_039e8 || (!ex); live = !(!ex); // 03988
    }
    if (live) {
        if (ex) v43 = asuint(fsub(1.0f, asfloat(v41))); // 03994
        if (ex) v47 = m0 ? v28 : v36; // 03998
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v34))); // 039a0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 039a8
        m8 = ex; // 039b4
        if (ex) v43 = asuint(fadd(asfloat(s23), asfloat(v43))); // 039b8
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v48))); // 039bc
        if (ex) v48 = 0x3f800000u; // 039c0
        if (ex) v43 = asuint(fmul(asfloat(v47), asfloat(v43))); // 039c4
        ex = ex && (asfloat(v49) < asfloat(v43)); // 039c8
        m0 = ex && (asfloat(v41) < asfloat(v34)); // 039cc
        if (ex) v34 = m0 ? asuint(0.0f) : asuint(-1.0f); // 039d4
        if (ex) v48 = asuint(fadd(fmul(asfloat(v10), asfloat(v34)), 1.0f)); // 039dc
        ex = m8; // 039e4
    }
    live = live || j_039e8; j_039e8 = false; // 039e8
    if (live) {
        ex = m2 && !ex; scc = ex; // 039e8
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v41))); // 039ec
        if (ex) v41 = asuint(fmul(asfloat(v46), asfloat(v27))); // 039f0
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 039f4
        if (ex) v34 = asuint(fadd(fmul(asfloat(v46), asfloat(v27)), asfloat(v34))); // 039f8
        m0 = ex && (abs(asfloat(v34)) < asfloat(v41)); // 039fc
        if (ex) v48 = m0 ? v10 : 0x3f800000u; // 03a04
        ex = m2; // 03a0c
        heap3 = s32; // the heap view at that byte offset // 03a10
        if (ex) v47 = asuint(fadd(asfloat(v44), asfloat(v39))); // 03a18
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v37))); // 03a1c
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v42))); // 03a20
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v44))); // 03a24
        s0 = 0x1b6u; // 03a28
        s1 = 0xc00000u; // 03a2c
        s2 = 0x14000000u; // 03a34
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v41))); // 03a38
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v47))); // 03a40
        s3 = 0x0u; // 03a48
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 03a4c
        if (ex) { float4 t = heap_tex(heap3).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v34)), 0.0f); v44 = asuint(t.x); } // 03a54
        if (ex) v34 = asuint(fadd(asfloat(v45), asfloat(v40))); // 03a60
        if (ex) v10 = asuint(fmul(asfloat(v35), asfloat(v48))); // 03a64
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v46))); // 03a68
        m2 = ex; // 03a6c
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v34))); // 03a70
        m0 = ex && (0.0f > asfloat(v44)); // 03a7c
        if (ex) v45 = 0x7fffffffu & v44; // 03a84
        if (ex) v35 = m0 ? v26 : v29; // 03a8c
        ex = ex && (0xffffffffu == v31); // 03a94
        j_03af8 = j_03af8 || (!ex); live = !(!ex); // 03a98
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 03aa4
        if (ex) v46 = m0 ? v28 : v36; // 03aa8
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v37))); // 03ab0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 03ab8
        m8 = ex; // 03ac4
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 03ac8
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 03acc
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 03ad0
        if (ex) v44 = 0x3f800000u; // 03ad4
        ex = ex && (asfloat(v48) < asfloat(v46)); // 03ad8
        m0 = ex && (asfloat(v45) < asfloat(v37)); // 03adc
        if (ex) v37 = m0 ? asuint(0.0f) : asuint(-1.0f); // 03ae4
        if (ex) v44 = asuint(fadd(fmul(asfloat(v35), asfloat(v37)), 1.0f)); // 03aec
        ex = m8; // 03af4
    }
    live = live || j_03af8; j_03af8 = false; // 03af8
    if (live) {
        ex = m2 && !ex; scc = ex; // 03af8
        if (ex) v37 = asuint(fsub(asfloat(v37), asfloat(v45))); // 03afc
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 03b00
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 03b04
        if (ex) v37 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v37))); // 03b08
        m0 = ex && (abs(asfloat(v37)) < asfloat(v44)); // 03b0c
        if (ex) v44 = m0 ? v35 : 0x3f800000u; // 03b14
        ex = m2; // 03b1c
        heap4 = s32; // the heap view at that byte offset // 03b20
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v42))); // 03b28
        if (ex) v42 = asuint(fadd(asfloat(v42), asfloat(v47))); // 03b2c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v43))); // 03b30
        if (ex) v41 = asuint(fadd(asfloat(v43), asfloat(v41))); // 03b34
        s3 = 0x0u; // 03b38
        s2 = 0x14000000u; // 03b3c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v42))); // 03b40
        s1 = 0xc00000u; // 03b48
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v41))); // 03b50
        s0 = 0x1b6u; // 03b58
        if (ex) v33 = 0x10u & v33; // 03b5c
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 03b60
        m26 = ex; // 03b64
        if (ex) { float4 t = heap_tex(heap4).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v45)), 0.0f); v45 = asuint(t.x); } // 03b6c
        m0 = ex && (0x0u == v33); // 03b78
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v39))); // 03b80
        if (ex) v43 = asuint(fadd(asfloat(v39), asfloat(v34))); // 03b84
        if (ex) v39 = asuint(fmul(asfloat(v10), asfloat(v44))); // 03b88
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 03b8c
        m2 = ex && (0.0f > asfloat(v45)); // 03b98
        if (ex) v45 = 0x7fffffffu & v45; // 03ba0
        m8 = m0 || m2; scc = m8; // 03ba8
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 03bac
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 03bb4
        if (ex) v10 = m2 ? v26 : v46; // 03bb8
        ex = ex && (0xffffffffu == v31); // 03bc0
        j_03c24 = j_03c24 || (!ex); live = !(!ex); // 03bc4
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 03bd0
        if (ex) v46 = m2 ? v28 : v36; // 03bd4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v34))); // 03bdc
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 03be4
        m8 = ex; // 03bf0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 03bf4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 03bf8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 03bfc
        if (ex) v44 = 0x3f800000u; // 03c00
        ex = ex && (asfloat(v47) < asfloat(v46)); // 03c04
        m2 = ex && (asfloat(v45) < asfloat(v34)); // 03c08
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 03c10
        if (ex) v44 = asuint(fadd(fmul(asfloat(v34), asfloat(v10)), 1.0f)); // 03c18
        ex = m8; // 03c20
    }
    live = live || j_03c24; j_03c24 = false; // 03c24
    if (live) {
        ex = m26 && !ex; scc = ex; // 03c24
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v45))); // 03c28
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 03c2c
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 03c30
        if (ex) v34 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v34))); // 03c34
        m2 = ex && (abs(asfloat(v34)) < asfloat(v44)); // 03c38
        if (ex) v44 = m2 ? v10 : 0x3f800000u; // 03c40
        ex = m26; // 03c48
        heap5 = s32; // the heap view at that byte offset // 03c4c
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v37))); // 03c54
        if (ex) v42 = asuint(fadd(asfloat(v37), asfloat(v42))); // 03c58
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 03c5c
        if (ex) v41 = asuint(fadd(asfloat(v35), asfloat(v41))); // 03c60
        s19 = 0x0u; // 03c64
        s18 = 0x14000000u; // 03c68
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v42))); // 03c6c
        s17 = 0xc00000u; // 03c74
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 03c7c
        s16 = 0x1b6u; // 03c84
        if (ex) v43 = asuint(fadd(asfloat(v33), asfloat(v43))); // 03c88
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 03c8c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 03c90
        m26 = ex; // 03c94
        if (ex) { float4 t = heap_tex(heap5).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v37)), 0.0f); v37 = asuint(t.x); } // 03c9c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v33))); // 03ca8
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 03cac
        m2 = ex && (0.0f > asfloat(v37)); // 03cb8
        m8 = m0 || m2; scc = m8; // 03cc0
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 03cc4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 03ccc
        if (ex) v45 = 0x7fffffffu & v37; // 03cd0
        if (ex) v37 = m2 ? v26 : v46; // 03cd8
        ex = ex && (0xffffffffu == v31); // 03ce0
        j_03d44 = j_03d44 || (!ex); live = !(!ex); // 03ce4
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 03cf0
        if (ex) v46 = m2 ? v28 : v36; // 03cf4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v33))); // 03cfc
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 03d04
        m8 = ex; // 03d10
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 03d14
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 03d18
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 03d1c
        if (ex) v44 = 0x3f800000u; // 03d20
        ex = ex && (asfloat(v47) < asfloat(v46)); // 03d24
        m2 = ex && (asfloat(v45) < asfloat(v33)); // 03d28
        if (ex) v33 = m2 ? asuint(0.0f) : asuint(-1.0f); // 03d30
        if (ex) v44 = asuint(fadd(fmul(asfloat(v33), asfloat(v37)), 1.0f)); // 03d38
        ex = m8; // 03d40
    }
    live = live || j_03d44; j_03d44 = false; // 03d44
    if (live) {
        ex = m26 && !ex; scc = ex; // 03d44
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v45))); // 03d48
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 03d4c
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 03d50
        if (ex) v33 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v33))); // 03d54
        m2 = ex && (abs(asfloat(v33)) < asfloat(v44)); // 03d58
        if (ex) v44 = m2 ? v37 : 0x3f800000u; // 03d60
        ex = m26; // 03d68
        heap6 = s32; // the heap view at that byte offset // 03d6c
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v34))); // 03d74
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v42))); // 03d78
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 03d7c
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 03d80
        s19 = 0x0u; // 03d84
        s18 = 0x14000000u; // 03d88
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v34))); // 03d8c
        s17 = 0xc00000u; // 03d94
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 03d9c
        s16 = 0x1b6u; // 03da4
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 03da8
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 03dac
        m26 = ex; // 03db0
        if (ex) { float4 t = heap_tex(heap6).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v45 = asuint(t.x); } // 03db8
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 03dc4
        if (ex) v42 = asuint(fadd(asfloat(v35), asfloat(v43))); // 03dc8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 03dcc
        m2 = ex && (0.0f > asfloat(v45)); // 03dd8
        if (ex) v45 = 0x7fffffffu & v45; // 03de0
        m8 = m0 || m2; scc = m8; // 03de8
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 03dec
        if (ex) v35 = asuint(fmul(asfloat(v29), asfloat(v46))); // 03df4
        if (ex) v35 = m2 ? v26 : v35; // 03df8
        ex = ex && (0xffffffffu == v31); // 03e00
        j_03e64 = j_03e64 || (!ex); live = !(!ex); // 03e04
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 03e10
        if (ex) v46 = m2 ? v28 : v36; // 03e14
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v43))); // 03e1c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 03e24
        m8 = ex; // 03e30
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 03e34
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 03e38
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 03e3c
        if (ex) v44 = 0x3f800000u; // 03e40
        ex = ex && (asfloat(v47) < asfloat(v46)); // 03e44
        m2 = ex && (asfloat(v45) < asfloat(v43)); // 03e48
        if (ex) v43 = m2 ? asuint(0.0f) : asuint(-1.0f); // 03e50
        if (ex) v44 = asuint(fadd(fmul(asfloat(v43), asfloat(v35)), 1.0f)); // 03e58
        ex = m8; // 03e60
    }
    live = live || j_03e64; j_03e64 = false; // 03e64
    if (live) {
        ex = m26 && !ex; scc = ex; // 03e64
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v45))); // 03e68
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 03e6c
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 03e70
        if (ex) v43 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v43))); // 03e74
        m2 = ex && (abs(asfloat(v43)) < asfloat(v44)); // 03e78
        if (ex) v44 = m2 ? v35 : 0x3f800000u; // 03e80
        ex = m26; // 03e88
        heap7 = s32; // the heap view at that byte offset // 03e8c
        if (ex) v43 = asuint(fadd(asfloat(v37), asfloat(v34))); // 03e94
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v37))); // 03e98
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v33))); // 03e9c
        if (ex) v41 = asuint(fadd(asfloat(v33), asfloat(v41))); // 03ea0
        s19 = 0x0u; // 03ea4
        s18 = 0x14000000u; // 03ea8
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 03eac
        s17 = 0xc00000u; // 03eb4
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v41))); // 03ebc
        s16 = 0x1b6u; // 03ec4
        if (ex) v42 = asuint(fadd(asfloat(v10), asfloat(v42))); // 03ec8
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 03ecc
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 03ed0
        m26 = ex; // 03ed4
        if (ex) { float4 t = heap_tex(heap7).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v37)), 0.0f); v45 = asuint(t.x); } // 03edc
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 03ee8
        m2 = ex && (0.0f > asfloat(v45)); // 03ef0
        if (ex) v45 = 0x7fffffffu & v45; // 03ef8
        m8 = m0 || m2; scc = m8; // 03f00
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 03f04
        if (ex) v10 = asuint(fmul(asfloat(v29), asfloat(v37))); // 03f0c
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v42))); // 03f10
        if (ex) v10 = m2 ? v26 : v10; // 03f18
        ex = ex && (0xffffffffu == v31); // 03f20
        j_03f84 = j_03f84 || (!ex); live = !(!ex); // 03f24
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 03f30
        if (ex) v46 = m2 ? v28 : v36; // 03f34
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v37))); // 03f3c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 03f44
        m8 = ex; // 03f50
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 03f54
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 03f58
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 03f5c
        if (ex) v44 = 0x3f800000u; // 03f60
        ex = ex && (asfloat(v47) < asfloat(v46)); // 03f64
        m2 = ex && (asfloat(v45) < asfloat(v37)); // 03f68
        if (ex) v37 = m2 ? asuint(0.0f) : asuint(-1.0f); // 03f70
        if (ex) v44 = asuint(fadd(fmul(asfloat(v37), asfloat(v10)), 1.0f)); // 03f78
        ex = m8; // 03f80
    }
    live = live || j_03f84; j_03f84 = false; // 03f84
    if (live) {
        ex = m26 && !ex; scc = ex; // 03f84
        if (ex) v37 = asuint(fsub(asfloat(v37), asfloat(v45))); // 03f88
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 03f8c
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 03f90
        if (ex) v37 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v37))); // 03f94
        m2 = ex && (abs(asfloat(v37)) < asfloat(v44)); // 03f98
        if (ex) v44 = m2 ? v10 : 0x3f800000u; // 03fa0
        ex = m26; // 03fa8
        heap8 = s32; // the heap view at that byte offset // 03fac
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v35))); // 03fb4
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v43))); // 03fb8
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v34))); // 03fbc
        if (ex) v41 = asuint(fadd(asfloat(v34), asfloat(v41))); // 03fc0
        s19 = 0x0u; // 03fc4
        s18 = 0x14000000u; // 03fc8
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v43))); // 03fcc
        s17 = 0xc00000u; // 03fd4
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 03fdc
        s16 = 0x1b6u; // 03fe4
        if (ex) v42 = asuint(fadd(asfloat(v33), asfloat(v42))); // 03fe8
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 03fec
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 03ff0
        m26 = ex; // 03ff4
        if (ex) { float4 t = heap_tex(heap8).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v45 = asuint(t.x); } // 03ffc
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v33))); // 04008
        m2 = ex && (0.0f > asfloat(v45)); // 04010
        if (ex) v45 = 0x7fffffffu & v45; // 04018
        m8 = m0 || m2; scc = m8; // 04020
        if (ex) v35 = m8 ? 0x3f800000u : 0x0u; // 04024
        if (ex) v33 = asuint(fmul(asfloat(v29), asfloat(v35))); // 0402c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v42))); // 04030
        if (ex) v33 = m2 ? v26 : v33; // 04038
        ex = ex && (0xffffffffu == v31); // 04040
        j_040a4 = j_040a4 || (!ex); live = !(!ex); // 04044
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 04050
        if (ex) v46 = m2 ? v28 : v36; // 04054
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v35))); // 0405c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04064
        m8 = ex; // 04070
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 04074
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04078
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 0407c
        if (ex) v44 = 0x3f800000u; // 04080
        ex = ex && (asfloat(v47) < asfloat(v46)); // 04084
        m2 = ex && (asfloat(v45) < asfloat(v35)); // 04088
        if (ex) v35 = m2 ? asuint(0.0f) : asuint(-1.0f); // 04090
        if (ex) v44 = asuint(fadd(fmul(asfloat(v35), asfloat(v33)), 1.0f)); // 04098
        ex = m8; // 040a0
    }
    live = live || j_040a4; j_040a4 = false; // 040a4
    if (live) {
        ex = m26 && !ex; scc = ex; // 040a4
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v45))); // 040a8
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 040ac
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 040b0
        if (ex) v35 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v35))); // 040b4
        m2 = ex && (abs(asfloat(v35)) < asfloat(v44)); // 040b8
        if (ex) v44 = m2 ? v33 : 0x3f800000u; // 040c0
        ex = m26; // 040c8
        heap9 = s32; // the heap view at that byte offset // 040cc
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v37))); // 040d4
        if (ex) v43 = asuint(fadd(asfloat(v37), asfloat(v43))); // 040d8
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 040dc
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 040e0
        s19 = 0x0u; // 040e4
        s18 = 0x14000000u; // 040e8
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 040ec
        s17 = 0xc00000u; // 040f4
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 040fc
        s16 = 0x1b6u; // 04104
        if (ex) v42 = asuint(fadd(asfloat(v34), asfloat(v42))); // 04108
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 0410c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 04110
        m26 = ex; // 04114
        if (ex) { float4 t = heap_tex(heap9).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v37)), 0.0f); v37 = asuint(t.x); } // 0411c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v34))); // 04128
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 0412c
        m2 = ex && (0.0f > asfloat(v37)); // 04138
        m8 = m0 || m2; scc = m8; // 04140
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 04144
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 0414c
        if (ex) v45 = 0x7fffffffu & v37; // 04150
        if (ex) v37 = m2 ? v26 : v46; // 04158
        ex = ex && (0xffffffffu == v31); // 04160
        j_041c4 = j_041c4 || (!ex); live = !(!ex); // 04164
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 04170
        if (ex) v46 = m2 ? v28 : v36; // 04174
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v34))); // 0417c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04184
        m8 = ex; // 04190
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 04194
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04198
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 0419c
        if (ex) v44 = 0x3f800000u; // 041a0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 041a4
        m2 = ex && (asfloat(v45) < asfloat(v34)); // 041a8
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 041b0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v34), asfloat(v37)), 1.0f)); // 041b8
        ex = m8; // 041c0
    }
    live = live || j_041c4; j_041c4 = false; // 041c4
    if (live) {
        ex = m26 && !ex; scc = ex; // 041c4
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v45))); // 041c8
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 041cc
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 041d0
        if (ex) v34 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v34))); // 041d4
        m2 = ex && (abs(asfloat(v34)) < asfloat(v44)); // 041d8
        if (ex) v44 = m2 ? v37 : 0x3f800000u; // 041e0
        ex = m26; // 041e8
        heap10 = s32; // the heap view at that byte offset // 041ec
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v35))); // 041f4
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v43))); // 041f8
        if (ex) v35 = asuint(fadd(asfloat(v33), asfloat(v41))); // 041fc
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v33))); // 04200
        s19 = 0x0u; // 04204
        s18 = 0x14000000u; // 04208
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v43))); // 0420c
        s17 = 0xc00000u; // 04214
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v35))); // 0421c
        s16 = 0x1b6u; // 04224
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 04228
        m26 = ex; // 0422c
        if (ex) { float4 t = heap_tex(heap10).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v41)), 0.0f); v45 = asuint(t.x); } // 04234
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 04240
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v42))); // 04244
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v40))); // 04248
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 0424c
        m2 = ex && (0.0f > asfloat(v45)); // 04258
        if (ex) v45 = 0x7fffffffu & v45; // 04260
        m8 = m0 || m2; scc = m8; // 04268
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 0426c
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 04274
        if (ex) v44 = m2 ? v26 : v46; // 04278
        ex = ex && (0xffffffffu == v31); // 04280
        j_042e4 = j_042e4 || (!ex); live = !(!ex); // 04284
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v45))); // 04290
        if (ex) v46 = m2 ? v28 : v36; // 04294
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v42))); // 0429c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 042a4
        m8 = ex; // 042b0
        if (ex) v40 = asuint(fadd(asfloat(s23), asfloat(v40))); // 042b4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 042b8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v40))); // 042bc
        if (ex) v40 = 0x3f800000u; // 042c0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 042c4
        m2 = ex && (asfloat(v45) < asfloat(v42)); // 042c8
        if (ex) v40 = m2 ? asuint(0.0f) : asuint(-1.0f); // 042d0
        if (ex) v40 = asuint(fadd(fmul(asfloat(v40), asfloat(v44)), 1.0f)); // 042d8
        ex = m8; // 042e0
    }
    live = live || j_042e4; j_042e4 = false; // 042e4
    if (live) {
        ex = m26 && !ex; scc = ex; // 042e4
        if (ex) v40 = asuint(fsub(asfloat(v42), asfloat(v45))); // 042e8
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 042ec
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 042f0
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 042f4
        m2 = ex && (abs(asfloat(v40)) < asfloat(v42)); // 042f8
        if (ex) v40 = m2 ? v44 : 0x3f800000u; // 04300
        ex = m26; // 04308
        heap11 = s32; // the heap view at that byte offset // 0430c
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v37))); // 04314
        if (ex) v37 = asuint(fadd(asfloat(v37), asfloat(v43))); // 04318
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v34))); // 0431c
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v35))); // 04320
        s19 = 0x0u; // 04324
        s18 = 0x14000000u; // 04328
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 0432c
        s17 = 0xc00000u; // 04330
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v34))); // 04338
        s16 = 0x1b6u; // 0433c
        m26 = ex; // 04340
        if (ex) { float4 t = heap_tex(heap11).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v37)), 0.0f); v34 = asuint(t.x); } // 04348
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v33))); // 04354
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v41))); // 04358
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v33))); // 0435c
        m2 = ex && (0.0f > asfloat(v34)); // 04364
        if (ex) v34 = 0x7fffffffu & v34; // 0436c
        m0 = m0 || m2; scc = m0; // 04374
        if (ex) v35 = m0 ? 0x3f800000u : 0x0u; // 04378
        if (ex) v35 = asuint(fmul(asfloat(v29), asfloat(v35))); // 04380
        if (ex) v29 = asuint(fmul(asfloat(v39), asfloat(v40))); // 04384
        if (ex) v26 = m2 ? v26 : v35; // 04388
        ex = ex && (0xffffffffu == v31); // 04390
        j_043f4 = j_043f4 || (!ex); live = !(!ex); // 04394
    }
    if (live) {
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v34))); // 043a0
        if (ex) v28 = m2 ? v28 : v36; // 043a4
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v33))); // 043ac
        m2 = ex; // 043b0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 043b8
        if (ex) v10 = asuint(fadd(asfloat(s23), asfloat(v10))); // 043c4
        if (ex) v31 = asuint(fadd(asfloat(s23), asfloat(v31))); // 043c8
        if (ex) v28 = asuint(fmul(asfloat(v28), asfloat(v10))); // 043cc
        if (ex) v10 = 0x3f800000u; // 043d0
        ex = ex && (asfloat(v31) < asfloat(v28)); // 043d4
        m0 = ex && (asfloat(v34) < asfloat(v33)); // 043d8
        if (ex) v10 = m0 ? asuint(0.0f) : asuint(-1.0f); // 043e0
        if (ex) v10 = asuint(fadd(fmul(asfloat(v10), asfloat(v26)), 1.0f)); // 043e8
        ex = m2; // 043f0
    }
    live = live || j_043f4; j_043f4 = false; // 043f4
    if (live) {
        ex = m26 && !ex; scc = ex; // 043f4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v10))); // 043f8
        if (ex) v25 = asuint(fsub(asfloat(v33), asfloat(v34))); // 043fc
        if (ex) v28 = asuint(fmul(asfloat(v10), asfloat(v27))); // 04400
        if (ex) v25 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v25))); // 04404
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v26))); // 04408
        m0 = ex && (abs(asfloat(v25)) < asfloat(v28)); // 0440c
        if (ex) v10 = m0 ? v10 : 0x3f800000u; // 04414
        ex = m26; // 0441c
        if (ex) v34 = asuint(fmul(asfloat(v29), asfloat(v10))); // 04420
    }
    live = live || j_04424; j_04424 = false; // 04424
    if (live) {
        ex = m24 && !ex; scc = ex; // 04424
        j_04c94 = j_04c94 || (!ex); live = !(!ex); // 04428
    }
    if (live) {
        m26 = ex; // 0442c
        ex = ex && (0xffffffffu == v31); // 04430
        j_0448c = j_0448c || (!ex); live = !(!ex); // 04434
    }
    if (live) {
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v46))); // 04440
        if (ex) v47 = vcc ? v28 : v36; // 04444
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v45))); // 04448
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04450
        m0 = ex; // 04458
        if (ex) v33 = asuint(fadd(asfloat(s23), asfloat(v33))); // 04460
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 04464
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v33))); // 04468
        if (ex) v33 = 0x3f800000u; // 0446c
        ex = ex && (asfloat(v48) < asfloat(v47)); // 04470
        vcc = ex && (asfloat(v46) < asfloat(v45)); // 04474
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 04478
        if (ex) v33 = asuint(fadd(fmul(asfloat(v44), asfloat(v33)), 1.0f)); // 04480
        ex = m0; // 04488
    }
    live = live || j_0448c; j_0448c = false; // 0448c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0448c
        if (ex) v33 = asuint(fsub(asfloat(v45), asfloat(v46))); // 04490
        if (ex) v45 = asuint(fmul(asfloat(v37), asfloat(v27))); // 04494
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 04498
        if (ex) v33 = asuint(fadd(fmul(asfloat(v37), asfloat(v27)), asfloat(v33))); // 0449c
        vcc = ex && (abs(asfloat(v33)) < asfloat(v45)); // 044a0
        if (ex) v33 = vcc ? v44 : 0x3f800000u; // 044a8
        ex = m26; // 044ac
        heap12 = s32; // the heap view at that byte offset // 044b0
        if (ex) v44 = asuint(fadd(asfloat(v43), asfloat(v10))); // 044b8
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 044bc
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 044c0
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v42))); // 044c4
        s0 = 0x1b6u; // 044c8
        s1 = 0xc00000u; // 044cc
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v44))); // 044d4
        s2 = 0x14000000u; // 044dc
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v46)), asfloat(v41))); // 044e0
        s3 = 0x0u; // 044e8
        if (ex) v45 = asuint(fadd(asfloat(v39), asfloat(v40))); // 044ec
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 044f0
        m26 = ex; // 044f4
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v45))); // 044f8
        if (ex) { float4 t = heap_tex(heap12).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 04504
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v37))); // 04510
        vcc = ex && (0.0f > asfloat(v42)); // 04518
        if (ex) v42 = 0x7fffffffu & v42; // 0451c
        if (ex) v37 = vcc ? v26 : v29; // 04524
        ex = ex && (0xffffffffu == v31); // 04528
        j_04584 = j_04584 || (!ex); live = !(!ex); // 0452c
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v42))); // 04538
        if (ex) v48 = vcc ? v28 : v36; // 0453c
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v40))); // 04540
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04548
        m0 = ex; // 04550
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04558
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 0455c
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 04560
        if (ex) v47 = 0x3f800000u; // 04564
        ex = ex && (asfloat(v49) < asfloat(v48)); // 04568
        vcc = ex && (asfloat(v42) < asfloat(v40)); // 0456c
        if (ex) v40 = vcc ? asuint(0.0f) : asuint(-1.0f); // 04570
        if (ex) v47 = asuint(fadd(fmul(asfloat(v37), asfloat(v40)), 1.0f)); // 04578
        ex = m0; // 04580
    }
    live = live || j_04584; j_04584 = false; // 04584
    if (live) {
        ex = m26 && !ex; scc = ex; // 04584
        if (ex) v40 = asuint(fsub(asfloat(v40), asfloat(v42))); // 04588
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 0458c
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 04590
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 04594
        vcc = ex && (abs(asfloat(v40)) < asfloat(v42)); // 04598
        if (ex) v47 = vcc ? v37 : 0x3f800000u; // 045a0
        ex = m26; // 045a4
        heap13 = s32; // the heap view at that byte offset // 045a8
        if (ex) v37 = asuint(fadd(asfloat(v43), asfloat(v44))); // 045b0
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 045b4
        if (ex) v40 = asuint(fadd(asfloat(v46), asfloat(v41))); // 045b8
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v46))); // 045bc
        s0 = 0x1b6u; // 045c0
        s1 = 0xc00000u; // 045c4
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 045cc
        s2 = 0x14000000u; // 045d4
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 045d8
        s3 = 0x0u; // 045e0
        m26 = ex; // 045e4
        if (ex) { float4 t = heap_tex(heap13).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v44)), 0.0f); v46 = asuint(t.x); } // 045ec
        if (ex) v41 = asuint(fadd(asfloat(v39), asfloat(v45))); // 045f8
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v39))); // 045fc
        if (ex) v39 = asuint(fmul(asfloat(v33), asfloat(v47))); // 04600
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v10))); // 04604
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 04608
        vcc = ex && (0.0f > asfloat(v46)); // 04614
        if (ex) v46 = 0x7fffffffu & v46; // 04618
        if (ex) v10 = vcc ? v26 : v29; // 04620
        ex = ex && (0xffffffffu == v31); // 04624
        j_04680 = j_04680 || (!ex); live = !(!ex); // 04628
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v46))); // 04634
        if (ex) v48 = vcc ? v28 : v36; // 04638
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v33))); // 0463c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04644
        m0 = ex; // 0464c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04654
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 04658
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 0465c
        if (ex) v47 = 0x3f800000u; // 04660
        ex = ex && (asfloat(v49) < asfloat(v48)); // 04664
        vcc = ex && (asfloat(v46) < asfloat(v33)); // 04668
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0466c
        if (ex) v47 = asuint(fadd(fmul(asfloat(v10), asfloat(v33)), 1.0f)); // 04674
        ex = m0; // 0467c
    }
    live = live || j_04680; j_04680 = false; // 04680
    if (live) {
        ex = m26 && !ex; scc = ex; // 04680
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v46))); // 04684
        if (ex) v46 = asuint(fmul(asfloat(v45), asfloat(v27))); // 04688
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 0468c
        if (ex) v33 = asuint(fadd(fmul(asfloat(v45), asfloat(v27)), asfloat(v33))); // 04690
        vcc = ex && (abs(asfloat(v33)) < asfloat(v46)); // 04694
        if (ex) v47 = vcc ? v10 : 0x3f800000u; // 0469c
        ex = m26; // 046a0
        heap14 = s32; // the heap view at that byte offset // 046a4
        if (ex) v46 = asuint(fadd(asfloat(v42), asfloat(v37))); // 046ac
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v42))); // 046b0
        if (ex) v40 = asuint(fadd(asfloat(v43), asfloat(v40))); // 046b4
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v43))); // 046b8
        s0 = 0x1b6u; // 046bc
        s1 = 0xc00000u; // 046c0
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v46))); // 046c8
        s2 = 0x14000000u; // 046d0
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v40))); // 046d4
        s3 = 0x0u; // 046dc
        if (ex) v43 = asuint(fmul(asfloat(v39), asfloat(v47))); // 046e0
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 046e4
        m26 = ex; // 046e8
        if (ex) { float4 t = heap_tex(heap14).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v42)), 0.0f); v48 = asuint(t.x); } // 046f0
        if (ex) v42 = asuint(fadd(asfloat(v44), asfloat(v41))); // 046fc
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v44))); // 04700
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v42))); // 04704
        vcc = ex && (0.0f > asfloat(v48)); // 04710
        if (ex) v45 = 0x7fffffffu & v48; // 04714
        if (ex) v41 = vcc ? v26 : v29; // 0471c
        ex = ex && (0xffffffffu == v31); // 04720
        j_0477c = j_0477c || (!ex); live = !(!ex); // 04724
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v45))); // 04730
        if (ex) v48 = vcc ? v28 : v36; // 04734
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v44))); // 04738
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04740
        m0 = ex; // 04748
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04750
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 04754
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 04758
        if (ex) v47 = 0x3f800000u; // 0475c
        ex = ex && (asfloat(v49) < asfloat(v48)); // 04760
        vcc = ex && (asfloat(v45) < asfloat(v44)); // 04764
        if (ex) v44 = vcc ? asuint(0.0f) : asuint(-1.0f); // 04768
        if (ex) v47 = asuint(fadd(fmul(asfloat(v41), asfloat(v44)), 1.0f)); // 04770
        ex = m0; // 04778
    }
    live = live || j_0477c; j_0477c = false; // 0477c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0477c
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(v45))); // 04780
        if (ex) v45 = asuint(fmul(asfloat(v39), asfloat(v27))); // 04784
        if (ex) v41 = asuint(fsub(1.0f, asfloat(v41))); // 04788
        if (ex) v44 = asuint(fadd(fmul(asfloat(v39), asfloat(v27)), asfloat(v44))); // 0478c
        vcc = ex && (abs(asfloat(v44)) < asfloat(v45)); // 04790
        if (ex) v47 = vcc ? v41 : 0x3f800000u; // 04798
        ex = m26; // 0479c
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v46))); // 047a8
        if (ex) v40 = asuint(fadd(asfloat(v33), asfloat(v40))); // 047ac
        s0 = 0x1b6u; // 047b0
        s1 = 0xc00000u; // 047b4
        s2 = 0x14000000u; // 047bc
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v41))); // 047c0
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v40))); // 047c4
        s3 = 0x0u; // 047c8
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v41))); // 047cc
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v40))); // 047d4
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v34)), 0.0f); v34 = asuint(t.x); } // 047e0
        vcc = ex && (0.0f > asfloat(v34)); // 047f0
        if (ex) v34 = asuint(fmul(asfloat(v43), asfloat(v47))); // 047f4
    }
    // ---- exchange count 1: s_bcnt1 of vcc at 047f8. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[1u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_1 = xcount[1u * 2u + (gi >> 6u)];
    if (live) {
        s0 = xc_1; scc = s0 != 0u; // s_bcnt1 over the console wave: exchange count 1 // 047f8
        j_04c94 = j_04c94 || (!scc); live = !(!scc); // 047fc
    }
    if (live) {
        if (ex) v35 = asuint(fadd(asfloat(v37), asfloat(v42))); // 04800
        s33 = 0x4u; // 04804
    }
    [loop] for (;;) { // the loop 04808-04c90 (back edge at 04c90)
    bool again_04808 = false;
    live = live || j_04808; j_04808 = false; // 04808
    if (live) {
        heap15 = s32; // the heap view at that byte offset // 04808
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v10))); // 04810
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v33))); // 04814
        s0 = 0x1b6u; // 04818
        s1 = 0xc00000u; // 0481c
        s2 = 0x14000000u; // 04824
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 04828
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 04830
        s3 = 0x0u; // 04838
        m26 = ex; // 0483c
        if (ex) { float4 t = heap_tex(heap15).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v33)), 0.0f); v33 = asuint(t.x); } // 04844
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v37))); // 04850
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v35))); // 04854
        vcc = ex && (0.0f > asfloat(v33)); // 04860
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 04864
        if (ex) v45 = asuint(fmul(asfloat(v29), asfloat(v42))); // 0486c
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v39))); // 04870
        if (ex) v39 = 0x7fffffffu & v33; // 04874
        if (ex) v33 = vcc ? v26 : v45; // 0487c
        ex = ex && (0xffffffffu == v31); // 04880
        j_048e8 = j_048e8 || (!ex); live = !(!ex); // 04884
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v39))); // 04890
        if (ex) v46 = vcc ? v28 : v36; // 04894
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v37))); // 04898
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 048a0
        m0 = ex; // 048a8
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 048b0
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 048b4
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 048b8
        if (ex) v45 = 0x3f800000u; // 048bc
        ex = ex && (asfloat(v47) < asfloat(v46)); // 048c0
        vcc = ex && (asfloat(v39) < asfloat(v37)); // 048c8
        if (ex) v37 = vcc ? asuint(0.0f) : asuint(-1.0f); // 048cc
        if (ex) v45 = asuint(fadd(fmul(asfloat(v37), asfloat(v33)), 1.0f)); // 048d4
        ex = m0; // 048e0
    }
    live = live || j_048e8; j_048e8 = false; // 048e8
    if (live) {
        ex = m26 && !ex; scc = ex; // 048e8
        if (ex) v37 = asuint(fsub(asfloat(v37), asfloat(v39))); // 048f0
        if (ex) v39 = asuint(fmul(asfloat(v27), asfloat(v42))); // 048f4
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 048f8
        if (ex) v37 = asuint(fadd(fmul(asfloat(v27), asfloat(v42)), asfloat(v37))); // 048fc
        vcc = ex && (abs(asfloat(v37)) < asfloat(v39)); // 04900
        if (ex) v45 = vcc ? v33 : 0x3f800000u; // 04908
        ex = m26; // 04910
        heap16 = s32; // the heap view at that byte offset // 04914
        if (ex) v33 = asuint(fadd(asfloat(v44), asfloat(v41))); // 0491c
        if (ex) v37 = asuint(fadd(asfloat(v43), asfloat(v40))); // 04920
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v43))); // 04924
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v44))); // 04928
        s0 = 0x1b6u; // 0492c
        s1 = 0xc00000u; // 04930
        s2 = 0x14000000u; // 04938
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v40)), asfloat(v37))); // 0493c
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v33))); // 04944
        s3 = 0x0u; // 0494c
        if (ex) v35 = asuint(fadd(asfloat(v10), asfloat(v35))); // 04950
        m26 = ex; // 04954
        if (ex) { float4 t = heap_tex(heap16).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v39), asfloat(v43)), 0.0f); v44 = asuint(t.x); } // 0495c
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v10))); // 04968
        if (ex) v10 = asuint(fmul(asfloat(v34), asfloat(v45))); // 0496c
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v42))); // 04970
        vcc = ex && (0.0f > asfloat(v44)); // 04978
        if (ex) v45 = 0x7fffffffu & v44; // 0497c
        if (ex) v43 = vcc ? 0x3f800000u : 0x0u; // 04984
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v43))); // 0498c
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v35))); // 04990
        if (ex) v42 = vcc ? v26 : v46; // 04998
        ex = ex && (0xffffffffu == v31); // 0499c
        j_04a08 = j_04a08 || (!ex); live = !(!ex); // 049a0
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 049b0
        if (ex) v46 = vcc ? v28 : v36; // 049b4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v43))); // 049b8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 049c0
        m0 = ex; // 049c8
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 049d0
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 049d4
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 049d8
        if (ex) v44 = 0x3f800000u; // 049dc
        ex = ex && (asfloat(v47) < asfloat(v46)); // 049e0
        vcc = ex && (asfloat(v45) < asfloat(v43)); // 049e8
        if (ex) v43 = vcc ? asuint(0.0f) : asuint(-1.0f); // 049ec
        if (ex) v44 = asuint(fadd(fmul(asfloat(v43), asfloat(v42)), 1.0f)); // 049f4
        ex = m0; // 04a00
    }
    live = live || j_04a08; j_04a08 = false; // 04a08
    if (live) {
        ex = m26 && !ex; scc = ex; // 04a08
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v45))); // 04a10
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v34))); // 04a14
        if (ex) v42 = asuint(fsub(1.0f, asfloat(v42))); // 04a18
        if (ex) v43 = asuint(fadd(fmul(asfloat(v27), asfloat(v34)), asfloat(v43))); // 04a1c
        vcc = ex && (abs(asfloat(v43)) < asfloat(v44)); // 04a20
        if (ex) v44 = vcc ? v42 : 0x3f800000u; // 04a28
        ex = m26; // 04a30
        heap17 = s32; // the heap view at that byte offset // 04a34
        if (ex) v33 = asuint(fadd(asfloat(v41), asfloat(v33))); // 04a3c
        if (ex) v37 = asuint(fadd(asfloat(v40), asfloat(v37))); // 04a40
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v41))); // 04a44
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v40))); // 04a48
        s0 = 0x1b6u; // 04a4c
        s1 = 0xc00000u; // 04a50
        s2 = 0x14000000u; // 04a58
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v33))); // 04a5c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 04a64
        s3 = 0x0u; // 04a6c
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 04a70
        m26 = ex; // 04a74
        if (ex) { float4 t = heap_tex(heap17).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v40), asfloat(v41)), 0.0f); v45 = asuint(t.x); } // 04a7c
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v35))); // 04a88
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v39))); // 04a8c
        if (ex) v35 = asuint(fmul(asfloat(v10), asfloat(v44))); // 04a90
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v34))); // 04a94
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v40))); // 04a98
        vcc = ex && (0.0f > asfloat(v45)); // 04aa4
        if (ex) v34 = 0x7fffffffu & v45; // 04aa8
        if (ex) v46 = vcc ? 0x3f800000u : 0x0u; // 04ab0
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 04ab8
        if (ex) v10 = vcc ? v26 : v46; // 04abc
        ex = ex && (0xffffffffu == v31); // 04ac0
        j_04b28 = j_04b28 || (!ex); live = !(!ex); // 04ac4
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v34))); // 04ad0
        if (ex) v46 = vcc ? v28 : v36; // 04ad4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v44))); // 04ad8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04ae0
        m0 = ex; // 04ae8
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 04af0
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04af4
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 04af8
        if (ex) v45 = 0x3f800000u; // 04afc
        ex = ex && (asfloat(v47) < asfloat(v46)); // 04b00
        vcc = ex && (asfloat(v34) < asfloat(v44)); // 04b08
        if (ex) v34 = vcc ? asuint(0.0f) : asuint(-1.0f); // 04b0c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v34), asfloat(v10)), 1.0f)); // 04b14
        ex = m0; // 04b20
    }
    live = live || j_04b28; j_04b28 = false; // 04b28
    if (live) {
        ex = m26 && !ex; scc = ex; // 04b28
        if (ex) v34 = asuint(fsub(asfloat(v44), asfloat(v34))); // 04b30
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v39))); // 04b34
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 04b38
        if (ex) v34 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v34))); // 04b3c
        vcc = ex && (abs(asfloat(v34)) < asfloat(v44)); // 04b40
        if (ex) v45 = vcc ? v10 : 0x3f800000u; // 04b48
        ex = m26; // 04b50
        heap18 = s32; // the heap view at that byte offset // 04b54
        if (ex) v34 = asuint(fadd(asfloat(v43), asfloat(v33))); // 04b5c
        if (ex) v44 = asuint(fadd(asfloat(v42), asfloat(v37))); // 04b60
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v42))); // 04b64
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v43))); // 04b68
        s0 = 0x1b6u; // 04b6c
        s1 = 0xc00000u; // 04b70
        s2 = 0x14000000u; // 04b78
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v44))); // 04b7c
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v34))); // 04b84
        s3 = 0x0u; // 04b8c
        if (ex) v40 = asuint(fadd(asfloat(v41), asfloat(v40))); // 04b90
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 04b94
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 04b98
        m26 = ex; // 04b9c
        if (ex) { float4 t = heap_tex(heap18).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v42)), 0.0f); v43 = asuint(t.x); } // 04ba4
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v41))); // 04bb0
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v40))); // 04bb4
        vcc = ex && (0.0f > asfloat(v43)); // 04bc0
        if (ex) v43 = 0x7fffffffu & v43; // 04bc4
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 04bcc
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v42))); // 04bd4
        if (ex) v42 = asuint(fmul(asfloat(v35), asfloat(v45))); // 04bd8
        if (ex) v35 = vcc ? v26 : v46; // 04bdc
        ex = ex && (0xffffffffu == v31); // 04be0
        j_04c48 = j_04c48 || (!ex); live = !(!ex); // 04be4
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v43))); // 04bf0
        if (ex) v46 = vcc ? v28 : v36; // 04bf4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v41))); // 04bf8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04c00
        m0 = ex; // 04c08
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 04c10
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04c14
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 04c18
        if (ex) v45 = 0x3f800000u; // 04c1c
        ex = ex && (asfloat(v47) < asfloat(v46)); // 04c20
        vcc = ex && (asfloat(v43) < asfloat(v41)); // 04c28
        if (ex) v41 = vcc ? asuint(0.0f) : asuint(-1.0f); // 04c2c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v41), asfloat(v35)), 1.0f)); // 04c34
        ex = m0; // 04c40
    }
    live = live || j_04c48; j_04c48 = false; // 04c48
    if (live) {
        ex = m26 && !ex; scc = ex; // 04c48
        if (ex) v41 = asuint(fsub(asfloat(v41), asfloat(v43))); // 04c50
        if (ex) v43 = asuint(fmul(asfloat(v27), asfloat(v39))); // 04c54
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 04c58
        if (ex) v41 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v41))); // 04c5c
        vcc = ex && (abs(asfloat(v41)) < asfloat(v43)); // 04c60
        if (ex) v45 = vcc ? v35 : 0x3f800000u; // 04c68
        ex = m26; // 04c70
        { int a = int(s33), b = int(0x1u); int r = a + b; s0 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 04c74
        if (ex) v35 = asuint(fadd(asfloat(v37), asfloat(v40))); // 04c78
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v34))); // 04c7c
        if (ex) v40 = asuint(fadd(asfloat(v33), asfloat(v44))); // 04c80
        if (ex) v34 = asuint(fmul(asfloat(v42), asfloat(v45))); // 04c84
        { int a = int(s0), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 04c88
        scc = s33 == 0xcu; // 04c8c
        again_04808 = !scc; // 04c90
    }
    if (!again_04808) break;
    } // the loop 04808
    live = live || j_04c94; j_04c94 = false; // 04c94
    if (live) {
        ex = m24; // 04c94
        if (ex) v10 = asuint(fadd(-1.0f, asfloat(v34))); // 04c98
        if (ex) v9 = asuint(saturate(fmul(asfloat(v9), asfloat(v24)))); // 04c9c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v23), asfloat(v10)), 1.0f)); // 04ca4
        if (ex) v23 = asuint(fsub(asfloat(v34), asfloat(v10))); // 04cac
        if (ex) v10 = asuint(saturate(fadd(fmul(asfloat(v9), asfloat(v23)), asfloat(v10)))); // 04cb0
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v10))); // 04cb8
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v10))); // 04cbc
    }
    live = live || j_04cc0; j_04cc0 = false; // 04cc0
    if (live) {
        ex = m28; // 04cc0
        if (ex) v9 = asuint(fsub(1.0f, asfloat(v11))); // 04ccc
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v15))); // 04cd0
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v8))); // 04cd4
        if (ex) v24 = asuint(fsub(1.0f, asfloat(v32))); // 04cd8
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v30))); // 04cdc
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 04ce4
        if (ex) v11 = asuint(fmad(asfloat(s0), asfloat(v9), asfloat(v11))); // 04cf0
        if (ex) v15 = asuint(fadd(fmul(asfloat(s0), asfloat(v10)), asfloat(v15))); // 04cf4
        if (ex) v8 = asuint(fmad(asfloat(s0), asfloat(v23), asfloat(v8))); // 04cf8
        if (ex) v32 = asuint(fmad(asfloat(s0), asfloat(v24), asfloat(v32))); // 04cfc
        if (ex) v30 = asuint(fmad(asfloat(s0), asfloat(v25), asfloat(v30))); // 04d00
    }
    live = live || j_04d04; j_04d04 = false; // 04d04
    if (live) {
        ex = m64; // 04d04
    }
    live = live || j_04d08; j_04d08 = false; // 04d08
    if (live) {
        ex = m62 && !ex; scc = ex; // 04d08
        j_0890c = j_0890c || (!ex); live = !(!ex); // 04d0c
    }
    if (live) {
        if (ex) v7 = v26 >> (0x6u & 31u); // 04d18
        vcc = ex && (0.0f == asfloat(v39)); // 04d34
        if (ex) v7 = 0x1u & v7; // 04d38
        if (ex) v11 = 0x3f800000u; // 04d3c
        m0 = ex && (0x1u == v7); // 04d40
        vcc = vcc && m0; scc = vcc; // 04d48
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v36, v5), 0)); v7 = asuint(t.x); } // 04d50
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s2 = view_dword(w, 0u); } // 04d5c
        { uint2 w = cbv_at(e_1_120, 280u); s28 = view_dword(w, 0u); } // 04d64
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04d70
        s3 = s28 >> (0x1u & 31u); scc = s3 != 0u; // 04d7c
        s3 = 0x1u & s3; scc = s3 != 0u; // 04d80
        scc = s3 == 0x1u; // 04d84
        m64 = scc ? ex : false; // 04d88
        if (ex) v7 = asuint(fsub(asfloat(s91), asfloat(v7))); // 04d90
        if (ex) v7 = asuint(rcp_(asfloat(v7))); // 04d94
        if (ex) v7 = asuint(fmul(asfloat(s2), asfloat(v7))); // 04d98
        if (ex) v39 = vcc ? v7 : v9; // 04d9c
        vcc = ex && !m58; scc = vcc; // 04da0
        if (ex) v7 = asuint(fadd(fmul(asfloat(v41), asfloat(v39)), asfloat(s20))); // 04da4
        if (ex) v8 = asuint(fadd(fmul(asfloat(v43), asfloat(v39)), asfloat(s21))); // 04dac
        if (ex) v15 = asuint(fadd(fmul(asfloat(v40), asfloat(v39)), asfloat(s22))); // 04db4
        if (ex) v54 = asuint(fadd(0.0f, asfloat(v7))); // 04dbc
        if (ex) v55 = asuint(fadd(0.0f, asfloat(v8))); // 04dc0
        if (ex) v56 = asuint(fadd(0.0f, asfloat(v15))); // 04dc4
        j_04efc = j_04efc || (!vcc); live = !(!vcc); // 04dc8
    }
    if (live) {
        if (ex) v49 = 0x0u; // 04ddc
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 04de4
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 04dec
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 04df4
        if (ex) v7 = asuint(fmul(asfloat(s8), asfloat(v54))); // 04e00
        if (ex) v11 = asuint(fmul(asfloat(s12), asfloat(v54))); // 04e04
        if (ex) v15 = asuint(fmul(asfloat(s0), asfloat(v54))); // 04e08
        if (ex) v7 = asuint(fadd(fmul(asfloat(s9), asfloat(v55)), asfloat(v7))); // 04e0c
        if (ex) v11 = asuint(fadd(fmul(asfloat(s13), asfloat(v55)), asfloat(v11))); // 04e10
        if (ex) v15 = asuint(fadd(fmul(asfloat(s1), asfloat(v55)), asfloat(v15))); // 04e14
        if (ex) v7 = asuint(fadd(fmul(asfloat(s10), asfloat(v56)), asfloat(v7))); // 04e18
        if (ex) v11 = asuint(fadd(fmul(asfloat(s14), asfloat(v56)), asfloat(v11))); // 04e1c
        if (ex) v15 = asuint(fadd(fmul(asfloat(s2), asfloat(v56)), asfloat(v15))); // 04e20
        if (ex) v8 = asuint(fadd(asfloat(s11), asfloat(v7))); // 04e24
        if (ex) v11 = asuint(fadd(asfloat(s15), asfloat(v11))); // 04e28
        if (ex) v7 = asuint(fadd(asfloat(s3), asfloat(v15))); // 04e2c
        if (ex) v15 = 0x3f800000u; // 04e30
        if (ex) v50 = asuint(fadd(fmul(asfloat(v8), 2.0f), -1.0f)); // 04e34
        if (ex) v51 = asuint(fadd(fmul(asfloat(v11), 2.0f), -1.0f)); // 04e3c
        m0 = ex && (!(abs(asfloat(v50)) > 1.0f)); // 04e48
        m2 = ex && (!(abs(asfloat(v51)) > 1.0f)); // 04e50
        if (ex) v30 = 0x7fffffffu & v50; // 04e58
        if (ex) v32 = 0x7fffffffu & v51; // 04e60
        if (ex) v50 = v49; // 04e68
        if (ex) v51 = v49; // 04e6c
        m0 = m0 && m2; scc = m0; // 04e70
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 04e74
        j_04ec8 = j_04ec8 || (!ex); live = !(!ex); // 04e78
    }
    if (live) {
        if (ex) v15 = 0x3f800000u; // 04e84
        s0 = 0x92u; // 04e88
        s1 = 0xc00000u; // 04e8c
        s2 = 0x14500000u; // 04e94
        s3 = 0x0u; // 04e9c
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v8), asfloat(v11)), asfloat(v15)); v49 = asuint(t.x); v50 = asuint(t.y); v51 = asuint(t.z); } // 04ea4
        if (ex) v8 = asuint(vmax(asfloat(v30), asfloat(v32))); // 04eb0
        if (ex) v8 = asuint(fadd(-0.9f, asfloat(v8))); // 04eb4
        if (ex) v15 = asuint(saturate(fmul(10.0f, asfloat(v8)))); // 04ebc
    }
    live = live || j_04ec8; j_04ec8 = false; // 04ec8
    if (live) {
        ex = m18; // 04ec8
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v50)), fneg(asfloat(v49)))); // 04ed0
        if (ex) v8 = asuint(vmax(0.0f, asfloat(v7))); // 04ed8
        if (ex) v7 = asuint(vmin(asfloat(v51), asfloat(v8))); // 04edc
        if (ex) v7 = asuint(fmul(-1.442695f, asfloat(v7))); // 04ee0
        if (ex) v7 = asuint(exp2_(asfloat(v7))); // 04ee8
        if (ex) v11 = asuint(saturate(fadd(asfloat(s17), asfloat(v7)))); // 04eec
        if (ex) v8 = asuint(fsub(asfloat(s16), asfloat(v11))); // 04ef4
        if (ex) v11 = asuint(fadd(fmul(asfloat(v15), asfloat(v8)), asfloat(v11))); // 04ef8
    }
    live = live || j_04efc; j_04efc = false; // 04efc
    if (live) {
        if (ex) v7 = uint(int(asfloat(v38))); // 04f04
        if (ex) v53 = uint(int(asfloat(v6))); // 04f08
        if (ex) v8 = 0x0u; // 04f0c
        if (ex) v57 = asuint(fmul(asfloat(v47), asfloat(v39))); // 04f18
        if (ex) v50 = 0x3fu & v7; // 04f1c
        if (ex) v49 = 0x3fu & v53; // 04f20
        s51 = s28 & 0x2u; scc = s51 != 0u; // 04f24
        vcc = ex && (0x0u == v37); // 04f28
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v39))); // 04f2c
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v50, v49, v8), 0)); v15 = asuint(t.x); } // 04f34
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 04f44
        if (ex) v30 = asuint(float(s8 & 0xffu)); // 04f48
        { uint2 w = cbv_at(e_1_e0, 136u); s66 = view_dword(w, 0u); s67 = view_dword(w, 1u); } // 04f4c
        { uint2 w = cbv_at(e_1_e0, 336u); s52 = view_dword(w, 0u); s53 = view_dword(w, 1u); s54 = view_dword(w, 2u); s55 = view_dword(w, 3u); } // 04f54
        { uint2 w = cbv_at(e_1_e0, 452u); s0 = view_dword(w, 0u); } // 04f5c
        if (ex) v51 = asuint(fmul(0.25f, asfloat(s55))); // 04f68
        scc = s0 != 0x0u; // 04f74
        m0 = ex && (0.0f < asfloat(v52)); // 04f78
        m70 = scc ? ex : false; // 04f80
        scc = s66 != 0x0u; // 04f84
        s53 = v51; // v_readfirstlane: this lane (made from scalars) // 04f88
        m68 = scc ? ex : false; // 04f8c
        m2 = vcc && m0; scc = m2; // 04f90
        if (ex) v15 = asuint(fadd(fmul(0.618034f, asfloat(v30)), asfloat(v15))); // 04f98
        if (ex) v30 = asuint(fmul(0.618034f, asfloat(v30))); // 04fa0
        if (ex) v38 = asuint(fract_(asfloat(v15))); // 04fa8
        s55 = v30; // v_readfirstlane: this lane (made from scalars) // 04fac
        if (ex) v15 = asuint(fadd(asfloat(v38), asfloat(v38))); // 04fb0
        if (ex) v15 = asuint(fmul(3.1415927f, asfloat(v15))); // 04fb4
        if (ex) v32 = asuint(fmul(0.15915494f, asfloat(v15))); // 04fbc
        if (ex) v32 = asuint(trunc_(asfloat(v32))); // 04fc0
        if (ex) v15 = asuint(fadd(fmul(asfloat(v15), 0.15915494f), fneg(asfloat(v32)))); // 04fc4
        if (ex) v32 = asuint(fmul(asfloat(v45), asfloat(v39))); // 04fcc
        if (ex) v47 = asuint(sin_turns(asfloat(v15))); // 04fd0
        if (ex) v51 = asuint(cos_turns(asfloat(v15))); // 04fd4
        if (ex) v15 = v8; // 04fd8
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 04fdc
        j_05034 = j_05034 || (!ex); live = !(!ex); // 04fe0
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v42 * STRIDE_0_260 + 12u); v8 = view_dword(w, 0u); } // 04ff8
        if (ex) v8 = v8 >> (0x10u & 31u); // 05004
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v8 * STRIDE_0_60 + 24u); v8 = view_dword(w, 0u); } // 05008
        if (ex) v30 = 0x300000u & v8; // 05014
        if (ex) v15 = bfe_u32(v8, 0x14u, 0x1u); // 0501c
        vcc = ex && (0x200000u == v30); // 05024
        if (ex) v8 = vcc ? 0x1u : 0x0u; // 0502c
    }
    live = live || j_05034; j_05034 = false; // 05034
    if (live) {
        ex = m2; // 05034
        m2 = ex && (0x0u != v15); // 05040
        if (ex) v30 = 0x3f800000u; // 05048
        if (ex) v42 = 0x0u; // 0504c
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 05054
        scc = s8 != 0x0u; // 05060
        j_06840 = j_06840 || (!scc); live = !(!scc); // 05064
    }
    if (live) {
        if (ex) v15 = asuint(fmul(asfloat(v25), asfloat(v43))); // 05070
        if (ex) v30 = asuint(vmin(abs(asfloat(v48)), asfloat(s90))); // 05074
        vcc = ex && (0x6u != v44); // 0507c
        if (ex) v15 = asuint(fadd(fmul(asfloat(v23), fneg(asfloat(v41))), fneg(asfloat(v15)))); // 05080
        if (ex) v30 = asuint(fmul(0.5f, asfloat(v30))); // 05088
        if (ex) v15 = asuint(fadd(fmul(asfloat(v40), fneg(asfloat(v24))), asfloat(v15))); // 0508c
        if (ex) v40 = asuint(fmul(asfloat(s89), -0.5f)); // 05094
        if (ex) v30 = vcc ? v30 : 0x0u; // 0509c
        vcc = ex && m70; scc = vcc; // 050a0
        if (ex) v15 = asuint(fmul(asfloat(v48), asfloat(v15))); // 050a4
        { uint2 w = cbv_at(e_1_e0, 80u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); } // 050ac
        { uint2 w = cbv_at(e_1_e0, 144u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 050b4
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 050c0
        if (ex) v15 = asuint(med3_f32(asfloat(v15), asfloat(v40), asfloat(s90))); // 050c8
        if (ex) v40 = asuint(fmul(asfloat(s75), asfloat(v38))); // 050d0
        m14 = ex && (0x0u != v8); // 050d4
        if (ex) v41 = asuint(fadd(fmul(1.5f, abs(asfloat(v15))), asfloat(v30))); // 050dc
        if (ex) v30 = asuint(fadd(fmul(asfloat(s54), asfloat(s33)), asfloat(v40))); // 050e8
        if (ex) v44 = asuint(fadd(fmul(asfloat(s54), asfloat(s34)), asfloat(v40))); // 050f0
        if (ex) v8 = asuint(fadd(fmul(asfloat(s54), asfloat(s32)), asfloat(v40))); // 050f8
        if (ex) v40 = asuint(fadd(fmul(asfloat(s8), asfloat(v46)), asfloat(s16))); // 05104
        if (ex) v42 = asuint(fadd(fmul(asfloat(s9), asfloat(v57)), asfloat(s17))); // 0510c
        if (ex) v45 = s32; // 05114
        if (ex) v43 = asuint(fadd(fmul(asfloat(s10), asfloat(v32)), asfloat(s18))); // 05118
        if (ex) v15 = asuint(fsub(0.5f, asfloat(v8))); // 05120
        if (ex) v30 = asuint(fsub(0.5f, asfloat(v30))); // 05124
        if (ex) v44 = asuint(fsub(0.5f, asfloat(v44))); // 05128
        if (ex) v8 = asuint(vmax(abs(asfloat(v40)), abs(asfloat(v42)))); // 0512c
        j_05158 = j_05158 || (!vcc); live = !(!vcc); // 05134
    }
    if (live) {
        if (ex) v48 = asuint(fadd(-0.5f, asfloat(v43))); // 05138
        if (ex) v48 = asuint(fadd(-0.4f, abs(asfloat(v48)))); // 0513c
        if (ex) v48 = asuint(vmax(0.0f, asfloat(v48))); // 05148
        if (ex) v48 = asuint(fmul(5.0000005f, asfloat(v48))); // 0514c
        if (ex) v8 = asuint(vmax(asfloat(v48), asfloat(v8))); // 05154
    }
    live = live || j_05158; j_05158 = false; // 05158
    if (live) {
        if (ex) v61 = 0x8u; // 05158
        m12 = ex; // 0515c
        ex = ex && (asfloat(v8) < asfloat(v15)); // 05160
        j_051dc = j_051dc || (!ex); live = !(!ex); // 05164
    }
    if (live) {
        if (ex) v15 = 0xffffffffu; // 05170
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 05178
        scc = s8 != 0x3f800000u; // 05184
        j_051d0 = j_051d0 || (!scc); live = !(!scc); // 05188
    }
    if (live) {
        if (ex) v15 = uint(asfloat(s76)); // 0518c
        if (ex) v15 = v15 * v53; // 05198
        if (ex) v15 = v15 + v7; // 051a0
        if (ex) v48 = v15 >> (0x5u & 31u); // 051a4
        if (ex) v15 = 0x1u << (v15 & 31u); // 051a8
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v48 * STRIDE_0_220 + 0u); v48 = view_dword(w, 0u); } // 051b4
        if (ex) v15 = v15 & v48; // 051c0
        vcc = ex && (0x0u != v15); // 051c4
        if (ex) v15 = vcc ? 0xffffffffu : 0x0u; // 051c8
    }
    live = live || j_051d0; j_051d0 = false; // 051d0
    if (live) {
        vcc = ex && (0xffffffffu == v15); // 051d0
        if (ex) v61 = vcc ? 0x9u : 0x8u; // 051d4
    }
    live = live || j_051dc; j_051dc = false; // 051dc
    if (live) {
        ex = m12; // 051dc
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 051e0
        { uint2 w = cbv_at(e_1_e0, 208u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); s28 = view_dword(w, 4u); s29 = view_dword(w, 5u); s30 = view_dword(w, 6u); s31 = view_dword(w, 7u); s32 = view_dword(w, 8u); s33 = view_dword(w, 9u); s34 = view_dword(w, 10u); s35 = view_dword(w, 11u); s36 = view_dword(w, 12u); s37 = view_dword(w, 13u); s38 = view_dword(w, 14u); s39 = view_dword(w, 15u); } // 051ec
        vcc = ex && m70; scc = vcc; // 051f4
        if (ex) v48 = asuint(fadd(fmul(asfloat(v46), asfloat(s20)), asfloat(s28))); // 051fc
        if (ex) v52 = asuint(fadd(fmul(asfloat(v57), asfloat(s21)), asfloat(s29))); // 05204
        if (ex) v58 = asuint(fadd(fmul(asfloat(v32), asfloat(s22)), asfloat(s30))); // 0520c
        if (ex) v15 = asuint(vmax(abs(asfloat(v48)), abs(asfloat(v52)))); // 05214
        j_05240 = j_05240 || (!vcc); live = !(!vcc); // 0521c
    }
    if (live) {
        if (ex) v59 = asuint(fadd(-0.5f, asfloat(v58))); // 05220
        if (ex) v59 = asuint(fadd(-0.4f, abs(asfloat(v59)))); // 05224
        if (ex) v59 = asuint(vmax(0.0f, asfloat(v59))); // 05230
        if (ex) v59 = asuint(fmul(5.0000005f, asfloat(v59))); // 05234
        if (ex) v15 = asuint(vmax(asfloat(v59), asfloat(v15))); // 0523c
    }
    live = live || j_05240; j_05240 = false; // 05240
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 05240
        { uint2 w = cbv_at(e_1_e0, 208u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); s36 = view_dword(w, 8u); s37 = view_dword(w, 9u); s38 = view_dword(w, 10u); s39 = view_dword(w, 11u); s40 = view_dword(w, 12u); s41 = view_dword(w, 13u); s42 = view_dword(w, 14u); s43 = view_dword(w, 15u); } // 0524c
        if (ex) v62 = 0x2u | v61; // 05254
        vcc = ex && (asfloat(v15) < asfloat(v30)); // 05258
        if (ex) v63 = vcc ? v62 : v61; // 0525c
        vcc = ex && m70; scc = vcc; // 05260
        if (ex) v59 = asuint(fadd(fmul(asfloat(v46), asfloat(s24)), asfloat(s36))); // 05268
        if (ex) v60 = asuint(fadd(fmul(asfloat(v57), asfloat(s25)), asfloat(s37))); // 05270
        if (ex) v61 = asuint(fadd(fmul(asfloat(v32), asfloat(s26)), asfloat(s38))); // 05278
        if (ex) v30 = asuint(vmax(abs(asfloat(v59)), abs(asfloat(v60)))); // 05280
        j_052ac = j_052ac || (!vcc); live = !(!vcc); // 05288
    }
    if (live) {
        if (ex) v62 = asuint(fadd(-0.5f, asfloat(v61))); // 0528c
        if (ex) v62 = asuint(fadd(-0.4f, abs(asfloat(v62)))); // 05290
        if (ex) v62 = asuint(vmax(0.0f, asfloat(v62))); // 0529c
        if (ex) v62 = asuint(fmul(5.0000005f, asfloat(v62))); // 052a0
        if (ex) v30 = asuint(vmax(asfloat(v62), asfloat(v30))); // 052a8
    }
    live = live || j_052ac; j_052ac = false; // 052ac
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 052ac
        { uint2 w = cbv_at(e_1_e0, 208u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 052b4
        if (ex) v64 = 0x4u | v63; // 052bc
        m8 = ex && (asfloat(v30) < asfloat(v44)); // 052c0
        vcc = ex && m70; scc = vcc; // 052c8
        if (ex) v44 = m8 ? v64 : v63; // 052cc
        if (ex) v62 = s46; // 052d8
        if (ex) v46 = asuint(fadd(fmul(asfloat(v46), asfloat(s28)), asfloat(s44))); // 052dc
        if (ex) v57 = asuint(fadd(fmul(asfloat(v57), asfloat(s29)), asfloat(s45))); // 052e4
        if (ex) v62 = asuint(fadd(fmul(asfloat(s30), asfloat(v32)), asfloat(v62))); // 052ec
        if (ex) v32 = asuint(vmax(abs(asfloat(v46)), abs(asfloat(v57)))); // 052f0
        j_0531c = j_0531c || (!vcc); live = !(!vcc); // 052f8
    }
    if (live) {
        if (ex) v63 = asuint(fadd(-0.5f, asfloat(v62))); // 052fc
        if (ex) v63 = asuint(fadd(-0.4f, abs(asfloat(v63)))); // 05300
        if (ex) v63 = asuint(vmax(0.0f, asfloat(v63))); // 0530c
        if (ex) v63 = asuint(fmul(5.0000005f, asfloat(v63))); // 05310
        if (ex) v32 = asuint(vmax(asfloat(v63), asfloat(v32))); // 05318
    }
    live = live || j_0531c; j_0531c = false; // 0531c
    if (live) {
        if (ex) v64 = firstbitlow(v44); // 0532c
        if (ex) v65 = asuint(fadd(-35.0f, asfloat(v39))); // 05338
        if (ex) v69 = asuint(rcp_(asfloat(s52))); // 05340
        if (ex) v44 = 0x9u + v64; // 05344
        m12 = ex && (0x2u == v64); // 05348
        if (ex) v65 = asuint(saturate(fmul(-0.05f, asfloat(v65)))); // 05350
        if (ex) v68 = asuint(float(int(v64))); // 0535c
        vcc = ex && (0x3u == v64); // 05360
        if (ex) v65 = asuint(fadd(asfloat(v65), asfloat(v65))); // 05364
        if (ex) v65 = asuint(fadd(fmul(asfloat(v68), asfloat(v65)), 1.0f)); // 05368
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 05374
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v44 * 16u + 8u); v44 = view_dword(w, 0u); } // 0537c
        { uint2 w = cbv_at(e_1_120, 292u); s31 = view_dword(w, 0u); } // 05388
        { uint2 w = cbv_at(e_1_e0, 272u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 05390
        { uint2 w = cbv_at(e_1_e0, 304u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 05398
        m10 = ex && (0x1u == v64); // 053a4
        if (ex) v40 = m10 ? v48 : v40; // 053ac
        if (ex) v58 = m10 ? v58 : v43; // 053b4
        if (ex) v42 = m10 ? v52 : v42; // 053bc
        if (ex) v48 = asuint(rcp_(asfloat(v65))); // 053c4
        if (ex) v40 = m12 ? v59 : v40; // 053c8
        if (ex) v58 = m12 ? v61 : v58; // 053d0
        if (ex) v42 = m12 ? v60 : v42; // 053d8
        if (ex) v59 = asuint(fadd(0.5f, asfloat(v68))); // 053e0
        if (ex) v63 = asuint(fmul(asfloat(s29), asfloat(v25))); // 053e4
        if (ex) v61 = vcc ? v46 : v40; // 053e8
        if (ex) v58 = vcc ? v62 : v58; // 053ec
        if (ex) v42 = vcc ? v57 : v42; // 053f0
        if (ex) v66 = s21; // 053f8
        if (ex) v63 = asuint(fadd(fmul(asfloat(s28), asfloat(v23)), asfloat(v63))); // 053fc
        if (ex) v67 = s17; // 05400
        if (ex) v70 = s25; // 05404
        if (ex) v40 = asuint(fmul(0.25f, asfloat(v59))); // 05408
        if (ex) v66 = m10 ? v66 : s20; // 05410
        if (ex) v63 = asuint(fadd(fmul(asfloat(s30), asfloat(v24)), asfloat(v63))); // 05418
        if (ex) v67 = m10 ? v67 : s16; // 0541c
        if (ex) v70 = m10 ? v70 : s24; // 05424
        if (ex) v57 = asuint(fmul(asfloat(v41), asfloat(v48))); // 0542c
        if (ex) v66 = m12 ? s22 : v66; // 05430
        if (ex) v71 = asuint(saturate(fadd(asfloat(v63), 1.0f))); // 05438
        if (ex) v67 = m12 ? s18 : v67; // 05440
        if (ex) v52 = m12 ? s26 : v70; // 05448
        m8 = ex && (0.0f < asfloat(v63)); // 05450
        if (ex) v65 = vcc ? s23 : v66; // 05458
        if (ex) v66 = asuint(fmul(asfloat(v71), asfloat(v69))); // 05460
        if (ex) v43 = vcc ? s19 : v67; // 05464
        if (ex) v52 = vcc ? s27 : v52; // 0546c
        m16 = ex && (0x0u == v64); // 05474
        scc = s31 != 0x0u; // 0547c
        if (ex) v40 = asuint(fadd(fmul(0.25f, asfloat(v42)), asfloat(v40))); // 05480
        if (ex) v60 = asuint(fadd(fmul(asfloat(v65), asfloat(v66)), asfloat(v43))); // 05488
        if (ex) v41 = asuint(fadd(0.5f, asfloat(v61))); // 05490
        m40 = scc ? ex : false; // 05494
        m14 = m14 && m8; scc = m14; // 05498
        if (ex) v46 = asuint(vmin(asfloat(v60), asfloat(v52))); // 0549c
        if (ex) v52 = v43; // 054a0
        m14 = m16 && m14; scc = m14; // 054a4
        if (ex) v48 = asuint(fmul(asfloat(v38), asfloat(v46))); // 054a8
        if (ex) v42 = asuint(fadd(fmul(fneg(asfloat(v57)), asfloat(v44)), asfloat(v58))); // 054b0
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 054b8
        if (ex) v52 = asuint(fsub(1.0f, abs(asfloat(v63)))); // 054bc
        if (ex) v52 = asuint(fadd(fmul(7.0f, asfloat(v52)), 2.0f)); // 054c4
        if (ex) v48 = asuint(fadd(fmul(asfloat(v46), asfloat(v52)), asfloat(v48))); // 054d0
        if (ex) v52 = asuint(fmul(asfloat(v43), asfloat(v52))); // 054d4
        ex = m14; // 054d8
        if (ex) v46 = asuint(fadd(asfloat(v52), asfloat(v48))); // 054ec
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v11))); // 054f0
        if (ex) v42 = asuint(fsub(asfloat(v42), asfloat(v46))); // 054f4
        if (ex) v46 = asuint(saturate(fmul(1.3333334f, asfloat(v48)))); // 054f8
        { uint2 w = cbv_at(e_0_860, 1852u); s42 = view_dword(w, 0u); } // 05508
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 05510
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 05518
        s14 = s42 & 0x3u; scc = s14 != 0u; // 05524
        if (ex) v48 = asuint(fsub(asfloat(v56), asfloat(s18))); // 05528
        scc = s14 != 0x0u; // 0552c
        m18 = scc ? ex : false; // 05530
        m14 = ex && (asfloat(s31) > asfloat(v48)); // 05534
        m14 = m14 && m18; scc = m14; // 0553c
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 05540
        j_05818 = j_05818 || (!ex); live = !(!ex); // 05544
    }
    if (live) {
        if (ex) v56 = s30; // 05550
        if (ex) v58 = s29; // 05554
        if (ex) v60 = s28; // 05558
        s18 = s42 & 0x8u; scc = s18 != 0u; // 0555c
        scc = s18 != 0x0u; // 05560
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 05568
        if (ex) v52 = s34; // 05574
        if (ex) v57 = s33; // 05578
        if (ex) v59 = s32; // 0557c
        j_0573c = j_0573c || (!scc); live = !(!scc); // 05580
    }
    if (live) {
        if (ex) v52 = asuint(fsub(asfloat(v54), asfloat(s16))); // 05584
        if (ex) v58 = asuint(fsub(asfloat(v55), asfloat(s17))); // 05588
        s44 = 0x92u; // 05594
        s45 = 0xc00000u; // 05598
        s46 = 0x14500000u; // 055a0
        s47 = 0x0u; // 055a8
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 055b0
        if (ex) v54 = asuint(fmul(asfloat(s22), 0.5f)); // 055bc
        if (ex) v55 = asuint(fmul(asfloat(s23), 0.5f)); // 055c4
        if (ex) v56 = asuint(fadd(fmul(0.5f, asfloat(s22)), asfloat(s20))); // 055cc
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(s23)), asfloat(s21))); // 055d4
        if (ex) v59 = asuint(rcp_(asfloat(s18))); // 055dc
        if (ex) v56 = asuint(fsub(asfloat(v52), asfloat(v56))); // 055e0
        if (ex) v57 = asuint(fsub(asfloat(v58), asfloat(v57))); // 055e4
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 055e8
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 055ec
        if (ex) v54 = asuint(saturate(fmul(abs(asfloat(v56)), asfloat(v54)))); // 055f0
        if (ex) v56 = asuint(rcp_(asfloat(s22))); // 055f8
        if (ex) v55 = asuint(saturate(fmul(abs(asfloat(v57)), asfloat(v55)))); // 055fc
        if (ex) v62 = asuint(vmax(asfloat(v54), asfloat(v55))); // 05604
        if (ex) v54 = asuint(fsub(asfloat(v52), asfloat(s20))); // 05608
        if (ex) v55 = asuint(fsub(asfloat(v58), asfloat(s21))); // 0560c
        if (ex) v52 = asuint(fsub(asfloat(v52), asfloat(s16))); // 05610
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(s17))); // 05614
        if (ex) v62 = asuint(fadd(-0.8f, asfloat(v62))); // 05618
        if (ex) v63 = asuint(fmul(asfloat(v54), asfloat(v56))); // 05620
        if (ex) v54 = asuint(rcp_(asfloat(s23))); // 05624
        if (ex) v52 = asuint(fmul(asfloat(v52), asfloat(v59))); // 05630
        if (ex) v62 = asuint(saturate(fmul(5.0000005f, asfloat(v62)))); // 05634
        if (ex) v59 = asuint(rcp_(asfloat(s19))); // 05640
        if (ex) v65 = asuint(fadd(fmul(fneg(asfloat(v58)), asfloat(v59)), 1.0f)); // 05644
        if (ex) v66 = asuint(fadd(fmul(-2.0f, asfloat(v62)), 3.0f)); // 0564c
        if (ex) v64 = asuint(fadd(fmul(fneg(asfloat(v55)), asfloat(v54)), 1.0f)); // 05654
        if (ex) v66 = asuint(fmul(asfloat(v62), asfloat(v66))); // 0565c
        if (ex) v62 = asuint(fmul(asfloat(v62), asfloat(v66))); // 05660
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v54 = asuint(t.x); v55 = asuint(t.y); v56 = asuint(t.z); v57 = asuint(t.w); } // 05668
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v52), asfloat(v65)), 0.0f); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); v61 = asuint(t.w); } // 05684
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(v54))); // 056a0
        if (ex) v59 = asuint(fsub(asfloat(v59), asfloat(v55))); // 056a4
        if (ex) v60 = asuint(fsub(asfloat(v60), asfloat(v56))); // 056a8
        if (ex) v61 = asuint(fsub(asfloat(v61), asfloat(v57))); // 056ac
        if (ex) v66 = asuint(fadd(fmul(asfloat(v58), asfloat(v62)), asfloat(v54))); // 056b0
        if (ex) v67 = asuint(fadd(fmul(asfloat(v59), asfloat(v62)), asfloat(v55))); // 056b8
        if (ex) v68 = asuint(fadd(fmul(asfloat(v60), asfloat(v62)), asfloat(v56))); // 056c0
        if (ex) v69 = asuint(fadd(fmul(asfloat(v61), asfloat(v62)), asfloat(v57))); // 056c8
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v54 = asuint(t.x); v55 = asuint(t.y); v56 = asuint(t.z); v57 = asuint(t.w); } // 056d4
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v52), asfloat(v65)), 0.0f); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); v61 = asuint(t.w); } // 056f0
        if (ex) v52 = asuint(fsub(asfloat(v58), asfloat(v54))); // 05700
        if (ex) v58 = asuint(fsub(asfloat(v59), asfloat(v55))); // 05704
        if (ex) v59 = asuint(fsub(asfloat(v60), asfloat(v56))); // 05708
        if (ex) v60 = asuint(fsub(asfloat(v61), asfloat(v57))); // 0570c
        if (ex) v54 = asuint(fadd(fmul(asfloat(v52), asfloat(v62)), asfloat(v54))); // 05710
        if (ex) v55 = asuint(fadd(fmul(asfloat(v58), asfloat(v62)), asfloat(v55))); // 05714
        if (ex) v56 = asuint(fadd(fmul(asfloat(v59), asfloat(v62)), asfloat(v56))); // 05718
        if (ex) v61 = asuint(fadd(fmul(asfloat(v60), asfloat(v62)), asfloat(v57))); // 0571c
        if (ex) v59 = asuint(fmul(asfloat(v66), asfloat(v69))); // 05724
        if (ex) v57 = asuint(fmul(asfloat(v67), asfloat(v69))); // 05728
        if (ex) v52 = asuint(fmul(asfloat(v68), asfloat(v69))); // 0572c
        if (ex) v60 = asuint(fmul(asfloat(v54), asfloat(v61))); // 05730
        if (ex) v58 = asuint(fmul(asfloat(v55), asfloat(v61))); // 05734
        if (ex) v56 = asuint(fmul(asfloat(v56), asfloat(v61))); // 05738
    }
    live = live || j_0573c; j_0573c = false; // 0573c
    if (live) {
        s16 = s42 & 0x28u; scc = s16 != 0u; // 0573c
        scc = s16 == 0x28u; // 05740
        j_05760 = j_05760 || (!scc); live = !(!scc); // 05744
    }
    if (live) {
        if (ex) v59 = asuint(fmul(asfloat(s32), asfloat(v59))); // 05748
        if (ex) v57 = asuint(fmul(asfloat(s33), asfloat(v57))); // 0574c
        if (ex) v52 = asuint(fmul(asfloat(s34), asfloat(v52))); // 05750
        if (ex) v60 = asuint(fmul(asfloat(s28), asfloat(v60))); // 05754
        if (ex) v58 = asuint(fmul(asfloat(s29), asfloat(v58))); // 05758
        if (ex) v56 = asuint(fmul(asfloat(s30), asfloat(v56))); // 0575c
    }
    live = live || j_05760; j_05760 = false; // 05760
    if (live) {
        s16 = s42 & 0x10u; scc = s16 != 0u; // 05760
        scc = s16 != 0x0u; // 05764
        j_057b4 = j_057b4 || (!scc); live = !(!scc); // 05768
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 05778
        if (ex) v54 = asuint(fsub(asfloat(s16), asfloat(v59))); // 05784
        if (ex) v55 = asuint(fsub(asfloat(s17), asfloat(v57))); // 05788
        if (ex) v61 = asuint(fsub(asfloat(s18), asfloat(v52))); // 0578c
        if (ex) v62 = asuint(fsub(asfloat(s20), asfloat(v60))); // 05790
        if (ex) v63 = asuint(fsub(asfloat(s21), asfloat(v58))); // 05794
        if (ex) v64 = asuint(fsub(asfloat(s22), asfloat(v56))); // 05798
        if (ex) v59 = asuint(fadd(fmul(asfloat(s19), asfloat(v54)), asfloat(v59))); // 0579c
        if (ex) v57 = asuint(fadd(fmul(asfloat(s19), asfloat(v55)), asfloat(v57))); // 057a0
        if (ex) v52 = asuint(fadd(fmul(asfloat(s19), asfloat(v61)), asfloat(v52))); // 057a4
        if (ex) v60 = asuint(fadd(fmul(asfloat(s19), asfloat(v62)), asfloat(v60))); // 057a8
        if (ex) v58 = asuint(fadd(fmul(asfloat(s19), asfloat(v63)), asfloat(v58))); // 057ac
        if (ex) v56 = asuint(fadd(fmul(asfloat(s19), asfloat(v64)), asfloat(v56))); // 057b0
    }
    live = live || j_057b4; j_057b4 = false; // 057b4
    if (live) {
        if (ex) v54 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 057bc
        if (ex) v55 = asuint(vmax(asfloat(v60), asfloat(v59))); // 057c8
        if (ex) v57 = asuint(vmax(asfloat(v58), asfloat(v57))); // 057cc
        if (ex) v48 = asuint(fsub(asfloat(s31), asfloat(v48))); // 057d0
        if (ex) v52 = asuint(vmax(asfloat(v56), asfloat(v52))); // 057d4
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 057d8
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v54))); // 057dc
        if (ex) v54 = asuint(fadd(asfloat(v55), asfloat(v57))); // 057e0
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 057e8
        if (ex) v48 = asuint(vmax(0.0f, asfloat(v48))); // 057f0
        if (ex) v52 = asuint(fadd(asfloat(v54), asfloat(v52))); // 057f4
        if (ex) v48 = asuint(fmul(asfloat(v52), asfloat(v48))); // 057f8
        if (ex) v48 = asuint(fmul(asfloat(s16), asfloat(v48))); // 05800
        if (ex) v48 = asuint(fmul(-1.442695f, asfloat(v48))); // 05804
        if (ex) v48 = asuint(exp2_(asfloat(v48))); // 0580c
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v48))); // 05810
        if (ex) v46 = asuint(vmax(asfloat(v46), asfloat(v48))); // 05814
    }
    live = live || j_05818; j_05818 = false; // 05818
    if (live) {
        ex = m14; // 05818
        if (ex) v46 = asuint(saturate(vmax(asfloat(v46), asfloat(v46)))); // 0582c
        if (ex) v54 = 0x8u & v31; // 05834
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 0583c
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 05844
        if (ex) v48 = s24; // 05850
        if (ex) v45 = m10 ? s21 : v45; // 05854
        if (ex) v46 = asuint(fadd(fmul(asfloat(s17), asfloat(v46)), asfloat(s16))); // 0585c
        if (ex) v48 = m10 ? s25 : v48; // 05864
        if (ex) v45 = m12 ? s22 : v45; // 0586c
        m10 = ex; // 05874
        if (ex) v52 = m12 ? s26 : v48; // 05878
        if (ex) v48 = vcc ? s23 : v45; // 05880
        if (ex) v45 = vcc ? s27 : v52; // 05888
        if (ex) v52 = asuint(fmul(asfloat(v45), asfloat(v46))); // 05890
        if (ex) v45 = 0x3f800000u; // 05894
        ex = ex && (0x0u == v54); // 05898
        j_058bc = j_058bc || (!ex); live = !(!ex); // 0589c
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v7, v53), 0)); v45 = asuint(t.x); } // 058b0
    }
    live = live || j_058bc; j_058bc = false; // 058bc
    if (live) {
        ex = m10; // 058bc
        if (ex) v46 = 0x0u; // 058c0
        m10 = ex; // 058c4
        ex = ex && (0.0f < asfloat(v45)); // 058cc
        j_05904 = j_05904 || (!ex); live = !(!ex); // 058d0
    }
    if (live) {
        if (ex) v46 = v45; // 058dc
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 058e4
        if (ex) v7 = asuint(fadd(asfloat(s14), -1.0f)); // 058f0
        if (ex) v7 = asuint(fadd(fmul(asfloat(v45), asfloat(v7)), 1.0f)); // 058f8
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v7))); // 05900
    }
    live = live || j_05904; j_05904 = false; // 05904
    if (live) {
        ex = m10; // 05904
        s20 = 0x92u; // 05910
        s21 = 0xc00000u; // 05914
        s22 = 0x14000000u; // 0591c
        s23 = 0x0u; // 05920
        m10 = ex && (2.0f > asfloat(v48)); // 05924
        m26 = vcc || m10; scc = m26; // 0592c
        vcc = ex && m40; scc = vcc; // 05930
        if (ex) v54 = m26 ? 0x1u : 0x0u; // 05934
        if (ex) v56 = v54; // 0593c
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v45 = asuint(t.x); } // 05944
        j_059cc = j_059cc || (!vcc); live = !(!vcc); // 05950
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 05954
        m10 = m26 != true; scc = m10; // 05958
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 0595c
        j_059bc = j_059bc || (!ex); live = !(!ex); // 05960
    }
    if (live) {
        s20 = 0x92u; // 0596c
        s21 = 0xc00000u; // 05970
        s22 = 0x14000000u; // 05978
        s23 = 0x0u; // 0597c
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); } // 05984
        if (ex) v7 = asuint(fsub(asfloat(v42), asfloat(v55))); // 05994
        if (ex) v53 = asuint(fadd(fmul(0.5f, asfloat(v44)), asfloat(v56))); // 05998
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 059a0
        vcc = ex && (asfloat(v42) > asfloat(v53)); // 059a4
        m10 = ex && (!(2.0f < asfloat(v7))); // 059a8
        m10 = m10 || vcc; scc = m10; // 059b0
        if (ex) v7 = m10 ? 0xffffffffu : 0x0u; // 059b4
    }
    live = live || j_059bc; j_059bc = false; // 059bc
    if (live) {
        ex = m24; // 059bc
        vcc = ex && (0xffffffffu == v7); // 059c0
        if (ex) v56 = vcc ? 0x1u : 0x0u; // 059c4
    }
    live = live || j_059cc; j_059cc = false; // 059cc
    if (live) {
        if (ex) v53 = asuint(fadd(asfloat(s54), asfloat(s54))); // 059cc
        if (ex) v71 = asuint(fadd(asfloat(s53), asfloat(s53))); // 059dc
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v71))); // 059e4
        s32 = v53; // v_readfirstlane: this lane (made from scalars) // 059e8
        if (ex) v58 = asuint(fmul(asfloat(v51), asfloat(v71))); // 059ec
        if (ex) v57 = v41; // 059f0
        if (ex) v55 = asuint(fadd(0.0f, asfloat(v42))); // 059f4
        if (ex) v61 = asuint(fadd(fmul(asfloat(v51), asfloat(v71)), asfloat(v40))); // 059f8
        if (ex) v53 = asuint(fmul(asfloat(s32), asfloat(v51))); // 05a00
        if (ex) v59 = asuint(fmul(asfloat(s32), asfloat(v47))); // 05a04
        if (ex) v60 = asuint(fadd(fmul(asfloat(v47), asfloat(s32)), asfloat(v41))); // 05a08
        if (ex) v7 = asuint(fadd(fmul(0.5f, asfloat(v7)), asfloat(v40))); // 05a10
        s23 = 0x0u; // 05a18
        if (ex) v53 = asuint(fadd(fmul(fneg(asfloat(v53)), 0.5f), asfloat(v41))); // 05a1c
        s22 = 0x18500000u; // 05a24
        s21 = 0xc00000u; // 05a2c
        s20 = 0x3092u; // 05a34
        if (ex) v57 = asuint(fadd(fmul(0.25f, asfloat(v59)), asfloat(v57))); // 05a38
        if (ex) v58 = asuint(fadd(fmul(0.25f, fneg(asfloat(v58))), asfloat(v40))); // 05a40
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v53), asfloat(v7)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 05a50
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v60), asfloat(v61)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v53 = asuint(t.x); } // 05a5c
        m28 = ex; // 05a68
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v57), asfloat(v58)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v57 = asuint(t.x); } // 05a6c
        if (ex) v7 = asuint(fadd(asfloat(v53), asfloat(v7))); // 05a7c
        if (ex) v53 = asuint(fadd(asfloat(v7), asfloat(v57))); // 05a84
        if (ex) v7 = 0x0u; // 05a88
        if (ex) v53 = asuint(fmul(0.33333334f, asfloat(v53))); // 05a8c
        ex = ex && (0x0u == v56); // 05a94
        j_06024 = j_06024 || (!ex); live = !(!ex); // 05a98
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v53))); // 05a9c
        if (ex) v56 = 0x0u; // 05aa4
        m10 = m8 != true; scc = m10; // 05aa8
        m10 = m10 || vcc; scc = m10; // 05aac
        { bool t = m10; m30 = ex; ex = ex && t; scc = ex; } // 05ab0
        j_06018 = j_06018 || (!ex); live = !(!ex); // 05ab4
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v48))); // 05ab8
        if (ex) v47 = asuint(fmul(asfloat(v51), asfloat(v48))); // 05abc
        if (ex) v51 = v41; // 05ac8
        if (ex) v58 = v40; // 05acc
        if (ex) v56 = asuint(fmul(asfloat(s54), asfloat(v7))); // 05ad0
        if (ex) v57 = asuint(fmul(asfloat(s53), asfloat(v47))); // 05ad4
        if (ex) v47 = asuint(fmul(asfloat(s54), asfloat(v47))); // 05ad8
        if (ex) v7 = asuint(fmul(asfloat(s53), asfloat(v7))); // 05adc
        s20 = 0x92u; // 05ae0
        if (ex) v59 = asuint(fmul(-0.9238795f, asfloat(v56))); // 05ae4
        if (ex) v60 = asuint(fmul(0.9238795f, asfloat(v57))); // 05aec
        if (ex) v62 = asuint(fmul(-0.9238795f, asfloat(v47))); // 05af4
        if (ex) v63 = asuint(fmul(0.92387974f, asfloat(v47))); // 05afc
        s21 = 0xc00000u; // 05b04
        if (ex) v59 = asuint(fadd(fmul(0.38268343f, asfloat(v47)), asfloat(v59))); // 05b0c
        if (ex) v60 = asuint(fadd(fmul(0.38268343f, asfloat(v7)), asfloat(v60))); // 05b14
        s22 = 0x14000000u; // 05b1c
        s23 = 0x0u; // 05b20
        if (ex) v61 = v41; // 05b24
        if (ex) v51 = asuint(fadd(fmul(0.081189886f, asfloat(v59)), asfloat(v51))); // 05b28
        if (ex) v58 = asuint(fadd(fmul(0.081189886f, asfloat(v60)), asfloat(v58))); // 05b30
        if (ex) v59 = asuint(fmul(-0.9238795f, asfloat(v7))); // 05b38
        if (ex) v60 = v63; // 05b40
        if (ex) v62 = asuint(fadd(fmul(0.38268343f, asfloat(v56)), asfloat(v62))); // 05b44
        if (ex) v66 = v41; // 05b4c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v58)), 0.0f); v51 = asuint(t.x); } // 05b54
        if (ex) v58 = asuint(fmul(-0.38268298f, asfloat(v57))); // 05b60
        if (ex) v60 = asuint(fadd(fmul(0.38268298f, asfloat(v56)), asfloat(v60))); // 05b68
        if (ex) v61 = asuint(fadd(fmul(0.17469282f, asfloat(v62)), asfloat(v61))); // 05b70
        if (ex) v59 = asuint(fadd(fmul(-0.38268343f, asfloat(v57)), asfloat(v59))); // 05b78
        if (ex) v62 = v40; // 05b80
        if (ex) v58 = asuint(fadd(fmul(0.92387974f, asfloat(v7)), asfloat(v58))); // 05b84
        if (ex) v67 = v40; // 05b8c
        if (ex) v65 = asuint(fmul(0.3826839f, asfloat(v7))); // 05b90
        if (ex) v64 = asuint(fmul(0.3826839f, asfloat(v47))); // 05b98
        if (ex) v62 = asuint(fadd(fmul(0.17469282f, asfloat(v59)), asfloat(v62))); // 05ba0
        if (ex) v66 = asuint(fadd(fmul(0.28937906f, asfloat(v60)), asfloat(v66))); // 05ba8
        if (ex) v67 = asuint(fadd(fmul(0.28937906f, asfloat(v58)), asfloat(v67))); // 05bb0
        if (ex) v58 = asuint(fmul(-0.38268384f, asfloat(v47))); // 05bb8
        if (ex) v68 = asuint(fadd(fmul(-0.9238793f, asfloat(v56)), fneg(asfloat(v64)))); // 05bc0
        if (ex) v69 = v41; // 05bcc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v59 = asuint(t.x); } // 05bd0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v66), asfloat(v67)), 0.0f); v60 = asuint(t.x); } // 05bdc
        if (ex) v61 = asuint(fmul(-0.38268384f, asfloat(v7))); // 05be8
        if (ex) v65 = asuint(fadd(fmul(0.9238793f, asfloat(v57)), fneg(asfloat(v65)))); // 05bf0
        if (ex) v70 = v40; // 05bfc
        if (ex) v66 = asuint(fmul(0.3826839f, asfloat(v57))); // 05c00
        if (ex) v69 = asuint(fadd(fmul(0.421875f, asfloat(v68)), asfloat(v69))); // 05c08
        if (ex) v58 = asuint(fadd(fmul(0.9238794f, asfloat(v56)), asfloat(v58))); // 05c10
        if (ex) v67 = v41; // 05c18
        if (ex) v70 = asuint(fadd(fmul(0.421875f, asfloat(v65)), asfloat(v70))); // 05c1c
        if (ex) v65 = asuint(fmul(-0.3826839f, asfloat(v56))); // 05c24
        if (ex) v61 = asuint(fadd(fmul(-0.9238794f, asfloat(v57)), asfloat(v61))); // 05c2c
        if (ex) v68 = v40; // 05c34
        if (ex) v67 = asuint(fadd(fmul(0.5700449f, asfloat(v58)), asfloat(v67))); // 05c38
        if (ex) v58 = asuint(fmul(-0.92387974f, asfloat(v7))); // 05c40
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v69), asfloat(v70)), 0.0f); v62 = asuint(t.x); } // 05c48
        if (ex) v65 = asuint(fadd(fmul(0.9238793f, asfloat(v47)), asfloat(v65))); // 05c54
        if (ex) v47 = v41; // 05c5c
        if (ex) v68 = asuint(fadd(fmul(0.5700449f, asfloat(v61)), asfloat(v68))); // 05c60
        if (ex) v66 = asuint(fadd(fmul(0.9238793f, asfloat(v7)), asfloat(v66))); // 05c68
        if (ex) v69 = v40; // 05c70
        if (ex) v61 = asuint(fadd(fmul(-0.38268295f, asfloat(v56)), fneg(asfloat(v63)))); // 05c74
        if (ex) v63 = v41; // 05c80
        if (ex) v47 = asuint(fadd(fmul(0.7323776f, asfloat(v65)), asfloat(v47))); // 05c84
        if (ex) v58 = asuint(fadd(fmul(0.38268295f, asfloat(v57)), asfloat(v58))); // 05c8c
        if (ex) v69 = asuint(fadd(fmul(0.7323776f, asfloat(v66)), asfloat(v69))); // 05c94
        if (ex) v65 = v40; // 05c9c
        if (ex) v57 = asuint(fmul(-0.9238793f, asfloat(v57))); // 05ca0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v67), asfloat(v68)), 0.0f); v66 = asuint(t.x); } // 05ca8
        if (ex) v64 = asuint(fadd(fmul(0.9238793f, asfloat(v56)), asfloat(v64))); // 05cb4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v47), asfloat(v69)), 0.0f); v47 = asuint(t.x); } // 05cbc
        if (ex) v63 = asuint(fadd(fmul(0.90773046f, asfloat(v61)), asfloat(v63))); // 05cc8
        if (ex) v65 = asuint(fadd(fmul(0.90773046f, asfloat(v58)), asfloat(v65))); // 05cd0
        if (ex) v57 = asuint(fadd(fmul(0.3826839f, asfloat(v7)), asfloat(v57))); // 05cd8
        if (ex) v7 = v41; // 05ce0
        if (ex) v56 = v40; // 05ce4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v65)), 0.0f); v58 = asuint(t.x); } // 05ce8
        if (ex) v7 = asuint(fadd(fmul(1.0952f, asfloat(v64)), asfloat(v7))); // 05cf4
        if (ex) v56 = asuint(fadd(fmul(1.0952f, asfloat(v57)), asfloat(v56))); // 05cfc
        if (ex) v57 = asuint(fadd(fmul(asfloat(v46), 0.5f), 0.5f)); // 05d04
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v7), asfloat(v56)), 0.0f); v7 = asuint(t.x); } // 05d0c
        if (ex) v56 = asuint(fadd(asfloat(v43), asfloat(v43))); // 05d18
        if (ex) v56 = asuint(fmul(asfloat(v57), asfloat(v56))); // 05d1c
        if (ex) v56 = asuint(fmul(asfloat(v48), asfloat(v56))); // 05d20
        if (ex) v57 = asuint(fadd(fmul(0.081189886f, fneg(asfloat(v56))), asfloat(v42))); // 05d24
        if (ex) v61 = asuint(fadd(fmul(0.17469282f, fneg(asfloat(v56))), asfloat(v42))); // 05d30
        if (ex) v63 = asuint(fadd(fmul(0.421875f, fneg(asfloat(v56))), asfloat(v42))); // 05d3c
        if (ex) v65 = asuint(fadd(fmul(0.5700449f, fneg(asfloat(v56))), asfloat(v42))); // 05d48
        if (ex) v67 = asuint(fadd(fmul(0.7323776f, fneg(asfloat(v56))), asfloat(v42))); // 05d54
        if (ex) v68 = asuint(fadd(fmul(0.90773046f, fneg(asfloat(v56))), asfloat(v42))); // 05d60
        m18 = ex && (asfloat(v57) > asfloat(v51)); // 05d70
        if (ex) v57 = asuint(fadd(fmul(0.28937906f, fneg(asfloat(v56))), asfloat(v42))); // 05d78
        if (ex) v56 = asuint(fadd(fmul(1.0952f, fneg(asfloat(v56))), asfloat(v42))); // 05d84
        vcc = ex && (asfloat(v61) > asfloat(v59)); // 05d94
        if (ex) v61 = m18 ? 0x3f6b3724u : 0x0u; // 05d98
        m16 = ex && (asfloat(v57) > asfloat(v60)); // 05da8
        if (ex) v64 = vcc ? 0x3f534755u : 0x0u; // 05db0
        if (ex) v57 = asuint(fadd(0.0f, asfloat(v61))); // 05dbc
        if (ex) v51 = asuint(fadd(fmul(asfloat(v51), asfloat(v61)), 0.0f)); // 05dc0
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v64))); // 05dc8
        if (ex) v51 = asuint(fadd(fmul(asfloat(v59), asfloat(v64)), asfloat(v51))); // 05dcc
        m10 = ex && (asfloat(v63) > asfloat(v62)); // 05dd4
        if (ex) v63 = m16 ? 0x3f35eb41u : 0x0u; // 05ddc
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v63))); // 05de8
        if (ex) v51 = asuint(fadd(fmul(asfloat(v60), asfloat(v63)), asfloat(v51))); // 05dec
        m12 = ex && (asfloat(v65) > asfloat(v66)); // 05df4
        if (ex) v65 = m10 ? 0x3f140000u : 0x0u; // 05dfc
        m14 = ex && (asfloat(v67) > asfloat(v47)); // 05e0c
        if (ex) v67 = m12 ? 0x3edc2314u : 0x0u; // 05e14
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v65))); // 05e20
        if (ex) v61 = m14 ? 0x3e8905ceu : 0x0u; // 05e24
        if (ex) v51 = asuint(fadd(fmul(asfloat(v62), asfloat(v65)), asfloat(v51))); // 05e30
        m20 = ex && (asfloat(v68) > asfloat(v58)); // 05e38
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v67))); // 05e40
        if (ex) v51 = asuint(fadd(fmul(asfloat(v66), asfloat(v67)), asfloat(v51))); // 05e44
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v61))); // 05e48
        m22 = ex && (asfloat(v56) > asfloat(v7)); // 05e50
        if (ex) v56 = m20 ? 0x3dbcf7d0u : 0x0u; // 05e58
        if (ex) v51 = asuint(fadd(fmul(asfloat(v47), asfloat(v61)), asfloat(v51))); // 05e64
        if (ex) v59 = m22 ? 0xbdc2f830u : 0x0u; // 05e68
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v56))); // 05e74
        if (ex) v51 = asuint(fadd(fmul(asfloat(v58), asfloat(v56)), asfloat(v51))); // 05e78
        if (ex) v56 = asuint(fmul(0.0009765625f, asfloat(v53))); // 05e7c
        if (ex) v57 = asuint(fadd(asfloat(v57), asfloat(v59))); // 05e84
        if (ex) v51 = asuint(fadd(fmul(asfloat(v7), asfloat(v59)), asfloat(v51))); // 05e88
        if (ex) v56 = m8 ? 0x3a800000u : v56; // 05e8c
        if (ex) v47 = asuint(vmax(1e-05f, asfloat(v57))); // 05e98
        m24 = ex && (!(0.0f == asfloat(v57))); // 05ea0
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 05ea8
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v47)), asfloat(v51)), asfloat(v42))); // 05eac
        if (ex) v47 = asuint(rcp_(asfloat(v48))); // 05eb4
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 05eb8
        if (ex) v7 = m24 ? v7 : 0x0u; // 05ebc
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v47)))); // 05ec4
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 05ecc
        if (ex) v47 = asuint(fmul(asfloat(v7), asfloat(v7))); // 05ed4
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 05ed8
        if (ex) v51 = asuint(vmin(0.0065917973f, asfloat(v47))); // 05ee4
        if (ex) v57 = asuint(vmin(0.030517584f, asfloat(v47))); // 05eec
        if (ex) v58 = asuint(vmin(0.08374024f, asfloat(v47))); // 05ef4
        if (ex) v59 = asuint(vmin(0.17797852f, asfloat(v47))); // 05efc
        if (ex) v7 = asuint(fmul(asfloat(v46), asfloat(v7))); // 05f04
        if (ex) v51 = asuint(saturate(fadd(-0.0009765625f, asfloat(v51)))); // 05f08
        if (ex) v57 = asuint(saturate(fadd(-0.0065917973f, asfloat(v57)))); // 05f14
        if (ex) v58 = asuint(saturate(fadd(-0.030517584f, asfloat(v58)))); // 05f20
        if (ex) v59 = asuint(saturate(fadd(-0.08374024f, asfloat(v59)))); // 05f2c
        if (ex) v51 = m18 ? 0x0u : v51; // 05f38
        if (ex) v57 = vcc ? 0x0u : v57; // 05f40
        if (ex) v58 = m16 ? 0x0u : v58; // 05f48
        if (ex) v59 = m10 ? 0x0u : v59; // 05f50
        if (ex) v51 = asuint(fadd(asfloat(v56), asfloat(v51))); // 05f58
        if (ex) v56 = asuint(vmin(0.32495117f, asfloat(v47))); // 05f5c
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v57))); // 05f64
        if (ex) v57 = asuint(vmin(0.53637695f, asfloat(v47))); // 05f68
        if (ex) v56 = asuint(saturate(fadd(-0.17797852f, asfloat(v56)))); // 05f70
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v58))); // 05f7c
        if (ex) v58 = asuint(vmin(0.8239746f, asfloat(v47))); // 05f80
        if (ex) v57 = asuint(saturate(fadd(-0.32495117f, asfloat(v57)))); // 05f88
        if (ex) v56 = m12 ? 0x0u : v56; // 05f94
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v59))); // 05f9c
        if (ex) v58 = asuint(saturate(fadd(-0.53637695f, asfloat(v58)))); // 05fa0
        if (ex) v59 = asuint(vmin(1.1994629f, asfloat(v47))); // 05fac
        if (ex) v57 = m14 ? 0x0u : v57; // 05fb4
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 05fbc
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v56))); // 05fc0
        if (ex) v58 = m20 ? 0x0u : v58; // 05fc4
        if (ex) v56 = asuint(saturate(fadd(-0.8239746f, asfloat(v59)))); // 05fcc
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v57))); // 05fd8
        if (ex) v56 = m22 ? 0x0u : v56; // 05fdc
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v58))); // 05fe4
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v56))); // 05fe8
        if (ex) v47 = asuint(fmul(asfloat(v51), asfloat(v47))); // 05fec
        if (ex) v51 = asuint(fmul(asfloat(v53), asfloat(v47))); // 05ff0
        if (ex) v47 = m8 ? v51 : v47; // 05ff4
        if (ex) v51 = 0x40400000u; // 05ffc
        if (ex) v56 = asuint(fmul(asfloat(v47), asfloat(v47))); // 06004
        if (ex) v51 = asuint(fadd(fmul(-2.0f, asfloat(v47)), asfloat(v51))); // 06008
        if (ex) v47 = asuint(fadd(fmul(asfloat(v56), asfloat(v51)), fneg(asfloat(v56)))); // 0600c
        if (ex) v56 = asuint(fadd(fmul(asfloat(v7), asfloat(v47)), asfloat(v56))); // 06014
    }
    live = live || j_06018; j_06018 = false; // 06018
    if (live) {
        ex = m30; // 06018
        if (ex) v7 = 0x1u; // 0601c
        if (ex) v53 = v56; // 06020
    }
    live = live || j_06024; j_06024 = false; // 06024
    if (live) {
        ex = m28; // 06024
    }
    // ---- exchange first 1: v_readfirstlane at 06028 (the test that all lanes' v53 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[1u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v53;
    GroupMemoryBarrierWithGroupSync();
    uint xf_1 = xval[(gi & ~63u) + min(xfirst[1u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s10 = xf_1; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 1) // 06028
        if (ex) v47 = v53; // 0602c
        vcc = ex && (asfloat(s10) == asfloat(v53)); // 06030
        m10 = vcc != ex; scc = m10; // 06034
    }
    // ---- exchange count 2: s_bcnt1 of s[10:11] at 06038. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m10) InterlockedAdd(xcount[2u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_2 = xcount[2u * 2u + (gi >> 6u)];
    if (live) {
        s10 = xc_2; scc = s10 != 0u; // s_bcnt1 over the console wave: exchange count 2 // 06038
        j_06754 = j_06754 || (!scc); live = !(!scc); // 0603c
    }
    if (live) {
        if (ex) v7 = 0x1u ^ v50; // 06048
        if (ex) v47 = 0x0u; // 0604c
        vcc = ex && m40; scc = vcc; // 06050
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v7, v49, v47), 0)); v7 = asuint(t.x); } // 06058
        if (ex) v7 = asuint(fadd(asfloat(s55), asfloat(v7))); // 06068
        if (ex) v7 = asuint(fract_(asfloat(v7))); // 0606c
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v7))); // 06070
        if (ex) v7 = asuint(fmul(3.1415927f, asfloat(v7))); // 06074
        if (ex) v47 = asuint(fmul(0.15915494f, asfloat(v7))); // 0607c
        if (ex) v47 = asuint(trunc_(asfloat(v47))); // 06080
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), 0.15915494f), fneg(asfloat(v47)))); // 06084
        if (ex) v49 = asuint(sin_turns(asfloat(v7))); // 0608c
        if (ex) v50 = asuint(cos_turns(asfloat(v7))); // 06090
        j_06110 = j_06110 || (!vcc); live = !(!vcc); // 06094
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 06098
        m10 = m26 != true; scc = m10; // 0609c
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 060a0
        j_06100 = j_06100 || (!ex); live = !(!ex); // 060a4
    }
    if (live) {
        s20 = 0x92u; // 060b0
        s21 = 0xc00000u; // 060b4
        s22 = 0x14000000u; // 060bc
        s23 = 0x0u; // 060c0
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v56 = asuint(t.x); v57 = asuint(t.y); } // 060c8
        if (ex) v7 = asuint(fsub(asfloat(v42), asfloat(v56))); // 060d8
        if (ex) v44 = asuint(fadd(fmul(0.5f, asfloat(v44)), asfloat(v57))); // 060dc
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 060e4
        vcc = ex && (asfloat(v42) > asfloat(v44)); // 060e8
        m10 = ex && (!(2.0f < asfloat(v7))); // 060ec
        m10 = m10 || vcc; scc = m10; // 060f4
        if (ex) v7 = m10 ? 0xffffffffu : 0x0u; // 060f8
    }
    live = live || j_06100; j_06100 = false; // 06100
    if (live) {
        ex = m24; // 06100
        vcc = ex && (0xffffffffu == v7); // 06104
        if (ex) v54 = vcc ? 0x1u : 0x0u; // 06108
    }
    live = live || j_06110; j_06110 = false; // 06110
    if (live) {
        if (ex) v56 = asuint(fmul(asfloat(s32), asfloat(v50))); // 06118
        if (ex) v57 = asuint(fmul(asfloat(v71), asfloat(v49))); // 0611c
        if (ex) v7 = asuint(fmul(asfloat(s32), asfloat(v49))); // 06120
        if (ex) v58 = v41; // 06124
        if (ex) v44 = asuint(fmul(asfloat(v71), asfloat(v50))); // 06128
        if (ex) v47 = asuint(fadd(fmul(asfloat(s32), asfloat(v49)), asfloat(v41))); // 0612c
        if (ex) v51 = asuint(fadd(fmul(asfloat(v71), asfloat(v50)), asfloat(v40))); // 06134
        if (ex) v56 = asuint(fadd(fmul(fneg(asfloat(v56)), 0.5f), asfloat(v41))); // 0613c
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(v57)), asfloat(v40))); // 06144
        s20 = 0x3092u; // 0614c
        s21 = 0xc00000u; // 06150
        s22 = 0x18500000u; // 06158
        s23 = 0x0u; // 06160
        if (ex) v58 = asuint(fadd(fmul(0.25f, asfloat(v7)), asfloat(v58))); // 06164
        if (ex) v7 = asuint(fadd(fmul(0.25f, fneg(asfloat(v44))), asfloat(v40))); // 0616c
        m26 = ex; // 06178
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v47), asfloat(v51)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v44 = asuint(t.x); } // 06180
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v56), asfloat(v57)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v47 = asuint(t.x); } // 0618c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v58), asfloat(v7)), asfloat(v55)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 06198
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v47))); // 061a8
        if (ex) v7 = asuint(fadd(asfloat(v44), asfloat(v7))); // 061b0
        if (ex) v47 = asuint(fmul(0.33333334f, asfloat(v7))); // 061b4
        if (ex) v7 = 0x0u; // 061bc
        ex = ex && (0x0u == v54); // 061c0
        j_06750 = j_06750 || (!ex); live = !(!ex); // 061c4
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v47))); // 061c8
        if (ex) v44 = 0x0u; // 061d0
        m10 = m8 != true; scc = m10; // 061d4
        m10 = m10 || vcc; scc = m10; // 061d8
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 061dc
        j_06744 = j_06744 || (!ex); live = !(!ex); // 061e0
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v48), asfloat(v49))); // 061e4
        if (ex) v44 = asuint(fmul(asfloat(v48), asfloat(v50))); // 061e8
        if (ex) v49 = v41; // 061f4
        if (ex) v54 = v40; // 061f8
        if (ex) v50 = asuint(fmul(asfloat(s54), asfloat(v7))); // 061fc
        if (ex) v51 = asuint(fmul(asfloat(s53), asfloat(v44))); // 06200
        if (ex) v44 = asuint(fmul(asfloat(s54), asfloat(v44))); // 06204
        if (ex) v7 = asuint(fmul(asfloat(s53), asfloat(v7))); // 06208
        s20 = 0x92u; // 0620c
        if (ex) v55 = asuint(fmul(-0.9238795f, asfloat(v50))); // 06210
        if (ex) v56 = asuint(fmul(0.9238795f, asfloat(v51))); // 06218
        if (ex) v58 = asuint(fmul(-0.9238795f, asfloat(v44))); // 06220
        if (ex) v59 = asuint(fmul(0.92387974f, asfloat(v44))); // 06228
        s21 = 0xc00000u; // 06230
        if (ex) v55 = asuint(fadd(fmul(0.38268343f, asfloat(v44)), asfloat(v55))); // 06238
        if (ex) v56 = asuint(fadd(fmul(0.38268343f, asfloat(v7)), asfloat(v56))); // 06240
        s22 = 0x14000000u; // 06248
        s23 = 0x0u; // 0624c
        if (ex) v57 = v41; // 06250
        if (ex) v49 = asuint(fadd(fmul(0.081189886f, asfloat(v55)), asfloat(v49))); // 06254
        if (ex) v54 = asuint(fadd(fmul(0.081189886f, asfloat(v56)), asfloat(v54))); // 0625c
        if (ex) v55 = asuint(fmul(-0.9238795f, asfloat(v7))); // 06264
        if (ex) v56 = v59; // 0626c
        if (ex) v58 = asuint(fadd(fmul(0.38268343f, asfloat(v50)), asfloat(v58))); // 06270
        if (ex) v62 = v41; // 06278
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v49), asfloat(v54)), 0.0f); v49 = asuint(t.x); } // 06280
        if (ex) v54 = asuint(fmul(-0.38268298f, asfloat(v51))); // 0628c
        if (ex) v56 = asuint(fadd(fmul(0.38268298f, asfloat(v50)), asfloat(v56))); // 06294
        if (ex) v57 = asuint(fadd(fmul(0.17469282f, asfloat(v58)), asfloat(v57))); // 0629c
        if (ex) v55 = asuint(fadd(fmul(-0.38268343f, asfloat(v51)), asfloat(v55))); // 062a4
        if (ex) v58 = v40; // 062ac
        if (ex) v54 = asuint(fadd(fmul(0.92387974f, asfloat(v7)), asfloat(v54))); // 062b0
        if (ex) v63 = v40; // 062b8
        if (ex) v61 = asuint(fmul(0.3826839f, asfloat(v7))); // 062bc
        if (ex) v60 = asuint(fmul(0.3826839f, asfloat(v44))); // 062c4
        if (ex) v58 = asuint(fadd(fmul(0.17469282f, asfloat(v55)), asfloat(v58))); // 062cc
        if (ex) v62 = asuint(fadd(fmul(0.28937906f, asfloat(v56)), asfloat(v62))); // 062d4
        if (ex) v63 = asuint(fadd(fmul(0.28937906f, asfloat(v54)), asfloat(v63))); // 062dc
        if (ex) v54 = asuint(fmul(-0.38268384f, asfloat(v44))); // 062e4
        if (ex) v64 = asuint(fadd(fmul(-0.9238793f, asfloat(v50)), fneg(asfloat(v60)))); // 062ec
        if (ex) v65 = v41; // 062f8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v58)), 0.0f); v55 = asuint(t.x); } // 062fc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v56 = asuint(t.x); } // 06308
        if (ex) v57 = asuint(fmul(-0.38268384f, asfloat(v7))); // 06314
        if (ex) v61 = asuint(fadd(fmul(0.9238793f, asfloat(v51)), fneg(asfloat(v61)))); // 0631c
        if (ex) v66 = v40; // 06328
        if (ex) v62 = asuint(fmul(0.3826839f, asfloat(v51))); // 0632c
        if (ex) v65 = asuint(fadd(fmul(0.421875f, asfloat(v64)), asfloat(v65))); // 06334
        if (ex) v54 = asuint(fadd(fmul(0.9238794f, asfloat(v50)), asfloat(v54))); // 0633c
        if (ex) v63 = v41; // 06344
        if (ex) v66 = asuint(fadd(fmul(0.421875f, asfloat(v61)), asfloat(v66))); // 06348
        if (ex) v61 = asuint(fmul(-0.3826839f, asfloat(v50))); // 06350
        if (ex) v57 = asuint(fadd(fmul(-0.9238794f, asfloat(v51)), asfloat(v57))); // 06358
        if (ex) v64 = v40; // 06360
        if (ex) v63 = asuint(fadd(fmul(0.5700449f, asfloat(v54)), asfloat(v63))); // 06364
        if (ex) v54 = asuint(fmul(-0.92387974f, asfloat(v7))); // 0636c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v58 = asuint(t.x); } // 06374
        if (ex) v61 = asuint(fadd(fmul(0.9238793f, asfloat(v44)), asfloat(v61))); // 06380
        if (ex) v44 = v41; // 06388
        if (ex) v64 = asuint(fadd(fmul(0.5700449f, asfloat(v57)), asfloat(v64))); // 0638c
        if (ex) v62 = asuint(fadd(fmul(0.9238793f, asfloat(v7)), asfloat(v62))); // 06394
        if (ex) v65 = v40; // 0639c
        if (ex) v57 = asuint(fadd(fmul(-0.38268295f, asfloat(v50)), fneg(asfloat(v59)))); // 063a0
        if (ex) v59 = v41; // 063ac
        if (ex) v44 = asuint(fadd(fmul(0.7323776f, asfloat(v61)), asfloat(v44))); // 063b0
        if (ex) v54 = asuint(fadd(fmul(0.38268295f, asfloat(v51)), asfloat(v54))); // 063b8
        if (ex) v65 = asuint(fadd(fmul(0.7323776f, asfloat(v62)), asfloat(v65))); // 063c0
        if (ex) v61 = v40; // 063c8
        if (ex) v51 = asuint(fmul(-0.9238793f, asfloat(v51))); // 063cc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v62 = asuint(t.x); } // 063d4
        if (ex) v60 = asuint(fadd(fmul(0.9238793f, asfloat(v50)), asfloat(v60))); // 063e0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v65)), 0.0f); v44 = asuint(t.x); } // 063e8
        if (ex) v59 = asuint(fadd(fmul(0.90773046f, asfloat(v57)), asfloat(v59))); // 063f4
        if (ex) v61 = asuint(fadd(fmul(0.90773046f, asfloat(v54)), asfloat(v61))); // 063fc
        if (ex) v51 = asuint(fadd(fmul(0.3826839f, asfloat(v7)), asfloat(v51))); // 06404
        if (ex) v7 = v41; // 0640c
        if (ex) v50 = v40; // 06410
        if (ex) v43 = asuint(fadd(asfloat(v43), asfloat(v43))); // 06414
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v61)), 0.0f); v54 = asuint(t.x); } // 06418
        if (ex) v7 = asuint(fadd(fmul(1.0952f, asfloat(v60)), asfloat(v7))); // 06424
        if (ex) v50 = asuint(fadd(fmul(1.0952f, asfloat(v51)), asfloat(v50))); // 0642c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v7), asfloat(v50)), 0.0f); v7 = asuint(t.x); } // 06434
        if (ex) v50 = asuint(fadd(fmul(asfloat(v46), 0.5f), 0.5f)); // 06440
        if (ex) v43 = asuint(fmul(asfloat(v50), asfloat(v43))); // 06448
        if (ex) v43 = asuint(fmul(asfloat(v48), asfloat(v43))); // 0644c
        if (ex) v50 = asuint(fadd(fmul(0.081189886f, fneg(asfloat(v43))), asfloat(v42))); // 06450
        if (ex) v51 = asuint(fadd(fmul(0.17469282f, fneg(asfloat(v43))), asfloat(v42))); // 0645c
        if (ex) v57 = asuint(fadd(fmul(0.421875f, fneg(asfloat(v43))), asfloat(v42))); // 06468
        if (ex) v60 = asuint(fadd(fmul(0.5700449f, fneg(asfloat(v43))), asfloat(v42))); // 06474
        if (ex) v61 = asuint(fadd(fmul(0.7323776f, fneg(asfloat(v43))), asfloat(v42))); // 06480
        if (ex) v63 = asuint(fadd(fmul(0.90773046f, fneg(asfloat(v43))), asfloat(v42))); // 0648c
        m18 = ex && (asfloat(v50) > asfloat(v49)); // 0649c
        if (ex) v50 = asuint(fadd(fmul(0.28937906f, fneg(asfloat(v43))), asfloat(v42))); // 064a4
        if (ex) v43 = asuint(fadd(fmul(1.0952f, fneg(asfloat(v43))), asfloat(v42))); // 064b0
        vcc = ex && (asfloat(v51) > asfloat(v55)); // 064c0
        if (ex) v51 = m18 ? 0x3f6b3724u : 0x0u; // 064c4
        m16 = ex && (asfloat(v50) > asfloat(v56)); // 064d4
        if (ex) v59 = vcc ? 0x3f534755u : 0x0u; // 064dc
        if (ex) v50 = asuint(fadd(0.0f, asfloat(v51))); // 064e8
        if (ex) v49 = asuint(fadd(fmul(asfloat(v49), asfloat(v51)), 0.0f)); // 064ec
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v59))); // 064f4
        if (ex) v49 = asuint(fadd(fmul(asfloat(v55), asfloat(v59)), asfloat(v49))); // 064f8
        m10 = ex && (asfloat(v57) > asfloat(v58)); // 06500
        if (ex) v57 = m16 ? 0x3f35eb41u : 0x0u; // 06508
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v57))); // 06514
        if (ex) v49 = asuint(fadd(fmul(asfloat(v56), asfloat(v57)), asfloat(v49))); // 06518
        m12 = ex && (asfloat(v60) > asfloat(v62)); // 06520
        if (ex) v60 = m10 ? 0x3f140000u : 0x0u; // 06528
        m14 = ex && (asfloat(v61) > asfloat(v44)); // 06538
        if (ex) v61 = m12 ? 0x3edc2314u : 0x0u; // 06540
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v60))); // 0654c
        if (ex) v51 = m14 ? 0x3e8905ceu : 0x0u; // 06550
        if (ex) v49 = asuint(fadd(fmul(asfloat(v58), asfloat(v60)), asfloat(v49))); // 0655c
        m20 = ex && (asfloat(v63) > asfloat(v54)); // 06564
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v61))); // 0656c
        if (ex) v49 = asuint(fadd(fmul(asfloat(v62), asfloat(v61)), asfloat(v49))); // 06570
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v51))); // 06574
        m22 = ex && (asfloat(v43) > asfloat(v7)); // 0657c
        if (ex) v43 = m20 ? 0x3dbcf7d0u : 0x0u; // 06584
        if (ex) v49 = asuint(fadd(fmul(asfloat(v44), asfloat(v51)), asfloat(v49))); // 06590
        if (ex) v55 = m22 ? 0xbdc2f830u : 0x0u; // 06594
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v43))); // 065a0
        if (ex) v49 = asuint(fadd(fmul(asfloat(v54), asfloat(v43)), asfloat(v49))); // 065a4
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v55))); // 065a8
        if (ex) v49 = asuint(fadd(fmul(asfloat(v7), asfloat(v55)), asfloat(v49))); // 065ac
        if (ex) v44 = asuint(vmax(1e-05f, asfloat(v50))); // 065b0
        m24 = ex && (!(0.0f == asfloat(v50))); // 065b8
        if (ex) v43 = asuint(rcp_(asfloat(v44))); // 065c0
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v43)), asfloat(v49)), asfloat(v42))); // 065c4
        if (ex) v43 = asuint(rcp_(asfloat(v48))); // 065cc
        if (ex) v48 = asuint(fmul(0.0009765625f, asfloat(v47))); // 065d0
        if (ex) v7 = asuint(fmul(asfloat(v52), asfloat(v7))); // 065d8
        if (ex) v48 = m8 ? 0x3a800000u : v48; // 065dc
        if (ex) v7 = m24 ? v7 : 0x0u; // 065e8
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v43)))); // 065f0
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 065f8
        if (ex) v43 = asuint(fmul(asfloat(v7), asfloat(v7))); // 06600
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 06604
        if (ex) v44 = asuint(vmin(0.0065917973f, asfloat(v43))); // 06610
        if (ex) v49 = asuint(vmin(0.030517584f, asfloat(v43))); // 06618
        if (ex) v50 = asuint(vmin(0.08374024f, asfloat(v43))); // 06620
        if (ex) v51 = asuint(vmin(0.17797852f, asfloat(v43))); // 06628
        if (ex) v7 = asuint(fmul(asfloat(v46), asfloat(v7))); // 06630
        if (ex) v44 = asuint(saturate(fadd(-0.0009765625f, asfloat(v44)))); // 06634
        if (ex) v49 = asuint(saturate(fadd(-0.0065917973f, asfloat(v49)))); // 06640
        if (ex) v50 = asuint(saturate(fadd(-0.030517584f, asfloat(v50)))); // 0664c
        if (ex) v51 = asuint(saturate(fadd(-0.08374024f, asfloat(v51)))); // 06658
        if (ex) v44 = m18 ? 0x0u : v44; // 06664
        if (ex) v49 = vcc ? 0x0u : v49; // 0666c
        if (ex) v50 = m16 ? 0x0u : v50; // 06674
        if (ex) v51 = m10 ? 0x0u : v51; // 0667c
        if (ex) v44 = asuint(fadd(asfloat(v48), asfloat(v44))); // 06684
        if (ex) v48 = asuint(vmin(0.32495117f, asfloat(v43))); // 06688
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v49))); // 06690
        if (ex) v49 = asuint(vmin(0.53637695f, asfloat(v43))); // 06694
        if (ex) v48 = asuint(saturate(fadd(-0.17797852f, asfloat(v48)))); // 0669c
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v50))); // 066a8
        if (ex) v50 = asuint(vmin(0.8239746f, asfloat(v43))); // 066ac
        if (ex) v49 = asuint(saturate(fadd(-0.32495117f, asfloat(v49)))); // 066b4
        if (ex) v48 = m12 ? 0x0u : v48; // 066c0
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v51))); // 066c8
        if (ex) v50 = asuint(saturate(fadd(-0.53637695f, asfloat(v50)))); // 066cc
        if (ex) v51 = asuint(vmin(1.1994629f, asfloat(v43))); // 066d8
        if (ex) v49 = m14 ? 0x0u : v49; // 066e0
        if (ex) v43 = asuint(rcp_(asfloat(v43))); // 066e8
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v48))); // 066ec
        if (ex) v50 = m20 ? 0x0u : v50; // 066f0
        if (ex) v48 = asuint(saturate(fadd(-0.8239746f, asfloat(v51)))); // 066f8
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v49))); // 06704
        if (ex) v48 = m22 ? 0x0u : v48; // 06708
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v50))); // 06710
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v48))); // 06714
        if (ex) v43 = asuint(fmul(asfloat(v44), asfloat(v43))); // 06718
        if (ex) v44 = asuint(fmul(asfloat(v47), asfloat(v43))); // 0671c
        if (ex) v47 = 0x40400000u; // 06720
        if (ex) v43 = m8 ? v44 : v43; // 06728
        if (ex) v44 = asuint(fmul(asfloat(v43), asfloat(v43))); // 06730
        if (ex) v47 = asuint(fadd(fmul(-2.0f, asfloat(v43)), asfloat(v47))); // 06734
        if (ex) v43 = asuint(fadd(fmul(asfloat(v44), asfloat(v47)), fneg(asfloat(v44)))); // 06738
        if (ex) v44 = asuint(fadd(fmul(asfloat(v7), asfloat(v43)), asfloat(v44))); // 06740
    }
    live = live || j_06744; j_06744 = false; // 06744
    if (live) {
        ex = m28; // 06744
        if (ex) v7 = 0x1u; // 06748
        if (ex) v47 = v44; // 0674c
    }
    live = live || j_06750; j_06750 = false; // 06750
    if (live) {
        ex = m26; // 06750
    }
    live = live || j_06754; j_06754 = false; // 06754
    if (live) {
        if (ex) v50 = 0x3f800000u; // 06754
        m20 = ex; // 06758
        if (ex) v49 = v50; // 0675c
        if (ex) v48 = v50; // 06760
        ex = ex && (asfloat(v45) < asfloat(v42)); // 06764
        j_0679c = j_0679c || (!ex); live = !(!ex); // 06768
    }
    if (live) {
        s16 = 0x92u; // 06774
        s17 = 0xc00000u; // 06778
        s18 = 0x14500000u; // 06780
        s19 = 0x0u; // 06788
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v41), asfloat(v40)), 0.0f); v48 = asuint(t.x); v49 = asuint(t.y); v50 = asuint(t.z); } // 06790
    }
    live = live || j_0679c; j_0679c = false; // 0679c
    if (live) {
        ex = m20; // 0679c
        if (ex) v40 = 0x0u; // 067a0
        if (ex) v42 = 0x3f800000u; // 067a4
        vcc = ex && m68; scc = vcc; // 067a8
        j_06800 = j_06800 || (!vcc); live = !(!vcc); // 067ac
    }
    if (live) {
        if (ex) v8 = asuint(vmin(vmin(asfloat(v8), asfloat(v15)), asfloat(v30))); // 067b0
        if (ex) v15 = uint(int(asfloat(s67))); // 067b8
        if (ex) v8 = asuint(vmin(1.0f, asfloat(v8))); // 067bc
        s8 = v15; // v_readfirstlane: this lane (made from scalars) // 067c0
        if (ex) v15 = asuint(vmin(asfloat(v8), asfloat(v32))); // 067c4
        scc = s8 == 0x3u; // 067c8
        m8 = scc ? ex : false; // 067cc
        if (ex) v8 = m8 ? v8 : v15; // 067d0
        s8 = 0x41855556u; // 067d8
        if (ex) v8 = asuint(fadd(fmul(asfloat(v8), asfloat(s8)), -7.0f)); // 067e0
        if (ex) v15 = asuint(saturate(vmax(asfloat(v8), asfloat(v8)))); // 067ec
        if (ex) v42 = asuint(saturate(fadd(asfloat(v8), 1.0f))); // 067f4
        if (ex) v40 = asuint(fmul(asfloat(v15), asfloat(v15))); // 067fc
    }
    live = live || j_06800; j_06800 = false; // 06800
    if (live) {
        if (ex) v15 = asuint(saturate(fadd(asfloat(v53), asfloat(v40)))); // 06800
        if (ex) v41 = asuint(saturate(fadd(asfloat(v40), 1.0f))); // 06808
        if (ex) v43 = asuint(saturate(fadd(asfloat(v47), asfloat(v40)))); // 06810
        if (ex) v8 = asuint(saturate(fadd(asfloat(v40), asfloat(v48)))); // 0681c
        if (ex) v32 = asuint(saturate(fadd(asfloat(v40), asfloat(v49)))); // 06824
        if (ex) v30 = asuint(saturate(fadd(asfloat(v40), asfloat(v50)))); // 0682c
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v41))); // 06834
        if (ex) v40 = asuint(fmul(asfloat(v41), asfloat(v43))); // 06838
        j_06858 = j_06858 || (true); live = !(true); // 0683c
    }
    live = live || j_06840; j_06840 = false; // 06840
    if (live) {
        if (ex) v8 = v30; // 06840
        if (ex) v32 = v30; // 06844
        if (ex) v15 = v42; // 06848
        if (ex) v40 = v42; // 0684c
        if (ex) v7 = 0x0u; // 06850
    }
    live = live || j_06858; j_06858 = false; // 06858
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 06858
        j_068ac = j_068ac || (!ex); live = !(!ex); // 0685c
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 0686c
        if (ex) v41 = asuint(fmul(asfloat(s9), asfloat(v25))); // 06878
        if (ex) v41 = asuint(fadd(fmul(asfloat(s8), asfloat(v23)), asfloat(v41))); // 0687c
        if (ex) v41 = asuint(fadd(fmul(asfloat(s10), asfloat(v24)), asfloat(v41))); // 06880
        if (ex) v41 = asuint(saturate(fmul(5.0f, asfloat(v41)))); // 06884
        if (ex) v43 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 06890
        if (ex) v43 = asuint(fmul(asfloat(v41), asfloat(v43))); // 06898
        if (ex) v41 = asuint(saturate(fadd(fmul(fneg(asfloat(v41)), asfloat(v43)), 1.0f))); // 0689c
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v41))); // 068a4
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v41))); // 068a8
    }
    live = live || j_068ac; j_068ac = false; // 068ac
    if (live) {
        ex = m2; // 068ac
        vcc = ex && (0.0001f < asfloat(v15)); // 068b0
        m2 = ex && (0.0001f < asfloat(v40)); // 068b8
        if (ex) v41 = asuint(fmul(asfloat(v11), asfloat(v15))); // 068c4
        if (ex) v43 = asuint(fmul(asfloat(v11), asfloat(v40))); // 068c8
        vcc = vcc || m2; scc = vcc; // 068cc
        if (ex) v11 = vcc ? v41 : v15; // 068d0
        if (ex) v15 = vcc ? v43 : v40; // 068d4
        vcc = ex && (0.0001f < asfloat(v11)); // 068d8
        m2 = ex && (0.0001f < asfloat(v15)); // 068e0
        m2 = vcc || m2; scc = m2; // 068ec
        { bool t = m2; m28 = ex; ex = ex && t; scc = ex; } // 068f0
        j_088c8 = j_088c8 || (!ex); live = !(!ex); // 068f4
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v42))); // 068f8
        vcc = ex && !m56; scc = vcc; // 068fc
        j_06ce8 = j_06ce8 || (!vcc); live = !(!vcc); // 06900
    }
    if (live) {
        if (ex) v41 = m64 ? 0x0u : v40; // 06904
        scc = s51 == 0x0u; // 0690c
        j_06cac = j_06cac || (!scc); live = !(!scc); // 06910
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 06920
        if (ex) v42 = s3 + v5; // 0692c
        if (ex) v43 = s2 + v36; // 06930
        m2 = ex; // 06934
        if (ex) v42 = asuint(float(v42)); // 06938
        if (ex) v43 = asuint(float(v43)); // 0693c
        if (ex) v42 = asuint(fmul(0.33333334f, asfloat(v42))); // 06940
        if (ex) v43 = asuint(fmul(0.33333334f, asfloat(v43))); // 06948
        if (ex) v44 = asuint(fract_(asfloat(v42))); // 06950
        vcc = ex && (asfloat(v42) >= fneg(asfloat(v42))); // 06954
        if (ex) v42 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 0695c
        if (ex) v44 = asuint(fract_(asfloat(v43))); // 06964
        vcc = ex && (asfloat(v43) >= fneg(asfloat(v43))); // 06968
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 06970
        if (ex) v43 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 06978
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 06980
        if (ex) v42 = asuint(fadd(fmul(3.0f, asfloat(v43)), asfloat(v42))); // 06988
        if (ex) v42 = uint(int(asfloat(v42))); // 06990
        if (ex) v42 = s88 + v42; // 06994
        if (ex) v43 = mul_hi_u32(0x38e38e39u, v42); // 06998
        if (ex) v43 = v43 >> (0x1u & 31u); // 069a4
        if (ex) v43 = (v43 << (0x3u & 31u)) + v43; // 069a8
        if (ex) v43 = v42 - v43; // 069b0
        if (ex) v42 = 0x3f666666u; // 069b4
        ex = ex && (0x0u != v43); // 069bc
        if (ex) v42 = (v43 << (0x2u & 31u)) + 0x1cu; // 069c0
        if (ex) v42 = 0x1cu & v42; // 069c8
        if (ex) v42 = bfe_u32(0x18476352u, v42, 0x4u); // 069cc
        if (ex) v42 = asuint(float(v42 & 0xffu)); // 069d8
        if (ex) v42 = asuint(fmul(0.1f, asfloat(v42))); // 069dc
        ex = m2; // 069e4
        if (ex) v42 = asuint(fmul(3.1415927f, asfloat(v42))); // 069e8
        if (ex) v44 = asuint(float(v5)); // 069f0
        if (ex) v51 = v5 >> (0x1u & 31u); // 06a04
        if (ex) v43 = asuint(fmul(0.15915494f, asfloat(v42))); // 06a08
        if (ex) v46 = v44; // 06a0c
        if (ex) v48 = v44; // 06a10
        if (ex) v43 = asuint(trunc_(asfloat(v43))); // 06a14
        if (ex) v42 = asuint(fadd(fmul(asfloat(v42), 0.15915494f), fneg(asfloat(v43)))); // 06a18
        if (ex) v43 = asuint(float(v36)); // 06a20
        if (ex) v36 = v36 >> (0x1u & 31u); // 06a24
        if (ex) v45 = asuint(cos_turns(asfloat(v42))); // 06a28
        if (ex) v47 = v43; // 06a2c
        if (ex) v42 = asuint(sin_turns(asfloat(v42))); // 06a30
        if (ex) v46 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v46))); // 06a34
        if (ex) v49 = asuint(fadd(fmul(1.05f, fneg(asfloat(v45))), asfloat(v43))); // 06a3c
        if (ex) v43 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v43))); // 06a48
        if (ex) v47 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v47))); // 06a50
        if (ex) v48 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v48))); // 06a58
        if (ex) v46 = uint(asfloat(v46)); // 06a60
        if (ex) v42 = asuint(fadd(fmul(1.05f, fneg(asfloat(v42))), asfloat(v44))); // 06a64
        if (ex) v44 = uint(asfloat(v49)); // 06a70
        if (ex) v47 = uint(asfloat(v47)); // 06a74
        if (ex) v45 = uint(asfloat(v48)); // 06a78
        if (ex) v46 = v46 >> (0x1u & 31u); // 06a7c
        if (ex) v43 = uint(asfloat(v43)); // 06a80
        if (ex) v42 = uint(asfloat(v42)); // 06a84
        if (ex) v47 = v47 >> (0x1u & 31u); // 06a88
        if (ex) v45 = v45 >> (0x1u & 31u); // 06a8c
        if (ex) v44 = v44 >> (0x1u & 31u); // 06a90
        if (ex) v43 = v43 >> (0x1u & 31u); // 06a94
        if (ex) v42 = v42 >> (0x1u & 31u); // 06a98
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v47, v46), 0)); v48 = asuint(t.x); } // 06aa0
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v45), 0)); v49 = asuint(t.x); } // 06aac
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v43, v42), 0)); v50 = asuint(t.x); } // 06ab8
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v47, v46), 0)); v46 = asuint(t.x); } // 06ac4
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v42), 0)); v47 = asuint(t.x); } // 06ad0
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v45), 0)); v45 = asuint(t.x); } // 06adc
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v43, v42), 0)); v43 = asuint(t.x); } // 06ae8
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v42), 0)); v42 = asuint(t.x); } // 06af4
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v36, v51), 0)); v36 = asuint(t.x); } // 06b00
        if (ex) v44 = asuint(rcp_(abs(asfloat(v48)))); // 06b10
        if (ex) v48 = asuint(rcp_(abs(asfloat(v49)))); // 06b1c
        if (ex) v51 = bfe_u32(v45, 0xdu, 0x1u); // 06b28
        if (ex) v45 = asuint(float(v45 & 0xffu)); // 06b30
        if (ex) v53 = bfe_u32(v43, 0xdu, 0x1u); // 06b38
        if (ex) v44 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 06b40
        if (ex) v49 = asuint(rcp_(abs(asfloat(v50)))); // 06b48
        if (ex) v51 = asuint(float(v51 & 0xffu)); // 06b50
        if (ex) v43 = asuint(float(v43 & 0xffu)); // 06b54
        if (ex) v45 = asuint(fmul(0.003921569f, asfloat(v45))); // 06b58
        m2 = ex && (0.075f > abs(asfloat(v44))); // 06b60
        if (ex) v44 = asuint(rcp_(abs(asfloat(v47)))); // 06b6c
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v48)), 1.0f)); // 06b74
        if (ex) v47 = asuint(float(v46 & 0xffu)); // 06b7c
        if (ex) v46 = bfe_u32(v46, 0xdu, 0x1u); // 06b80
        if (ex) v50 = m2 ? 0x3f800000u : 0x0u; // 06b88
        m2 = ex && (0.075f > abs(asfloat(v48))); // 06b90
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v49)), 1.0f)); // 06b9c
        if (ex) v47 = asuint(fmul(0.003921569f, asfloat(v47))); // 06ba4
        if (ex) v52 = asuint(fadd(0.0f, asfloat(v50))); // 06bac
        if (ex) v39 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 06bb0
        if (ex) v49 = m2 ? 0x3f800000u : 0x0u; // 06bb8
        m2 = ex && (0.075f > abs(asfloat(v48))); // 06bc0
        if (ex) v46 = asuint(float(v46 & 0xffu)); // 06bcc
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v47))); // 06bd0
        if (ex) v48 = asuint(fadd(asfloat(v52), asfloat(v49))); // 06bd4
        if (ex) v44 = m2 ? 0x3f800000u : 0x0u; // 06bd8
        m2 = ex && (0.075f > abs(asfloat(v39))); // 06be0
        if (ex) v52 = bfe_u32(v42, 0xdu, 0x1u); // 06bf0
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 06bf8
        if (ex) v51 = asuint(float(v53 & 0xffu)); // 06bfc
        if (ex) v39 = asuint(float(v42 & 0xffu)); // 06c00
        if (ex) v42 = asuint(fmul(0.003921569f, asfloat(v43))); // 06c04
        if (ex) v43 = asuint(fmul(asfloat(v45), asfloat(v45))); // 06c0c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v50), asfloat(v47)), 0.0f)); // 06c10
        if (ex) v47 = m2 ? 0x3f800000u : 0x0u; // 06c18
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v44))); // 06c20
        if (ex) v50 = v36 >> (0xdu & 31u); // 06c28
        if (ex) v52 = asuint(float(v52 & 0xffu)); // 06c2c
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 06c30
        if (ex) v36 = asuint(float(v36 & 0xffu)); // 06c34
        if (ex) v39 = asuint(fmul(0.003921569f, asfloat(v39))); // 06c38
        if (ex) v45 = asuint(fadd(fmul(asfloat(v49), asfloat(v43)), asfloat(v45))); // 06c40
        if (ex) v42 = asuint(fmul(asfloat(v42), asfloat(v42))); // 06c44
        if (ex) v43 = asuint(fadd(asfloat(v48), asfloat(v47))); // 06c48
        if (ex) v48 = 0x1u & v50; // 06c4c
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v52))); // 06c50
        if (ex) v36 = asuint(fmul(0.003921569f, asfloat(v36))); // 06c54
        if (ex) v45 = asuint(fadd(fmul(asfloat(v44), asfloat(v42)), asfloat(v45))); // 06c5c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v39))); // 06c60
        if (ex) v42 = asuint(rcp_(asfloat(v43))); // 06c64
        vcc = ex && (0x1u == v48); // 06c68
        m2 = ex && (0.0f < asfloat(v46)); // 06c6c
        if (ex) v36 = asuint(fmul(asfloat(v36), asfloat(v36))); // 06c74
        if (ex) v45 = asuint(fadd(fmul(asfloat(v47), asfloat(v39)), asfloat(v45))); // 06c78
        vcc = vcc || m2; scc = vcc; // 06c7c
        m2 = ex && (0.0f == asfloat(v43)); // 06c80
        if (ex) v36 = vcc ? 0x0u : v36; // 06c88
        if (ex) v39 = asuint(fmul(asfloat(v42), asfloat(v45))); // 06c90
        if (ex) v36 = m2 ? v36 : v39; // 06c94
        if (ex) v39 = asuint(saturate(fadd(asfloat(v41), asfloat(v36)))); // 06c9c
        if (ex) v41 = vcc ? v36 : v39; // 06ca4
        j_06ce0 = j_06ce0 || (true); live = !(true); // 06ca8
    }
    live = live || j_06cac; j_06cac = false; // 06cac
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v36, v5), 0)); v36 = asuint(t.x); } // 06cb8
        if (ex) v36 = asuint(float(v36 & 0xffu)); // 06cc8
        if (ex) v36 = asuint(fmul(0.003921569f, asfloat(v36))); // 06ccc
        if (ex) v41 = asuint(saturate(fadd(fmul(asfloat(v36), asfloat(v36)), asfloat(v41)))); // 06cd4
    }
    live = live || j_06ce0; j_06ce0 = false; // 06ce0
    if (live) {
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v41))); // 06ce0
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v41))); // 06ce4
    }
    live = live || j_06ce8; j_06ce8 = false; // 06ce8
    if (live) {
        vcc = ex && (0.0001f < asfloat(v11)); // 06ce8
        m2 = ex && (0.0001f < asfloat(v15)); // 06cf0
        m2 = vcc || m2; scc = m2; // 06cfc
        { bool t = m2; m30 = ex; ex = ex && t; scc = ex; } // 06d00
        j_088c8 = j_088c8 || (!ex); live = !(!ex); // 06d04
    }
    if (live) {
        if (ex) v36 = v31 >> (0x3u & 31u); // 06d18
        if (ex) v39 = asuint(saturate(fadd(asfloat(v40), asfloat(v40)))); // 06d1c
        if (ex) v41 = 0x3u & v31; // 06d24
        if (ex) v42 = asuint(fmul(asfloat(v9), asfloat(v23))); // 06d28
        if (ex) v36 = 0x1u & v36; // 06d2c
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v39))); // 06d30
        vcc = ex && (0x1u == v41); // 06d34
        if (ex) v39 = asuint(fmul(asfloat(v9), asfloat(v24))); // 06d38
        m2 = ex && (0.0f == asfloat(v40)); // 06d3c
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 06d48
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 06d50
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 06d58
        m8 = ex && (0x1u == v36); // 06d64
        if (ex) v36 = asuint(fmul(asfloat(v9), asfloat(v25))); // 06d6c
        m10 = vcc || m8; scc = m10; // 06d70
        vcc = m10 && m2; scc = vcc; // 06d74
        if (ex) v28 = asuint(fadd(fmul(asfloat(s19), asfloat(v42)), asfloat(v28))); // 06d7c
        if (ex) v29 = asuint(fadd(fmul(asfloat(s19), asfloat(v36)), asfloat(v29))); // 06d80
        if (ex) v27 = asuint(fadd(fmul(asfloat(s19), asfloat(v39)), asfloat(v27))); // 06d84
        scc = s20 != 0x0u; // 06d88
        m32 = scc ? ex : false; // 06d8c
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 06d90
        j_06db4 = j_06db4 || (!ex); live = !(!ex); // 06d94
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 06da4
        if (ex) v36 = s15; // 06db0
    }
    live = live || j_06db4; j_06db4 = false; // 06db4
    if (live) {
        ex = m10 && !ex; scc = ex; // 06db4
        j_06ddc = j_06ddc || (!ex); live = !(!ex); // 06db8
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 06dc8
        if (ex) v36 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(s17))); // 06dd4
    }
    live = live || j_06ddc; j_06ddc = false; // 06ddc
    if (live) {
        ex = m10; // 06ddc
        if (ex) v41 = s16; // 06de0
        if (ex) v42 = s18; // 06de4
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 06de8
        j_06e0c = j_06e0c || (!ex); live = !(!ex); // 06dec
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 06dfc
        if (ex) v42 = s15; // 06e08
    }
    live = live || j_06e0c; j_06e0c = false; // 06e0c
    if (live) {
        ex = m10 && !ex; scc = ex; // 06e0c
        j_06e30 = j_06e30 || (!ex); live = !(!ex); // 06e10
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 06e20
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v42))); // 06e2c
    }
    live = live || j_06e30; j_06e30 = false; // 06e30
    if (live) {
        ex = m10; // 06e30
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 06e40
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 06e48
        j_06e58 = j_06e58 || (!ex); live = !(!ex); // 06e4c
    }
    if (live) {
        if (ex) v39 = s18; // 06e54
    }
    live = live || j_06e58; j_06e58 = false; // 06e58
    if (live) {
        ex = m10 && !ex; scc = ex; // 06e58
        j_06e6c = j_06e6c || (!ex); live = !(!ex); // 06e5c
    }
    if (live) {
        if (ex) v39 = asuint(fadd(fmul(asfloat(v40), asfloat(s17)), asfloat(s16))); // 06e64
    }
    live = live || j_06e6c; j_06e6c = false; // 06e6c
    if (live) {
        ex = m10; // 06e6c
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 06e70
        j_06e98 = j_06e98 || (!ex); live = !(!ex); // 06e74
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 06e88
        if (ex) v43 = s15; // 06e94
    }
    live = live || j_06e98; j_06e98 = false; // 06e98
    if (live) {
        ex = m10 && !ex; scc = ex; // 06e98
        j_06ec4 = j_06ec4 || (!ex); live = !(!ex); // 06e9c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 06eb0
        if (ex) v43 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v41))); // 06ebc
    }
    live = live || j_06ec4; j_06ec4 = false; // 06ec4
    if (live) {
        ex = m10; // 06ec4
        m10 = m2 != true; scc = m10; // 06ec8
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 06ecc
        j_06f34 = j_06f34 || (!ex); live = !(!ex); // 06ed0
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 06ee0
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 06ee8
        if (ex) v41 = asuint(fsub(asfloat(s17), asfloat(s16))); // 06ef4
        if (ex) v44 = asuint(fsub(asfloat(v9), asfloat(s16))); // 06efc
        if (ex) v45 = asuint(fsub(asfloat(s18), asfloat(v39))); // 06f00
        if (ex) v46 = asuint(fsub(asfloat(s19), asfloat(v43))); // 06f04
        if (ex) v47 = asuint(fsub(asfloat(s15), asfloat(v42))); // 06f08
        if (ex) v41 = asuint(rcp_(asfloat(v41))); // 06f0c
        if (ex) v41 = asuint(saturate(fmul(asfloat(v44), asfloat(v41)))); // 06f10
        if (ex) v44 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 06f18
        if (ex) v44 = asuint(fmul(asfloat(v41), asfloat(v44))); // 06f20
        if (ex) v41 = asuint(fmul(asfloat(v41), asfloat(v44))); // 06f24
        if (ex) v42 = asuint(fadd(fmul(asfloat(v41), asfloat(v47)), asfloat(v42))); // 06f28
        if (ex) v43 = asuint(fadd(fmul(asfloat(v41), asfloat(v46)), asfloat(v43))); // 06f2c
        if (ex) v39 = asuint(fadd(fmul(asfloat(v45), asfloat(v41)), asfloat(v39))); // 06f30
    }
    live = live || j_06f34; j_06f34 = false; // 06f34
    if (live) {
        ex = m10; // 06f34
        if (ex) v41 = 0x3f666666u; // 06f38
        m8 = m8 != true; scc = m8; // 06f40
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 06f48
        j_06f6c = j_06f6c || (!ex); live = !(!ex); // 06f4c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 06f5c
        if (ex) v41 = s8; // 06f68
    }
    live = live || j_06f6c; j_06f6c = false; // 06f6c
    if (live) {
        ex = m16; // 06f6c
        if (ex) v31 = v31 >> (0x6u & 31u); // 06f70
        if (ex) v31 = 0x1u & v31; // 06f74
        m8 = ex && (0x1u == v31); // 06f78
        m8 = m8 || vcc; scc = m8; // 06f80
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 06f84
        j_06fc4 = j_06fc4 || (!ex); live = !(!ex); // 06f88
    }
    if (live) {
        if (ex) v26 = asuint(fmul(asfloat(v33), asfloat(v25))); // 06f8c
        if (ex) v31 = 0x3ba3d70au; // 06f90
        if (ex) v26 = asuint(fadd(fmul(asfloat(v35), asfloat(v23)), asfloat(v26))); // 06f98
        if (ex) v31 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v31))); // 06f9c
        if (ex) v26 = asuint(fadd(fmul(asfloat(v34), asfloat(v24)), asfloat(v26))); // 06fa4
        if (ex) v26 = asuint(fmul(asfloat(v26), asfloat(v26))); // 06fa8
        if (ex) v26 = asuint(saturate(fadd(fmul(fneg(asfloat(v26)), asfloat(v26)), 1.0f))); // 06fac
        if (ex) v26 = asuint(fmul(asfloat(v31), asfloat(v26))); // 06fb4
        if (ex) v28 = asuint(fadd(fmul(asfloat(v35), asfloat(v26)), asfloat(v28))); // 06fb8
        if (ex) v29 = asuint(fadd(fmul(asfloat(v33), asfloat(v26)), asfloat(v29))); // 06fbc
        if (ex) v27 = asuint(fadd(fmul(asfloat(v34), asfloat(v26)), asfloat(v27))); // 06fc0
    }
    live = live || j_06fc4; j_06fc4 = false; // 06fc4
    if (live) {
        ex = m16 && !ex; scc = ex; // 06fc4
        j_07028 = j_07028 || (!ex); live = !(!ex); // 06fc8
    }
    if (live) {
        if (ex) v26 = 0xc20u & v26; // 06fcc
        m10 = ex && (0x5u != v37); // 06fd4
        m8 = ex && (0x0u == v26); // 06fdc
        m0 = m0 && m8; scc = m0; // 06fe4
        m0 = m0 && m10; scc = m0; // 06fe8
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 06fec
        if (ex) v26 = asuint(fmul(asfloat(v33), asfloat(v25))); // 06ff0
        if (ex) v31 = 0x3ba3d70au; // 06ff4
        if (ex) v26 = asuint(fadd(fmul(asfloat(v35), asfloat(v23)), asfloat(v26))); // 06ffc
        if (ex) v31 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v31))); // 07000
        if (ex) v26 = asuint(fadd(fmul(asfloat(v34), asfloat(v24)), asfloat(v26))); // 07008
        if (ex) v26 = asuint(fmul(asfloat(v26), asfloat(v26))); // 0700c
        if (ex) v26 = asuint(saturate(fadd(fmul(fneg(asfloat(v26)), asfloat(v26)), 1.0f))); // 07010
        if (ex) v26 = asuint(fmul(asfloat(v31), asfloat(v26))); // 07018
        if (ex) v28 = asuint(fadd(fmul(asfloat(v35), asfloat(v26)), asfloat(v28))); // 0701c
        if (ex) v29 = asuint(fadd(fmul(asfloat(v33), asfloat(v26)), asfloat(v29))); // 07020
        if (ex) v27 = asuint(fadd(fmul(asfloat(v34), asfloat(v26)), asfloat(v27))); // 07024
    }
    live = live || j_07028; j_07028 = false; // 07028
    if (live) {
        ex = m16; // 07028
        if (ex) v26 = 0x3ecccccdu; // 07034
        if (ex) v26 = vcc ? v26 : 0x40200000u; // 0703c
        if (ex) v26 = asuint(vmax(asfloat(v9), asfloat(v26))); // 07044
        if (ex) v31 = asuint(fmul(asfloat(v43), asfloat(v26))); // 07048
        if (ex) v26 = asuint(sqrt_(asfloat(v42))); // 0704c
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 07054
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0705c
        j_07080 = j_07080 || (!ex); live = !(!ex); // 07060
    }
    if (live) {
        if (ex) v33 = 0x3e4ccccdu; // 07064
        if (ex) v33 = vcc ? v33 : 0x41000000u; // 0706c
        if (ex) v34 = asuint(vmin(asfloat(v33), asfloat(v31))); // 07074
        if (ex) v33 = s8; // 0707c
    }
    live = live || j_07080; j_07080 = false; // 07080
    if (live) {
        ex = m2 && !ex; scc = ex; // 07080
        j_070c4 = j_070c4 || (!ex); live = !(!ex); // 07084
    }
    if (live) {
        if (ex) v33 = asuint(fadd(fmul(0.65f, asfloat(v40)), 1.0f)); // 07088
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 07098
        if (ex) v34 = s0; // 070a0
        m0 = ex && (asfloat(v40) > asfloat(v38)); // 070a4
        if (ex) v31 = asuint(fadd(fmul(asfloat(v33), asfloat(v31)), -8.0f)); // 070ac
        if (ex) v33 = m0 ? v34 : s8; // 070b4
        if (ex) v34 = asuint(fadd(fmul(asfloat(v40), asfloat(v31)), 8.0f)); // 070bc
    }
    live = live || j_070c4; j_070c4 = false; // 070c4
    if (live) {
        ex = m2; // 070c4
        if (ex) v35 = asuint(fmul(asfloat(s13), asfloat(v25))); // 070c8
        if (ex) v25 = asuint(fmul(asfloat(s12), asfloat(v34))); // 070cc
        if (ex) v31 = asuint(fmul(asfloat(s13), asfloat(v34))); // 070d0
        if (ex) v34 = asuint(fmul(asfloat(s14), asfloat(v34))); // 070d4
        m8 = vcc != true; scc = m8; // 070dc
        if (ex) v35 = asuint(fadd(fmul(asfloat(s12), asfloat(v23)), asfloat(v35))); // 070e0
        if (ex) v23 = 0xfffffffdu + v37; // 070e4
        if (ex) v35 = asuint(fadd(fmul(asfloat(s14), asfloat(v24)), asfloat(v35))); // 070e8
        m0 = ex && (0x1u < v23); // 070ec
        if (ex) v24 = 0x3c4ccccdu; // 070f4
        m2 = ex && (-0.0f > asfloat(v35)); // 070fc
        m0 = m0 && m8; scc = m0; // 07108
        if (ex) v23 = m2 ? 0x3f800000u : 0x0u; // 0710c
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 07114
        j_07138 = j_07138 || (!ex); live = !(!ex); // 07118
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 07128
        if (ex) v24 = s0; // 07134
    }
    live = live || j_07138; j_07138 = false; // 07138
    if (live) {
        ex = m8; // 07138
        if (ex) v35 = 0x3f933333u; // 07154
        if (ex) v40 = asuint(fsub(asfloat(v28), asfloat(v25))); // 0715c
        if (ex) v37 = 0x40c00000u; // 07160
        if (ex) v31 = asuint(fsub(asfloat(v29), asfloat(v31))); // 07168
        if (ex) v34 = asuint(fsub(asfloat(v27), asfloat(v34))); // 0716c
        if (ex) v25 = vcc ? v35 : 0x3fa00000u; // 07170
        if (ex) v45 = m32 ? 0x40000000u : 0x3f800000u; // 07178
        if (ex) v35 = vcc ? v37 : 0x42000000u; // 07180
        if (ex) v44 = v33 >> (0x2u & 31u); // 07188
        if (ex) v46 = v33 >> (0x9u & 31u); // 0718c
        if (ex) v46 = 0x1u & v46; // 07190
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07198
        { uint2 w = cbv_at(e_1_100, 360u); s34 = view_dword(w, 0u); s35 = view_dword(w, 1u); } // 071a0
        { uint2 w = cbv_at(e_1_100, 376u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); } // 071a8
        if (ex) v37 = asuint(fmul(asfloat(s9), asfloat(v40))); // 071b4
        if (ex) v42 = asuint(fmul(asfloat(s11), asfloat(v40))); // 071b8
        if (ex) v43 = asuint(fmul(asfloat(s8), asfloat(v40))); // 071bc
        if (ex) v50 = asuint(fmul(asfloat(s35), asfloat(v28))); // 071c0
        if (ex) v28 = asuint(fmul(asfloat(s34), asfloat(v28))); // 071c4
        if (ex) v37 = asuint(fadd(fmul(asfloat(s13), asfloat(v31)), asfloat(v37))); // 071c8
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v31)), asfloat(v42))); // 071cc
        if (ex) v43 = asuint(fadd(fmul(asfloat(s12), asfloat(v31)), asfloat(v43))); // 071d0
        { uint2 w = cbv_at(e_1_100, 392u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 071d4
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); } // 071dc
        if (ex) v37 = asuint(fadd(fmul(asfloat(s17), asfloat(v34)), asfloat(v37))); // 071e4
        if (ex) v42 = asuint(fadd(fmul(asfloat(s19), asfloat(v34)), asfloat(v42))); // 071e8
        if (ex) v43 = asuint(fadd(fmul(asfloat(s16), asfloat(v34)), asfloat(v43))); // 071ec
        { uint2 w = cbv_at(e_1_100, 408u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 071f0
        if (ex) v50 = asuint(fadd(fmul(asfloat(s33), asfloat(v29)), asfloat(v50))); // 071f8
        if (ex) v37 = asuint(fadd(asfloat(s21), asfloat(v37))); // 071fc
        if (ex) v42 = asuint(fadd(asfloat(s23), asfloat(v42))); // 07200
        if (ex) v28 = asuint(fadd(fmul(asfloat(s32), asfloat(v29)), asfloat(v28))); // 07204
        if (ex) v47 = asuint(fmul(-0.5f, asfloat(v37))); // 07208
        if (ex) v48 = asuint(rcp_(asfloat(v42))); // 0720c
        if (ex) v49 = asuint(fmul(0.5f, asfloat(v42))); // 07210
        if (ex) v47 = asuint(fadd(fmul(0.5f, asfloat(v42)), asfloat(v47))); // 07214
        if (ex) v37 = asuint(rcp_(asfloat(v35))); // 07218
        if (ex) v35 = asuint(fadd(asfloat(s20), asfloat(v43))); // 0721c
        if (ex) v50 = asuint(fadd(fmul(asfloat(s9), asfloat(v27)), asfloat(v50))); // 07224
        if (ex) v28 = asuint(fadd(fmul(asfloat(s8), asfloat(v27)), asfloat(v28))); // 07228
        if (ex) v49 = asuint(fadd(fmul(0.5f, asfloat(v35)), asfloat(v49))); // 0722c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v47), asfloat(v48)), fneg(asfloat(v4)))); // 07230
        if (ex) v29 = asuint(fadd(asfloat(s1), asfloat(v50))); // 07238
        if (ex) v28 = asuint(fadd(asfloat(s0), asfloat(v28))); // 0723c
        m0 = ex; // 07240
        if (ex) v43 = asuint(fadd(fmul(asfloat(v49), asfloat(v48)), fneg(asfloat(v10)))); // 07244
        if (ex) v42 = asuint(fmul(asfloat(v35), asfloat(v37))); // 0724c
        if (ex) v35 = asuint(fmul(asfloat(s10), asfloat(v40))); // 07250
        if (ex) v27 = asuint(rcp_(asfloat(v29))); // 07254
        if (ex) v29 = 0x1u & v44; // 07258
        if (ex) v43 = asuint(fmul(asfloat(v43), asfloat(v37))); // 0725c
        if (ex) v40 = asuint(fmul(asfloat(s13), asfloat(v42))); // 07260
        if (ex) v35 = asuint(fadd(fmul(asfloat(s14), asfloat(v31)), asfloat(v35))); // 07264
        vcc = ex && (0x1u == v29); // 07268
        if (ex) v31 = asuint(fmul(asfloat(s12), asfloat(v43))); // 0726c
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v40))); // 07270
        if (ex) v35 = asuint(fadd(fmul(asfloat(s18), asfloat(v34)), asfloat(v35))); // 07274
        if (ex) v34 = asuint(fmul(asfloat(v49), asfloat(v48))); // 07278
        if (ex) v49 = asuint(fmul(asfloat(v45), asfloat(v42))); // 0727c
        if (ex) v40 = asuint(fadd(fmul(asfloat(v31), asfloat(v31)), asfloat(v40))); // 07280
        if (ex) v44 = asuint(fadd(asfloat(s22), asfloat(v35))); // 07284
        if (ex) v35 = asuint(fmul(asfloat(v47), asfloat(v48))); // 07288
        if (ex) v31 = asuint(sqrt_(asfloat(v40))); // 0728c
        if (ex) v40 = asuint(fmul(asfloat(v28), asfloat(v27))); // 07290
        if (ex) v28 = vcc ? v39 : v36; // 07294
        if (ex) v27 = 0x3f800000u; // 07298
        if (ex) v29 = asuint(fadd(fmul(asfloat(v44), asfloat(v48)), fneg(asfloat(v40)))); // 0729c
        if (ex) v44 = asuint(fmul(asfloat(v44), asfloat(v48))); // 072a4
        if (ex) v31 = asuint(rcp_(asfloat(v31))); // 072a8
        if (ex) v39 = asuint(fmul(asfloat(v29), asfloat(v37))); // 072ac
        if (ex) v29 = vcc ? v41 : v26; // 072b0
        if (ex) v41 = asuint(fmul(asfloat(v45), asfloat(v43))); // 072b4
        if (ex) v45 = asuint(fmul(asfloat(v45), asfloat(v39))); // 072b8
        if (ex) v10 = asuint(fadd(fmul(asfloat(v41), asfloat(v31)), asfloat(v10))); // 072bc
        if (ex) v41 = asuint(fadd(fmul(asfloat(v49), asfloat(v31)), asfloat(v4))); // 072c0
        if (ex) v40 = asuint(fadd(fmul(asfloat(v45), asfloat(v31)), asfloat(v40))); // 072c8
        if (ex) v31 = 0xffffffffu; // 072cc
        ex = ex && (0x1u == v46); // 072d0
        if (ex) v27 = asuint(fsub(asfloat(v44), asfloat(v40))); // 072d4
        if (ex) v31 = asuint(fsub(asfloat(v40), asfloat(v27))); // 072d8
        if (ex) v27 = asuint(vmax(abs(asfloat(v27)), asfloat(v31))); // 072dc
        if (ex) v31 = 0x0u; // 072e4
        ex = m0; // 072e8
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v10))); // 072f4
        if (ex) v46 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v41))); // 072fc
        if (ex) v47 = 0x20u & v33; // 07304
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v40))); // 07308
        m24 = ex; // 07310
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 07318
        s1 = 0xc00000u; // 07320
        s2 = 0x14000000u; // 07328
        s3 = 0x0u; // 0732c
        s32 = s0 << (0x5u & 31u); scc = s32 != 0u; // 07334
        s0 = 0x1b6u; // 07338
        heap19 = s32; // the heap view at that byte offset // 0733c
        if (ex) { float4 t = heap_tex(heap19).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v46)), 0.0f); v44 = asuint(t.x); } // 07348
        vcc = ex && (0.0f > asfloat(v44)); // 07358
        if (ex) v46 = 0x7fffffffu & v44; // 0735c
        if (ex) v44 = vcc ? v26 : v29; // 07364
        ex = ex && (0x0u == v47); // 07368
        j_0802c = j_0802c || (!ex); live = !(!ex); // 0736c
    }
    if (live) {
        m26 = ex; // 07370
        ex = ex && (0xffffffffu == v31); // 07374
        j_073d4 = j_073d4 || (!ex); live = !(!ex); // 07378
    }
    if (live) {
        if (ex) v34 = asuint(fsub(1.0f, asfloat(v46))); // 07384
        if (ex) v35 = vcc ? v28 : v36; // 07388
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v45))); // 0738c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07394
        m2 = ex; // 0739c
        if (ex) v34 = asuint(fadd(asfloat(s23), asfloat(v34))); // 073a4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 073a8
        if (ex) v35 = asuint(fmul(asfloat(v35), asfloat(v34))); // 073ac
        if (ex) v34 = 0x3f800000u; // 073b0
        ex = ex && (asfloat(v47) < asfloat(v35)); // 073b4
        m0 = ex && (asfloat(v46) < asfloat(v45)); // 073b8
        if (ex) v34 = m0 ? asuint(0.0f) : asuint(-1.0f); // 073c0
        if (ex) v34 = asuint(fadd(fmul(asfloat(v44), asfloat(v34)), 1.0f)); // 073c8
        ex = m2; // 073d0
    }
    live = live || j_073d4; j_073d4 = false; // 073d4
    if (live) {
        ex = m26 && !ex; scc = ex; // 073d4
        if (ex) v34 = asuint(fsub(asfloat(v45), asfloat(v46))); // 073d8
        if (ex) v35 = asuint(fmul(asfloat(v37), asfloat(v27))); // 073dc
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 073e0
        if (ex) v34 = asuint(fadd(fmul(asfloat(v37), asfloat(v27)), asfloat(v34))); // 073e4
        m0 = ex && (abs(asfloat(v34)) < asfloat(v35)); // 073e8
        if (ex) v34 = m0 ? v44 : 0x3f800000u; // 073f0
        ex = m26; // 073f8
        heap20 = s32; // the heap view at that byte offset // 073fc
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v10))); // 07404
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 07408
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 0740c
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v42))); // 07410
        s0 = 0x1b6u; // 07414
        s1 = 0xc00000u; // 07418
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v35))); // 07420
        s2 = 0x14000000u; // 07428
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 0742c
        s3 = 0x0u; // 07434
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v40))); // 07438
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v39))); // 0743c
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 07440
        if (ex) { float4 t = heap_tex(heap20).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 0744c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v37))); // 07458
        m2 = ex; // 0745c
        m0 = ex && (0.0f > asfloat(v42)); // 07464
        if (ex) v42 = 0x7fffffffu & v42; // 0746c
        if (ex) v37 = m0 ? v26 : v29; // 07474
        ex = ex && (0xffffffffu == v31); // 0747c
        j_074e0 = j_074e0 || (!ex); live = !(!ex); // 07480
    }
    if (live) {
        if (ex) v46 = asuint(fsub(1.0f, asfloat(v42))); // 0748c
        if (ex) v47 = m0 ? v28 : v36; // 07490
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v39))); // 07498
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 074a0
        m8 = ex; // 074ac
        if (ex) v46 = asuint(fadd(asfloat(s23), asfloat(v46))); // 074b0
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 074b4
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v46))); // 074b8
        if (ex) v46 = 0x3f800000u; // 074bc
        ex = ex && (asfloat(v48) < asfloat(v47)); // 074c0
        m0 = ex && (asfloat(v42) < asfloat(v39)); // 074c4
        if (ex) v39 = m0 ? asuint(0.0f) : asuint(-1.0f); // 074cc
        if (ex) v46 = asuint(fadd(fmul(asfloat(v37), asfloat(v39)), 1.0f)); // 074d4
        ex = m8; // 074dc
    }
    live = live || j_074e0; j_074e0 = false; // 074e0
    if (live) {
        ex = m2 && !ex; scc = ex; // 074e0
        if (ex) v39 = asuint(fsub(asfloat(v39), asfloat(v42))); // 074e4
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 074e8
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 074ec
        if (ex) v39 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v39))); // 074f0
        m0 = ex && (abs(asfloat(v39)) < asfloat(v42)); // 074f4
        if (ex) v46 = m0 ? v37 : 0x3f800000u; // 074fc
        ex = m2; // 07504
        heap21 = s32; // the heap view at that byte offset // 07508
        if (ex) v39 = asuint(fadd(asfloat(v44), asfloat(v41))); // 07510
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v44))); // 07514
        if (ex) v37 = asuint(fadd(asfloat(v43), asfloat(v35))); // 07518
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0751c
        s0 = 0x1b6u; // 07520
        s1 = 0xc00000u; // 07524
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v39))); // 0752c
        s2 = 0x14000000u; // 07534
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 07538
        s3 = 0x0u; // 07540
        if (ex) v40 = asuint(fadd(asfloat(v45), asfloat(v40))); // 07544
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v45))); // 07548
        if (ex) { float4 t = heap_tex(heap21).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v41)), 0.0f); v41 = asuint(t.x); } // 07550
        if (ex) v35 = asuint(fmul(asfloat(v34), asfloat(v46))); // 0755c
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v10))); // 07560
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 07564
        m2 = ex; // 0756c
        m0 = ex && (0.0f > asfloat(v41)); // 07574
        if (ex) v41 = 0x7fffffffu & v41; // 0757c
        if (ex) v10 = m0 ? v26 : v29; // 07584
        ex = ex && (0xffffffffu == v31); // 0758c
        j_075f0 = j_075f0 || (!ex); live = !(!ex); // 07590
    }
    if (live) {
        if (ex) v43 = asuint(fsub(1.0f, asfloat(v41))); // 0759c
        if (ex) v47 = m0 ? v28 : v36; // 075a0
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v34))); // 075a8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 075b0
        m8 = ex; // 075bc
        if (ex) v43 = asuint(fadd(asfloat(s23), asfloat(v43))); // 075c0
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v48))); // 075c4
        if (ex) v48 = 0x3f800000u; // 075c8
        if (ex) v43 = asuint(fmul(asfloat(v47), asfloat(v43))); // 075cc
        ex = ex && (asfloat(v49) < asfloat(v43)); // 075d0
        m0 = ex && (asfloat(v41) < asfloat(v34)); // 075d4
        if (ex) v34 = m0 ? asuint(0.0f) : asuint(-1.0f); // 075dc
        if (ex) v48 = asuint(fadd(fmul(asfloat(v10), asfloat(v34)), 1.0f)); // 075e4
        ex = m8; // 075ec
    }
    live = live || j_075f0; j_075f0 = false; // 075f0
    if (live) {
        ex = m2 && !ex; scc = ex; // 075f0
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v41))); // 075f4
        if (ex) v41 = asuint(fmul(asfloat(v46), asfloat(v27))); // 075f8
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 075fc
        if (ex) v34 = asuint(fadd(fmul(asfloat(v46), asfloat(v27)), asfloat(v34))); // 07600
        m0 = ex && (abs(asfloat(v34)) < asfloat(v41)); // 07604
        if (ex) v48 = m0 ? v10 : 0x3f800000u; // 0760c
        ex = m2; // 07614
        heap22 = s32; // the heap view at that byte offset // 07618
        if (ex) v47 = asuint(fadd(asfloat(v44), asfloat(v39))); // 07620
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v37))); // 07624
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v42))); // 07628
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v44))); // 0762c
        s0 = 0x1b6u; // 07630
        s1 = 0xc00000u; // 07634
        s2 = 0x14000000u; // 0763c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v41))); // 07640
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v47))); // 07648
        s3 = 0x0u; // 07650
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 07654
        if (ex) { float4 t = heap_tex(heap22).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v34)), 0.0f); v44 = asuint(t.x); } // 0765c
        if (ex) v34 = asuint(fadd(asfloat(v45), asfloat(v40))); // 07668
        if (ex) v10 = asuint(fmul(asfloat(v35), asfloat(v48))); // 0766c
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v46))); // 07670
        m2 = ex; // 07674
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v34))); // 07678
        m0 = ex && (0.0f > asfloat(v44)); // 07684
        if (ex) v45 = 0x7fffffffu & v44; // 0768c
        if (ex) v35 = m0 ? v26 : v29; // 07694
        ex = ex && (0xffffffffu == v31); // 0769c
        j_07700 = j_07700 || (!ex); live = !(!ex); // 076a0
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 076ac
        if (ex) v46 = m0 ? v28 : v36; // 076b0
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v37))); // 076b8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 076c0
        m8 = ex; // 076cc
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 076d0
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 076d4
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 076d8
        if (ex) v44 = 0x3f800000u; // 076dc
        ex = ex && (asfloat(v48) < asfloat(v46)); // 076e0
        m0 = ex && (asfloat(v45) < asfloat(v37)); // 076e4
        if (ex) v37 = m0 ? asuint(0.0f) : asuint(-1.0f); // 076ec
        if (ex) v44 = asuint(fadd(fmul(asfloat(v35), asfloat(v37)), 1.0f)); // 076f4
        ex = m8; // 076fc
    }
    live = live || j_07700; j_07700 = false; // 07700
    if (live) {
        ex = m2 && !ex; scc = ex; // 07700
        if (ex) v37 = asuint(fsub(asfloat(v37), asfloat(v45))); // 07704
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 07708
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0770c
        if (ex) v37 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v37))); // 07710
        m0 = ex && (abs(asfloat(v37)) < asfloat(v44)); // 07714
        if (ex) v44 = m0 ? v35 : 0x3f800000u; // 0771c
        ex = m2; // 07724
        heap23 = s32; // the heap view at that byte offset // 07728
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v42))); // 07730
        if (ex) v42 = asuint(fadd(asfloat(v42), asfloat(v47))); // 07734
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v43))); // 07738
        if (ex) v41 = asuint(fadd(asfloat(v43), asfloat(v41))); // 0773c
        s3 = 0x0u; // 07740
        s2 = 0x14000000u; // 07744
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v42))); // 07748
        s1 = 0xc00000u; // 07750
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v41))); // 07758
        s0 = 0x1b6u; // 07760
        if (ex) v33 = 0x10u & v33; // 07764
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 07768
        m26 = ex; // 0776c
        if (ex) { float4 t = heap_tex(heap23).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v45)), 0.0f); v45 = asuint(t.x); } // 07774
        m0 = ex && (0x0u == v33); // 07780
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v39))); // 07788
        if (ex) v43 = asuint(fadd(asfloat(v39), asfloat(v34))); // 0778c
        if (ex) v39 = asuint(fmul(asfloat(v10), asfloat(v44))); // 07790
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 07794
        m2 = ex && (0.0f > asfloat(v45)); // 077a0
        if (ex) v45 = 0x7fffffffu & v45; // 077a8
        m8 = m0 || m2; scc = m8; // 077b0
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 077b4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 077bc
        if (ex) v10 = m2 ? v26 : v46; // 077c0
        ex = ex && (0xffffffffu == v31); // 077c8
        j_0782c = j_0782c || (!ex); live = !(!ex); // 077cc
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 077d8
        if (ex) v46 = m2 ? v28 : v36; // 077dc
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v34))); // 077e4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 077ec
        m8 = ex; // 077f8
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 077fc
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 07800
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 07804
        if (ex) v44 = 0x3f800000u; // 07808
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0780c
        m2 = ex && (asfloat(v45) < asfloat(v34)); // 07810
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 07818
        if (ex) v44 = asuint(fadd(fmul(asfloat(v34), asfloat(v10)), 1.0f)); // 07820
        ex = m8; // 07828
    }
    live = live || j_0782c; j_0782c = false; // 0782c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0782c
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v45))); // 07830
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 07834
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 07838
        if (ex) v34 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v34))); // 0783c
        m2 = ex && (abs(asfloat(v34)) < asfloat(v44)); // 07840
        if (ex) v44 = m2 ? v10 : 0x3f800000u; // 07848
        ex = m26; // 07850
        heap24 = s32; // the heap view at that byte offset // 07854
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v37))); // 0785c
        if (ex) v42 = asuint(fadd(asfloat(v37), asfloat(v42))); // 07860
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 07864
        if (ex) v41 = asuint(fadd(asfloat(v35), asfloat(v41))); // 07868
        s19 = 0x0u; // 0786c
        s18 = 0x14000000u; // 07870
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v42))); // 07874
        s17 = 0xc00000u; // 0787c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 07884
        s16 = 0x1b6u; // 0788c
        if (ex) v43 = asuint(fadd(asfloat(v33), asfloat(v43))); // 07890
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 07894
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 07898
        m26 = ex; // 0789c
        if (ex) { float4 t = heap_tex(heap24).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v37)), 0.0f); v37 = asuint(t.x); } // 078a4
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v33))); // 078b0
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 078b4
        m2 = ex && (0.0f > asfloat(v37)); // 078c0
        m8 = m0 || m2; scc = m8; // 078c8
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 078cc
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 078d4
        if (ex) v45 = 0x7fffffffu & v37; // 078d8
        if (ex) v37 = m2 ? v26 : v46; // 078e0
        ex = ex && (0xffffffffu == v31); // 078e8
        j_0794c = j_0794c || (!ex); live = !(!ex); // 078ec
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 078f8
        if (ex) v46 = m2 ? v28 : v36; // 078fc
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v33))); // 07904
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0790c
        m8 = ex; // 07918
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 0791c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 07920
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 07924
        if (ex) v44 = 0x3f800000u; // 07928
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0792c
        m2 = ex && (asfloat(v45) < asfloat(v33)); // 07930
        if (ex) v33 = m2 ? asuint(0.0f) : asuint(-1.0f); // 07938
        if (ex) v44 = asuint(fadd(fmul(asfloat(v33), asfloat(v37)), 1.0f)); // 07940
        ex = m8; // 07948
    }
    live = live || j_0794c; j_0794c = false; // 0794c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0794c
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v45))); // 07950
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 07954
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 07958
        if (ex) v33 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v33))); // 0795c
        m2 = ex && (abs(asfloat(v33)) < asfloat(v44)); // 07960
        if (ex) v44 = m2 ? v37 : 0x3f800000u; // 07968
        ex = m26; // 07970
        heap25 = s32; // the heap view at that byte offset // 07974
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v34))); // 0797c
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v42))); // 07980
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 07984
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 07988
        s19 = 0x0u; // 0798c
        s18 = 0x14000000u; // 07990
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v34))); // 07994
        s17 = 0xc00000u; // 0799c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 079a4
        s16 = 0x1b6u; // 079ac
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 079b0
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 079b4
        m26 = ex; // 079b8
        if (ex) { float4 t = heap_tex(heap25).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v45 = asuint(t.x); } // 079c0
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 079cc
        if (ex) v42 = asuint(fadd(asfloat(v35), asfloat(v43))); // 079d0
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 079d4
        m2 = ex && (0.0f > asfloat(v45)); // 079e0
        if (ex) v45 = 0x7fffffffu & v45; // 079e8
        m8 = m0 || m2; scc = m8; // 079f0
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 079f4
        if (ex) v43 = asuint(fmul(asfloat(v29), asfloat(v46))); // 079fc
        if (ex) v43 = m2 ? v26 : v43; // 07a00
        ex = ex && (0xffffffffu == v31); // 07a08
        j_07a6c = j_07a6c || (!ex); live = !(!ex); // 07a0c
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 07a18
        if (ex) v46 = m2 ? v28 : v36; // 07a1c
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v35))); // 07a24
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07a2c
        m8 = ex; // 07a38
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 07a3c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 07a40
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 07a44
        if (ex) v44 = 0x3f800000u; // 07a48
        ex = ex && (asfloat(v47) < asfloat(v46)); // 07a4c
        m2 = ex && (asfloat(v45) < asfloat(v35)); // 07a50
        if (ex) v35 = m2 ? asuint(0.0f) : asuint(-1.0f); // 07a58
        if (ex) v44 = asuint(fadd(fmul(asfloat(v35), asfloat(v43)), 1.0f)); // 07a60
        ex = m8; // 07a68
    }
    live = live || j_07a6c; j_07a6c = false; // 07a6c
    if (live) {
        ex = m26 && !ex; scc = ex; // 07a6c
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v45))); // 07a70
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 07a74
        if (ex) v43 = asuint(fsub(1.0f, asfloat(v43))); // 07a78
        if (ex) v35 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v35))); // 07a7c
        m2 = ex && (abs(asfloat(v35)) < asfloat(v44)); // 07a80
        if (ex) v44 = m2 ? v43 : 0x3f800000u; // 07a88
        ex = m26; // 07a90
        heap26 = s32; // the heap view at that byte offset // 07a94
        if (ex) v43 = asuint(fadd(asfloat(v37), asfloat(v34))); // 07a9c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v37))); // 07aa0
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v33))); // 07aa4
        if (ex) v41 = asuint(fadd(asfloat(v33), asfloat(v41))); // 07aa8
        s19 = 0x0u; // 07aac
        s18 = 0x14000000u; // 07ab0
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 07ab4
        s17 = 0xc00000u; // 07abc
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v41))); // 07ac4
        s16 = 0x1b6u; // 07acc
        if (ex) v42 = asuint(fadd(asfloat(v10), asfloat(v42))); // 07ad0
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 07ad4
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 07ad8
        m26 = ex; // 07adc
        if (ex) { float4 t = heap_tex(heap26).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v37)), 0.0f); v45 = asuint(t.x); } // 07ae4
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 07af0
        m2 = ex && (0.0f > asfloat(v45)); // 07af8
        if (ex) v45 = 0x7fffffffu & v45; // 07b00
        m8 = m0 || m2; scc = m8; // 07b08
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 07b0c
        if (ex) v10 = asuint(fmul(asfloat(v29), asfloat(v37))); // 07b14
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v42))); // 07b18
        if (ex) v10 = m2 ? v26 : v10; // 07b20
        ex = ex && (0xffffffffu == v31); // 07b28
        j_07b8c = j_07b8c || (!ex); live = !(!ex); // 07b2c
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 07b38
        if (ex) v46 = m2 ? v28 : v36; // 07b3c
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v37))); // 07b44
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07b4c
        m8 = ex; // 07b58
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 07b5c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 07b60
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 07b64
        if (ex) v44 = 0x3f800000u; // 07b68
        ex = ex && (asfloat(v47) < asfloat(v46)); // 07b6c
        m2 = ex && (asfloat(v45) < asfloat(v37)); // 07b70
        if (ex) v37 = m2 ? asuint(0.0f) : asuint(-1.0f); // 07b78
        if (ex) v44 = asuint(fadd(fmul(asfloat(v37), asfloat(v10)), 1.0f)); // 07b80
        ex = m8; // 07b88
    }
    live = live || j_07b8c; j_07b8c = false; // 07b8c
    if (live) {
        ex = m26 && !ex; scc = ex; // 07b8c
        if (ex) v37 = asuint(fsub(asfloat(v37), asfloat(v45))); // 07b90
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 07b94
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 07b98
        if (ex) v37 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v37))); // 07b9c
        m2 = ex && (abs(asfloat(v37)) < asfloat(v44)); // 07ba0
        if (ex) v44 = m2 ? v10 : 0x3f800000u; // 07ba8
        ex = m26; // 07bb0
        heap27 = s32; // the heap view at that byte offset // 07bb4
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v35))); // 07bbc
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v43))); // 07bc0
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v34))); // 07bc4
        if (ex) v41 = asuint(fadd(asfloat(v34), asfloat(v41))); // 07bc8
        s19 = 0x0u; // 07bcc
        s18 = 0x14000000u; // 07bd0
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v43))); // 07bd4
        s17 = 0xc00000u; // 07bdc
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 07be4
        s16 = 0x1b6u; // 07bec
        if (ex) v42 = asuint(fadd(asfloat(v33), asfloat(v42))); // 07bf0
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 07bf4
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 07bf8
        m26 = ex; // 07bfc
        if (ex) { float4 t = heap_tex(heap27).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v45 = asuint(t.x); } // 07c04
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v33))); // 07c10
        m2 = ex && (0.0f > asfloat(v45)); // 07c18
        if (ex) v45 = 0x7fffffffu & v45; // 07c20
        m8 = m0 || m2; scc = m8; // 07c28
        if (ex) v35 = m8 ? 0x3f800000u : 0x0u; // 07c2c
        if (ex) v33 = asuint(fmul(asfloat(v29), asfloat(v35))); // 07c34
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v42))); // 07c38
        if (ex) v33 = m2 ? v26 : v33; // 07c40
        ex = ex && (0xffffffffu == v31); // 07c48
        j_07cac = j_07cac || (!ex); live = !(!ex); // 07c4c
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 07c58
        if (ex) v46 = m2 ? v28 : v36; // 07c5c
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v35))); // 07c64
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07c6c
        m8 = ex; // 07c78
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 07c7c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 07c80
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 07c84
        if (ex) v44 = 0x3f800000u; // 07c88
        ex = ex && (asfloat(v47) < asfloat(v46)); // 07c8c
        m2 = ex && (asfloat(v45) < asfloat(v35)); // 07c90
        if (ex) v35 = m2 ? asuint(0.0f) : asuint(-1.0f); // 07c98
        if (ex) v44 = asuint(fadd(fmul(asfloat(v35), asfloat(v33)), 1.0f)); // 07ca0
        ex = m8; // 07ca8
    }
    live = live || j_07cac; j_07cac = false; // 07cac
    if (live) {
        ex = m26 && !ex; scc = ex; // 07cac
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v45))); // 07cb0
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 07cb4
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 07cb8
        if (ex) v35 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v35))); // 07cbc
        m2 = ex && (abs(asfloat(v35)) < asfloat(v44)); // 07cc0
        if (ex) v44 = m2 ? v33 : 0x3f800000u; // 07cc8
        ex = m26; // 07cd0
        heap28 = s32; // the heap view at that byte offset // 07cd4
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v37))); // 07cdc
        if (ex) v43 = asuint(fadd(asfloat(v37), asfloat(v43))); // 07ce0
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 07ce4
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 07ce8
        s19 = 0x0u; // 07cec
        s18 = 0x14000000u; // 07cf0
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 07cf4
        s17 = 0xc00000u; // 07cfc
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 07d04
        s16 = 0x1b6u; // 07d0c
        if (ex) v42 = asuint(fadd(asfloat(v34), asfloat(v42))); // 07d10
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 07d14
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 07d18
        m26 = ex; // 07d1c
        if (ex) { float4 t = heap_tex(heap28).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v37)), 0.0f); v37 = asuint(t.x); } // 07d24
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v34))); // 07d30
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 07d34
        m2 = ex && (0.0f > asfloat(v37)); // 07d40
        m8 = m0 || m2; scc = m8; // 07d48
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 07d4c
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 07d54
        if (ex) v45 = 0x7fffffffu & v37; // 07d58
        if (ex) v37 = m2 ? v26 : v46; // 07d60
        ex = ex && (0xffffffffu == v31); // 07d68
        j_07dcc = j_07dcc || (!ex); live = !(!ex); // 07d6c
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 07d78
        if (ex) v46 = m2 ? v28 : v36; // 07d7c
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v34))); // 07d84
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07d8c
        m8 = ex; // 07d98
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 07d9c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 07da0
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 07da4
        if (ex) v44 = 0x3f800000u; // 07da8
        ex = ex && (asfloat(v47) < asfloat(v46)); // 07dac
        m2 = ex && (asfloat(v45) < asfloat(v34)); // 07db0
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 07db8
        if (ex) v44 = asuint(fadd(fmul(asfloat(v34), asfloat(v37)), 1.0f)); // 07dc0
        ex = m8; // 07dc8
    }
    live = live || j_07dcc; j_07dcc = false; // 07dcc
    if (live) {
        ex = m26 && !ex; scc = ex; // 07dcc
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v45))); // 07dd0
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 07dd4
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 07dd8
        if (ex) v34 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v34))); // 07ddc
        m2 = ex && (abs(asfloat(v34)) < asfloat(v44)); // 07de0
        if (ex) v44 = m2 ? v37 : 0x3f800000u; // 07de8
        ex = m26; // 07df0
        heap29 = s32; // the heap view at that byte offset // 07df4
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v35))); // 07dfc
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v43))); // 07e00
        if (ex) v35 = asuint(fadd(asfloat(v33), asfloat(v41))); // 07e04
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v33))); // 07e08
        s19 = 0x0u; // 07e0c
        s18 = 0x14000000u; // 07e10
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v43))); // 07e14
        s17 = 0xc00000u; // 07e1c
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v35))); // 07e24
        s16 = 0x1b6u; // 07e2c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 07e30
        m26 = ex; // 07e34
        if (ex) { float4 t = heap_tex(heap29).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v41)), 0.0f); v45 = asuint(t.x); } // 07e3c
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v10))); // 07e48
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v42))); // 07e4c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v40))); // 07e50
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 07e54
        m2 = ex && (0.0f > asfloat(v45)); // 07e60
        if (ex) v45 = 0x7fffffffu & v45; // 07e68
        m8 = m0 || m2; scc = m8; // 07e70
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 07e74
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 07e7c
        if (ex) v44 = m2 ? v26 : v46; // 07e80
        ex = ex && (0xffffffffu == v31); // 07e88
        j_07eec = j_07eec || (!ex); live = !(!ex); // 07e8c
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v45))); // 07e98
        if (ex) v46 = m2 ? v28 : v36; // 07e9c
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v42))); // 07ea4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07eac
        m8 = ex; // 07eb8
        if (ex) v40 = asuint(fadd(asfloat(s23), asfloat(v40))); // 07ebc
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 07ec0
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v40))); // 07ec4
        if (ex) v40 = 0x3f800000u; // 07ec8
        ex = ex && (asfloat(v47) < asfloat(v46)); // 07ecc
        m2 = ex && (asfloat(v45) < asfloat(v42)); // 07ed0
        if (ex) v40 = m2 ? asuint(0.0f) : asuint(-1.0f); // 07ed8
        if (ex) v40 = asuint(fadd(fmul(asfloat(v40), asfloat(v44)), 1.0f)); // 07ee0
        ex = m8; // 07ee8
    }
    live = live || j_07eec; j_07eec = false; // 07eec
    if (live) {
        ex = m26 && !ex; scc = ex; // 07eec
        if (ex) v40 = asuint(fsub(asfloat(v42), asfloat(v45))); // 07ef0
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 07ef4
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 07ef8
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 07efc
        m2 = ex && (abs(asfloat(v40)) < asfloat(v42)); // 07f00
        if (ex) v40 = m2 ? v44 : 0x3f800000u; // 07f08
        ex = m26; // 07f10
        heap30 = s32; // the heap view at that byte offset // 07f14
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v37))); // 07f1c
        if (ex) v37 = asuint(fadd(asfloat(v37), asfloat(v43))); // 07f20
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v34))); // 07f24
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v35))); // 07f28
        s19 = 0x0u; // 07f2c
        s18 = 0x14000000u; // 07f30
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 07f34
        s17 = 0xc00000u; // 07f38
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v34))); // 07f40
        s16 = 0x1b6u; // 07f44
        m26 = ex; // 07f48
        if (ex) { float4 t = heap_tex(heap30).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v37)), 0.0f); v34 = asuint(t.x); } // 07f50
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v33))); // 07f5c
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v41))); // 07f60
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v33))); // 07f64
        m2 = ex && (0.0f > asfloat(v34)); // 07f6c
        if (ex) v34 = 0x7fffffffu & v34; // 07f74
        m0 = m0 || m2; scc = m0; // 07f7c
        if (ex) v35 = m0 ? 0x3f800000u : 0x0u; // 07f80
        if (ex) v35 = asuint(fmul(asfloat(v29), asfloat(v35))); // 07f88
        if (ex) v29 = asuint(fmul(asfloat(v39), asfloat(v40))); // 07f8c
        if (ex) v26 = m2 ? v26 : v35; // 07f90
        ex = ex && (0xffffffffu == v31); // 07f98
        j_07ffc = j_07ffc || (!ex); live = !(!ex); // 07f9c
    }
    if (live) {
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v34))); // 07fa8
        if (ex) v28 = m2 ? v28 : v36; // 07fac
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v33))); // 07fb4
        m2 = ex; // 07fb8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 07fc0
        if (ex) v10 = asuint(fadd(asfloat(s23), asfloat(v10))); // 07fcc
        if (ex) v31 = asuint(fadd(asfloat(s23), asfloat(v31))); // 07fd0
        if (ex) v28 = asuint(fmul(asfloat(v28), asfloat(v10))); // 07fd4
        if (ex) v10 = 0x3f800000u; // 07fd8
        ex = ex && (asfloat(v31) < asfloat(v28)); // 07fdc
        m0 = ex && (asfloat(v34) < asfloat(v33)); // 07fe0
        if (ex) v10 = m0 ? asuint(0.0f) : asuint(-1.0f); // 07fe8
        if (ex) v10 = asuint(fadd(fmul(asfloat(v10), asfloat(v26)), 1.0f)); // 07ff0
        ex = m2; // 07ff8
    }
    live = live || j_07ffc; j_07ffc = false; // 07ffc
    if (live) {
        ex = m26 && !ex; scc = ex; // 07ffc
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v10))); // 08000
        if (ex) v25 = asuint(fsub(asfloat(v33), asfloat(v34))); // 08004
        if (ex) v28 = asuint(fmul(asfloat(v10), asfloat(v27))); // 08008
        if (ex) v25 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v25))); // 0800c
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v26))); // 08010
        m0 = ex && (abs(asfloat(v25)) < asfloat(v28)); // 08014
        if (ex) v10 = m0 ? v10 : 0x3f800000u; // 0801c
        ex = m26; // 08024
        if (ex) v34 = asuint(fmul(asfloat(v29), asfloat(v10))); // 08028
    }
    live = live || j_0802c; j_0802c = false; // 0802c
    if (live) {
        ex = m24 && !ex; scc = ex; // 0802c
        j_0889c = j_0889c || (!ex); live = !(!ex); // 08030
    }
    if (live) {
        m26 = ex; // 08034
        ex = ex && (0xffffffffu == v31); // 08038
        j_08094 = j_08094 || (!ex); live = !(!ex); // 0803c
    }
    if (live) {
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v46))); // 08048
        if (ex) v47 = vcc ? v28 : v36; // 0804c
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v45))); // 08050
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 08058
        m0 = ex; // 08060
        if (ex) v33 = asuint(fadd(asfloat(s23), asfloat(v33))); // 08068
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 0806c
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v33))); // 08070
        if (ex) v33 = 0x3f800000u; // 08074
        ex = ex && (asfloat(v48) < asfloat(v47)); // 08078
        vcc = ex && (asfloat(v46) < asfloat(v45)); // 0807c
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 08080
        if (ex) v33 = asuint(fadd(fmul(asfloat(v44), asfloat(v33)), 1.0f)); // 08088
        ex = m0; // 08090
    }
    live = live || j_08094; j_08094 = false; // 08094
    if (live) {
        ex = m26 && !ex; scc = ex; // 08094
        if (ex) v33 = asuint(fsub(asfloat(v45), asfloat(v46))); // 08098
        if (ex) v45 = asuint(fmul(asfloat(v37), asfloat(v27))); // 0809c
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 080a0
        if (ex) v33 = asuint(fadd(fmul(asfloat(v37), asfloat(v27)), asfloat(v33))); // 080a4
        vcc = ex && (abs(asfloat(v33)) < asfloat(v45)); // 080a8
        if (ex) v33 = vcc ? v44 : 0x3f800000u; // 080b0
        ex = m26; // 080b4
        heap31 = s32; // the heap view at that byte offset // 080b8
        if (ex) v44 = asuint(fadd(asfloat(v43), asfloat(v10))); // 080c0
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 080c4
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 080c8
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v42))); // 080cc
        s0 = 0x1b6u; // 080d0
        s1 = 0xc00000u; // 080d4
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v44))); // 080dc
        s2 = 0x14000000u; // 080e4
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v46)), asfloat(v41))); // 080e8
        s3 = 0x0u; // 080f0
        if (ex) v45 = asuint(fadd(asfloat(v39), asfloat(v40))); // 080f4
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 080f8
        m26 = ex; // 080fc
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v45))); // 08100
        if (ex) { float4 t = heap_tex(heap31).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 0810c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v37))); // 08118
        vcc = ex && (0.0f > asfloat(v42)); // 08120
        if (ex) v42 = 0x7fffffffu & v42; // 08124
        if (ex) v37 = vcc ? v26 : v29; // 0812c
        ex = ex && (0xffffffffu == v31); // 08130
        j_0818c = j_0818c || (!ex); live = !(!ex); // 08134
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v42))); // 08140
        if (ex) v48 = vcc ? v28 : v36; // 08144
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v40))); // 08148
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 08150
        m0 = ex; // 08158
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 08160
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 08164
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 08168
        if (ex) v47 = 0x3f800000u; // 0816c
        ex = ex && (asfloat(v49) < asfloat(v48)); // 08170
        vcc = ex && (asfloat(v42) < asfloat(v40)); // 08174
        if (ex) v40 = vcc ? asuint(0.0f) : asuint(-1.0f); // 08178
        if (ex) v47 = asuint(fadd(fmul(asfloat(v37), asfloat(v40)), 1.0f)); // 08180
        ex = m0; // 08188
    }
    live = live || j_0818c; j_0818c = false; // 0818c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0818c
        if (ex) v40 = asuint(fsub(asfloat(v40), asfloat(v42))); // 08190
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 08194
        if (ex) v37 = asuint(fsub(1.0f, asfloat(v37))); // 08198
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 0819c
        vcc = ex && (abs(asfloat(v40)) < asfloat(v42)); // 081a0
        if (ex) v47 = vcc ? v37 : 0x3f800000u; // 081a8
        ex = m26; // 081ac
        heap32 = s32; // the heap view at that byte offset // 081b0
        if (ex) v37 = asuint(fadd(asfloat(v43), asfloat(v44))); // 081b8
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 081bc
        if (ex) v40 = asuint(fadd(asfloat(v46), asfloat(v41))); // 081c0
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v46))); // 081c4
        s0 = 0x1b6u; // 081c8
        s1 = 0xc00000u; // 081cc
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 081d4
        s2 = 0x14000000u; // 081dc
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 081e0
        s3 = 0x0u; // 081e8
        m26 = ex; // 081ec
        if (ex) { float4 t = heap_tex(heap32).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v44)), 0.0f); v46 = asuint(t.x); } // 081f4
        if (ex) v41 = asuint(fadd(asfloat(v39), asfloat(v45))); // 08200
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v39))); // 08204
        if (ex) v39 = asuint(fmul(asfloat(v33), asfloat(v47))); // 08208
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0820c
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 08210
        vcc = ex && (0.0f > asfloat(v46)); // 0821c
        if (ex) v46 = 0x7fffffffu & v46; // 08220
        if (ex) v10 = vcc ? v26 : v29; // 08228
        ex = ex && (0xffffffffu == v31); // 0822c
        j_08288 = j_08288 || (!ex); live = !(!ex); // 08230
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v46))); // 0823c
        if (ex) v48 = vcc ? v28 : v36; // 08240
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v33))); // 08244
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0824c
        m0 = ex; // 08254
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0825c
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 08260
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 08264
        if (ex) v47 = 0x3f800000u; // 08268
        ex = ex && (asfloat(v49) < asfloat(v48)); // 0826c
        vcc = ex && (asfloat(v46) < asfloat(v33)); // 08270
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 08274
        if (ex) v47 = asuint(fadd(fmul(asfloat(v10), asfloat(v33)), 1.0f)); // 0827c
        ex = m0; // 08284
    }
    live = live || j_08288; j_08288 = false; // 08288
    if (live) {
        ex = m26 && !ex; scc = ex; // 08288
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v46))); // 0828c
        if (ex) v46 = asuint(fmul(asfloat(v45), asfloat(v27))); // 08290
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 08294
        if (ex) v33 = asuint(fadd(fmul(asfloat(v45), asfloat(v27)), asfloat(v33))); // 08298
        vcc = ex && (abs(asfloat(v33)) < asfloat(v46)); // 0829c
        if (ex) v47 = vcc ? v10 : 0x3f800000u; // 082a4
        ex = m26; // 082a8
        heap33 = s32; // the heap view at that byte offset // 082ac
        if (ex) v46 = asuint(fadd(asfloat(v42), asfloat(v37))); // 082b4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v42))); // 082b8
        if (ex) v40 = asuint(fadd(asfloat(v43), asfloat(v40))); // 082bc
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v43))); // 082c0
        s0 = 0x1b6u; // 082c4
        s1 = 0xc00000u; // 082c8
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v46))); // 082d0
        s2 = 0x14000000u; // 082d8
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v40))); // 082dc
        s3 = 0x0u; // 082e4
        if (ex) v43 = asuint(fmul(asfloat(v39), asfloat(v47))); // 082e8
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 082ec
        m26 = ex; // 082f0
        if (ex) { float4 t = heap_tex(heap33).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v42)), 0.0f); v48 = asuint(t.x); } // 082f8
        if (ex) v42 = asuint(fadd(asfloat(v44), asfloat(v41))); // 08304
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v44))); // 08308
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v42))); // 0830c
        vcc = ex && (0.0f > asfloat(v48)); // 08318
        if (ex) v45 = 0x7fffffffu & v48; // 0831c
        if (ex) v41 = vcc ? v26 : v29; // 08324
        ex = ex && (0xffffffffu == v31); // 08328
        j_08384 = j_08384 || (!ex); live = !(!ex); // 0832c
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v45))); // 08338
        if (ex) v48 = vcc ? v28 : v36; // 0833c
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v44))); // 08340
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 08348
        m0 = ex; // 08350
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 08358
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 0835c
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 08360
        if (ex) v47 = 0x3f800000u; // 08364
        ex = ex && (asfloat(v49) < asfloat(v48)); // 08368
        vcc = ex && (asfloat(v45) < asfloat(v44)); // 0836c
        if (ex) v44 = vcc ? asuint(0.0f) : asuint(-1.0f); // 08370
        if (ex) v47 = asuint(fadd(fmul(asfloat(v41), asfloat(v44)), 1.0f)); // 08378
        ex = m0; // 08380
    }
    live = live || j_08384; j_08384 = false; // 08384
    if (live) {
        ex = m26 && !ex; scc = ex; // 08384
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(v45))); // 08388
        if (ex) v45 = asuint(fmul(asfloat(v39), asfloat(v27))); // 0838c
        if (ex) v41 = asuint(fsub(1.0f, asfloat(v41))); // 08390
        if (ex) v44 = asuint(fadd(fmul(asfloat(v39), asfloat(v27)), asfloat(v44))); // 08394
        vcc = ex && (abs(asfloat(v44)) < asfloat(v45)); // 08398
        if (ex) v47 = vcc ? v41 : 0x3f800000u; // 083a0
        ex = m26; // 083a4
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v46))); // 083b0
        if (ex) v40 = asuint(fadd(asfloat(v33), asfloat(v40))); // 083b4
        s0 = 0x1b6u; // 083b8
        s1 = 0xc00000u; // 083bc
        s2 = 0x14000000u; // 083c4
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v41))); // 083c8
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v40))); // 083cc
        s3 = 0x0u; // 083d0
        if (ex) v34 = asuint(fadd(fmul(asfloat(v38), asfloat(v34)), asfloat(v41))); // 083d4
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v40))); // 083dc
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v34 = asuint(t.x); } // 083e8
        vcc = ex && (0.0f > asfloat(v34)); // 083f8
        if (ex) v34 = asuint(fmul(asfloat(v43), asfloat(v47))); // 083fc
    }
    // ---- exchange count 3: s_bcnt1 of vcc at 08400. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[3u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_3 = xcount[3u * 2u + (gi >> 6u)];
    if (live) {
        s0 = xc_3; scc = s0 != 0u; // s_bcnt1 over the console wave: exchange count 3 // 08400
        j_0889c = j_0889c || (!scc); live = !(!scc); // 08404
    }
    if (live) {
        if (ex) v35 = asuint(fadd(asfloat(v37), asfloat(v42))); // 08408
        s33 = 0x4u; // 0840c
    }
    [loop] for (;;) { // the loop 08410-08898 (back edge at 08898)
    bool again_08410 = false;
    live = live || j_08410; j_08410 = false; // 08410
    if (live) {
        heap34 = s32; // the heap view at that byte offset // 08410
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v10))); // 08418
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v33))); // 0841c
        s0 = 0x1b6u; // 08420
        s1 = 0xc00000u; // 08424
        s2 = 0x14000000u; // 0842c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 08430
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 08438
        s3 = 0x0u; // 08440
        m26 = ex; // 08444
        if (ex) { float4 t = heap_tex(heap34).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v33)), 0.0f); v33 = asuint(t.x); } // 0844c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v37))); // 08458
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v35))); // 0845c
        vcc = ex && (0.0f > asfloat(v33)); // 08468
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 0846c
        if (ex) v45 = asuint(fmul(asfloat(v29), asfloat(v42))); // 08474
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v39))); // 08478
        if (ex) v39 = 0x7fffffffu & v33; // 0847c
        if (ex) v33 = vcc ? v26 : v45; // 08484
        ex = ex && (0xffffffffu == v31); // 08488
        j_084f0 = j_084f0 || (!ex); live = !(!ex); // 0848c
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v39))); // 08498
        if (ex) v46 = vcc ? v28 : v36; // 0849c
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v37))); // 084a0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 084a8
        m0 = ex; // 084b0
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 084b8
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 084bc
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 084c0
        if (ex) v45 = 0x3f800000u; // 084c4
        ex = ex && (asfloat(v47) < asfloat(v46)); // 084c8
        vcc = ex && (asfloat(v39) < asfloat(v37)); // 084d0
        if (ex) v37 = vcc ? asuint(0.0f) : asuint(-1.0f); // 084d4
        if (ex) v45 = asuint(fadd(fmul(asfloat(v37), asfloat(v33)), 1.0f)); // 084dc
        ex = m0; // 084e8
    }
    live = live || j_084f0; j_084f0 = false; // 084f0
    if (live) {
        ex = m26 && !ex; scc = ex; // 084f0
        if (ex) v37 = asuint(fsub(asfloat(v37), asfloat(v39))); // 084f8
        if (ex) v39 = asuint(fmul(asfloat(v27), asfloat(v42))); // 084fc
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 08500
        if (ex) v37 = asuint(fadd(fmul(asfloat(v27), asfloat(v42)), asfloat(v37))); // 08504
        vcc = ex && (abs(asfloat(v37)) < asfloat(v39)); // 08508
        if (ex) v45 = vcc ? v33 : 0x3f800000u; // 08510
        ex = m26; // 08518
        heap35 = s32; // the heap view at that byte offset // 0851c
        if (ex) v33 = asuint(fadd(asfloat(v44), asfloat(v41))); // 08524
        if (ex) v37 = asuint(fadd(asfloat(v43), asfloat(v40))); // 08528
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0852c
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v44))); // 08530
        s0 = 0x1b6u; // 08534
        s1 = 0xc00000u; // 08538
        s2 = 0x14000000u; // 08540
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v40)), asfloat(v37))); // 08544
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v33))); // 0854c
        s3 = 0x0u; // 08554
        if (ex) v35 = asuint(fadd(asfloat(v10), asfloat(v35))); // 08558
        m26 = ex; // 0855c
        if (ex) { float4 t = heap_tex(heap35).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v39), asfloat(v43)), 0.0f); v44 = asuint(t.x); } // 08564
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v10))); // 08570
        if (ex) v10 = asuint(fmul(asfloat(v34), asfloat(v45))); // 08574
        if (ex) v34 = asuint(fmul(asfloat(v25), asfloat(v42))); // 08578
        vcc = ex && (0.0f > asfloat(v44)); // 08580
        if (ex) v45 = 0x7fffffffu & v44; // 08584
        if (ex) v43 = vcc ? 0x3f800000u : 0x0u; // 0858c
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v43))); // 08594
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v35))); // 08598
        if (ex) v42 = vcc ? v26 : v46; // 085a0
        ex = ex && (0xffffffffu == v31); // 085a4
        j_08610 = j_08610 || (!ex); live = !(!ex); // 085a8
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 085b8
        if (ex) v46 = vcc ? v28 : v36; // 085bc
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v43))); // 085c0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 085c8
        m0 = ex; // 085d0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 085d8
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 085dc
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 085e0
        if (ex) v44 = 0x3f800000u; // 085e4
        ex = ex && (asfloat(v47) < asfloat(v46)); // 085e8
        vcc = ex && (asfloat(v45) < asfloat(v43)); // 085f0
        if (ex) v43 = vcc ? asuint(0.0f) : asuint(-1.0f); // 085f4
        if (ex) v44 = asuint(fadd(fmul(asfloat(v43), asfloat(v42)), 1.0f)); // 085fc
        ex = m0; // 08608
    }
    live = live || j_08610; j_08610 = false; // 08610
    if (live) {
        ex = m26 && !ex; scc = ex; // 08610
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v45))); // 08618
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v34))); // 0861c
        if (ex) v42 = asuint(fsub(1.0f, asfloat(v42))); // 08620
        if (ex) v43 = asuint(fadd(fmul(asfloat(v27), asfloat(v34)), asfloat(v43))); // 08624
        vcc = ex && (abs(asfloat(v43)) < asfloat(v44)); // 08628
        if (ex) v44 = vcc ? v42 : 0x3f800000u; // 08630
        ex = m26; // 08638
        heap36 = s32; // the heap view at that byte offset // 0863c
        if (ex) v33 = asuint(fadd(asfloat(v41), asfloat(v33))); // 08644
        if (ex) v37 = asuint(fadd(asfloat(v40), asfloat(v37))); // 08648
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v41))); // 0864c
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v40))); // 08650
        s0 = 0x1b6u; // 08654
        s1 = 0xc00000u; // 08658
        s2 = 0x14000000u; // 08660
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v33))); // 08664
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v37))); // 0866c
        s3 = 0x0u; // 08674
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 08678
        m26 = ex; // 0867c
        if (ex) { float4 t = heap_tex(heap36).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v40), asfloat(v41)), 0.0f); v45 = asuint(t.x); } // 08684
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v35))); // 08690
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v39))); // 08694
        if (ex) v35 = asuint(fmul(asfloat(v10), asfloat(v44))); // 08698
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v34))); // 0869c
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v40))); // 086a0
        vcc = ex && (0.0f > asfloat(v45)); // 086ac
        if (ex) v34 = 0x7fffffffu & v45; // 086b0
        if (ex) v46 = vcc ? 0x3f800000u : 0x0u; // 086b8
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 086c0
        if (ex) v10 = vcc ? v26 : v46; // 086c4
        ex = ex && (0xffffffffu == v31); // 086c8
        j_08730 = j_08730 || (!ex); live = !(!ex); // 086cc
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v34))); // 086d8
        if (ex) v46 = vcc ? v28 : v36; // 086dc
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v44))); // 086e0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 086e8
        m0 = ex; // 086f0
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 086f8
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 086fc
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 08700
        if (ex) v45 = 0x3f800000u; // 08704
        ex = ex && (asfloat(v47) < asfloat(v46)); // 08708
        vcc = ex && (asfloat(v34) < asfloat(v44)); // 08710
        if (ex) v34 = vcc ? asuint(0.0f) : asuint(-1.0f); // 08714
        if (ex) v45 = asuint(fadd(fmul(asfloat(v34), asfloat(v10)), 1.0f)); // 0871c
        ex = m0; // 08728
    }
    live = live || j_08730; j_08730 = false; // 08730
    if (live) {
        ex = m26 && !ex; scc = ex; // 08730
        if (ex) v34 = asuint(fsub(asfloat(v44), asfloat(v34))); // 08738
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v39))); // 0873c
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 08740
        if (ex) v34 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v34))); // 08744
        vcc = ex && (abs(asfloat(v34)) < asfloat(v44)); // 08748
        if (ex) v45 = vcc ? v10 : 0x3f800000u; // 08750
        ex = m26; // 08758
        heap37 = s32; // the heap view at that byte offset // 0875c
        if (ex) v34 = asuint(fadd(asfloat(v43), asfloat(v33))); // 08764
        if (ex) v44 = asuint(fadd(asfloat(v42), asfloat(v37))); // 08768
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v42))); // 0876c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v43))); // 08770
        s0 = 0x1b6u; // 08774
        s1 = 0xc00000u; // 08778
        s2 = 0x14000000u; // 08780
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v44))); // 08784
        if (ex) v37 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v34))); // 0878c
        s3 = 0x0u; // 08794
        if (ex) v40 = asuint(fadd(asfloat(v41), asfloat(v40))); // 08798
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 0879c
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 087a0
        m26 = ex; // 087a4
        if (ex) { float4 t = heap_tex(heap37).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v42)), 0.0f); v43 = asuint(t.x); } // 087ac
        if (ex) v37 = asuint(fmul(asfloat(v25), asfloat(v41))); // 087b8
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v37)), asfloat(v40))); // 087bc
        vcc = ex && (0.0f > asfloat(v43)); // 087c8
        if (ex) v43 = 0x7fffffffu & v43; // 087cc
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 087d4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v42))); // 087dc
        if (ex) v42 = asuint(fmul(asfloat(v35), asfloat(v45))); // 087e0
        if (ex) v35 = vcc ? v26 : v46; // 087e4
        ex = ex && (0xffffffffu == v31); // 087e8
        j_08850 = j_08850 || (!ex); live = !(!ex); // 087ec
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v43))); // 087f8
        if (ex) v46 = vcc ? v28 : v36; // 087fc
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v41))); // 08800
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 08808
        m0 = ex; // 08810
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 08818
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0881c
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 08820
        if (ex) v45 = 0x3f800000u; // 08824
        ex = ex && (asfloat(v47) < asfloat(v46)); // 08828
        vcc = ex && (asfloat(v43) < asfloat(v41)); // 08830
        if (ex) v41 = vcc ? asuint(0.0f) : asuint(-1.0f); // 08834
        if (ex) v45 = asuint(fadd(fmul(asfloat(v41), asfloat(v35)), 1.0f)); // 0883c
        ex = m0; // 08848
    }
    live = live || j_08850; j_08850 = false; // 08850
    if (live) {
        ex = m26 && !ex; scc = ex; // 08850
        if (ex) v41 = asuint(fsub(asfloat(v41), asfloat(v43))); // 08858
        if (ex) v43 = asuint(fmul(asfloat(v27), asfloat(v39))); // 0885c
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 08860
        if (ex) v41 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v41))); // 08864
        vcc = ex && (abs(asfloat(v41)) < asfloat(v43)); // 08868
        if (ex) v45 = vcc ? v35 : 0x3f800000u; // 08870
        ex = m26; // 08878
        { int a = int(s33), b = int(0x1u); int r = a + b; s0 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 0887c
        if (ex) v35 = asuint(fadd(asfloat(v37), asfloat(v40))); // 08880
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v34))); // 08884
        if (ex) v40 = asuint(fadd(asfloat(v33), asfloat(v44))); // 08888
        if (ex) v34 = asuint(fmul(asfloat(v42), asfloat(v45))); // 0888c
        { int a = int(s0), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 08890
        scc = s33 == 0xcu; // 08894
        again_08410 = !scc; // 08898
    }
    if (!again_08410) break;
    } // the loop 08410
    live = live || j_0889c; j_0889c = false; // 0889c
    if (live) {
        ex = m24; // 0889c
        if (ex) v10 = asuint(fadd(-1.0f, asfloat(v34))); // 088a0
        if (ex) v9 = asuint(saturate(fmul(asfloat(v9), asfloat(v24)))); // 088a4
        if (ex) v10 = asuint(fadd(fmul(asfloat(v23), asfloat(v10)), 1.0f)); // 088ac
        if (ex) v23 = asuint(fsub(asfloat(v34), asfloat(v10))); // 088b4
        if (ex) v10 = asuint(saturate(fadd(fmul(asfloat(v9), asfloat(v23)), asfloat(v10)))); // 088b8
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v10))); // 088c0
        if (ex) v15 = asuint(fmul(asfloat(v15), asfloat(v10))); // 088c4
    }
    live = live || j_088c8; j_088c8 = false; // 088c8
    if (live) {
        ex = m28; // 088c8
        if (ex) v9 = asuint(fsub(1.0f, asfloat(v11))); // 088d4
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v15))); // 088d8
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v8))); // 088dc
        if (ex) v24 = asuint(fsub(1.0f, asfloat(v32))); // 088e0
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v30))); // 088e4
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 088ec
        if (ex) v11 = asuint(fmad(asfloat(s0), asfloat(v9), asfloat(v11))); // 088f8
        if (ex) v15 = asuint(fadd(fmul(asfloat(s0), asfloat(v10)), asfloat(v15))); // 088fc
        if (ex) v8 = asuint(fmad(asfloat(s0), asfloat(v23), asfloat(v8))); // 08900
        if (ex) v32 = asuint(fmad(asfloat(s0), asfloat(v24), asfloat(v32))); // 08904
        if (ex) v30 = asuint(fmad(asfloat(s0), asfloat(v25), asfloat(v30))); // 08908
    }
    live = live || j_0890c; j_0890c = false; // 0890c
    if (live) {
        ex = m62; // 0890c
        if (ex) v9 = v32; // 08910
        if (ex) v10 = v30; // 08914
    }
    live = live || j_08918; j_08918 = false; // 08918
    if (live) {
        ex = m60; // 08918
        if (ex) v16 = (v16 ^ 0x1u) + s86; // 08924
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v1, v0), 0)); v23 = asuint(t.x); } // 08938
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v16, v0), 0)); v24 = asuint(t.x); } // 08944
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s0 = view_dword(w, 0u); } // 08950
        if (ex) v23 = asuint(fsub(asfloat(s91), asfloat(v23))); // 0895c
        if (ex) v24 = asuint(fsub(asfloat(s91), asfloat(v24))); // 08964
        if (ex) v23 = asuint(rcp_(asfloat(v23))); // 08968
        if (ex) v24 = asuint(rcp_(asfloat(v24))); // 0896c
        if (ex) v23 = asuint(fmul(asfloat(s0), asfloat(v23))); // 08974
        if (ex) v24 = asuint(fmul(asfloat(s0), asfloat(v24))); // 08978
        if (ex) v25 = asuint(vmin(asfloat(v24), asfloat(v23))); // 0897c
    }
    // ---- exchange min 0: the wave reduction 08980-089cc. The min of v25 over the console wave's lanes in EXEC (the others give +inf),
    // as DPP8, row_mirror, permlanex16 and readlane make it: through group memory, by an order-preserving
    // key of the float (-0 below +0, as v_min_f32; a NaN is passed over, as v_min_f32 passes over it). ----
    if (live && ex && !is_nan(asfloat(v25))) InterlockedMin(xmin[0u * 2u + (gi >> 6u)], fkey(asfloat(v25)));
    GroupMemoryBarrierWithGroupSync();
    uint xr_min_0 = funkey(xmin[0u * 2u + (gi >> 6u)]);
    if (live) {
        m0 = ex; s2 = xr_min_0; // s_or_saveexec -1 .. v_readlane 0: the wave's min (exchange min 0) // 08980
        ex = m0; // 089d4
        if (ex) v25 = asuint(vmax(asfloat(v24), asfloat(v23))); // 089d8
    }
    // ---- exchange max 0: the wave reduction 089dc-08a28. The max of v25 over the console wave's lanes in EXEC (the others give -inf),
    // as DPP8, row_mirror, permlanex16 and readlane make it: through group memory, by an order-preserving
    // key of the float (-0 below +0, as v_max_f32; a NaN is passed over, as v_max_f32 passes over it). ----
    if (live && ex && !is_nan(asfloat(v25))) InterlockedMax(xmax[0u * 2u + (gi >> 6u)], fkey(asfloat(v25)));
    GroupMemoryBarrierWithGroupSync();
    uint xr_max_0 = funkey(xmax[0u * 2u + (gi >> 6u)]);
    if (live) {
        m0 = ex; s3 = xr_max_0; // s_or_saveexec -1 .. v_readlane 0: the wave's max (exchange max 0) // 089dc
        ex = m0; // 08a30
        if (ex) v25 = asuint(rcp_(abs(asfloat(s2)))); // 08a34
        if (ex) v25 = asuint(fadd(fmul(fneg(abs(asfloat(s3))), asfloat(v25)), 1.0f)); // 08a3c
        m0 = ex && (0.01f > abs(asfloat(v25))); // 08a44
        if (ex) v25 = 0xffffffffu; // 08a50
        vcc = ex && m0; scc = vcc; // 08a54
        j_08a80 = j_08a80 || (vcc); live = !(vcc); // 08a58
    }
    if (live) {
        if (ex) v23 = asuint(rcp_(abs(asfloat(v23)))); // 08a5c
        if (ex) v23 = asuint(fadd(fmul(fneg(abs(asfloat(v24))), asfloat(v23)), 1.0f)); // 08a64
        m0 = ex && (!(0.01f < abs(asfloat(v23)))); // 08a6c
        if (ex) v25 = m0 ? 0xffffffffu : 0x0u; // 08a78
    }
    live = live || j_08a80; j_08a80 = false; // 08a80
    if (live) {
        vcc = ex && (0xffffffffu == v25); // 08a80
        if (ex) v23 = 0x0u; // 08a84
        m0 = vcc != true; scc = m0; // 08a88
        { bool t = m0; m16 = ex; ex = ex && t; scc = ex; } // 08a8c
        j_08b2c = j_08b2c || (!ex); live = !(!ex); // 08a90
    }
    if (live) {
        if (ex) v23 = 0x1u; // 08a9c
        { uint2 w = cbv_at(e_1_e0, 396u); s0 = view_dword(w, 0u); } // 08aa4
        scc = s0 == 0x0u; // 08ab0
        j_08b2c = j_08b2c || (scc); live = !(scc); // 08ab4
    }
    if (live) {
        if (ex) v23 = min(gi & 63u, 32u) + 0x0u; // v_mbcnt_lo of all lanes: the lanes below in 0..31 // 08ab8
        s2 = gi & 63u; // s_ff1 of EXEC: this lane, as the first (what it selects is the same for every lane) // 08ac0
        m0 = ex; // 08ac4
        if (ex) v24 = ((gi & 63u) > 32u ? (gi & 63u) - 32u : 0u) + v23; // v_mbcnt_hi of all lanes // 08ac8
        if (ex) v23 = 0x0u; // 08ad0
        ex = ex && (int(s2) == int(v24)); // 08ad4
        j_08b18 = j_08b18 || (!ex); live = !(!ex); // 08ad8
    }
    if (live) {
        s2 = s86 >> (0x4u & 31u); scc = s2 != 0u; // 08ae4
        s3 = s87 >> (0x4u & 31u); scc = s3 != 0u; // 08ae8
        if (ex) v23 = s2; // 08aec
        if (ex) v24 = s3; // 08af0
        if (ex) { float4 t = tex(e_1_a0).Load(int3(uint2(v23, v24), 0)); v23 = asuint(t.x); } // 08af8
        s2 = v23; // v_readfirstlane: this lane (made from scalars) // 08b08
        s2 = bfe_u32(s2, 0x10006u & 31u, (0x10006u >> 16u) & 127u); scc = s2 != 0u; // 08b0c
        if (ex) v23 = s2; // 08b14
    }
    live = live || j_08b18; j_08b18 = false; // 08b18
    if (live) {
        ex = m0; // 08b18
        s0 = v23; // v_readfirstlane: this lane (made from scalars) // 08b1c
        scc = s0 != 0x0u; // 08b20
        s0 = scc ? 0x1u : 0x0u; // 08b24
        if (ex) v23 = s0; // 08b28
    }
    live = live || j_08b2c; j_08b2c = false; // 08b2c
    if (live) {
        ex = m16; // 08b2c
        m60 = ex; // 08b30
        ex = ex && (0x0u != v23); // 08b34
        j_11528 = j_11528 || (!ex); live = !(!ex); // 08b38
    }
    if (live) {
        if (ex) v35 = asuint(float(int(v16))); // 08b44
        if (ex) v18 = asuint(fsub(1.0f, asfloat(v18))); // 08b58
        if (ex) v30 = uint(asfloat(v35)); // 08b5c
        if (ex) v28 = asuint(fadd(0.5f, asfloat(v35))); // 08b60
        if (ex) v18 = asuint(fadd(asfloat(s83), asfloat(v18))); // 08b64
        if (ex) { float4 t = tex(e_0_680).Load(int3(uint2(v30, v5), 0)); v45 = asuint(t.x); v46 = asuint(t.y); v47 = asuint(t.z); v48 = asuint(t.w); } // 08b6c
        if (ex) { float4 t = tex(e_0_3c0).Load(int3(uint2(v30, v5), 0)); v15 = asuint(t.w); } // 08b94
        if (ex) { float4 t = tex(e_0_560).Load(int3(uint2(v30, v5), 0)); v42 = asuint(t.x); v43 = asuint(t.z); v44 = asuint(t.w); } // 08ba0
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v30, v5), 0)); v24 = asuint(t.x); } // 08bb0
        if (ex) { float4 t = tex(e_0_440).Load(int3(uint2(v30, v5), 0)); v31 = asuint(t.y); v32 = asuint(t.z); v33 = asuint(t.w); } // 08bbc
        if (ex) { float4 t = tex(e_0_320).Load(int3(uint2(v30, v5), 0)); v27 = asuint(t.y); } // 08bc8
        { uint2 w = cbv_at(e_1_e0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 08bec
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 08bf4
        s0 = 0x40b84a12u; // 08bfc
        if (ex) v18 = asuint(mul_legacy(asfloat(s15), asfloat(v18))); // 08c08
        if (ex) v23 = asuint(mul_legacy(255.0f, asfloat(v46))); // 08c10
        if (ex) v25 = asuint(mul_legacy(255.0f, asfloat(v47))); // 08c18
        if (ex) v26 = asuint(mul_legacy(255.0f, asfloat(v48))); // 08c20
        if (ex) v15 = asuint(mul_legacy(255.0f, asfloat(v15))); // 08c2c
        if (ex) v23 = uint(asfloat(v23)); // 08c34
        if (ex) v25 = uint(asfloat(v25)); // 08c38
        if (ex) v38 = asuint(mul_legacy(255.0f, asfloat(v44))); // 08c40
        if (ex) v40 = asuint(fmad(asfloat(v42), 2.0f, -1.0f)); // 08c48
        if (ex) v15 = uint(asfloat(v15)); // 08c50
        if (ex) v23 = (v25 << (0x8u & 31u)) | v23; // 08c54
        if (ex) v25 = uint(asfloat(v26)); // 08c5c
        if (ex) v25 = (v25 << (0x10u & 31u)) | v23; // 08c60
        if (ex) v23 = 0xfffu & v23; // 08c68
        if (ex) v25 = bfe_u32(v25, 0xcu, 0xcu); // 08c70
        if (ex) v23 = asuint(float(v23)); // 08c78
        if (ex) v25 = asuint(float(v25)); // 08c7c
        if (ex) v26 = asuint(fmad(0.0004884005f, asfloat(v23), -1.0f)); // 08c80
        if (ex) v25 = asuint(fmad(0.0004884005f, asfloat(v25), -1.0f)); // 08c8c
        if (ex) v23 = asuint(fsub(1.0f, abs(asfloat(v26)))); // 08c98
        vcc = ex && (0.0f <= asfloat(v25)); // 08ca0
        if (ex) v29 = asuint(fsub(asfloat(v23), abs(asfloat(v25)))); // 08ca4
        if (ex) v23 = asuint(mul_legacy(asfloat(s78), asfloat(v28))); // 08cac
        if (ex) v28 = asuint(saturate(vmax(fneg(asfloat(v29)), fneg(asfloat(v29))))); // 08cb0
        if (ex) v34 = asuint(fmad(asfloat(v23), 2.0f, -1.0f)); // 08cb8
        if (ex) v36 = vcc ? asuint(fneg(asfloat(v28))) : asuint(asfloat(v28)); // 08cc0
        vcc = ex && (0.0f <= asfloat(v26)); // 08cc8
        if (ex) v34 = asuint(fadd(asfloat(s82), asfloat(v34))); // 08ccc
        if (ex) v25 = asuint(fadd(asfloat(v36), asfloat(v25))); // 08cd0
        if (ex) v28 = vcc ? asuint(fneg(asfloat(v28))) : asuint(asfloat(v28)); // 08cd4
        if (ex) v34 = asuint(mul_legacy(asfloat(s11), asfloat(v34))); // 08cdc
        if (ex) v41 = asuint(fadd(asfloat(v28), asfloat(v26))); // 08ce0
        if (ex) v26 = asuint(mul_legacy(asfloat(v25), asfloat(v25))); // 08ce4
        if (ex) v14 = asuint(fmad(asfloat(s8), asfloat(v34), asfloat(v14))); // 08ce8
        if (ex) v12 = asuint(fmad(asfloat(s9), asfloat(v34), asfloat(v12))); // 08cec
        if (ex) v13 = asuint(fmad(asfloat(s10), asfloat(v34), asfloat(v13))); // 08cf0
        if (ex) v28 = asuint(fmad(asfloat(v42), asfloat(s0), -2.879521f)); // 08cf4
        if (ex) v26 = asuint(fmad(asfloat(v41), asfloat(v41), asfloat(v26))); // 08d00
        if (ex) v14 = asuint(fmad(asfloat(s12), asfloat(v18), asfloat(v14))); // 08d04
        if (ex) v12 = asuint(fmad(asfloat(s13), asfloat(v18), asfloat(v12))); // 08d08
        if (ex) v34 = asuint(mul_legacy(255.0f, asfloat(v43))); // 08d0c
        if (ex) v13 = asuint(fmad(asfloat(s14), asfloat(v18), asfloat(v13))); // 08d14
        if (ex) v26 = asuint(fmad(asfloat(v29), asfloat(v29), asfloat(v26))); // 08d18
        if (ex) v37 = asuint(mul_legacy(asfloat(s18), asfloat(v14))); // 08d1c
        if (ex) v36 = asuint(mul_legacy(asfloat(s17), asfloat(v14))); // 08d20
        if (ex) v39 = asuint(mul_legacy(asfloat(s16), asfloat(v14))); // 08d24
        if (ex) v18 = asuint(mul_legacy(asfloat(v28), abs(asfloat(v40)))); // 08d28
        if (ex) v43 = asuint(rsq_(asfloat(v26))); // 08d30
        if (ex) v37 = asuint(fmad(asfloat(s22), asfloat(v12), asfloat(v37))); // 08d34
        if (ex) v36 = asuint(fmad(asfloat(s21), asfloat(v12), asfloat(v36))); // 08d38
        if (ex) v39 = asuint(fmad(asfloat(s20), asfloat(v12), asfloat(v39))); // 08d3c
        if (ex) v26 = uint(asfloat(v38)); // 08d40
        if (ex) v38 = uint(asfloat(v34)); // 08d44
        if (ex) v34 = 0x1fu & v15; // 08d48
        if (ex) v15 = 0x7fffffffu & v24; // 08d50
        if (ex) v28 = 0x0u; // 08d58
        if (ex) v37 = asuint(fmad(asfloat(s74), asfloat(v13), asfloat(v37))); // 08d5c
        if (ex) v38 = (v26 << (0x8u & 31u)) | v38; // 08d60
        if (ex) v36 = asuint(fmad(asfloat(s73), asfloat(v13), asfloat(v36))); // 08d68
        if (ex) v39 = asuint(fmad(asfloat(s72), asfloat(v13), asfloat(v39))); // 08d6c
        if (ex) v40 = asuint(mul_legacy(asfloat(s89), asfloat(v18))); // 08d70
        if (ex) v26 = asuint(mul_legacy(asfloat(v43), asfloat(v29))); // 08d74
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v43))); // 08d78
        if (ex) v24 = asuint(mul_legacy(asfloat(v41), asfloat(v43))); // 08d7c
        m0 = ex; // 08d80
        ex = ex && (0x0u != v34); // 08d84
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08d88
    }
    if (live) {
        if (ex) v28 = 0x1u; // 08d8c
        m2 = ex; // 08d90
        ex = ex && (0x1u != v34); // 08d94
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08d98
    }
    if (live) {
        if (ex) v28 = 0x4u; // 08d9c
        m8 = ex; // 08da0
        ex = ex && (0x2u != v34); // 08da4
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08da8
    }
    if (live) {
        if (ex) v28 = 0x2u; // 08dac
        m10 = ex; // 08db0
        ex = ex && (0x3u != v34); // 08db4
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08db8
    }
    if (live) {
        if (ex) v28 = 0x40u; // 08dbc
        m12 = ex; // 08dc0
        ex = ex && (0x4u != v34); // 08dc4
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08dc8
    }
    if (live) {
        if (ex) v28 = 0x10u; // 08dcc
        m14 = ex; // 08dd0
        ex = ex && (0x5u != v34); // 08dd4
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08dd8
    }
    if (live) {
        if (ex) v28 = 0x80u; // 08ddc
        m16 = ex; // 08de4
        ex = ex && (0x6u != v34); // 08de8
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08dec
    }
    if (live) {
        if (ex) v28 = 0x8u; // 08df0
        m18 = ex; // 08df4
        ex = ex && (0x7u != v34); // 08df8
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08dfc
    }
    if (live) {
        if (ex) v28 = 0x1000u; // 08e00
        m20 = ex; // 08e08
        ex = ex && (0x8u != v34); // 08e0c
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e10
    }
    if (live) {
        if (ex) v28 = 0x200u; // 08e14
        m22 = ex; // 08e1c
        ex = ex && (0x9u != v34); // 08e20
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e24
    }
    if (live) {
        if (ex) v28 = 0x4000u; // 08e28
        m24 = ex; // 08e30
        ex = ex && (0xau != v34); // 08e34
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e38
    }
    if (live) {
        if (ex) v28 = 0x8000u; // 08e3c
        m26 = ex; // 08e44
        ex = ex && (0xbu != v34); // 08e48
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e4c
    }
    if (live) {
        if (ex) v28 = 0x18000u; // 08e50
        m28 = ex; // 08e58
        ex = ex && (0xcu != v34); // 08e5c
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e60
    }
    if (live) {
        if (ex) v28 = 0x40000u; // 08e64
        m30 = ex; // 08e6c
        ex = ex && (0x1cu != v34); // 08e70
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e74
    }
    if (live) {
        if (ex) v28 = 0x2020u; // 08e78
        m32 = ex; // 08e80
        ex = ex && (0x1du != v34); // 08e84
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e88
    }
    if (live) {
        if (ex) v28 = 0x5u; // 08e8c
        m34 = ex; // 08e90
        ex = ex && (0xdu != v34); // 08e94
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08e98
    }
    if (live) {
        if (ex) v28 = 0x8001u; // 08e9c
        m36 = ex; // 08ea4
        ex = ex && (0xeu != v34); // 08ea8
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08eac
    }
    if (live) {
        if (ex) v28 = 0x18001u; // 08eb0
        m38 = ex; // 08eb8
        ex = ex && (0xfu != v34); // 08ebc
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08ec0
    }
    if (live) {
        if (ex) v28 = 0x3u; // 08ec4
        m40 = ex; // 08ec8
        ex = ex && (0x10u != v34); // 08ecc
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08ed0
    }
    if (live) {
        if (ex) v28 = 0x1001u; // 08ed4
        m42 = ex; // 08edc
        ex = ex && (0x11u != v34); // 08ee0
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08ee4
    }
    if (live) {
        if (ex) v28 = 0xcu; // 08ee8
        m44 = ex; // 08eec
        ex = ex && (0x12u != v34); // 08ef0
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08ef4
    }
    if (live) {
        if (ex) v28 = 0x2cu; // 08ef8
        m46 = ex; // 08efc
        ex = ex && (0x13u != v34); // 08f00
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08f04
    }
    if (live) {
        if (ex) v28 = 0xau; // 08f08
        m52 = ex; // 08f0c
        ex = ex && (0x14u != v34); // 08f10
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08f14
    }
    if (live) {
        if (ex) v28 = 0x422u; // 08f18
        m54 = ex; // 08f20
        ex = ex && (0x15u != v34); // 08f24
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08f28
    }
    if (live) {
        if (ex) v28 = 0x622u; // 08f2c
        m62 = ex; // 08f34
        ex = ex && (0x16u != v34); // 08f38
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08f3c
    }
    if (live) {
        if (ex) v28 = 0x240u; // 08f40
        m64 = ex; // 08f48
        ex = ex && (0x17u != v34); // 08f4c
        j_08f90 = j_08f90 || (!ex); live = !(!ex); // 08f50
    }
    if (live) {
        if (ex) v28 = 0x8040u; // 08f54
        m66 = ex; // 08f5c
        ex = ex && (0x18u != v34); // 08f60
        if (ex) v28 = 0x8200u; // 08f64
        m68 = ex; // 08f6c
        ex = ex && (0x19u != v34); // 08f70
        vcc = ex && (0x1bu == v34); // 08f74
        if (ex) v18 = vcc ? 0x21010u : 0x0u; // 08f78
        vcc = ex && (0x1au != v34); // 08f84
        if (ex) v28 = vcc ? v18 : 0x21000u; // 08f88
    }
    live = live || j_08f90; j_08f90 = false; // 08f90
    if (live) {
        ex = m0; // 08f90
        if (ex) v18 = asuint(float(int(v30))); // 08f94
        if (ex) v15 = asuint(fsub(asfloat(s91), asfloat(v15))); // 08fa0
        if (ex) v46 = v33; // 08fa8
        m24 = ex; // 08fac
        vcc = ex && (asfloat(s92) == asfloat(v18)); // 08fb0
        if (ex) v18 = asuint(fmul(fadd(asfloat(v18), 0.5f), 2.0f)); // 08fb4
        if (ex) v15 = asuint(rcp_(asfloat(v15))); // 08fbc
        if (ex) v29 = vcc ? 0xffffffffu : 0x1u; // 08fc0
        if (ex) v18 = asuint(fmad(asfloat(v18), asfloat(s78), -1.0f)); // 08fc8
        if (ex) v41 = v29 + v30; // 08fd0
        vcc = ex && (v29 != v17); // 08fd4
        if (ex) v41 = med3_i32(v41, 0x0u, s77); // 08fd8
        if (ex) v17 = vcc ? asuint(-1.0f) : asuint(1.0f); // 08fe0
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v41, v20), 0)); v20 = asuint(t.x); } // 08fec
        if (ex) v41 = med3_i32(v30, 0x0u, s77); // 08ff8
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v41, v19), 0)); v41 = asuint(t.x); } // 09000
        if (ex) v19 = asuint(fadd(asfloat(v21), asfloat(v21))); // 09014
        if (ex) v21 = asuint(fmul(asfloat(asuint(float(int(v29)))), 2.0f)); // 09018
        if (ex) v19 = asuint(fmad(fneg(asfloat(v19)), asfloat(s79), 1.0f)); // 09020
        if (ex) v21 = asuint(fmad(asfloat(v21), asfloat(s78), asfloat(v18))); // 09028
        if (ex) v22 = asuint(fsub(asfloat(v19), asfloat(v22))); // 09030
        if (ex) v43 = asuint(fmad(asfloat(s49), asfloat(v19), asfloat(s50))); // 09034
        if (ex) v48 = asuint(fmad(asfloat(s49), asfloat(v22), asfloat(s50))); // 0903c
        if (ex) v43 = asuint(fmad(asfloat(s48), asfloat(v21), asfloat(v43))); // 09044
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 0904c
        if (ex) v48 = asuint(fmad(asfloat(s48), asfloat(v18), asfloat(v48))); // 09054
        if (ex) v49 = asuint(fmad(asfloat(s11), asfloat(v22), asfloat(s12))); // 0905c
        if (ex) v22 = asuint(fmad(asfloat(s14), asfloat(v22), asfloat(s15))); // 09064
        if (ex) v44 = asuint(fmad(asfloat(s11), asfloat(v19), asfloat(s12))); // 0906c
        if (ex) v47 = asuint(fmad(asfloat(s14), asfloat(v19), asfloat(s15))); // 09074
        if (ex) v49 = asuint(fmad(asfloat(s10), asfloat(v18), asfloat(v49))); // 0907c
        if (ex) v22 = asuint(fmad(asfloat(s13), asfloat(v18), asfloat(v22))); // 09080
        if (ex) v44 = asuint(fmad(asfloat(s10), asfloat(v21), asfloat(v44))); // 09084
        if (ex) v47 = asuint(fmad(asfloat(s13), asfloat(v21), asfloat(v47))); // 09088
        if (ex) v18 = asuint(fsub(asfloat(s91), abs(asfloat(v20)))); // 09090
        if (ex) v19 = asuint(rcp_(asfloat(v18))); // 09098
        if (ex) v41 = asuint(fsub(asfloat(s91), abs(asfloat(v41)))); // 090a0
        if (ex) v18 = asuint(mul_legacy(asfloat(s8), asfloat(v15))); // 090a8
        if (ex) v41 = asuint(rcp_(asfloat(v41))); // 090ac
        if (ex) v21 = asuint(mul_legacy(asfloat(v18), asfloat(v14))); // 090b0
        if (ex) v20 = asuint(mul_legacy(asfloat(v18), asfloat(v13))); // 090b4
        if (ex) v15 = asuint(mul_legacy(asfloat(s8), asfloat(v19))); // 090b8
        if (ex) v19 = asuint(mul_legacy(asfloat(v18), asfloat(v12))); // 090bc
        if (ex) v44 = asuint(fmad(asfloat(v44), asfloat(v15), fneg(asfloat(v21)))); // 090c0
        if (ex) v41 = asuint(mul_legacy(asfloat(s8), asfloat(v41))); // 090c8
        if (ex) v47 = asuint(fmad(asfloat(v47), asfloat(v15), fneg(asfloat(v19)))); // 090cc
        if (ex) v15 = asuint(fmad(asfloat(v43), asfloat(v15), fneg(asfloat(v20)))); // 090d4
        if (ex) v43 = asuint(fmad(asfloat(v48), asfloat(v41), fneg(asfloat(v20)))); // 090dc
        if (ex) v48 = asuint(fmad(asfloat(v49), asfloat(v41), fneg(asfloat(v21)))); // 090e4
        if (ex) v22 = asuint(fmad(asfloat(v22), asfloat(v41), fneg(asfloat(v19)))); // 090ec
        if (ex) v41 = asuint(mul_legacy(asfloat(v43), asfloat(v47))); // 090f4
        if (ex) v41 = asuint(fmad(asfloat(v22), asfloat(v15), fneg(asfloat(v41)))); // 090f8
        if (ex) v15 = asuint(mul_legacy(asfloat(v48), asfloat(v15))); // 09100
        if (ex) v22 = asuint(mul_legacy(asfloat(v22), asfloat(v44))); // 09104
        if (ex) v15 = asuint(fmad(asfloat(v43), asfloat(v44), fneg(asfloat(v15)))); // 09108
        if (ex) v22 = asuint(fmad(asfloat(v48), asfloat(v47), fneg(asfloat(v22)))); // 09110
        if (ex) v44 = 0x80u & v28; // 09118
        if (ex) v43 = asuint(mul_legacy(asfloat(v15), asfloat(v15))); // 09120
        if (ex) v43 = asuint(fmad(asfloat(v41), asfloat(v41), asfloat(v43))); // 09124
        if (ex) v43 = asuint(fmad(asfloat(v22), asfloat(v22), asfloat(v43))); // 09128
        if (ex) v43 = asuint(rsq_(asfloat(v43))); // 0912c
        if (ex) v17 = asuint(mul_legacy(asfloat(v43), asfloat(v17))); // 09130
        if (ex) v15 = asuint(mul_legacy(asfloat(v17), asfloat(v15))); // 09134
        if (ex) v29 = asuint(mul_legacy(asfloat(v17), asfloat(v41))); // 09138
        if (ex) v17 = asuint(mul_legacy(asfloat(v17), asfloat(v22))); // 0913c
        if (ex) v41 = asuint(mul_legacy(asfloat(v15), asfloat(v15))); // 09140
        if (ex) v41 = asuint(fmad(asfloat(v29), asfloat(v29), asfloat(v41))); // 09144
        if (ex) v41 = asuint(fmad(asfloat(v17), asfloat(v17), asfloat(v41))); // 09148
        if (ex) v43 = asuint(rsq_(asfloat(v41))); // 0914c
        if (ex) v41 = asuint(fsub(1.0f, asfloat(v45))); // 09150
        if (ex) v22 = asuint(mul_legacy(asfloat(v29), asfloat(v43))); // 09154
        if (ex) v29 = asuint(mul_legacy(asfloat(v15), asfloat(v43))); // 09158
        if (ex) v17 = asuint(mul_legacy(asfloat(v17), asfloat(v43))); // 0915c
        ex = ex && (0x0u == v44); // 09160
        j_09938 = j_09938 || (!ex); live = !(!ex); // 09164
    }
    if (live) {
        if (ex) v15 = 0x2400u & v28; // 09168
        m26 = ex; // 09170
        ex = ex && (0x0u == v15); // 09174
        j_0933c = j_0933c || (!ex); live = !(!ex); // 09178
    }
    if (live) {
        if (ex) v15 = 0x5u & v28; // 0917c
        if (ex) v31 = 0x0u; // 09180
        m8 = ex; // 09184
        ex = ex && (0x5u != v15); // 09188
        j_09338 = j_09338 || (!ex); live = !(!ex); // 0918c
    }
    if (live) {
        if (ex) v15 = 0x8001u & v28; // 09190
        if (ex) v31 = 0x3u & v28; // 09198
        if (ex) v32 = 0x1001u & v28; // 0919c
        m2 = ex && (0x8001u == v15); // 091a4
        vcc = ex && (0x3u == v31); // 091b0
        m0 = ex && (0x1001u == v32); // 091b4
        if (ex) v31 = 0x0u; // 091c0
        m2 = m2 || vcc; scc = m2; // 091c4
        m0 = m0 || m2; scc = m0; // 091c8
        m0 = m0 != true; scc = m0; // 091cc
        { bool t = m0; m2 = ex; ex = ex && t; scc = ex; } // 091d0
        j_09338 = j_09338 || (!ex); live = !(!ex); // 091d4
    }
    if (live) {
        if (ex) v15 = 0xcu & v28; // 091d8
        m10 = ex; // 091dc
        ex = ex && (0xcu == v15); // 091e0
        if (ex) v15 = 0x10u | v28; // 091e4
        vcc = ex && (0.0f < asfloat(v33)); // 091e8
        if (ex) v15 = vcc ? v15 : v28; // 091ec
        ex = m10 && !ex; scc = ex; // 091f0
        j_0932c = j_0932c || (!ex); live = !(!ex); // 091f4
    }
    if (live) {
        if (ex) v15 = 0xau & v28; // 091f8
        m12 = ex; // 091fc
        ex = ex && (0xau == v15); // 09200
        if (ex) v15 = 0x10u | v28; // 09204
        vcc = ex && (0.0f < asfloat(v33)); // 09208
        if (ex) v15 = vcc ? v15 : v28; // 0920c
        ex = m12 && !ex; scc = ex; // 09210
        j_0932c = j_0932c || (!ex); live = !(!ex); // 09214
    }
    if (live) {
        if (ex) v31 = 0x8040u & v28; // 09218
        if (ex) v15 = 0x0u; // 09220
        m14 = ex; // 09224
        ex = ex && (0x8040u != v31); // 09228
        j_09320 = j_09320 || (!ex); live = !(!ex); // 09230
    }
    if (live) {
        if (ex) v15 = 0x1000u & v28; // 09234
        m16 = ex; // 0923c
        ex = ex && (0x0u == v15); // 09240
        j_092d0 = j_092d0 || (!ex); live = !(!ex); // 09244
    }
    if (live) {
        if (ex) v15 = 0x10u & v28; // 09248
        m18 = ex; // 0924c
        ex = ex && (0x0u == v15); // 09250
        j_09290 = j_09290 || (!ex); live = !(!ex); // 09254
    }
    if (live) {
        if (ex) v32 = 0x4201u & v28; // 09258
        if (ex) v15 = 0x0u; // 09260
        if (ex) v31 = v28; // 09264
        m20 = ex; // 09268
        ex = ex && (0x0u == v32); // 0926c
        vcc = ex && (0x0u != v28); // 09270
        m0 = ex && (0.0f < asfloat(v33)); // 09274
        if (ex) v31 = 0x10u | v28; // 0927c
        vcc = m0 && vcc; scc = vcc; // 09280
        if (ex) v15 = vcc ? v33 : 0x0u; // 09284
        if (ex) v31 = vcc ? v31 : v28; // 09288
        ex = m20; // 0928c
    }
    live = live || j_09290; j_09290 = false; // 09290
    if (live) {
        ex = m18 && !ex; scc = ex; // 09290
        j_092cc = j_092cc || (!ex); live = !(!ex); // 09294
    }
    if (live) {
        m0 = ex; // 09298
        ex = ex && (0x1bu == v34); // 0929c
        if (ex) v15 = asuint(mul_legacy(255.0f, asfloat(v33))); // 092a0
        if (ex) v15 = uint(asfloat(v15)); // 092a8
        if (ex) v15 = bfe_u32(v15, 0x4u, 0x4u); // 092ac
        if (ex) v15 = asuint(float(v15 & 0xffu)); // 092b4
        if (ex) v46 = asuint(mul_legacy(0.06666667f, asfloat(v15))); // 092b8
        ex = m0; // 092c0
        if (ex) v15 = v46; // 092c4
        if (ex) v31 = v28; // 092c8
    }
    live = live || j_092cc; j_092cc = false; // 092cc
    if (live) {
        ex = m18; // 092cc
    }
    live = live || j_092d0; j_092d0 = false; // 092d0
    if (live) {
        ex = m16 && !ex; scc = ex; // 092d0
        j_09318 = j_09318 || (!ex); live = !(!ex); // 092d4
    }
    if (live) {
        if (ex) v31 = 0x20010u & v28; // 092d8
        if (ex) v15 = 0x0u; // 092e0
        m0 = ex; // 092e4
        ex = ex && (0x20010u == v31); // 092e8
        if (ex) v15 = asuint(mul_legacy(255.0f, asfloat(v33))); // 092f0
        if (ex) v15 = uint(asfloat(v15)); // 092f8
        if (ex) v15 = bfe_u32(v15, 0x4u, 0x4u); // 092fc
        if (ex) v15 = asuint(float(v15 & 0xffu)); // 09304
        if (ex) v15 = asuint(mul_legacy(0.06666667f, asfloat(v15))); // 09308
        ex = m0; // 09310
        if (ex) v31 = v28; // 09314
    }
    live = live || j_09318; j_09318 = false; // 09318
    if (live) {
        ex = m16; // 09318
        if (ex) v28 = v31; // 0931c
    }
    live = live || j_09320; j_09320 = false; // 09320
    if (live) {
        ex = m14; // 09320
        if (ex) v46 = v15; // 09324
        if (ex) v15 = v28; // 09328
    }
    live = live || j_0932c; j_0932c = false; // 0932c
    if (live) {
        ex = m10; // 0932c
        if (ex) v31 = v46; // 09330
        if (ex) v28 = v15; // 09334
    }
    live = live || j_09338; j_09338 = false; // 09338
    if (live) {
        ex = m8; // 09338
    }
    live = live || j_0933c; j_0933c = false; // 0933c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0933c
        j_09930 = j_09930 || (!ex); live = !(!ex); // 09340
    }
    if (live) {
        if (ex) v15 = asuint(float(v5)); // 0935c
        if (ex) v33 = asuint(float(v30)); // 09360
        if (ex) v54 = 0x2000u & v28; // 09364
        if (ex) v33 = asuint(fmad(asfloat(s76), asfloat(v15), asfloat(v33))); // 0936c
        if (ex) v15 = uint(asfloat(v33)); // 09370
        if (ex) v33 = v15 >> (0x5u & 31u); // 09374
        if (ex) v15 = 0x1u << (v15 & 31u); // 09378
        if (ex) { float4 t = tex(e_0_480).Load(int3(uint2(v30, v5), 0)); v43 = asuint(t.x); v44 = asuint(t.y); v45 = asuint(t.z); v46 = asuint(t.w); } // 09384
        m16 = ex; // 09394
        if (ex) v51 = typed_x(e_0_a0, v33); // 09398
        if (ex) { float4 t = tex(e_0_740).Load(int3(uint2(v30, v5), 0)); v47 = asuint(t.x); v48 = asuint(t.y); v49 = asuint(t.z); v50 = asuint(t.w); } // 093a0
        if (ex) v33 = asuint(mul_legacy(255.0f, asfloat(v43))); // 093b0
        if (ex) v43 = asuint(mul_legacy(255.0f, asfloat(v44))); // 093b8
        if (ex) v44 = asuint(mul_legacy(255.0f, asfloat(v45))); // 093c0
        if (ex) v15 = v15 & v51; // 093cc
        if (ex) v33 = uint(asfloat(v33)); // 093d0
        if (ex) v43 = uint(asfloat(v43)); // 093d4
        if (ex) v44 = uint(asfloat(v44)); // 093d8
        if (ex) v33 = (v43 << (0x8u & 31u)) | v33; // 093dc
        if (ex) v43 = (v44 << (0x10u & 31u)) | v33; // 093e4
        if (ex) v33 = 0xfffu & v33; // 093ec
        if (ex) v43 = bfe_u32(v43, 0xcu, 0xcu); // 093f4
        if (ex) v33 = asuint(float(v33)); // 093fc
        if (ex) v43 = asuint(float(v43)); // 09400
        if (ex) v33 = asuint(fmad(0.0004884005f, asfloat(v33), -1.0f)); // 09404
        if (ex) v43 = asuint(fmad(0.0004884005f, asfloat(v43), -1.0f)); // 09410
        if (ex) v44 = asuint(fsub(1.0f, abs(asfloat(v33)))); // 0941c
        vcc = ex && (0.0f <= asfloat(v43)); // 09424
        if (ex) v44 = asuint(fsub(asfloat(v44), abs(asfloat(v43)))); // 09428
        if (ex) v45 = asuint(saturate(vmax(fneg(asfloat(v44)), fneg(asfloat(v44))))); // 09430
        if (ex) v52 = vcc ? asuint(fneg(asfloat(v45))) : asuint(asfloat(v45)); // 09438
        vcc = ex && (0.0f <= asfloat(v33)); // 09440
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v43))); // 09444
        if (ex) v45 = vcc ? asuint(fneg(asfloat(v45))) : asuint(asfloat(v45)); // 09448
        if (ex) v43 = asuint(mul_legacy(asfloat(v52), asfloat(v52))); // 09450
        if (ex) v33 = asuint(fadd(asfloat(v45), asfloat(v33))); // 09454
        if (ex) v43 = asuint(fmad(asfloat(v33), asfloat(v33), asfloat(v43))); // 09458
        if (ex) v43 = asuint(fmad(asfloat(v44), asfloat(v44), asfloat(v43))); // 0945c
        if (ex) v53 = asuint(rsq_(asfloat(v43))); // 09460
        if (ex) v43 = asuint(fsub(1.0f, asfloat(v46))); // 09464
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v53))); // 09468
        if (ex) v45 = asuint(mul_legacy(asfloat(v52), asfloat(v53))); // 0946c
        if (ex) v44 = asuint(mul_legacy(asfloat(v53), asfloat(v44))); // 09470
        ex = ex && (0x0u == v54); // 09474
        j_09824 = j_09824 || (!ex); live = !(!ex); // 09478
    }
    if (live) {
        if (ex) v46 = v28 >> (0xau & 31u); // 0947c
        if (ex) v51 = 0x0u; // 09480
        m18 = ex; // 09484
        if (ex) v50 = 0x1u & v46; // 0948c
        if (ex) v46 = 0x0u; // 09490
        ex = ex && (0x1u == v50); // 09494
        j_0981c = j_0981c || (!ex); live = !(!ex); // 09498
    }
    if (live) {
        if (ex) v40 = asuint(mul_legacy(255.0f, asfloat(v42))); // 0949c
        if (ex) v42 = asuint(mul_legacy(255.0f, asfloat(v48))); // 094a4
        if (ex) v50 = 0x0u; // 094ac
        if (ex) v52 = 0x3f800000u; // 094b0
        if (ex) v57 = v24; // 094b4
        if (ex) v46 = uint(asfloat(v40)); // 094b8
        if (ex) v40 = asuint(mul_legacy(255.0f, asfloat(v47))); // 094bc
        if (ex) v47 = uint(asfloat(v42)); // 094c4
        if (ex) v58 = v25; // 094c8
        if (ex) v59 = v26; // 094cc
        if (ex) v46 = bfe_u32(v46, 0x6u, 0x1u); // 094d0
        if (ex) v40 = uint(asfloat(v40)); // 094d8
        if (ex) v42 = v47 << (0x8u & 31u); // 094dc
        if (ex) v51 = v50; // 094e0
        if (ex) v53 = v50; // 094e4
        if (ex) v48 = v50; // 094e8
        if (ex) v54 = v50; // 094ec
        if (ex) v42 = (v42 & 0x700u) | v40; // 094f0
        if (ex) v40 = 0x8u & v47; // 094fc
        if (ex) v47 = v52; // 09500
        if (ex) v56 = v52; // 09504
        if (ex) v55 = v50; // 09508
        m20 = ex; // 0950c
        vcc = ex && (0x0u == v40); // 09510
        if (ex) v40 = vcc ? v49 : 0x0u; // 09514
        ex = ex && (0x7ffu != v42); // 09518
        j_09694 = j_09694 || (!ex); live = !(!ex); // 09520
    }
    if (live) {
        if (ex) v57 = v24; // 0952c
        if (ex) v58 = v25; // 09530
        if (ex) v59 = v26; // 09534
        m22 = ex; // 09538
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v42 * STRIDE_0_1e0 + 0u); v54 = view_dword(w, 0u); v55 = view_dword(w, 1u); v56 = view_dword(w, 2u); } // 09540
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v42 * STRIDE_0_1e0 + 12u); v50 = view_dword(w, 0u); v51 = view_dword(w, 1u); v52 = view_dword(w, 2u); } // 09548
        if (ex) v47 = asuint(mul_legacy(asfloat(v55), asfloat(v51))); // 09554
        if (ex) v47 = asuint(fmad(asfloat(v54), asfloat(v50), asfloat(v47))); // 09558
        if (ex) v47 = asuint(fmad(asfloat(v56), asfloat(v52), asfloat(v47))); // 0955c
        if (ex) v48 = asuint(fmad(asfloat(v51), fneg(asfloat(v47)), asfloat(v55))); // 09560
        if (ex) v60 = asuint(fmad(asfloat(v50), fneg(asfloat(v47)), asfloat(v54))); // 09568
        if (ex) v61 = asuint(fmad(asfloat(v52), fneg(asfloat(v47)), asfloat(v56))); // 09570
        if (ex) v53 = asuint(mul_legacy(asfloat(v48), asfloat(v48))); // 09578
        if (ex) v53 = asuint(fmad(asfloat(v60), asfloat(v60), asfloat(v53))); // 0957c
        if (ex) v53 = asuint(fmad(asfloat(v61), asfloat(v61), asfloat(v53))); // 09580
        if (ex) v62 = asuint(rsq_(asfloat(v53))); // 09584
        if (ex) v53 = asuint(mul_legacy(asfloat(v48), asfloat(v62))); // 09588
        if (ex) v48 = asuint(mul_legacy(asfloat(v61), asfloat(v62))); // 0958c
        if (ex) v61 = asuint(mul_legacy(asfloat(v52), asfloat(v54))); // 09590
        if (ex) v47 = asuint(mul_legacy(asfloat(v60), asfloat(v62))); // 09594
        if (ex) v60 = asuint(mul_legacy(asfloat(v51), asfloat(v56))); // 09598
        if (ex) v56 = asuint(fmad(asfloat(v50), asfloat(v56), fneg(asfloat(v61)))); // 0959c
        if (ex) v60 = asuint(fmad(asfloat(v52), asfloat(v55), fneg(asfloat(v60)))); // 095a4
        if (ex) v55 = asuint(mul_legacy(asfloat(v50), asfloat(v55))); // 095ac
        if (ex) v61 = asuint(mul_legacy(asfloat(v56), asfloat(v56))); // 095b0
        if (ex) v55 = asuint(fmad(asfloat(v51), asfloat(v54), fneg(asfloat(v55)))); // 095b4
        if (ex) v61 = asuint(fmad(asfloat(v60), asfloat(v60), asfloat(v61))); // 095bc
        if (ex) v61 = asuint(fmad(asfloat(v55), asfloat(v55), asfloat(v61))); // 095c0
        if (ex) v61 = asuint(rsq_(asfloat(v61))); // 095c4
        if (ex) v54 = asuint(mul_legacy(asfloat(v60), asfloat(v61))); // 095c8
        if (ex) v56 = asuint(mul_legacy(asfloat(v56), asfloat(v61))); // 095cc
        if (ex) v55 = asuint(mul_legacy(asfloat(v55), asfloat(v61))); // 095d0
        ex = ex && (1.0f > asfloat(v49)); // 095d4
        j_09694 = j_09694 || (!ex); live = !(!ex); // 095d8
    }
    if (live) {
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v49))); // 095e4
        { uint2 w = cbv_at(e_0_840, 56u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); } // 095ec
        s0 = 0x0u; // 095fc
        s1 = 0xc00000u; // 09600
        s2 = 0x18500000u; // 09608
        s3 = 0x0u; // 09610
        if (ex) v57 = asuint(mul_legacy(asfloat(s29), asfloat(v31))); // 09618
        if (ex) v58 = asuint(mul_legacy(asfloat(s29), asfloat(v32))); // 0961c
        if (ex) { float4 t = tex(e_0_2c0).SampleLevel(SAMPLER_00000000_00c00000_18500000_00000000, float2(asfloat(v57), asfloat(v58)), 0.0f); v57 = asuint(t.x); v58 = asuint(t.y); } // 09620
        if (ex) v58 = asuint(fmad(asfloat(v58), 2.0f, -1.0f)); // 09630
        if (ex) v57 = asuint(fmad(asfloat(v57), 2.0f, -1.0f)); // 09638
        if (ex) v58 = asuint(mul_legacy(asfloat(s28), asfloat(v58))); // 09640
        if (ex) v57 = asuint(mul_legacy(asfloat(s28), asfloat(v57))); // 09644
        if (ex) v59 = asuint(mul_legacy(asfloat(v58), asfloat(v56))); // 09648
        if (ex) v60 = asuint(mul_legacy(asfloat(v58), asfloat(v54))); // 0964c
        if (ex) v58 = asuint(mul_legacy(asfloat(v58), asfloat(v55))); // 09650
        if (ex) v59 = asuint(fmad(asfloat(v57), asfloat(v53), asfloat(v59))); // 09654
        if (ex) v60 = asuint(fmad(asfloat(v57), asfloat(v47), asfloat(v60))); // 09658
        if (ex) v58 = asuint(fmad(asfloat(v57), asfloat(v48), asfloat(v58))); // 0965c
        if (ex) v59 = asuint(fmad(asfloat(v59), asfloat(v49), asfloat(v25))); // 09660
        if (ex) v57 = asuint(fmad(asfloat(v60), asfloat(v49), asfloat(v24))); // 09668
        if (ex) v49 = asuint(fmad(asfloat(v58), asfloat(v49), asfloat(v26))); // 09670
        if (ex) v60 = asuint(mul_legacy(asfloat(v59), asfloat(v59))); // 09678
        if (ex) v60 = asuint(fmad(asfloat(v57), asfloat(v57), asfloat(v60))); // 0967c
        if (ex) v60 = asuint(fmad(asfloat(v49), asfloat(v49), asfloat(v60))); // 09680
        if (ex) v60 = asuint(rsq_(asfloat(v60))); // 09684
        if (ex) v58 = asuint(mul_legacy(asfloat(v59), asfloat(v60))); // 09688
        if (ex) v57 = asuint(mul_legacy(asfloat(v57), asfloat(v60))); // 0968c
        if (ex) v59 = asuint(mul_legacy(asfloat(v49), asfloat(v60))); // 09690
    }
    live = live || j_09694; j_09694 = false; // 09694
    if (live) {
        ex = m20; // 09694
        if (ex) v45 = asuint(fsub(asfloat(v45), asfloat(v58))); // 09698
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v57))); // 0969c
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(v59))); // 096a0
        m0 = ex && (0x7ffu != v42); // 096a4
        vcc = ex && (0.019607844f < asfloat(v40)); // 096b0
        if (ex) v58 = asuint(fmad(asfloat(v45), asfloat(v43), asfloat(v58))); // 096b8
        if (ex) v57 = asuint(fmad(asfloat(v33), asfloat(v43), asfloat(v57))); // 096bc
        if (ex) v59 = asuint(fmad(asfloat(v44), asfloat(v43), asfloat(v59))); // 096c0
        if (ex) v42 = 0x1u | v28; // 096c4
        m0 = vcc && m0; scc = m0; // 096c8
        if (ex) v33 = asuint(mul_legacy(asfloat(v58), asfloat(v58))); // 096cc
        if (ex) v33 = asuint(fmad(asfloat(v57), asfloat(v57), asfloat(v33))); // 096d0
        if (ex) v33 = asuint(fmad(asfloat(v59), asfloat(v59), asfloat(v33))); // 096d4
        if (ex) v44 = asuint(rsq_(asfloat(v33))); // 096d8
        if (ex) v33 = asuint(mul_legacy(asfloat(v44), asfloat(v57))); // 096dc
        if (ex) v45 = asuint(mul_legacy(asfloat(v44), asfloat(v58))); // 096e0
        if (ex) v44 = asuint(mul_legacy(asfloat(v44), asfloat(v59))); // 096e4
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 096e8
        j_0980c = j_0980c || (!ex); live = !(!ex); // 096ec
    }
    if (live) {
        if (ex) v32 = asuint(fmad(asfloat(v32), 2.0f, -1.0f)); // 096f8
        if (ex) v31 = asuint(fmad(asfloat(v31), 2.0f, -1.0f)); // 09700
        if (ex) v41 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 09708
        if (ex) v42 = asuint(mul_legacy(asfloat(v53), asfloat(v31))); // 0970c
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v31))); // 09710
        if (ex) v41 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v41))); // 09714
        if (ex) v42 = asuint(fmad(asfloat(v56), asfloat(v32), asfloat(v42))); // 09718
        if (ex) v31 = asuint(mul_legacy(asfloat(v48), asfloat(v31))); // 0971c
        if (ex) v47 = asuint(fmad(asfloat(v54), asfloat(v32), asfloat(v47))); // 09720
        if (ex) v41 = asuint(sqrt_(asfloat(v41))); // 09724
        if (ex) v48 = asuint(mul_legacy(asfloat(v42), asfloat(v42))); // 09728
        if (ex) v31 = asuint(fmad(asfloat(v55), asfloat(v32), asfloat(v31))); // 0972c
        { uint2 w = cbv_at(e_0_840, 64u); s10 = view_dword(w, 0u); } // 09734
        { uint2 w = cbv_at(e_0_840, 80u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 0973c
        if (ex) v48 = asuint(fmad(asfloat(v47), asfloat(v47), asfloat(v48))); // 09744
        if (ex) v48 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v48))); // 09748
        if (ex) v32 = asuint(saturate(mul_legacy(asfloat(s0), asfloat(v41)))); // 09750
        if (ex) v41 = asuint(rsq_(asfloat(v48))); // 09758
        if (ex) v32 = asuint(log2_(asfloat(v32))); // 0975c
        if (ex) v42 = asuint(fmad(fneg(asfloat(v42)), asfloat(v41), fneg(asfloat(v51)))); // 09760
        if (ex) v47 = asuint(fmad(fneg(asfloat(v47)), asfloat(v41), fneg(asfloat(v50)))); // 09768
        if (ex) v31 = asuint(fmad(fneg(asfloat(v31)), asfloat(v41), fneg(asfloat(v52)))); // 09770
        if (ex) v32 = asuint(mul_legacy(asfloat(s2), asfloat(v32))); // 09778
        if (ex) v48 = asuint(mul_legacy(asfloat(s1), asfloat(v42))); // 0977c
        if (ex) v51 = asuint(fmad(asfloat(s1), asfloat(v42), asfloat(v51))); // 09780
        if (ex) v41 = asuint(mul_legacy(asfloat(s1), asfloat(v47))); // 09784
        if (ex) v50 = asuint(fmad(asfloat(s1), asfloat(v47), asfloat(v50))); // 09788
        if (ex) v32 = asuint(exp2_(asfloat(v32))); // 0978c
        if (ex) v42 = asuint(mul_legacy(asfloat(s1), asfloat(v31))); // 09790
        if (ex) v52 = asuint(fmad(asfloat(s1), asfloat(v31), asfloat(v52))); // 09794
        if (ex) v51 = asuint(fmad(fneg(asfloat(v32)), asfloat(v48), asfloat(v51))); // 09798
        if (ex) v50 = asuint(fmad(fneg(asfloat(v32)), asfloat(v41), asfloat(v50))); // 097a0
        if (ex) v52 = asuint(fmad(fneg(asfloat(v32)), asfloat(v42), asfloat(v52))); // 097a8
        if (ex) v42 = 0x805u | v28; // 097b0
        if (ex) v31 = asuint(mul_legacy(asfloat(v51), asfloat(v51))); // 097b8
        if (ex) v31 = asuint(fmad(asfloat(v50), asfloat(v50), asfloat(v31))); // 097bc
        if (ex) v31 = asuint(fmad(asfloat(v52), asfloat(v52), asfloat(v31))); // 097c0
        if (ex) v31 = asuint(rsq_(asfloat(v31))); // 097c4
        if (ex) v32 = asuint(fmad(asfloat(v51), asfloat(v31), fneg(asfloat(v25)))); // 097c8
        if (ex) v41 = asuint(fmad(asfloat(v50), asfloat(v31), fneg(asfloat(v24)))); // 097d0
        if (ex) v31 = asuint(fmad(asfloat(v52), asfloat(v31), fneg(asfloat(v26)))); // 097d8
        if (ex) v25 = asuint(fmad(asfloat(v32), asfloat(v40), asfloat(v25))); // 097e0
        if (ex) v24 = asuint(fmad(asfloat(v41), asfloat(v40), asfloat(v24))); // 097e4
        if (ex) v26 = asuint(fmad(asfloat(v31), asfloat(v40), asfloat(v26))); // 097e8
        if (ex) v41 = s10; // 097ec
        if (ex) v32 = asuint(mul_legacy(asfloat(v25), asfloat(v25))); // 097f0
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v24), asfloat(v32))); // 097f4
        if (ex) v32 = asuint(fmad(asfloat(v26), asfloat(v26), asfloat(v32))); // 097f8
        if (ex) v31 = asuint(rsq_(asfloat(v32))); // 097fc
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v31))); // 09800
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v31))); // 09804
        if (ex) v26 = asuint(mul_legacy(asfloat(v26), asfloat(v31))); // 09808
    }
    live = live || j_0980c; j_0980c = false; // 0980c
    if (live) {
        ex = m8; // 0980c
        if (ex) v51 = v43; // 09810
        if (ex) v28 = v42; // 09814
        if (ex) v40 = 0x0u; // 09818
    }
    live = live || j_0981c; j_0981c = false; // 0981c
    if (live) {
        ex = m18; // 0981c
        if (ex) v31 = 0x0u; // 09820
    }
    live = live || j_09824; j_09824 = false; // 09824
    if (live) {
        ex = m16 && !ex; scc = ex; // 09824
        j_098d4 = j_098d4 || (!ex); live = !(!ex); // 09828
    }
    if (live) {
        if (ex) v31 = asuint(mul_legacy(255.0f, asfloat(v47))); // 09830
        vcc = ex && (0x0u != v15); // 09838
        if (ex) v28 = 0x10u | v28; // 0983c
        if (ex) v46 = 0x0u; // 09840
        m0 = ex; // 09844
        if (ex) v32 = uint(asfloat(v31)); // 09848
        if (ex) v31 = vcc ? v43 : 0x0u; // 0984c
        if (ex) v32 = (v32 & 0x80u) | v15; // 09850
        ex = ex && (0x0u != v32); // 0985c
        if (ex) v32 = asuint(mul_legacy(255.0f, asfloat(v42))); // 09860
        if (ex) v32 = uint(asfloat(v32)); // 09868
        if (ex) v46 = bfe_u32(v32, 0x6u, 0x1u); // 0986c
        ex = m0; // 09874
        if (ex) v51 = 0x0u; // 09878
        { bool t = vcc; m0 = ex; ex = ex && t; scc = ex; } // 0987c
        j_098c8 = j_098c8 || (!ex); live = !(!ex); // 09880
    }
    if (live) {
        if (ex) v32 = asuint(fsub(asfloat(v45), asfloat(v25))); // 09884
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v24))); // 09888
        if (ex) v40 = asuint(fsub(asfloat(v44), asfloat(v26))); // 0988c
        if (ex) v51 = v43; // 09890
        if (ex) v32 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v25))); // 09894
        if (ex) v33 = asuint(fmad(asfloat(v31), asfloat(v33), asfloat(v24))); // 0989c
        if (ex) v31 = asuint(fmad(asfloat(v31), asfloat(v40), asfloat(v26))); // 098a4
        if (ex) v42 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 098ac
        if (ex) v42 = asuint(fmad(asfloat(v33), asfloat(v33), asfloat(v42))); // 098b0
        if (ex) v42 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v42))); // 098b4
        if (ex) v40 = asuint(rsq_(asfloat(v42))); // 098b8
        if (ex) v33 = asuint(mul_legacy(asfloat(v40), asfloat(v33))); // 098bc
        if (ex) v45 = asuint(mul_legacy(asfloat(v40), asfloat(v32))); // 098c0
        if (ex) v44 = asuint(mul_legacy(asfloat(v40), asfloat(v31))); // 098c4
    }
    live = live || j_098c8; j_098c8 = false; // 098c8
    if (live) {
        ex = m0; // 098c8
        if (ex) v40 = 0x0u; // 098cc
        if (ex) v31 = v50; // 098d0
    }
    live = live || j_098d4; j_098d4 = false; // 098d4
    if (live) {
        ex = m16; // 098d4
        if (ex) v15 = (v28 & 0x400u) | v15; // 098d8
        m0 = ex && (0x0u != v46); // 098e4
        vcc = ex && (0x0u != v15); // 098ec
        m0 = vcc && m0; scc = m0; // 098f0
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 098f4
        j_09930 = j_09930 || (!ex); live = !(!ex); // 098f8
    }
    if (live) {
        if (ex) v15 = asuint(fsub(asfloat(v45), asfloat(v25))); // 098fc
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v24))); // 09900
        if (ex) v25 = asuint(fmad(asfloat(v51), asfloat(v15), asfloat(v25))); // 09904
        if (ex) v15 = asuint(fsub(asfloat(v44), asfloat(v26))); // 09908
        if (ex) v24 = asuint(fmad(asfloat(v51), asfloat(v32), asfloat(v24))); // 0990c
        if (ex) v32 = asuint(mul_legacy(asfloat(v25), asfloat(v25))); // 09910
        if (ex) v26 = asuint(fmad(asfloat(v51), asfloat(v15), asfloat(v26))); // 09914
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v24), asfloat(v32))); // 09918
        if (ex) v32 = asuint(fmad(asfloat(v26), asfloat(v26), asfloat(v32))); // 0991c
        if (ex) v15 = asuint(rsq_(asfloat(v32))); // 09920
        if (ex) v24 = asuint(mul_legacy(asfloat(v15), asfloat(v24))); // 09924
        if (ex) v25 = asuint(mul_legacy(asfloat(v15), asfloat(v25))); // 09928
        if (ex) v26 = asuint(mul_legacy(asfloat(v15), asfloat(v26))); // 0992c
    }
    live = live || j_09930; j_09930 = false; // 09930
    if (live) {
        ex = m26; // 09930
        if (ex) v46 = v31; // 09934
    }
    live = live || j_09938; j_09938 = false; // 09938
    if (live) {
        ex = m24; // 09938
        if (ex) v31 = 0x7u & v27; // 0993c
        if (ex) v15 = 0x0u; // 09940
        m62 = ex; // 09944
        ex = ex && (0x7u != v31); // 09948
        j_11528 = j_11528 || (!ex); live = !(!ex); // 0994c
    }
    if (live) {
        if (ex) v15 = 0x490u & v28; // 09950
        m64 = ex; // 09958
        ex = ex && (0x0u == v15); // 0995c
        j_0d804 = j_0d804 || (!ex); live = !(!ex); // 09960
    }
    if (live) {
        if (ex) v15 = 0x0u; // 0996c
        m66 = ex; // 09970
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 09978
        if (ex) v32 = asuint(mul_legacy(asfloat(s1), asfloat(v25))); // 09984
        if (ex) v32 = asuint(fmad(asfloat(v24), fneg(asfloat(s0)), fneg(asfloat(v32)))); // 09988
        if (ex) v32 = asuint(fmad(fneg(asfloat(v26)), asfloat(s2), asfloat(v32))); // 09990
        if (ex) v32 = asuint(fadd(0.01f, asfloat(v32))); // 09998
        ex = ex && (0.0f <= asfloat(v32)); // 099a0
        j_0d800 = j_0d800 || (!ex); live = !(!ex); // 099a4
    }
    if (live) {
        if (ex) v32 = v28 >> (0x6u & 31u); // 099b0
        vcc = ex && (0.0f == asfloat(v41)); // 099cc
        if (ex) v32 = 0x1u & v32; // 099d0
        if (ex) v15 = 0x3f800000u; // 099d4
        m0 = ex && (0x1u == v32); // 099dc
        vcc = vcc && m0; scc = vcc; // 099e4
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v30, v5), 0)); v32 = asuint(t.x); } // 099ec
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s2 = view_dword(w, 0u); } // 099f8
        { uint2 w = cbv_at(e_1_120, 280u); s28 = view_dword(w, 0u); } // 09a00
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09a0c
        s3 = s28 >> (0x1u & 31u); scc = s3 != 0u; // 09a18
        s3 = 0x1u & s3; scc = s3 != 0u; // 09a1c
        scc = s3 == 0x1u; // 09a20
        m68 = scc ? ex : false; // 09a24
        if (ex) v32 = asuint(fsub(asfloat(s91), asfloat(v32))); // 09a2c
        if (ex) v32 = asuint(rcp_(asfloat(v32))); // 09a30
        if (ex) v32 = asuint(mul_legacy(asfloat(s2), asfloat(v32))); // 09a34
        if (ex) v33 = vcc ? v32 : v18; // 09a38
        vcc = ex && !m58; scc = vcc; // 09a3c
        if (ex) v45 = asuint(fmad(asfloat(v33), asfloat(v14), asfloat(s20))); // 09a40
        if (ex) v48 = asuint(fmad(asfloat(v33), asfloat(v12), asfloat(s21))); // 09a48
        if (ex) v49 = asuint(fmad(asfloat(v33), asfloat(v13), asfloat(s22))); // 09a50
        j_09b8c = j_09b8c || (!vcc); live = !(!vcc); // 09a58
    }
    if (live) {
        if (ex) v43 = 0x0u; // 09a6c
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 09a74
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 09a7c
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 09a84
        if (ex) v15 = asuint(mul_legacy(asfloat(s8), asfloat(v45))); // 09a90
        if (ex) v41 = asuint(mul_legacy(asfloat(s12), asfloat(v45))); // 09a94
        if (ex) v42 = asuint(mul_legacy(asfloat(s0), asfloat(v45))); // 09a98
        if (ex) v15 = asuint(fmad(asfloat(s9), asfloat(v48), asfloat(v15))); // 09a9c
        if (ex) v41 = asuint(fmad(asfloat(s13), asfloat(v48), asfloat(v41))); // 09aa0
        if (ex) v42 = asuint(fmad(asfloat(s1), asfloat(v48), asfloat(v42))); // 09aa4
        if (ex) v15 = asuint(fmad(asfloat(s10), asfloat(v49), asfloat(v15))); // 09aa8
        if (ex) v41 = asuint(fmad(asfloat(s14), asfloat(v49), asfloat(v41))); // 09aac
        if (ex) v42 = asuint(fmad(asfloat(s2), asfloat(v49), asfloat(v42))); // 09ab0
        if (ex) v32 = asuint(fadd(asfloat(s11), asfloat(v15))); // 09ab4
        if (ex) v44 = asuint(fadd(asfloat(s15), asfloat(v41))); // 09ab8
        if (ex) v15 = asuint(fadd(asfloat(s3), asfloat(v42))); // 09abc
        if (ex) v42 = v43; // 09ac0
        if (ex) v41 = asuint(fmad(asfloat(v32), 2.0f, -1.0f)); // 09ac4
        if (ex) v47 = asuint(fmad(asfloat(v44), 2.0f, -1.0f)); // 09acc
        m0 = ex && (abs(asfloat(v41)) <= 1.0f); // 09ad8
        m2 = ex && (abs(asfloat(v47)) <= 1.0f); // 09ae0
        if (ex) v50 = 0x7fffffffu & v41; // 09ae8
        if (ex) v51 = 0x7fffffffu & v47; // 09af0
        if (ex) v47 = 0x3f800000u; // 09af8
        if (ex) v41 = v43; // 09afc
        m0 = m0 && m2; scc = m0; // 09b00
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 09b04
        j_09b58 = j_09b58 || (!ex); live = !(!ex); // 09b08
    }
    if (live) {
        if (ex) v41 = 0x3f800000u; // 09b14
        s0 = 0x92u; // 09b18
        s1 = 0xc00000u; // 09b1c
        s2 = 0x14500000u; // 09b24
        s3 = 0x0u; // 09b2c
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v32), asfloat(v44)), asfloat(v41)); v41 = asuint(t.x); v42 = asuint(t.y); v43 = asuint(t.z); } // 09b34
        if (ex) v32 = asuint(vmax(asfloat(v50), asfloat(v51))); // 09b40
        if (ex) v32 = asuint(fadd(-0.9f, asfloat(v32))); // 09b44
        if (ex) v47 = asuint(saturate(mul_legacy(10.0f, asfloat(v32)))); // 09b4c
    }
    live = live || j_09b58; j_09b58 = false; // 09b58
    if (live) {
        ex = m18; // 09b58
        if (ex) v15 = asuint(fmad(asfloat(v42), asfloat(v15), fneg(asfloat(v41)))); // 09b60
        if (ex) v15 = asuint(vmax(0.0f, asfloat(v15))); // 09b68
        if (ex) v15 = asuint(vmin(asfloat(v43), asfloat(v15))); // 09b6c
        if (ex) v15 = asuint(mul_legacy(-1.442695f, asfloat(v15))); // 09b70
        if (ex) v15 = asuint(exp2_(asfloat(v15))); // 09b78
        if (ex) v15 = asuint(saturate(fadd(asfloat(v15), asfloat(s17)))); // 09b7c
        if (ex) v32 = asuint(fsub(asfloat(s16), asfloat(v15))); // 09b84
        if (ex) v15 = asuint(fmad(asfloat(v32), asfloat(v47), asfloat(v15))); // 09b88
    }
    live = live || j_09b8c; j_09b8c = false; // 09b8c
    if (live) {
        if (ex) v42 = uint(int(asfloat(v35))); // 09b94
        if (ex) v47 = uint(int(asfloat(v6))); // 09b98
        if (ex) v51 = 0x0u; // 09b9c
        s77 = s28 & 0x2u; scc = s77 != 0u; // 09ba8
        if (ex) v41 = 0x3fu & v42; // 09bac
        if (ex) v35 = 0x3fu & v47; // 09bb0
        vcc = ex && (0x0u == v31); // 09bb4
        if (ex) v50 = asuint(mul_legacy(asfloat(v33), asfloat(v39))); // 09bb8
        if (ex) v39 = asuint(mul_legacy(asfloat(v33), asfloat(v36))); // 09bbc
        if (ex) v37 = asuint(mul_legacy(asfloat(v33), asfloat(v37))); // 09bc0
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v41, v35, v51), 0)); v32 = asuint(t.x); } // 09bc8
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 09bd8
        if (ex) v43 = asuint(float(s8 & 0xffu)); // 09bdc
        { uint2 w = cbv_at(e_1_e0, 136u); s70 = view_dword(w, 0u); s71 = view_dword(w, 1u); } // 09be0
        { uint2 w = cbv_at(e_1_e0, 452u); s0 = view_dword(w, 0u); } // 09be8
        if (ex) v67 = asuint(mul_legacy(0.618034f, asfloat(v43))); // 09bf0
        scc = s0 != 0x0u; // 09bfc
        m0 = ex && (0.0f < asfloat(v46)); // 09c00
        if (ex) v46 = v51; // 09c08
        m78 = scc ? ex : false; // 09c0c
        scc = s70 != 0x0u; // 09c10
        m72 = scc ? ex : false; // 09c14
        m2 = vcc && m0; scc = m2; // 09c18
        if (ex) v32 = asuint(fmad(0.618034f, asfloat(v43), asfloat(v32))); // 09c20
        if (ex) v32 = asuint(fract_(asfloat(v32))); // 09c28
        if (ex) v44 = asuint(trunc_(asfloat(v32))); // 09c2c
        if (ex) v44 = asuint(fsub(asfloat(v32), asfloat(v44))); // 09c30
        if (ex) v43 = asuint(sin_turns(asfloat(v44))); // 09c34
        if (ex) v44 = asuint(cos_turns(asfloat(v44))); // 09c38
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 09c3c
        j_09c94 = j_09c94 || (!ex); live = !(!ex); // 09c40
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v38 * STRIDE_0_260 + 12u); v36 = view_dword(w, 0u); } // 09c58
        if (ex) v36 = v36 >> (0x10u & 31u); // 09c64
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v36 * STRIDE_0_60 + 24u); v36 = view_dword(w, 0u); } // 09c68
        if (ex) v38 = 0x300000u & v36; // 09c74
        if (ex) v51 = bfe_u32(v36, 0x14u, 0x1u); // 09c7c
        vcc = ex && (0x200000u == v38); // 09c84
        if (ex) v46 = vcc ? 0x1u : 0x0u; // 09c8c
    }
    live = live || j_09c94; j_09c94 = false; // 09c94
    if (live) {
        ex = m2; // 09c94
        if (ex) v38 = 0x0u; // 09ca0
        m2 = ex && (0x0u != v51); // 09ca4
        if (ex) v51 = v38; // 09cac
        if (ex) v36 = v38; // 09cb0
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 09cb8
        scc = s8 != 0x0u; // 09cc4
        j_0b3fc = j_0b3fc || (!scc); live = !(!scc); // 09cc8
    }
    if (live) {
        if (ex) v12 = asuint(mul_legacy(asfloat(v25), asfloat(v12))); // 09cd4
        vcc = ex && (0x6u != v34); // 09cd8
        if (ex) v34 = asuint(fmad(fneg(asfloat(s75)), asfloat(v32), 0.5f)); // 09cdc
        if (ex) v12 = asuint(fmad(asfloat(v24), fneg(asfloat(v14)), fneg(asfloat(v12)))); // 09ce4
        if (ex) v14 = asuint(fmul(vmin(abs(asfloat(v40)), asfloat(s90)), 0.5f)); // 09cec
        if (ex) v12 = asuint(fmad(fneg(asfloat(v26)), asfloat(v13), asfloat(v12))); // 09cf4
        if (ex) v13 = asuint(mul_legacy(asfloat(s89), -0.5f)); // 09cfc
        if (ex) v36 = vcc ? v14 : 0x0u; // 09d04
        vcc = ex && m78; scc = vcc; // 09d08
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v40))); // 09d0c
        { uint2 w = cbv_at(e_1_e0, 80u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); } // 09d14
        { uint2 w = cbv_at(e_1_e0, 336u); s48 = view_dword(w, 0u); s49 = view_dword(w, 1u); s50 = view_dword(w, 2u); s51 = view_dword(w, 3u); } // 09d1c
        { uint2 w = cbv_at(e_1_e0, 144u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09d24
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 09d30
        if (ex) v14 = asuint(med3_f32(asfloat(v12), asfloat(v13), asfloat(s90))); // 09d38
        m14 = ex && (0x0u != v46); // 09d40
        if (ex) v36 = asuint(fmad(1.5f, abs(asfloat(v14)), asfloat(v36))); // 09d48
        if (ex) v46 = s32; // 09d54
        if (ex) v13 = asuint(fmad(asfloat(s32), fneg(asfloat(s50)), asfloat(v34))); // 09d58
        if (ex) v14 = asuint(fmad(asfloat(s33), fneg(asfloat(s50)), asfloat(v34))); // 09d60
        if (ex) v51 = asuint(fmad(asfloat(s8), asfloat(v50), asfloat(s16))); // 09d6c
        if (ex) v38 = asuint(fmad(asfloat(s9), asfloat(v39), asfloat(s17))); // 09d74
        if (ex) v34 = asuint(fmad(fneg(asfloat(s50)), asfloat(s34), asfloat(v34))); // 09d7c
        if (ex) v52 = asuint(fmad(asfloat(s10), asfloat(v37), asfloat(s18))); // 09d84
        if (ex) v68 = asuint(mul_legacy(0.25f, asfloat(s51))); // 09d8c
        if (ex) v12 = asuint(vmax(abs(asfloat(v51)), abs(asfloat(v38)))); // 09d98
        j_09dc4 = j_09dc4 || (!vcc); live = !(!vcc); // 09da0
    }
    if (live) {
        if (ex) v40 = asuint(fadd(-0.5f, asfloat(v52))); // 09da4
        if (ex) v40 = asuint(fadd(-0.4f, abs(asfloat(v40)))); // 09da8
        if (ex) v40 = asuint(vmax(0.0f, asfloat(v40))); // 09db4
        if (ex) v40 = asuint(mul_legacy(5.0000005f, asfloat(v40))); // 09db8
        if (ex) v12 = asuint(vmax(asfloat(v40), asfloat(v12))); // 09dc0
    }
    live = live || j_09dc4; j_09dc4 = false; // 09dc4
    if (live) {
        if (ex) v40 = 0x8u; // 09dc4
        m12 = ex; // 09dc8
        ex = ex && (asfloat(v12) < asfloat(v13)); // 09dcc
        j_09e48 = j_09e48 || (!ex); live = !(!ex); // 09dd0
    }
    if (live) {
        if (ex) v13 = 0xffffffffu; // 09ddc
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 09de4
        scc = s8 != 0x3f800000u; // 09df0
        j_09e3c = j_09e3c || (!scc); live = !(!scc); // 09df4
    }
    if (live) {
        if (ex) v13 = uint(asfloat(s76)); // 09df8
        if (ex) v13 = v13 * v47; // 09e04
        if (ex) v13 = v13 + v42; // 09e0c
        if (ex) v40 = v13 >> (0x5u & 31u); // 09e10
        if (ex) v13 = 0x1u << (v13 & 31u); // 09e14
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v40 * STRIDE_0_220 + 0u); v40 = view_dword(w, 0u); } // 09e20
        if (ex) v13 = v13 & v40; // 09e2c
        vcc = ex && (0x0u != v13); // 09e30
        if (ex) v13 = vcc ? 0xffffffffu : 0x0u; // 09e34
    }
    live = live || j_09e3c; j_09e3c = false; // 09e3c
    if (live) {
        vcc = ex && (0xffffffffu == v13); // 09e3c
        if (ex) v40 = vcc ? 0x9u : 0x8u; // 09e40
    }
    live = live || j_09e48; j_09e48 = false; // 09e48
    if (live) {
        ex = m12; // 09e48
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 09e4c
        { uint2 w = cbv_at(e_1_e0, 208u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); s28 = view_dword(w, 4u); s29 = view_dword(w, 5u); s30 = view_dword(w, 6u); s31 = view_dword(w, 7u); s32 = view_dword(w, 8u); s33 = view_dword(w, 9u); s34 = view_dword(w, 10u); s35 = view_dword(w, 11u); s36 = view_dword(w, 12u); s37 = view_dword(w, 13u); s38 = view_dword(w, 14u); s39 = view_dword(w, 15u); } // 09e58
        vcc = ex && m78; scc = vcc; // 09e60
        if (ex) v55 = asuint(fmad(asfloat(s20), asfloat(v50), asfloat(s28))); // 09e68
        if (ex) v53 = asuint(fmad(asfloat(s21), asfloat(v39), asfloat(s29))); // 09e70
        if (ex) v54 = asuint(fmad(asfloat(s22), asfloat(v37), asfloat(s30))); // 09e78
        if (ex) v13 = asuint(vmax(abs(asfloat(v55)), abs(asfloat(v53)))); // 09e80
        j_09eac = j_09eac || (!vcc); live = !(!vcc); // 09e88
    }
    if (live) {
        if (ex) v56 = asuint(fadd(-0.5f, asfloat(v54))); // 09e8c
        if (ex) v56 = asuint(fadd(-0.4f, abs(asfloat(v56)))); // 09e90
        if (ex) v56 = asuint(vmax(0.0f, asfloat(v56))); // 09e9c
        if (ex) v56 = asuint(mul_legacy(5.0000005f, asfloat(v56))); // 09ea0
        if (ex) v13 = asuint(vmax(asfloat(v56), asfloat(v13))); // 09ea8
    }
    live = live || j_09eac; j_09eac = false; // 09eac
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 09eac
        { uint2 w = cbv_at(e_1_e0, 208u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); s36 = view_dword(w, 8u); s37 = view_dword(w, 9u); s38 = view_dword(w, 10u); s39 = view_dword(w, 11u); s40 = view_dword(w, 12u); s41 = view_dword(w, 13u); s42 = view_dword(w, 14u); s43 = view_dword(w, 15u); } // 09eb8
        if (ex) v58 = 0x2u | v40; // 09ec0
        vcc = ex && (asfloat(v13) < asfloat(v14)); // 09ec4
        if (ex) v40 = vcc ? v58 : v40; // 09ec8
        vcc = ex && m78; scc = vcc; // 09ecc
        if (ex) v57 = asuint(fmad(asfloat(s24), asfloat(v50), asfloat(s36))); // 09ed4
        if (ex) v56 = asuint(fmad(asfloat(s25), asfloat(v39), asfloat(s37))); // 09edc
        if (ex) v58 = asuint(fmad(asfloat(s26), asfloat(v37), asfloat(s38))); // 09ee4
        if (ex) v14 = asuint(vmax(abs(asfloat(v57)), abs(asfloat(v56)))); // 09eec
        j_09f18 = j_09f18 || (!vcc); live = !(!vcc); // 09ef4
    }
    if (live) {
        if (ex) v59 = asuint(fadd(-0.5f, asfloat(v58))); // 09ef8
        if (ex) v59 = asuint(fadd(-0.4f, abs(asfloat(v59)))); // 09efc
        if (ex) v59 = asuint(vmax(0.0f, asfloat(v59))); // 09f08
        if (ex) v59 = asuint(mul_legacy(5.0000005f, asfloat(v59))); // 09f0c
        if (ex) v14 = asuint(vmax(asfloat(v59), asfloat(v14))); // 09f14
    }
    live = live || j_09f18; j_09f18 = false; // 09f18
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 09f18
        { uint2 w = cbv_at(e_1_e0, 208u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 09f20
        if (ex) v60 = 0x4u | v40; // 09f28
        vcc = ex && (asfloat(v14) < asfloat(v34)); // 09f2c
        if (ex) v40 = vcc ? v60 : v40; // 09f30
        vcc = ex && m78; scc = vcc; // 09f34
        if (ex) v59 = asuint(fmad(asfloat(s28), asfloat(v50), asfloat(s44))); // 09f3c
        if (ex) v50 = s46; // 09f44
        if (ex) v39 = asuint(fmad(asfloat(s29), asfloat(v39), asfloat(s45))); // 09f48
        if (ex) v50 = asuint(fmad(asfloat(s30), asfloat(v37), asfloat(v50))); // 09f50
        if (ex) v34 = asuint(vmax(abs(asfloat(v59)), abs(asfloat(v39)))); // 09f54
        j_09f80 = j_09f80 || (!vcc); live = !(!vcc); // 09f5c
    }
    if (live) {
        if (ex) v37 = asuint(fadd(-0.5f, asfloat(v50))); // 09f60
        if (ex) v37 = asuint(fadd(-0.4f, abs(asfloat(v37)))); // 09f64
        if (ex) v37 = asuint(vmax(0.0f, asfloat(v37))); // 09f70
        if (ex) v37 = asuint(mul_legacy(5.0000005f, asfloat(v37))); // 09f74
        if (ex) v34 = asuint(vmax(asfloat(v37), asfloat(v34))); // 09f7c
    }
    live = live || j_09f80; j_09f80 = false; // 09f80
    if (live) {
        if (ex) v37 = firstbitlow(v40); // 09f90
        if (ex) v40 = asuint(fadd(-35.0f, asfloat(v33))); // 09f94
        if (ex) v63 = asuint(rcp_(asfloat(s48))); // 09fa4
        if (ex) v60 = 0x9u + v37; // 09fa8
        if (ex) v62 = asuint(saturate(mul_legacy(-0.05f, asfloat(v40)))); // 09fac
        m10 = ex && (0x1u == v37); // 09fb8
        m12 = ex && (0x2u == v37); // 09fc0
        if (ex) v61 = asuint(float(int(v37))); // 09fc8
        vcc = ex && (0x3u == v37); // 09fcc
        if (ex) v38 = m10 ? v53 : v38; // 09fd0
        if (ex) v52 = m10 ? v54 : v52; // 09fd8
        if (ex) v51 = m10 ? v55 : v51; // 09fe0
        if (ex) v64 = asuint(fadd(asfloat(v61), asfloat(v61))); // 09fe8
        if (ex) v53 = asuint(fadd(0.5f, asfloat(v61))); // 09fec
        if (ex) v38 = m12 ? v56 : v38; // 09ff0
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 09ffc
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v60 * 16u + 8u); v40 = view_dword(w, 0u); } // 0a004
        { uint2 w = cbv_at(e_1_e0, 272u); s20 = view_dword(w, 0u); s21 = view_dword(w, 1u); s22 = view_dword(w, 2u); s23 = view_dword(w, 3u); s24 = view_dword(w, 4u); s25 = view_dword(w, 5u); s26 = view_dword(w, 6u); s27 = view_dword(w, 7u); } // 0a00c
        { uint2 w = cbv_at(e_1_e0, 304u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 0a018
        { uint2 w = cbv_at(e_1_120, 292u); s8 = view_dword(w, 0u); } // 0a020
        m16 = ex && (0x0u == v37); // 0a02c
        if (ex) v37 = m12 ? v57 : v51; // 0a034
        if (ex) v52 = m12 ? v58 : v52; // 0a03c
        if (ex) v38 = vcc ? v39 : v38; // 0a044
        if (ex) v54 = asuint(fmad(asfloat(v64), asfloat(v62), 1.0f)); // 0a048
        if (ex) v37 = vcc ? v59 : v37; // 0a050
        if (ex) v50 = vcc ? v50 : v52; // 0a054
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v38))); // 0a058
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 0a05c
        if (ex) v37 = asuint(fadd(0.5f, asfloat(v37))); // 0a060
        if (ex) v51 = asuint(mul_legacy(asfloat(s33), asfloat(v25))); // 0a068
        if (ex) v39 = s25; // 0a06c
        if (ex) v52 = s21; // 0a070
        if (ex) v55 = s29; // 0a074
        if (ex) v51 = asuint(fmad(asfloat(s32), asfloat(v24), asfloat(v51))); // 0a078
        if (ex) v54 = asuint(mul_legacy(asfloat(v54), asfloat(v36))); // 0a07c
        if (ex) v39 = m10 ? v39 : s24; // 0a080
        if (ex) v52 = m10 ? v52 : s20; // 0a088
        if (ex) v55 = m10 ? v55 : s28; // 0a090
        if (ex) v51 = asuint(fmad(asfloat(s34), asfloat(v26), asfloat(v51))); // 0a098
        scc = s8 != 0x0u; // 0a09c
        if (ex) v39 = m12 ? s26 : v39; // 0a0a0
        if (ex) v52 = m12 ? s22 : v52; // 0a0a8
        if (ex) v55 = m12 ? s30 : v55; // 0a0b0
        if (ex) v56 = asuint(saturate(fadd(asfloat(v51), 1.0f))); // 0a0b8
        m8 = ex && (0.0f < asfloat(v51)); // 0a0c0
        if (ex) v57 = vcc ? s27 : v39; // 0a0c8
        if (ex) v38 = vcc ? s23 : v52; // 0a0d0
        if (ex) v39 = asuint(mul_legacy(0.25f, asfloat(v53))); // 0a0d8
        if (ex) v52 = asuint(mul_legacy(asfloat(v56), asfloat(v63))); // 0a0e0
        if (ex) v53 = vcc ? s31 : v55; // 0a0e4
        m40 = scc ? ex : false; // 0a0ec
        if (ex) v36 = v38; // 0a0f0
        m14 = m14 && m8; scc = m14; // 0a0f4
        if (ex) v52 = asuint(fmad(asfloat(v52), asfloat(v57), asfloat(v38))); // 0a0f8
        m14 = m16 && m14; scc = m14; // 0a100
        if (ex) v52 = asuint(vmin(asfloat(v52), asfloat(v53))); // 0a104
        if (ex) v53 = v32; // 0a108
        if (ex) v50 = asuint(fmad(fneg(asfloat(v54)), asfloat(v40), asfloat(v50))); // 0a110
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 0a118
        if (ex) v36 = asuint(fsub(1.0f, abs(asfloat(v51)))); // 0a11c
        if (ex) v36 = asuint(fmad(7.0f, asfloat(v36), 2.0f)); // 0a124
        if (ex) v53 = asuint(fadd(asfloat(v36), asfloat(v32))); // 0a130
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v38))); // 0a134
        ex = m14; // 0a138
        if (ex) v36 = asuint(fsub(asfloat(v50), asfloat(v36))); // 0a14c
        if (ex) v50 = asuint(fsub(1.0f, asfloat(v15))); // 0a150
        if (ex) v36 = asuint(fmad(fneg(asfloat(v52)), asfloat(v53), asfloat(v36))); // 0a154
        if (ex) v50 = asuint(saturate(mul_legacy(1.3333334f, asfloat(v50)))); // 0a15c
        { uint2 w = cbv_at(e_0_860, 1852u); s42 = view_dword(w, 0u); } // 0a16c
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 0a174
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0a17c
        s14 = s42 & 0x3u; scc = s14 != 0u; // 0a188
        if (ex) v49 = asuint(fsub(asfloat(v49), asfloat(s18))); // 0a18c
        scc = s14 != 0x0u; // 0a190
        m18 = scc ? ex : false; // 0a194
        m14 = ex && (asfloat(s31) > asfloat(v49)); // 0a198
        m14 = m14 && m18; scc = m14; // 0a1a0
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 0a1a4
        j_0a488 = j_0a488 || (!ex); live = !(!ex); // 0a1a8
    }
    if (live) {
        if (ex) v51 = s30; // 0a1b4
        if (ex) v53 = s29; // 0a1b8
        if (ex) v54 = s28; // 0a1bc
        s18 = s42 & 0x8u; scc = s18 != 0u; // 0a1c0
        scc = s18 != 0x0u; // 0a1c4
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 0a1cc
        if (ex) v52 = s34; // 0a1d8
        if (ex) v55 = s33; // 0a1dc
        if (ex) v56 = s32; // 0a1e0
        j_0a3ac = j_0a3ac || (!scc); live = !(!scc); // 0a1e4
    }
    if (live) {
        if (ex) v45 = asuint(fsub(asfloat(v45), asfloat(s16))); // 0a1e8
        if (ex) v48 = asuint(fsub(asfloat(v48), asfloat(s17))); // 0a1ec
        s44 = 0x92u; // 0a1f8
        s45 = 0xc00000u; // 0a1fc
        s46 = 0x14500000u; // 0a204
        s47 = 0x0u; // 0a20c
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0a214
        if (ex) v53 = asuint(mul_legacy(asfloat(s22), 0.5f)); // 0a220
        if (ex) v54 = asuint(mul_legacy(asfloat(s23), 0.5f)); // 0a228
        if (ex) v55 = asuint(fmad(-0.5f, asfloat(s22), asfloat(v45))); // 0a230
        if (ex) v56 = asuint(fmad(-0.5f, asfloat(s23), asfloat(v48))); // 0a238
        if (ex) v51 = asuint(rcp_(asfloat(s22))); // 0a240
        if (ex) v55 = asuint(fsub(asfloat(v55), asfloat(s20))); // 0a244
        if (ex) v56 = asuint(fsub(asfloat(v56), asfloat(s21))); // 0a248
        if (ex) v53 = asuint(rcp_(asfloat(v53))); // 0a24c
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 0a250
        if (ex) v53 = asuint(saturate(mul_legacy(abs(asfloat(v55)), asfloat(v53)))); // 0a254
        if (ex) v52 = asuint(rcp_(asfloat(s23))); // 0a25c
        if (ex) v54 = asuint(saturate(mul_legacy(abs(asfloat(v56)), asfloat(v54)))); // 0a260
        if (ex) v55 = asuint(rcp_(asfloat(s18))); // 0a268
        if (ex) v59 = asuint(vmax(asfloat(v53), asfloat(v54))); // 0a26c
        if (ex) v53 = asuint(fsub(asfloat(v45), asfloat(s20))); // 0a270
        if (ex) v54 = asuint(fsub(asfloat(v48), asfloat(s21))); // 0a274
        if (ex) v45 = asuint(fsub(asfloat(v45), asfloat(s16))); // 0a280
        if (ex) v56 = asuint(rcp_(asfloat(s19))); // 0a284
        if (ex) v60 = asuint(mul_legacy(asfloat(v53), asfloat(v51))); // 0a288
        if (ex) v61 = asuint(fmad(fneg(asfloat(v54)), asfloat(v52), 1.0f)); // 0a28c
        if (ex) v48 = asuint(fsub(asfloat(v48), asfloat(s17))); // 0a294
        if (ex) v45 = asuint(mul_legacy(asfloat(v45), asfloat(v55))); // 0a298
        if (ex) v59 = asuint(fadd(-0.8f, asfloat(v59))); // 0a29c
        if (ex) v48 = asuint(fmad(fneg(asfloat(v48)), asfloat(v56), 1.0f)); // 0a2a4
        if (ex) v59 = asuint(saturate(mul_legacy(5.0000005f, asfloat(v59)))); // 0a2ac
        if (ex) v62 = asuint(fadd(fmul(-2.0f, asfloat(v59)), 3.0f)); // 0a2b8
        if (ex) v59 = asuint(mul_legacy(asfloat(v59), asfloat(v59))); // 0a2c0
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v51 = asuint(t.x); v52 = asuint(t.y); v53 = asuint(t.z); v54 = asuint(t.w); } // 0a2c8
        if (ex) v59 = asuint(mul_legacy(asfloat(v59), asfloat(v62))); // 0a2e0
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v45), asfloat(v48)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 0a2e8
        if (ex) v55 = asuint(fsub(asfloat(v55), asfloat(v51))); // 0a304
        if (ex) v56 = asuint(fsub(asfloat(v56), asfloat(v52))); // 0a308
        if (ex) v57 = asuint(fsub(asfloat(v57), asfloat(v53))); // 0a30c
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(v54))); // 0a310
        if (ex) v62 = asuint(fmad(asfloat(v59), asfloat(v55), asfloat(v51))); // 0a314
        if (ex) v63 = asuint(fmad(asfloat(v59), asfloat(v56), asfloat(v52))); // 0a31c
        if (ex) v64 = asuint(fmad(asfloat(v59), asfloat(v57), asfloat(v53))); // 0a324
        if (ex) v65 = asuint(fmad(asfloat(v59), asfloat(v58), asfloat(v54))); // 0a32c
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v51 = asuint(t.x); v52 = asuint(t.y); v53 = asuint(t.z); v54 = asuint(t.w); } // 0a338
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v45), asfloat(v48)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 0a354
        if (ex) v45 = asuint(fsub(asfloat(v55), asfloat(v51))); // 0a364
        if (ex) v48 = asuint(fsub(asfloat(v56), asfloat(v52))); // 0a368
        if (ex) v55 = asuint(fsub(asfloat(v57), asfloat(v53))); // 0a36c
        if (ex) v56 = asuint(fsub(asfloat(v58), asfloat(v54))); // 0a370
        if (ex) v45 = asuint(fmad(asfloat(v59), asfloat(v45), asfloat(v51))); // 0a374
        if (ex) v48 = asuint(fmad(asfloat(v59), asfloat(v48), asfloat(v52))); // 0a37c
        if (ex) v51 = asuint(fmad(asfloat(v59), asfloat(v55), asfloat(v53))); // 0a384
        if (ex) v57 = asuint(fmad(asfloat(v59), asfloat(v56), asfloat(v54))); // 0a38c
        if (ex) v56 = asuint(mul_legacy(asfloat(v62), asfloat(v65))); // 0a394
        if (ex) v55 = asuint(mul_legacy(asfloat(v63), asfloat(v65))); // 0a398
        if (ex) v52 = asuint(mul_legacy(asfloat(v64), asfloat(v65))); // 0a39c
        if (ex) v54 = asuint(mul_legacy(asfloat(v45), asfloat(v57))); // 0a3a0
        if (ex) v53 = asuint(mul_legacy(asfloat(v48), asfloat(v57))); // 0a3a4
        if (ex) v51 = asuint(mul_legacy(asfloat(v51), asfloat(v57))); // 0a3a8
    }
    live = live || j_0a3ac; j_0a3ac = false; // 0a3ac
    if (live) {
        s16 = s42 & 0x28u; scc = s16 != 0u; // 0a3ac
        scc = s16 == 0x28u; // 0a3b0
        j_0a3d0 = j_0a3d0 || (!scc); live = !(!scc); // 0a3b4
    }
    if (live) {
        if (ex) v56 = asuint(mul_legacy(asfloat(s32), asfloat(v56))); // 0a3b8
        if (ex) v55 = asuint(mul_legacy(asfloat(s33), asfloat(v55))); // 0a3bc
        if (ex) v52 = asuint(mul_legacy(asfloat(s34), asfloat(v52))); // 0a3c0
        if (ex) v54 = asuint(mul_legacy(asfloat(s28), asfloat(v54))); // 0a3c4
        if (ex) v53 = asuint(mul_legacy(asfloat(s29), asfloat(v53))); // 0a3c8
        if (ex) v51 = asuint(mul_legacy(asfloat(s30), asfloat(v51))); // 0a3cc
    }
    live = live || j_0a3d0; j_0a3d0 = false; // 0a3d0
    if (live) {
        s16 = s42 & 0x10u; scc = s16 != 0u; // 0a3d0
        scc = s16 != 0x0u; // 0a3d4
        j_0a424 = j_0a424 || (!scc); live = !(!scc); // 0a3d8
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0a3e8
        if (ex) v45 = asuint(fsub(asfloat(s16), asfloat(v56))); // 0a3f4
        if (ex) v48 = asuint(fsub(asfloat(s17), asfloat(v55))); // 0a3f8
        if (ex) v57 = asuint(fsub(asfloat(s18), asfloat(v52))); // 0a3fc
        if (ex) v58 = asuint(fsub(asfloat(s20), asfloat(v54))); // 0a400
        if (ex) v59 = asuint(fsub(asfloat(s21), asfloat(v53))); // 0a404
        if (ex) v60 = asuint(fsub(asfloat(s22), asfloat(v51))); // 0a408
        if (ex) v56 = asuint(fmad(asfloat(s19), asfloat(v45), asfloat(v56))); // 0a40c
        if (ex) v55 = asuint(fmad(asfloat(s19), asfloat(v48), asfloat(v55))); // 0a410
        if (ex) v52 = asuint(fmad(asfloat(s19), asfloat(v57), asfloat(v52))); // 0a414
        if (ex) v54 = asuint(fmad(asfloat(s19), asfloat(v58), asfloat(v54))); // 0a418
        if (ex) v53 = asuint(fmad(asfloat(s19), asfloat(v59), asfloat(v53))); // 0a41c
        if (ex) v51 = asuint(fmad(asfloat(s19), asfloat(v60), asfloat(v51))); // 0a420
    }
    live = live || j_0a424; j_0a424 = false; // 0a424
    if (live) {
        if (ex) v45 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 0a42c
        if (ex) v48 = asuint(vmax(asfloat(v54), asfloat(v56))); // 0a438
        if (ex) v53 = asuint(vmax(asfloat(v53), asfloat(v55))); // 0a43c
        if (ex) v51 = asuint(vmax(asfloat(v51), asfloat(v52))); // 0a440
        if (ex) v49 = asuint(fsub(asfloat(s31), asfloat(v49))); // 0a444
        if (ex) v45 = asuint(rcp_(asfloat(v45))); // 0a448
        if (ex) v48 = asuint(fadd(asfloat(v53), asfloat(v48))); // 0a44c
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v51))); // 0a450
        if (ex) v45 = asuint(mul_legacy(asfloat(v49), asfloat(v45))); // 0a454
        if (ex) v48 = asuint(mul_legacy(-1.442695f, asfloat(v48))); // 0a458
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 0a464
        if (ex) v45 = asuint(vmax(0.0f, asfloat(v45))); // 0a46c
        if (ex) v45 = asuint(mul_legacy(asfloat(v48), asfloat(v45))); // 0a470
        if (ex) v45 = asuint(mul_legacy(asfloat(s16), asfloat(v45))); // 0a478
        if (ex) v45 = asuint(exp2_(asfloat(v45))); // 0a47c
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v45))); // 0a480
        if (ex) v50 = asuint(vmax(asfloat(v50), asfloat(v45))); // 0a484
    }
    live = live || j_0a488; j_0a488 = false; // 0a488
    if (live) {
        ex = m14; // 0a488
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0a494
        if (ex) v45 = asuint(saturate(vmax(asfloat(v50), asfloat(v50)))); // 0a49c
        if (ex) v49 = 0x8u & v27; // 0a4a4
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 0a4ac
        if (ex) v48 = asuint(fmad(asfloat(s17), asfloat(v45), asfloat(s16))); // 0a4b4
        if (ex) v45 = m10 ? s21 : v46; // 0a4bc
        if (ex) v45 = m12 ? s22 : v45; // 0a4c4
        if (ex) v45 = vcc ? s23 : v45; // 0a4cc
        if (ex) v46 = s24; // 0a4d8
        if (ex) v46 = m10 ? s25 : v46; // 0a4dc
        m10 = ex; // 0a4e4
        if (ex) v46 = m12 ? s26 : v46; // 0a4e8
        if (ex) v46 = vcc ? s27 : v46; // 0a4f0
        if (ex) v46 = asuint(mul_legacy(asfloat(v48), asfloat(v46))); // 0a4f8
        if (ex) v48 = 0x3f800000u; // 0a4fc
        ex = ex && (0x0u == v49); // 0a500
        j_0a524 = j_0a524 || (!ex); live = !(!ex); // 0a504
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v42, v47), 0)); v48 = asuint(t.x); } // 0a518
    }
    live = live || j_0a524; j_0a524 = false; // 0a524
    if (live) {
        ex = m10; // 0a524
        if (ex) v42 = 0x0u; // 0a528
        m10 = ex; // 0a52c
        ex = ex && (0.0f < asfloat(v48)); // 0a534
        j_0a560 = j_0a560 || (!ex); live = !(!ex); // 0a538
    }
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 0a53c
        if (ex) v42 = asuint(fadd(asfloat(s14), -1.0f)); // 0a548
        if (ex) v42 = asuint(fmad(asfloat(v42), asfloat(v48), 1.0f)); // 0a550
        if (ex) v45 = asuint(mul_legacy(asfloat(v42), asfloat(v45))); // 0a558
        if (ex) v42 = v48; // 0a55c
    }
    live = live || j_0a560; j_0a560 = false; // 0a560
    if (live) {
        ex = m10; // 0a560
        m10 = ex && (2.0f > asfloat(v45)); // 0a564
        m26 = vcc || m10; scc = m26; // 0a56c
        vcc = ex && m40; scc = vcc; // 0a570
        if (ex) v48 = m26 ? 0x1u : 0x0u; // 0a574
        if (ex) v50 = v48; // 0a57c
        j_0a5fc = j_0a5fc || (!vcc); live = !(!vcc); // 0a580
    }
    if (live) {
        if (ex) v47 = 0xffffffffu; // 0a584
        m10 = m26 != true; scc = m10; // 0a588
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 0a58c
        j_0a5ec = j_0a5ec || (!ex); live = !(!ex); // 0a590
    }
    if (live) {
        s20 = 0x92u; // 0a59c
        s21 = 0xc00000u; // 0a5a0
        s22 = 0x14000000u; // 0a5a8
        s23 = 0x0u; // 0a5ac
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v39)), 0.0f); v49 = asuint(t.x); v50 = asuint(t.y); } // 0a5b4
        if (ex) v47 = asuint(fsub(asfloat(v36), asfloat(v49))); // 0a5c4
        if (ex) v49 = asuint(fmad(0.5f, asfloat(v40), asfloat(v50))); // 0a5c8
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v46))); // 0a5d0
        vcc = ex && (asfloat(v36) > asfloat(v49)); // 0a5d4
        m10 = ex && (!(2.0f < asfloat(v47))); // 0a5d8
        m10 = m10 || vcc; scc = m10; // 0a5e0
        if (ex) v47 = m10 ? 0xffffffffu : 0x0u; // 0a5e4
    }
    live = live || j_0a5ec; j_0a5ec = false; // 0a5ec
    if (live) {
        ex = m24; // 0a5ec
        vcc = ex && (0xffffffffu == v47); // 0a5f0
        if (ex) v50 = vcc ? 0x1u : 0x0u; // 0a5f4
    }
    live = live || j_0a5fc; j_0a5fc = false; // 0a5fc
    if (live) {
        if (ex) v47 = asuint(mul_legacy(0.25f, asfloat(v43))); // 0a604
        if (ex) v49 = asuint(mul_legacy(0.5f, asfloat(v44))); // 0a60c
        if (ex) v51 = asuint(fadd(asfloat(v43), asfloat(v43))); // 0a610
        if (ex) v53 = asuint(mul_legacy(-0.125f, asfloat(v44))); // 0a614
        if (ex) v54 = asuint(mul_legacy(0.5f, asfloat(v43))); // 0a61c
        if (ex) v47 = asuint(fmad(asfloat(s51), asfloat(v47), asfloat(v39))); // 0a620
        if (ex) v49 = asuint(fmad(asfloat(s51), asfloat(v49), asfloat(v39))); // 0a628
        if (ex) v51 = asuint(fmad(asfloat(s50), asfloat(v51), asfloat(v37))); // 0a630
        if (ex) v52 = asuint(fmad(asfloat(s50), fneg(asfloat(v44)), asfloat(v37))); // 0a638
        s23 = 0x0u; // 0a640
        s22 = 0x18500000u; // 0a644
        s21 = 0xc00000u; // 0a64c
        s20 = 0x3092u; // 0a654
        if (ex) v54 = asuint(fmad(asfloat(s50), asfloat(v54), asfloat(v37))); // 0a658
        if (ex) v53 = asuint(fmad(asfloat(s51), asfloat(v53), asfloat(v39))); // 0a660
        m28 = ex; // 0a668
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v52), asfloat(v47)), asfloat(v36)), 0.0f, 0.0f, 0.0f); v47 = asuint(t.x); } // 0a670
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v51), asfloat(v49)), asfloat(v36)), 0.0f, 0.0f, 0.0f); v49 = asuint(t.x); } // 0a67c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v54), asfloat(v53)), asfloat(v36)), 0.0f, 0.0f, 0.0f); v51 = asuint(t.x); } // 0a688
        if (ex) v47 = asuint(fadd(asfloat(v49), asfloat(v47))); // 0a698
        if (ex) v49 = asuint(fadd(asfloat(v47), asfloat(v51))); // 0a6a0
        if (ex) v47 = asuint(mul_legacy(0.33333334f, asfloat(v49))); // 0a6a4
        ex = ex && (0x0u == v50); // 0a6ac
        j_0ac50 = j_0ac50 || (!ex); live = !(!ex); // 0a6b0
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v47)); // 0a6b4
        if (ex) v50 = 0x0u; // 0a6bc
        m10 = m8 != true; scc = m10; // 0a6c0
        m10 = m10 || vcc; scc = m10; // 0a6c4
        { bool t = m10; m30 = ex; ex = ex && t; scc = ex; } // 0a6c8
        j_0ac48 = j_0ac48 || (!ex); live = !(!ex); // 0a6cc
    }
    if (live) {
        if (ex) v43 = asuint(mul_legacy(asfloat(v45), asfloat(v43))); // 0a6d0
        if (ex) v44 = asuint(mul_legacy(asfloat(v45), asfloat(v44))); // 0a6d4
        if (ex) v50 = v37; // 0a6e0
        if (ex) v51 = v39; // 0a6e4
        if (ex) v52 = asuint(mul_legacy(asfloat(s50), asfloat(v43))); // 0a6e8
        if (ex) v53 = asuint(mul_legacy(asfloat(v44), asfloat(v68))); // 0a6ec
        if (ex) v44 = asuint(mul_legacy(asfloat(s50), asfloat(v44))); // 0a6f0
        if (ex) v43 = asuint(mul_legacy(asfloat(v43), asfloat(v68))); // 0a6f4
        s20 = 0x92u; // 0a6f8
        if (ex) v54 = asuint(mul_legacy(0.9238795f, asfloat(v52))); // 0a6fc
        if (ex) v55 = asuint(mul_legacy(0.9238795f, asfloat(v53))); // 0a704
        if (ex) v56 = asuint(mul_legacy(0.9238795f, asfloat(v44))); // 0a70c
        if (ex) v57 = asuint(mul_legacy(0.9238795f, asfloat(v43))); // 0a714
        if (ex) v58 = asuint(mul_legacy(0.92387974f, asfloat(v44))); // 0a71c
        if (ex) v54 = asuint(fmad(0.38268343f, asfloat(v44), fneg(asfloat(v54)))); // 0a724
        if (ex) v55 = asuint(fmad(0.38268343f, asfloat(v43), asfloat(v55))); // 0a730
        if (ex) v56 = asuint(fmad(0.38268343f, asfloat(v52), fneg(asfloat(v56)))); // 0a738
        if (ex) v57 = asuint(fmad(-0.38268343f, asfloat(v53), fneg(asfloat(v57)))); // 0a744
        s21 = 0xc00000u; // 0a750
        if (ex) v50 = asuint(fmad(0.081189886f, asfloat(v54), asfloat(v50))); // 0a758
        if (ex) v54 = v37; // 0a760
        if (ex) v51 = asuint(fmad(0.081189886f, asfloat(v55), asfloat(v51))); // 0a764
        if (ex) v55 = v39; // 0a76c
        s22 = 0x14000000u; // 0a770
        s23 = 0x0u; // 0a774
        if (ex) v54 = asuint(fmad(0.17469282f, asfloat(v56), asfloat(v54))); // 0a778
        if (ex) v56 = v58; // 0a780
        if (ex) v55 = asuint(fmad(0.17469282f, asfloat(v57), asfloat(v55))); // 0a784
        if (ex) v57 = asuint(mul_legacy(0.38268298f, asfloat(v53))); // 0a78c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v50), asfloat(v51)), 0.0f); v50 = asuint(t.x); } // 0a798
        if (ex) v59 = asuint(mul_legacy(0.3826839f, asfloat(v44))); // 0a7a4
        if (ex) v56 = asuint(fmad(0.38268298f, asfloat(v52), asfloat(v56))); // 0a7ac
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v54), asfloat(v55)), 0.0f); v51 = asuint(t.x); } // 0a7b4
        if (ex) v55 = v37; // 0a7c0
        if (ex) v54 = asuint(fmad(0.92387974f, asfloat(v43), fneg(asfloat(v57)))); // 0a7c4
        if (ex) v57 = v39; // 0a7d0
        if (ex) v61 = asuint(mul_legacy(0.3826839f, asfloat(v43))); // 0a7d4
        if (ex) v62 = v39; // 0a7dc
        if (ex) v55 = asuint(fmad(0.28937906f, asfloat(v56), asfloat(v55))); // 0a7e0
        if (ex) v56 = v37; // 0a7e8
        if (ex) v57 = asuint(fmad(0.28937906f, asfloat(v54), asfloat(v57))); // 0a7ec
        if (ex) v54 = asuint(fmad(-0.9238793f, asfloat(v52), fneg(asfloat(v59)))); // 0a7f4
        if (ex) v61 = asuint(fmad(0.9238793f, asfloat(v53), fneg(asfloat(v61)))); // 0a800
        if (ex) v63 = asuint(mul_legacy(0.38268384f, asfloat(v44))); // 0a80c
        if (ex) v64 = v37; // 0a814
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v55), asfloat(v57)), 0.0f); v55 = asuint(t.x); } // 0a818
        if (ex) v56 = asuint(fmad(0.421875f, asfloat(v54), asfloat(v56))); // 0a824
        if (ex) v54 = asuint(mul_legacy(0.38268384f, asfloat(v43))); // 0a82c
        if (ex) v62 = asuint(fmad(0.421875f, asfloat(v61), asfloat(v62))); // 0a834
        if (ex) v57 = asuint(fmad(0.9238794f, asfloat(v52), fneg(asfloat(v63)))); // 0a83c
        if (ex) v63 = asuint(mul_legacy(0.3826839f, asfloat(v53))); // 0a848
        if (ex) v61 = asuint(mul_legacy(0.3826839f, asfloat(v52))); // 0a850
        if (ex) v54 = asuint(fmad(-0.9238794f, asfloat(v53), fneg(asfloat(v54)))); // 0a858
        if (ex) v65 = v39; // 0a864
        if (ex) v64 = asuint(fmad(0.5700449f, asfloat(v57), asfloat(v64))); // 0a868
        if (ex) v60 = asuint(mul_legacy(0.92387974f, asfloat(v43))); // 0a870
        if (ex) v44 = asuint(fmad(0.9238793f, asfloat(v44), fneg(asfloat(v61)))); // 0a878
        if (ex) v61 = v37; // 0a884
        if (ex) v65 = asuint(fmad(0.5700449f, asfloat(v54), asfloat(v65))); // 0a888
        if (ex) v63 = asuint(fmad(0.9238793f, asfloat(v43), asfloat(v63))); // 0a890
        if (ex) v66 = v39; // 0a898
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v62)), 0.0f); v56 = asuint(t.x); } // 0a89c
        if (ex) v61 = asuint(fmad(0.7323776f, asfloat(v44), asfloat(v61))); // 0a8a8
        if (ex) v44 = asuint(fmad(-0.38268295f, asfloat(v52), fneg(asfloat(v58)))); // 0a8b0
        if (ex) v57 = v37; // 0a8bc
        if (ex) v54 = asuint(fmad(0.38268295f, asfloat(v53), fneg(asfloat(v60)))); // 0a8c0
        if (ex) v58 = v39; // 0a8cc
        if (ex) v66 = asuint(fmad(0.7323776f, asfloat(v63), asfloat(v66))); // 0a8d0
        if (ex) v53 = asuint(mul_legacy(0.9238793f, asfloat(v53))); // 0a8d8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v60 = asuint(t.x); } // 0a8e0
        if (ex) v57 = asuint(fmad(0.90773046f, asfloat(v44), asfloat(v57))); // 0a8ec
        if (ex) v58 = asuint(fmad(0.90773046f, asfloat(v54), asfloat(v58))); // 0a8f4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v66)), 0.0f); v61 = asuint(t.x); } // 0a8fc
        if (ex) v59 = asuint(fmad(0.9238793f, asfloat(v52), asfloat(v59))); // 0a908
        if (ex) v44 = v37; // 0a910
        if (ex) v43 = asuint(fmad(0.3826839f, asfloat(v43), fneg(asfloat(v53)))); // 0a914
        if (ex) v52 = v39; // 0a920
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v58)), 0.0f); v53 = asuint(t.x); } // 0a924
        if (ex) v54 = v36; // 0a930
        if (ex) v44 = asuint(fmad(1.0952f, asfloat(v59), asfloat(v44))); // 0a934
        if (ex) v57 = v36; // 0a93c
        if (ex) v52 = asuint(fmad(1.0952f, asfloat(v43), asfloat(v52))); // 0a940
        if (ex) v58 = v36; // 0a948
        if (ex) v59 = v36; // 0a94c
        if (ex) v64 = v36; // 0a950
        if (ex) v49 = asuint(mul_legacy(0.00032552084f, asfloat(v49))); // 0a954
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v52)), 0.0f); v43 = asuint(t.x); } // 0a95c
        if (ex) v44 = asuint(fmul(fmad(asfloat(v42), 0.5f, 0.5f), 2.0f)); // 0a968
        if (ex) v52 = v36; // 0a970
        if (ex) v49 = m8 ? 0x3a800000u : v49; // 0a974
        if (ex) v44 = asuint(mul_legacy(asfloat(v45), asfloat(v44))); // 0a980
        if (ex) v44 = asuint(mul_legacy(asfloat(v44), asfloat(v38))); // 0a984
        if (ex) v52 = asuint(fmad(-0.081189886f, asfloat(v44), asfloat(v52))); // 0a988
        if (ex) v54 = asuint(fmad(-0.17469282f, asfloat(v44), asfloat(v54))); // 0a990
        if (ex) v57 = asuint(fmad(-0.28937906f, asfloat(v44), asfloat(v57))); // 0a998
        if (ex) v58 = asuint(fmad(-0.421875f, asfloat(v44), asfloat(v58))); // 0a9a0
        if (ex) v59 = asuint(fmad(-0.5700449f, asfloat(v44), asfloat(v59))); // 0a9a8
        if (ex) v64 = asuint(fmad(-1.0952f, asfloat(v44), asfloat(v64))); // 0a9b0
        m12 = ex && (asfloat(v52) > asfloat(v50)); // 0a9bc
        if (ex) v52 = v36; // 0a9c4
        vcc = ex && (asfloat(v54) > asfloat(v51)); // 0a9cc
        if (ex) v54 = m12 ? 0x3f6b3724u : 0x0u; // 0a9d0
        if (ex) v52 = asuint(fmad(-0.7323776f, asfloat(v44), asfloat(v52))); // 0a9dc
        if (ex) v62 = vcc ? 0x3f534755u : 0x0u; // 0a9e4
        if (ex) v50 = asuint(mul_legacy(asfloat(v54), asfloat(v50))); // 0a9f0
        if (ex) v50 = asuint(fmad(asfloat(v62), asfloat(v51), asfloat(v50))); // 0a9f4
        m14 = ex && (asfloat(v57) > asfloat(v55)); // 0a9fc
        if (ex) v57 = v36; // 0aa04
        if (ex) v63 = m14 ? 0x3f35eb41u : 0x0u; // 0aa08
        if (ex) v57 = asuint(fmad(-0.90773046f, asfloat(v44), asfloat(v57))); // 0aa14
        if (ex) v50 = asuint(fmad(asfloat(v63), asfloat(v55), asfloat(v50))); // 0aa1c
        m10 = ex && (asfloat(v58) > asfloat(v56)); // 0aa24
        if (ex) v58 = asuint(fadd(asfloat(v62), asfloat(v54))); // 0aa2c
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v63))); // 0aa30
        m16 = ex && (asfloat(v59) > asfloat(v60)); // 0aa38
        if (ex) v59 = m10 ? 0x3f140000u : 0x0u; // 0aa40
        m18 = ex && (asfloat(v52) > asfloat(v61)); // 0aa50
        if (ex) v52 = m16 ? 0x3edc2314u : 0x0u; // 0aa58
        if (ex) v54 = asuint(fadd(asfloat(v58), asfloat(v59))); // 0aa64
        if (ex) v50 = asuint(fmad(asfloat(v59), asfloat(v56), asfloat(v50))); // 0aa68
        m20 = ex && (asfloat(v57) > asfloat(v53)); // 0aa70
        if (ex) v44 = m18 ? 0x3e8905ceu : 0x0u; // 0aa78
        if (ex) v51 = asuint(fadd(asfloat(v54), asfloat(v52))); // 0aa84
        if (ex) v50 = asuint(fmad(asfloat(v52), asfloat(v60), asfloat(v50))); // 0aa88
        if (ex) v54 = m20 ? 0x3dbcf7d0u : 0x0u; // 0aa8c
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v44))); // 0aa98
        m22 = ex && (asfloat(v64) > asfloat(v43)); // 0aaa0
        if (ex) v50 = asuint(fmad(asfloat(v44), asfloat(v61), asfloat(v50))); // 0aaa8
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v54))); // 0aaac
        if (ex) v55 = m22 ? 0xbdc2f830u : 0x0u; // 0aab0
        if (ex) v50 = asuint(fmad(asfloat(v54), asfloat(v53), asfloat(v50))); // 0aabc
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v55))); // 0aac0
        if (ex) v50 = asuint(fmad(asfloat(v55), asfloat(v43), asfloat(v50))); // 0aac4
        if (ex) v44 = asuint(vmax(1e-05f, asfloat(v51))); // 0aac8
        m24 = ex && ((0.0f < asfloat(v51)) || (0.0f > asfloat(v51))); // 0aad0
        if (ex) v44 = asuint(rcp_(asfloat(v44))); // 0aad8
        if (ex) v43 = asuint(fmad(asfloat(v44), fneg(asfloat(v50)), asfloat(v36))); // 0aadc
        if (ex) v44 = asuint(rcp_(asfloat(v45))); // 0aae4
        if (ex) v43 = asuint(mul_legacy(asfloat(v43), asfloat(v46))); // 0aae8
        if (ex) v43 = m24 ? v43 : 0x0u; // 0aaec
        if (ex) v43 = asuint(saturate(mul_legacy(asfloat(v43), asfloat(v44)))); // 0aaf4
        if (ex) v43 = asuint(vmax(0.03125f, asfloat(v43))); // 0aafc
        if (ex) v44 = asuint(mul_legacy(asfloat(v43), asfloat(v43))); // 0ab04
        if (ex) v43 = asuint(saturate(mul_legacy(3.0f, asfloat(v43)))); // 0ab08
        if (ex) v50 = asuint(vmin(0.0065917973f, asfloat(v44))); // 0ab14
        if (ex) v51 = asuint(vmin(0.030517584f, asfloat(v44))); // 0ab1c
        if (ex) v52 = asuint(vmin(0.08374024f, asfloat(v44))); // 0ab24
        if (ex) v53 = asuint(vmin(0.17797852f, asfloat(v44))); // 0ab2c
        if (ex) v43 = asuint(mul_legacy(asfloat(v43), asfloat(v42))); // 0ab34
        if (ex) v50 = asuint(saturate(fadd(-0.0009765625f, asfloat(v50)))); // 0ab38
        if (ex) v51 = asuint(saturate(fadd(-0.0065917973f, asfloat(v51)))); // 0ab44
        if (ex) v52 = asuint(saturate(fadd(-0.030517584f, asfloat(v52)))); // 0ab50
        if (ex) v53 = asuint(saturate(fadd(-0.08374024f, asfloat(v53)))); // 0ab5c
        if (ex) v50 = m12 ? 0x0u : v50; // 0ab68
        if (ex) v51 = vcc ? 0x0u : v51; // 0ab70
        if (ex) v52 = m14 ? 0x0u : v52; // 0ab78
        if (ex) v53 = m10 ? 0x0u : v53; // 0ab80
        if (ex) v49 = asuint(fadd(asfloat(v50), asfloat(v49))); // 0ab88
        if (ex) v50 = asuint(vmin(0.32495117f, asfloat(v44))); // 0ab8c
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 0ab94
        if (ex) v51 = asuint(vmin(0.53637695f, asfloat(v44))); // 0ab98
        if (ex) v50 = asuint(saturate(fadd(-0.17797852f, asfloat(v50)))); // 0aba0
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 0abac
        if (ex) v52 = asuint(vmin(0.8239746f, asfloat(v44))); // 0abb0
        if (ex) v51 = asuint(saturate(fadd(-0.32495117f, asfloat(v51)))); // 0abb8
        if (ex) v50 = m16 ? 0x0u : v50; // 0abc4
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v53))); // 0abcc
        if (ex) v52 = asuint(saturate(fadd(-0.53637695f, asfloat(v52)))); // 0abd0
        if (ex) v53 = asuint(vmin(1.1994629f, asfloat(v44))); // 0abdc
        if (ex) v51 = m18 ? 0x0u : v51; // 0abe4
        if (ex) v44 = asuint(rcp_(asfloat(v44))); // 0abec
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v50))); // 0abf0
        if (ex) v52 = m20 ? 0x0u : v52; // 0abf4
        if (ex) v50 = asuint(saturate(fadd(-0.8239746f, asfloat(v53)))); // 0abfc
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 0ac08
        if (ex) v50 = m22 ? 0x0u : v50; // 0ac0c
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 0ac14
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v50))); // 0ac18
        if (ex) v44 = asuint(mul_legacy(asfloat(v49), asfloat(v44))); // 0ac1c
        if (ex) v47 = asuint(mul_legacy(asfloat(v44), asfloat(v47))); // 0ac20
        if (ex) v44 = m8 ? v47 : v44; // 0ac24
        if (ex) v50 = asuint(mul_legacy(asfloat(v44), asfloat(v44))); // 0ac2c
        if (ex) v44 = asuint(fmad(asfloat(v44), -2.0f, 3.0f)); // 0ac30
        if (ex) v44 = asuint(fmad(asfloat(v50), asfloat(v44), fneg(asfloat(v50)))); // 0ac3c
        if (ex) v50 = asuint(fmad(asfloat(v43), asfloat(v44), asfloat(v50))); // 0ac44
    }
    live = live || j_0ac48; j_0ac48 = false; // 0ac48
    if (live) {
        ex = m30; // 0ac48
        if (ex) v47 = v50; // 0ac4c
    }
    live = live || j_0ac50; j_0ac50 = false; // 0ac50
    if (live) {
        ex = m28; // 0ac50
    }
    // ---- exchange first 2: v_readfirstlane at 0ac54 (the test that all lanes' v47 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[2u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v47;
    GroupMemoryBarrierWithGroupSync();
    uint xf_2 = xval[(gi & ~63u) + min(xfirst[2u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s10 = xf_2; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 2) // 0ac54
        if (ex) v43 = v47; // 0ac58
        vcc = ex && (asfloat(s10) == asfloat(v47)); // 0ac5c
        m10 = vcc != ex; scc = m10; // 0ac60
    }
    // ---- exchange count 4: s_bcnt1 of s[10:11] at 0ac64. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m10) InterlockedAdd(xcount[4u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_4 = xcount[4u * 2u + (gi >> 6u)];
    if (live) {
        s10 = xc_4; scc = s10 != 0u; // s_bcnt1 over the console wave: exchange count 4 // 0ac64
        j_0b380 = j_0b380 || (!scc); live = !(!scc); // 0ac68
    }
    if (live) {
        if (ex) v41 = 0x1u ^ v41; // 0ac74
        if (ex) v43 = 0x0u; // 0ac78
        vcc = ex && m40; scc = vcc; // 0ac7c
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v41, v35, v43), 0)); v35 = asuint(t.x); } // 0ac84
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v67))); // 0ac94
        if (ex) v35 = asuint(fract_(asfloat(v35))); // 0ac98
        if (ex) v41 = asuint(trunc_(asfloat(v35))); // 0ac9c
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v41))); // 0aca0
        if (ex) v41 = asuint(sin_turns(asfloat(v35))); // 0aca4
        if (ex) v44 = asuint(cos_turns(asfloat(v35))); // 0aca8
        j_0ad28 = j_0ad28 || (!vcc); live = !(!vcc); // 0acac
    }
    if (live) {
        if (ex) v35 = 0xffffffffu; // 0acb0
        m10 = m26 != true; scc = m10; // 0acb4
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 0acb8
        j_0ad18 = j_0ad18 || (!ex); live = !(!ex); // 0acbc
    }
    if (live) {
        s20 = 0x92u; // 0acc8
        s21 = 0xc00000u; // 0accc
        s22 = 0x14000000u; // 0acd4
        s23 = 0x0u; // 0acd8
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v39)), 0.0f); v48 = asuint(t.x); v49 = asuint(t.y); } // 0ace0
        if (ex) v35 = asuint(fsub(asfloat(v36), asfloat(v48))); // 0acf0
        if (ex) v40 = asuint(fmad(0.5f, asfloat(v40), asfloat(v49))); // 0acf4
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v46))); // 0acfc
        vcc = ex && (asfloat(v36) > asfloat(v40)); // 0ad00
        m10 = ex && (!(2.0f < asfloat(v35))); // 0ad04
        m10 = m10 || vcc; scc = m10; // 0ad0c
        if (ex) v35 = m10 ? 0xffffffffu : 0x0u; // 0ad10
    }
    live = live || j_0ad18; j_0ad18 = false; // 0ad18
    if (live) {
        ex = m24; // 0ad18
        vcc = ex && (0xffffffffu == v35); // 0ad1c
        if (ex) v48 = vcc ? 0x1u : 0x0u; // 0ad20
    }
    live = live || j_0ad28; j_0ad28 = false; // 0ad28
    if (live) {
        if (ex) v35 = asuint(mul_legacy(asfloat(s51), 0.5f)); // 0ad30
        if (ex) v40 = asuint(fadd(asfloat(s50), asfloat(s50))); // 0ad38
        if (ex) v50 = asuint(mul_legacy(-0.125f, asfloat(s51))); // 0ad40
        if (ex) v51 = asuint(mul_legacy(asfloat(s50), 0.5f)); // 0ad4c
        if (ex) v43 = asuint(fmad(asfloat(v68), asfloat(v41), asfloat(v39))); // 0ad54
        if (ex) v35 = asuint(fmad(asfloat(v35), asfloat(v44), asfloat(v39))); // 0ad5c
        if (ex) v40 = asuint(fmad(asfloat(v40), asfloat(v41), asfloat(v37))); // 0ad64
        if (ex) v49 = asuint(fmad(asfloat(v44), fneg(asfloat(s50)), asfloat(v37))); // 0ad6c
        s23 = 0x0u; // 0ad74
        s22 = 0x18500000u; // 0ad78
        s21 = 0xc00000u; // 0ad80
        s20 = 0x3092u; // 0ad88
        if (ex) v51 = asuint(fmad(asfloat(v51), asfloat(v41), asfloat(v37))); // 0ad8c
        if (ex) v50 = asuint(fmad(asfloat(v50), asfloat(v44), asfloat(v39))); // 0ad94
        m26 = ex; // 0ad9c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v49), asfloat(v43)), asfloat(v36)), 0.0f, 0.0f, 0.0f); v43 = asuint(t.x); } // 0ada4
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v40), asfloat(v35)), asfloat(v36)), 0.0f, 0.0f, 0.0f); v35 = asuint(t.x); } // 0adb0
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v51), asfloat(v50)), asfloat(v36)), 0.0f, 0.0f, 0.0f); v40 = asuint(t.x); } // 0adbc
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v43))); // 0adcc
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v40))); // 0add4
        if (ex) v43 = asuint(mul_legacy(0.33333334f, asfloat(v35))); // 0add8
        ex = ex && (0x0u == v48); // 0ade0
        j_0b37c = j_0b37c || (!ex); live = !(!ex); // 0ade4
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v43)); // 0ade8
        if (ex) v40 = 0x0u; // 0adf0
        m10 = m8 != true; scc = m10; // 0adf4
        m10 = m10 || vcc; scc = m10; // 0adf8
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 0adfc
        j_0b374 = j_0b374 || (!ex); live = !(!ex); // 0ae00
    }
    if (live) {
        if (ex) v40 = asuint(mul_legacy(asfloat(v41), asfloat(v45))); // 0ae04
        if (ex) v41 = asuint(mul_legacy(asfloat(v44), asfloat(v45))); // 0ae08
        if (ex) v44 = v37; // 0ae14
        if (ex) v48 = v39; // 0ae18
        if (ex) v49 = asuint(mul_legacy(asfloat(s50), asfloat(v40))); // 0ae1c
        if (ex) v40 = asuint(mul_legacy(asfloat(v40), asfloat(v68))); // 0ae20
        if (ex) v50 = asuint(mul_legacy(asfloat(s50), asfloat(v41))); // 0ae24
        if (ex) v41 = asuint(mul_legacy(asfloat(v41), asfloat(v68))); // 0ae28
        s20 = 0x92u; // 0ae2c
        if (ex) v51 = asuint(mul_legacy(0.9238795f, asfloat(v49))); // 0ae30
        if (ex) v52 = asuint(mul_legacy(0.38268343f, asfloat(v40))); // 0ae38
        if (ex) v53 = asuint(mul_legacy(0.9238795f, asfloat(v50))); // 0ae40
        if (ex) v54 = asuint(mul_legacy(0.9238795f, asfloat(v40))); // 0ae48
        if (ex) v55 = asuint(mul_legacy(0.92387974f, asfloat(v50))); // 0ae50
        if (ex) v51 = asuint(fmad(0.38268343f, asfloat(v50), fneg(asfloat(v51)))); // 0ae58
        if (ex) v52 = asuint(fmad(0.9238795f, asfloat(v41), asfloat(v52))); // 0ae64
        if (ex) v53 = asuint(fmad(0.38268343f, asfloat(v49), fneg(asfloat(v53)))); // 0ae6c
        if (ex) v54 = asuint(fmad(-0.38268343f, asfloat(v41), fneg(asfloat(v54)))); // 0ae78
        s21 = 0xc00000u; // 0ae84
        if (ex) v44 = asuint(fmad(0.081189886f, asfloat(v51), asfloat(v44))); // 0ae8c
        if (ex) v51 = v37; // 0ae94
        if (ex) v48 = asuint(fmad(0.081189886f, asfloat(v52), asfloat(v48))); // 0ae98
        if (ex) v52 = v39; // 0aea0
        s22 = 0x14000000u; // 0aea4
        s23 = 0x0u; // 0aea8
        if (ex) v51 = asuint(fmad(0.17469282f, asfloat(v53), asfloat(v51))); // 0aeac
        if (ex) v53 = v55; // 0aeb4
        if (ex) v52 = asuint(fmad(0.17469282f, asfloat(v54), asfloat(v52))); // 0aeb8
        if (ex) v54 = asuint(mul_legacy(0.38268298f, asfloat(v41))); // 0aec0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v48)), 0.0f); v44 = asuint(t.x); } // 0aecc
        if (ex) v56 = asuint(mul_legacy(0.3826839f, asfloat(v50))); // 0aed8
        if (ex) v53 = asuint(fmad(0.38268298f, asfloat(v49), asfloat(v53))); // 0aee0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v52)), 0.0f); v48 = asuint(t.x); } // 0aee8
        if (ex) v52 = v37; // 0aef4
        if (ex) v51 = asuint(fmad(0.92387974f, asfloat(v40), fneg(asfloat(v54)))); // 0aef8
        if (ex) v54 = v39; // 0af04
        if (ex) v58 = asuint(mul_legacy(0.3826839f, asfloat(v40))); // 0af08
        if (ex) v59 = v39; // 0af10
        if (ex) v52 = asuint(fmad(0.28937906f, asfloat(v53), asfloat(v52))); // 0af14
        if (ex) v53 = v37; // 0af1c
        if (ex) v54 = asuint(fmad(0.28937906f, asfloat(v51), asfloat(v54))); // 0af20
        if (ex) v51 = asuint(fmad(-0.9238793f, asfloat(v49), fneg(asfloat(v56)))); // 0af28
        if (ex) v58 = asuint(fmad(0.9238793f, asfloat(v41), fneg(asfloat(v58)))); // 0af34
        if (ex) v60 = asuint(mul_legacy(0.38268384f, asfloat(v50))); // 0af40
        if (ex) v61 = v37; // 0af48
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v54)), 0.0f); v52 = asuint(t.x); } // 0af4c
        if (ex) v53 = asuint(fmad(0.421875f, asfloat(v51), asfloat(v53))); // 0af58
        if (ex) v51 = asuint(mul_legacy(0.38268384f, asfloat(v40))); // 0af60
        if (ex) v59 = asuint(fmad(0.421875f, asfloat(v58), asfloat(v59))); // 0af68
        if (ex) v54 = asuint(fmad(0.9238794f, asfloat(v49), fneg(asfloat(v60)))); // 0af70
        if (ex) v60 = asuint(mul_legacy(0.9238793f, asfloat(v40))); // 0af7c
        if (ex) v58 = asuint(mul_legacy(0.3826839f, asfloat(v49))); // 0af84
        if (ex) v51 = asuint(fmad(-0.9238794f, asfloat(v41), fneg(asfloat(v51)))); // 0af8c
        if (ex) v62 = v39; // 0af98
        if (ex) v61 = asuint(fmad(0.5700449f, asfloat(v54), asfloat(v61))); // 0af9c
        if (ex) v57 = asuint(mul_legacy(0.92387974f, asfloat(v40))); // 0afa4
        if (ex) v50 = asuint(fmad(0.9238793f, asfloat(v50), fneg(asfloat(v58)))); // 0afac
        if (ex) v58 = v37; // 0afb8
        if (ex) v62 = asuint(fmad(0.5700449f, asfloat(v51), asfloat(v62))); // 0afbc
        if (ex) v60 = asuint(fmad(0.3826839f, asfloat(v41), asfloat(v60))); // 0afc4
        if (ex) v63 = v39; // 0afcc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v53), asfloat(v59)), 0.0f); v53 = asuint(t.x); } // 0afd0
        if (ex) v58 = asuint(fmad(0.7323776f, asfloat(v50), asfloat(v58))); // 0afdc
        if (ex) v50 = asuint(fmad(-0.38268295f, asfloat(v49), fneg(asfloat(v55)))); // 0afe4
        if (ex) v54 = v37; // 0aff0
        if (ex) v51 = asuint(fmad(0.38268295f, asfloat(v41), fneg(asfloat(v57)))); // 0aff4
        if (ex) v55 = v39; // 0b000
        if (ex) v63 = asuint(fmad(0.7323776f, asfloat(v60), asfloat(v63))); // 0b004
        if (ex) v41 = asuint(mul_legacy(0.9238793f, asfloat(v41))); // 0b00c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v57 = asuint(t.x); } // 0b014
        if (ex) v56 = asuint(fmad(0.9238793f, asfloat(v49), asfloat(v56))); // 0b020
        if (ex) v54 = asuint(fmad(0.90773046f, asfloat(v50), asfloat(v54))); // 0b028
        if (ex) v55 = asuint(fmad(0.90773046f, asfloat(v51), asfloat(v55))); // 0b030
        if (ex) v40 = asuint(fmad(0.3826839f, asfloat(v40), fneg(asfloat(v41)))); // 0b038
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v63)), 0.0f); v58 = asuint(t.x); } // 0b044
        if (ex) v37 = asuint(fmad(1.0952f, asfloat(v56), asfloat(v37))); // 0b050
        if (ex) v49 = v36; // 0b058
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v54), asfloat(v55)), 0.0f); v41 = asuint(t.x); } // 0b05c
        if (ex) v39 = asuint(fmad(1.0952f, asfloat(v40), asfloat(v39))); // 0b068
        if (ex) v40 = v36; // 0b070
        if (ex) v50 = v36; // 0b074
        if (ex) v51 = v36; // 0b078
        if (ex) v56 = v36; // 0b07c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v39)), 0.0f); v37 = asuint(t.x); } // 0b080
        if (ex) v39 = asuint(fmul(fmad(asfloat(v42), 0.5f, 0.5f), 2.0f)); // 0b08c
        if (ex) v35 = asuint(mul_legacy(0.00032552084f, asfloat(v35))); // 0b094
        if (ex) v39 = asuint(mul_legacy(asfloat(v45), asfloat(v39))); // 0b09c
        if (ex) v35 = m8 ? 0x3a800000u : v35; // 0b0a0
        if (ex) v38 = asuint(mul_legacy(asfloat(v39), asfloat(v38))); // 0b0ac
        if (ex) v39 = v36; // 0b0b0
        if (ex) v40 = asuint(fmad(-0.081189886f, asfloat(v38), asfloat(v40))); // 0b0b4
        if (ex) v39 = asuint(fmad(-0.17469282f, asfloat(v38), asfloat(v39))); // 0b0bc
        if (ex) v49 = asuint(fmad(-0.28937906f, asfloat(v38), asfloat(v49))); // 0b0c4
        if (ex) v50 = asuint(fmad(-0.421875f, asfloat(v38), asfloat(v50))); // 0b0cc
        if (ex) v51 = asuint(fmad(-0.5700449f, asfloat(v38), asfloat(v51))); // 0b0d4
        if (ex) v56 = asuint(fmad(-1.0952f, asfloat(v38), asfloat(v56))); // 0b0dc
        m12 = ex && (asfloat(v40) > asfloat(v44)); // 0b0e8
        vcc = ex && (asfloat(v39) > asfloat(v48)); // 0b0f4
        if (ex) v39 = v36; // 0b0f8
        if (ex) v40 = m12 ? 0x3f6b3724u : 0x0u; // 0b0fc
        if (ex) v54 = vcc ? 0x3f534755u : 0x0u; // 0b108
        if (ex) v39 = asuint(fmad(-0.7323776f, asfloat(v38), asfloat(v39))); // 0b114
        m14 = ex && (asfloat(v49) > asfloat(v52)); // 0b120
        if (ex) v49 = v36; // 0b128
        if (ex) v55 = m14 ? 0x3f35eb41u : 0x0u; // 0b12c
        if (ex) v49 = asuint(fmad(-0.90773046f, asfloat(v38), asfloat(v49))); // 0b138
        m10 = ex && (asfloat(v50) > asfloat(v53)); // 0b144
        if (ex) v50 = asuint(fadd(asfloat(v54), asfloat(v40))); // 0b14c
        if (ex) v40 = asuint(mul_legacy(asfloat(v40), asfloat(v44))); // 0b150
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v55))); // 0b154
        if (ex) v40 = asuint(fmad(asfloat(v54), asfloat(v48), asfloat(v40))); // 0b158
        m16 = ex && (asfloat(v51) > asfloat(v57)); // 0b160
        if (ex) v51 = m10 ? 0x3f140000u : 0x0u; // 0b168
        if (ex) v40 = asuint(fmad(asfloat(v55), asfloat(v52), asfloat(v40))); // 0b174
        m18 = ex && (asfloat(v39) > asfloat(v58)); // 0b17c
        if (ex) v39 = m16 ? 0x3edc2314u : 0x0u; // 0b184
        if (ex) v44 = asuint(fadd(asfloat(v50), asfloat(v51))); // 0b190
        m20 = ex && (asfloat(v49) > asfloat(v41)); // 0b198
        if (ex) v40 = asuint(fmad(asfloat(v51), asfloat(v53), asfloat(v40))); // 0b1a0
        if (ex) v38 = m18 ? 0x3e8905ceu : 0x0u; // 0b1a4
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v39))); // 0b1b0
        if (ex) v48 = m20 ? 0x3dbcf7d0u : 0x0u; // 0b1b4
        m22 = ex && (asfloat(v56) > asfloat(v37)); // 0b1c4
        if (ex) v40 = asuint(fmad(asfloat(v39), asfloat(v57), asfloat(v40))); // 0b1cc
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v38))); // 0b1d0
        if (ex) v49 = m22 ? 0xbdc2f830u : 0x0u; // 0b1d4
        if (ex) v40 = asuint(fmad(asfloat(v38), asfloat(v58), asfloat(v40))); // 0b1e0
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v48))); // 0b1e4
        if (ex) v40 = asuint(fmad(asfloat(v48), asfloat(v41), asfloat(v40))); // 0b1e8
        if (ex) v39 = asuint(fadd(asfloat(v44), asfloat(v49))); // 0b1ec
        if (ex) v40 = asuint(fmad(asfloat(v49), asfloat(v37), asfloat(v40))); // 0b1f0
        if (ex) v37 = asuint(rcp_(asfloat(v45))); // 0b1f4
        if (ex) v38 = asuint(vmax(1e-05f, asfloat(v39))); // 0b1f8
        m24 = ex && ((0.0f < asfloat(v39)) || (0.0f > asfloat(v39))); // 0b200
        if (ex) v38 = asuint(rcp_(asfloat(v38))); // 0b208
        if (ex) v36 = asuint(fmad(fneg(asfloat(v40)), asfloat(v38), asfloat(v36))); // 0b20c
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v46))); // 0b214
        if (ex) v36 = m24 ? v36 : 0x0u; // 0b218
        if (ex) v36 = asuint(saturate(mul_legacy(asfloat(v36), asfloat(v37)))); // 0b220
        if (ex) v36 = asuint(vmax(0.03125f, asfloat(v36))); // 0b228
        if (ex) v37 = asuint(mul_legacy(asfloat(v36), asfloat(v36))); // 0b230
        if (ex) v36 = asuint(saturate(mul_legacy(3.0f, asfloat(v36)))); // 0b234
        if (ex) v38 = asuint(vmin(0.0065917973f, asfloat(v37))); // 0b240
        if (ex) v39 = asuint(vmin(0.030517584f, asfloat(v37))); // 0b248
        if (ex) v40 = asuint(vmin(0.08374024f, asfloat(v37))); // 0b250
        if (ex) v41 = asuint(vmin(0.17797852f, asfloat(v37))); // 0b258
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v42))); // 0b260
        if (ex) v38 = asuint(saturate(fadd(-0.0009765625f, asfloat(v38)))); // 0b264
        if (ex) v39 = asuint(saturate(fadd(-0.0065917973f, asfloat(v39)))); // 0b270
        if (ex) v40 = asuint(saturate(fadd(-0.030517584f, asfloat(v40)))); // 0b27c
        if (ex) v41 = asuint(saturate(fadd(-0.08374024f, asfloat(v41)))); // 0b288
        if (ex) v38 = m12 ? 0x0u : v38; // 0b294
        if (ex) v39 = vcc ? 0x0u : v39; // 0b29c
        if (ex) v40 = m14 ? 0x0u : v40; // 0b2a4
        if (ex) v41 = m10 ? 0x0u : v41; // 0b2ac
        if (ex) v35 = asuint(fadd(asfloat(v38), asfloat(v35))); // 0b2b4
        if (ex) v38 = asuint(vmin(0.32495117f, asfloat(v37))); // 0b2b8
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v39))); // 0b2c0
        if (ex) v39 = asuint(vmin(0.53637695f, asfloat(v37))); // 0b2c4
        if (ex) v38 = asuint(saturate(fadd(-0.17797852f, asfloat(v38)))); // 0b2cc
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v40))); // 0b2d8
        if (ex) v40 = asuint(vmin(0.8239746f, asfloat(v37))); // 0b2dc
        if (ex) v39 = asuint(saturate(fadd(-0.32495117f, asfloat(v39)))); // 0b2e4
        if (ex) v38 = m16 ? 0x0u : v38; // 0b2f0
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v41))); // 0b2f8
        if (ex) v40 = asuint(saturate(fadd(-0.53637695f, asfloat(v40)))); // 0b2fc
        if (ex) v41 = asuint(vmin(1.1994629f, asfloat(v37))); // 0b308
        if (ex) v39 = m18 ? 0x0u : v39; // 0b310
        if (ex) v37 = asuint(rcp_(asfloat(v37))); // 0b318
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v38))); // 0b31c
        if (ex) v40 = m20 ? 0x0u : v40; // 0b320
        if (ex) v38 = asuint(saturate(fadd(-0.8239746f, asfloat(v41)))); // 0b328
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v39))); // 0b334
        if (ex) v38 = m22 ? 0x0u : v38; // 0b338
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v40))); // 0b340
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v38))); // 0b344
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v37))); // 0b348
        if (ex) v37 = asuint(mul_legacy(asfloat(v35), asfloat(v43))); // 0b34c
        if (ex) v35 = m8 ? v37 : v35; // 0b350
        if (ex) v40 = asuint(mul_legacy(asfloat(v35), asfloat(v35))); // 0b358
        if (ex) v35 = asuint(fmad(asfloat(v35), -2.0f, 3.0f)); // 0b35c
        if (ex) v35 = asuint(fmad(asfloat(v40), asfloat(v35), fneg(asfloat(v40)))); // 0b368
        if (ex) v40 = asuint(fmad(asfloat(v36), asfloat(v35), asfloat(v40))); // 0b370
    }
    live = live || j_0b374; j_0b374 = false; // 0b374
    if (live) {
        ex = m28; // 0b374
        if (ex) v43 = v40; // 0b378
    }
    live = live || j_0b37c; j_0b37c = false; // 0b37c
    if (live) {
        ex = m26; // 0b37c
    }
    live = live || j_0b380; j_0b380 = false; // 0b380
    if (live) {
        if (ex) v36 = 0x3f800000u; // 0b380
        if (ex) v35 = 0x0u; // 0b384
        vcc = ex && m72; scc = vcc; // 0b388
        j_0b3dc = j_0b3dc || (!vcc); live = !(!vcc); // 0b38c
    }
    if (live) {
        if (ex) v12 = asuint(vmin(vmin(asfloat(v12), asfloat(v13)), asfloat(v14))); // 0b390
        if (ex) v13 = uint(int(asfloat(s71))); // 0b398
        if (ex) v12 = asuint(vmin(1.0f, asfloat(v12))); // 0b39c
        s8 = v13; // v_readfirstlane: this lane (made from scalars) // 0b3a0
        if (ex) v13 = asuint(vmin(asfloat(v12), asfloat(v34))); // 0b3a4
        scc = s8 == 0x3u; // 0b3a8
        m8 = scc ? ex : false; // 0b3ac
        if (ex) v12 = m8 ? v12 : v13; // 0b3b0
        s8 = 0x41855556u; // 0b3b8
        if (ex) v13 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -7.0f))); // 0b3c0
        if (ex) v36 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -6.0f))); // 0b3cc
        if (ex) v35 = asuint(mul_legacy(asfloat(v13), asfloat(v13))); // 0b3d8
    }
    live = live || j_0b3dc; j_0b3dc = false; // 0b3dc
    if (live) {
        if (ex) v12 = asuint(saturate(fadd(asfloat(v35), asfloat(v47)))); // 0b3dc
        if (ex) v13 = asuint(saturate(fadd(asfloat(v35), 1.0f))); // 0b3e4
        if (ex) v14 = asuint(saturate(fadd(asfloat(v35), asfloat(v43)))); // 0b3ec
        if (ex) v38 = asuint(mul_legacy(asfloat(v13), asfloat(v12))); // 0b3f4
        if (ex) v51 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 0b3f8
    }
    live = live || j_0b3fc; j_0b3fc = false; // 0b3fc
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0b3fc
        j_0b450 = j_0b450 || (!ex); live = !(!ex); // 0b400
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 0b410
        if (ex) v13 = asuint(mul_legacy(asfloat(s9), asfloat(v25))); // 0b41c
        if (ex) v13 = asuint(fmad(asfloat(s8), asfloat(v24), asfloat(v13))); // 0b420
        if (ex) v13 = asuint(fmad(asfloat(s10), asfloat(v26), asfloat(v13))); // 0b424
        if (ex) v12 = asuint(saturate(mul_legacy(5.0f, asfloat(v13)))); // 0b428
        if (ex) v13 = asuint(fadd(fmul(-2.0f, asfloat(v12)), 3.0f)); // 0b434
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v12))); // 0b43c
        if (ex) v12 = asuint(saturate(fmad(fneg(asfloat(v12)), asfloat(v13), 1.0f))); // 0b440
        if (ex) v38 = asuint(mul_legacy(asfloat(v12), asfloat(v38))); // 0b448
        if (ex) v51 = asuint(mul_legacy(asfloat(v12), asfloat(v51))); // 0b44c
    }
    live = live || j_0b450; j_0b450 = false; // 0b450
    if (live) {
        ex = m2; // 0b450
        vcc = ex && (0.0001f < asfloat(v38)); // 0b454
        m2 = ex && (0.0001f < asfloat(v51)); // 0b45c
        if (ex) v12 = asuint(mul_legacy(asfloat(v38), asfloat(v15))); // 0b468
        if (ex) v13 = asuint(mul_legacy(asfloat(v51), asfloat(v15))); // 0b46c
        vcc = vcc || m2; scc = vcc; // 0b470
        if (ex) v13 = vcc ? v13 : v51; // 0b474
        if (ex) v15 = vcc ? v12 : v38; // 0b478
        m2 = ex && (0.0001f < asfloat(v13)); // 0b47c
        vcc = ex && (0.0001f < asfloat(v15)); // 0b488
        m2 = vcc || m2; scc = m2; // 0b490
        { bool t = m2; m28 = ex; ex = ex && t; scc = ex; } // 0b494
        j_0d7dc = j_0d7dc || (!ex); live = !(!ex); // 0b498
    }
    if (live) {
        if (ex) v12 = asuint(fsub(1.0f, asfloat(v36))); // 0b49c
        vcc = ex && !m56; scc = vcc; // 0b4a0
        j_0b870 = j_0b870 || (!vcc); live = !(!vcc); // 0b4a4
    }
    if (live) {
        if (ex) v14 = m68 ? 0x0u : v12; // 0b4a8
        scc = s77 == 0x0u; // 0b4b0
        j_0b834 = j_0b834 || (!scc); live = !(!scc); // 0b4b4
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 0b4c4
        if (ex) v34 = s2 + v30; // 0b4d0
        if (ex) v35 = s3 + v5; // 0b4d4
        m2 = ex; // 0b4d8
        if (ex) v34 = asuint(float(v34)); // 0b4dc
        if (ex) v35 = asuint(float(v35)); // 0b4e0
        if (ex) v34 = asuint(mul_legacy(0.33333334f, asfloat(v34))); // 0b4e4
        if (ex) v35 = asuint(mul_legacy(0.33333334f, asfloat(v35))); // 0b4ec
        if (ex) v36 = asuint(fract_(asfloat(v34))); // 0b4f4
        vcc = ex && (asfloat(v34) >= fneg(asfloat(v34))); // 0b4f8
        if (ex) v34 = vcc ? asuint(asfloat(v36)) : asuint(fneg(asfloat(v36))); // 0b500
        if (ex) v36 = asuint(fract_(asfloat(v35))); // 0b508
        vcc = ex && (asfloat(v35) >= fneg(asfloat(v35))); // 0b50c
        if (ex) v34 = asuint(mul_legacy(3.0f, asfloat(v34))); // 0b514
        if (ex) v35 = vcc ? asuint(asfloat(v36)) : asuint(fneg(asfloat(v36))); // 0b51c
        if (ex) v34 = asuint(fmad(9.0f, asfloat(v35), asfloat(v34))); // 0b524
        if (ex) v34 = uint(int(asfloat(v34))); // 0b52c
        if (ex) v34 = s88 + v34; // 0b530
        if (ex) v35 = mul_hi_u32(0x38e38e39u, v34); // 0b534
        if (ex) v35 = v35 >> (0x1u & 31u); // 0b540
        if (ex) v35 = (v35 << (0x3u & 31u)) + v35; // 0b544
        if (ex) v35 = v34 - v35; // 0b54c
        if (ex) v34 = 0x3f666666u; // 0b550
        ex = ex && (0x0u != v35); // 0b558
        if (ex) v34 = (v35 << (0x2u & 31u)) + 0x1cu; // 0b55c
        if (ex) v34 = 0x1cu & v34; // 0b564
        if (ex) v34 = bfe_u32(0x18476352u, v34, 0x4u); // 0b568
        if (ex) v34 = asuint(float(v34 & 0xffu)); // 0b574
        if (ex) v34 = asuint(mul_legacy(0.1f, asfloat(v34))); // 0b578
        ex = m2; // 0b580
        if (ex) v35 = asuint(mul_legacy(0.5f, asfloat(v34))); // 0b584
        if (ex) v36 = asuint(float(v30)); // 0b588
        if (ex) v43 = v5 >> (0x1u & 31u); // 0b59c
        if (ex) v35 = asuint(trunc_(asfloat(v35))); // 0b5a0
        if (ex) v38 = v36; // 0b5a4
        if (ex) v41 = v36; // 0b5a8
        if (ex) v30 = v30 >> (0x1u & 31u); // 0b5ac
        if (ex) v34 = asuint(fmad(asfloat(v34), 0.5f, fneg(asfloat(v35)))); // 0b5b0
        if (ex) v35 = asuint(float(v5)); // 0b5b8
        if (ex) v37 = asuint(cos_turns(asfloat(v34))); // 0b5bc
        if (ex) v40 = v35; // 0b5c0
        if (ex) v39 = v35; // 0b5c4
        if (ex) v34 = asuint(sin_turns(asfloat(v34))); // 0b5c8
        if (ex) v40 = asuint(fmad(1.05f, asfloat(v37), asfloat(v40))); // 0b5cc
        if (ex) v38 = asuint(fmad(-1.05f, asfloat(v37), asfloat(v38))); // 0b5d4
        if (ex) v36 = asuint(fmad(1.05f, asfloat(v37), asfloat(v36))); // 0b5dc
        if (ex) v39 = asuint(fmad(1.05f, asfloat(v34), asfloat(v39))); // 0b5e4
        if (ex) v41 = asuint(fmad(1.05f, asfloat(v34), asfloat(v41))); // 0b5ec
        if (ex) v35 = asuint(fmad(-1.05f, asfloat(v34), asfloat(v35))); // 0b5f4
        if (ex) v34 = uint(asfloat(v38)); // 0b5fc
        if (ex) v38 = uint(asfloat(v40)); // 0b600
        if (ex) v37 = uint(asfloat(v39)); // 0b604
        if (ex) v39 = uint(asfloat(v41)); // 0b608
        if (ex) v36 = uint(asfloat(v36)); // 0b60c
        if (ex) v35 = uint(asfloat(v35)); // 0b610
        if (ex) v38 = v38 >> (0x1u & 31u); // 0b614
        if (ex) v37 = v37 >> (0x1u & 31u); // 0b618
        if (ex) v39 = v39 >> (0x1u & 31u); // 0b61c
        if (ex) v34 = v34 >> (0x1u & 31u); // 0b620
        if (ex) v35 = v35 >> (0x1u & 31u); // 0b624
        if (ex) v36 = v36 >> (0x1u & 31u); // 0b628
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v34, v37), 0)); v40 = asuint(t.x); } // 0b630
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v39, v38), 0)); v41 = asuint(t.x); } // 0b63c
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v36, v35), 0)); v42 = asuint(t.x); } // 0b648
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v39, v38), 0)); v38 = asuint(t.x); } // 0b654
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v34, v35), 0)); v39 = asuint(t.x); } // 0b660
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v37), 0)); v37 = asuint(t.x); } // 0b66c
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v36, v35), 0)); v36 = asuint(t.x); } // 0b678
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v35), 0)); v34 = asuint(t.x); } // 0b684
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v43), 0)); v30 = asuint(t.x); } // 0b690
        if (ex) v40 = asuint(rcp_(abs(asfloat(v40)))); // 0b6a0
        if (ex) v35 = asuint(rcp_(abs(asfloat(v41)))); // 0b6ac
        if (ex) v43 = bfe_u32(v37, 0xdu, 0x1u); // 0b6b8
        if (ex) v44 = bfe_u32(v36, 0xdu, 0x1u); // 0b6c4
        if (ex) v36 = asuint(float(v36 & 0xffu)); // 0b6cc
        if (ex) v45 = bfe_u32(v34, 0xdu, 0x1u); // 0b6d4
        if (ex) v41 = asuint(rcp_(abs(asfloat(v42)))); // 0b6dc
        if (ex) v40 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v40), 1.0f)); // 0b6e4
        if (ex) v42 = asuint(float(v38 & 0xffu)); // 0b6ec
        if (ex) v38 = bfe_u32(v38, 0xdu, 0x1u); // 0b6f0
        if (ex) v43 = asuint(float(v43 & 0xffu)); // 0b6f8
        if (ex) v35 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v35), 1.0f)); // 0b6fc
        if (ex) v39 = asuint(rcp_(abs(asfloat(v39)))); // 0b704
        m8 = ex && (0.075f > abs(asfloat(v40))); // 0b70c
        if (ex) v38 = asuint(float(v38 & 0xffu)); // 0b718
        if (ex) v40 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v41), 1.0f)); // 0b71c
        m2 = ex && (0.075f > abs(asfloat(v35))); // 0b724
        if (ex) v35 = asuint(float(v37 & 0xffu)); // 0b730
        if (ex) v37 = asuint(mul_legacy(0.003921569f, asfloat(v42))); // 0b734
        if (ex) v41 = m8 ? 0x3f800000u : 0x0u; // 0b73c
        if (ex) v38 = asuint(fadd(asfloat(v43), asfloat(v38))); // 0b744
        if (ex) v42 = m2 ? 0x3f800000u : 0x0u; // 0b748
        m2 = ex && (0.075f > abs(asfloat(v40))); // 0b750
        if (ex) v33 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v39), 1.0f)); // 0b75c
        if (ex) v35 = asuint(mul_legacy(0.003921569f, asfloat(v35))); // 0b764
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v37))); // 0b76c
        if (ex) v39 = asuint(fadd(asfloat(v41), asfloat(v42))); // 0b770
        if (ex) v40 = m2 ? 0x3f800000u : 0x0u; // 0b774
        m2 = ex && (0.075f > abs(asfloat(v33))); // 0b77c
        if (ex) v43 = asuint(float(v44 & 0xffu)); // 0b788
        if (ex) v33 = asuint(float(v34 & 0xffu)); // 0b78c
        if (ex) v34 = asuint(mul_legacy(0.003921569f, asfloat(v36))); // 0b790
        if (ex) v36 = asuint(mul_legacy(asfloat(v37), asfloat(v42))); // 0b798
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v35))); // 0b79c
        if (ex) v37 = m2 ? 0x3f800000u : 0x0u; // 0b7a0
        if (ex) v39 = asuint(fadd(asfloat(v39), asfloat(v40))); // 0b7a8
        if (ex) v42 = v30 >> (0xdu & 31u); // 0b7b0
        if (ex) v44 = asuint(float(v45 & 0xffu)); // 0b7b4
        if (ex) v38 = asuint(fadd(asfloat(v38), asfloat(v43))); // 0b7b8
        if (ex) v30 = asuint(float(v30 & 0xffu)); // 0b7bc
        if (ex) v33 = asuint(mul_legacy(0.003921569f, asfloat(v33))); // 0b7c0
        if (ex) v36 = asuint(fmad(asfloat(v35), asfloat(v41), asfloat(v36))); // 0b7c8
        if (ex) v35 = asuint(fadd(asfloat(v39), asfloat(v37))); // 0b7cc
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v34))); // 0b7d0
        if (ex) v39 = 0x1u & v42; // 0b7d4
        if (ex) v38 = asuint(fadd(asfloat(v38), asfloat(v44))); // 0b7d8
        if (ex) v30 = asuint(mul_legacy(0.003921569f, asfloat(v30))); // 0b7dc
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v33))); // 0b7e4
        if (ex) v36 = asuint(fmad(asfloat(v34), asfloat(v40), asfloat(v36))); // 0b7e8
        if (ex) v41 = asuint(rcp_(asfloat(v35))); // 0b7ec
        vcc = ex && (0x1u == v39); // 0b7f0
        m2 = ex && (0.0f < asfloat(v38)); // 0b7f4
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v30))); // 0b7fc
        if (ex) v36 = asuint(fmad(asfloat(v33), asfloat(v37), asfloat(v36))); // 0b800
        vcc = vcc || m2; scc = vcc; // 0b804
        m2 = ex && (0.0f == asfloat(v35)); // 0b808
        if (ex) v30 = vcc ? 0x0u : v30; // 0b810
        if (ex) v33 = asuint(mul_legacy(asfloat(v36), asfloat(v41))); // 0b818
        if (ex) v30 = m2 ? v30 : v33; // 0b81c
        if (ex) v14 = asuint(saturate(fadd(asfloat(v30), asfloat(v14)))); // 0b824
        if (ex) v14 = vcc ? v30 : v14; // 0b82c
        j_0b868 = j_0b868 || (true); live = !(true); // 0b830
    }
    live = live || j_0b834; j_0b834 = false; // 0b834
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v5), 0)); v30 = asuint(t.x); } // 0b840
        if (ex) v30 = asuint(float(v30 & 0xffu)); // 0b850
        if (ex) v30 = asuint(mul_legacy(0.003921569f, asfloat(v30))); // 0b854
        if (ex) v14 = asuint(saturate(fmad(asfloat(v30), asfloat(v30), asfloat(v14)))); // 0b85c
    }
    live = live || j_0b868; j_0b868 = false; // 0b868
    if (live) {
        if (ex) v15 = asuint(mul_legacy(asfloat(v14), asfloat(v15))); // 0b868
        if (ex) v13 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 0b86c
    }
    live = live || j_0b870; j_0b870 = false; // 0b870
    if (live) {
        vcc = ex && (0.0001f < asfloat(v15)); // 0b870
        m2 = ex && (0.0001f < asfloat(v13)); // 0b878
        m2 = vcc || m2; scc = m2; // 0b884
        { bool t = m2; m30 = ex; ex = ex && t; scc = ex; } // 0b888
        j_0d7dc = j_0d7dc || (!ex); live = !(!ex); // 0b88c
    }
    if (live) {
        if (ex) v14 = v27 >> (0x3u & 31u); // 0b8a0
        if (ex) v30 = 0x3u & v27; // 0b8a4
        if (ex) v13 = asuint(saturate(fadd(fmul(asfloat(v12), -2.0f), 1.0f))); // 0b8a8
        if (ex) v12 = asuint(mul_legacy(asfloat(v24), asfloat(v18))); // 0b8b0
        if (ex) v14 = 0x1u & v14; // 0b8b4
        vcc = ex && (0x1u == v30); // 0b8b8
        m2 = ex && (0.0f == asfloat(v13)); // 0b8bc
        if (ex) v30 = asuint(mul_legacy(asfloat(v26), asfloat(v18))); // 0b8c4
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0b8cc
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 0b8d4
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 0b8dc
        m8 = ex && (0x1u == v14); // 0b8e8
        if (ex) v14 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 0b8f0
        m10 = vcc || m8; scc = m10; // 0b8f4
        vcc = m10 && m2; scc = vcc; // 0b8f8
        if (ex) v21 = asuint(fmad(asfloat(s19), asfloat(v12), asfloat(v21))); // 0b900
        if (ex) v19 = asuint(fmad(asfloat(s19), asfloat(v14), asfloat(v19))); // 0b904
        if (ex) v20 = asuint(fmad(asfloat(s19), asfloat(v30), asfloat(v20))); // 0b908
        scc = s20 != 0x0u; // 0b90c
        m32 = scc ? ex : false; // 0b910
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0b914
        j_0b938 = j_0b938 || (!ex); live = !(!ex); // 0b918
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 0b928
        if (ex) v12 = s15; // 0b934
    }
    live = live || j_0b938; j_0b938 = false; // 0b938
    if (live) {
        ex = m10 && !ex; scc = ex; // 0b938
        j_0b960 = j_0b960 || (!ex); live = !(!ex); // 0b93c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 0b94c
        if (ex) v12 = asuint(fmad(asfloat(s15), asfloat(v13), asfloat(s17))); // 0b958
    }
    live = live || j_0b960; j_0b960 = false; // 0b960
    if (live) {
        ex = m10; // 0b960
        if (ex) v33 = s16; // 0b964
        if (ex) v14 = s18; // 0b968
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0b96c
        j_0b990 = j_0b990 || (!ex); live = !(!ex); // 0b970
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 0b980
        if (ex) v14 = s15; // 0b98c
    }
    live = live || j_0b990; j_0b990 = false; // 0b990
    if (live) {
        ex = m10 && !ex; scc = ex; // 0b990
        j_0b9b4 = j_0b9b4 || (!ex); live = !(!ex); // 0b994
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 0b9a4
        if (ex) v14 = asuint(fmad(asfloat(s15), asfloat(v13), asfloat(v14))); // 0b9b0
    }
    live = live || j_0b9b4; j_0b9b4 = false; // 0b9b4
    if (live) {
        ex = m10; // 0b9b4
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0b9c4
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0b9cc
        j_0b9dc = j_0b9dc || (!ex); live = !(!ex); // 0b9d0
    }
    if (live) {
        if (ex) v30 = s18; // 0b9d8
    }
    live = live || j_0b9dc; j_0b9dc = false; // 0b9dc
    if (live) {
        ex = m10 && !ex; scc = ex; // 0b9dc
        j_0b9f0 = j_0b9f0 || (!ex); live = !(!ex); // 0b9e0
    }
    if (live) {
        if (ex) v30 = asuint(fmad(asfloat(s17), asfloat(v13), asfloat(s16))); // 0b9e8
    }
    live = live || j_0b9f0; j_0b9f0 = false; // 0b9f0
    if (live) {
        ex = m10; // 0b9f0
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0b9f4
        j_0ba1c = j_0ba1c || (!ex); live = !(!ex); // 0b9f8
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 0ba0c
        if (ex) v34 = s15; // 0ba18
    }
    live = live || j_0ba1c; j_0ba1c = false; // 0ba1c
    if (live) {
        ex = m10 && !ex; scc = ex; // 0ba1c
        j_0ba48 = j_0ba48 || (!ex); live = !(!ex); // 0ba20
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 0ba34
        if (ex) v34 = asuint(fmad(asfloat(s15), asfloat(v13), asfloat(v33))); // 0ba40
    }
    live = live || j_0ba48; j_0ba48 = false; // 0ba48
    if (live) {
        ex = m10; // 0ba48
        m10 = m2 != true; scc = m10; // 0ba4c
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 0ba50
        j_0bab8 = j_0bab8 || (!ex); live = !(!ex); // 0ba54
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0ba64
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 0ba6c
        if (ex) v33 = asuint(fsub(asfloat(s17), asfloat(s16))); // 0ba78
        if (ex) v35 = asuint(fsub(asfloat(v18), asfloat(s16))); // 0ba80
        if (ex) v36 = asuint(fsub(asfloat(s18), asfloat(v30))); // 0ba84
        if (ex) v37 = asuint(fsub(asfloat(s19), asfloat(v34))); // 0ba88
        if (ex) v38 = asuint(fsub(asfloat(s15), asfloat(v14))); // 0ba8c
        if (ex) v33 = asuint(rcp_(asfloat(v33))); // 0ba90
        if (ex) v33 = asuint(saturate(mul_legacy(asfloat(v35), asfloat(v33)))); // 0ba94
        if (ex) v35 = asuint(mul_legacy(asfloat(v33), asfloat(v33))); // 0ba9c
        if (ex) v33 = asuint(fadd(fmul(-2.0f, asfloat(v33)), 3.0f)); // 0baa0
        if (ex) v33 = asuint(mul_legacy(asfloat(v35), asfloat(v33))); // 0baa8
        if (ex) v14 = asuint(fmad(asfloat(v38), asfloat(v33), asfloat(v14))); // 0baac
        if (ex) v34 = asuint(fmad(asfloat(v37), asfloat(v33), asfloat(v34))); // 0bab0
        if (ex) v30 = asuint(fmad(asfloat(v33), asfloat(v36), asfloat(v30))); // 0bab4
    }
    live = live || j_0bab8; j_0bab8 = false; // 0bab8
    if (live) {
        ex = m10; // 0bab8
        if (ex) v33 = 0x3f666666u; // 0babc
        m8 = m8 != true; scc = m8; // 0bac4
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0bacc
        j_0baf0 = j_0baf0 || (!ex); live = !(!ex); // 0bad0
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 0bae0
        if (ex) v33 = s8; // 0baec
    }
    live = live || j_0baf0; j_0baf0 = false; // 0baf0
    if (live) {
        ex = m16; // 0baf0
        if (ex) v27 = v27 >> (0x6u & 31u); // 0baf4
        if (ex) v27 = 0x1u & v27; // 0baf8
        m8 = ex && (0x1u == v27); // 0bafc
        m8 = m8 || vcc; scc = m8; // 0bb04
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0bb08
        j_0bb4c = j_0bb4c || (!ex); live = !(!ex); // 0bb0c
    }
    if (live) {
        if (ex) v27 = asuint(mul_legacy(asfloat(v29), asfloat(v25))); // 0bb10
        s8 = 0x3ba3d70au; // 0bb14
        if (ex) v35 = asuint(fmad(0.005f, asfloat(v32), asfloat(s8))); // 0bb1c
        if (ex) v27 = asuint(fmad(asfloat(v22), asfloat(v24), asfloat(v27))); // 0bb28
        if (ex) v27 = asuint(fmad(asfloat(v17), asfloat(v26), asfloat(v27))); // 0bb2c
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 0bb30
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 0bb34
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v35))); // 0bb3c
        if (ex) v21 = asuint(fmad(asfloat(v27), asfloat(v22), asfloat(v21))); // 0bb40
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 0bb44
        if (ex) v20 = asuint(fmad(asfloat(v27), asfloat(v17), asfloat(v20))); // 0bb48
    }
    live = live || j_0bb4c; j_0bb4c = false; // 0bb4c
    if (live) {
        ex = m16 && !ex; scc = ex; // 0bb4c
        j_0bbb4 = j_0bbb4 || (!ex); live = !(!ex); // 0bb50
    }
    if (live) {
        if (ex) v27 = 0xc20u & v28; // 0bb54
        m10 = ex && (0x5u != v31); // 0bb5c
        m8 = ex && (0x0u == v27); // 0bb64
        m0 = m0 && m8; scc = m0; // 0bb6c
        m0 = m0 && m10; scc = m0; // 0bb70
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 0bb74
        if (ex) v27 = asuint(mul_legacy(asfloat(v29), asfloat(v25))); // 0bb78
        s8 = 0x3ba3d70au; // 0bb7c
        if (ex) v28 = asuint(fmad(0.005f, asfloat(v32), asfloat(s8))); // 0bb84
        if (ex) v27 = asuint(fmad(asfloat(v22), asfloat(v24), asfloat(v27))); // 0bb90
        if (ex) v27 = asuint(fmad(asfloat(v17), asfloat(v26), asfloat(v27))); // 0bb94
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 0bb98
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 0bb9c
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v28))); // 0bba4
        if (ex) v21 = asuint(fmad(asfloat(v27), asfloat(v22), asfloat(v21))); // 0bba8
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 0bbac
        if (ex) v20 = asuint(fmad(asfloat(v27), asfloat(v17), asfloat(v20))); // 0bbb0
    }
    live = live || j_0bbb4; j_0bbb4 = false; // 0bbb4
    if (live) {
        ex = m16; // 0bbb4
        if (ex) v17 = 0x3ecccccdu; // 0bbc0
        if (ex) v17 = vcc ? v17 : 0x40200000u; // 0bbc8
        if (ex) v17 = asuint(vmax(asfloat(v18), asfloat(v17))); // 0bbd0
        if (ex) v22 = asuint(mul_legacy(asfloat(v17), asfloat(v34))); // 0bbd4
        if (ex) v17 = asuint(sqrt_(asfloat(v14))); // 0bbd8
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 0bbe0
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0bbe8
        j_0bc0c = j_0bc0c || (!ex); live = !(!ex); // 0bbec
    }
    if (live) {
        if (ex) v13 = 0x3e4ccccdu; // 0bbf0
        if (ex) v27 = s8; // 0bbfc
        if (ex) v13 = vcc ? v13 : 0x41000000u; // 0bc00
        if (ex) v13 = asuint(vmin(asfloat(v13), asfloat(v22))); // 0bc08
    }
    live = live || j_0bc0c; j_0bc0c = false; // 0bc0c
    if (live) {
        ex = m2 && !ex; scc = ex; // 0bc0c
        j_0bc50 = j_0bc50 || (!ex); live = !(!ex); // 0bc10
    }
    if (live) {
        if (ex) v14 = asuint(fmad(0.65f, asfloat(v13), 1.0f)); // 0bc14
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 0bc24
        if (ex) v27 = s0; // 0bc2c
        m0 = ex && (asfloat(v13) > asfloat(v32)); // 0bc30
        if (ex) v14 = asuint(fmad(asfloat(v22), asfloat(v14), -8.0f)); // 0bc38
        if (ex) v27 = m0 ? v27 : s8; // 0bc40
        if (ex) v13 = asuint(fmad(asfloat(v14), asfloat(v13), 8.0f)); // 0bc48
    }
    live = live || j_0bc50; j_0bc50 = false; // 0bc50
    if (live) {
        ex = m2; // 0bc50
        if (ex) v14 = asuint(mul_legacy(asfloat(s13), asfloat(v25))); // 0bc54
        if (ex) v28 = 0xfffffffdu + v31; // 0bc58
        if (ex) v22 = asuint(mul_legacy(asfloat(s12), asfloat(v13))); // 0bc5c
        if (ex) v25 = asuint(mul_legacy(asfloat(s14), asfloat(v13))); // 0bc60
        m8 = vcc != true; scc = m8; // 0bc68
        if (ex) v14 = asuint(fmad(asfloat(s12), asfloat(v24), asfloat(v14))); // 0bc6c
        m0 = ex && (0x1u < v28); // 0bc70
        if (ex) v24 = asuint(mul_legacy(asfloat(s13), asfloat(v13))); // 0bc78
        if (ex) v14 = asuint(fmad(asfloat(s14), asfloat(v26), asfloat(v14))); // 0bc7c
        m0 = m0 && m8; scc = m0; // 0bc80
        m2 = ex && (-0.0f > asfloat(v14)); // 0bc84
        if (ex) v14 = 0x3c4ccccdu; // 0bc90
        if (ex) v13 = m2 ? 0x3f800000u : 0x0u; // 0bc98
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 0bca0
        j_0bcc4 = j_0bcc4 || (!ex); live = !(!ex); // 0bca4
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 0bcb4
        if (ex) v14 = s0; // 0bcc0
    }
    live = live || j_0bcc4; j_0bcc4 = false; // 0bcc4
    if (live) {
        ex = m8; // 0bcc4
        if (ex) v22 = asuint(fsub(asfloat(v21), asfloat(v22))); // 0bce0
        if (ex) v24 = asuint(fsub(asfloat(v19), asfloat(v24))); // 0bce4
        if (ex) v36 = m32 ? 0x40000000u : 0x3f800000u; // 0bce8
        if (ex) v25 = asuint(fsub(asfloat(v20), asfloat(v25))); // 0bcf0
        if (ex) v28 = 0x40c00000u; // 0bcf4
        if (ex) v35 = v27 >> (0x2u & 31u); // 0bcfc
        if (ex) v37 = v27 >> (0x9u & 31u); // 0bd00
        if (ex) v26 = 0x3f933333u; // 0bd04
        if (ex) v29 = v4; // 0bd0c
        if (ex) v28 = vcc ? v28 : 0x42000000u; // 0bd10
        if (ex) v37 = 0x1u & v37; // 0bd18
        if (ex) v28 = asuint(rcp_(asfloat(v28))); // 0bd1c
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0bd24
        { uint2 w = cbv_at(e_1_100, 360u); s36 = view_dword(w, 0u); s37 = view_dword(w, 1u); } // 0bd2c
        { uint2 w = cbv_at(e_1_100, 376u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); } // 0bd34
        { uint2 w = cbv_at(e_1_100, 392u); s34 = view_dword(w, 0u); s35 = view_dword(w, 1u); } // 0bd3c
        if (ex) v31 = asuint(mul_legacy(asfloat(s11), asfloat(v22))); // 0bd48
        if (ex) v34 = asuint(mul_legacy(asfloat(s9), asfloat(v22))); // 0bd4c
        if (ex) v38 = asuint(mul_legacy(asfloat(s8), asfloat(v22))); // 0bd50
        { uint2 w = cbv_at(e_1_100, 408u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 0bd54
        if (ex) v40 = asuint(mul_legacy(asfloat(s37), asfloat(v21))); // 0bd5c
        if (ex) v31 = asuint(fmad(asfloat(s15), asfloat(v24), asfloat(v31))); // 0bd60
        if (ex) v34 = asuint(fmad(asfloat(s13), asfloat(v24), asfloat(v34))); // 0bd64
        if (ex) v38 = asuint(fmad(asfloat(s12), asfloat(v24), asfloat(v38))); // 0bd68
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 0bd6c
        if (ex) v22 = asuint(mul_legacy(asfloat(s10), asfloat(v22))); // 0bd74
        if (ex) v31 = asuint(fmad(asfloat(s19), asfloat(v25), asfloat(v31))); // 0bd78
        if (ex) v34 = asuint(fmad(asfloat(s17), asfloat(v25), asfloat(v34))); // 0bd7c
        if (ex) v38 = asuint(fmad(asfloat(s16), asfloat(v25), asfloat(v38))); // 0bd80
        if (ex) v40 = asuint(fmad(asfloat(s33), asfloat(v19), asfloat(v40))); // 0bd84
        if (ex) v21 = asuint(mul_legacy(asfloat(s36), asfloat(v21))); // 0bd88
        if (ex) v31 = asuint(fadd(asfloat(s23), asfloat(v31))); // 0bd8c
        if (ex) v34 = asuint(fsub(fneg(asfloat(s21)), asfloat(v34))); // 0bd90
        if (ex) v38 = asuint(fadd(asfloat(s20), asfloat(v38))); // 0bd98
        if (ex) v22 = asuint(fmad(asfloat(s14), asfloat(v24), asfloat(v22))); // 0bd9c
        if (ex) v40 = asuint(fmad(asfloat(s35), asfloat(v20), asfloat(v40))); // 0bda0
        if (ex) v39 = asuint(rcp_(asfloat(v31))); // 0bda4
        if (ex) v41 = asuint(fmul(fadd(asfloat(v34), asfloat(v31)), 0.5f)); // 0bda8
        if (ex) v38 = asuint(fmul(fadd(asfloat(v38), asfloat(v31)), 0.5f)); // 0bdb0
        if (ex) v21 = asuint(fmad(asfloat(s32), asfloat(v19), asfloat(v21))); // 0bdb8
        if (ex) v22 = asuint(fmad(asfloat(s18), asfloat(v25), asfloat(v22))); // 0bdbc
        if (ex) v24 = asuint(fadd(asfloat(s9), asfloat(v40))); // 0bdc4
        if (ex) v21 = asuint(fmad(asfloat(s34), asfloat(v20), asfloat(v21))); // 0bdc8
        if (ex) v20 = asuint(fadd(asfloat(s22), asfloat(v22))); // 0bdcc
        if (ex) v31 = asuint(fmad(asfloat(v41), asfloat(v39), fneg(asfloat(v4)))); // 0bdd0
        if (ex) v19 = asuint(fmad(asfloat(v38), asfloat(v39), fneg(asfloat(v23)))); // 0bdd8
        if (ex) v25 = asuint(rcp_(asfloat(v24))); // 0bde0
        if (ex) v24 = 0x1u & v35; // 0bde4
        if (ex) v43 = asuint(fadd(asfloat(s8), asfloat(v21))); // 0bde8
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v28))); // 0bdec
        if (ex) v34 = asuint(mul_legacy(asfloat(v19), asfloat(v28))); // 0bdf0
        if (ex) v35 = asuint(mul_legacy(asfloat(v20), asfloat(v39))); // 0bdf4
        if (ex) v22 = 0xffffffffu; // 0bdf8
        if (ex) v19 = asuint(mul_legacy(asfloat(s1), asfloat(v31))); // 0bdfc
        if (ex) v40 = asuint(mul_legacy(asfloat(s0), asfloat(v34))); // 0be00
        m0 = ex && (0x1u == v24); // 0be08
        if (ex) v20 = asuint(fmad(asfloat(v25), fneg(asfloat(v43)), asfloat(v35))); // 0be10
        if (ex) v42 = asuint(mul_legacy(asfloat(v19), asfloat(v19))); // 0be18
        if (ex) v19 = vcc ? v26 : 0x3fa00000u; // 0be1c
        if (ex) v21 = m0 ? v30 : v12; // 0be24
        if (ex) v30 = asuint(mul_legacy(asfloat(v20), asfloat(v28))); // 0be2c
        if (ex) v24 = m0 ? v33 : v17; // 0be30
        if (ex) v42 = asuint(fmad(asfloat(v40), asfloat(v40), asfloat(v42))); // 0be38
        if (ex) v33 = asuint(mul_legacy(asfloat(v43), asfloat(v25))); // 0be3c
        if (ex) v20 = asuint(mul_legacy(asfloat(v34), asfloat(v36))); // 0be40
        if (ex) v25 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0be44
        if (ex) v26 = asuint(mul_legacy(asfloat(v41), asfloat(v39))); // 0be48
        if (ex) v40 = asuint(rsq_(asfloat(v42))); // 0be4c
        if (ex) v42 = asuint(mul_legacy(asfloat(v31), asfloat(v36))); // 0be50
        if (ex) v36 = asuint(mul_legacy(asfloat(v30), asfloat(v36))); // 0be54
        m0 = ex; // 0be58
        if (ex) v23 = asuint(fmad(asfloat(v20), asfloat(v40), asfloat(v23))); // 0be5c
        if (ex) v29 = asuint(fmad(asfloat(v42), asfloat(v40), asfloat(v29))); // 0be60
        if (ex) v33 = asuint(fmad(asfloat(v36), asfloat(v40), asfloat(v33))); // 0be64
        if (ex) v20 = 0x3f800000u; // 0be68
        ex = ex && (0x1u == v37); // 0be6c
        if (ex) v20 = asuint(fsub(asfloat(v35), asfloat(v33))); // 0be70
        if (ex) v22 = asuint(fsub(asfloat(v33), asfloat(v20))); // 0be74
        if (ex) v20 = asuint(vmax(abs(asfloat(v20)), asfloat(v22))); // 0be78
        if (ex) v22 = 0x0u; // 0be80
        ex = m0; // 0be84
        if (ex) v36 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v23))); // 0be90
        if (ex) v37 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v29))); // 0be98
        if (ex) v38 = 0x20u & v27; // 0bea0
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v33))); // 0bea4
        m24 = ex; // 0beac
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 0beb4
        s1 = 0xc00000u; // 0bebc
        s2 = 0x14000000u; // 0bec4
        s3 = 0x0u; // 0bec8
        s32 = s0 << (0x5u & 31u); scc = s32 != 0u; // 0bed0
        s0 = 0x1b6u; // 0bed4
        heap38 = s32; // the heap view at that byte offset // 0bed8
        if (ex) { float4 t = heap_tex(heap38).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v36), asfloat(v37)), 0.0f); v36 = asuint(t.x); } // 0bee4
        vcc = ex && (0.0f > asfloat(v36)); // 0bef4
        if (ex) v36 = 0x7fffffffu & v36; // 0bef8
        if (ex) v37 = vcc ? v17 : v24; // 0bf00
        ex = ex && (0x0u == v38); // 0bf04
        j_0cbc0 = j_0cbc0 || (!ex); live = !(!ex); // 0bf08
    }
    if (live) {
        m26 = ex; // 0bf0c
        ex = ex && (0xffffffffu == v22); // 0bf10
        j_0bf70 = j_0bf70 || (!ex); live = !(!ex); // 0bf14
    }
    if (live) {
        if (ex) v26 = vcc ? v21 : v12; // 0bf20
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0bf28
        m2 = ex; // 0bf30
        if (ex) v25 = asuint(fadd(asfloat(s23), 1.0f)); // 0bf38
        if (ex) v38 = asuint(fsub(asfloat(v25), asfloat(v36))); // 0bf40
        if (ex) v39 = asuint(fsub(asfloat(v25), asfloat(v35))); // 0bf44
        if (ex) v25 = 0x3f800000u; // 0bf48
        if (ex) v26 = asuint(mul_legacy(asfloat(v26), asfloat(v38))); // 0bf4c
        ex = ex && (asfloat(v39) < asfloat(v26)); // 0bf50
        m0 = ex && (asfloat(v36) < asfloat(v35)); // 0bf54
        if (ex) v25 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0bf5c
        if (ex) v25 = asuint(fmad(asfloat(v25), asfloat(v37), 1.0f)); // 0bf64
        ex = m2; // 0bf6c
    }
    live = live || j_0bf70; j_0bf70 = false; // 0bf70
    if (live) {
        ex = m26 && !ex; scc = ex; // 0bf70
        if (ex) v35 = asuint(fmad(asfloat(v20), asfloat(v28), asfloat(v35))); // 0bf74
        if (ex) v25 = asuint(mul_legacy(asfloat(v20), asfloat(v28))); // 0bf78
        if (ex) v26 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0bf7c
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v37))); // 0bf80
        m0 = ex && (abs(asfloat(v26)) < asfloat(v25)); // 0bf84
        if (ex) v25 = m0 ? v35 : 0x3f800000u; // 0bf8c
        ex = m26; // 0bf94
        heap39 = s32; // the heap view at that byte offset // 0bf98
        if (ex) v26 = asuint(fadd(asfloat(v23), asfloat(v34))); // 0bfa0
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v19))); // 0bfa4
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v31))); // 0bfa8
        if (ex) v35 = asuint(mul_legacy(asfloat(v31), asfloat(v19))); // 0bfac
        s0 = 0x1b6u; // 0bfb0
        s1 = 0xc00000u; // 0bfb4
        if (ex) v23 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v26))); // 0bfbc
        s2 = 0x14000000u; // 0bfc4
        if (ex) v31 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v29))); // 0bfc8
        s3 = 0x0u; // 0bfd0
        if (ex) v36 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0bfd4
        if (ex) { float4 t = heap_tex(heap39).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v31)), 0.0f); v37 = asuint(t.x); } // 0bfdc
        if (ex) v31 = asuint(fadd(asfloat(v33), asfloat(v30))); // 0bfe8
        if (ex) v23 = asuint(mul_legacy(asfloat(v28), asfloat(v19))); // 0bfec
        m2 = ex; // 0bff0
        if (ex) v33 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v31))); // 0bff4
        m0 = ex && (0.0f > asfloat(v37)); // 0c000
        if (ex) v30 = 0x7fffffffu & v37; // 0c008
        if (ex) v28 = m0 ? v17 : v24; // 0c010
        ex = ex && (0xffffffffu == v22); // 0c018
        j_0c07c = j_0c07c || (!ex); live = !(!ex); // 0c01c
    }
    if (live) {
        if (ex) v38 = m0 ? v21 : v12; // 0c028
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c034
        m8 = ex; // 0c040
        if (ex) v37 = asuint(fadd(asfloat(s23), 1.0f)); // 0c044
        if (ex) v39 = asuint(fsub(asfloat(v37), asfloat(v30))); // 0c04c
        if (ex) v40 = asuint(fsub(asfloat(v37), asfloat(v33))); // 0c050
        if (ex) v37 = 0x3f800000u; // 0c054
        if (ex) v38 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0c058
        ex = ex && (asfloat(v40) < asfloat(v38)); // 0c05c
        m0 = ex && (asfloat(v30) < asfloat(v33)); // 0c060
        if (ex) v30 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0c068
        if (ex) v37 = asuint(fmad(asfloat(v30), asfloat(v28), 1.0f)); // 0c070
        ex = m8; // 0c078
    }
    live = live || j_0c07c; j_0c07c = false; // 0c07c
    if (live) {
        ex = m2 && !ex; scc = ex; // 0c07c
        if (ex) v33 = asuint(fmad(asfloat(v20), asfloat(v23), asfloat(v33))); // 0c080
        if (ex) v37 = asuint(mul_legacy(asfloat(v20), asfloat(v23))); // 0c084
        if (ex) v28 = asuint(fsub(1.0f, asfloat(v28))); // 0c088
        if (ex) v30 = asuint(fsub(asfloat(v33), asfloat(v30))); // 0c08c
        m0 = ex && (abs(asfloat(v30)) < asfloat(v37)); // 0c090
        if (ex) v37 = m0 ? v28 : 0x3f800000u; // 0c098
        ex = m2; // 0c0a0
        heap40 = s32; // the heap view at that byte offset // 0c0a4
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v35))); // 0c0ac
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v19))); // 0c0b0
        if (ex) v28 = asuint(fadd(asfloat(v26), asfloat(v34))); // 0c0b4
        if (ex) v33 = asuint(mul_legacy(asfloat(v34), asfloat(v19))); // 0c0b8
        s0 = 0x1b6u; // 0c0bc
        s1 = 0xc00000u; // 0c0c0
        if (ex) v30 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v29))); // 0c0c8
        s2 = 0x14000000u; // 0c0d0
        if (ex) v26 = asuint(fmad(asfloat(v33), asfloat(v32), asfloat(v28))); // 0c0d4
        s3 = 0x0u; // 0c0dc
        if (ex) { float4 t = heap_tex(heap40).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v30)), 0.0f); v34 = asuint(t.x); } // 0c0e4
        if (ex) v30 = asuint(fadd(asfloat(v31), asfloat(v36))); // 0c0f0
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v19))); // 0c0f4
        if (ex) v26 = asuint(mul_legacy(asfloat(v37), asfloat(v25))); // 0c0f8
        if (ex) v37 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0c0fc
        m2 = ex; // 0c100
        if (ex) v25 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v30))); // 0c104
        m0 = ex && (0.0f > asfloat(v34)); // 0c110
        if (ex) v31 = 0x7fffffffu & v34; // 0c118
        if (ex) v23 = m0 ? v17 : v24; // 0c120
        ex = ex && (0xffffffffu == v22); // 0c128
        j_0c18c = j_0c18c || (!ex); live = !(!ex); // 0c12c
    }
    if (live) {
        if (ex) v38 = m0 ? v21 : v12; // 0c138
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c144
        m8 = ex; // 0c150
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0c154
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v31))); // 0c15c
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v25))); // 0c160
        if (ex) v38 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0c164
        if (ex) v39 = 0x3f800000u; // 0c168
        ex = ex && (asfloat(v34) < asfloat(v38)); // 0c16c
        m0 = ex && (asfloat(v31) < asfloat(v25)); // 0c170
        if (ex) v25 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0c178
        if (ex) v39 = asuint(fmad(asfloat(v25), asfloat(v23), 1.0f)); // 0c180
        ex = m8; // 0c188
    }
    live = live || j_0c18c; j_0c18c = false; // 0c18c
    if (live) {
        ex = m2 && !ex; scc = ex; // 0c18c
        if (ex) v25 = asuint(fmad(asfloat(v20), asfloat(v37), asfloat(v25))); // 0c190
        if (ex) v34 = asuint(mul_legacy(asfloat(v20), asfloat(v37))); // 0c194
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 0c198
        if (ex) v25 = asuint(fsub(asfloat(v25), asfloat(v31))); // 0c19c
        m0 = ex && (abs(asfloat(v25)) < asfloat(v34)); // 0c1a0
        if (ex) v39 = m0 ? v23 : 0x3f800000u; // 0c1a8
        ex = m2; // 0c1b0
        heap41 = s32; // the heap view at that byte offset // 0c1b4
        if (ex) v38 = asuint(fadd(asfloat(v29), asfloat(v35))); // 0c1bc
        if (ex) v31 = asuint(fadd(asfloat(v28), asfloat(v33))); // 0c1c0
        if (ex) v34 = asuint(mul_legacy(asfloat(v33), asfloat(v19))); // 0c1c4
        if (ex) v33 = asuint(mul_legacy(asfloat(v35), asfloat(v19))); // 0c1c8
        s0 = 0x1b6u; // 0c1cc
        s1 = 0xc00000u; // 0c1d0
        s2 = 0x14000000u; // 0c1d8
        if (ex) v23 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v31))); // 0c1dc
        if (ex) v25 = asuint(fmad(asfloat(v33), asfloat(v32), asfloat(v38))); // 0c1e4
        s3 = 0x0u; // 0c1ec
        if (ex) v29 = asuint(mul_legacy(asfloat(v36), asfloat(v19))); // 0c1f0
        if (ex) { float4 t = heap_tex(heap41).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v25)), 0.0f); v28 = asuint(t.x); } // 0c1f8
        if (ex) v25 = asuint(fadd(asfloat(v30), asfloat(v36))); // 0c204
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v39))); // 0c208
        if (ex) v30 = asuint(mul_legacy(asfloat(v37), asfloat(v19))); // 0c20c
        m2 = ex; // 0c210
        if (ex) v26 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v25))); // 0c214
        m0 = ex && (0.0f > asfloat(v28)); // 0c220
        if (ex) v36 = 0x7fffffffu & v28; // 0c228
        if (ex) v28 = m0 ? v17 : v24; // 0c230
        ex = ex && (0xffffffffu == v22); // 0c238
        j_0c29c = j_0c29c || (!ex); live = !(!ex); // 0c23c
    }
    if (live) {
        if (ex) v37 = m0 ? v21 : v12; // 0c248
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c254
        m8 = ex; // 0c260
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0c264
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0c26c
        if (ex) v40 = asuint(fsub(asfloat(v35), asfloat(v26))); // 0c270
        if (ex) v35 = 0x3f800000u; // 0c274
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v39))); // 0c278
        ex = ex && (asfloat(v40) < asfloat(v37)); // 0c27c
        m0 = ex && (asfloat(v36) < asfloat(v26)); // 0c280
        if (ex) v26 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0c288
        if (ex) v35 = asuint(fmad(asfloat(v26), asfloat(v28), 1.0f)); // 0c290
        ex = m8; // 0c298
    }
    live = live || j_0c29c; j_0c29c = false; // 0c29c
    if (live) {
        ex = m2 && !ex; scc = ex; // 0c29c
        if (ex) v26 = asuint(fmad(asfloat(v20), asfloat(v30), asfloat(v26))); // 0c2a0
        if (ex) v35 = asuint(mul_legacy(asfloat(v20), asfloat(v30))); // 0c2a4
        if (ex) v28 = asuint(fsub(1.0f, asfloat(v28))); // 0c2a8
        if (ex) v26 = asuint(fsub(asfloat(v26), asfloat(v36))); // 0c2ac
        m0 = ex && (abs(asfloat(v26)) < asfloat(v35)); // 0c2b0
        if (ex) v35 = m0 ? v28 : 0x3f800000u; // 0c2b8
        ex = m2; // 0c2c0
        heap42 = s32; // the heap view at that byte offset // 0c2c4
        if (ex) v28 = asuint(mul_legacy(asfloat(v33), asfloat(v19))); // 0c2cc
        if (ex) v33 = asuint(fadd(asfloat(v38), asfloat(v33))); // 0c2d0
        if (ex) v26 = asuint(mul_legacy(asfloat(v34), asfloat(v19))); // 0c2d4
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v34))); // 0c2d8
        s3 = 0x0u; // 0c2dc
        s2 = 0x14000000u; // 0c2e0
        if (ex) v36 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v33))); // 0c2e4
        s1 = 0xc00000u; // 0c2ec
        if (ex) v34 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v31))); // 0c2f4
        s0 = 0x1b6u; // 0c2fc
        if (ex) v27 = 0x10u & v27; // 0c300
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0c304
        m26 = ex; // 0c308
        if (ex) { float4 t = heap_tex(heap42).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v36)), 0.0f); v36 = asuint(t.x); } // 0c310
        m0 = ex && (0x0u == v27); // 0c31c
        if (ex) v27 = asuint(mul_legacy(asfloat(v29), asfloat(v19))); // 0c324
        if (ex) v34 = asuint(fadd(asfloat(v25), asfloat(v29))); // 0c328
        if (ex) v29 = asuint(mul_legacy(asfloat(v23), asfloat(v35))); // 0c32c
        if (ex) v25 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v34))); // 0c330
        m2 = ex && (0.0f > asfloat(v36)); // 0c33c
        if (ex) v36 = 0x7fffffffu & v36; // 0c344
        m8 = m0 || m2; scc = m8; // 0c34c
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 0c350
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v24))); // 0c358
        if (ex) v23 = m2 ? v17 : v37; // 0c35c
        ex = ex && (0xffffffffu == v22); // 0c364
        j_0c3c8 = j_0c3c8 || (!ex); live = !(!ex); // 0c368
    }
    if (live) {
        if (ex) v37 = m2 ? v21 : v12; // 0c374
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c380
        m8 = ex; // 0c38c
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0c390
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0c398
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v25))); // 0c39c
        if (ex) v35 = 0x3f800000u; // 0c3a0
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0c3a4
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0c3a8
        m2 = ex && (asfloat(v36) < asfloat(v25)); // 0c3ac
        if (ex) v25 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0c3b4
        if (ex) v35 = asuint(fmad(asfloat(v23), asfloat(v25), 1.0f)); // 0c3bc
        ex = m8; // 0c3c4
    }
    live = live || j_0c3c8; j_0c3c8 = false; // 0c3c8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0c3c8
        if (ex) v25 = asuint(fmad(asfloat(v20), asfloat(v30), asfloat(v25))); // 0c3cc
        if (ex) v35 = asuint(mul_legacy(asfloat(v20), asfloat(v30))); // 0c3d0
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 0c3d4
        if (ex) v25 = asuint(fsub(asfloat(v25), asfloat(v36))); // 0c3d8
        m2 = ex && (abs(asfloat(v25)) < asfloat(v35)); // 0c3dc
        if (ex) v35 = m2 ? v23 : 0x3f800000u; // 0c3e4
        ex = m26; // 0c3ec
        heap43 = s32; // the heap view at that byte offset // 0c3f0
        if (ex) v25 = asuint(mul_legacy(asfloat(v28), asfloat(v19))); // 0c3f8
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v28))); // 0c3fc
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v19))); // 0c400
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v26))); // 0c404
        s19 = 0x0u; // 0c408
        s18 = 0x14000000u; // 0c40c
        if (ex) v28 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v33))); // 0c410
        s17 = 0xc00000u; // 0c418
        if (ex) v26 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v31))); // 0c420
        s16 = 0x1b6u; // 0c428
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v27))); // 0c42c
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0c430
        m26 = ex; // 0c434
        if (ex) { float4 t = heap_tex(heap43).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v28)), 0.0f); v37 = asuint(t.x); } // 0c43c
        if (ex) v26 = asuint(mul_legacy(asfloat(v27), asfloat(v19))); // 0c448
        if (ex) v36 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v34))); // 0c44c
        m2 = ex && (0.0f > asfloat(v37)); // 0c458
        m8 = m0 || m2; scc = m8; // 0c460
        if (ex) v28 = m8 ? 0x3f800000u : 0x0u; // 0c464
        if (ex) v27 = asuint(mul_legacy(asfloat(v28), asfloat(v24))); // 0c46c
        if (ex) v28 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 0c470
        if (ex) v35 = 0x7fffffffu & v37; // 0c474
        if (ex) v27 = m2 ? v17 : v27; // 0c47c
        ex = ex && (0xffffffffu == v22); // 0c484
        j_0c4e8 = j_0c4e8 || (!ex); live = !(!ex); // 0c488
    }
    if (live) {
        if (ex) v37 = m2 ? v21 : v12; // 0c494
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c4a0
        m8 = ex; // 0c4ac
        if (ex) v29 = asuint(fadd(asfloat(s23), 1.0f)); // 0c4b0
        if (ex) v38 = asuint(fsub(asfloat(v29), asfloat(v35))); // 0c4b8
        if (ex) v39 = asuint(fsub(asfloat(v29), asfloat(v36))); // 0c4bc
        if (ex) v29 = 0x3f800000u; // 0c4c0
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0c4c4
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0c4c8
        m2 = ex && (asfloat(v35) < asfloat(v36)); // 0c4cc
        if (ex) v29 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0c4d4
        if (ex) v29 = asuint(fmad(asfloat(v27), asfloat(v29), 1.0f)); // 0c4dc
        ex = m8; // 0c4e4
    }
    live = live || j_0c4e8; j_0c4e8 = false; // 0c4e8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0c4e8
        if (ex) v36 = asuint(fmad(asfloat(v20), asfloat(v30), asfloat(v36))); // 0c4ec
        if (ex) v29 = asuint(mul_legacy(asfloat(v20), asfloat(v30))); // 0c4f0
        if (ex) v27 = asuint(fsub(1.0f, asfloat(v27))); // 0c4f4
        if (ex) v35 = asuint(fsub(asfloat(v36), asfloat(v35))); // 0c4f8
        m2 = ex && (abs(asfloat(v35)) < asfloat(v29)); // 0c4fc
        if (ex) v29 = m2 ? v27 : 0x3f800000u; // 0c504
        ex = m26; // 0c50c
        heap44 = s32; // the heap view at that byte offset // 0c510
        if (ex) v27 = asuint(mul_legacy(asfloat(v25), asfloat(v19))); // 0c518
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v25))); // 0c51c
        if (ex) v25 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0c520
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v23))); // 0c524
        s19 = 0x0u; // 0c528
        s18 = 0x14000000u; // 0c52c
        if (ex) v35 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v33))); // 0c530
        s17 = 0xc00000u; // 0c538
        if (ex) v23 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v31))); // 0c540
        s16 = 0x1b6u; // 0c548
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v26))); // 0c54c
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0c550
        if (ex) v29 = asuint(mul_legacy(asfloat(v28), asfloat(v29))); // 0c554
        m26 = ex; // 0c558
        if (ex) { float4 t = heap_tex(heap44).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 0c560
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v19))); // 0c56c
        if (ex) v26 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v34))); // 0c570
        m2 = ex && (0.0f > asfloat(v35)); // 0c57c
        m8 = m0 || m2; scc = m8; // 0c584
        if (ex) v36 = m8 ? 0x3f800000u : 0x0u; // 0c588
        if (ex) v37 = asuint(mul_legacy(asfloat(v36), asfloat(v24))); // 0c590
        if (ex) v36 = 0x7fffffffu & v35; // 0c594
        if (ex) v28 = m2 ? v17 : v37; // 0c59c
        ex = ex && (0xffffffffu == v22); // 0c5a4
        j_0c608 = j_0c608 || (!ex); live = !(!ex); // 0c5a8
    }
    if (live) {
        if (ex) v37 = m2 ? v21 : v12; // 0c5b4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c5c0
        m8 = ex; // 0c5cc
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0c5d0
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0c5d8
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v26))); // 0c5dc
        if (ex) v35 = 0x3f800000u; // 0c5e0
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0c5e4
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0c5e8
        m2 = ex && (asfloat(v36) < asfloat(v26)); // 0c5ec
        if (ex) v26 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0c5f4
        if (ex) v35 = asuint(fmad(asfloat(v28), asfloat(v26), 1.0f)); // 0c5fc
        ex = m8; // 0c604
    }
    live = live || j_0c608; j_0c608 = false; // 0c608
    if (live) {
        ex = m26 && !ex; scc = ex; // 0c608
        if (ex) v26 = asuint(fmad(asfloat(v20), asfloat(v30), asfloat(v26))); // 0c60c
        if (ex) v35 = asuint(mul_legacy(asfloat(v20), asfloat(v30))); // 0c610
        if (ex) v28 = asuint(fsub(1.0f, asfloat(v28))); // 0c614
        if (ex) v26 = asuint(fsub(asfloat(v26), asfloat(v36))); // 0c618
        m2 = ex && (abs(asfloat(v26)) < asfloat(v35)); // 0c61c
        if (ex) v35 = m2 ? v28 : 0x3f800000u; // 0c624
        ex = m26; // 0c62c
        heap45 = s32; // the heap view at that byte offset // 0c630
        if (ex) v28 = asuint(mul_legacy(asfloat(v27), asfloat(v19))); // 0c638
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v27))); // 0c63c
        if (ex) v26 = asuint(mul_legacy(asfloat(v25), asfloat(v19))); // 0c640
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v25))); // 0c644
        s19 = 0x0u; // 0c648
        s18 = 0x14000000u; // 0c64c
        if (ex) v27 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v33))); // 0c650
        s17 = 0xc00000u; // 0c658
        if (ex) v25 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v31))); // 0c660
        s16 = 0x1b6u; // 0c668
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v23))); // 0c66c
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0c670
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 0c674
        m26 = ex; // 0c678
        if (ex) { float4 t = heap_tex(heap45).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v27)), 0.0f); v27 = asuint(t.x); } // 0c680
        if (ex) v25 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0c68c
        if (ex) v23 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v34))); // 0c690
        m2 = ex && (0.0f > asfloat(v27)); // 0c69c
        m8 = m0 || m2; scc = m8; // 0c6a4
        if (ex) v36 = m8 ? 0x3f800000u : 0x0u; // 0c6a8
        if (ex) v37 = asuint(mul_legacy(asfloat(v36), asfloat(v24))); // 0c6b0
        if (ex) v36 = 0x7fffffffu & v27; // 0c6b4
        if (ex) v27 = m2 ? v17 : v37; // 0c6bc
        ex = ex && (0xffffffffu == v22); // 0c6c4
        j_0c728 = j_0c728 || (!ex); live = !(!ex); // 0c6c8
    }
    if (live) {
        if (ex) v37 = m2 ? v21 : v12; // 0c6d4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c6e0
        m8 = ex; // 0c6ec
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0c6f0
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0c6f8
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v23))); // 0c6fc
        if (ex) v35 = 0x3f800000u; // 0c700
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0c704
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0c708
        m2 = ex && (asfloat(v36) < asfloat(v23)); // 0c70c
        if (ex) v23 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0c714
        if (ex) v35 = asuint(fmad(asfloat(v27), asfloat(v23), 1.0f)); // 0c71c
        ex = m8; // 0c724
    }
    live = live || j_0c728; j_0c728 = false; // 0c728
    if (live) {
        ex = m26 && !ex; scc = ex; // 0c728
        if (ex) v23 = asuint(fmad(asfloat(v20), asfloat(v30), asfloat(v23))); // 0c72c
        if (ex) v35 = asuint(mul_legacy(asfloat(v20), asfloat(v30))); // 0c730
        if (ex) v27 = asuint(fsub(1.0f, asfloat(v27))); // 0c734
        if (ex) v23 = asuint(fsub(asfloat(v23), asfloat(v36))); // 0c738
        m2 = ex && (abs(asfloat(v23)) < asfloat(v35)); // 0c73c
        if (ex) v35 = m2 ? v27 : 0x3f800000u; // 0c744
        ex = m26; // 0c74c
        heap46 = s32; // the heap view at that byte offset // 0c750
        if (ex) v27 = asuint(mul_legacy(asfloat(v28), asfloat(v19))); // 0c758
        if (ex) v28 = asuint(fadd(asfloat(v33), asfloat(v28))); // 0c75c
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v19))); // 0c760
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v26))); // 0c764
        s19 = 0x0u; // 0c768
        s18 = 0x14000000u; // 0c76c
        if (ex) v33 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v28))); // 0c770
        s17 = 0xc00000u; // 0c778
        if (ex) v26 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v31))); // 0c780
        s16 = 0x1b6u; // 0c788
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0c78c
        m26 = ex; // 0c790
        if (ex) { float4 t = heap_tex(heap46).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v33)), 0.0f); v36 = asuint(t.x); } // 0c798
        if (ex) v26 = asuint(mul_legacy(asfloat(v25), asfloat(v19))); // 0c7a4
        if (ex) v33 = asuint(fadd(asfloat(v34), asfloat(v25))); // 0c7a8
        if (ex) v25 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 0c7ac
        if (ex) v34 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v33))); // 0c7b0
        m2 = ex && (0.0f > asfloat(v36)); // 0c7bc
        if (ex) v35 = 0x7fffffffu & v36; // 0c7c4
        m8 = m0 || m2; scc = m8; // 0c7cc
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 0c7d0
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v24))); // 0c7d8
        if (ex) v29 = m2 ? v17 : v37; // 0c7dc
        ex = ex && (0xffffffffu == v22); // 0c7e4
        j_0c848 = j_0c848 || (!ex); live = !(!ex); // 0c7e8
    }
    if (live) {
        if (ex) v37 = m2 ? v21 : v12; // 0c7f4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c800
        m8 = ex; // 0c80c
        if (ex) v36 = asuint(fadd(asfloat(s23), 1.0f)); // 0c810
        if (ex) v38 = asuint(fsub(asfloat(v36), asfloat(v35))); // 0c818
        if (ex) v39 = asuint(fsub(asfloat(v36), asfloat(v34))); // 0c81c
        if (ex) v36 = 0x3f800000u; // 0c820
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0c824
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0c828
        m2 = ex && (asfloat(v35) < asfloat(v34)); // 0c82c
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0c834
        if (ex) v36 = asuint(fmad(asfloat(v29), asfloat(v34), 1.0f)); // 0c83c
        ex = m8; // 0c844
    }
    live = live || j_0c848; j_0c848 = false; // 0c848
    if (live) {
        ex = m26 && !ex; scc = ex; // 0c848
        if (ex) v34 = asuint(fmad(asfloat(v20), asfloat(v30), asfloat(v34))); // 0c84c
        if (ex) v36 = asuint(mul_legacy(asfloat(v20), asfloat(v30))); // 0c850
        if (ex) v29 = asuint(fsub(1.0f, asfloat(v29))); // 0c854
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v35))); // 0c858
        m2 = ex && (abs(asfloat(v34)) < asfloat(v36)); // 0c85c
        if (ex) v36 = m2 ? v29 : 0x3f800000u; // 0c864
        ex = m26; // 0c86c
        heap47 = s32; // the heap view at that byte offset // 0c870
        if (ex) v29 = asuint(mul_legacy(asfloat(v27), asfloat(v19))); // 0c878
        if (ex) v27 = asuint(fadd(asfloat(v28), asfloat(v27))); // 0c87c
        if (ex) v34 = asuint(fadd(asfloat(v31), asfloat(v23))); // 0c880
        if (ex) v28 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0c884
        s19 = 0x0u; // 0c888
        s18 = 0x14000000u; // 0c88c
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v27))); // 0c890
        s17 = 0xc00000u; // 0c898
        if (ex) v23 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v34))); // 0c8a0
        s16 = 0x1b6u; // 0c8a8
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v26))); // 0c8ac
        if (ex) v35 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0c8b0
        m26 = ex; // 0c8b4
        if (ex) { float4 t = heap_tex(heap47).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v31)), 0.0f); v37 = asuint(t.x); } // 0c8bc
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v19))); // 0c8c8
        if (ex) v26 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v33))); // 0c8cc
        m2 = ex && (0.0f > asfloat(v37)); // 0c8d8
        if (ex) v30 = 0x7fffffffu & v37; // 0c8e0
        m8 = m0 || m2; scc = m8; // 0c8e8
        if (ex) v31 = m8 ? 0x3f800000u : 0x0u; // 0c8ec
        if (ex) v38 = asuint(mul_legacy(asfloat(v31), asfloat(v24))); // 0c8f4
        if (ex) v31 = asuint(mul_legacy(asfloat(v25), asfloat(v36))); // 0c8f8
        if (ex) v25 = m2 ? v17 : v38; // 0c8fc
        ex = ex && (0xffffffffu == v22); // 0c904
        j_0c968 = j_0c968 || (!ex); live = !(!ex); // 0c908
    }
    if (live) {
        if (ex) v37 = m2 ? v21 : v12; // 0c914
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c920
        m8 = ex; // 0c92c
        if (ex) v36 = asuint(fadd(asfloat(s23), 1.0f)); // 0c930
        if (ex) v38 = asuint(fsub(asfloat(v36), asfloat(v30))); // 0c938
        if (ex) v39 = asuint(fsub(asfloat(v36), asfloat(v26))); // 0c93c
        if (ex) v36 = 0x3f800000u; // 0c940
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0c944
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0c948
        m2 = ex && (asfloat(v30) < asfloat(v26)); // 0c94c
        if (ex) v26 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0c954
        if (ex) v36 = asuint(fmad(asfloat(v25), asfloat(v26), 1.0f)); // 0c95c
        ex = m8; // 0c964
    }
    live = live || j_0c968; j_0c968 = false; // 0c968
    if (live) {
        ex = m26 && !ex; scc = ex; // 0c968
        if (ex) v26 = asuint(fmad(asfloat(v20), asfloat(v35), asfloat(v26))); // 0c96c
        if (ex) v36 = asuint(mul_legacy(asfloat(v20), asfloat(v35))); // 0c970
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v25))); // 0c974
        if (ex) v26 = asuint(fsub(asfloat(v26), asfloat(v30))); // 0c978
        m2 = ex && (abs(asfloat(v26)) < asfloat(v36)); // 0c97c
        if (ex) v36 = m2 ? v25 : 0x3f800000u; // 0c984
        ex = m26; // 0c98c
        heap48 = s32; // the heap view at that byte offset // 0c990
        if (ex) v26 = asuint(fadd(asfloat(v27), asfloat(v29))); // 0c998
        if (ex) v25 = asuint(mul_legacy(asfloat(v29), asfloat(v19))); // 0c99c
        if (ex) v27 = asuint(mul_legacy(asfloat(v28), asfloat(v19))); // 0c9a0
        if (ex) v29 = asuint(fadd(asfloat(v34), asfloat(v28))); // 0c9a4
        s19 = 0x0u; // 0c9a8
        s18 = 0x14000000u; // 0c9ac
        if (ex) v30 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v26))); // 0c9b0
        s17 = 0xc00000u; // 0c9b8
        if (ex) v28 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v29))); // 0c9c0
        s16 = 0x1b6u; // 0c9c8
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v36))); // 0c9cc
        m26 = ex; // 0c9d0
        if (ex) { float4 t = heap_tex(heap48).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v28), asfloat(v30)), 0.0f); v34 = asuint(t.x); } // 0c9d8
        if (ex) v28 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0c9e4
        if (ex) v30 = asuint(fadd(asfloat(v33), asfloat(v23))); // 0c9e8
        if (ex) v23 = asuint(mul_legacy(asfloat(v35), asfloat(v19))); // 0c9ec
        m2 = ex && (0.0f > asfloat(v34)); // 0c9f4
        if (ex) v35 = 0x7fffffffu & v34; // 0c9fc
        m8 = m0 || m2; scc = m8; // 0ca04
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 0ca08
        if (ex) v33 = asuint(mul_legacy(asfloat(v37), asfloat(v24))); // 0ca10
        if (ex) v37 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v30))); // 0ca14
        if (ex) v33 = m2 ? v17 : v33; // 0ca1c
        ex = ex && (0xffffffffu == v22); // 0ca24
        j_0ca88 = j_0ca88 || (!ex); live = !(!ex); // 0ca28
    }
    if (live) {
        if (ex) v36 = m2 ? v21 : v12; // 0ca34
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0ca40
        m8 = ex; // 0ca4c
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0ca50
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v35))); // 0ca58
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v37))); // 0ca5c
        if (ex) v34 = 0x3f800000u; // 0ca60
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v38))); // 0ca64
        ex = ex && (asfloat(v39) < asfloat(v36)); // 0ca68
        m2 = ex && (asfloat(v35) < asfloat(v37)); // 0ca6c
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0ca74
        if (ex) v34 = asuint(fmad(asfloat(v33), asfloat(v34), 1.0f)); // 0ca7c
        ex = m8; // 0ca84
    }
    live = live || j_0ca88; j_0ca88 = false; // 0ca88
    if (live) {
        ex = m26 && !ex; scc = ex; // 0ca88
        if (ex) v37 = asuint(fmad(asfloat(v20), asfloat(v23), asfloat(v37))); // 0ca8c
        if (ex) v34 = asuint(mul_legacy(asfloat(v20), asfloat(v23))); // 0ca90
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 0ca94
        if (ex) v35 = asuint(fsub(asfloat(v37), asfloat(v35))); // 0ca98
        m2 = ex && (abs(asfloat(v35)) < asfloat(v34)); // 0ca9c
        if (ex) v34 = m2 ? v33 : 0x3f800000u; // 0caa4
        ex = m26; // 0caac
        heap49 = s32; // the heap view at that byte offset // 0cab0
        if (ex) v32 = asuint(mul_legacy(asfloat(v19), asfloat(v32))); // 0cab8
        s16 = 0x1b6u; // 0cabc
        s17 = 0xc00000u; // 0cac0
        s18 = 0x14000000u; // 0cac8
        s19 = 0x0u; // 0cacc
        if (ex) v27 = asuint(fmad(asfloat(v32), asfloat(v27), asfloat(v27))); // 0cad0
        if (ex) v25 = asuint(fmad(asfloat(v32), asfloat(v25), asfloat(v25))); // 0cad4
        if (ex) v28 = asuint(fmad(asfloat(v32), asfloat(v28), asfloat(v28))); // 0cad8
        m26 = ex; // 0cadc
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 0cae0
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v26))); // 0cae4
        if (ex) { float4 t = heap_tex(heap49).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v27), asfloat(v25)), 0.0f); v26 = asuint(t.x); } // 0caec
        m2 = ex && (0.0f > asfloat(v26)); // 0cafc
        if (ex) v26 = 0x7fffffffu & v26; // 0cb04
        m0 = m0 || m2; scc = m0; // 0cb0c
        if (ex) v25 = m0 ? 0x3f800000u : 0x0u; // 0cb10
        if (ex) v27 = asuint(mul_legacy(asfloat(v25), asfloat(v24))); // 0cb18
        if (ex) v24 = asuint(mul_legacy(asfloat(v31), asfloat(v34))); // 0cb1c
        if (ex) v25 = asuint(fadd(asfloat(v28), asfloat(v30))); // 0cb20
        if (ex) v17 = m2 ? v17 : v27; // 0cb24
        ex = ex && (0xffffffffu == v22); // 0cb2c
        j_0cb90 = j_0cb90 || (!ex); live = !(!ex); // 0cb30
    }
    if (live) {
        if (ex) v12 = m2 ? v21 : v12; // 0cb3c
        m2 = ex; // 0cb44
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0cb4c
        if (ex) v23 = asuint(fadd(asfloat(s23), 1.0f)); // 0cb58
        if (ex) v21 = asuint(fsub(asfloat(v23), asfloat(v26))); // 0cb60
        if (ex) v22 = asuint(fsub(asfloat(v23), asfloat(v25))); // 0cb64
        if (ex) v23 = 0x3f800000u; // 0cb68
        if (ex) v21 = asuint(mul_legacy(asfloat(v12), asfloat(v21))); // 0cb6c
        ex = ex && (asfloat(v22) < asfloat(v21)); // 0cb70
        m0 = ex && (asfloat(v26) < asfloat(v25)); // 0cb74
        if (ex) v12 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0cb7c
        if (ex) v23 = asuint(fmad(asfloat(v17), asfloat(v12), 1.0f)); // 0cb84
        ex = m2; // 0cb8c
    }
    live = live || j_0cb90; j_0cb90 = false; // 0cb90
    if (live) {
        ex = m26 && !ex; scc = ex; // 0cb90
        if (ex) v19 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0cb94
        if (ex) v17 = asuint(fsub(1.0f, asfloat(v17))); // 0cb98
        if (ex) v25 = asuint(fmad(asfloat(v20), asfloat(v19), asfloat(v25))); // 0cb9c
        if (ex) v12 = asuint(mul_legacy(asfloat(v20), asfloat(v19))); // 0cba0
        if (ex) v19 = asuint(fsub(asfloat(v25), asfloat(v26))); // 0cba4
        m0 = ex && (abs(asfloat(v19)) < asfloat(v12)); // 0cba8
        if (ex) v23 = m0 ? v17 : 0x3f800000u; // 0cbb0
        ex = m26; // 0cbb8
        if (ex) v23 = asuint(mul_legacy(asfloat(v24), asfloat(v23))); // 0cbbc
    }
    live = live || j_0cbc0; j_0cbc0 = false; // 0cbc0
    if (live) {
        ex = m24 && !ex; scc = ex; // 0cbc0
        j_0d7b4 = j_0d7b4 || (!ex); live = !(!ex); // 0cbc4
    }
    if (live) {
        m26 = ex; // 0cbc8
        ex = ex && (0xffffffffu == v22); // 0cbcc
        j_0cc28 = j_0cc28 || (!ex); live = !(!ex); // 0cbd0
    }
    if (live) {
        if (ex) v38 = vcc ? v21 : v12; // 0cbdc
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0cbe4
        m0 = ex; // 0cbec
        if (ex) v27 = asuint(fadd(asfloat(s23), 1.0f)); // 0cbf4
        if (ex) v39 = asuint(fsub(asfloat(v27), asfloat(v36))); // 0cbfc
        if (ex) v40 = asuint(fsub(asfloat(v27), asfloat(v35))); // 0cc00
        if (ex) v27 = 0x3f800000u; // 0cc04
        if (ex) v38 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0cc08
        ex = ex && (asfloat(v40) < asfloat(v38)); // 0cc0c
        vcc = ex && (asfloat(v36) < asfloat(v35)); // 0cc10
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0cc14
        if (ex) v27 = asuint(fmad(asfloat(v27), asfloat(v37), 1.0f)); // 0cc1c
        ex = m0; // 0cc24
    }
    live = live || j_0cc28; j_0cc28 = false; // 0cc28
    if (live) {
        ex = m26 && !ex; scc = ex; // 0cc28
        if (ex) v35 = asuint(fmad(asfloat(v20), asfloat(v28), asfloat(v35))); // 0cc2c
        if (ex) v27 = asuint(mul_legacy(asfloat(v20), asfloat(v28))); // 0cc30
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0cc34
        if (ex) v36 = asuint(fsub(1.0f, asfloat(v37))); // 0cc38
        vcc = ex && (abs(asfloat(v35)) < asfloat(v27)); // 0cc3c
        if (ex) v27 = vcc ? v36 : 0x3f800000u; // 0cc44
        ex = m26; // 0cc48
        heap50 = s32; // the heap view at that byte offset // 0cc4c
        if (ex) v35 = asuint(fadd(asfloat(v23), asfloat(v34))); // 0cc54
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v19))); // 0cc58
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v31))); // 0cc5c
        if (ex) v36 = asuint(mul_legacy(asfloat(v31), asfloat(v19))); // 0cc60
        s0 = 0x1b6u; // 0cc64
        s1 = 0xc00000u; // 0cc68
        if (ex) v23 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v35))); // 0cc70
        s2 = 0x14000000u; // 0cc78
        if (ex) v31 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v29))); // 0cc7c
        s3 = 0x0u; // 0cc84
        if (ex) v37 = asuint(mul_legacy(asfloat(v30), asfloat(v19))); // 0cc88
        m26 = ex; // 0cc8c
        if (ex) { float4 t = heap_tex(heap50).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v31)), 0.0f); v38 = asuint(t.x); } // 0cc94
        if (ex) v31 = asuint(fadd(asfloat(v33), asfloat(v30))); // 0cca0
        if (ex) v23 = asuint(mul_legacy(asfloat(v28), asfloat(v19))); // 0cca4
        if (ex) v30 = asuint(fmad(asfloat(v37), asfloat(v32), asfloat(v31))); // 0cca8
        vcc = ex && (0.0f > asfloat(v38)); // 0ccb4
        if (ex) v33 = 0x7fffffffu & v38; // 0ccb8
        if (ex) v28 = vcc ? v17 : v24; // 0ccc0
        ex = ex && (0xffffffffu == v22); // 0ccc4
        j_0cd20 = j_0cd20 || (!ex); live = !(!ex); // 0ccc8
    }
    if (live) {
        if (ex) v39 = vcc ? v21 : v12; // 0ccd4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0ccdc
        m0 = ex; // 0cce4
        if (ex) v38 = asuint(fadd(asfloat(s23), 1.0f)); // 0ccec
        if (ex) v40 = asuint(fsub(asfloat(v38), asfloat(v33))); // 0ccf4
        if (ex) v41 = asuint(fsub(asfloat(v38), asfloat(v30))); // 0ccf8
        if (ex) v38 = 0x3f800000u; // 0ccfc
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v40))); // 0cd00
        ex = ex && (asfloat(v41) < asfloat(v39)); // 0cd04
        vcc = ex && (asfloat(v33) < asfloat(v30)); // 0cd08
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0cd0c
        if (ex) v38 = asuint(fmad(asfloat(v30), asfloat(v28), 1.0f)); // 0cd14
        ex = m0; // 0cd1c
    }
    live = live || j_0cd20; j_0cd20 = false; // 0cd20
    if (live) {
        ex = m26 && !ex; scc = ex; // 0cd20
        if (ex) v30 = asuint(fmad(asfloat(v20), asfloat(v23), asfloat(v30))); // 0cd24
        if (ex) v38 = asuint(mul_legacy(asfloat(v20), asfloat(v23))); // 0cd28
        if (ex) v28 = asuint(fsub(1.0f, asfloat(v28))); // 0cd2c
        if (ex) v30 = asuint(fsub(asfloat(v30), asfloat(v33))); // 0cd30
        vcc = ex && (abs(asfloat(v30)) < asfloat(v38)); // 0cd34
        if (ex) v38 = vcc ? v28 : 0x3f800000u; // 0cd3c
        ex = m26; // 0cd40
        heap51 = s32; // the heap view at that byte offset // 0cd44
        if (ex) v28 = asuint(fadd(asfloat(v35), asfloat(v34))); // 0cd4c
        if (ex) v33 = asuint(mul_legacy(asfloat(v34), asfloat(v19))); // 0cd50
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v36))); // 0cd54
        if (ex) v34 = asuint(mul_legacy(asfloat(v36), asfloat(v19))); // 0cd58
        s0 = 0x1b6u; // 0cd5c
        s1 = 0xc00000u; // 0cd60
        if (ex) v30 = asuint(fmad(asfloat(v33), asfloat(v32), asfloat(v28))); // 0cd68
        s2 = 0x14000000u; // 0cd70
        if (ex) v35 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v29))); // 0cd74
        s3 = 0x0u; // 0cd7c
        if (ex) v23 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0cd80
        m26 = ex; // 0cd84
        if (ex) { float4 t = heap_tex(heap51).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v35)), 0.0f); v36 = asuint(t.x); } // 0cd8c
        if (ex) v30 = asuint(fadd(asfloat(v31), asfloat(v37))); // 0cd98
        if (ex) v35 = asuint(mul_legacy(asfloat(v37), asfloat(v19))); // 0cd9c
        if (ex) v31 = asuint(mul_legacy(asfloat(v38), asfloat(v27))); // 0cda0
        if (ex) v37 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v30))); // 0cda4
        vcc = ex && (0.0f > asfloat(v36)); // 0cdb0
        if (ex) v36 = 0x7fffffffu & v36; // 0cdb4
        if (ex) v27 = vcc ? v17 : v24; // 0cdbc
        ex = ex && (0xffffffffu == v22); // 0cdc0
        j_0ce1c = j_0ce1c || (!ex); live = !(!ex); // 0cdc4
    }
    if (live) {
        if (ex) v39 = vcc ? v21 : v12; // 0cdd0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0cdd8
        m0 = ex; // 0cde0
        if (ex) v38 = asuint(fadd(asfloat(s23), 1.0f)); // 0cde8
        if (ex) v40 = asuint(fsub(asfloat(v38), asfloat(v36))); // 0cdf0
        if (ex) v41 = asuint(fsub(asfloat(v38), asfloat(v37))); // 0cdf4
        if (ex) v38 = 0x3f800000u; // 0cdf8
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v40))); // 0cdfc
        ex = ex && (asfloat(v41) < asfloat(v39)); // 0ce00
        vcc = ex && (asfloat(v36) < asfloat(v37)); // 0ce04
        if (ex) v36 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0ce08
        if (ex) v38 = asuint(fmad(asfloat(v36), asfloat(v27), 1.0f)); // 0ce10
        ex = m0; // 0ce18
    }
    live = live || j_0ce1c; j_0ce1c = false; // 0ce1c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0ce1c
        if (ex) v37 = asuint(fmad(asfloat(v20), asfloat(v23), asfloat(v37))); // 0ce20
        if (ex) v38 = asuint(mul_legacy(asfloat(v20), asfloat(v23))); // 0ce24
        if (ex) v27 = asuint(fsub(1.0f, asfloat(v27))); // 0ce28
        if (ex) v36 = asuint(fsub(asfloat(v37), asfloat(v36))); // 0ce2c
        vcc = ex && (abs(asfloat(v36)) < asfloat(v38)); // 0ce30
        if (ex) v38 = vcc ? v27 : 0x3f800000u; // 0ce38
        ex = m26; // 0ce3c
        heap52 = s32; // the heap view at that byte offset // 0ce40
        if (ex) v36 = asuint(fadd(asfloat(v28), asfloat(v33))); // 0ce48
        if (ex) v37 = asuint(fadd(asfloat(v29), asfloat(v34))); // 0ce4c
        if (ex) v27 = asuint(mul_legacy(asfloat(v33), asfloat(v19))); // 0ce50
        if (ex) v28 = asuint(mul_legacy(asfloat(v34), asfloat(v19))); // 0ce54
        s0 = 0x1b6u; // 0ce58
        s1 = 0xc00000u; // 0ce5c
        s2 = 0x14000000u; // 0ce64
        if (ex) v29 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v36))); // 0ce68
        if (ex) v33 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v37))); // 0ce70
        s3 = 0x0u; // 0ce78
        m26 = ex; // 0ce7c
        if (ex) { float4 t = heap_tex(heap52).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v29), asfloat(v33)), 0.0f); v33 = asuint(t.x); } // 0ce84
        if (ex) v29 = asuint(fadd(asfloat(v30), asfloat(v35))); // 0ce90
        if (ex) v30 = asuint(mul_legacy(asfloat(v35), asfloat(v19))); // 0ce94
        if (ex) v35 = asuint(mul_legacy(asfloat(v31), asfloat(v38))); // 0ce98
        if (ex) v31 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 0ce9c
        if (ex) v23 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v29))); // 0cea0
        vcc = ex && (0.0f > asfloat(v33)); // 0ceac
        if (ex) v34 = 0x7fffffffu & v33; // 0ceb0
        if (ex) v33 = vcc ? v17 : v24; // 0ceb8
        ex = ex && (0xffffffffu == v22); // 0cebc
        j_0cf18 = j_0cf18 || (!ex); live = !(!ex); // 0cec0
    }
    if (live) {
        if (ex) v39 = vcc ? v21 : v12; // 0cecc
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0ced4
        m0 = ex; // 0cedc
        if (ex) v38 = asuint(fadd(asfloat(s23), 1.0f)); // 0cee4
        if (ex) v40 = asuint(fsub(asfloat(v38), asfloat(v34))); // 0ceec
        if (ex) v41 = asuint(fsub(asfloat(v38), asfloat(v23))); // 0cef0
        if (ex) v38 = 0x3f800000u; // 0cef4
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v40))); // 0cef8
        ex = ex && (asfloat(v41) < asfloat(v39)); // 0cefc
        vcc = ex && (asfloat(v34) < asfloat(v23)); // 0cf00
        if (ex) v23 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0cf04
        if (ex) v38 = asuint(fmad(asfloat(v23), asfloat(v33), 1.0f)); // 0cf0c
        ex = m0; // 0cf14
    }
    live = live || j_0cf18; j_0cf18 = false; // 0cf18
    if (live) {
        ex = m26 && !ex; scc = ex; // 0cf18
        if (ex) v23 = asuint(fmad(asfloat(v20), asfloat(v31), asfloat(v23))); // 0cf1c
        if (ex) v38 = asuint(mul_legacy(asfloat(v20), asfloat(v31))); // 0cf20
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 0cf24
        if (ex) v23 = asuint(fsub(asfloat(v23), asfloat(v34))); // 0cf28
        vcc = ex && (abs(asfloat(v23)) < asfloat(v38)); // 0cf2c
        if (ex) v38 = vcc ? v33 : 0x3f800000u; // 0cf34
        ex = m26; // 0cf38
        if (ex) v33 = asuint(fadd(asfloat(v36), asfloat(v27))); // 0cf44
        if (ex) v34 = asuint(fadd(asfloat(v37), asfloat(v28))); // 0cf48
        s0 = 0x1b6u; // 0cf4c
        s1 = 0xc00000u; // 0cf50
        s2 = 0x14000000u; // 0cf58
        if (ex) v23 = asuint(fsub(asfloat(v25), asfloat(v33))); // 0cf5c
        if (ex) v25 = asuint(fsub(asfloat(v26), asfloat(v34))); // 0cf60
        s3 = 0x0u; // 0cf64
        if (ex) v23 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v33))); // 0cf68
        if (ex) v25 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v34))); // 0cf70
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v25)), 0.0f); v23 = asuint(t.x); } // 0cf7c
        vcc = ex && (0.0f > asfloat(v23)); // 0cf8c
        if (ex) v23 = asuint(mul_legacy(asfloat(v35), asfloat(v38))); // 0cf90
    }
    // ---- exchange count 5: s_bcnt1 of vcc at 0cf94. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[5u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_5 = xcount[5u * 2u + (gi >> 6u)];
    if (live) {
        s8 = xc_5; scc = s8 != 0u; // s_bcnt1 over the console wave: exchange count 5 // 0cf94
        j_0d7b4 = j_0d7b4 || (!scc); live = !(!scc); // 0cf98
    }
    if (live) {
        heap53 = s32; // the heap view at that byte offset // 0cf9c
        if (ex) v35 = asuint(fmul(asfloat(v19), asfloat(v28))); // 0cfa4
        if (ex) v36 = asuint(fmul(asfloat(v19), asfloat(v27))); // 0cfa8
        if (ex) v28 = asuint(fadd(asfloat(v29), asfloat(v30))); // 0cfac
        if (ex) v29 = asuint(fmul(asfloat(v19), asfloat(v30))); // 0cfb0
        m26 = ex; // 0cfb4
        if (ex) v26 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v34))); // 0cfb8
        if (ex) v25 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v33))); // 0cfc0
        if (ex) v27 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0cfc8
        if (ex) { float4 t = heap_tex(heap53).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v26)), 0.0f); v26 = asuint(t.x); } // 0cfd4
        vcc = ex && (0.0f > asfloat(v26)); // 0cfe4
        if (ex) v30 = 0x7fffffffu & v26; // 0cfe8
        if (ex) v25 = vcc ? 0x3f800000u : 0x0u; // 0cff0
        if (ex) v37 = asuint(mul_legacy(asfloat(v25), asfloat(v24))); // 0cff8
        if (ex) v25 = asuint(fmul(asfloat(v19), asfloat(v31))); // 0cffc
        if (ex) v26 = vcc ? v17 : v37; // 0d000
        ex = ex && (0xffffffffu == v22); // 0d004
        j_0d060 = j_0d060 || (!ex); live = !(!ex); // 0d008
    }
    if (live) {
        if (ex) v37 = vcc ? v21 : v12; // 0d014
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d01c
        m0 = ex; // 0d024
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 0d02c
        if (ex) v38 = asuint(fsub(asfloat(v31), asfloat(v30))); // 0d034
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v27))); // 0d038
        if (ex) v38 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0d03c
        if (ex) v37 = 0x3f800000u; // 0d040
        ex = ex && (asfloat(v31) < asfloat(v38)); // 0d044
        vcc = ex && (asfloat(v30) < asfloat(v27)); // 0d048
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d04c
        if (ex) v37 = asuint(fmad(asfloat(v26), asfloat(v27), 1.0f)); // 0d054
        ex = m0; // 0d05c
    }
    live = live || j_0d060; j_0d060 = false; // 0d060
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d060
        if (ex) v27 = asuint(fmad(asfloat(v25), asfloat(v20), asfloat(v27))); // 0d064
        if (ex) v31 = asuint(mul_legacy(asfloat(v25), asfloat(v20))); // 0d068
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 0d06c
        if (ex) v27 = asuint(fsub(asfloat(v27), asfloat(v30))); // 0d070
        vcc = ex && (abs(asfloat(v27)) < asfloat(v31)); // 0d074
        if (ex) v37 = vcc ? v26 : 0x3f800000u; // 0d07c
        ex = m26; // 0d080
        heap54 = s32; // the heap view at that byte offset // 0d084
        if (ex) v26 = asuint(fadd(asfloat(v33), asfloat(v36))); // 0d08c
        if (ex) v31 = asuint(fmul(asfloat(v19), asfloat(v36))); // 0d090
        if (ex) v27 = asuint(fadd(asfloat(v34), asfloat(v35))); // 0d094
        if (ex) v30 = asuint(fmul(asfloat(v19), asfloat(v35))); // 0d098
        s0 = 0x1b6u; // 0d09c
        s1 = 0xc00000u; // 0d0a0
        if (ex) v33 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0d0a8
        s2 = 0x14000000u; // 0d0b0
        if (ex) v34 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0d0b4
        s3 = 0x0u; // 0d0bc
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0d0c0
        if (ex) v29 = asuint(fmul(asfloat(v19), asfloat(v29))); // 0d0c4
        if (ex) v23 = asuint(mul_legacy(asfloat(v37), asfloat(v23))); // 0d0c8
        if (ex) v25 = asuint(fmul(asfloat(v19), asfloat(v25))); // 0d0cc
        m26 = ex; // 0d0d0
        if (ex) { float4 t = heap_tex(heap54).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v34)), 0.0f); v33 = asuint(t.x); } // 0d0d8
        vcc = ex && (0.0f > asfloat(v33)); // 0d0e8
        if (ex) v36 = 0x7fffffffu & v33; // 0d0ec
        if (ex) v34 = vcc ? 0x3f800000u : 0x0u; // 0d0f4
        if (ex) v35 = asuint(mul_legacy(asfloat(v34), asfloat(v24))); // 0d0fc
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0d100
        if (ex) v35 = vcc ? v17 : v35; // 0d108
        ex = ex && (0xffffffffu == v22); // 0d10c
        j_0d168 = j_0d168 || (!ex); live = !(!ex); // 0d110
    }
    if (live) {
        if (ex) v37 = vcc ? v21 : v12; // 0d11c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d124
        m0 = ex; // 0d12c
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 0d134
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0d13c
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v34))); // 0d140
        if (ex) v33 = 0x3f800000u; // 0d144
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0d148
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0d14c
        vcc = ex && (asfloat(v36) < asfloat(v34)); // 0d150
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d154
        if (ex) v33 = asuint(fmad(asfloat(v35), asfloat(v33), 1.0f)); // 0d15c
        ex = m0; // 0d164
    }
    live = live || j_0d168; j_0d168 = false; // 0d168
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d168
        if (ex) v34 = asuint(fmad(asfloat(v25), asfloat(v20), asfloat(v34))); // 0d16c
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v20))); // 0d170
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0d174
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v36))); // 0d178
        vcc = ex && (abs(asfloat(v34)) < asfloat(v33)); // 0d17c
        if (ex) v33 = vcc ? v35 : 0x3f800000u; // 0d184
        ex = m26; // 0d188
        heap55 = s32; // the heap view at that byte offset // 0d18c
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 0d194
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0d198
        if (ex) v31 = asuint(fmul(asfloat(v19), asfloat(v31))); // 0d19c
        if (ex) v30 = asuint(fmul(asfloat(v19), asfloat(v30))); // 0d1a0
        s0 = 0x1b6u; // 0d1a4
        s1 = 0xc00000u; // 0d1a8
        s2 = 0x14000000u; // 0d1b0
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0d1b4
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0d1bc
        s3 = 0x0u; // 0d1c4
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0d1c8
        if (ex) v29 = asuint(fmul(asfloat(v19), asfloat(v29))); // 0d1cc
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 0d1d0
        if (ex) v25 = asuint(fmul(asfloat(v19), asfloat(v25))); // 0d1d4
        m26 = ex; // 0d1d8
        if (ex) { float4 t = heap_tex(heap55).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v34 = asuint(t.x); } // 0d1e0
        vcc = ex && (0.0f > asfloat(v34)); // 0d1f0
        if (ex) v36 = 0x7fffffffu & v34; // 0d1f4
        if (ex) v35 = vcc ? 0x3f800000u : 0x0u; // 0d1fc
        if (ex) v37 = asuint(mul_legacy(asfloat(v35), asfloat(v24))); // 0d204
        if (ex) v35 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0d208
        if (ex) v34 = vcc ? v17 : v37; // 0d210
        ex = ex && (0xffffffffu == v22); // 0d214
        j_0d270 = j_0d270 || (!ex); live = !(!ex); // 0d218
    }
    if (live) {
        if (ex) v37 = vcc ? v21 : v12; // 0d224
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d22c
        m0 = ex; // 0d234
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 0d23c
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0d244
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v35))); // 0d248
        if (ex) v33 = 0x3f800000u; // 0d24c
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0d250
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0d254
        vcc = ex && (asfloat(v36) < asfloat(v35)); // 0d258
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d25c
        if (ex) v33 = asuint(fmad(asfloat(v34), asfloat(v33), 1.0f)); // 0d264
        ex = m0; // 0d26c
    }
    live = live || j_0d270; j_0d270 = false; // 0d270
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d270
        if (ex) v35 = asuint(fmad(asfloat(v25), asfloat(v20), asfloat(v35))); // 0d274
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v20))); // 0d278
        if (ex) v34 = asuint(fsub(1.0f, asfloat(v34))); // 0d27c
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0d280
        vcc = ex && (abs(asfloat(v35)) < asfloat(v33)); // 0d284
        if (ex) v33 = vcc ? v34 : 0x3f800000u; // 0d28c
        ex = m26; // 0d290
        heap56 = s32; // the heap view at that byte offset // 0d294
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 0d29c
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0d2a0
        if (ex) v31 = asuint(fmul(asfloat(v19), asfloat(v31))); // 0d2a4
        if (ex) v30 = asuint(fmul(asfloat(v19), asfloat(v30))); // 0d2a8
        s0 = 0x1b6u; // 0d2ac
        s1 = 0xc00000u; // 0d2b0
        s2 = 0x14000000u; // 0d2b8
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0d2bc
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0d2c4
        s3 = 0x0u; // 0d2cc
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0d2d0
        if (ex) v29 = asuint(fmul(asfloat(v19), asfloat(v29))); // 0d2d4
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 0d2d8
        if (ex) v25 = asuint(fmul(asfloat(v19), asfloat(v25))); // 0d2dc
        m26 = ex; // 0d2e0
        if (ex) { float4 t = heap_tex(heap56).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 0d2e8
        vcc = ex && (0.0f > asfloat(v35)); // 0d2f8
        if (ex) v36 = 0x7fffffffu & v35; // 0d2fc
        if (ex) v34 = vcc ? 0x3f800000u : 0x0u; // 0d304
        if (ex) v37 = asuint(mul_legacy(asfloat(v34), asfloat(v24))); // 0d30c
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0d310
        if (ex) v35 = vcc ? v17 : v37; // 0d318
        ex = ex && (0xffffffffu == v22); // 0d31c
        j_0d378 = j_0d378 || (!ex); live = !(!ex); // 0d320
    }
    if (live) {
        if (ex) v37 = vcc ? v21 : v12; // 0d32c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d334
        m0 = ex; // 0d33c
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 0d344
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0d34c
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v34))); // 0d350
        if (ex) v33 = 0x3f800000u; // 0d354
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0d358
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0d35c
        vcc = ex && (asfloat(v36) < asfloat(v34)); // 0d360
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d364
        if (ex) v33 = asuint(fmad(asfloat(v35), asfloat(v33), 1.0f)); // 0d36c
        ex = m0; // 0d374
    }
    live = live || j_0d378; j_0d378 = false; // 0d378
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d378
        if (ex) v34 = asuint(fmad(asfloat(v25), asfloat(v20), asfloat(v34))); // 0d37c
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v20))); // 0d380
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0d384
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v36))); // 0d388
        vcc = ex && (abs(asfloat(v34)) < asfloat(v33)); // 0d38c
        if (ex) v33 = vcc ? v35 : 0x3f800000u; // 0d394
        ex = m26; // 0d398
        heap57 = s32; // the heap view at that byte offset // 0d39c
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 0d3a4
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0d3a8
        if (ex) v31 = asuint(fmul(asfloat(v19), asfloat(v31))); // 0d3ac
        if (ex) v30 = asuint(fmul(asfloat(v19), asfloat(v30))); // 0d3b0
        s0 = 0x1b6u; // 0d3b4
        s1 = 0xc00000u; // 0d3b8
        s2 = 0x14000000u; // 0d3c0
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0d3c4
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0d3cc
        s3 = 0x0u; // 0d3d4
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0d3d8
        if (ex) v29 = asuint(fmul(asfloat(v19), asfloat(v29))); // 0d3dc
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 0d3e0
        if (ex) v25 = asuint(fmul(asfloat(v19), asfloat(v25))); // 0d3e4
        m26 = ex; // 0d3e8
        if (ex) { float4 t = heap_tex(heap57).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 0d3f0
        vcc = ex && (0.0f > asfloat(v35)); // 0d400
        if (ex) v36 = 0x7fffffffu & v35; // 0d404
        if (ex) v34 = vcc ? 0x3f800000u : 0x0u; // 0d40c
        if (ex) v37 = asuint(mul_legacy(asfloat(v34), asfloat(v24))); // 0d414
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0d418
        if (ex) v35 = vcc ? v17 : v37; // 0d420
        ex = ex && (0xffffffffu == v22); // 0d424
        j_0d480 = j_0d480 || (!ex); live = !(!ex); // 0d428
    }
    if (live) {
        if (ex) v37 = vcc ? v21 : v12; // 0d434
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d43c
        m0 = ex; // 0d444
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 0d44c
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0d454
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v34))); // 0d458
        if (ex) v33 = 0x3f800000u; // 0d45c
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0d460
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0d464
        vcc = ex && (asfloat(v36) < asfloat(v34)); // 0d468
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d46c
        if (ex) v33 = asuint(fmad(asfloat(v35), asfloat(v33), 1.0f)); // 0d474
        ex = m0; // 0d47c
    }
    live = live || j_0d480; j_0d480 = false; // 0d480
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d480
        if (ex) v34 = asuint(fmad(asfloat(v25), asfloat(v20), asfloat(v34))); // 0d484
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v20))); // 0d488
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0d48c
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v36))); // 0d490
        vcc = ex && (abs(asfloat(v34)) < asfloat(v33)); // 0d494
        if (ex) v33 = vcc ? v35 : 0x3f800000u; // 0d49c
        ex = m26; // 0d4a0
        heap58 = s32; // the heap view at that byte offset // 0d4a4
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 0d4ac
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0d4b0
        if (ex) v31 = asuint(fmul(asfloat(v19), asfloat(v31))); // 0d4b4
        if (ex) v30 = asuint(fmul(asfloat(v19), asfloat(v30))); // 0d4b8
        s0 = 0x1b6u; // 0d4bc
        s1 = 0xc00000u; // 0d4c0
        s2 = 0x14000000u; // 0d4c8
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0d4cc
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0d4d4
        s3 = 0x0u; // 0d4dc
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0d4e0
        if (ex) v29 = asuint(fmul(asfloat(v19), asfloat(v29))); // 0d4e4
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 0d4e8
        if (ex) v25 = asuint(fmul(asfloat(v19), asfloat(v25))); // 0d4ec
        m26 = ex; // 0d4f0
        if (ex) v33 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0d4f4
        if (ex) { float4 t = heap_tex(heap58).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v34 = asuint(t.x); } // 0d500
        vcc = ex && (0.0f > asfloat(v34)); // 0d510
        if (ex) v36 = 0x7fffffffu & v34; // 0d514
        if (ex) v35 = vcc ? 0x3f800000u : 0x0u; // 0d51c
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v24))); // 0d524
        if (ex) v35 = vcc ? v17 : v35; // 0d528
        ex = ex && (0xffffffffu == v22); // 0d52c
        j_0d588 = j_0d588 || (!ex); live = !(!ex); // 0d530
    }
    if (live) {
        if (ex) v37 = vcc ? v21 : v12; // 0d53c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d544
        m0 = ex; // 0d54c
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0d554
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v36))); // 0d55c
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v33))); // 0d560
        if (ex) v34 = 0x3f800000u; // 0d564
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0d568
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0d56c
        vcc = ex && (asfloat(v36) < asfloat(v33)); // 0d570
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d574
        if (ex) v34 = asuint(fmad(asfloat(v35), asfloat(v33), 1.0f)); // 0d57c
        ex = m0; // 0d584
    }
    live = live || j_0d588; j_0d588 = false; // 0d588
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d588
        if (ex) v33 = asuint(fmad(asfloat(v25), asfloat(v20), asfloat(v33))); // 0d58c
        if (ex) v34 = asuint(mul_legacy(asfloat(v25), asfloat(v20))); // 0d590
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0d594
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0d598
        vcc = ex && (abs(asfloat(v33)) < asfloat(v34)); // 0d59c
        if (ex) v34 = vcc ? v35 : 0x3f800000u; // 0d5a4
        ex = m26; // 0d5a8
        heap59 = s32; // the heap view at that byte offset // 0d5ac
        if (ex) v33 = asuint(fadd(asfloat(v26), asfloat(v31))); // 0d5b4
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0d5b8
        if (ex) v31 = asuint(fmul(asfloat(v19), asfloat(v31))); // 0d5bc
        if (ex) v30 = asuint(fmul(asfloat(v19), asfloat(v30))); // 0d5c0
        s0 = 0x1b6u; // 0d5c4
        s1 = 0xc00000u; // 0d5c8
        s2 = 0x14000000u; // 0d5d0
        if (ex) v26 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v33))); // 0d5d4
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0d5dc
        s3 = 0x0u; // 0d5e4
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0d5e8
        if (ex) v29 = asuint(fmul(asfloat(v19), asfloat(v29))); // 0d5ec
        m26 = ex; // 0d5f0
        if (ex) { float4 t = heap_tex(heap59).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v35)), 0.0f); v36 = asuint(t.x); } // 0d5f8
        if (ex) v35 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0d604
        vcc = ex && (0.0f > asfloat(v36)); // 0d610
        if (ex) v36 = 0x7fffffffu & v36; // 0d614
        if (ex) v26 = vcc ? 0x3f800000u : 0x0u; // 0d61c
        if (ex) v37 = asuint(mul_legacy(asfloat(v26), asfloat(v24))); // 0d624
        if (ex) v26 = asuint(mul_legacy(asfloat(v34), asfloat(v23))); // 0d628
        if (ex) v23 = asuint(fmul(asfloat(v19), asfloat(v25))); // 0d62c
        if (ex) v25 = vcc ? v17 : v37; // 0d630
        ex = ex && (0xffffffffu == v22); // 0d634
        j_0d690 = j_0d690 || (!ex); live = !(!ex); // 0d638
    }
    if (live) {
        if (ex) v37 = vcc ? v21 : v12; // 0d644
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d64c
        m0 = ex; // 0d654
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0d65c
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v36))); // 0d664
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v35))); // 0d668
        if (ex) v34 = 0x3f800000u; // 0d66c
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0d670
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0d674
        vcc = ex && (asfloat(v36) < asfloat(v35)); // 0d678
        if (ex) v34 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d67c
        if (ex) v34 = asuint(fmad(asfloat(v25), asfloat(v34), 1.0f)); // 0d684
        ex = m0; // 0d68c
    }
    live = live || j_0d690; j_0d690 = false; // 0d690
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d690
        if (ex) v35 = asuint(fmad(asfloat(v23), asfloat(v20), asfloat(v35))); // 0d694
        if (ex) v34 = asuint(mul_legacy(asfloat(v23), asfloat(v20))); // 0d698
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v25))); // 0d69c
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0d6a0
        vcc = ex && (abs(asfloat(v35)) < asfloat(v34)); // 0d6a4
        if (ex) v34 = vcc ? v25 : 0x3f800000u; // 0d6ac
        ex = m26; // 0d6b0
        heap60 = s32; // the heap view at that byte offset // 0d6b4
        if (ex) v25 = asuint(fadd(asfloat(v33), asfloat(v31))); // 0d6bc
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0d6c0
        if (ex) v31 = asuint(fmul(asfloat(v19), asfloat(v31))); // 0d6c4
        if (ex) v30 = asuint(fmul(asfloat(v19), asfloat(v30))); // 0d6c8
        s0 = 0x1b6u; // 0d6cc
        s1 = 0xc00000u; // 0d6d0
        s2 = 0x14000000u; // 0d6d8
        if (ex) v25 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v25))); // 0d6dc
        if (ex) v27 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0d6e0
        s3 = 0x0u; // 0d6e4
        m26 = ex; // 0d6e8
        if (ex) { float4 t = heap_tex(heap60).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v27)), 0.0f); v27 = asuint(t.x); } // 0d6f0
        if (ex) v25 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0d6fc
        if (ex) v28 = asuint(fmul(asfloat(v19), asfloat(v29))); // 0d700
        if (ex) v25 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v25))); // 0d704
        vcc = ex && (0.0f > asfloat(v27)); // 0d70c
        if (ex) v30 = vcc ? 0x3f800000u : 0x0u; // 0d710
        if (ex) v29 = asuint(mul_legacy(asfloat(v30), asfloat(v24))); // 0d718
        if (ex) v24 = asuint(mul_legacy(asfloat(v34), asfloat(v26))); // 0d71c
        if (ex) v26 = 0x7fffffffu & v27; // 0d720
        if (ex) v17 = vcc ? v17 : v29; // 0d728
        ex = ex && (0xffffffffu == v22); // 0d72c
        j_0d788 = j_0d788 || (!ex); live = !(!ex); // 0d730
    }
    if (live) {
        if (ex) v23 = vcc ? v21 : v12; // 0d73c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d744
        m0 = ex; // 0d74c
        if (ex) v19 = asuint(fadd(asfloat(s23), 1.0f)); // 0d754
        if (ex) v20 = asuint(fsub(asfloat(v19), asfloat(v26))); // 0d75c
        if (ex) v19 = asuint(fsub(asfloat(v19), asfloat(v25))); // 0d760
        if (ex) v20 = asuint(mul_legacy(asfloat(v23), asfloat(v20))); // 0d764
        if (ex) v23 = 0x3f800000u; // 0d768
        ex = ex && (asfloat(v19) < asfloat(v20)); // 0d76c
        vcc = ex && (asfloat(v26) < asfloat(v25)); // 0d770
        if (ex) v12 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0d774
        if (ex) v23 = asuint(fmad(asfloat(v17), asfloat(v12), 1.0f)); // 0d77c
        ex = m0; // 0d784
    }
    live = live || j_0d788; j_0d788 = false; // 0d788
    if (live) {
        ex = m26 && !ex; scc = ex; // 0d788
        if (ex) v19 = asuint(fmul(asfloat(v19), asfloat(v23))); // 0d78c
        if (ex) v17 = asuint(fsub(1.0f, asfloat(v17))); // 0d790
        if (ex) v25 = asuint(fmad(asfloat(v19), asfloat(v20), asfloat(v25))); // 0d794
        if (ex) v12 = asuint(mul_legacy(asfloat(v19), asfloat(v20))); // 0d798
        if (ex) v19 = asuint(fsub(asfloat(v25), asfloat(v26))); // 0d79c
        vcc = ex && (abs(asfloat(v19)) < asfloat(v12)); // 0d7a0
        if (ex) v23 = vcc ? v17 : 0x3f800000u; // 0d7a8
        ex = m26; // 0d7ac
        if (ex) v23 = asuint(mul_legacy(asfloat(v23), asfloat(v24))); // 0d7b0
    }
    live = live || j_0d7b4; j_0d7b4 = false; // 0d7b4
    if (live) {
        ex = m24; // 0d7b4
        if (ex) v12 = asuint(fadd(-1.0f, asfloat(v23))); // 0d7b8
        if (ex) v12 = asuint(fmad(asfloat(v12), asfloat(v13), 1.0f)); // 0d7bc
        if (ex) v13 = asuint(saturate(mul_legacy(asfloat(v14), asfloat(v18)))); // 0d7c4
        if (ex) v14 = asuint(fsub(asfloat(v23), asfloat(v12))); // 0d7cc
        if (ex) v12 = asuint(saturate(fmad(asfloat(v14), asfloat(v13), asfloat(v12)))); // 0d7d0
        if (ex) v15 = asuint(mul_legacy(asfloat(v12), asfloat(v15))); // 0d7d8
    }
    live = live || j_0d7dc; j_0d7dc = false; // 0d7dc
    if (live) {
        ex = m28; // 0d7dc
        if (ex) v12 = asuint(fsub(1.0f, asfloat(v15))); // 0d7e8
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 0d7f0
        if (ex) v15 = asuint(fmad(asfloat(s0), asfloat(v12), asfloat(v15))); // 0d7fc
    }
    live = live || j_0d800; j_0d800 = false; // 0d800
    if (live) {
        ex = m66; // 0d800
    }
    live = live || j_0d804; j_0d804 = false; // 0d804
    if (live) {
        ex = m64 && !ex; scc = ex; // 0d804
        j_11528 = j_11528 || (!ex); live = !(!ex); // 0d808
    }
    if (live) {
        if (ex) v32 = v28 >> (0x6u & 31u); // 0d814
        vcc = ex && (0.0f == asfloat(v41)); // 0d830
        if (ex) v32 = 0x1u & v32; // 0d834
        if (ex) v15 = 0x3f800000u; // 0d838
        m0 = ex && (0x1u == v32); // 0d83c
        vcc = vcc && m0; scc = vcc; // 0d844
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v30, v5), 0)); v32 = asuint(t.x); } // 0d84c
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s2 = view_dword(w, 0u); } // 0d858
        { uint2 w = cbv_at(e_1_120, 280u); s28 = view_dword(w, 0u); } // 0d860
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0d86c
        s3 = s28 >> (0x1u & 31u); scc = s3 != 0u; // 0d878
        s3 = 0x1u & s3; scc = s3 != 0u; // 0d87c
        scc = s3 == 0x1u; // 0d880
        m66 = scc ? ex : false; // 0d884
        if (ex) v32 = asuint(fsub(asfloat(s91), asfloat(v32))); // 0d88c
        if (ex) v32 = asuint(rcp_(asfloat(v32))); // 0d890
        if (ex) v32 = asuint(mul_legacy(asfloat(s2), asfloat(v32))); // 0d894
        if (ex) v32 = vcc ? v32 : v18; // 0d898
        vcc = ex && !m58; scc = vcc; // 0d89c
        if (ex) v47 = asuint(fmad(asfloat(v32), asfloat(v14), asfloat(s20))); // 0d8a0
        if (ex) v49 = asuint(fmad(asfloat(v32), asfloat(v12), asfloat(s21))); // 0d8a8
        if (ex) v50 = asuint(fmad(asfloat(v32), asfloat(v13), asfloat(s22))); // 0d8b0
        j_0d9ec = j_0d9ec || (!vcc); live = !(!vcc); // 0d8b8
    }
    if (live) {
        if (ex) v43 = 0x0u; // 0d8cc
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 0d8d4
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 0d8dc
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 0d8e4
        if (ex) v15 = asuint(mul_legacy(asfloat(s8), asfloat(v47))); // 0d8f0
        if (ex) v41 = asuint(mul_legacy(asfloat(s12), asfloat(v47))); // 0d8f4
        if (ex) v42 = asuint(mul_legacy(asfloat(s0), asfloat(v47))); // 0d8f8
        if (ex) v15 = asuint(fmad(asfloat(s9), asfloat(v49), asfloat(v15))); // 0d8fc
        if (ex) v41 = asuint(fmad(asfloat(s13), asfloat(v49), asfloat(v41))); // 0d900
        if (ex) v42 = asuint(fmad(asfloat(s1), asfloat(v49), asfloat(v42))); // 0d904
        if (ex) v15 = asuint(fmad(asfloat(s10), asfloat(v50), asfloat(v15))); // 0d908
        if (ex) v41 = asuint(fmad(asfloat(s14), asfloat(v50), asfloat(v41))); // 0d90c
        if (ex) v42 = asuint(fmad(asfloat(s2), asfloat(v50), asfloat(v42))); // 0d910
        if (ex) v33 = asuint(fadd(asfloat(s11), asfloat(v15))); // 0d914
        if (ex) v44 = asuint(fadd(asfloat(s15), asfloat(v41))); // 0d918
        if (ex) v15 = asuint(fadd(asfloat(s3), asfloat(v42))); // 0d91c
        if (ex) v42 = v43; // 0d920
        if (ex) v41 = asuint(fmad(asfloat(v33), 2.0f, -1.0f)); // 0d924
        if (ex) v45 = asuint(fmad(asfloat(v44), 2.0f, -1.0f)); // 0d92c
        m0 = ex && (abs(asfloat(v41)) <= 1.0f); // 0d938
        m2 = ex && (abs(asfloat(v45)) <= 1.0f); // 0d940
        if (ex) v48 = 0x7fffffffu & v41; // 0d948
        if (ex) v51 = 0x7fffffffu & v45; // 0d950
        if (ex) v45 = 0x3f800000u; // 0d958
        if (ex) v41 = v43; // 0d95c
        m0 = m0 && m2; scc = m0; // 0d960
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 0d964
        j_0d9b8 = j_0d9b8 || (!ex); live = !(!ex); // 0d968
    }
    if (live) {
        if (ex) v41 = 0x3f800000u; // 0d974
        s0 = 0x92u; // 0d978
        s1 = 0xc00000u; // 0d97c
        s2 = 0x14500000u; // 0d984
        s3 = 0x0u; // 0d98c
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v33), asfloat(v44)), asfloat(v41)); v41 = asuint(t.x); v42 = asuint(t.y); v43 = asuint(t.z); } // 0d994
        if (ex) v33 = asuint(vmax(asfloat(v48), asfloat(v51))); // 0d9a0
        if (ex) v33 = asuint(fadd(-0.9f, asfloat(v33))); // 0d9a4
        if (ex) v45 = asuint(saturate(mul_legacy(10.0f, asfloat(v33)))); // 0d9ac
    }
    live = live || j_0d9b8; j_0d9b8 = false; // 0d9b8
    if (live) {
        ex = m18; // 0d9b8
        if (ex) v15 = asuint(fmad(asfloat(v42), asfloat(v15), fneg(asfloat(v41)))); // 0d9c0
        if (ex) v15 = asuint(vmax(0.0f, asfloat(v15))); // 0d9c8
        if (ex) v15 = asuint(vmin(asfloat(v43), asfloat(v15))); // 0d9cc
        if (ex) v15 = asuint(mul_legacy(-1.442695f, asfloat(v15))); // 0d9d0
        if (ex) v15 = asuint(exp2_(asfloat(v15))); // 0d9d8
        if (ex) v15 = asuint(saturate(fadd(asfloat(v15), asfloat(s17)))); // 0d9dc
        if (ex) v33 = asuint(fsub(asfloat(s16), asfloat(v15))); // 0d9e4
        if (ex) v15 = asuint(fmad(asfloat(v33), asfloat(v45), asfloat(v15))); // 0d9e8
    }
    live = live || j_0d9ec; j_0d9ec = false; // 0d9ec
    if (live) {
        if (ex) v48 = uint(int(asfloat(v35))); // 0d9f4
        if (ex) v43 = uint(int(asfloat(v6))); // 0d9f8
        if (ex) v51 = 0x0u; // 0d9fc
        s72 = s28 & 0x2u; scc = s72 != 0u; // 0da08
        if (ex) v41 = 0x3fu & v48; // 0da0c
        if (ex) v35 = 0x3fu & v43; // 0da10
        vcc = ex && (0x0u == v31); // 0da14
        if (ex) v52 = v51; // 0da18
        if (ex) v42 = asuint(mul_legacy(asfloat(v32), asfloat(v36))); // 0da1c
        if (ex) v39 = asuint(mul_legacy(asfloat(v32), asfloat(v39))); // 0da20
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v41, v35, v51), 0)); v6 = asuint(t.x); } // 0da28
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 0da38
        if (ex) v53 = asuint(float(s8 & 0xffu)); // 0da3c
        { uint2 w = cbv_at(e_1_e0, 136u); s58 = view_dword(w, 0u); s59 = view_dword(w, 1u); } // 0da40
        { uint2 w = cbv_at(e_1_e0, 452u); s2 = view_dword(w, 0u); } // 0da48
        m0 = ex && (0.0f < asfloat(v46)); // 0da54
        if (ex) v36 = asuint(mul_legacy(0.618034f, asfloat(v53))); // 0da5c
        scc = s2 != 0x0u; // 0da68
        m70 = scc ? ex : false; // 0da6c
        scc = s58 != 0x0u; // 0da70
        m68 = scc ? ex : false; // 0da74
        m2 = vcc && m0; scc = m2; // 0da78
        if (ex) v6 = asuint(fmad(0.618034f, asfloat(v53), asfloat(v6))); // 0da80
        if (ex) v6 = asuint(fract_(asfloat(v6))); // 0da88
        if (ex) v33 = asuint(trunc_(asfloat(v6))); // 0da8c
        if (ex) v33 = asuint(fsub(asfloat(v6), asfloat(v33))); // 0da90
        if (ex) v44 = asuint(cos_turns(asfloat(v33))); // 0da94
        if (ex) v45 = asuint(sin_turns(asfloat(v33))); // 0da98
        if (ex) v33 = asuint(mul_legacy(asfloat(v32), asfloat(v37))); // 0da9c
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0daa0
        j_0daf8 = j_0daf8 || (!ex); live = !(!ex); // 0daa4
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v38 * STRIDE_0_260 + 12u); v37 = view_dword(w, 0u); } // 0dabc
        if (ex) v37 = v37 >> (0x10u & 31u); // 0dac8
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v37 * STRIDE_0_60 + 24u); v37 = view_dword(w, 0u); } // 0dacc
        if (ex) v38 = 0x300000u & v37; // 0dad8
        if (ex) v51 = bfe_u32(v37, 0x14u, 0x1u); // 0dae0
        vcc = ex && (0x200000u == v38); // 0dae8
        if (ex) v52 = vcc ? 0x1u : 0x0u; // 0daf0
    }
    live = live || j_0daf8; j_0daf8 = false; // 0daf8
    if (live) {
        ex = m2; // 0daf8
        if (ex) v38 = 0x0u; // 0db04
        m2 = ex && (0x0u != v51); // 0db08
        if (ex) v46 = v38; // 0db10
        if (ex) v37 = v38; // 0db14
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 0db1c
        scc = s8 != 0x0u; // 0db28
        j_0f248 = j_0f248 || (!scc); live = !(!scc); // 0db2c
    }
    if (live) {
        if (ex) v12 = asuint(mul_legacy(asfloat(v25), asfloat(v12))); // 0db38
        vcc = ex && (0x6u != v34); // 0db3c
        if (ex) v12 = asuint(fmad(asfloat(v24), fneg(asfloat(v14)), fneg(asfloat(v12)))); // 0db40
        if (ex) v12 = asuint(fmad(fneg(asfloat(v26)), asfloat(v13), asfloat(v12))); // 0db48
        if (ex) v13 = asuint(mul_legacy(asfloat(s89), -0.5f)); // 0db50
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v40))); // 0db58
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 0db60
        { uint2 w = cbv_at(e_1_e0, 336u); s48 = view_dword(w, 0u); s49 = view_dword(w, 1u); s50 = view_dword(w, 2u); s51 = view_dword(w, 3u); } // 0db68
        if (ex) v12 = asuint(med3_f32(asfloat(v12), asfloat(v13), asfloat(s90))); // 0db70
        if (ex) v13 = asuint(fmul(vmin(abs(asfloat(v40)), asfloat(s90)), 0.5f)); // 0db78
        m14 = ex && (0x0u != v52); // 0db84
        if (ex) v37 = vcc ? v13 : 0x0u; // 0db8c
        vcc = ex && m70; scc = vcc; // 0db90
        if (ex) v37 = asuint(fmad(1.5f, abs(asfloat(v12)), asfloat(v37))); // 0db94
        if (ex) v12 = asuint(fmad(fneg(asfloat(s75)), asfloat(v6), 0.5f)); // 0dba0
        if (ex) v46 = s16; // 0dba8
        if (ex) v13 = asuint(fmad(asfloat(s16), fneg(asfloat(s50)), asfloat(v12))); // 0dbac
        if (ex) v14 = asuint(fmad(asfloat(s17), fneg(asfloat(s50)), asfloat(v12))); // 0dbb4
        if (ex) v52 = asuint(fmad(asfloat(s18), fneg(asfloat(s50)), asfloat(v12))); // 0dbbc
        { uint2 w = cbv_at(e_1_e0, 144u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 0dbc4
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 0dbcc
        if (ex) v34 = asuint(mul_legacy(0.25f, asfloat(s51))); // 0dbd4
        if (ex) v51 = asuint(fmad(asfloat(s32), asfloat(v39), asfloat(s16))); // 0dbe4
        if (ex) v38 = asuint(fmad(asfloat(s33), asfloat(v42), asfloat(s17))); // 0dbec
        if (ex) v40 = asuint(fmad(asfloat(s34), asfloat(v33), asfloat(s18))); // 0dbf4
        if (ex) v12 = asuint(vmax(abs(asfloat(v51)), abs(asfloat(v38)))); // 0dbfc
        j_0dc28 = j_0dc28 || (!vcc); live = !(!vcc); // 0dc04
    }
    if (live) {
        if (ex) v53 = asuint(fadd(-0.5f, asfloat(v40))); // 0dc08
        if (ex) v53 = asuint(fadd(-0.4f, abs(asfloat(v53)))); // 0dc0c
        if (ex) v53 = asuint(vmax(0.0f, asfloat(v53))); // 0dc18
        if (ex) v53 = asuint(mul_legacy(5.0000005f, asfloat(v53))); // 0dc1c
        if (ex) v12 = asuint(vmax(asfloat(v53), asfloat(v12))); // 0dc24
    }
    live = live || j_0dc28; j_0dc28 = false; // 0dc28
    if (live) {
        if (ex) v56 = 0x8u; // 0dc28
        m12 = ex; // 0dc2c
        ex = ex && (asfloat(v12) < asfloat(v13)); // 0dc30
        j_0dcac = j_0dcac || (!ex); live = !(!ex); // 0dc34
    }
    if (live) {
        if (ex) v13 = 0xffffffffu; // 0dc40
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 0dc48
        scc = s8 != 0x3f800000u; // 0dc54
        j_0dca0 = j_0dca0 || (!scc); live = !(!scc); // 0dc58
    }
    if (live) {
        if (ex) v13 = uint(asfloat(s76)); // 0dc5c
        if (ex) v13 = v13 * v43; // 0dc68
        if (ex) v13 = v13 + v48; // 0dc70
        if (ex) v53 = v13 >> (0x5u & 31u); // 0dc74
        if (ex) v13 = 0x1u << (v13 & 31u); // 0dc78
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v53 * STRIDE_0_220 + 0u); v53 = view_dword(w, 0u); } // 0dc84
        if (ex) v13 = v13 & v53; // 0dc90
        vcc = ex && (0x0u != v13); // 0dc94
        if (ex) v13 = vcc ? 0xffffffffu : 0x0u; // 0dc98
    }
    live = live || j_0dca0; j_0dca0 = false; // 0dca0
    if (live) {
        vcc = ex && (0xffffffffu == v13); // 0dca0
        if (ex) v56 = vcc ? 0x9u : 0x8u; // 0dca4
    }
    live = live || j_0dcac; j_0dcac = false; // 0dcac
    if (live) {
        ex = m12; // 0dcac
        { uint2 w = cbv_at(e_1_e0, 144u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 0dcb0
        vcc = ex && m70; scc = vcc; // 0dcb8
        if (ex) v54 = asuint(fmad(asfloat(s36), asfloat(v39), asfloat(s20))); // 0dcc0
        if (ex) v53 = asuint(fmad(asfloat(s37), asfloat(v42), asfloat(s21))); // 0dcc8
        if (ex) v55 = asuint(fmad(asfloat(s38), asfloat(v33), asfloat(s22))); // 0dcd0
        if (ex) v13 = asuint(vmax(abs(asfloat(v54)), abs(asfloat(v53)))); // 0dcd8
        j_0dd04 = j_0dd04 || (!vcc); live = !(!vcc); // 0dce0
    }
    if (live) {
        if (ex) v57 = asuint(fadd(-0.5f, asfloat(v55))); // 0dce4
        if (ex) v57 = asuint(fadd(-0.4f, abs(asfloat(v57)))); // 0dce8
        if (ex) v57 = asuint(vmax(0.0f, asfloat(v57))); // 0dcf4
        if (ex) v57 = asuint(mul_legacy(5.0000005f, asfloat(v57))); // 0dcf8
        if (ex) v13 = asuint(vmax(asfloat(v57), asfloat(v13))); // 0dd00
    }
    live = live || j_0dd04; j_0dd04 = false; // 0dd04
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 0dd04
        if (ex) v57 = 0x2u | v56; // 0dd0c
        m8 = ex && (asfloat(v13) < asfloat(v14)); // 0dd10
        vcc = ex && m70; scc = vcc; // 0dd18
        if (ex) v61 = m8 ? v57 : v56; // 0dd1c
        if (ex) v57 = asuint(fmad(asfloat(s40), asfloat(v39), asfloat(s24))); // 0dd28
        if (ex) v56 = asuint(fmad(asfloat(s41), asfloat(v42), asfloat(s25))); // 0dd30
        if (ex) v58 = asuint(fmad(asfloat(s42), asfloat(v33), asfloat(s26))); // 0dd38
        if (ex) v14 = asuint(vmax(abs(asfloat(v57)), abs(asfloat(v56)))); // 0dd40
        j_0dd6c = j_0dd6c || (!vcc); live = !(!vcc); // 0dd48
    }
    if (live) {
        if (ex) v59 = asuint(fadd(-0.5f, asfloat(v58))); // 0dd4c
        if (ex) v59 = asuint(fadd(-0.4f, abs(asfloat(v59)))); // 0dd50
        if (ex) v59 = asuint(vmax(0.0f, asfloat(v59))); // 0dd5c
        if (ex) v59 = asuint(mul_legacy(5.0000005f, asfloat(v59))); // 0dd60
        if (ex) v14 = asuint(vmax(asfloat(v59), asfloat(v14))); // 0dd68
    }
    live = live || j_0dd6c; j_0dd6c = false; // 0dd6c
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 0dd6c
        if (ex) v59 = s30; // 0dd74
        if (ex) v62 = 0x4u | v61; // 0dd78
        vcc = ex && (asfloat(v14) < asfloat(v52)); // 0dd7c
        if (ex) v60 = asuint(fmad(asfloat(s44), asfloat(v39), asfloat(s28))); // 0dd84
        if (ex) v39 = asuint(fmad(asfloat(s45), asfloat(v42), asfloat(s29))); // 0dd8c
        if (ex) v42 = vcc ? v62 : v61; // 0dd94
        if (ex) v59 = asuint(fmad(asfloat(s46), asfloat(v33), asfloat(v59))); // 0dd98
        vcc = ex && m70; scc = vcc; // 0dd9c
        if (ex) v33 = asuint(vmax(abs(asfloat(v60)), abs(asfloat(v39)))); // 0dda0
        j_0ddcc = j_0ddcc || (!vcc); live = !(!vcc); // 0dda8
    }
    if (live) {
        if (ex) v52 = asuint(fadd(-0.5f, asfloat(v59))); // 0ddac
        if (ex) v52 = asuint(fadd(-0.4f, abs(asfloat(v52)))); // 0ddb0
        if (ex) v52 = asuint(vmax(0.0f, asfloat(v52))); // 0ddbc
        if (ex) v52 = asuint(mul_legacy(5.0000005f, asfloat(v52))); // 0ddc0
        if (ex) v33 = asuint(vmax(asfloat(v52), asfloat(v33))); // 0ddc8
    }
    live = live || j_0ddcc; j_0ddcc = false; // 0ddcc
    if (live) {
        if (ex) v52 = firstbitlow(v42); // 0dddc
        if (ex) v42 = asuint(fadd(-35.0f, asfloat(v32))); // 0dde0
        if (ex) v64 = asuint(rcp_(asfloat(s48))); // 0ddf0
        if (ex) v61 = 0x9u + v52; // 0ddf4
        if (ex) v63 = asuint(saturate(mul_legacy(-0.05f, asfloat(v42)))); // 0ddf8
        m10 = ex && (0x1u == v52); // 0de04
        m12 = ex && (0x2u == v52); // 0de0c
        if (ex) v62 = asuint(float(int(v52))); // 0de14
        vcc = ex && (0x3u == v52); // 0de18
        if (ex) v38 = m10 ? v53 : v38; // 0de1c
        if (ex) v51 = m10 ? v54 : v51; // 0de24
        if (ex) v40 = m10 ? v55 : v40; // 0de2c
        if (ex) v65 = asuint(fadd(asfloat(v62), asfloat(v62))); // 0de34
        if (ex) v53 = asuint(fadd(0.5f, asfloat(v62))); // 0de38
        if (ex) v38 = m12 ? v56 : v38; // 0de3c
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 0de48
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v61 * 16u + 8u); v42 = view_dword(w, 0u); } // 0de50
        { uint2 w = cbv_at(e_1_e0, 272u); s20 = view_dword(w, 0u); s21 = view_dword(w, 1u); s22 = view_dword(w, 2u); s23 = view_dword(w, 3u); s24 = view_dword(w, 4u); s25 = view_dword(w, 5u); s26 = view_dword(w, 6u); s27 = view_dword(w, 7u); } // 0de58
        { uint2 w = cbv_at(e_1_e0, 304u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 0de64
        { uint2 w = cbv_at(e_1_120, 292u); s8 = view_dword(w, 0u); } // 0de6c
        m16 = ex && (0x0u == v52); // 0de78
        if (ex) v51 = m12 ? v57 : v51; // 0de80
        if (ex) v40 = m12 ? v58 : v40; // 0de88
        if (ex) v39 = vcc ? v39 : v38; // 0de90
        if (ex) v54 = asuint(fmad(asfloat(v65), asfloat(v63), 1.0f)); // 0de94
        if (ex) v55 = vcc ? v60 : v51; // 0de9c
        if (ex) v51 = vcc ? v59 : v40; // 0dea0
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v39))); // 0dea4
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 0dea8
        if (ex) v52 = asuint(mul_legacy(asfloat(s33), asfloat(v25))); // 0deb0
        if (ex) v40 = s21; // 0deb4
        if (ex) v38 = s25; // 0deb8
        if (ex) v56 = s29; // 0debc
        if (ex) v52 = asuint(fmad(asfloat(s32), asfloat(v24), asfloat(v52))); // 0dec0
        if (ex) v54 = asuint(mul_legacy(asfloat(v54), asfloat(v37))); // 0dec4
        if (ex) v40 = m10 ? v40 : s20; // 0dec8
        if (ex) v57 = m10 ? v38 : s24; // 0ded0
        if (ex) v38 = asuint(fadd(0.5f, asfloat(v55))); // 0ded8
        if (ex) v52 = asuint(fmad(asfloat(s34), asfloat(v26), asfloat(v52))); // 0dedc
        if (ex) v55 = m10 ? v56 : s28; // 0dee0
        if (ex) v40 = m12 ? s22 : v40; // 0dee8
        if (ex) v56 = m12 ? s26 : v57; // 0def0
        scc = s8 != 0x0u; // 0def8
        if (ex) v57 = asuint(saturate(fadd(asfloat(v52), 1.0f))); // 0defc
        if (ex) v55 = m12 ? s30 : v55; // 0df04
        if (ex) v39 = vcc ? s23 : v40; // 0df0c
        if (ex) v56 = vcc ? s27 : v56; // 0df14
        if (ex) v40 = asuint(mul_legacy(0.25f, asfloat(v53))); // 0df1c
        if (ex) v57 = asuint(mul_legacy(asfloat(v57), asfloat(v64))); // 0df24
        if (ex) v53 = vcc ? s31 : v55; // 0df28
        m8 = ex && (0.0f < asfloat(v52)); // 0df30
        if (ex) v37 = v39; // 0df38
        m40 = scc ? ex : false; // 0df3c
        if (ex) v55 = asuint(fmad(asfloat(v57), asfloat(v56), asfloat(v39))); // 0df40
        m14 = m14 && m8; scc = m14; // 0df48
        m14 = m16 && m14; scc = m14; // 0df4c
        if (ex) v53 = asuint(vmin(asfloat(v55), asfloat(v53))); // 0df50
        if (ex) v51 = asuint(fmad(fneg(asfloat(v54)), asfloat(v42), asfloat(v51))); // 0df58
        if (ex) v54 = v6; // 0df60
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 0df64
        if (ex) v37 = asuint(fsub(1.0f, abs(asfloat(v52)))); // 0df68
        if (ex) v37 = asuint(fmad(7.0f, asfloat(v37), 2.0f)); // 0df70
        if (ex) v54 = asuint(fadd(asfloat(v37), asfloat(v6))); // 0df7c
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v39))); // 0df80
        ex = m14; // 0df84
        if (ex) v37 = asuint(fsub(asfloat(v51), asfloat(v37))); // 0df98
        if (ex) v51 = asuint(fsub(1.0f, asfloat(v15))); // 0df9c
        if (ex) v37 = asuint(fmad(fneg(asfloat(v53)), asfloat(v54), asfloat(v37))); // 0dfa0
        if (ex) v51 = asuint(saturate(mul_legacy(1.3333334f, asfloat(v51)))); // 0dfa8
        { uint2 w = cbv_at(e_0_860, 1852u); s42 = view_dword(w, 0u); } // 0dfb8
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 0dfc0
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0dfc8
        s14 = s42 & 0x3u; scc = s14 != 0u; // 0dfd4
        if (ex) v50 = asuint(fsub(asfloat(v50), asfloat(s18))); // 0dfd8
        scc = s14 != 0x0u; // 0dfdc
        m18 = scc ? ex : false; // 0dfe0
        m14 = ex && (asfloat(s31) > asfloat(v50)); // 0dfe4
        m14 = m14 && m18; scc = m14; // 0dfec
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 0dff0
        j_0e2d4 = j_0e2d4 || (!ex); live = !(!ex); // 0dff4
    }
    if (live) {
        if (ex) v52 = s30; // 0e000
        if (ex) v54 = s29; // 0e004
        if (ex) v55 = s28; // 0e008
        s18 = s42 & 0x8u; scc = s18 != 0u; // 0e00c
        scc = s18 != 0x0u; // 0e010
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 0e018
        if (ex) v53 = s34; // 0e024
        if (ex) v56 = s33; // 0e028
        if (ex) v57 = s32; // 0e02c
        j_0e1f8 = j_0e1f8 || (!scc); live = !(!scc); // 0e030
    }
    if (live) {
        if (ex) v47 = asuint(fsub(asfloat(v47), asfloat(s16))); // 0e034
        if (ex) v49 = asuint(fsub(asfloat(v49), asfloat(s17))); // 0e038
        s44 = 0x92u; // 0e044
        s45 = 0xc00000u; // 0e048
        s46 = 0x14500000u; // 0e050
        s47 = 0x0u; // 0e058
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0e060
        if (ex) v54 = asuint(mul_legacy(asfloat(s22), 0.5f)); // 0e06c
        if (ex) v55 = asuint(mul_legacy(asfloat(s23), 0.5f)); // 0e074
        if (ex) v56 = asuint(fmad(-0.5f, asfloat(s22), asfloat(v47))); // 0e07c
        if (ex) v57 = asuint(fmad(-0.5f, asfloat(s23), asfloat(v49))); // 0e084
        if (ex) v52 = asuint(rcp_(asfloat(s22))); // 0e08c
        if (ex) v56 = asuint(fsub(asfloat(v56), asfloat(s20))); // 0e090
        if (ex) v57 = asuint(fsub(asfloat(v57), asfloat(s21))); // 0e094
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 0e098
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 0e09c
        if (ex) v54 = asuint(saturate(mul_legacy(abs(asfloat(v56)), asfloat(v54)))); // 0e0a0
        if (ex) v53 = asuint(rcp_(asfloat(s23))); // 0e0a8
        if (ex) v55 = asuint(saturate(mul_legacy(abs(asfloat(v57)), asfloat(v55)))); // 0e0ac
        if (ex) v56 = asuint(rcp_(asfloat(s18))); // 0e0b4
        if (ex) v60 = asuint(vmax(asfloat(v54), asfloat(v55))); // 0e0b8
        if (ex) v54 = asuint(fsub(asfloat(v47), asfloat(s20))); // 0e0bc
        if (ex) v55 = asuint(fsub(asfloat(v49), asfloat(s21))); // 0e0c0
        if (ex) v47 = asuint(fsub(asfloat(v47), asfloat(s16))); // 0e0cc
        if (ex) v57 = asuint(rcp_(asfloat(s19))); // 0e0d0
        if (ex) v61 = asuint(mul_legacy(asfloat(v54), asfloat(v52))); // 0e0d4
        if (ex) v62 = asuint(fmad(fneg(asfloat(v55)), asfloat(v53), 1.0f)); // 0e0d8
        if (ex) v49 = asuint(fsub(asfloat(v49), asfloat(s17))); // 0e0e0
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v56))); // 0e0e4
        if (ex) v60 = asuint(fadd(-0.8f, asfloat(v60))); // 0e0e8
        if (ex) v49 = asuint(fmad(fneg(asfloat(v49)), asfloat(v57), 1.0f)); // 0e0f0
        if (ex) v60 = asuint(saturate(mul_legacy(5.0000005f, asfloat(v60)))); // 0e0f8
        if (ex) v63 = asuint(fadd(fmul(-2.0f, asfloat(v60)), 3.0f)); // 0e104
        if (ex) v60 = asuint(mul_legacy(asfloat(v60), asfloat(v60))); // 0e10c
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v52 = asuint(t.x); v53 = asuint(t.y); v54 = asuint(t.z); v55 = asuint(t.w); } // 0e114
        if (ex) v60 = asuint(mul_legacy(asfloat(v60), asfloat(v63))); // 0e12c
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v47), asfloat(v49)), 0.0f); v56 = asuint(t.x); v57 = asuint(t.y); v58 = asuint(t.z); v59 = asuint(t.w); } // 0e134
        if (ex) v56 = asuint(fsub(asfloat(v56), asfloat(v52))); // 0e150
        if (ex) v57 = asuint(fsub(asfloat(v57), asfloat(v53))); // 0e154
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(v54))); // 0e158
        if (ex) v59 = asuint(fsub(asfloat(v59), asfloat(v55))); // 0e15c
        if (ex) v63 = asuint(fmad(asfloat(v60), asfloat(v56), asfloat(v52))); // 0e160
        if (ex) v64 = asuint(fmad(asfloat(v60), asfloat(v57), asfloat(v53))); // 0e168
        if (ex) v65 = asuint(fmad(asfloat(v60), asfloat(v58), asfloat(v54))); // 0e170
        if (ex) v66 = asuint(fmad(asfloat(v60), asfloat(v59), asfloat(v55))); // 0e178
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v52 = asuint(t.x); v53 = asuint(t.y); v54 = asuint(t.z); v55 = asuint(t.w); } // 0e184
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v47), asfloat(v49)), 0.0f); v56 = asuint(t.x); v57 = asuint(t.y); v58 = asuint(t.z); v59 = asuint(t.w); } // 0e1a0
        if (ex) v47 = asuint(fsub(asfloat(v56), asfloat(v52))); // 0e1b0
        if (ex) v49 = asuint(fsub(asfloat(v57), asfloat(v53))); // 0e1b4
        if (ex) v56 = asuint(fsub(asfloat(v58), asfloat(v54))); // 0e1b8
        if (ex) v57 = asuint(fsub(asfloat(v59), asfloat(v55))); // 0e1bc
        if (ex) v47 = asuint(fmad(asfloat(v60), asfloat(v47), asfloat(v52))); // 0e1c0
        if (ex) v49 = asuint(fmad(asfloat(v60), asfloat(v49), asfloat(v53))); // 0e1c8
        if (ex) v52 = asuint(fmad(asfloat(v60), asfloat(v56), asfloat(v54))); // 0e1d0
        if (ex) v58 = asuint(fmad(asfloat(v60), asfloat(v57), asfloat(v55))); // 0e1d8
        if (ex) v57 = asuint(mul_legacy(asfloat(v63), asfloat(v66))); // 0e1e0
        if (ex) v56 = asuint(mul_legacy(asfloat(v64), asfloat(v66))); // 0e1e4
        if (ex) v53 = asuint(mul_legacy(asfloat(v65), asfloat(v66))); // 0e1e8
        if (ex) v55 = asuint(mul_legacy(asfloat(v47), asfloat(v58))); // 0e1ec
        if (ex) v54 = asuint(mul_legacy(asfloat(v49), asfloat(v58))); // 0e1f0
        if (ex) v52 = asuint(mul_legacy(asfloat(v52), asfloat(v58))); // 0e1f4
    }
    live = live || j_0e1f8; j_0e1f8 = false; // 0e1f8
    if (live) {
        s16 = s42 & 0x28u; scc = s16 != 0u; // 0e1f8
        scc = s16 == 0x28u; // 0e1fc
        j_0e21c = j_0e21c || (!scc); live = !(!scc); // 0e200
    }
    if (live) {
        if (ex) v57 = asuint(mul_legacy(asfloat(s32), asfloat(v57))); // 0e204
        if (ex) v56 = asuint(mul_legacy(asfloat(s33), asfloat(v56))); // 0e208
        if (ex) v53 = asuint(mul_legacy(asfloat(s34), asfloat(v53))); // 0e20c
        if (ex) v55 = asuint(mul_legacy(asfloat(s28), asfloat(v55))); // 0e210
        if (ex) v54 = asuint(mul_legacy(asfloat(s29), asfloat(v54))); // 0e214
        if (ex) v52 = asuint(mul_legacy(asfloat(s30), asfloat(v52))); // 0e218
    }
    live = live || j_0e21c; j_0e21c = false; // 0e21c
    if (live) {
        s16 = s42 & 0x10u; scc = s16 != 0u; // 0e21c
        scc = s16 != 0x0u; // 0e220
        j_0e270 = j_0e270 || (!scc); live = !(!scc); // 0e224
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0e234
        if (ex) v47 = asuint(fsub(asfloat(s16), asfloat(v57))); // 0e240
        if (ex) v49 = asuint(fsub(asfloat(s17), asfloat(v56))); // 0e244
        if (ex) v58 = asuint(fsub(asfloat(s18), asfloat(v53))); // 0e248
        if (ex) v59 = asuint(fsub(asfloat(s20), asfloat(v55))); // 0e24c
        if (ex) v60 = asuint(fsub(asfloat(s21), asfloat(v54))); // 0e250
        if (ex) v61 = asuint(fsub(asfloat(s22), asfloat(v52))); // 0e254
        if (ex) v57 = asuint(fmad(asfloat(s19), asfloat(v47), asfloat(v57))); // 0e258
        if (ex) v56 = asuint(fmad(asfloat(s19), asfloat(v49), asfloat(v56))); // 0e25c
        if (ex) v53 = asuint(fmad(asfloat(s19), asfloat(v58), asfloat(v53))); // 0e260
        if (ex) v55 = asuint(fmad(asfloat(s19), asfloat(v59), asfloat(v55))); // 0e264
        if (ex) v54 = asuint(fmad(asfloat(s19), asfloat(v60), asfloat(v54))); // 0e268
        if (ex) v52 = asuint(fmad(asfloat(s19), asfloat(v61), asfloat(v52))); // 0e26c
    }
    live = live || j_0e270; j_0e270 = false; // 0e270
    if (live) {
        if (ex) v47 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 0e278
        if (ex) v49 = asuint(vmax(asfloat(v55), asfloat(v57))); // 0e284
        if (ex) v54 = asuint(vmax(asfloat(v54), asfloat(v56))); // 0e288
        if (ex) v52 = asuint(vmax(asfloat(v52), asfloat(v53))); // 0e28c
        if (ex) v50 = asuint(fsub(asfloat(s31), asfloat(v50))); // 0e290
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 0e294
        if (ex) v49 = asuint(fadd(asfloat(v54), asfloat(v49))); // 0e298
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 0e29c
        if (ex) v47 = asuint(mul_legacy(asfloat(v50), asfloat(v47))); // 0e2a0
        if (ex) v49 = asuint(mul_legacy(-1.442695f, asfloat(v49))); // 0e2a4
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 0e2b0
        if (ex) v47 = asuint(vmax(0.0f, asfloat(v47))); // 0e2b8
        if (ex) v47 = asuint(mul_legacy(asfloat(v49), asfloat(v47))); // 0e2bc
        if (ex) v47 = asuint(mul_legacy(asfloat(s16), asfloat(v47))); // 0e2c4
        if (ex) v47 = asuint(exp2_(asfloat(v47))); // 0e2c8
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v47))); // 0e2cc
        if (ex) v51 = asuint(vmax(asfloat(v51), asfloat(v47))); // 0e2d0
    }
    live = live || j_0e2d4; j_0e2d4 = false; // 0e2d4
    if (live) {
        ex = m14; // 0e2d4
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0e2e0
        if (ex) v47 = asuint(saturate(vmax(asfloat(v51), asfloat(v51)))); // 0e2e8
        if (ex) v50 = 0x8u & v27; // 0e2f0
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 0e2f8
        if (ex) v46 = m10 ? s21 : v46; // 0e300
        if (ex) v47 = asuint(fmad(asfloat(s17), asfloat(v47), asfloat(s16))); // 0e308
        if (ex) v46 = m12 ? s22 : v46; // 0e310
        if (ex) v46 = vcc ? s23 : v46; // 0e318
        if (ex) v49 = s24; // 0e324
        if (ex) v49 = m10 ? s25 : v49; // 0e328
        m10 = ex; // 0e330
        if (ex) v49 = m12 ? s26 : v49; // 0e334
        if (ex) v49 = vcc ? s27 : v49; // 0e33c
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v49))); // 0e344
        if (ex) v49 = 0x3f800000u; // 0e348
        ex = ex && (0x0u == v50); // 0e34c
        j_0e370 = j_0e370 || (!ex); live = !(!ex); // 0e350
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v48, v43), 0)); v49 = asuint(t.x); } // 0e364
    }
    live = live || j_0e370; j_0e370 = false; // 0e370
    if (live) {
        ex = m10; // 0e370
        if (ex) v43 = 0x0u; // 0e374
        m10 = ex; // 0e378
        ex = ex && (0.0f < asfloat(v49)); // 0e380
        j_0e3ac = j_0e3ac || (!ex); live = !(!ex); // 0e384
    }
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 0e388
        if (ex) v43 = asuint(fadd(asfloat(s14), -1.0f)); // 0e394
        if (ex) v43 = asuint(fmad(asfloat(v43), asfloat(v49), 1.0f)); // 0e39c
        if (ex) v46 = asuint(mul_legacy(asfloat(v43), asfloat(v46))); // 0e3a4
        if (ex) v43 = v49; // 0e3a8
    }
    live = live || j_0e3ac; j_0e3ac = false; // 0e3ac
    if (live) {
        ex = m10; // 0e3ac
        m10 = ex && (2.0f > asfloat(v46)); // 0e3b0
        m26 = vcc || m10; scc = m26; // 0e3b8
        vcc = ex && m40; scc = vcc; // 0e3bc
        if (ex) v49 = m26 ? 0x1u : 0x0u; // 0e3c0
        if (ex) v51 = v49; // 0e3c8
        j_0e448 = j_0e448 || (!vcc); live = !(!vcc); // 0e3cc
    }
    if (live) {
        if (ex) v48 = 0xffffffffu; // 0e3d0
        m10 = m26 != true; scc = m10; // 0e3d4
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 0e3d8
        j_0e438 = j_0e438 || (!ex); live = !(!ex); // 0e3dc
    }
    if (live) {
        s20 = 0x92u; // 0e3e8
        s21 = 0xc00000u; // 0e3ec
        s22 = 0x14000000u; // 0e3f4
        s23 = 0x0u; // 0e3f8
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v38), asfloat(v40)), 0.0f); v50 = asuint(t.x); v51 = asuint(t.y); } // 0e400
        if (ex) v48 = asuint(fsub(asfloat(v37), asfloat(v50))); // 0e410
        if (ex) v50 = asuint(fmad(0.5f, asfloat(v42), asfloat(v51))); // 0e414
        if (ex) v48 = asuint(mul_legacy(asfloat(v48), asfloat(v47))); // 0e41c
        vcc = ex && (asfloat(v37) > asfloat(v50)); // 0e420
        m10 = ex && (!(2.0f < asfloat(v48))); // 0e424
        m10 = m10 || vcc; scc = m10; // 0e42c
        if (ex) v48 = m10 ? 0xffffffffu : 0x0u; // 0e430
    }
    live = live || j_0e438; j_0e438 = false; // 0e438
    if (live) {
        ex = m24; // 0e438
        vcc = ex && (0xffffffffu == v48); // 0e43c
        if (ex) v51 = vcc ? 0x1u : 0x0u; // 0e440
    }
    live = live || j_0e448; j_0e448 = false; // 0e448
    if (live) {
        if (ex) v48 = asuint(mul_legacy(0.25f, asfloat(v45))); // 0e450
        if (ex) v50 = asuint(mul_legacy(0.5f, asfloat(v44))); // 0e458
        if (ex) v52 = asuint(fadd(asfloat(v45), asfloat(v45))); // 0e45c
        if (ex) v54 = asuint(mul_legacy(-0.125f, asfloat(v44))); // 0e460
        if (ex) v55 = asuint(mul_legacy(0.5f, asfloat(v45))); // 0e468
        if (ex) v48 = asuint(fmad(asfloat(s51), asfloat(v48), asfloat(v40))); // 0e46c
        if (ex) v50 = asuint(fmad(asfloat(s51), asfloat(v50), asfloat(v40))); // 0e474
        if (ex) v52 = asuint(fmad(asfloat(s50), asfloat(v52), asfloat(v38))); // 0e47c
        if (ex) v53 = asuint(fmad(asfloat(s50), fneg(asfloat(v44)), asfloat(v38))); // 0e484
        s23 = 0x0u; // 0e48c
        s22 = 0x18500000u; // 0e490
        s21 = 0xc00000u; // 0e498
        s20 = 0x3092u; // 0e4a0
        if (ex) v55 = asuint(fmad(asfloat(s50), asfloat(v55), asfloat(v38))); // 0e4a4
        if (ex) v54 = asuint(fmad(asfloat(s51), asfloat(v54), asfloat(v40))); // 0e4ac
        m28 = ex; // 0e4b4
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v53), asfloat(v48)), asfloat(v37)), 0.0f, 0.0f, 0.0f); v48 = asuint(t.x); } // 0e4bc
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v52), asfloat(v50)), asfloat(v37)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 0e4c8
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v55), asfloat(v54)), asfloat(v37)), 0.0f, 0.0f, 0.0f); v52 = asuint(t.x); } // 0e4d4
        if (ex) v48 = asuint(fadd(asfloat(v50), asfloat(v48))); // 0e4e4
        if (ex) v50 = asuint(fadd(asfloat(v48), asfloat(v52))); // 0e4ec
        if (ex) v48 = asuint(mul_legacy(0.33333334f, asfloat(v50))); // 0e4f0
        ex = ex && (0x0u == v51); // 0e4f8
        j_0ea9c = j_0ea9c || (!ex); live = !(!ex); // 0e4fc
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v48)); // 0e500
        if (ex) v51 = 0x0u; // 0e508
        m10 = m8 != true; scc = m10; // 0e50c
        m10 = m10 || vcc; scc = m10; // 0e510
        { bool t = m10; m30 = ex; ex = ex && t; scc = ex; } // 0e514
        j_0ea94 = j_0ea94 || (!ex); live = !(!ex); // 0e518
    }
    if (live) {
        if (ex) v45 = asuint(mul_legacy(asfloat(v46), asfloat(v45))); // 0e51c
        if (ex) v44 = asuint(mul_legacy(asfloat(v46), asfloat(v44))); // 0e520
        if (ex) v51 = v38; // 0e52c
        if (ex) v54 = v40; // 0e530
        if (ex) v52 = asuint(mul_legacy(asfloat(s50), asfloat(v45))); // 0e534
        if (ex) v53 = asuint(mul_legacy(asfloat(v44), asfloat(v34))); // 0e538
        if (ex) v44 = asuint(mul_legacy(asfloat(s50), asfloat(v44))); // 0e53c
        if (ex) v45 = asuint(mul_legacy(asfloat(v45), asfloat(v34))); // 0e540
        if (ex) v58 = v38; // 0e544
        if (ex) v55 = asuint(mul_legacy(0.9238795f, asfloat(v52))); // 0e548
        if (ex) v56 = asuint(mul_legacy(0.9238795f, asfloat(v53))); // 0e550
        if (ex) v57 = asuint(mul_legacy(0.9238795f, asfloat(v44))); // 0e558
        s20 = 0x92u; // 0e560
        s21 = 0xc00000u; // 0e564
        if (ex) v55 = asuint(fmad(0.38268343f, asfloat(v44), fneg(asfloat(v55)))); // 0e56c
        if (ex) v56 = asuint(fmad(0.38268343f, asfloat(v45), asfloat(v56))); // 0e578
        s22 = 0x14000000u; // 0e580
        s23 = 0x0u; // 0e584
        if (ex) v59 = v40; // 0e588
        if (ex) v51 = asuint(fmad(0.081189886f, asfloat(v55), asfloat(v51))); // 0e58c
        if (ex) v55 = asuint(mul_legacy(0.9238795f, asfloat(v45))); // 0e594
        if (ex) v54 = asuint(fmad(0.081189886f, asfloat(v56), asfloat(v54))); // 0e59c
        if (ex) v56 = asuint(fmad(0.38268343f, asfloat(v52), fneg(asfloat(v57)))); // 0e5a4
        if (ex) v57 = asuint(mul_legacy(0.92387974f, asfloat(v44))); // 0e5b0
        if (ex) v61 = v38; // 0e5b8
        if (ex) v55 = asuint(fmad(-0.38268343f, asfloat(v53), fneg(asfloat(v55)))); // 0e5bc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v54)), 0.0f); v51 = asuint(t.x); } // 0e5cc
        if (ex) v54 = v40; // 0e5d8
        if (ex) v58 = asuint(fmad(0.17469282f, asfloat(v56), asfloat(v58))); // 0e5dc
        if (ex) v56 = v57; // 0e5e4
        if (ex) v62 = v40; // 0e5e8
        if (ex) v63 = v38; // 0e5ec
        if (ex) v54 = asuint(fmad(0.17469282f, asfloat(v55), asfloat(v54))); // 0e5f0
        if (ex) v55 = v38; // 0e5f8
        if (ex) v56 = asuint(fmad(0.38268298f, asfloat(v52), asfloat(v56))); // 0e5fc
        if (ex) v64 = v40; // 0e604
        if (ex) v65 = v40; // 0e608
        if (ex) v57 = asuint(fmad(-0.38268295f, asfloat(v52), fneg(asfloat(v57)))); // 0e60c
        if (ex) v50 = asuint(mul_legacy(0.00032552084f, asfloat(v50))); // 0e618
        if (ex) v55 = asuint(fmad(0.28937906f, asfloat(v56), asfloat(v55))); // 0e620
        if (ex) v56 = asuint(mul_legacy(0.38268298f, asfloat(v53))); // 0e628
        if (ex) v50 = m8 ? 0x3a800000u : v50; // 0e630
        if (ex) v56 = asuint(fmad(0.92387974f, asfloat(v45), fneg(asfloat(v56)))); // 0e63c
        if (ex) v59 = asuint(fmad(0.28937906f, asfloat(v56), asfloat(v59))); // 0e648
        if (ex) v56 = asuint(mul_legacy(0.3826839f, asfloat(v44))); // 0e650
        if (ex) v60 = asuint(fmad(-0.9238793f, asfloat(v52), fneg(asfloat(v56)))); // 0e658
        if (ex) v56 = asuint(fmad(0.9238793f, asfloat(v52), asfloat(v56))); // 0e664
        if (ex) v61 = asuint(fmad(0.421875f, asfloat(v60), asfloat(v61))); // 0e66c
        if (ex) v60 = asuint(mul_legacy(0.3826839f, asfloat(v45))); // 0e674
        if (ex) v60 = asuint(fmad(0.9238793f, asfloat(v53), fneg(asfloat(v60)))); // 0e67c
        if (ex) v62 = asuint(fmad(0.421875f, asfloat(v60), asfloat(v62))); // 0e688
        if (ex) v60 = asuint(mul_legacy(0.38268384f, asfloat(v44))); // 0e690
        if (ex) v60 = asuint(fmad(0.9238794f, asfloat(v52), fneg(asfloat(v60)))); // 0e698
        if (ex) v63 = asuint(fmad(0.5700449f, asfloat(v60), asfloat(v63))); // 0e6a4
        if (ex) v60 = asuint(mul_legacy(0.38268384f, asfloat(v45))); // 0e6ac
        if (ex) v60 = asuint(fmad(-0.9238794f, asfloat(v53), fneg(asfloat(v60)))); // 0e6b4
        if (ex) v64 = asuint(fmad(0.5700449f, asfloat(v60), asfloat(v64))); // 0e6c0
        if (ex) v60 = asuint(mul_legacy(0.3826839f, asfloat(v52))); // 0e6c8
        if (ex) v52 = asuint(mul_legacy(0.9238793f, asfloat(v53))); // 0e6d0
        if (ex) v44 = asuint(fmad(0.9238793f, asfloat(v44), fneg(asfloat(v60)))); // 0e6d8
        if (ex) v60 = v38; // 0e6e4
        if (ex) v60 = asuint(fmad(0.7323776f, asfloat(v44), asfloat(v60))); // 0e6e8
        if (ex) v44 = asuint(mul_legacy(0.3826839f, asfloat(v53))); // 0e6f0
        if (ex) v44 = asuint(fmad(0.9238793f, asfloat(v45), asfloat(v44))); // 0e6f8
        if (ex) v65 = asuint(fmad(0.7323776f, asfloat(v44), asfloat(v65))); // 0e700
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v54)), 0.0f); v44 = asuint(t.x); } // 0e708
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v55), asfloat(v59)), 0.0f); v54 = asuint(t.x); } // 0e714
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v55 = asuint(t.x); } // 0e720
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v58 = asuint(t.x); } // 0e72c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v65)), 0.0f); v59 = asuint(t.x); } // 0e738
        if (ex) v60 = v38; // 0e744
        if (ex) v61 = v40; // 0e748
        if (ex) v62 = v37; // 0e74c
        if (ex) v63 = v37; // 0e750
        if (ex) v64 = v37; // 0e754
        if (ex) v60 = asuint(fmad(0.90773046f, asfloat(v57), asfloat(v60))); // 0e758
        if (ex) v57 = asuint(mul_legacy(0.92387974f, asfloat(v45))); // 0e760
        if (ex) v45 = asuint(fmad(0.3826839f, asfloat(v45), fneg(asfloat(v52)))); // 0e768
        if (ex) v52 = v38; // 0e774
        if (ex) v65 = v37; // 0e778
        if (ex) v57 = asuint(fmad(0.38268295f, asfloat(v53), fneg(asfloat(v57)))); // 0e77c
        if (ex) v53 = v40; // 0e788
        if (ex) v52 = asuint(fmad(1.0952f, asfloat(v56), asfloat(v52))); // 0e78c
        if (ex) v56 = v37; // 0e794
        if (ex) v61 = asuint(fmad(0.90773046f, asfloat(v57), asfloat(v61))); // 0e798
        if (ex) v53 = asuint(fmad(1.0952f, asfloat(v45), asfloat(v53))); // 0e7a0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v57 = asuint(t.x); } // 0e7a8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v53)), 0.0f); v45 = asuint(t.x); } // 0e7b4
        if (ex) v52 = asuint(fmul(fmad(asfloat(v43), 0.5f, 0.5f), 2.0f)); // 0e7c0
        if (ex) v53 = v37; // 0e7c8
        if (ex) v60 = v37; // 0e7cc
        if (ex) v61 = v37; // 0e7d0
        if (ex) v52 = asuint(mul_legacy(asfloat(v46), asfloat(v52))); // 0e7d4
        if (ex) v52 = asuint(mul_legacy(asfloat(v52), asfloat(v39))); // 0e7d8
        if (ex) v53 = asuint(fmad(-0.081189886f, asfloat(v52), asfloat(v53))); // 0e7dc
        if (ex) v56 = asuint(fmad(-0.17469282f, asfloat(v52), asfloat(v56))); // 0e7e4
        if (ex) v60 = asuint(fmad(-0.28937906f, asfloat(v52), asfloat(v60))); // 0e7ec
        if (ex) v61 = asuint(fmad(-0.421875f, asfloat(v52), asfloat(v61))); // 0e7f4
        if (ex) v62 = asuint(fmad(-0.5700449f, asfloat(v52), asfloat(v62))); // 0e7fc
        if (ex) v63 = asuint(fmad(-0.7323776f, asfloat(v52), asfloat(v63))); // 0e804
        if (ex) v64 = asuint(fmad(-0.90773046f, asfloat(v52), asfloat(v64))); // 0e80c
        if (ex) v65 = asuint(fmad(-1.0952f, asfloat(v52), asfloat(v65))); // 0e814
        m22 = ex && (asfloat(v53) > asfloat(v51)); // 0e820
        if (ex) v52 = m22 ? 0x3f6b3724u : 0x0u; // 0e828
        if (ex) v51 = asuint(mul_legacy(asfloat(v52), asfloat(v51))); // 0e834
        m18 = ex && (asfloat(v56) > asfloat(v44)); // 0e83c
        m20 = ex && (asfloat(v60) > asfloat(v54)); // 0e848
        m12 = ex && (asfloat(v61) > asfloat(v55)); // 0e854
        m10 = ex && (asfloat(v62) > asfloat(v58)); // 0e860
        vcc = ex && (asfloat(v63) > asfloat(v59)); // 0e86c
        if (ex) v53 = m18 ? 0x3f534755u : 0x0u; // 0e870
        if (ex) v51 = asuint(fmad(asfloat(v53), asfloat(v44), asfloat(v51))); // 0e87c
        if (ex) v44 = asuint(fadd(asfloat(v53), asfloat(v52))); // 0e880
        if (ex) v52 = m20 ? 0x3f35eb41u : 0x0u; // 0e884
        if (ex) v53 = m10 ? 0x3edc2314u : 0x0u; // 0e890
        if (ex) v51 = asuint(fmad(asfloat(v52), asfloat(v54), asfloat(v51))); // 0e89c
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v52))); // 0e8a0
        if (ex) v52 = m12 ? 0x3f140000u : 0x0u; // 0e8a4
        if (ex) v54 = vcc ? 0x3e8905ceu : 0x0u; // 0e8b0
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v52))); // 0e8bc
        if (ex) v51 = asuint(fmad(asfloat(v52), asfloat(v55), asfloat(v51))); // 0e8c0
        m14 = ex && (asfloat(v64) > asfloat(v57)); // 0e8c8
        m16 = ex && (asfloat(v65) > asfloat(v45)); // 0e8d4
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v53))); // 0e8dc
        if (ex) v51 = asuint(fmad(asfloat(v53), asfloat(v58), asfloat(v51))); // 0e8e0
        if (ex) v52 = m14 ? 0x3dbcf7d0u : 0x0u; // 0e8e4
        if (ex) v55 = m16 ? 0xbdc2f830u : 0x0u; // 0e8f0
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v54))); // 0e8fc
        if (ex) v51 = asuint(fmad(asfloat(v54), asfloat(v59), asfloat(v51))); // 0e900
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v52))); // 0e904
        if (ex) v51 = asuint(fmad(asfloat(v52), asfloat(v57), asfloat(v51))); // 0e908
        if (ex) v44 = asuint(fadd(asfloat(v44), asfloat(v55))); // 0e90c
        if (ex) v51 = asuint(fmad(asfloat(v55), asfloat(v45), asfloat(v51))); // 0e910
        if (ex) v53 = asuint(vmax(1e-05f, asfloat(v44))); // 0e914
        m24 = ex && ((0.0f < asfloat(v44)) || (0.0f > asfloat(v44))); // 0e91c
        if (ex) v52 = asuint(rcp_(asfloat(v53))); // 0e924
        if (ex) v45 = asuint(fmad(asfloat(v52), fneg(asfloat(v51)), asfloat(v37))); // 0e928
        if (ex) v51 = asuint(rcp_(asfloat(v46))); // 0e930
        if (ex) v45 = asuint(mul_legacy(asfloat(v45), asfloat(v47))); // 0e934
        if (ex) v44 = m24 ? v45 : 0x0u; // 0e938
        if (ex) v44 = asuint(saturate(mul_legacy(asfloat(v44), asfloat(v51)))); // 0e940
        if (ex) v44 = asuint(vmax(0.03125f, asfloat(v44))); // 0e948
        if (ex) v45 = asuint(mul_legacy(asfloat(v44), asfloat(v44))); // 0e950
        if (ex) v44 = asuint(saturate(mul_legacy(3.0f, asfloat(v44)))); // 0e954
        if (ex) v51 = asuint(vmin(0.0065917973f, asfloat(v45))); // 0e960
        if (ex) v52 = asuint(vmin(0.030517584f, asfloat(v45))); // 0e968
        if (ex) v53 = asuint(vmin(0.08374024f, asfloat(v45))); // 0e970
        if (ex) v54 = asuint(vmin(0.17797852f, asfloat(v45))); // 0e978
        if (ex) v44 = asuint(mul_legacy(asfloat(v44), asfloat(v43))); // 0e980
        if (ex) v51 = asuint(saturate(fadd(-0.0009765625f, asfloat(v51)))); // 0e984
        if (ex) v52 = asuint(saturate(fadd(-0.0065917973f, asfloat(v52)))); // 0e990
        if (ex) v53 = asuint(saturate(fadd(-0.030517584f, asfloat(v53)))); // 0e99c
        if (ex) v54 = asuint(saturate(fadd(-0.08374024f, asfloat(v54)))); // 0e9a8
        if (ex) v51 = m22 ? 0x0u : v51; // 0e9b4
        if (ex) v52 = m18 ? 0x0u : v52; // 0e9bc
        if (ex) v53 = m20 ? 0x0u : v53; // 0e9c4
        if (ex) v54 = m12 ? 0x0u : v54; // 0e9cc
        if (ex) v50 = asuint(fadd(asfloat(v51), asfloat(v50))); // 0e9d4
        if (ex) v51 = asuint(vmin(0.32495117f, asfloat(v45))); // 0e9d8
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v52))); // 0e9e0
        if (ex) v52 = asuint(vmin(0.53637695f, asfloat(v45))); // 0e9e4
        if (ex) v51 = asuint(saturate(fadd(-0.17797852f, asfloat(v51)))); // 0e9ec
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v53))); // 0e9f8
        if (ex) v53 = asuint(vmin(0.8239746f, asfloat(v45))); // 0e9fc
        if (ex) v52 = asuint(saturate(fadd(-0.32495117f, asfloat(v52)))); // 0ea04
        if (ex) v51 = m10 ? 0x0u : v51; // 0ea10
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v54))); // 0ea18
        if (ex) v53 = asuint(saturate(fadd(-0.53637695f, asfloat(v53)))); // 0ea1c
        if (ex) v54 = asuint(vmin(1.1994629f, asfloat(v45))); // 0ea28
        if (ex) v52 = vcc ? 0x0u : v52; // 0ea30
        if (ex) v45 = asuint(rcp_(asfloat(v45))); // 0ea38
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v51))); // 0ea3c
        if (ex) v53 = m14 ? 0x0u : v53; // 0ea40
        if (ex) v51 = asuint(saturate(fadd(-0.8239746f, asfloat(v54)))); // 0ea48
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v52))); // 0ea54
        if (ex) v51 = m16 ? 0x0u : v51; // 0ea58
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v53))); // 0ea60
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v51))); // 0ea64
        if (ex) v45 = asuint(mul_legacy(asfloat(v50), asfloat(v45))); // 0ea68
        if (ex) v48 = asuint(mul_legacy(asfloat(v45), asfloat(v48))); // 0ea6c
        if (ex) v45 = m8 ? v48 : v45; // 0ea70
        if (ex) v51 = asuint(mul_legacy(asfloat(v45), asfloat(v45))); // 0ea78
        if (ex) v45 = asuint(fmad(asfloat(v45), -2.0f, 3.0f)); // 0ea7c
        if (ex) v45 = asuint(fmad(asfloat(v51), asfloat(v45), fneg(asfloat(v51)))); // 0ea88
        if (ex) v51 = asuint(fmad(asfloat(v44), asfloat(v45), asfloat(v51))); // 0ea90
    }
    live = live || j_0ea94; j_0ea94 = false; // 0ea94
    if (live) {
        ex = m30; // 0ea94
        if (ex) v48 = v51; // 0ea98
    }
    live = live || j_0ea9c; j_0ea9c = false; // 0ea9c
    if (live) {
        ex = m28; // 0ea9c
    }
    // ---- exchange first 3: v_readfirstlane at 0eaa0 (the test that all lanes' v48 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[3u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v48;
    GroupMemoryBarrierWithGroupSync();
    uint xf_3 = xval[(gi & ~63u) + min(xfirst[3u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s10 = xf_3; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 3) // 0eaa0
        if (ex) v44 = v48; // 0eaa4
        vcc = ex && (asfloat(s10) == asfloat(v48)); // 0eaa8
        m10 = vcc != ex; scc = m10; // 0eaac
    }
    // ---- exchange count 6: s_bcnt1 of s[10:11] at 0eab0. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m10) InterlockedAdd(xcount[6u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_6 = xcount[6u * 2u + (gi >> 6u)];
    if (live) {
        s10 = xc_6; scc = s10 != 0u; // s_bcnt1 over the console wave: exchange count 6 // 0eab0
        j_0f1cc = j_0f1cc || (!scc); live = !(!scc); // 0eab4
    }
    if (live) {
        if (ex) v41 = 0x1u ^ v41; // 0eac0
        if (ex) v44 = 0x0u; // 0eac4
        vcc = ex && m40; scc = vcc; // 0eac8
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v41, v35, v44), 0)); v35 = asuint(t.x); } // 0ead0
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v36))); // 0eae0
        if (ex) v35 = asuint(fract_(asfloat(v35))); // 0eae4
        if (ex) v36 = asuint(trunc_(asfloat(v35))); // 0eae8
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0eaec
        if (ex) v36 = asuint(sin_turns(asfloat(v35))); // 0eaf0
        if (ex) v41 = asuint(cos_turns(asfloat(v35))); // 0eaf4
        j_0eb74 = j_0eb74 || (!vcc); live = !(!vcc); // 0eaf8
    }
    if (live) {
        if (ex) v35 = 0xffffffffu; // 0eafc
        m10 = m26 != true; scc = m10; // 0eb00
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 0eb04
        j_0eb64 = j_0eb64 || (!ex); live = !(!ex); // 0eb08
    }
    if (live) {
        s20 = 0x92u; // 0eb14
        s21 = 0xc00000u; // 0eb18
        s22 = 0x14000000u; // 0eb20
        s23 = 0x0u; // 0eb24
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v38), asfloat(v40)), 0.0f); v44 = asuint(t.x); v45 = asuint(t.y); } // 0eb2c
        if (ex) v35 = asuint(fsub(asfloat(v37), asfloat(v44))); // 0eb3c
        if (ex) v42 = asuint(fmad(0.5f, asfloat(v42), asfloat(v45))); // 0eb40
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v47))); // 0eb48
        vcc = ex && (asfloat(v37) > asfloat(v42)); // 0eb4c
        m10 = ex && (!(2.0f < asfloat(v35))); // 0eb50
        m10 = m10 || vcc; scc = m10; // 0eb58
        if (ex) v35 = m10 ? 0xffffffffu : 0x0u; // 0eb5c
    }
    live = live || j_0eb64; j_0eb64 = false; // 0eb64
    if (live) {
        ex = m24; // 0eb64
        vcc = ex && (0xffffffffu == v35); // 0eb68
        if (ex) v49 = vcc ? 0x1u : 0x0u; // 0eb6c
    }
    live = live || j_0eb74; j_0eb74 = false; // 0eb74
    if (live) {
        if (ex) v35 = asuint(mul_legacy(asfloat(s51), 0.5f)); // 0eb7c
        if (ex) v42 = asuint(fadd(asfloat(s50), asfloat(s50))); // 0eb84
        if (ex) v50 = asuint(mul_legacy(-0.125f, asfloat(s51))); // 0eb8c
        if (ex) v51 = asuint(mul_legacy(asfloat(s50), 0.5f)); // 0eb98
        if (ex) v44 = asuint(fmad(asfloat(v34), asfloat(v36), asfloat(v40))); // 0eba0
        if (ex) v35 = asuint(fmad(asfloat(v35), asfloat(v41), asfloat(v40))); // 0eba8
        if (ex) v42 = asuint(fmad(asfloat(v42), asfloat(v36), asfloat(v38))); // 0ebb0
        if (ex) v45 = asuint(fmad(asfloat(v41), fneg(asfloat(s50)), asfloat(v38))); // 0ebb8
        s23 = 0x0u; // 0ebc0
        s22 = 0x18500000u; // 0ebc4
        s21 = 0xc00000u; // 0ebcc
        s20 = 0x3092u; // 0ebd4
        if (ex) v51 = asuint(fmad(asfloat(v51), asfloat(v36), asfloat(v38))); // 0ebd8
        if (ex) v50 = asuint(fmad(asfloat(v50), asfloat(v41), asfloat(v40))); // 0ebe0
        m26 = ex; // 0ebe8
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v45), asfloat(v44)), asfloat(v37)), 0.0f, 0.0f, 0.0f); v44 = asuint(t.x); } // 0ebf0
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v42), asfloat(v35)), asfloat(v37)), 0.0f, 0.0f, 0.0f); v35 = asuint(t.x); } // 0ebfc
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v51), asfloat(v50)), asfloat(v37)), 0.0f, 0.0f, 0.0f); v42 = asuint(t.x); } // 0ec08
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v44))); // 0ec18
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v42))); // 0ec20
        if (ex) v44 = asuint(mul_legacy(0.33333334f, asfloat(v35))); // 0ec24
        ex = ex && (0x0u == v49); // 0ec2c
        j_0f1c8 = j_0f1c8 || (!ex); live = !(!ex); // 0ec30
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v44)); // 0ec34
        if (ex) v42 = 0x0u; // 0ec3c
        m10 = m8 != true; scc = m10; // 0ec40
        m10 = m10 || vcc; scc = m10; // 0ec44
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 0ec48
        j_0f1c0 = j_0f1c0 || (!ex); live = !(!ex); // 0ec4c
    }
    if (live) {
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v46))); // 0ec50
        if (ex) v41 = asuint(mul_legacy(asfloat(v41), asfloat(v46))); // 0ec54
        if (ex) v42 = v38; // 0ec60
        if (ex) v45 = v40; // 0ec64
        if (ex) v49 = asuint(mul_legacy(asfloat(s50), asfloat(v36))); // 0ec68
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v34))); // 0ec6c
        if (ex) v50 = asuint(mul_legacy(asfloat(s50), asfloat(v41))); // 0ec70
        if (ex) v34 = asuint(mul_legacy(asfloat(v41), asfloat(v34))); // 0ec74
        s20 = 0x92u; // 0ec78
        if (ex) v41 = asuint(mul_legacy(0.9238795f, asfloat(v49))); // 0ec7c
        if (ex) v51 = asuint(mul_legacy(0.38268343f, asfloat(v36))); // 0ec84
        if (ex) v52 = asuint(mul_legacy(0.9238795f, asfloat(v50))); // 0ec8c
        if (ex) v53 = asuint(mul_legacy(0.9238795f, asfloat(v36))); // 0ec94
        if (ex) v54 = asuint(mul_legacy(0.92387974f, asfloat(v50))); // 0ec9c
        if (ex) v41 = asuint(fmad(0.38268343f, asfloat(v50), fneg(asfloat(v41)))); // 0eca4
        if (ex) v51 = asuint(fmad(0.9238795f, asfloat(v34), asfloat(v51))); // 0ecb0
        if (ex) v52 = asuint(fmad(0.38268343f, asfloat(v49), fneg(asfloat(v52)))); // 0ecb8
        if (ex) v53 = asuint(fmad(-0.38268343f, asfloat(v34), fneg(asfloat(v53)))); // 0ecc4
        s21 = 0xc00000u; // 0ecd0
        if (ex) v42 = asuint(fmad(0.081189886f, asfloat(v41), asfloat(v42))); // 0ecd8
        if (ex) v41 = v38; // 0ece0
        if (ex) v45 = asuint(fmad(0.081189886f, asfloat(v51), asfloat(v45))); // 0ece4
        if (ex) v51 = v40; // 0ecec
        s22 = 0x14000000u; // 0ecf0
        s23 = 0x0u; // 0ecf4
        if (ex) v41 = asuint(fmad(0.17469282f, asfloat(v52), asfloat(v41))); // 0ecf8
        if (ex) v52 = v54; // 0ed00
        if (ex) v51 = asuint(fmad(0.17469282f, asfloat(v53), asfloat(v51))); // 0ed04
        if (ex) v53 = asuint(mul_legacy(0.38268298f, asfloat(v34))); // 0ed0c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v42), asfloat(v45)), 0.0f); v42 = asuint(t.x); } // 0ed18
        if (ex) v55 = asuint(mul_legacy(0.3826839f, asfloat(v50))); // 0ed24
        if (ex) v52 = asuint(fmad(0.38268298f, asfloat(v49), asfloat(v52))); // 0ed2c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v51)), 0.0f); v41 = asuint(t.x); } // 0ed34
        if (ex) v51 = v38; // 0ed40
        if (ex) v45 = asuint(fmad(0.92387974f, asfloat(v36), fneg(asfloat(v53)))); // 0ed44
        if (ex) v53 = v40; // 0ed50
        if (ex) v57 = asuint(mul_legacy(0.3826839f, asfloat(v36))); // 0ed54
        if (ex) v58 = v40; // 0ed5c
        if (ex) v51 = asuint(fmad(0.28937906f, asfloat(v52), asfloat(v51))); // 0ed60
        if (ex) v52 = v38; // 0ed68
        if (ex) v53 = asuint(fmad(0.28937906f, asfloat(v45), asfloat(v53))); // 0ed6c
        if (ex) v45 = asuint(fmad(-0.9238793f, asfloat(v49), fneg(asfloat(v55)))); // 0ed74
        if (ex) v57 = asuint(fmad(0.9238793f, asfloat(v34), fneg(asfloat(v57)))); // 0ed80
        if (ex) v59 = asuint(mul_legacy(0.38268384f, asfloat(v50))); // 0ed8c
        if (ex) v60 = v38; // 0ed94
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v53)), 0.0f); v51 = asuint(t.x); } // 0ed98
        if (ex) v52 = asuint(fmad(0.421875f, asfloat(v45), asfloat(v52))); // 0eda4
        if (ex) v45 = asuint(mul_legacy(0.38268384f, asfloat(v36))); // 0edac
        if (ex) v58 = asuint(fmad(0.421875f, asfloat(v57), asfloat(v58))); // 0edb4
        if (ex) v53 = asuint(fmad(0.9238794f, asfloat(v49), fneg(asfloat(v59)))); // 0edbc
        if (ex) v59 = asuint(mul_legacy(0.9238793f, asfloat(v36))); // 0edc8
        if (ex) v57 = asuint(mul_legacy(0.3826839f, asfloat(v49))); // 0edd0
        if (ex) v45 = asuint(fmad(-0.9238794f, asfloat(v34), fneg(asfloat(v45)))); // 0edd8
        if (ex) v61 = v40; // 0ede4
        if (ex) v60 = asuint(fmad(0.5700449f, asfloat(v53), asfloat(v60))); // 0ede8
        if (ex) v56 = asuint(mul_legacy(0.92387974f, asfloat(v36))); // 0edf0
        if (ex) v50 = asuint(fmad(0.9238793f, asfloat(v50), fneg(asfloat(v57)))); // 0edf8
        if (ex) v57 = v38; // 0ee04
        if (ex) v61 = asuint(fmad(0.5700449f, asfloat(v45), asfloat(v61))); // 0ee08
        if (ex) v59 = asuint(fmad(0.3826839f, asfloat(v34), asfloat(v59))); // 0ee10
        if (ex) v62 = v40; // 0ee18
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v58)), 0.0f); v52 = asuint(t.x); } // 0ee1c
        if (ex) v57 = asuint(fmad(0.7323776f, asfloat(v50), asfloat(v57))); // 0ee28
        if (ex) v45 = asuint(fmad(-0.38268295f, asfloat(v49), fneg(asfloat(v54)))); // 0ee30
        if (ex) v53 = v38; // 0ee3c
        if (ex) v50 = asuint(fmad(0.38268295f, asfloat(v34), fneg(asfloat(v56)))); // 0ee40
        if (ex) v54 = v40; // 0ee4c
        if (ex) v34 = asuint(mul_legacy(0.9238793f, asfloat(v34))); // 0ee50
        if (ex) v62 = asuint(fmad(0.7323776f, asfloat(v59), asfloat(v62))); // 0ee58
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v56 = asuint(t.x); } // 0ee60
        if (ex) v55 = asuint(fmad(0.9238793f, asfloat(v49), asfloat(v55))); // 0ee6c
        if (ex) v53 = asuint(fmad(0.90773046f, asfloat(v45), asfloat(v53))); // 0ee74
        if (ex) v54 = asuint(fmad(0.90773046f, asfloat(v50), asfloat(v54))); // 0ee7c
        if (ex) v34 = asuint(fmad(0.3826839f, asfloat(v36), fneg(asfloat(v34)))); // 0ee84
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v62)), 0.0f); v57 = asuint(t.x); } // 0ee90
        if (ex) v38 = asuint(fmad(1.0952f, asfloat(v55), asfloat(v38))); // 0ee9c
        if (ex) v45 = v37; // 0eea4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v53), asfloat(v54)), 0.0f); v36 = asuint(t.x); } // 0eea8
        if (ex) v40 = asuint(fmad(1.0952f, asfloat(v34), asfloat(v40))); // 0eeb4
        if (ex) v49 = v37; // 0eebc
        if (ex) v50 = v37; // 0eec0
        if (ex) v55 = v37; // 0eec4
        if (ex) v35 = asuint(mul_legacy(0.00032552084f, asfloat(v35))); // 0eec8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v38), asfloat(v40)), 0.0f); v34 = asuint(t.x); } // 0eed0
        if (ex) v38 = asuint(fmul(fmad(asfloat(v43), 0.5f, 0.5f), 2.0f)); // 0eedc
        if (ex) v40 = v37; // 0eee4
        if (ex) v35 = m8 ? 0x3a800000u : v35; // 0eee8
        if (ex) v38 = asuint(mul_legacy(asfloat(v46), asfloat(v38))); // 0eef4
        if (ex) v38 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0eef8
        if (ex) v39 = v37; // 0eefc
        if (ex) v40 = asuint(fmad(-0.081189886f, asfloat(v38), asfloat(v40))); // 0ef00
        if (ex) v39 = asuint(fmad(-0.17469282f, asfloat(v38), asfloat(v39))); // 0ef08
        if (ex) v45 = asuint(fmad(-0.28937906f, asfloat(v38), asfloat(v45))); // 0ef10
        if (ex) v49 = asuint(fmad(-0.421875f, asfloat(v38), asfloat(v49))); // 0ef18
        if (ex) v50 = asuint(fmad(-0.5700449f, asfloat(v38), asfloat(v50))); // 0ef20
        if (ex) v55 = asuint(fmad(-1.0952f, asfloat(v38), asfloat(v55))); // 0ef28
        m12 = ex && (asfloat(v40) > asfloat(v42)); // 0ef34
        vcc = ex && (asfloat(v39) > asfloat(v41)); // 0ef40
        if (ex) v39 = v37; // 0ef44
        if (ex) v40 = m12 ? 0x3f6b3724u : 0x0u; // 0ef48
        if (ex) v53 = vcc ? 0x3f534755u : 0x0u; // 0ef54
        if (ex) v39 = asuint(fmad(-0.7323776f, asfloat(v38), asfloat(v39))); // 0ef60
        m14 = ex && (asfloat(v45) > asfloat(v51)); // 0ef6c
        if (ex) v45 = v37; // 0ef74
        if (ex) v54 = m14 ? 0x3f35eb41u : 0x0u; // 0ef78
        if (ex) v45 = asuint(fmad(-0.90773046f, asfloat(v38), asfloat(v45))); // 0ef84
        m10 = ex && (asfloat(v49) > asfloat(v52)); // 0ef90
        if (ex) v49 = asuint(fadd(asfloat(v53), asfloat(v40))); // 0ef98
        if (ex) v40 = asuint(mul_legacy(asfloat(v40), asfloat(v42))); // 0ef9c
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v54))); // 0efa0
        if (ex) v40 = asuint(fmad(asfloat(v53), asfloat(v41), asfloat(v40))); // 0efa4
        m16 = ex && (asfloat(v50) > asfloat(v56)); // 0efac
        if (ex) v50 = m10 ? 0x3f140000u : 0x0u; // 0efb4
        if (ex) v40 = asuint(fmad(asfloat(v54), asfloat(v51), asfloat(v40))); // 0efc0
        m18 = ex && (asfloat(v39) > asfloat(v57)); // 0efc8
        if (ex) v39 = m16 ? 0x3edc2314u : 0x0u; // 0efd0
        if (ex) v42 = asuint(fadd(asfloat(v49), asfloat(v50))); // 0efdc
        m20 = ex && (asfloat(v45) > asfloat(v36)); // 0efe4
        if (ex) v40 = asuint(fmad(asfloat(v50), asfloat(v52), asfloat(v40))); // 0efec
        if (ex) v38 = m18 ? 0x3e8905ceu : 0x0u; // 0eff0
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v39))); // 0effc
        if (ex) v42 = m20 ? 0x3dbcf7d0u : 0x0u; // 0f000
        m22 = ex && (asfloat(v55) > asfloat(v34)); // 0f010
        if (ex) v40 = asuint(fmad(asfloat(v39), asfloat(v56), asfloat(v40))); // 0f018
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v38))); // 0f01c
        if (ex) v45 = m22 ? 0xbdc2f830u : 0x0u; // 0f020
        if (ex) v40 = asuint(fmad(asfloat(v38), asfloat(v57), asfloat(v40))); // 0f02c
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v42))); // 0f030
        if (ex) v40 = asuint(fmad(asfloat(v42), asfloat(v36), asfloat(v40))); // 0f034
        if (ex) v39 = asuint(fadd(asfloat(v41), asfloat(v45))); // 0f038
        if (ex) v40 = asuint(fmad(asfloat(v45), asfloat(v34), asfloat(v40))); // 0f03c
        if (ex) v34 = asuint(rcp_(asfloat(v46))); // 0f040
        if (ex) v38 = asuint(vmax(1e-05f, asfloat(v39))); // 0f044
        m24 = ex && ((0.0f < asfloat(v39)) || (0.0f > asfloat(v39))); // 0f04c
        if (ex) v36 = asuint(rcp_(asfloat(v38))); // 0f054
        if (ex) v37 = asuint(fmad(fneg(asfloat(v40)), asfloat(v36), asfloat(v37))); // 0f058
        if (ex) v36 = asuint(mul_legacy(asfloat(v37), asfloat(v47))); // 0f060
        if (ex) v36 = m24 ? v36 : 0x0u; // 0f064
        if (ex) v34 = asuint(saturate(mul_legacy(asfloat(v36), asfloat(v34)))); // 0f06c
        if (ex) v34 = asuint(vmax(0.03125f, asfloat(v34))); // 0f074
        if (ex) v36 = asuint(mul_legacy(asfloat(v34), asfloat(v34))); // 0f07c
        if (ex) v34 = asuint(saturate(mul_legacy(3.0f, asfloat(v34)))); // 0f080
        if (ex) v37 = asuint(vmin(0.0065917973f, asfloat(v36))); // 0f08c
        if (ex) v38 = asuint(vmin(0.030517584f, asfloat(v36))); // 0f094
        if (ex) v39 = asuint(vmin(0.08374024f, asfloat(v36))); // 0f09c
        if (ex) v40 = asuint(vmin(0.17797852f, asfloat(v36))); // 0f0a4
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v43))); // 0f0ac
        if (ex) v37 = asuint(saturate(fadd(-0.0009765625f, asfloat(v37)))); // 0f0b0
        if (ex) v38 = asuint(saturate(fadd(-0.0065917973f, asfloat(v38)))); // 0f0bc
        if (ex) v39 = asuint(saturate(fadd(-0.030517584f, asfloat(v39)))); // 0f0c8
        if (ex) v40 = asuint(saturate(fadd(-0.08374024f, asfloat(v40)))); // 0f0d4
        if (ex) v37 = m12 ? 0x0u : v37; // 0f0e0
        if (ex) v38 = vcc ? 0x0u : v38; // 0f0e8
        if (ex) v39 = m14 ? 0x0u : v39; // 0f0f0
        if (ex) v40 = m10 ? 0x0u : v40; // 0f0f8
        if (ex) v35 = asuint(fadd(asfloat(v37), asfloat(v35))); // 0f100
        if (ex) v37 = asuint(vmin(0.32495117f, asfloat(v36))); // 0f104
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v38))); // 0f10c
        if (ex) v38 = asuint(vmin(0.53637695f, asfloat(v36))); // 0f110
        if (ex) v37 = asuint(saturate(fadd(-0.17797852f, asfloat(v37)))); // 0f118
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v39))); // 0f124
        if (ex) v39 = asuint(vmin(0.8239746f, asfloat(v36))); // 0f128
        if (ex) v38 = asuint(saturate(fadd(-0.32495117f, asfloat(v38)))); // 0f130
        if (ex) v37 = m16 ? 0x0u : v37; // 0f13c
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v40))); // 0f144
        if (ex) v39 = asuint(saturate(fadd(-0.53637695f, asfloat(v39)))); // 0f148
        if (ex) v40 = asuint(vmin(1.1994629f, asfloat(v36))); // 0f154
        if (ex) v38 = m18 ? 0x0u : v38; // 0f15c
        if (ex) v36 = asuint(rcp_(asfloat(v36))); // 0f164
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v37))); // 0f168
        if (ex) v39 = m20 ? 0x0u : v39; // 0f16c
        if (ex) v37 = asuint(saturate(fadd(-0.8239746f, asfloat(v40)))); // 0f174
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v38))); // 0f180
        if (ex) v37 = m22 ? 0x0u : v37; // 0f184
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v39))); // 0f18c
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v37))); // 0f190
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 0f194
        if (ex) v36 = asuint(mul_legacy(asfloat(v35), asfloat(v44))); // 0f198
        if (ex) v35 = m8 ? v36 : v35; // 0f19c
        if (ex) v42 = asuint(mul_legacy(asfloat(v35), asfloat(v35))); // 0f1a4
        if (ex) v35 = asuint(fmad(asfloat(v35), -2.0f, 3.0f)); // 0f1a8
        if (ex) v35 = asuint(fmad(asfloat(v42), asfloat(v35), fneg(asfloat(v42)))); // 0f1b4
        if (ex) v42 = asuint(fmad(asfloat(v34), asfloat(v35), asfloat(v42))); // 0f1bc
    }
    live = live || j_0f1c0; j_0f1c0 = false; // 0f1c0
    if (live) {
        ex = m28; // 0f1c0
        if (ex) v44 = v42; // 0f1c4
    }
    live = live || j_0f1c8; j_0f1c8 = false; // 0f1c8
    if (live) {
        ex = m26; // 0f1c8
    }
    live = live || j_0f1cc; j_0f1cc = false; // 0f1cc
    if (live) {
        if (ex) v37 = 0x3f800000u; // 0f1cc
        if (ex) v34 = 0x0u; // 0f1d0
        vcc = ex && m68; scc = vcc; // 0f1d4
        j_0f228 = j_0f228 || (!vcc); live = !(!vcc); // 0f1d8
    }
    if (live) {
        if (ex) v12 = asuint(vmin(vmin(asfloat(v12), asfloat(v13)), asfloat(v14))); // 0f1dc
        if (ex) v13 = uint(int(asfloat(s59))); // 0f1e4
        if (ex) v12 = asuint(vmin(1.0f, asfloat(v12))); // 0f1e8
        s8 = v13; // v_readfirstlane: this lane (made from scalars) // 0f1ec
        if (ex) v13 = asuint(vmin(asfloat(v12), asfloat(v33))); // 0f1f0
        scc = s8 == 0x3u; // 0f1f4
        m8 = scc ? ex : false; // 0f1f8
        if (ex) v12 = m8 ? v12 : v13; // 0f1fc
        s8 = 0x41855556u; // 0f204
        if (ex) v13 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -7.0f))); // 0f20c
        if (ex) v37 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -6.0f))); // 0f218
        if (ex) v34 = asuint(mul_legacy(asfloat(v13), asfloat(v13))); // 0f224
    }
    live = live || j_0f228; j_0f228 = false; // 0f228
    if (live) {
        if (ex) v12 = asuint(saturate(fadd(asfloat(v34), asfloat(v48)))); // 0f228
        if (ex) v13 = asuint(saturate(fadd(asfloat(v34), 1.0f))); // 0f230
        if (ex) v14 = asuint(saturate(fadd(asfloat(v34), asfloat(v44)))); // 0f238
        if (ex) v38 = asuint(mul_legacy(asfloat(v13), asfloat(v12))); // 0f240
        if (ex) v46 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 0f244
    }
    live = live || j_0f248; j_0f248 = false; // 0f248
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0f248
        j_0f29c = j_0f29c || (!ex); live = !(!ex); // 0f24c
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 0f25c
        if (ex) v13 = asuint(mul_legacy(asfloat(s9), asfloat(v25))); // 0f268
        if (ex) v13 = asuint(fmad(asfloat(s8), asfloat(v24), asfloat(v13))); // 0f26c
        if (ex) v13 = asuint(fmad(asfloat(s10), asfloat(v26), asfloat(v13))); // 0f270
        if (ex) v12 = asuint(saturate(mul_legacy(5.0f, asfloat(v13)))); // 0f274
        if (ex) v13 = asuint(fadd(fmul(-2.0f, asfloat(v12)), 3.0f)); // 0f280
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v12))); // 0f288
        if (ex) v12 = asuint(saturate(fmad(fneg(asfloat(v12)), asfloat(v13), 1.0f))); // 0f28c
        if (ex) v38 = asuint(mul_legacy(asfloat(v12), asfloat(v38))); // 0f294
        if (ex) v46 = asuint(mul_legacy(asfloat(v12), asfloat(v46))); // 0f298
    }
    live = live || j_0f29c; j_0f29c = false; // 0f29c
    if (live) {
        ex = m2; // 0f29c
        vcc = ex && (0.0001f < asfloat(v38)); // 0f2a0
        m2 = ex && (0.0001f < asfloat(v46)); // 0f2a8
        if (ex) v12 = asuint(mul_legacy(asfloat(v38), asfloat(v15))); // 0f2b4
        if (ex) v13 = asuint(mul_legacy(asfloat(v46), asfloat(v15))); // 0f2b8
        vcc = vcc || m2; scc = vcc; // 0f2bc
        if (ex) v13 = vcc ? v13 : v46; // 0f2c0
        if (ex) v15 = vcc ? v12 : v38; // 0f2c4
        m2 = ex && (0.0001f < asfloat(v13)); // 0f2c8
        vcc = ex && (0.0001f < asfloat(v15)); // 0f2d4
        m2 = vcc || m2; scc = m2; // 0f2dc
        { bool t = m2; m32 = ex; ex = ex && t; scc = ex; } // 0f2e0
        j_11504 = j_11504 || (!ex); live = !(!ex); // 0f2e4
    }
    if (live) {
        if (ex) v12 = asuint(fsub(1.0f, asfloat(v37))); // 0f2e8
        vcc = ex && !m56; scc = vcc; // 0f2ec
        j_0f6b8 = j_0f6b8 || (!vcc); live = !(!vcc); // 0f2f0
    }
    if (live) {
        if (ex) v14 = m66 ? 0x0u : v12; // 0f2f4
        scc = s72 == 0x0u; // 0f2fc
        j_0f680 = j_0f680 || (!scc); live = !(!scc); // 0f300
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 0f310
        if (ex) v33 = s2 + v30; // 0f31c
        if (ex) v34 = s3 + v5; // 0f320
        m2 = ex; // 0f324
        if (ex) v33 = asuint(float(v33)); // 0f328
        if (ex) v34 = asuint(float(v34)); // 0f32c
        if (ex) v33 = asuint(mul_legacy(0.33333334f, asfloat(v33))); // 0f330
        if (ex) v34 = asuint(mul_legacy(0.33333334f, asfloat(v34))); // 0f338
        if (ex) v35 = asuint(fract_(asfloat(v33))); // 0f340
        vcc = ex && (asfloat(v33) >= fneg(asfloat(v33))); // 0f344
        if (ex) v33 = vcc ? asuint(asfloat(v35)) : asuint(fneg(asfloat(v35))); // 0f34c
        if (ex) v35 = asuint(fract_(asfloat(v34))); // 0f354
        vcc = ex && (asfloat(v34) >= fneg(asfloat(v34))); // 0f358
        if (ex) v33 = asuint(mul_legacy(3.0f, asfloat(v33))); // 0f360
        if (ex) v34 = vcc ? asuint(asfloat(v35)) : asuint(fneg(asfloat(v35))); // 0f368
        if (ex) v33 = asuint(fmad(9.0f, asfloat(v34), asfloat(v33))); // 0f370
        if (ex) v33 = uint(int(asfloat(v33))); // 0f378
        if (ex) v33 = s88 + v33; // 0f37c
        if (ex) v34 = mul_hi_u32(0x38e38e39u, v33); // 0f380
        if (ex) v34 = v34 >> (0x1u & 31u); // 0f38c
        if (ex) v34 = (v34 << (0x3u & 31u)) + v34; // 0f390
        if (ex) v34 = v33 - v34; // 0f398
        if (ex) v33 = 0x3f666666u; // 0f39c
        ex = ex && (0x0u != v34); // 0f3a4
        if (ex) v33 = (v34 << (0x2u & 31u)) + 0x1cu; // 0f3a8
        if (ex) v33 = 0x1cu & v33; // 0f3b0
        if (ex) v33 = bfe_u32(0x18476352u, v33, 0x4u); // 0f3b4
        if (ex) v33 = asuint(float(v33 & 0xffu)); // 0f3c0
        if (ex) v33 = asuint(mul_legacy(0.1f, asfloat(v33))); // 0f3c4
        ex = m2; // 0f3cc
        if (ex) v34 = asuint(mul_legacy(0.5f, asfloat(v33))); // 0f3d0
        if (ex) v35 = asuint(float(v30)); // 0f3d4
        if (ex) v30 = v30 >> (0x1u & 31u); // 0f3e8
        if (ex) v34 = asuint(trunc_(asfloat(v34))); // 0f3ec
        if (ex) v37 = v35; // 0f3f0
        if (ex) v40 = v35; // 0f3f4
        if (ex) v33 = asuint(fmad(asfloat(v33), 0.5f, fneg(asfloat(v34)))); // 0f3f8
        if (ex) v34 = asuint(float(v5)); // 0f400
        if (ex) v5 = v5 >> (0x1u & 31u); // 0f404
        if (ex) v36 = asuint(cos_turns(asfloat(v33))); // 0f408
        if (ex) v39 = v34; // 0f40c
        if (ex) v38 = v34; // 0f410
        if (ex) v33 = asuint(sin_turns(asfloat(v33))); // 0f414
        if (ex) v39 = asuint(fmad(1.05f, asfloat(v36), asfloat(v39))); // 0f418
        if (ex) v37 = asuint(fmad(-1.05f, asfloat(v36), asfloat(v37))); // 0f420
        if (ex) v35 = asuint(fmad(1.05f, asfloat(v36), asfloat(v35))); // 0f428
        if (ex) v38 = asuint(fmad(1.05f, asfloat(v33), asfloat(v38))); // 0f430
        if (ex) v40 = asuint(fmad(1.05f, asfloat(v33), asfloat(v40))); // 0f438
        if (ex) v34 = asuint(fmad(-1.05f, asfloat(v33), asfloat(v34))); // 0f440
        if (ex) v33 = uint(asfloat(v37)); // 0f448
        if (ex) v37 = uint(asfloat(v39)); // 0f44c
        if (ex) v36 = uint(asfloat(v38)); // 0f450
        if (ex) v38 = uint(asfloat(v40)); // 0f454
        if (ex) v35 = uint(asfloat(v35)); // 0f458
        if (ex) v34 = uint(asfloat(v34)); // 0f45c
        if (ex) v37 = v37 >> (0x1u & 31u); // 0f460
        if (ex) v36 = v36 >> (0x1u & 31u); // 0f464
        if (ex) v38 = v38 >> (0x1u & 31u); // 0f468
        if (ex) v33 = v33 >> (0x1u & 31u); // 0f46c
        if (ex) v34 = v34 >> (0x1u & 31u); // 0f470
        if (ex) v35 = v35 >> (0x1u & 31u); // 0f474
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v33, v36), 0)); v39 = asuint(t.x); } // 0f47c
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v38, v37), 0)); v40 = asuint(t.x); } // 0f488
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v35, v34), 0)); v41 = asuint(t.x); } // 0f494
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v38, v37), 0)); v37 = asuint(t.x); } // 0f4a0
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v33, v34), 0)); v38 = asuint(t.x); } // 0f4ac
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v33, v36), 0)); v36 = asuint(t.x); } // 0f4b8
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v35, v34), 0)); v35 = asuint(t.x); } // 0f4c4
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v33, v34), 0)); v33 = asuint(t.x); } // 0f4d0
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v5), 0)); v5 = asuint(t.x); } // 0f4dc
        if (ex) v34 = asuint(rcp_(abs(asfloat(v39)))); // 0f4ec
        if (ex) v30 = asuint(rcp_(abs(asfloat(v40)))); // 0f4f8
        if (ex) v40 = asuint(float(v37 & 0xffu)); // 0f504
        if (ex) v37 = bfe_u32(v37, 0xdu, 0x1u); // 0f508
        if (ex) v42 = bfe_u32(v35, 0xdu, 0x1u); // 0f514
        if (ex) v35 = asuint(float(v35 & 0xffu)); // 0f51c
        if (ex) v39 = asuint(rcp_(abs(asfloat(v41)))); // 0f520
        if (ex) v34 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v34), 1.0f)); // 0f528
        if (ex) v41 = bfe_u32(v36, 0xdu, 0x1u); // 0f530
        if (ex) v37 = asuint(float(v37 & 0xffu)); // 0f538
        if (ex) v43 = bfe_u32(v33, 0xdu, 0x1u); // 0f540
        if (ex) v30 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v30), 1.0f)); // 0f548
        if (ex) v38 = asuint(rcp_(abs(asfloat(v38)))); // 0f550
        m8 = ex && (0.075f > abs(asfloat(v34))); // 0f558
        if (ex) v34 = asuint(mul_legacy(0.003921569f, asfloat(v40))); // 0f564
        if (ex) v41 = asuint(float(v41 & 0xffu)); // 0f56c
        m2 = ex && (0.075f > abs(asfloat(v30))); // 0f570
        if (ex) v30 = asuint(float(v36 & 0xffu)); // 0f57c
        if (ex) v36 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v39), 1.0f)); // 0f580
        if (ex) v39 = m8 ? 0x3f800000u : 0x0u; // 0f588
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v34))); // 0f590
        if (ex) v40 = m2 ? 0x3f800000u : 0x0u; // 0f594
        if (ex) v32 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v38), 1.0f)); // 0f59c
        m2 = ex && (0.075f > abs(asfloat(v36))); // 0f5a4
        if (ex) v30 = asuint(mul_legacy(0.003921569f, asfloat(v30))); // 0f5b0
        if (ex) v37 = asuint(fadd(asfloat(v41), asfloat(v37))); // 0f5b8
        if (ex) v36 = asuint(fadd(asfloat(v39), asfloat(v40))); // 0f5bc
        if (ex) v41 = asuint(float(v42 & 0xffu)); // 0f5c0
        if (ex) v38 = m2 ? 0x3f800000u : 0x0u; // 0f5c4
        m2 = ex && (0.075f > abs(asfloat(v32))); // 0f5cc
        if (ex) v32 = asuint(float(v33 & 0xffu)); // 0f5d8
        if (ex) v33 = asuint(mul_legacy(0.003921569f, asfloat(v35))); // 0f5dc
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v40))); // 0f5e4
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v30))); // 0f5e8
        if (ex) v35 = m2 ? 0x3f800000u : 0x0u; // 0f5ec
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v38))); // 0f5f4
        if (ex) v40 = v5 >> (0xdu & 31u); // 0f5fc
        if (ex) v42 = asuint(float(v43 & 0xffu)); // 0f600
        if (ex) v37 = asuint(fadd(asfloat(v37), asfloat(v41))); // 0f604
        if (ex) v5 = asuint(float(v5 & 0xffu)); // 0f608
        if (ex) v32 = asuint(mul_legacy(0.003921569f, asfloat(v32))); // 0f60c
        if (ex) v34 = asuint(fmad(asfloat(v30), asfloat(v39), asfloat(v34))); // 0f614
        if (ex) v30 = asuint(fadd(asfloat(v36), asfloat(v35))); // 0f618
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v33))); // 0f61c
        if (ex) v36 = 0x1u & v40; // 0f620
        if (ex) v37 = asuint(fadd(asfloat(v37), asfloat(v42))); // 0f624
        if (ex) v5 = asuint(mul_legacy(0.003921569f, asfloat(v5))); // 0f628
        if (ex) v32 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 0f630
        if (ex) v34 = asuint(fmad(asfloat(v33), asfloat(v38), asfloat(v34))); // 0f634
        if (ex) v39 = asuint(rcp_(asfloat(v30))); // 0f638
        vcc = ex && (0x1u == v36); // 0f63c
        m2 = ex && (0.0f < asfloat(v37)); // 0f640
        if (ex) v5 = asuint(mul_legacy(asfloat(v5), asfloat(v5))); // 0f648
        if (ex) v34 = asuint(fmad(asfloat(v32), asfloat(v35), asfloat(v34))); // 0f64c
        vcc = vcc || m2; scc = vcc; // 0f650
        m2 = ex && (0.0f == asfloat(v30)); // 0f654
        if (ex) v5 = vcc ? 0x0u : v5; // 0f65c
        if (ex) v32 = asuint(mul_legacy(asfloat(v34), asfloat(v39))); // 0f664
        if (ex) v5 = m2 ? v5 : v32; // 0f668
        if (ex) v14 = asuint(saturate(fadd(asfloat(v5), asfloat(v14)))); // 0f670
        if (ex) v14 = vcc ? v5 : v14; // 0f678
        j_0f6b0 = j_0f6b0 || (true); live = !(true); // 0f67c
    }
    live = live || j_0f680; j_0f680 = false; // 0f680
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v5), 0)); v5 = asuint(t.x); } // 0f68c
        if (ex) v5 = asuint(float(v5 & 0xffu)); // 0f69c
        if (ex) v5 = asuint(mul_legacy(0.003921569f, asfloat(v5))); // 0f6a0
        if (ex) v14 = asuint(saturate(fmad(asfloat(v5), asfloat(v5), asfloat(v14)))); // 0f6a8
    }
    live = live || j_0f6b0; j_0f6b0 = false; // 0f6b0
    if (live) {
        if (ex) v15 = asuint(mul_legacy(asfloat(v14), asfloat(v15))); // 0f6b0
        if (ex) v13 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 0f6b4
    }
    live = live || j_0f6b8; j_0f6b8 = false; // 0f6b8
    if (live) {
        vcc = ex && (0.0001f < asfloat(v15)); // 0f6b8
        m2 = ex && (0.0001f < asfloat(v13)); // 0f6c0
        m2 = vcc || m2; scc = m2; // 0f6cc
        { bool t = m2; m34 = ex; ex = ex && t; scc = ex; } // 0f6d0
        j_11504 = j_11504 || (!ex); live = !(!ex); // 0f6d4
    }
    if (live) {
        if (ex) v5 = v27 >> (0x3u & 31u); // 0f6e8
        if (ex) v13 = 0x3u & v27; // 0f6ec
        if (ex) v12 = asuint(saturate(fadd(fmul(asfloat(v12), -2.0f), 1.0f))); // 0f6f0
        if (ex) v14 = asuint(mul_legacy(asfloat(v24), asfloat(v18))); // 0f6f8
        if (ex) v5 = 0x1u & v5; // 0f6fc
        vcc = ex && (0x1u == v13); // 0f700
        m2 = ex && (0.0f == asfloat(v12)); // 0f704
        if (ex) v13 = asuint(mul_legacy(asfloat(v26), asfloat(v18))); // 0f70c
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0f714
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 0f71c
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 0f724
        m8 = ex && (0x1u == v5); // 0f730
        if (ex) v5 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 0f738
        m10 = vcc || m8; scc = m10; // 0f73c
        vcc = m10 && m2; scc = vcc; // 0f740
        if (ex) v21 = asuint(fmad(asfloat(s19), asfloat(v14), asfloat(v21))); // 0f748
        if (ex) v19 = asuint(fmad(asfloat(s19), asfloat(v5), asfloat(v19))); // 0f74c
        if (ex) v20 = asuint(fmad(asfloat(s19), asfloat(v13), asfloat(v20))); // 0f750
        scc = s20 != 0x0u; // 0f754
        m28 = scc ? ex : false; // 0f758
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0f75c
        j_0f780 = j_0f780 || (!ex); live = !(!ex); // 0f760
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 0f770
        if (ex) v5 = s15; // 0f77c
    }
    live = live || j_0f780; j_0f780 = false; // 0f780
    if (live) {
        ex = m10 && !ex; scc = ex; // 0f780
        j_0f7a8 = j_0f7a8 || (!ex); live = !(!ex); // 0f784
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 0f794
        if (ex) v5 = asuint(fmad(asfloat(s15), asfloat(v12), asfloat(s17))); // 0f7a0
    }
    live = live || j_0f7a8; j_0f7a8 = false; // 0f7a8
    if (live) {
        ex = m10; // 0f7a8
        if (ex) v14 = s16; // 0f7ac
        if (ex) v13 = s18; // 0f7b0
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0f7b4
        j_0f7d8 = j_0f7d8 || (!ex); live = !(!ex); // 0f7b8
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 0f7c8
        if (ex) v13 = s15; // 0f7d4
    }
    live = live || j_0f7d8; j_0f7d8 = false; // 0f7d8
    if (live) {
        ex = m10 && !ex; scc = ex; // 0f7d8
        j_0f7fc = j_0f7fc || (!ex); live = !(!ex); // 0f7dc
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 0f7ec
        if (ex) v13 = asuint(fmad(asfloat(s15), asfloat(v12), asfloat(v13))); // 0f7f8
    }
    live = live || j_0f7fc; j_0f7fc = false; // 0f7fc
    if (live) {
        ex = m10; // 0f7fc
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0f80c
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0f814
        j_0f824 = j_0f824 || (!ex); live = !(!ex); // 0f818
    }
    if (live) {
        if (ex) v30 = s18; // 0f820
    }
    live = live || j_0f824; j_0f824 = false; // 0f824
    if (live) {
        ex = m10 && !ex; scc = ex; // 0f824
        j_0f838 = j_0f838 || (!ex); live = !(!ex); // 0f828
    }
    if (live) {
        if (ex) v30 = asuint(fmad(asfloat(s17), asfloat(v12), asfloat(s16))); // 0f830
    }
    live = live || j_0f838; j_0f838 = false; // 0f838
    if (live) {
        ex = m10; // 0f838
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0f83c
        j_0f864 = j_0f864 || (!ex); live = !(!ex); // 0f840
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 0f854
        if (ex) v14 = s15; // 0f860
    }
    live = live || j_0f864; j_0f864 = false; // 0f864
    if (live) {
        ex = m10 && !ex; scc = ex; // 0f864
        j_0f88c = j_0f88c || (!ex); live = !(!ex); // 0f868
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 0f87c
        if (ex) v14 = asuint(fmad(asfloat(s15), asfloat(v12), asfloat(v14))); // 0f888
    }
    live = live || j_0f88c; j_0f88c = false; // 0f88c
    if (live) {
        ex = m10; // 0f88c
        m10 = m2 != true; scc = m10; // 0f890
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 0f894
        j_0f8fc = j_0f8fc || (!ex); live = !(!ex); // 0f898
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0f8a8
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 0f8b0
        if (ex) v32 = asuint(fsub(asfloat(s17), asfloat(s16))); // 0f8bc
        if (ex) v33 = asuint(fsub(asfloat(v18), asfloat(s16))); // 0f8c4
        if (ex) v34 = asuint(fsub(asfloat(s18), asfloat(v30))); // 0f8c8
        if (ex) v35 = asuint(fsub(asfloat(s19), asfloat(v14))); // 0f8cc
        if (ex) v36 = asuint(fsub(asfloat(s15), asfloat(v13))); // 0f8d0
        if (ex) v32 = asuint(rcp_(asfloat(v32))); // 0f8d4
        if (ex) v32 = asuint(saturate(mul_legacy(asfloat(v33), asfloat(v32)))); // 0f8d8
        if (ex) v33 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 0f8e0
        if (ex) v32 = asuint(fadd(fmul(-2.0f, asfloat(v32)), 3.0f)); // 0f8e4
        if (ex) v32 = asuint(mul_legacy(asfloat(v33), asfloat(v32))); // 0f8ec
        if (ex) v13 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v13))); // 0f8f0
        if (ex) v14 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v14))); // 0f8f4
        if (ex) v30 = asuint(fmad(asfloat(v32), asfloat(v34), asfloat(v30))); // 0f8f8
    }
    live = live || j_0f8fc; j_0f8fc = false; // 0f8fc
    if (live) {
        ex = m10; // 0f8fc
        if (ex) v32 = 0x3f666666u; // 0f900
        m8 = m8 != true; scc = m8; // 0f908
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0f910
        j_0f934 = j_0f934 || (!ex); live = !(!ex); // 0f914
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 0f924
        if (ex) v32 = s8; // 0f930
    }
    live = live || j_0f934; j_0f934 = false; // 0f934
    if (live) {
        ex = m16; // 0f934
        if (ex) v27 = v27 >> (0x6u & 31u); // 0f938
        if (ex) v27 = 0x1u & v27; // 0f93c
        m8 = ex && (0x1u == v27); // 0f940
        m8 = m8 || vcc; scc = m8; // 0f948
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0f94c
        j_0f990 = j_0f990 || (!ex); live = !(!ex); // 0f950
    }
    if (live) {
        if (ex) v27 = asuint(mul_legacy(asfloat(v29), asfloat(v25))); // 0f954
        s8 = 0x3ba3d70au; // 0f958
        if (ex) v28 = asuint(fmad(0.005f, asfloat(v6), asfloat(s8))); // 0f960
        if (ex) v27 = asuint(fmad(asfloat(v22), asfloat(v24), asfloat(v27))); // 0f96c
        if (ex) v27 = asuint(fmad(asfloat(v17), asfloat(v26), asfloat(v27))); // 0f970
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 0f974
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 0f978
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v28))); // 0f980
        if (ex) v21 = asuint(fmad(asfloat(v27), asfloat(v22), asfloat(v21))); // 0f984
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 0f988
        if (ex) v20 = asuint(fmad(asfloat(v27), asfloat(v17), asfloat(v20))); // 0f98c
    }
    live = live || j_0f990; j_0f990 = false; // 0f990
    if (live) {
        ex = m16 && !ex; scc = ex; // 0f990
        j_0f9f8 = j_0f9f8 || (!ex); live = !(!ex); // 0f994
    }
    if (live) {
        if (ex) v27 = 0xc20u & v28; // 0f998
        m10 = ex && (0x5u != v31); // 0f9a0
        m8 = ex && (0x0u == v27); // 0f9a8
        m0 = m0 && m8; scc = m0; // 0f9b0
        m0 = m0 && m10; scc = m0; // 0f9b4
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 0f9b8
        if (ex) v27 = asuint(mul_legacy(asfloat(v29), asfloat(v25))); // 0f9bc
        s8 = 0x3ba3d70au; // 0f9c0
        if (ex) v28 = asuint(fmad(0.005f, asfloat(v6), asfloat(s8))); // 0f9c8
        if (ex) v27 = asuint(fmad(asfloat(v22), asfloat(v24), asfloat(v27))); // 0f9d4
        if (ex) v27 = asuint(fmad(asfloat(v17), asfloat(v26), asfloat(v27))); // 0f9d8
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 0f9dc
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 0f9e0
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v28))); // 0f9e8
        if (ex) v21 = asuint(fmad(asfloat(v27), asfloat(v22), asfloat(v21))); // 0f9ec
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 0f9f0
        if (ex) v20 = asuint(fmad(asfloat(v27), asfloat(v17), asfloat(v20))); // 0f9f4
    }
    live = live || j_0f9f8; j_0f9f8 = false; // 0f9f8
    if (live) {
        ex = m16; // 0f9f8
        if (ex) v17 = 0x3ecccccdu; // 0fa04
        if (ex) v17 = vcc ? v17 : 0x40200000u; // 0fa0c
        if (ex) v17 = asuint(vmax(asfloat(v18), asfloat(v17))); // 0fa14
        if (ex) v17 = asuint(mul_legacy(asfloat(v17), asfloat(v14))); // 0fa18
        if (ex) v14 = asuint(sqrt_(asfloat(v13))); // 0fa1c
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 0fa24
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0fa2c
        j_0fa50 = j_0fa50 || (!ex); live = !(!ex); // 0fa30
    }
    if (live) {
        if (ex) v12 = 0x3e4ccccdu; // 0fa34
        if (ex) v27 = s8; // 0fa40
        if (ex) v12 = vcc ? v12 : 0x41000000u; // 0fa44
        if (ex) v12 = asuint(vmin(asfloat(v12), asfloat(v17))); // 0fa4c
    }
    live = live || j_0fa50; j_0fa50 = false; // 0fa50
    if (live) {
        ex = m2 && !ex; scc = ex; // 0fa50
        j_0fa94 = j_0fa94 || (!ex); live = !(!ex); // 0fa54
    }
    if (live) {
        if (ex) v13 = asuint(fmad(0.65f, asfloat(v12), 1.0f)); // 0fa58
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 0fa68
        if (ex) v22 = s0; // 0fa70
        m0 = ex && (asfloat(v12) > asfloat(v6)); // 0fa74
        if (ex) v13 = asuint(fmad(asfloat(v17), asfloat(v13), -8.0f)); // 0fa7c
        if (ex) v27 = m0 ? v22 : s8; // 0fa84
        if (ex) v12 = asuint(fmad(asfloat(v13), asfloat(v12), 8.0f)); // 0fa8c
    }
    live = live || j_0fa94; j_0fa94 = false; // 0fa94
    if (live) {
        ex = m2; // 0fa94
        if (ex) v13 = asuint(mul_legacy(asfloat(s13), asfloat(v25))); // 0fa98
        if (ex) v25 = 0xfffffffdu + v31; // 0fa9c
        if (ex) v17 = asuint(mul_legacy(asfloat(s12), asfloat(v12))); // 0faa0
        if (ex) v22 = asuint(mul_legacy(asfloat(s13), asfloat(v12))); // 0faa4
        m8 = vcc != true; scc = m8; // 0faac
        if (ex) v13 = asuint(fmad(asfloat(s12), asfloat(v24), asfloat(v13))); // 0fab0
        m0 = ex && (0x1u < v25); // 0fab4
        if (ex) v24 = asuint(mul_legacy(asfloat(s14), asfloat(v12))); // 0fabc
        if (ex) v13 = asuint(fmad(asfloat(s14), asfloat(v26), asfloat(v13))); // 0fac0
        m0 = m0 && m8; scc = m0; // 0fac4
        m2 = ex && (-0.0f > asfloat(v13)); // 0fac8
        if (ex) v13 = 0x3c4ccccdu; // 0fad4
        if (ex) v12 = m2 ? 0x3f800000u : 0x0u; // 0fadc
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 0fae4
        j_0fb08 = j_0fb08 || (!ex); live = !(!ex); // 0fae8
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 0faf8
        if (ex) v13 = s0; // 0fb04
    }
    live = live || j_0fb08; j_0fb08 = false; // 0fb08
    if (live) {
        ex = m8; // 0fb08
        if (ex) v25 = 0x3f933333u; // 0fb24
        if (ex) v28 = asuint(fsub(asfloat(v21), asfloat(v17))); // 0fb2c
        if (ex) v22 = asuint(fsub(asfloat(v19), asfloat(v22))); // 0fb30
        if (ex) v34 = m28 ? 0x40000000u : 0x3f800000u; // 0fb34
        if (ex) v24 = asuint(fsub(asfloat(v20), asfloat(v24))); // 0fb3c
        if (ex) v17 = vcc ? v25 : 0x3fa00000u; // 0fb40
        if (ex) v26 = 0x40c00000u; // 0fb48
        if (ex) v31 = v27 >> (0x2u & 31u); // 0fb50
        if (ex) v35 = v27 >> (0x9u & 31u); // 0fb54
        if (ex) v26 = vcc ? v26 : 0x42000000u; // 0fb58
        if (ex) v35 = 0x1u & v35; // 0fb60
        if (ex) v26 = asuint(rcp_(asfloat(v26))); // 0fb64
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0fb6c
        { uint2 w = cbv_at(e_1_100, 360u); s36 = view_dword(w, 0u); s37 = view_dword(w, 1u); } // 0fb74
        { uint2 w = cbv_at(e_1_100, 376u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); } // 0fb7c
        { uint2 w = cbv_at(e_1_100, 392u); s30 = view_dword(w, 0u); s31 = view_dword(w, 1u); } // 0fb84
        if (ex) v25 = asuint(mul_legacy(asfloat(s11), asfloat(v28))); // 0fb90
        if (ex) v29 = asuint(mul_legacy(asfloat(s9), asfloat(v28))); // 0fb94
        if (ex) v33 = asuint(mul_legacy(asfloat(s8), asfloat(v28))); // 0fb98
        { uint2 w = cbv_at(e_1_100, 408u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 0fb9c
        if (ex) v37 = asuint(mul_legacy(asfloat(s37), asfloat(v21))); // 0fba4
        if (ex) v25 = asuint(fmad(asfloat(s15), asfloat(v22), asfloat(v25))); // 0fba8
        if (ex) v29 = asuint(fmad(asfloat(s13), asfloat(v22), asfloat(v29))); // 0fbac
        if (ex) v33 = asuint(fmad(asfloat(s12), asfloat(v22), asfloat(v33))); // 0fbb0
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 0fbb4
        if (ex) v39 = asuint(mul_legacy(asfloat(s10), asfloat(v28))); // 0fbbc
        if (ex) v25 = asuint(fmad(asfloat(s19), asfloat(v24), asfloat(v25))); // 0fbc0
        if (ex) v29 = asuint(fmad(asfloat(s17), asfloat(v24), asfloat(v29))); // 0fbc4
        if (ex) v33 = asuint(fmad(asfloat(s16), asfloat(v24), asfloat(v33))); // 0fbc8
        if (ex) v37 = asuint(fmad(asfloat(s29), asfloat(v19), asfloat(v37))); // 0fbcc
        if (ex) v21 = asuint(mul_legacy(asfloat(s36), asfloat(v21))); // 0fbd0
        if (ex) v25 = asuint(fadd(asfloat(s23), asfloat(v25))); // 0fbd4
        if (ex) v29 = asuint(fsub(fneg(asfloat(s21)), asfloat(v29))); // 0fbd8
        if (ex) v33 = asuint(fadd(asfloat(s20), asfloat(v33))); // 0fbe0
        if (ex) v39 = asuint(fmad(asfloat(s14), asfloat(v22), asfloat(v39))); // 0fbe4
        if (ex) v37 = asuint(fmad(asfloat(s31), asfloat(v20), asfloat(v37))); // 0fbe8
        if (ex) v36 = asuint(rcp_(asfloat(v25))); // 0fbec
        if (ex) v38 = asuint(fmul(fadd(asfloat(v29), asfloat(v25)), 0.5f)); // 0fbf0
        if (ex) v25 = asuint(fmul(fadd(asfloat(v33), asfloat(v25)), 0.5f)); // 0fbf8
        if (ex) v21 = asuint(fmad(asfloat(s28), asfloat(v19), asfloat(v21))); // 0fc00
        if (ex) v39 = asuint(fmad(asfloat(s18), asfloat(v24), asfloat(v39))); // 0fc04
        if (ex) v22 = asuint(fadd(asfloat(s9), asfloat(v37))); // 0fc0c
        if (ex) v21 = asuint(fmad(asfloat(s30), asfloat(v20), asfloat(v21))); // 0fc10
        if (ex) v20 = asuint(fadd(asfloat(s22), asfloat(v39))); // 0fc14
        if (ex) v28 = asuint(fmad(asfloat(v38), asfloat(v36), fneg(asfloat(v4)))); // 0fc18
        if (ex) v19 = asuint(fmad(asfloat(v25), asfloat(v36), fneg(asfloat(v23)))); // 0fc20
        if (ex) v24 = asuint(rcp_(asfloat(v22))); // 0fc28
        if (ex) v22 = 0x1u & v31; // 0fc2c
        if (ex) v37 = asuint(fadd(asfloat(s8), asfloat(v21))); // 0fc30
        if (ex) v29 = asuint(mul_legacy(asfloat(v28), asfloat(v26))); // 0fc34
        if (ex) v28 = asuint(mul_legacy(asfloat(v19), asfloat(v26))); // 0fc38
        if (ex) v33 = asuint(mul_legacy(asfloat(v20), asfloat(v36))); // 0fc3c
        vcc = ex && (0x1u == v22); // 0fc40
        if (ex) v21 = 0xffffffffu; // 0fc44
        if (ex) v19 = asuint(mul_legacy(asfloat(s1), asfloat(v29))); // 0fc48
        if (ex) v31 = asuint(mul_legacy(asfloat(s0), asfloat(v28))); // 0fc4c
        if (ex) v22 = asuint(fmad(asfloat(v24), fneg(asfloat(v37)), asfloat(v33))); // 0fc50
        if (ex) v20 = vcc ? v30 : v5; // 0fc58
        m0 = ex; // 0fc5c
        if (ex) v19 = asuint(mul_legacy(asfloat(v19), asfloat(v19))); // 0fc60
        if (ex) v30 = asuint(mul_legacy(asfloat(v22), asfloat(v26))); // 0fc64
        if (ex) v22 = vcc ? v32 : v14; // 0fc68
        if (ex) v32 = asuint(mul_legacy(asfloat(v28), asfloat(v34))); // 0fc6c
        if (ex) v19 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v19))); // 0fc70
        if (ex) v31 = asuint(mul_legacy(asfloat(v37), asfloat(v24))); // 0fc74
        if (ex) v37 = asuint(mul_legacy(asfloat(v29), asfloat(v34))); // 0fc78
        if (ex) v34 = asuint(mul_legacy(asfloat(v30), asfloat(v34))); // 0fc7c
        if (ex) v24 = asuint(mul_legacy(asfloat(v25), asfloat(v36))); // 0fc80
        if (ex) v19 = asuint(rsq_(asfloat(v19))); // 0fc84
        if (ex) v25 = asuint(mul_legacy(asfloat(v38), asfloat(v36))); // 0fc88
        if (ex) v23 = asuint(fmad(asfloat(v32), asfloat(v19), asfloat(v23))); // 0fc8c
        if (ex) v4 = asuint(fmad(asfloat(v37), asfloat(v19), asfloat(v4))); // 0fc90
        if (ex) v31 = asuint(fmad(asfloat(v34), asfloat(v19), asfloat(v31))); // 0fc94
        if (ex) v19 = 0x3f800000u; // 0fc98
        ex = ex && (0x1u == v35); // 0fc9c
        if (ex) v19 = asuint(fsub(asfloat(v33), asfloat(v31))); // 0fca0
        if (ex) v21 = asuint(fsub(asfloat(v31), asfloat(v19))); // 0fca4
        if (ex) v19 = asuint(vmax(abs(asfloat(v19)), asfloat(v21))); // 0fca8
        if (ex) v21 = 0x0u; // 0fcb0
        ex = m0; // 0fcb4
        if (ex) v33 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v23))); // 0fcc0
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v4))); // 0fcc8
        if (ex) v35 = 0x20u & v27; // 0fcd0
        if (ex) v32 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v31))); // 0fcd4
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 0fce0
        s1 = 0xc00000u; // 0fce8
        s2 = 0x14000000u; // 0fcf0
        s3 = 0x0u; // 0fcf4
        s0 = s0 << (0x5u & 31u); scc = s0 != 0u; // 0fcfc
        heap61 = s0; // the heap view at that byte offset // 0fd00
        s0 = 0x1b6u; // 0fd08
        m6 = ex; // 0fd0c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v34)), 0.0f); v33 = asuint(t.x); } // 0fd14
        vcc = ex && (0.0f > asfloat(v33)); // 0fd24
        if (ex) v33 = 0x7fffffffu & v33; // 0fd28
        if (ex) v34 = vcc ? v14 : v22; // 0fd30
        ex = ex && (0x0u == v35); // 0fd34
        j_1096c = j_1096c || (!ex); live = !(!ex); // 0fd38
    }
    if (live) {
        m36 = ex; // 0fd3c
        ex = ex && (0xffffffffu == v21); // 0fd40
        j_0fda0 = j_0fda0 || (!ex); live = !(!ex); // 0fd44
    }
    if (live) {
        if (ex) v25 = vcc ? v20 : v5; // 0fd50
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0fd58
        m2 = ex; // 0fd60
        if (ex) v24 = asuint(fadd(asfloat(s23), 1.0f)); // 0fd68
        if (ex) v35 = asuint(fsub(asfloat(v24), asfloat(v33))); // 0fd70
        if (ex) v36 = asuint(fsub(asfloat(v24), asfloat(v32))); // 0fd74
        if (ex) v24 = 0x3f800000u; // 0fd78
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v35))); // 0fd7c
        ex = ex && (asfloat(v36) < asfloat(v25)); // 0fd80
        m0 = ex && (asfloat(v33) < asfloat(v32)); // 0fd84
        if (ex) v24 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0fd8c
        if (ex) v24 = asuint(fmad(asfloat(v24), asfloat(v34), 1.0f)); // 0fd94
        ex = m2; // 0fd9c
    }
    live = live || j_0fda0; j_0fda0 = false; // 0fda0
    if (live) {
        ex = m36 && !ex; scc = ex; // 0fda0
        if (ex) v32 = asuint(fmad(asfloat(v19), asfloat(v26), asfloat(v32))); // 0fda4
        if (ex) v24 = asuint(mul_legacy(asfloat(v19), asfloat(v26))); // 0fda8
        if (ex) v25 = asuint(fsub(asfloat(v32), asfloat(v33))); // 0fdac
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v34))); // 0fdb0
        m0 = ex && (abs(asfloat(v25)) < asfloat(v24)); // 0fdb4
        if (ex) v24 = m0 ? v32 : 0x3f800000u; // 0fdbc
        ex = m36; // 0fdc4
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v28))); // 0fdc8
        if (ex) v25 = asuint(fadd(asfloat(v4), asfloat(v29))); // 0fdcc
        if (ex) v32 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 0fdd0
        if (ex) v33 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 0fdd4
        s0 = 0x1b6u; // 0fdd8
        s1 = 0xc00000u; // 0fddc
        s2 = 0x14000000u; // 0fde4
        if (ex) v4 = asuint(fmad(asfloat(v32), asfloat(v6), asfloat(v23))); // 0fde8
        if (ex) v28 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v25))); // 0fdf0
        s3 = 0x0u; // 0fdf8
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v28)), 0.0f); v34 = asuint(t.x); } // 0fdfc
        if (ex) v28 = asuint(fadd(asfloat(v31), asfloat(v30))); // 0fe08
        if (ex) v31 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0fe0c
        if (ex) v4 = asuint(mul_legacy(asfloat(v26), asfloat(v17))); // 0fe10
        m2 = ex; // 0fe14
        if (ex) v29 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v28))); // 0fe18
        m0 = ex && (0.0f > asfloat(v34)); // 0fe24
        if (ex) v30 = 0x7fffffffu & v34; // 0fe2c
        if (ex) v26 = m0 ? v14 : v22; // 0fe34
        ex = ex && (0xffffffffu == v21); // 0fe3c
        j_0fea0 = j_0fea0 || (!ex); live = !(!ex); // 0fe40
    }
    if (live) {
        if (ex) v35 = m0 ? v20 : v5; // 0fe4c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0fe58
        m8 = ex; // 0fe64
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0fe68
        if (ex) v36 = asuint(fsub(asfloat(v34), asfloat(v30))); // 0fe70
        if (ex) v37 = asuint(fsub(asfloat(v34), asfloat(v29))); // 0fe74
        if (ex) v34 = 0x3f800000u; // 0fe78
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 0fe7c
        ex = ex && (asfloat(v37) < asfloat(v35)); // 0fe80
        m0 = ex && (asfloat(v30) < asfloat(v29)); // 0fe84
        if (ex) v29 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0fe8c
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v26), 1.0f)); // 0fe94
        ex = m8; // 0fe9c
    }
    live = live || j_0fea0; j_0fea0 = false; // 0fea0
    if (live) {
        ex = m2 && !ex; scc = ex; // 0fea0
        if (ex) v29 = asuint(fmad(asfloat(v19), asfloat(v4), asfloat(v29))); // 0fea4
        if (ex) v34 = asuint(mul_legacy(asfloat(v19), asfloat(v4))); // 0fea8
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 0feac
        if (ex) v29 = asuint(fsub(asfloat(v29), asfloat(v30))); // 0feb0
        m0 = ex && (abs(asfloat(v29)) < asfloat(v34)); // 0feb4
        if (ex) v34 = m0 ? v26 : 0x3f800000u; // 0febc
        ex = m2; // 0fec4
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v32))); // 0fec8
        if (ex) v26 = asuint(fadd(asfloat(v25), asfloat(v33))); // 0fecc
        if (ex) v29 = asuint(mul_legacy(asfloat(v32), asfloat(v17))); // 0fed0
        if (ex) v30 = asuint(mul_legacy(asfloat(v33), asfloat(v17))); // 0fed4
        s0 = 0x1b6u; // 0fed8
        s1 = 0xc00000u; // 0fedc
        s2 = 0x14000000u; // 0fee4
        if (ex) v25 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v23))); // 0fee8
        if (ex) v32 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v26))); // 0fef0
        s3 = 0x0u; // 0fef8
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v31))); // 0fefc
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v17))); // 0ff00
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v32)), 0.0f); v35 = asuint(t.x); } // 0ff04
        if (ex) v25 = asuint(mul_legacy(asfloat(v34), asfloat(v24))); // 0ff10
        if (ex) v32 = asuint(mul_legacy(asfloat(v4), asfloat(v17))); // 0ff14
        if (ex) v33 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v28))); // 0ff18
        m2 = ex; // 0ff20
        m0 = ex && (0.0f > asfloat(v35)); // 0ff28
        if (ex) v24 = 0x7fffffffu & v35; // 0ff30
        if (ex) v4 = m0 ? v14 : v22; // 0ff38
        ex = ex && (0xffffffffu == v21); // 0ff40
        j_0ffa4 = j_0ffa4 || (!ex); live = !(!ex); // 0ff44
    }
    if (live) {
        if (ex) v35 = m0 ? v20 : v5; // 0ff50
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0ff5c
        m8 = ex; // 0ff68
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0ff6c
        if (ex) v36 = asuint(fsub(asfloat(v34), asfloat(v24))); // 0ff74
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v33))); // 0ff78
        if (ex) v36 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 0ff7c
        if (ex) v35 = 0x3f800000u; // 0ff80
        ex = ex && (asfloat(v34) < asfloat(v36)); // 0ff84
        m0 = ex && (asfloat(v24) < asfloat(v33)); // 0ff88
        if (ex) v24 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0ff90
        if (ex) v35 = asuint(fmad(asfloat(v24), asfloat(v4), 1.0f)); // 0ff98
        ex = m8; // 0ffa0
    }
    live = live || j_0ffa4; j_0ffa4 = false; // 0ffa4
    if (live) {
        ex = m2 && !ex; scc = ex; // 0ffa4
        if (ex) v33 = asuint(fmad(asfloat(v19), asfloat(v32), asfloat(v33))); // 0ffa8
        if (ex) v34 = asuint(mul_legacy(asfloat(v19), asfloat(v32))); // 0ffac
        if (ex) v4 = asuint(fsub(1.0f, asfloat(v4))); // 0ffb0
        if (ex) v24 = asuint(fsub(asfloat(v33), asfloat(v24))); // 0ffb4
        m0 = ex && (abs(asfloat(v24)) < asfloat(v34)); // 0ffb8
        if (ex) v35 = m0 ? v4 : 0x3f800000u; // 0ffc0
        ex = m2; // 0ffc8
        if (ex) v33 = asuint(fadd(asfloat(v23), asfloat(v29))); // 0ffcc
        if (ex) v34 = asuint(fadd(asfloat(v26), asfloat(v30))); // 0ffd0
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 0ffd4
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0ffd8
        s0 = 0x1b6u; // 0ffdc
        s1 = 0xc00000u; // 0ffe0
        s2 = 0x14000000u; // 0ffe8
        if (ex) v4 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v33))); // 0ffec
        if (ex) v23 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v34))); // 0fff4
        s3 = 0x0u; // 0fffc
        if (ex) v24 = asuint(mul_legacy(asfloat(v31), asfloat(v17))); // 10000
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v23)), 0.0f); v26 = asuint(t.x); } // 10004
        if (ex) v23 = asuint(fadd(asfloat(v28), asfloat(v31))); // 10010
        if (ex) v4 = asuint(mul_legacy(asfloat(v25), asfloat(v35))); // 10014
        if (ex) v25 = asuint(mul_legacy(asfloat(v32), asfloat(v17))); // 10018
        m2 = ex; // 1001c
        if (ex) v28 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 10020
        m0 = ex && (0.0f > asfloat(v26)); // 1002c
        if (ex) v32 = 0x7fffffffu & v26; // 10034
        if (ex) v26 = m0 ? v14 : v22; // 1003c
        ex = ex && (0xffffffffu == v21); // 10044
        j_100a8 = j_100a8 || (!ex); live = !(!ex); // 10048
    }
    if (live) {
        if (ex) v35 = m0 ? v20 : v5; // 10054
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10060
        m8 = ex; // 1006c
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 10070
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 10078
        if (ex) v37 = asuint(fsub(asfloat(v31), asfloat(v28))); // 1007c
        if (ex) v31 = 0x3f800000u; // 10080
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 10084
        ex = ex && (asfloat(v37) < asfloat(v35)); // 10088
        m0 = ex && (asfloat(v32) < asfloat(v28)); // 1008c
        if (ex) v28 = m0 ? asuint(0.0f) : asuint(-1.0f); // 10094
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v26), 1.0f)); // 1009c
        ex = m8; // 100a4
    }
    live = live || j_100a8; j_100a8 = false; // 100a8
    if (live) {
        ex = m2 && !ex; scc = ex; // 100a8
        if (ex) v28 = asuint(fmad(asfloat(v19), asfloat(v25), asfloat(v28))); // 100ac
        if (ex) v31 = asuint(mul_legacy(asfloat(v19), asfloat(v25))); // 100b0
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 100b4
        if (ex) v28 = asuint(fsub(asfloat(v28), asfloat(v32))); // 100b8
        m0 = ex && (abs(asfloat(v28)) < asfloat(v31)); // 100bc
        if (ex) v31 = m0 ? v26 : 0x3f800000u; // 100c4
        ex = m2; // 100cc
        if (ex) v26 = asuint(fadd(asfloat(v33), asfloat(v29))); // 100d0
        if (ex) v28 = asuint(fadd(asfloat(v34), asfloat(v30))); // 100d4
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 100d8
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 100dc
        s0 = 0x1b6u; // 100e0
        s1 = 0xc00000u; // 100e4
        s2 = 0x14000000u; // 100ec
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v26))); // 100f0
        if (ex) v33 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v28))); // 100f8
        s3 = 0x0u; // 10100
        if (ex) v27 = 0x10u & v27; // 10104
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 10108
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v17))); // 1010c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v33)), 0.0f); v32 = asuint(t.x); } // 10110
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v31))); // 1011c
        m0 = ex && (0x0u == v27); // 10120
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 10128
        if (ex) v33 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 1012c
        m36 = ex; // 10134
        m2 = ex && (0.0f > asfloat(v32)); // 1013c
        if (ex) v32 = 0x7fffffffu & v32; // 10144
        m8 = m0 || m2; scc = m8; // 1014c
        if (ex) v27 = m8 ? 0x3f800000u : 0x0u; // 10150
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v22))); // 10158
        if (ex) v27 = m2 ? v14 : v27; // 1015c
        ex = ex && (0xffffffffu == v21); // 10164
        j_101c8 = j_101c8 || (!ex); live = !(!ex); // 10168
    }
    if (live) {
        if (ex) v34 = m2 ? v20 : v5; // 10174
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10180
        m8 = ex; // 1018c
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 10190
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v32))); // 10198
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v33))); // 1019c
        if (ex) v31 = 0x3f800000u; // 101a0
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 101a4
        ex = ex && (asfloat(v36) < asfloat(v34)); // 101a8
        m2 = ex && (asfloat(v32) < asfloat(v33)); // 101ac
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 101b4
        if (ex) v31 = asuint(fmad(asfloat(v27), asfloat(v31), 1.0f)); // 101bc
        ex = m8; // 101c4
    }
    live = live || j_101c8; j_101c8 = false; // 101c8
    if (live) {
        ex = m36 && !ex; scc = ex; // 101c8
        if (ex) v33 = asuint(fmad(asfloat(v19), asfloat(v25), asfloat(v33))); // 101cc
        if (ex) v31 = asuint(mul_legacy(asfloat(v19), asfloat(v25))); // 101d0
        if (ex) v27 = asuint(fsub(1.0f, asfloat(v27))); // 101d4
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v32))); // 101d8
        m2 = ex && (abs(asfloat(v32)) < asfloat(v31)); // 101dc
        if (ex) v31 = m2 ? v27 : 0x3f800000u; // 101e4
        ex = m36; // 101ec
        if (ex) v27 = asuint(fadd(asfloat(v28), asfloat(v30))); // 101f0
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v29))); // 101f4
        if (ex) v28 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 101f8
        if (ex) v29 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 101fc
        s8 = 0x1b6u; // 10200
        s9 = 0xc00000u; // 10204
        s10 = 0x14000000u; // 1020c
        if (ex) v30 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 10210
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 10218
        s11 = 0x0u; // 10220
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 10224
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v17))); // 10228
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v31))); // 1022c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v32)), 0.0f); v30 = asuint(t.x); } // 10230
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 1023c
        m36 = ex; // 10240
        if (ex) v33 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 10244
        m2 = ex && (0.0f > asfloat(v30)); // 10250
        m8 = m0 || m2; scc = m8; // 10258
        if (ex) v32 = m8 ? 0x3f800000u : 0x0u; // 1025c
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v22))); // 10264
        if (ex) v32 = 0x7fffffffu & v30; // 10268
        if (ex) v31 = m2 ? v14 : v34; // 10270
        ex = ex && (0xffffffffu == v21); // 10278
        j_102dc = j_102dc || (!ex); live = !(!ex); // 1027c
    }
    if (live) {
        if (ex) v34 = m2 ? v20 : v5; // 10288
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10294
        m8 = ex; // 102a0
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 102a4
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v32))); // 102ac
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v33))); // 102b0
        if (ex) v30 = 0x3f800000u; // 102b4
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 102b8
        ex = ex && (asfloat(v36) < asfloat(v34)); // 102bc
        m2 = ex && (asfloat(v32) < asfloat(v33)); // 102c0
        if (ex) v30 = m2 ? asuint(0.0f) : asuint(-1.0f); // 102c8
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 102d0
        ex = m8; // 102d8
    }
    live = live || j_102dc; j_102dc = false; // 102dc
    if (live) {
        ex = m36 && !ex; scc = ex; // 102dc
        if (ex) v33 = asuint(fmad(asfloat(v19), asfloat(v25), asfloat(v33))); // 102e0
        if (ex) v30 = asuint(mul_legacy(asfloat(v19), asfloat(v25))); // 102e4
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 102e8
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v32))); // 102ec
        m2 = ex && (abs(asfloat(v32)) < asfloat(v30)); // 102f0
        if (ex) v30 = m2 ? v31 : 0x3f800000u; // 102f8
        ex = m36; // 10300
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 10304
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 10308
        if (ex) v28 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 1030c
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 10310
        s8 = 0x1b6u; // 10314
        s9 = 0xc00000u; // 10318
        s10 = 0x14000000u; // 10320
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 10324
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 1032c
        s11 = 0x0u; // 10334
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 10338
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v17))); // 1033c
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v30))); // 10340
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 10344
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 10350
        m36 = ex; // 10354
        if (ex) v33 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 10358
        m2 = ex && (0.0f > asfloat(v31)); // 10364
        m8 = m0 || m2; scc = m8; // 1036c
        if (ex) v32 = m8 ? 0x3f800000u : 0x0u; // 10370
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v22))); // 10378
        if (ex) v32 = 0x7fffffffu & v31; // 1037c
        if (ex) v31 = m2 ? v14 : v34; // 10384
        ex = ex && (0xffffffffu == v21); // 1038c
        j_103f0 = j_103f0 || (!ex); live = !(!ex); // 10390
    }
    if (live) {
        if (ex) v34 = m2 ? v20 : v5; // 1039c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 103a8
        m8 = ex; // 103b4
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 103b8
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v32))); // 103c0
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v33))); // 103c4
        if (ex) v30 = 0x3f800000u; // 103c8
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 103cc
        ex = ex && (asfloat(v36) < asfloat(v34)); // 103d0
        m2 = ex && (asfloat(v32) < asfloat(v33)); // 103d4
        if (ex) v30 = m2 ? asuint(0.0f) : asuint(-1.0f); // 103dc
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 103e4
        ex = m8; // 103ec
    }
    live = live || j_103f0; j_103f0 = false; // 103f0
    if (live) {
        ex = m36 && !ex; scc = ex; // 103f0
        if (ex) v33 = asuint(fmad(asfloat(v19), asfloat(v25), asfloat(v33))); // 103f4
        if (ex) v30 = asuint(mul_legacy(asfloat(v19), asfloat(v25))); // 103f8
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 103fc
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v32))); // 10400
        m2 = ex && (abs(asfloat(v32)) < asfloat(v30)); // 10404
        if (ex) v30 = m2 ? v31 : 0x3f800000u; // 1040c
        ex = m36; // 10414
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 10418
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 1041c
        if (ex) v28 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 10420
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 10424
        s8 = 0x1b6u; // 10428
        s9 = 0xc00000u; // 1042c
        s10 = 0x14000000u; // 10434
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 10438
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 10440
        s11 = 0x0u; // 10448
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 1044c
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v17))); // 10450
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v30))); // 10454
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 10458
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 10464
        m36 = ex; // 10468
        m2 = ex && (0.0f > asfloat(v31)); // 10470
        if (ex) v33 = 0x7fffffffu & v31; // 10478
        m8 = m0 || m2; scc = m8; // 10480
        if (ex) v32 = m8 ? 0x3f800000u : 0x0u; // 10484
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v22))); // 1048c
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 10490
        if (ex) v31 = m2 ? v14 : v34; // 10498
        ex = ex && (0xffffffffu == v21); // 104a0
        j_10504 = j_10504 || (!ex); live = !(!ex); // 104a4
    }
    if (live) {
        if (ex) v34 = m2 ? v20 : v5; // 104b0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 104bc
        m8 = ex; // 104c8
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 104cc
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v33))); // 104d4
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v32))); // 104d8
        if (ex) v30 = 0x3f800000u; // 104dc
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 104e0
        ex = ex && (asfloat(v36) < asfloat(v34)); // 104e4
        m2 = ex && (asfloat(v33) < asfloat(v32)); // 104e8
        if (ex) v30 = m2 ? asuint(0.0f) : asuint(-1.0f); // 104f0
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 104f8
        ex = m8; // 10500
    }
    live = live || j_10504; j_10504 = false; // 10504
    if (live) {
        ex = m36 && !ex; scc = ex; // 10504
        if (ex) v32 = asuint(fmad(asfloat(v19), asfloat(v25), asfloat(v32))); // 10508
        if (ex) v30 = asuint(mul_legacy(asfloat(v19), asfloat(v25))); // 1050c
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 10510
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 10514
        m2 = ex && (abs(asfloat(v32)) < asfloat(v30)); // 10518
        if (ex) v30 = m2 ? v31 : 0x3f800000u; // 10520
        ex = m36; // 10528
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 1052c
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 10530
        if (ex) v28 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 10534
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 10538
        s8 = 0x1b6u; // 1053c
        s9 = 0xc00000u; // 10540
        s10 = 0x14000000u; // 10548
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 1054c
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 10554
        s11 = 0x0u; // 1055c
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 10560
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v17))); // 10564
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v30))); // 10568
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v32 = asuint(t.x); } // 1056c
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 10578
        m36 = ex; // 1057c
        m2 = ex && (0.0f > asfloat(v32)); // 10584
        if (ex) v33 = 0x7fffffffu & v32; // 1058c
        m8 = m0 || m2; scc = m8; // 10594
        if (ex) v31 = m8 ? 0x3f800000u : 0x0u; // 10598
        if (ex) v34 = asuint(mul_legacy(asfloat(v31), asfloat(v22))); // 105a0
        if (ex) v31 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 105a4
        if (ex) v30 = m2 ? v14 : v34; // 105ac
        ex = ex && (0xffffffffu == v21); // 105b4
        j_10618 = j_10618 || (!ex); live = !(!ex); // 105b8
    }
    if (live) {
        if (ex) v34 = m2 ? v20 : v5; // 105c4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 105d0
        m8 = ex; // 105dc
        if (ex) v32 = asuint(fadd(asfloat(s23), 1.0f)); // 105e0
        if (ex) v35 = asuint(fsub(asfloat(v32), asfloat(v33))); // 105e8
        if (ex) v36 = asuint(fsub(asfloat(v32), asfloat(v31))); // 105ec
        if (ex) v32 = 0x3f800000u; // 105f0
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 105f4
        ex = ex && (asfloat(v36) < asfloat(v34)); // 105f8
        m2 = ex && (asfloat(v33) < asfloat(v31)); // 105fc
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 10604
        if (ex) v32 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 1060c
        ex = m8; // 10614
    }
    live = live || j_10618; j_10618 = false; // 10618
    if (live) {
        ex = m36 && !ex; scc = ex; // 10618
        if (ex) v31 = asuint(fmad(asfloat(v19), asfloat(v25), asfloat(v31))); // 1061c
        if (ex) v32 = asuint(mul_legacy(asfloat(v19), asfloat(v25))); // 10620
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 10624
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v33))); // 10628
        m2 = ex && (abs(asfloat(v31)) < asfloat(v32)); // 1062c
        if (ex) v32 = m2 ? v30 : 0x3f800000u; // 10634
        ex = m36; // 1063c
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 10640
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 10644
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 10648
        if (ex) v30 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 1064c
        s8 = 0x1b6u; // 10650
        s9 = 0xc00000u; // 10654
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 1065c
        s10 = 0x14000000u; // 10664
        if (ex) v28 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v26))); // 10668
        s11 = 0x0u; // 10670
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v32))); // 10674
        if (ex) v32 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 10678
        m36 = ex; // 1067c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v28), asfloat(v31)), 0.0f); v33 = asuint(t.x); } // 10680
        if (ex) v28 = asuint(fadd(asfloat(v23), asfloat(v24))); // 1068c
        if (ex) v31 = asuint(mul_legacy(asfloat(v24), asfloat(v17))); // 10690
        if (ex) v25 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v28))); // 10694
        m2 = ex && (0.0f > asfloat(v33)); // 106a0
        if (ex) v24 = 0x7fffffffu & v33; // 106a8
        m8 = m0 || m2; scc = m8; // 106b0
        if (ex) v34 = m8 ? 0x3f800000u : 0x0u; // 106b4
        if (ex) v23 = asuint(mul_legacy(asfloat(v34), asfloat(v22))); // 106bc
        if (ex) v23 = m2 ? v14 : v23; // 106c0
        ex = ex && (0xffffffffu == v21); // 106c8
        j_1072c = j_1072c || (!ex); live = !(!ex); // 106cc
    }
    if (live) {
        if (ex) v34 = m2 ? v20 : v5; // 106d8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 106e4
        m8 = ex; // 106f0
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 106f4
        if (ex) v35 = asuint(fsub(asfloat(v33), asfloat(v24))); // 106fc
        if (ex) v36 = asuint(fsub(asfloat(v33), asfloat(v25))); // 10700
        if (ex) v33 = 0x3f800000u; // 10704
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 10708
        ex = ex && (asfloat(v36) < asfloat(v34)); // 1070c
        m2 = ex && (asfloat(v24) < asfloat(v25)); // 10710
        if (ex) v24 = m2 ? asuint(0.0f) : asuint(-1.0f); // 10718
        if (ex) v33 = asuint(fmad(asfloat(v23), asfloat(v24), 1.0f)); // 10720
        ex = m8; // 10728
    }
    live = live || j_1072c; j_1072c = false; // 1072c
    if (live) {
        ex = m36 && !ex; scc = ex; // 1072c
        if (ex) v25 = asuint(fmad(asfloat(v19), asfloat(v32), asfloat(v25))); // 10730
        if (ex) v33 = asuint(mul_legacy(asfloat(v19), asfloat(v32))); // 10734
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 10738
        if (ex) v24 = asuint(fsub(asfloat(v25), asfloat(v24))); // 1073c
        m2 = ex && (abs(asfloat(v24)) < asfloat(v33)); // 10740
        if (ex) v33 = m2 ? v23 : 0x3f800000u; // 10748
        ex = m36; // 10750
        if (ex) v24 = asuint(fadd(asfloat(v26), asfloat(v30))); // 10754
        if (ex) v23 = asuint(fadd(asfloat(v27), asfloat(v29))); // 10758
        if (ex) v25 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 1075c
        if (ex) v26 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 10760
        s8 = 0x1b6u; // 10764
        s9 = 0xc00000u; // 10768
        s10 = 0x14000000u; // 10770
        if (ex) v29 = asuint(fmad(asfloat(v25), asfloat(v6), asfloat(v23))); // 10774
        if (ex) v27 = asuint(fmad(asfloat(v26), asfloat(v6), asfloat(v24))); // 1077c
        s11 = 0x0u; // 10784
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v31))); // 10788
        m36 = ex; // 1078c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v27), asfloat(v29)), 0.0f); v30 = asuint(t.x); } // 10790
        if (ex) v29 = asuint(mul_legacy(asfloat(v31), asfloat(v17))); // 1079c
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v28))); // 107a0
        m2 = ex && (0.0f > asfloat(v30)); // 107ac
        m8 = m0 || m2; scc = m8; // 107b4
        if (ex) v27 = m8 ? 0x3f800000u : 0x0u; // 107b8
        if (ex) v34 = asuint(mul_legacy(asfloat(v27), asfloat(v22))); // 107c0
        if (ex) v27 = asuint(mul_legacy(asfloat(v4), asfloat(v33))); // 107c4
        if (ex) v4 = asuint(mul_legacy(asfloat(v32), asfloat(v17))); // 107c8
        if (ex) v32 = 0x7fffffffu & v30; // 107cc
        if (ex) v30 = m2 ? v14 : v34; // 107d4
        ex = ex && (0xffffffffu == v21); // 107dc
        j_10840 = j_10840 || (!ex); live = !(!ex); // 107e0
    }
    if (live) {
        if (ex) v34 = m2 ? v20 : v5; // 107ec
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 107f8
        m8 = ex; // 10804
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 10808
        if (ex) v35 = asuint(fsub(asfloat(v33), asfloat(v32))); // 10810
        if (ex) v36 = asuint(fsub(asfloat(v33), asfloat(v31))); // 10814
        if (ex) v33 = 0x3f800000u; // 10818
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 1081c
        ex = ex && (asfloat(v36) < asfloat(v34)); // 10820
        m2 = ex && (asfloat(v32) < asfloat(v31)); // 10824
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 1082c
        if (ex) v33 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 10834
        ex = m8; // 1083c
    }
    live = live || j_10840; j_10840 = false; // 10840
    if (live) {
        ex = m36 && !ex; scc = ex; // 10840
        if (ex) v31 = asuint(fmad(asfloat(v19), asfloat(v4), asfloat(v31))); // 10844
        if (ex) v33 = asuint(mul_legacy(asfloat(v19), asfloat(v4))); // 10848
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 1084c
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v32))); // 10850
        m2 = ex && (abs(asfloat(v31)) < asfloat(v33)); // 10854
        if (ex) v33 = m2 ? v30 : 0x3f800000u; // 1085c
        ex = m36; // 10864
        if (ex) v6 = asuint(mul_legacy(asfloat(v17), asfloat(v6))); // 10868
        s8 = 0x1b6u; // 1086c
        s9 = 0xc00000u; // 10870
        s10 = 0x14000000u; // 10878
        s11 = 0x0u; // 1087c
        if (ex) v26 = asuint(fmad(asfloat(v6), asfloat(v26), asfloat(v26))); // 10880
        if (ex) v25 = asuint(fmad(asfloat(v6), asfloat(v25), asfloat(v25))); // 10884
        if (ex) v29 = asuint(fmad(asfloat(v6), asfloat(v29), asfloat(v29))); // 10888
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v33))); // 1088c
        m36 = ex; // 10890
        if (ex) v24 = asuint(fadd(asfloat(v26), asfloat(v24))); // 10894
        if (ex) v23 = asuint(fadd(asfloat(v25), asfloat(v23))); // 10898
        if (ex) v6 = asuint(fadd(asfloat(v29), asfloat(v28))); // 1089c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v24), asfloat(v23)), 0.0f); v23 = asuint(t.x); } // 108a0
        m2 = ex && (0.0f > asfloat(v23)); // 108b0
        if (ex) v23 = 0x7fffffffu & v23; // 108b8
        m0 = m0 || m2; scc = m0; // 108c0
        if (ex) v24 = m0 ? 0x3f800000u : 0x0u; // 108c4
        if (ex) v22 = asuint(mul_legacy(asfloat(v24), asfloat(v22))); // 108cc
        if (ex) v14 = m2 ? v14 : v22; // 108d0
        ex = ex && (0xffffffffu == v21); // 108d8
        j_1093c = j_1093c || (!ex); live = !(!ex); // 108dc
    }
    if (live) {
        if (ex) v5 = m2 ? v20 : v5; // 108e8
        m2 = ex; // 108f0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 108f8
        if (ex) v4 = asuint(fadd(asfloat(s23), 1.0f)); // 10904
        if (ex) v20 = asuint(fsub(asfloat(v4), asfloat(v23))); // 1090c
        if (ex) v22 = asuint(fsub(asfloat(v4), asfloat(v6))); // 10910
        if (ex) v4 = 0x3f800000u; // 10914
        if (ex) v5 = asuint(mul_legacy(asfloat(v5), asfloat(v20))); // 10918
        ex = ex && (asfloat(v22) < asfloat(v5)); // 1091c
        m0 = ex && (asfloat(v23) < asfloat(v6)); // 10920
        if (ex) v4 = m0 ? asuint(0.0f) : asuint(-1.0f); // 10928
        if (ex) v4 = asuint(fmad(asfloat(v14), asfloat(v4), 1.0f)); // 10930
        ex = m2; // 10938
    }
    live = live || j_1093c; j_1093c = false; // 1093c
    if (live) {
        ex = m36 && !ex; scc = ex; // 1093c
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v17))); // 10940
        if (ex) v6 = asuint(fmad(asfloat(v19), asfloat(v4), asfloat(v6))); // 10944
        if (ex) v4 = asuint(mul_legacy(asfloat(v19), asfloat(v4))); // 10948
        if (ex) v5 = asuint(fsub(asfloat(v6), asfloat(v23))); // 1094c
        if (ex) v6 = asuint(fsub(1.0f, asfloat(v14))); // 10950
        m0 = ex && (abs(asfloat(v5)) < asfloat(v4)); // 10954
        if (ex) v4 = m0 ? v6 : 0x3f800000u; // 1095c
        ex = m36; // 10964
        if (ex) v4 = asuint(mul_legacy(asfloat(v27), asfloat(v4))); // 10968
    }
    live = live || j_1096c; j_1096c = false; // 1096c
    if (live) {
        ex = m6 && !ex; scc = ex; // 1096c
        j_114dc = j_114dc || (!ex); live = !(!ex); // 10970
    }
    if (live) {
        m36 = ex; // 10974
        ex = ex && (0xffffffffu == v21); // 10978
        j_109d4 = j_109d4 || (!ex); live = !(!ex); // 1097c
    }
    if (live) {
        if (ex) v35 = vcc ? v20 : v5; // 10988
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10990
        m0 = ex; // 10998
        if (ex) v27 = asuint(fadd(asfloat(s23), 1.0f)); // 109a0
        if (ex) v36 = asuint(fsub(asfloat(v27), asfloat(v33))); // 109a8
        if (ex) v37 = asuint(fsub(asfloat(v27), asfloat(v32))); // 109ac
        if (ex) v27 = 0x3f800000u; // 109b0
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 109b4
        ex = ex && (asfloat(v37) < asfloat(v35)); // 109b8
        vcc = ex && (asfloat(v33) < asfloat(v32)); // 109bc
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 109c0
        if (ex) v27 = asuint(fmad(asfloat(v27), asfloat(v34), 1.0f)); // 109c8
        ex = m0; // 109d0
    }
    live = live || j_109d4; j_109d4 = false; // 109d4
    if (live) {
        ex = m36 && !ex; scc = ex; // 109d4
        if (ex) v32 = asuint(fmad(asfloat(v19), asfloat(v26), asfloat(v32))); // 109d8
        if (ex) v27 = asuint(mul_legacy(asfloat(v19), asfloat(v26))); // 109dc
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 109e0
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v34))); // 109e4
        vcc = ex && (abs(asfloat(v32)) < asfloat(v27)); // 109e8
        if (ex) v27 = vcc ? v33 : 0x3f800000u; // 109f0
        ex = m36; // 109f4
        if (ex) v32 = asuint(fadd(asfloat(v4), asfloat(v29))); // 109f8
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v28))); // 109fc
        if (ex) v33 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 10a00
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 10a04
        s0 = 0x1b6u; // 10a08
        s1 = 0xc00000u; // 10a0c
        s2 = 0x14000000u; // 10a14
        if (ex) v4 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v23))); // 10a18
        if (ex) v28 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v32))); // 10a20
        s3 = 0x0u; // 10a28
        m36 = ex; // 10a2c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v28)), 0.0f); v34 = asuint(t.x); } // 10a30
        if (ex) v28 = asuint(fadd(asfloat(v31), asfloat(v30))); // 10a3c
        if (ex) v31 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 10a40
        if (ex) v4 = asuint(mul_legacy(asfloat(v26), asfloat(v17))); // 10a44
        if (ex) v26 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v28))); // 10a48
        vcc = ex && (0.0f > asfloat(v34)); // 10a54
        if (ex) v35 = 0x7fffffffu & v34; // 10a58
        if (ex) v30 = vcc ? v14 : v22; // 10a60
        ex = ex && (0xffffffffu == v21); // 10a64
        j_10ac0 = j_10ac0 || (!ex); live = !(!ex); // 10a68
    }
    if (live) {
        if (ex) v36 = vcc ? v20 : v5; // 10a74
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10a7c
        m0 = ex; // 10a84
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 10a8c
        if (ex) v37 = asuint(fsub(asfloat(v34), asfloat(v35))); // 10a94
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v26))); // 10a98
        if (ex) v34 = 0x3f800000u; // 10a9c
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v37))); // 10aa0
        ex = ex && (asfloat(v38) < asfloat(v36)); // 10aa4
        vcc = ex && (asfloat(v35) < asfloat(v26)); // 10aa8
        if (ex) v26 = vcc ? asuint(0.0f) : asuint(-1.0f); // 10aac
        if (ex) v34 = asuint(fmad(asfloat(v26), asfloat(v30), 1.0f)); // 10ab4
        ex = m0; // 10abc
    }
    live = live || j_10ac0; j_10ac0 = false; // 10ac0
    if (live) {
        ex = m36 && !ex; scc = ex; // 10ac0
        if (ex) v26 = asuint(fmad(asfloat(v19), asfloat(v4), asfloat(v26))); // 10ac4
        if (ex) v34 = asuint(mul_legacy(asfloat(v19), asfloat(v4))); // 10ac8
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 10acc
        if (ex) v26 = asuint(fsub(asfloat(v26), asfloat(v35))); // 10ad0
        vcc = ex && (abs(asfloat(v26)) < asfloat(v34)); // 10ad4
        if (ex) v34 = vcc ? v30 : 0x3f800000u; // 10adc
        ex = m36; // 10ae0
        if (ex) v26 = asuint(fadd(asfloat(v32), asfloat(v29))); // 10ae4
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v33))); // 10ae8
        if (ex) v30 = asuint(mul_legacy(asfloat(v33), asfloat(v17))); // 10aec
        if (ex) v32 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 10af0
        s0 = 0x1b6u; // 10af4
        s1 = 0xc00000u; // 10af8
        s2 = 0x14000000u; // 10b00
        if (ex) v29 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v23))); // 10b04
        if (ex) v33 = asuint(fmad(asfloat(v32), asfloat(v6), asfloat(v26))); // 10b0c
        s3 = 0x0u; // 10b14
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v31))); // 10b18
        m36 = ex; // 10b1c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v29), asfloat(v33)), 0.0f); v35 = asuint(t.x); } // 10b20
        if (ex) v33 = asuint(mul_legacy(asfloat(v31), asfloat(v17))); // 10b2c
        if (ex) v29 = asuint(mul_legacy(asfloat(v34), asfloat(v27))); // 10b30
        if (ex) v34 = asuint(mul_legacy(asfloat(v4), asfloat(v17))); // 10b34
        if (ex) v31 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v28))); // 10b38
        vcc = ex && (0.0f > asfloat(v35)); // 10b44
        if (ex) v27 = 0x7fffffffu & v35; // 10b48
        if (ex) v4 = vcc ? v14 : v22; // 10b50
        ex = ex && (0xffffffffu == v21); // 10b54
        j_10bb0 = j_10bb0 || (!ex); live = !(!ex); // 10b58
    }
    if (live) {
        if (ex) v36 = vcc ? v20 : v5; // 10b64
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10b6c
        m0 = ex; // 10b74
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 10b7c
        if (ex) v37 = asuint(fsub(asfloat(v35), asfloat(v27))); // 10b84
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v31))); // 10b88
        if (ex) v35 = 0x3f800000u; // 10b8c
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v37))); // 10b90
        ex = ex && (asfloat(v38) < asfloat(v36)); // 10b94
        vcc = ex && (asfloat(v27) < asfloat(v31)); // 10b98
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 10b9c
        if (ex) v35 = asuint(fmad(asfloat(v27), asfloat(v4), 1.0f)); // 10ba4
        ex = m0; // 10bac
    }
    live = live || j_10bb0; j_10bb0 = false; // 10bb0
    if (live) {
        ex = m36 && !ex; scc = ex; // 10bb0
        if (ex) v31 = asuint(fmad(asfloat(v19), asfloat(v34), asfloat(v31))); // 10bb4
        if (ex) v35 = asuint(mul_legacy(asfloat(v19), asfloat(v34))); // 10bb8
        if (ex) v4 = asuint(fsub(1.0f, asfloat(v4))); // 10bbc
        if (ex) v27 = asuint(fsub(asfloat(v31), asfloat(v27))); // 10bc0
        vcc = ex && (abs(asfloat(v27)) < asfloat(v35)); // 10bc4
        if (ex) v35 = vcc ? v4 : 0x3f800000u; // 10bcc
        ex = m36; // 10bd0
        if (ex) v4 = asuint(fadd(asfloat(v23), asfloat(v30))); // 10bd4
        if (ex) v31 = asuint(fadd(asfloat(v26), asfloat(v32))); // 10bd8
        if (ex) v23 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 10bdc
        if (ex) v26 = asuint(mul_legacy(asfloat(v32), asfloat(v17))); // 10be0
        s0 = 0x1b6u; // 10be4
        s1 = 0xc00000u; // 10be8
        s2 = 0x14000000u; // 10bf0
        if (ex) v27 = asuint(fmad(asfloat(v23), asfloat(v6), asfloat(v4))); // 10bf4
        if (ex) v30 = asuint(fmad(asfloat(v26), asfloat(v6), asfloat(v31))); // 10bfc
        s3 = 0x0u; // 10c04
        if (ex) v32 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 10c08
        if (ex) v29 = asuint(mul_legacy(asfloat(v34), asfloat(v17))); // 10c0c
        m36 = ex; // 10c10
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v27), asfloat(v30)), 0.0f); v30 = asuint(t.x); } // 10c14
        if (ex) v27 = asuint(fadd(asfloat(v28), asfloat(v33))); // 10c20
        if (ex) v28 = asuint(mul_legacy(asfloat(v33), asfloat(v17))); // 10c24
        if (ex) v33 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v27))); // 10c28
        vcc = ex && (0.0f > asfloat(v30)); // 10c34
        if (ex) v34 = 0x7fffffffu & v30; // 10c38
        if (ex) v30 = vcc ? v14 : v22; // 10c40
        ex = ex && (0xffffffffu == v21); // 10c44
        j_10ca0 = j_10ca0 || (!ex); live = !(!ex); // 10c48
    }
    if (live) {
        if (ex) v36 = vcc ? v20 : v5; // 10c54
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10c5c
        m0 = ex; // 10c64
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 10c6c
        if (ex) v37 = asuint(fsub(asfloat(v35), asfloat(v34))); // 10c74
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v33))); // 10c78
        if (ex) v35 = 0x3f800000u; // 10c7c
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v37))); // 10c80
        ex = ex && (asfloat(v38) < asfloat(v36)); // 10c84
        vcc = ex && (asfloat(v34) < asfloat(v33)); // 10c88
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 10c8c
        if (ex) v35 = asuint(fmad(asfloat(v33), asfloat(v30), 1.0f)); // 10c94
        ex = m0; // 10c9c
    }
    live = live || j_10ca0; j_10ca0 = false; // 10ca0
    if (live) {
        ex = m36 && !ex; scc = ex; // 10ca0
        if (ex) v33 = asuint(fmad(asfloat(v19), asfloat(v29), asfloat(v33))); // 10ca4
        if (ex) v35 = asuint(mul_legacy(asfloat(v19), asfloat(v29))); // 10ca8
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 10cac
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v34))); // 10cb0
        vcc = ex && (abs(asfloat(v33)) < asfloat(v35)); // 10cb4
        if (ex) v35 = vcc ? v30 : 0x3f800000u; // 10cbc
        ex = m36; // 10cc0
        if (ex) v30 = asuint(fadd(asfloat(v4), asfloat(v23))); // 10ccc
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v26))); // 10cd0
        s0 = 0x1b6u; // 10cd4
        s1 = 0xc00000u; // 10cd8
        s2 = 0x14000000u; // 10ce0
        if (ex) v4 = asuint(fsub(asfloat(v24), asfloat(v30))); // 10ce4
        if (ex) v24 = asuint(fsub(asfloat(v25), asfloat(v31))); // 10ce8
        s3 = 0x0u; // 10cec
        if (ex) v4 = asuint(fmad(asfloat(v4), asfloat(v6), asfloat(v30))); // 10cf0
        if (ex) v24 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v31))); // 10cf8
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v24)), 0.0f); v4 = asuint(t.x); } // 10d04
        vcc = ex && (0.0f > asfloat(v4)); // 10d14
        if (ex) v4 = asuint(mul_legacy(asfloat(v32), asfloat(v35))); // 10d18
    }
    // ---- exchange count 7: s_bcnt1 of vcc at 10d1c. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[7u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_7 = xcount[7u * 2u + (gi >> 6u)];
    if (live) {
        s8 = xc_7; scc = s8 != 0u; // s_bcnt1 over the console wave: exchange count 7 // 10d1c
        j_114dc = j_114dc || (!scc); live = !(!scc); // 10d20
    }
    if (live) {
        if (ex) v33 = asuint(fmul(asfloat(v17), asfloat(v23))); // 10d24
        if (ex) v32 = asuint(fmul(asfloat(v17), asfloat(v26))); // 10d28
        if (ex) v26 = asuint(fadd(asfloat(v27), asfloat(v28))); // 10d2c
        if (ex) v27 = asuint(fmul(asfloat(v17), asfloat(v28))); // 10d30
        m36 = ex; // 10d34
        if (ex) v23 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v30))); // 10d38
        if (ex) v24 = asuint(fmad(asfloat(v32), asfloat(v6), asfloat(v31))); // 10d40
        if (ex) v28 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 10d48
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v24)), 0.0f); v24 = asuint(t.x); } // 10d50
        vcc = ex && (0.0f > asfloat(v24)); // 10d60
        if (ex) v25 = 0x7fffffffu & v24; // 10d64
        if (ex) v23 = vcc ? 0x3f800000u : 0x0u; // 10d6c
        if (ex) v34 = asuint(mul_legacy(asfloat(v23), asfloat(v22))); // 10d74
        if (ex) v23 = asuint(fmul(asfloat(v17), asfloat(v29))); // 10d78
        if (ex) v24 = vcc ? v14 : v34; // 10d7c
        ex = ex && (0xffffffffu == v21); // 10d80
        j_10ddc = j_10ddc || (!ex); live = !(!ex); // 10d84
    }
    if (live) {
        if (ex) v34 = vcc ? v20 : v5; // 10d90
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10d98
        m0 = ex; // 10da0
        if (ex) v29 = asuint(fadd(asfloat(s23), 1.0f)); // 10da8
        if (ex) v35 = asuint(fsub(asfloat(v29), asfloat(v25))); // 10db0
        if (ex) v29 = asuint(fsub(asfloat(v29), asfloat(v28))); // 10db4
        if (ex) v35 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 10db8
        if (ex) v34 = 0x3f800000u; // 10dbc
        ex = ex && (asfloat(v29) < asfloat(v35)); // 10dc0
        vcc = ex && (asfloat(v25) < asfloat(v28)); // 10dc4
        if (ex) v25 = vcc ? asuint(0.0f) : asuint(-1.0f); // 10dc8
        if (ex) v34 = asuint(fmad(asfloat(v24), asfloat(v25), 1.0f)); // 10dd0
        ex = m0; // 10dd8
    }
    live = live || j_10ddc; j_10ddc = false; // 10ddc
    if (live) {
        ex = m36 && !ex; scc = ex; // 10ddc
        if (ex) v28 = asuint(fmad(asfloat(v23), asfloat(v19), asfloat(v28))); // 10de0
        if (ex) v29 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 10de4
        if (ex) v24 = asuint(fsub(1.0f, asfloat(v24))); // 10de8
        if (ex) v25 = asuint(fsub(asfloat(v28), asfloat(v25))); // 10dec
        vcc = ex && (abs(asfloat(v25)) < asfloat(v29)); // 10df0
        if (ex) v34 = vcc ? v24 : 0x3f800000u; // 10df8
        ex = m36; // 10dfc
        if (ex) v24 = asuint(fadd(asfloat(v30), asfloat(v33))); // 10e00
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v33))); // 10e04
        if (ex) v25 = asuint(fadd(asfloat(v31), asfloat(v32))); // 10e08
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v32))); // 10e0c
        s0 = 0x1b6u; // 10e10
        s1 = 0xc00000u; // 10e14
        if (ex) v30 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 10e1c
        s2 = 0x14000000u; // 10e24
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 10e28
        s3 = 0x0u; // 10e30
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 10e34
        if (ex) v27 = asuint(fmul(asfloat(v17), asfloat(v27))); // 10e38
        if (ex) v4 = asuint(mul_legacy(asfloat(v34), asfloat(v4))); // 10e3c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v31)), 0.0f); v30 = asuint(t.x); } // 10e40
        if (ex) v23 = asuint(fmul(asfloat(v17), asfloat(v23))); // 10e4c
        m36 = ex; // 10e50
        if (ex) v33 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 10e54
        vcc = ex && (0.0f > asfloat(v30)); // 10e60
        if (ex) v32 = 0x7fffffffu & v30; // 10e64
        if (ex) v31 = vcc ? 0x3f800000u : 0x0u; // 10e6c
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v22))); // 10e74
        if (ex) v31 = vcc ? v14 : v31; // 10e78
        ex = ex && (0xffffffffu == v21); // 10e7c
        j_10ed8 = j_10ed8 || (!ex); live = !(!ex); // 10e80
    }
    if (live) {
        if (ex) v34 = vcc ? v20 : v5; // 10e8c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10e94
        m0 = ex; // 10e9c
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 10ea4
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v32))); // 10eac
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v33))); // 10eb0
        if (ex) v30 = 0x3f800000u; // 10eb4
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 10eb8
        ex = ex && (asfloat(v36) < asfloat(v34)); // 10ebc
        vcc = ex && (asfloat(v32) < asfloat(v33)); // 10ec0
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 10ec4
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 10ecc
        ex = m0; // 10ed4
    }
    live = live || j_10ed8; j_10ed8 = false; // 10ed8
    if (live) {
        ex = m36 && !ex; scc = ex; // 10ed8
        if (ex) v33 = asuint(fmad(asfloat(v23), asfloat(v19), asfloat(v33))); // 10edc
        if (ex) v30 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 10ee0
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 10ee4
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v32))); // 10ee8
        vcc = ex && (abs(asfloat(v32)) < asfloat(v30)); // 10eec
        if (ex) v30 = vcc ? v31 : 0x3f800000u; // 10ef4
        ex = m36; // 10ef8
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 10efc
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 10f00
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 10f04
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v28))); // 10f08
        s0 = 0x1b6u; // 10f0c
        s1 = 0xc00000u; // 10f10
        s2 = 0x14000000u; // 10f18
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 10f1c
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 10f24
        s3 = 0x0u; // 10f2c
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 10f30
        if (ex) v27 = asuint(fmul(asfloat(v17), asfloat(v27))); // 10f34
        if (ex) v4 = asuint(mul_legacy(asfloat(v30), asfloat(v4))); // 10f38
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 10f3c
        if (ex) v23 = asuint(fmul(asfloat(v17), asfloat(v23))); // 10f48
        m36 = ex; // 10f4c
        if (ex) v33 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 10f50
        vcc = ex && (0.0f > asfloat(v31)); // 10f5c
        if (ex) v32 = vcc ? 0x3f800000u : 0x0u; // 10f60
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v22))); // 10f68
        if (ex) v32 = 0x7fffffffu & v31; // 10f6c
        if (ex) v31 = vcc ? v14 : v34; // 10f74
        ex = ex && (0xffffffffu == v21); // 10f78
        j_10fd4 = j_10fd4 || (!ex); live = !(!ex); // 10f7c
    }
    if (live) {
        if (ex) v34 = vcc ? v20 : v5; // 10f88
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10f90
        m0 = ex; // 10f98
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 10fa0
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v32))); // 10fa8
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v33))); // 10fac
        if (ex) v30 = 0x3f800000u; // 10fb0
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 10fb4
        ex = ex && (asfloat(v36) < asfloat(v34)); // 10fb8
        vcc = ex && (asfloat(v32) < asfloat(v33)); // 10fbc
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 10fc0
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 10fc8
        ex = m0; // 10fd0
    }
    live = live || j_10fd4; j_10fd4 = false; // 10fd4
    if (live) {
        ex = m36 && !ex; scc = ex; // 10fd4
        if (ex) v33 = asuint(fmad(asfloat(v23), asfloat(v19), asfloat(v33))); // 10fd8
        if (ex) v30 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 10fdc
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 10fe0
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v32))); // 10fe4
        vcc = ex && (abs(asfloat(v32)) < asfloat(v30)); // 10fe8
        if (ex) v30 = vcc ? v31 : 0x3f800000u; // 10ff0
        ex = m36; // 10ff4
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 10ff8
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 10ffc
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 11000
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v28))); // 11004
        s0 = 0x1b6u; // 11008
        s1 = 0xc00000u; // 1100c
        s2 = 0x14000000u; // 11014
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 11018
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 11020
        s3 = 0x0u; // 11028
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 1102c
        if (ex) v27 = asuint(fmul(asfloat(v17), asfloat(v27))); // 11030
        if (ex) v4 = asuint(mul_legacy(asfloat(v30), asfloat(v4))); // 11034
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 11038
        if (ex) v23 = asuint(fmul(asfloat(v17), asfloat(v23))); // 11044
        m36 = ex; // 11048
        vcc = ex && (0.0f > asfloat(v31)); // 11050
        if (ex) v33 = 0x7fffffffu & v31; // 11054
        if (ex) v32 = vcc ? 0x3f800000u : 0x0u; // 1105c
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v22))); // 11064
        if (ex) v32 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 11068
        if (ex) v30 = vcc ? v14 : v34; // 11070
        ex = ex && (0xffffffffu == v21); // 11074
        j_110d0 = j_110d0 || (!ex); live = !(!ex); // 11078
    }
    if (live) {
        if (ex) v34 = vcc ? v20 : v5; // 11084
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 1108c
        m0 = ex; // 11094
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 1109c
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 110a4
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 110a8
        if (ex) v31 = 0x3f800000u; // 110ac
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 110b0
        ex = ex && (asfloat(v36) < asfloat(v34)); // 110b4
        vcc = ex && (asfloat(v33) < asfloat(v32)); // 110b8
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 110bc
        if (ex) v31 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 110c4
        ex = m0; // 110cc
    }
    live = live || j_110d0; j_110d0 = false; // 110d0
    if (live) {
        ex = m36 && !ex; scc = ex; // 110d0
        if (ex) v32 = asuint(fmad(asfloat(v23), asfloat(v19), asfloat(v32))); // 110d4
        if (ex) v31 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 110d8
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 110dc
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 110e0
        vcc = ex && (abs(asfloat(v32)) < asfloat(v31)); // 110e4
        if (ex) v31 = vcc ? v30 : 0x3f800000u; // 110ec
        ex = m36; // 110f0
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 110f4
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 110f8
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 110fc
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v28))); // 11100
        s0 = 0x1b6u; // 11104
        s1 = 0xc00000u; // 11108
        s2 = 0x14000000u; // 11110
        if (ex) v30 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 11114
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 1111c
        s3 = 0x0u; // 11124
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 11128
        if (ex) v27 = asuint(fmul(asfloat(v17), asfloat(v27))); // 1112c
        if (ex) v4 = asuint(mul_legacy(asfloat(v31), asfloat(v4))); // 11130
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v32)), 0.0f); v30 = asuint(t.x); } // 11134
        if (ex) v23 = asuint(fmul(asfloat(v17), asfloat(v23))); // 11140
        m36 = ex; // 11144
        vcc = ex && (0.0f > asfloat(v30)); // 1114c
        if (ex) v33 = 0x7fffffffu & v30; // 11150
        if (ex) v32 = vcc ? 0x3f800000u : 0x0u; // 11158
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v22))); // 11160
        if (ex) v32 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 11164
        if (ex) v30 = vcc ? v14 : v34; // 1116c
        ex = ex && (0xffffffffu == v21); // 11170
        j_111cc = j_111cc || (!ex); live = !(!ex); // 11174
    }
    if (live) {
        if (ex) v34 = vcc ? v20 : v5; // 11180
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 11188
        m0 = ex; // 11190
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 11198
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 111a0
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 111a4
        if (ex) v31 = 0x3f800000u; // 111a8
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 111ac
        ex = ex && (asfloat(v36) < asfloat(v34)); // 111b0
        vcc = ex && (asfloat(v33) < asfloat(v32)); // 111b4
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 111b8
        if (ex) v31 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 111c0
        ex = m0; // 111c8
    }
    live = live || j_111cc; j_111cc = false; // 111cc
    if (live) {
        ex = m36 && !ex; scc = ex; // 111cc
        if (ex) v32 = asuint(fmad(asfloat(v23), asfloat(v19), asfloat(v32))); // 111d0
        if (ex) v31 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 111d4
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 111d8
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 111dc
        vcc = ex && (abs(asfloat(v32)) < asfloat(v31)); // 111e0
        if (ex) v31 = vcc ? v30 : 0x3f800000u; // 111e8
        ex = m36; // 111ec
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 111f0
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 111f4
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 111f8
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v28))); // 111fc
        s0 = 0x1b6u; // 11200
        s1 = 0xc00000u; // 11204
        s2 = 0x14000000u; // 1120c
        if (ex) v30 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 11210
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 11218
        s3 = 0x0u; // 11220
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 11224
        if (ex) v27 = asuint(fmul(asfloat(v17), asfloat(v27))); // 11228
        if (ex) v4 = asuint(mul_legacy(asfloat(v31), asfloat(v4))); // 1122c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v32)), 0.0f); v30 = asuint(t.x); } // 11230
        if (ex) v23 = asuint(fmul(asfloat(v17), asfloat(v23))); // 1123c
        m36 = ex; // 11240
        vcc = ex && (0.0f > asfloat(v30)); // 11248
        if (ex) v33 = 0x7fffffffu & v30; // 1124c
        if (ex) v32 = vcc ? 0x3f800000u : 0x0u; // 11254
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v22))); // 1125c
        if (ex) v32 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 11260
        if (ex) v30 = vcc ? v14 : v34; // 11268
        ex = ex && (0xffffffffu == v21); // 1126c
        j_112c8 = j_112c8 || (!ex); live = !(!ex); // 11270
    }
    if (live) {
        if (ex) v34 = vcc ? v20 : v5; // 1127c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 11284
        m0 = ex; // 1128c
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 11294
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 1129c
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 112a0
        if (ex) v31 = 0x3f800000u; // 112a4
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 112a8
        ex = ex && (asfloat(v36) < asfloat(v34)); // 112ac
        vcc = ex && (asfloat(v33) < asfloat(v32)); // 112b0
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 112b4
        if (ex) v31 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 112bc
        ex = m0; // 112c4
    }
    live = live || j_112c8; j_112c8 = false; // 112c8
    if (live) {
        ex = m36 && !ex; scc = ex; // 112c8
        if (ex) v32 = asuint(fmad(asfloat(v23), asfloat(v19), asfloat(v32))); // 112cc
        if (ex) v31 = asuint(mul_legacy(asfloat(v23), asfloat(v19))); // 112d0
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 112d4
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 112d8
        vcc = ex && (abs(asfloat(v32)) < asfloat(v31)); // 112dc
        if (ex) v31 = vcc ? v30 : 0x3f800000u; // 112e4
        ex = m36; // 112e8
        if (ex) v30 = asuint(fadd(asfloat(v24), asfloat(v29))); // 112ec
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 112f0
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 112f4
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v28))); // 112f8
        s0 = 0x1b6u; // 112fc
        s1 = 0xc00000u; // 11300
        s2 = 0x14000000u; // 11308
        if (ex) v24 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v30))); // 1130c
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 11314
        s3 = 0x0u; // 1131c
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 11320
        if (ex) v27 = asuint(fmul(asfloat(v17), asfloat(v27))); // 11324
        m36 = ex; // 11328
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v24), asfloat(v32)), 0.0f); v32 = asuint(t.x); } // 1132c
        vcc = ex && (0.0f > asfloat(v32)); // 1133c
        if (ex) v33 = 0x7fffffffu & v32; // 11340
        if (ex) v24 = vcc ? 0x3f800000u : 0x0u; // 11348
        if (ex) v34 = asuint(mul_legacy(asfloat(v24), asfloat(v22))); // 11350
        if (ex) v24 = asuint(mul_legacy(asfloat(v31), asfloat(v4))); // 11354
        if (ex) v4 = asuint(fmul(asfloat(v17), asfloat(v23))); // 11358
        if (ex) v23 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 1135c
        if (ex) v32 = vcc ? v14 : v34; // 11364
        ex = ex && (0xffffffffu == v21); // 11368
        j_113c4 = j_113c4 || (!ex); live = !(!ex); // 1136c
    }
    if (live) {
        if (ex) v34 = vcc ? v20 : v5; // 11378
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 11380
        m0 = ex; // 11388
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 11390
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 11398
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v23))); // 1139c
        if (ex) v31 = 0x3f800000u; // 113a0
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 113a4
        ex = ex && (asfloat(v36) < asfloat(v34)); // 113a8
        vcc = ex && (asfloat(v33) < asfloat(v23)); // 113ac
        if (ex) v23 = vcc ? asuint(0.0f) : asuint(-1.0f); // 113b0
        if (ex) v31 = asuint(fmad(asfloat(v32), asfloat(v23), 1.0f)); // 113b8
        ex = m0; // 113c0
    }
    live = live || j_113c4; j_113c4 = false; // 113c4
    if (live) {
        ex = m36 && !ex; scc = ex; // 113c4
        if (ex) v23 = asuint(fmad(asfloat(v4), asfloat(v19), asfloat(v23))); // 113c8
        if (ex) v31 = asuint(mul_legacy(asfloat(v4), asfloat(v19))); // 113cc
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v32))); // 113d0
        if (ex) v23 = asuint(fsub(asfloat(v23), asfloat(v33))); // 113d4
        vcc = ex && (abs(asfloat(v23)) < asfloat(v31)); // 113d8
        if (ex) v31 = vcc ? v32 : 0x3f800000u; // 113e0
        ex = m36; // 113e4
        if (ex) v23 = asuint(fadd(asfloat(v30), asfloat(v29))); // 113e8
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 113ec
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 113f0
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v28))); // 113f4
        s0 = 0x1b6u; // 113f8
        s1 = 0xc00000u; // 113fc
        s2 = 0x14000000u; // 11404
        if (ex) v23 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v23))); // 11408
        if (ex) v25 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 1140c
        s3 = 0x0u; // 11410
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v25)), 0.0f); v25 = asuint(t.x); } // 11414
        if (ex) v23 = asuint(fadd(asfloat(v26), asfloat(v27))); // 11420
        if (ex) v26 = asuint(fmul(asfloat(v17), asfloat(v27))); // 11424
        m24 = ex; // 11428
        if (ex) v23 = asuint(fmad(asfloat(v26), asfloat(v6), asfloat(v23))); // 1142c
        vcc = ex && (0.0f > asfloat(v25)); // 11434
        if (ex) v28 = vcc ? 0x3f800000u : 0x0u; // 11438
        if (ex) v27 = asuint(mul_legacy(asfloat(v28), asfloat(v22))); // 11440
        if (ex) v22 = asuint(mul_legacy(asfloat(v31), asfloat(v24))); // 11444
        if (ex) v24 = 0x7fffffffu & v25; // 11448
        if (ex) v6 = vcc ? v14 : v27; // 11450
        ex = ex && (0xffffffffu == v21); // 11454
        j_114b0 = j_114b0 || (!ex); live = !(!ex); // 11458
    }
    if (live) {
        if (ex) v5 = vcc ? v20 : v5; // 11464
        if (ex) v4 = 0x3f800000u; // 11468
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 11470
        m0 = ex; // 11478
        if (ex) v17 = asuint(fadd(asfloat(s23), 1.0f)); // 11480
        if (ex) v14 = asuint(fsub(asfloat(v17), asfloat(v24))); // 11488
        if (ex) v19 = asuint(fsub(asfloat(v17), asfloat(v23))); // 1148c
        if (ex) v5 = asuint(mul_legacy(asfloat(v5), asfloat(v14))); // 11490
        ex = ex && (asfloat(v19) < asfloat(v5)); // 11494
        vcc = ex && (asfloat(v24) < asfloat(v23)); // 11498
        if (ex) v4 = vcc ? asuint(0.0f) : asuint(-1.0f); // 1149c
        if (ex) v4 = asuint(fmad(asfloat(v6), asfloat(v4), 1.0f)); // 114a4
        ex = m0; // 114ac
    }
    live = live || j_114b0; j_114b0 = false; // 114b0
    if (live) {
        ex = m24 && !ex; scc = ex; // 114b0
        if (ex) v4 = asuint(fmul(asfloat(v17), asfloat(v4))); // 114b4
        if (ex) v6 = asuint(fsub(1.0f, asfloat(v6))); // 114b8
        if (ex) v23 = asuint(fmad(asfloat(v4), asfloat(v19), asfloat(v23))); // 114bc
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v19))); // 114c0
        if (ex) v5 = asuint(fsub(asfloat(v23), asfloat(v24))); // 114c4
        vcc = ex && (abs(asfloat(v5)) < asfloat(v4)); // 114c8
        if (ex) v4 = vcc ? v6 : 0x3f800000u; // 114d0
        ex = m24; // 114d4
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v22))); // 114d8
    }
    live = live || j_114dc; j_114dc = false; // 114dc
    if (live) {
        ex = m6; // 114dc
        if (ex) v5 = asuint(fadd(-1.0f, asfloat(v4))); // 114e0
        if (ex) v6 = asuint(saturate(mul_legacy(asfloat(v13), asfloat(v18)))); // 114e4
        if (ex) v5 = asuint(fmad(asfloat(v5), asfloat(v12), 1.0f)); // 114ec
        if (ex) v4 = asuint(fsub(asfloat(v4), asfloat(v5))); // 114f4
        if (ex) v5 = asuint(saturate(fmad(asfloat(v4), asfloat(v6), asfloat(v5)))); // 114f8
        if (ex) v15 = asuint(mul_legacy(asfloat(v5), asfloat(v15))); // 11500
    }
    live = live || j_11504; j_11504 = false; // 11504
    if (live) {
        ex = m32; // 11504
        if (ex) v4 = asuint(fsub(1.0f, asfloat(v15))); // 11510
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 11518
        if (ex) v15 = asuint(fmad(asfloat(s0), asfloat(v4), asfloat(v15))); // 11524
    }
    live = live || j_11528; j_11528 = false; // 11528
    if (live) {
        ex = m60; // 11528
        if (ex) v4 = asuint(sqrt_(asfloat(v11))); // 1153c
        vcc = ex && (0x0u != v7); // 11540
        if (ex) v11 = v8; // 11544
    }
    // ---- exchange count 8: s_bcnt1 of vcc at 11548. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[8u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_8 = xcount[8u * 2u + (gi >> 6u)];
    if (live) {
        s0 = xc_8; scc = s0 != 0u; // s_bcnt1 over the console wave: exchange count 8 // 11548
        if (ex) v5 = v4; // 1154c
        if (ex) v6 = v4; // 11550
        if (ex) v7 = v4; // 11554
        if (ex) rwtex(e_0_7e0)[uint2(v1, v0)] = asfloat(uint4(v4, v5, v6, v7)); // 1155c
        if (ex) rwtex(e_0_7c0)[uint2(v1, v0)] = asfloat(uint4(v8, v9, v10, v11)); // 11568
        j_1162c = j_1162c || (!scc); live = !(!scc); // 11574
    }
    // ---- 11578-11628: where any lane of the console wave had its bit set (the count just above, under the
    // branch past this block), the first lane sets bit 14 of the tile's word in the buffer at table 0 +0x780, index
    // (s87 >> 4) * nx + (s86 >> 4) + 2 * nx * ny (nx, ny: the width and height of table 1 +0x80, dwords 0x44 and 0x48,
    // in tiles of 16, rounded up). The word and the value are the same for every thread of the group; each host wave
    // with such a thread ORs the bit atomically, keeping the word's other bits. ----
    {
        bool mark = live;
        if (WaveActiveAnyTrue(mark) && WaveIsFirstLane())
        {
            uint2 wh = raw_const(e_1_80, sh_1_80, 0x44u);
            uint nx = (uint(asfloat(view_dword(wh, 0u))) + 15u) >> 4u;
            uint ny = (uint(asfloat(view_dword(wh, 1u))) + 15u) >> 4u;
            uint i = nx * (s87 >> 4u) + (s86 >> 4u) + ((ny * nx) << 1u);
            mark_tile(e_0_780, i);
        }
    }
    live = live || j_11628; j_11628 = false; // 11628
    live = live || j_1162c; j_1162c = false; // 1162c
    if (live) {
        if (ex) v4 = asuint(sqrt_(asfloat(v15))); // 1162c
        if (ex) v5 = v4; // 11630
        if (ex) v6 = v4; // 11634
        if (ex) v7 = v4; // 11638
        if (ex) rwtex(e_0_7e0)[uint2(v16, v0)] = asfloat(uint4(v4, v5, v6, v7)); // 1163c
        if (ex) rwtex(e_0_7c0)[uint2(v16, v0)] = asfloat(uint4(v8, v9, v10, v11)); // 11648
    }
    live = live || j_11654; j_11654 = false; // 11654

}
