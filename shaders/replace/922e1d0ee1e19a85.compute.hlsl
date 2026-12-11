// 922e1d0ee1e19a85, compute: cascadeshadows_rendering:CS_ShadowRenderTiledCascadesAlphaCB_9945271c_Wrapped. The checkerboard form of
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
// - two loops (0x59b8-0x5e40, 0xa778-0xac00): a backward branch on SCC (a scalar counter, 4 passes) is a [loop] for (;;) around the
//   instructions from its target to it, left where the lane's own branch does not go back. No branch inside a
//   loop leaves it past its back edge, and no exchange (below) is in a loop (both checked by emit.py).
// - v_mbcnt of all lanes: the lane's index in its console wave (gi & 63).
// - every float operation keeps the console's form where the sign of a zero could come out (vmax, vmin), also
//   where 191ecaed66eea3b1's file found it cannot (pmax, pmin there).
//
// The wave. The console wave is threads 64 w .. 64 w + 63 of the group (x fastest: eight rows of 8), two waves a
// group. Where the program uses the wave, its value is made through group memory at the top level of main
// (every thread reaches each barrier: they are outside every `if (live)` and every loop):
// - 13 s_bcnt1 of a lane mask (VCC, or a mask made from VCC and EXEC): the count of the console wave's lanes
//   at that point (live and ex) with the bit set, each such thread adding 1 to its wave's word (xcount).
//   s_cbranch_scc on it, and s_cselect on it, are then the console's for every lane.
// - 4 v_readfirstlane of a value that differs between lanes, each the start of a test whether every lane's
//   value equals the first lane's (v_cmp_eq_f32, s_xor_b64 with EXEC, s_bcnt1, s_cbranch_scc0 past the block that
//   filters it): the least lane of the console wave with live and ex (xfirst), and its value (xval). With the count
//   after it, the test and the skip are the console's.
// - the least and the greatest over the console wave (0xace8-0xad90): s_or_saveexec_b64 with -1, DPP8, row_mirror,
//   v_permlanex16 and v_readlane 32 and 0, over the lanes in EXEC (the others give +inf / -inf): here an atomic
//   min and max of an order-preserving key of the float (xmin, xmax). -0 orders below +0, as v_min_f32 and
//   v_max_f32 order it; a NaN is passed over, as they pass over a NaN beside a number. The scratch registers v2 and
//   v3 are not read after it.
// - every other v_readfirstlane reads a value made from scalar registers and constants alone (each traced back
//   to them, slice.py): the lane's own value.
// - the first lane's work at 0xae1c-0xae84 (s_ff1 of EXEC, v_cmpx with the lane index): it reads one texel of table 1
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
groupshared uint xcount[26];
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
        v71 = 0u, v72 = 0u, v73 = 0u, v74 = 0u, v75 = 0u, v76 = 0u, v77 = 0u, v78 = 0u, v79 = 0u, v80 = 0u,
        v81 = 0u, v82 = 0u, v83 = 0u, v84 = 0u, v85 = 0u, v86 = 0u, v87 = 0u, v88 = 0u, v89 = 0u, v90 = 0u,
        v91 = 0u, v92 = 0u, v93 = 0u, v94 = 0u, v95 = 0u, v96 = 0u, v97 = 0u, v98 = 0u, v99 = 0u;
    uint s0 = 0u, s1 = 0u, s2 = 0u, s3 = 0u, s7 = 0u, s8 = 0u, s9 = 0u, s10 = 0u, s11 = 0u, s12 = 0u, s13 = 0u,
        s14 = 0u, s15 = 0u, s16 = 0u, s17 = 0u, s18 = 0u, s19 = 0u, s20 = 0u, s21 = 0u, s22 = 0u, s23 = 0u,
        s24 = 0u, s25 = 0u, s26 = 0u, s27 = 0u, s28 = 0u, s29 = 0u, s30 = 0u, s31 = 0u, s32 = 0u, s33 = 0u,
        s34 = 0u, s35 = 0u, s36 = 0u, s37 = 0u, s38 = 0u, s39 = 0u, s40 = 0u, s41 = 0u, s42 = 0u, s43 = 0u,
        s44 = 0u, s45 = 0u, s46 = 0u, s47 = 0u, s48 = 0u, s49 = 0u, s50 = 0u, s51 = 0u, s52 = 0u, s53 = 0u,
        s54 = 0u, s55 = 0u, s58 = 0u, s59 = 0u, s66 = 0u, s67 = 0u, s68 = 0u, s69 = 0u, s70 = 0u, s71 = 0u,
        s72 = 0u, s73 = 0u, s74 = 0u, s75 = 0u, s76 = 0u, s77 = 0u, s78 = 0u, s79 = 0u, s80 = 0u, s81 = 0u,
        s82 = 0u, s83 = 0u, s84 = 0u, s86 = 0u, s87 = 0u, s88 = 0u, s89 = 0u, s90 = 0u, s92 = 0u, s93 = 0u,
        s94 = 0u, s95 = 0u;
    bool m0 = false, m2 = false, m6 = false, m8 = false, m10 = false, m12 = false, m14 = false, m16 = false,
        m18 = false, m20 = false, m22 = false, m24 = false, m26 = false, m28 = false, m30 = false, m32 = false,
        m34 = false, m36 = false, m38 = false, m40 = false, m42 = false, m44 = false, m46 = false, m48 = false,
        m50 = false, m52 = false, m54 = false, m56 = false, m58 = false, m60 = false, m62 = false, m64 = false,
        m66 = false, m68 = false, m70 = false, m72 = false, m78 = false, m84 = false;
    bool ex = true, vcc = false, scc = false, live = true;
    bool j_000fc = false, j_00628 = false, j_009ac = false, j_009e8 = false, j_009ec = false, j_00a34 = false,
        j_00a3c = false, j_00a48 = false, j_00a54 = false, j_00a58 = false, j_00db8 = false, j_00f30 = false,
        j_00f40 = false, j_00f48 = false, j_00fec = false, j_00ff8 = false, j_01054 = false, j_01060 = false,
        j_012b8 = false, j_012ec = false, j_0141c = false, j_01540 = false, j_015b8 = false, j_015c4 = false,
        j_01628 = false, j_01694 = false, j_01704 = false, j_01b88 = false, j_01bac = false, j_01c00 = false,
        j_01c64 = false, j_01d08 = false, j_01d50 = false, j_01ddc = false, j_01dec = false, j_02670 = false,
        j_0267c = false, j_02690 = false, j_026a8 = false, j_03240 = false, j_03614 = false, j_03620 = false,
        j_03708 = false, j_03718 = false, j_03d54 = false, j_03d60 = false, j_03d64 = false, j_03dc4 = false,
        j_03e00 = false, j_03e54 = false, j_04254 = false, j_04288 = false, j_04290 = false, j_0435c = false,
        j_04384 = false, j_043b4 = false, j_043d8 = false, j_04400 = false, j_04414 = false, j_04440 = false,
        j_0446c = false, j_044dc = false, j_04514 = false, j_0456c = false, j_045d0 = false, j_04628 = false,
        j_0466c = false, j_046e0 = false, j_0497c = false, j_04a88 = false, j_04b98 = false, j_04ca8 = false,
        j_04dd4 = false, j_04ef4 = false, j_05014 = false, j_05134 = false, j_05254 = false, j_05374 = false,
        j_05494 = false, j_055a4 = false, j_055d4 = false, j_0563c = false, j_05734 = false, j_05830 = false,
        j_0592c = false, j_059b8 = false, j_05a98 = false, j_05bb8 = false, j_05cd8 = false, j_05df8 = false,
        j_05e44 = false, j_05e70 = false, j_05eb4 = false, j_05eb8 = false, j_06078 = false, j_060ac = false,
        j_061dc = false, j_06300 = false, j_06378 = false, j_06384 = false, j_063e8 = false, j_06454 = false,
        j_064c4 = false, j_06948 = false, j_0696c = false, j_069c0 = false, j_06a24 = false, j_06ac8 = false,
        j_06b10 = false, j_06b9c = false, j_06bac = false, j_07430 = false, j_0743c = false, j_07450 = false,
        j_07468 = false, j_08000 = false, j_083d4 = false, j_083e0 = false, j_084c8 = false, j_084d8 = false,
        j_08b14 = false, j_08b20 = false, j_08b24 = false, j_08b84 = false, j_08bc0 = false, j_08c14 = false,
        j_09014 = false, j_09048 = false, j_09050 = false, j_0911c = false, j_09144 = false, j_09174 = false,
        j_09198 = false, j_091c0 = false, j_091d4 = false, j_09200 = false, j_0922c = false, j_0929c = false,
        j_092d4 = false, j_0932c = false, j_09390 = false, j_093e8 = false, j_0942c = false, j_094a0 = false,
        j_0973c = false, j_09848 = false, j_09958 = false, j_09a68 = false, j_09b94 = false, j_09cb4 = false,
        j_09dd4 = false, j_09ef4 = false, j_0a014 = false, j_0a134 = false, j_0a254 = false, j_0a364 = false,
        j_0a394 = false, j_0a3fc = false, j_0a4f4 = false, j_0a5f0 = false, j_0a6ec = false, j_0a778 = false,
        j_0a858 = false, j_0a978 = false, j_0aa98 = false, j_0abb8 = false, j_0ac04 = false, j_0ac30 = false,
        j_0ac74 = false, j_0ac80 = false, j_0ade8 = false, j_0ae80 = false, j_0ae94 = false, j_0b2f8 = false,
        j_0b5f8 = false, j_0b634 = false, j_0b638 = false, j_0b680 = false, j_0b688 = false, j_0b694 = false,
        j_0b6a0 = false, j_0b6a4 = false, j_0b9fc = false, j_0bb74 = false, j_0bb84 = false, j_0bb8c = false,
        j_0bc30 = false, j_0bc3c = false, j_0bc98 = false, j_0bca0 = false, j_0bec4 = false, j_0bef8 = false,
        j_0c000 = false, j_0c130 = false, j_0c1a8 = false, j_0c1b4 = false, j_0c218 = false, j_0c284 = false,
        j_0c2ec = false, j_0c774 = false, j_0c798 = false, j_0c7ec = false, j_0c850 = false, j_0c8ec = false,
        j_0c928 = false, j_0c9b0 = false, j_0c9c0 = false, j_0d00c = false, j_0d014 = false, j_0d01c = false,
        j_0d8c4 = false, j_0d8c8 = false, j_0d99c = false, j_0d9ac = false, j_0dff8 = false, j_0e000 = false,
        j_0e004 = false, j_0e060 = false, j_0e080 = false, j_0e0d4 = false, j_0e4b8 = false, j_0e4e8 = false,
        j_0e4f0 = false, j_0e5b8 = false, j_0e5e0 = false, j_0e610 = false, j_0e634 = false, j_0e65c = false,
        j_0e670 = false, j_0e69c = false, j_0e6c8 = false, j_0e738 = false, j_0e770 = false, j_0e7cc = false,
        j_0e834 = false, j_0e88c = false, j_0e8d0 = false, j_0e944 = false, j_0ebf0 = false, j_0ecfc = false,
        j_0ee0c = false, j_0ef1c = false, j_0f048 = false, j_0f168 = false, j_0f288 = false, j_0f3a8 = false,
        j_0f4c8 = false, j_0f5e8 = false, j_0f708 = false, j_0f810 = false, j_0f840 = false, j_0f8a8 = false,
        j_0f9a0 = false, j_0fa9c = false, j_0fb98 = false, j_0fce0 = false, j_0fde8 = false, j_0fef0 = false,
        j_0fff8 = false, j_10100 = false, j_10208 = false, j_10310 = false, j_10408 = false, j_10434 = false,
        j_1045c = false, j_10480 = false, j_10484 = false, j_10640 = false, j_10674 = false, j_10780 = false,
        j_108b0 = false, j_10928 = false, j_10934 = false, j_1098c = false, j_109f4 = false, j_10a54 = false,
        j_10ed8 = false, j_10efc = false, j_10f50 = false, j_10fb4 = false, j_11050 = false, j_1108c = false,
        j_11114 = false, j_11124 = false, j_11770 = false, j_11778 = false, j_11780 = false, j_12028 = false,
        j_12030 = false, j_12104 = false, j_12114 = false, j_12760 = false, j_12768 = false, j_1276c = false,
        j_127c8 = false, j_127e8 = false, j_1283c = false, j_12c20 = false, j_12c50 = false, j_12c58 = false,
        j_12d20 = false, j_12d48 = false, j_12d78 = false, j_12d9c = false, j_12dc4 = false, j_12dd8 = false,
        j_12e04 = false, j_12e2c = false, j_12e9c = false, j_12ed4 = false, j_12f30 = false, j_12f98 = false,
        j_12ff0 = false, j_13034 = false, j_130a8 = false, j_13340 = false, j_13440 = false, j_13544 = false,
        j_13648 = false, j_13768 = false, j_1387c = false, j_13990 = false, j_13aa4 = false, j_13bb8 = false,
        j_13ccc = false, j_13de0 = false, j_13edc = false, j_13f0c = false, j_13f74 = false, j_14060 = false,
        j_14150 = false, j_14240 = false, j_1437c = false, j_14478 = false, j_14574 = false, j_14670 = false,
        j_1476c = false, j_14868 = false, j_14964 = false, j_14a50 = false, j_14a7c = false, j_14aa4 = false,
        j_14ac8 = false, j_14bc8 = false, j_14bcc = false, j_14bf4 = false;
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
    if (gi < 26u) xcount[gi] = 0u;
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
        if (ex) v20 = (v1 & 0x1u) | v6; // 0013c
        if (ex) v1 = s86 + v20; // 00144
        if (ex) v5 = asuint(float(v1)); // 00148
        m0 = ex && (asfloat(s76) > asfloat(v5)); // 0014c
        m0 = vcc && m0; scc = m0; // 00154
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 00158
        j_14bf4 = j_14bf4 || (!ex); live = !(!ex); // 0015c
    }
    if (live) {
        if (ex) v38 = asuint(float(int(v1))); // 00178
        if (ex) v6 = asuint(float(int(v0))); // 0017c
        if (ex) v34 = uint(asfloat(v38)); // 00198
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
        if (ex) { float4 t = tex(e_0_680).Load(int3(uint2(v34, v5), 0)); v11 = asuint(t.x); v12 = asuint(t.y); v13 = asuint(t.z); v14 = asuint(t.w); } // 001e8
        { uint2 w = cbv_at(e_1_e0, 0u); s40 = view_dword(w, 0u); s41 = view_dword(w, 1u); s42 = view_dword(w, 2u); s43 = view_dword(w, 3u); s44 = view_dword(w, 4u); s45 = view_dword(w, 5u); s46 = view_dword(w, 6u); s47 = view_dword(w, 7u); } // 001f4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 00200
        if (ex) { float4 t = tex(e_0_3c0).Load(int3(uint2(v34, v5), 0)); v17 = asuint(t.w); } // 00208
        if (ex) { float4 t = tex(e_0_560).Load(int3(uint2(v34, v5), 0)); v7 = asuint(t.x); v8 = asuint(t.z); v9 = asuint(t.w); } // 00214
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v34, v5), 0)); v18 = asuint(t.x); } // 00220
        if (ex) v4 = asuint(fmul(asfloat(s79), asfloat(v15))); // 0022c
        if (ex) v19 = asuint(fadd(fmul(asfloat(v10), 2.0f), -1.0f)); // 00230
        if (ex) { float4 t = tex(e_0_440).Load(int3(uint2(v34, v5), 0)); v35 = asuint(t.y); v36 = asuint(t.z); v37 = asuint(t.w); } // 00238
        if (ex) { float4 t = tex(e_0_320).Load(int3(uint2(v34, v5), 0)); v30 = asuint(t.y); } // 00244
        if (ex) v21 = asuint(fmul(asfloat(s89), 0.5f)); // 00250
        if (ex) v16 = asuint(fadd(fmul(asfloat(v15), asfloat(s79)), asfloat(v4))); // 00258
        m56 = scc ? ex : false; // 00260
        s0 = s84 & 0x8u; scc = s0 != 0u; // 00264
        s90 = v21; // v_readfirstlane: this lane (made from scalars) // 00268
        scc = s0 == 0x0u; // 0026c
        m0 = ex; // 00270
        m58 = scc ? ex : false; // 00274
        if (ex) v15 = asuint(fadd(asfloat(s82), asfloat(v19))); // 0027c
        if (ex) v19 = asuint(fadd(fmul(asfloat(v4), 2.0f), -1.0f)); // 00280
        if (ex) v23 = asuint(fmul(5.759042f, asfloat(s90))); // 00288
        if (ex) v15 = asuint(fmul(asfloat(s11), asfloat(v15))); // 00294
        if (ex) v19 = asuint(fsub(asfloat(s83), asfloat(v19))); // 00298
        if (ex) v21 = asuint(fmul(asfloat(s8), asfloat(v15))); // 0029c
        if (ex) v19 = asuint(fmul(asfloat(s15), asfloat(v19))); // 002a0
        if (ex) v22 = asuint(fmul(asfloat(s9), asfloat(v15))); // 002a4
        if (ex) v15 = asuint(fmul(asfloat(s10), asfloat(v15))); // 002a8
        if (ex) v21 = asuint(fadd(fmul(asfloat(s12), asfloat(v19)), asfloat(v21))); // 002ac
        if (ex) v22 = asuint(fadd(fmul(asfloat(s13), asfloat(v19)), asfloat(v22))); // 002b0
        if (ex) v15 = asuint(fadd(fmul(asfloat(s14), asfloat(v19)), asfloat(v15))); // 002b4
        if (ex) v43 = asuint(fsub(asfloat(v21), asfloat(s16))); // 002b8
        if (ex) v46 = asuint(fsub(asfloat(v22), asfloat(s17))); // 002bc
        if (ex) v42 = asuint(fsub(asfloat(v15), asfloat(s18))); // 002c0
        if (ex) v48 = asuint(fmul(asfloat(s40), asfloat(v43))); // 002c4
        if (ex) v49 = asuint(fmul(asfloat(s41), asfloat(v43))); // 002c8
        if (ex) v47 = asuint(fmul(asfloat(s42), asfloat(v43))); // 002cc
        if (ex) v48 = asuint(fadd(fmul(asfloat(s44), asfloat(v46)), asfloat(v48))); // 002d0
        if (ex) v49 = asuint(fadd(fmul(asfloat(s45), asfloat(v46)), asfloat(v49))); // 002d4
        if (ex) v47 = asuint(fadd(fmul(asfloat(s46), asfloat(v46)), asfloat(v47))); // 002d8
        if (ex) v48 = asuint(fadd(fmul(asfloat(s72), asfloat(v42)), asfloat(v48))); // 002dc
        if (ex) v49 = asuint(fadd(fmul(asfloat(s73), asfloat(v42)), asfloat(v49))); // 002e0
        if (ex) v47 = asuint(fadd(fmul(asfloat(s74), asfloat(v42)), asfloat(v47))); // 002e4
        if (ex) v12 = asuint(fmul(255.0f, asfloat(v12))); // 002ec
        if (ex) v13 = asuint(fmul(255.0f, asfloat(v13))); // 002f4
        if (ex) v17 = asuint(fmul(255.0f, asfloat(v17))); // 00300
        if (ex) v8 = asuint(fmul(255.0f, asfloat(v8))); // 0030c
        if (ex) v12 = uint(asfloat(v12)); // 00314
        if (ex) v13 = uint(asfloat(v13)); // 00318
        if (ex) v9 = asuint(fmul(255.0f, asfloat(v9))); // 0031c
        if (ex) v19 = asuint(fadd(fmul(asfloat(v7), 2.0f), -1.0f)); // 00324
        if (ex) v8 = uint(asfloat(v8)); // 0032c
        if (ex) v17 = uint(asfloat(v17)); // 00330
        if (ex) v12 = (v13 << (0x8u & 31u)) | v12; // 00334
        if (ex) v13 = asuint(fmul(255.0f, asfloat(v14))); // 0033c
        if (ex) v9 = uint(asfloat(v9)); // 00344
        if (ex) v19 = asuint(fmul(asfloat(v19), abs(asfloat(v19)))); // 00348
        if (ex) v44 = 0x1fu & v17; // 00350
        if (ex) v13 = uint(asfloat(v13)); // 00354
        if (ex) v45 = (v9 << (0x8u & 31u)) | v8; // 00358
        if (ex) v50 = asuint(fmul(asfloat(v19), asfloat(v23))); // 00360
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
        if (ex) v19 = vcc ? asuint(fneg(asfloat(v8))) : asuint(asfloat(v8)); // 003c0
        vcc = ex && (0.0f <= asfloat(v12)); // 003c8
        if (ex) v9 = asuint(fadd(asfloat(v13), asfloat(v19))); // 003cc
        if (ex) v19 = vcc ? asuint(fneg(asfloat(v8))) : asuint(asfloat(v8)); // 003d0
        if (ex) v13 = asuint(fsub(0.0f, asfloat(s18))); // 003d8
        if (ex) v8 = asuint(fadd(asfloat(v12), asfloat(v19))); // 003e0
        if (ex) v19 = asuint(fmul(asfloat(v9), asfloat(v9))); // 003e4
        if (ex) v12 = asuint(fsub(0.0f, asfloat(s16))); // 003e8
        if (ex) v19 = asuint(fadd(fmul(asfloat(v8), asfloat(v8)), asfloat(v19))); // 003f0
        if (ex) v19 = asuint(fadd(fmul(asfloat(v14), asfloat(v14)), asfloat(v19))); // 003f4
        if (ex) v19 = asuint(rsq_(asfloat(v19))); // 003f8
        if (ex) v23 = asuint(fmul(asfloat(v8), asfloat(v19))); // 003fc
        if (ex) v24 = asuint(fmul(asfloat(v14), asfloat(v19))); // 00400
        if (ex) v25 = asuint(fmul(asfloat(v9), asfloat(v19))); // 00404
        if (ex) v8 = 0x7fffffffu & v18; // 0040c
        if (ex) v14 = asuint(fsub(0.0f, asfloat(s17))); // 00414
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
        if (ex) v17 = asuint(fadd(asfloat(s77), -1.0f)); // 0062c
        if (ex) v19 = asuint(float(int(v5))); // 00634
        if (ex) v21 = asuint(float(int(v34))); // 00638
        if (ex) v98 = asuint(fadd(asfloat(s76), -1.0f)); // 0063c
        vcc = ex && (asfloat(v19) == asfloat(v17)); // 0064c
        if (ex) v9 = uint(int(asfloat(v17))); // 00650
        if (ex) v17 = uint(int(asfloat(v98))); // 00654
        if (ex) v19 = asuint(fadd(0.5f, asfloat(v19))); // 00658
        if (ex) v53 = v37; // 00660
        if (ex) v15 = vcc ? 0xffffffffu : 0x1u; // 00664
        vcc = ex && (asfloat(v21) == asfloat(v98)); // 0066c
        s77 = v17; // v_readfirstlane: this lane (made from scalars) // 00670
        if (ex) v18 = med3_i32(v5, 0x0u, v9); // 00674
        if (ex) v21 = asuint(fadd(0.5f, asfloat(v21))); // 0067c
        if (ex) v27 = v15 + v5; // 00680
        if (ex) v22 = vcc ? 0xffffffffu : 0x1u; // 00684
        if (ex) v29 = asuint(float(int(v15))); // 0068c
        m24 = ex; // 00690
        if (ex) v21 = asuint(fmul(asfloat(s78), asfloat(v21))); // 00694
        if (ex) v17 = med3_i32(v27, 0x0u, v9); // 00698
        if (ex) v28 = v22 + v34; // 006a0
        if (ex) v27 = med3_i32(v34, 0x0u, s77); // 006a4
        if (ex) v31 = asuint(float(int(v22))); // 006ac
        if (ex) v21 = asuint(fadd(fmul(asfloat(v21), 2.0f), -1.0f)); // 006b0
        if (ex) v33 = asuint(fadd(asfloat(v29), asfloat(v29))); // 006b8
        if (ex) v9 = med3_i32(v28, 0x0u, s77); // 006bc
        if (ex) v28 = asuint(fmul(asfloat(s79), asfloat(v19))); // 006c4
        if (ex) v29 = asuint(fadd(asfloat(v31), asfloat(v31))); // 006c8
        if (ex) v39 = asuint(fadd(fmul(fneg(asfloat(s78)), 0.0f), asfloat(v21))); // 006cc
        vcc = ex && (v22 != v15); // 006d4
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v9, v18), 0)); v9 = asuint(t.x); } // 006dc
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v27, v17), 0)); v27 = asuint(t.x); } // 006e8
        if (ex) v28 = asuint(fadd(fmul(asfloat(v28), -2.0f), 1.0f)); // 006fc
        if (ex) v21 = asuint(fadd(fmul(asfloat(s78), asfloat(v29)), asfloat(v21))); // 00704
        if (ex) v22 = vcc ? asuint(-1.0f) : asuint(1.0f); // 00708
        if (ex) v31 = asuint(fadd(fmul(0.0f, asfloat(s79)), asfloat(v28))); // 00710
        if (ex) v28 = asuint(fadd(fmul(asfloat(s79), fneg(asfloat(v33))), asfloat(v28))); // 00718
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 00724
        { uint2 w = raw_const(e_1_80, sh_1_80, 40u); s48 = view_dword(w, 0u); s49 = view_dword(w, 1u); s50 = view_dword(w, 2u); s51 = view_dword(w, 3u); } // 0072c
        if (ex) v99 = asuint(fadd(asfloat(s9), 1.0f)); // 00738
        if (ex) v8 = asuint(fsub(asfloat(v99), asfloat(v8))); // 00740
        if (ex) v29 = asuint(fmul(asfloat(s11), asfloat(v31))); // 00744
        if (ex) v32 = asuint(fmul(asfloat(s14), asfloat(v31))); // 00748
        if (ex) v31 = asuint(fmul(asfloat(s49), asfloat(v31))); // 0074c
        if (ex) v40 = asuint(fmul(asfloat(s11), asfloat(v28))); // 00750
        if (ex) v8 = asuint(rcp_(asfloat(v8))); // 00754
        if (ex) v29 = asuint(fadd(fmul(asfloat(s10), asfloat(v21)), asfloat(v29))); // 00758
        if (ex) v32 = asuint(fadd(fmul(asfloat(s13), asfloat(v21)), asfloat(v32))); // 0075c
        if (ex) v31 = asuint(fadd(fmul(asfloat(s48), asfloat(v21)), asfloat(v31))); // 00760
        if (ex) v41 = asuint(fmul(asfloat(s14), asfloat(v28))); // 00764
        if (ex) v51 = asuint(fmul(asfloat(s49), asfloat(v28))); // 00768
        if (ex) v40 = asuint(fadd(fmul(asfloat(s10), asfloat(v39)), asfloat(v40))); // 0076c
        if (ex) v32 = asuint(fadd(asfloat(s15), asfloat(v32))); // 00770
        if (ex) v31 = asuint(fadd(asfloat(s50), asfloat(v31))); // 00774
        if (ex) v41 = asuint(fadd(fmul(asfloat(s13), asfloat(v39)), asfloat(v41))); // 00778
        if (ex) v51 = asuint(fadd(fmul(asfloat(s48), asfloat(v39)), asfloat(v51))); // 0077c
        if (ex) v39 = asuint(fadd(asfloat(s12), asfloat(v40))); // 00780
        if (ex) v41 = asuint(fadd(asfloat(s15), asfloat(v41))); // 00784
        if (ex) v51 = asuint(fadd(asfloat(s50), asfloat(v51))); // 00788
        if (ex) v9 = asuint(fsub(asfloat(v99), abs(asfloat(v9)))); // 00790
        if (ex) v27 = asuint(fsub(asfloat(v99), abs(asfloat(v27)))); // 0079c
        if (ex) v21 = asuint(rcp_(asfloat(v9))); // 007a4
        if (ex) v9 = asuint(fmul(asfloat(s8), asfloat(v8))); // 007a8
        if (ex) v8 = asuint(fadd(asfloat(s12), asfloat(v29))); // 007ac
        if (ex) v52 = asuint(rcp_(asfloat(v27))); // 007b0
        if (ex) v28 = asuint(fadd(fmul(asfloat(v43), asfloat(v9)), 0.0f)); // 007b4
        if (ex) v27 = asuint(fadd(fmul(asfloat(v42), asfloat(v9)), 0.0f)); // 007bc
        if (ex) v29 = asuint(fadd(fmul(asfloat(v46), asfloat(v9)), 0.0f)); // 007c4
        if (ex) v21 = asuint(fmul(asfloat(s8), asfloat(v21))); // 007cc
        if (ex) v40 = asuint(fmul(asfloat(s8), asfloat(v52))); // 007d0
        if (ex) v31 = asuint(fadd(fmul(asfloat(v21), asfloat(v31)), fneg(asfloat(v27)))); // 007d4
        if (ex) v8 = asuint(fadd(fmul(asfloat(v21), asfloat(v8)), fneg(asfloat(v28)))); // 007dc
        if (ex) v21 = asuint(fadd(fmul(asfloat(v21), asfloat(v32)), fneg(asfloat(v29)))); // 007e4
        if (ex) v39 = asuint(fadd(fmul(asfloat(v40), asfloat(v39)), fneg(asfloat(v28)))); // 007ec
        if (ex) v32 = asuint(fadd(fmul(asfloat(v40), asfloat(v51)), fneg(asfloat(v27)))); // 007f4
        if (ex) v40 = asuint(fadd(fmul(asfloat(v40), asfloat(v41)), fneg(asfloat(v29)))); // 007fc
        if (ex) v51 = asuint(fmul(asfloat(v31), asfloat(v39))); // 00804
        if (ex) v41 = asuint(fmul(asfloat(v21), asfloat(v32))); // 00808
        if (ex) v32 = asuint(fadd(fmul(asfloat(v8), asfloat(v32)), fneg(asfloat(v51)))); // 0080c
        if (ex) v8 = asuint(fmul(asfloat(v8), asfloat(v40))); // 00814
        if (ex) v31 = asuint(fadd(fmul(asfloat(v31), asfloat(v40)), fneg(asfloat(v41)))); // 00818
        if (ex) v40 = asuint(fmul(asfloat(v32), asfloat(v32))); // 00820
        if (ex) v8 = asuint(fadd(fmul(asfloat(v21), asfloat(v39)), fneg(asfloat(v8)))); // 00824
        if (ex) v39 = asuint(fsub(1.0f, asfloat(v11))); // 0082c
        if (ex) v11 = 0x80u & v26; // 00830
        if (ex) v40 = asuint(fadd(fmul(asfloat(v31), asfloat(v31)), asfloat(v40))); // 00838
        if (ex) v40 = asuint(fadd(fmul(asfloat(v8), asfloat(v8)), asfloat(v40))); // 0083c
        if (ex) v21 = asuint(rsq_(asfloat(v40))); // 00840
        if (ex) v32 = asuint(fmul(asfloat(v21), asfloat(v32))); // 00844
        if (ex) v31 = asuint(fmul(asfloat(v21), asfloat(v31))); // 00848
        if (ex) v8 = asuint(fmul(asfloat(v21), asfloat(v8))); // 0084c
        if (ex) v32 = asuint(fmul(asfloat(v22), asfloat(v32))); // 00850
        if (ex) v31 = asuint(fmul(asfloat(v22), asfloat(v31))); // 00854
        if (ex) v8 = asuint(fmul(asfloat(v22), asfloat(v8))); // 00858
        if (ex) v21 = asuint(fmul(asfloat(v32), asfloat(v32))); // 0085c
        if (ex) v21 = asuint(fadd(fmul(asfloat(v31), asfloat(v31)), asfloat(v21))); // 00860
        if (ex) v21 = asuint(fadd(fmul(asfloat(v8), asfloat(v8)), asfloat(v21))); // 00864
        if (ex) v22 = asuint(rsq_(asfloat(v21))); // 00868
        if (ex) v21 = asuint(fmul(asfloat(s79), asfloat(v33))); // 0086c
        if (ex) v33 = asuint(fmul(asfloat(v22), asfloat(v31))); // 00870
        if (ex) v31 = asuint(fmul(asfloat(v22), asfloat(v32))); // 00874
        if (ex) v32 = asuint(fmul(asfloat(v22), asfloat(v8))); // 00878
        ex = ex && (0x0u == v11); // 0087c
        j_01060 = j_01060 || (!ex); live = !(!ex); // 00880
    }
    if (live) {
        if (ex) v8 = 0x2400u & v26; // 00884
        m26 = ex; // 0088c
        ex = ex && (0x0u == v8); // 00890
        j_00a58 = j_00a58 || (!ex); live = !(!ex); // 00894
    }
    if (live) {
        if (ex) v8 = 0x5u & v26; // 00898
        if (ex) v7 = 0x0u; // 0089c
        m8 = ex; // 008a0
        ex = ex && (0x5u != v8); // 008a4
        j_00a54 = j_00a54 || (!ex); live = !(!ex); // 008a8
    }
    if (live) {
        if (ex) v7 = 0x8001u & v26; // 008ac
        if (ex) v8 = 0x3u & v26; // 008b4
        if (ex) v11 = 0x1001u & v26; // 008b8
        m2 = ex && (0x8001u == v7); // 008c0
        vcc = ex && (0x3u == v8); // 008cc
        m0 = ex && (0x1001u == v11); // 008d0
        if (ex) v7 = 0x0u; // 008dc
        m2 = m2 || vcc; scc = m2; // 008e0
        m0 = m0 || m2; scc = m0; // 008e4
        m0 = m0 != true; scc = m0; // 008e8
        { bool t = m0; m2 = ex; ex = ex && t; scc = ex; } // 008ec
        j_00a54 = j_00a54 || (!ex); live = !(!ex); // 008f0
    }
    if (live) {
        if (ex) v7 = 0xcu & v26; // 008f4
        m10 = ex; // 008f8
        ex = ex && (0xcu == v7); // 008fc
        if (ex) v7 = 0x10u | v26; // 00900
        vcc = ex && (0.0f < asfloat(v37)); // 00904
        if (ex) v8 = vcc ? v7 : v26; // 00908
        ex = m10 && !ex; scc = ex; // 0090c
        j_00a48 = j_00a48 || (!ex); live = !(!ex); // 00910
    }
    if (live) {
        if (ex) v7 = 0xau & v26; // 00914
        m12 = ex; // 00918
        ex = ex && (0xau == v7); // 0091c
        if (ex) v7 = 0x10u | v26; // 00920
        vcc = ex && (0.0f < asfloat(v37)); // 00924
        if (ex) v8 = vcc ? v7 : v26; // 00928
        ex = m12 && !ex; scc = ex; // 0092c
        j_00a48 = j_00a48 || (!ex); live = !(!ex); // 00930
    }
    if (live) {
        if (ex) v8 = 0x8040u & v26; // 00934
        if (ex) v7 = 0x0u; // 0093c
        m14 = ex; // 00940
        ex = ex && (0x8040u != v8); // 00944
        j_00a3c = j_00a3c || (!ex); live = !(!ex); // 0094c
    }
    if (live) {
        if (ex) v7 = 0x1000u & v26; // 00950
        m16 = ex; // 00958
        ex = ex && (0x0u == v7); // 0095c
        j_009ec = j_009ec || (!ex); live = !(!ex); // 00960
    }
    if (live) {
        if (ex) v7 = 0x10u & v26; // 00964
        m18 = ex; // 00968
        ex = ex && (0x0u == v7); // 0096c
        j_009ac = j_009ac || (!ex); live = !(!ex); // 00970
    }
    if (live) {
        if (ex) v11 = 0x4201u & v26; // 00974
        if (ex) v7 = 0x0u; // 0097c
        if (ex) v8 = v26; // 00980
        m20 = ex; // 00984
        ex = ex && (0x0u == v11); // 00988
        vcc = ex && (0x0u != v26); // 0098c
        m0 = ex && (0.0f < asfloat(v37)); // 00990
        if (ex) v8 = 0x10u | v26; // 00998
        vcc = m0 && vcc; scc = vcc; // 0099c
        if (ex) v7 = vcc ? v37 : 0x0u; // 009a0
        if (ex) v8 = vcc ? v8 : v26; // 009a4
        ex = m20; // 009a8
    }
    live = live || j_009ac; j_009ac = false; // 009ac
    if (live) {
        ex = m18 && !ex; scc = ex; // 009ac
        j_009e8 = j_009e8 || (!ex); live = !(!ex); // 009b0
    }
    if (live) {
        m0 = ex; // 009b4
        ex = ex && (0x1bu == v44); // 009b8
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v37))); // 009bc
        if (ex) v7 = uint(asfloat(v7)); // 009c4
        if (ex) v7 = bfe_u32(v7, 0x4u, 0x4u); // 009c8
        if (ex) v7 = asuint(float(v7 & 0xffu)); // 009d0
        if (ex) v53 = asuint(fmul(0.06666667f, asfloat(v7))); // 009d4
        ex = m0; // 009dc
        if (ex) v8 = v26; // 009e0
        if (ex) v7 = v53; // 009e4
    }
    live = live || j_009e8; j_009e8 = false; // 009e8
    if (live) {
        ex = m18; // 009e8
    }
    live = live || j_009ec; j_009ec = false; // 009ec
    if (live) {
        ex = m16 && !ex; scc = ex; // 009ec
        j_00a34 = j_00a34 || (!ex); live = !(!ex); // 009f0
    }
    if (live) {
        if (ex) v8 = 0x20010u & v26; // 009f4
        if (ex) v7 = 0x0u; // 009fc
        m0 = ex; // 00a00
        ex = ex && (0x20010u == v8); // 00a04
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v37))); // 00a0c
        if (ex) v7 = uint(asfloat(v7)); // 00a14
        if (ex) v7 = bfe_u32(v7, 0x4u, 0x4u); // 00a18
        if (ex) v7 = asuint(float(v7 & 0xffu)); // 00a20
        if (ex) v7 = asuint(fmul(0.06666667f, asfloat(v7))); // 00a24
        ex = m0; // 00a2c
        if (ex) v8 = v26; // 00a30
    }
    live = live || j_00a34; j_00a34 = false; // 00a34
    if (live) {
        ex = m16; // 00a34
        if (ex) v26 = v8; // 00a38
    }
    live = live || j_00a3c; j_00a3c = false; // 00a3c
    if (live) {
        ex = m14; // 00a3c
        if (ex) v8 = v26; // 00a40
        if (ex) v53 = v7; // 00a44
    }
    live = live || j_00a48; j_00a48 = false; // 00a48
    if (live) {
        ex = m10; // 00a48
        if (ex) v26 = v8; // 00a4c
        if (ex) v7 = v53; // 00a50
    }
    live = live || j_00a54; j_00a54 = false; // 00a54
    if (live) {
        ex = m8; // 00a54
    }
    live = live || j_00a58; j_00a58 = false; // 00a58
    if (live) {
        ex = m26 && !ex; scc = ex; // 00a58
        j_01054 = j_01054 || (!ex); live = !(!ex); // 00a5c
    }
    if (live) {
        if (ex) v8 = asuint(float(v5)); // 00a78
        if (ex) v11 = asuint(float(v34)); // 00a7c
        if (ex) v11 = asuint(fadd(fmul(asfloat(s76), asfloat(v8)), asfloat(v11))); // 00a80
        if (ex) v8 = uint(asfloat(v11)); // 00a84
        if (ex) v11 = v8 >> (0x5u & 31u); // 00a88
        if (ex) v8 = 0x1u << (v8 & 31u); // 00a8c
        if (ex) { float4 t = tex(e_0_480).Load(int3(uint2(v34, v5), 0)); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 00a98
        m16 = ex; // 00aa8
        if (ex) v41 = typed_x(e_0_a0, v11); // 00aac
        if (ex) { float4 t = tex(e_0_740).Load(int3(uint2(v34, v5), 0)); v51 = asuint(t.x); v52 = asuint(t.y); v53 = asuint(t.z); v54 = asuint(t.w); } // 00ab4
        if (ex) v11 = asuint(fmul(255.0f, asfloat(v55))); // 00ac4
        if (ex) v22 = asuint(fmul(255.0f, asfloat(v56))); // 00acc
        if (ex) v37 = asuint(fmul(255.0f, asfloat(v57))); // 00ad4
        if (ex) v57 = 0x2000u & v26; // 00adc
        if (ex) v8 = v8 & v41; // 00ae8
        if (ex) v11 = uint(asfloat(v11)); // 00aec
        if (ex) v22 = uint(asfloat(v22)); // 00af0
        if (ex) v37 = uint(asfloat(v37)); // 00af4
        if (ex) v11 = (v22 << (0x8u & 31u)) | v11; // 00af8
        if (ex) v22 = (v37 << (0x10u & 31u)) | v11; // 00b00
        if (ex) v11 = 0xfffu & v11; // 00b08
        if (ex) v22 = bfe_u32(v22, 0xcu, 0xcu); // 00b10
        if (ex) v11 = asuint(float(v11)); // 00b18
        if (ex) v22 = asuint(float(v22)); // 00b1c
        if (ex) v11 = asuint(fmul(0.00024420026f, asfloat(v11))); // 00b20
        if (ex) v22 = asuint(fmul(0.00024420026f, asfloat(v22))); // 00b28
        if (ex) v11 = asuint(fadd(fmul(asfloat(v11), 2.0f), -1.0f)); // 00b30
        if (ex) v22 = asuint(fadd(fmul(asfloat(v22), 2.0f), -1.0f)); // 00b38
        if (ex) v37 = asuint(fsub(1.0f, abs(asfloat(v11)))); // 00b40
        vcc = ex && (0.0f <= asfloat(v22)); // 00b48
        if (ex) v37 = asuint(fsub(asfloat(v37), abs(asfloat(v22)))); // 00b4c
        if (ex) v40 = asuint(saturate(vmax(fneg(asfloat(v37)), fneg(asfloat(v37))))); // 00b54
        if (ex) v55 = vcc ? asuint(fneg(asfloat(v40))) : asuint(asfloat(v40)); // 00b5c
        vcc = ex && (0.0f <= asfloat(v11)); // 00b64
        if (ex) v55 = asuint(fadd(asfloat(v22), asfloat(v55))); // 00b68
        if (ex) v40 = vcc ? asuint(fneg(asfloat(v40))) : asuint(asfloat(v40)); // 00b6c
        if (ex) v22 = asuint(fmul(asfloat(v55), asfloat(v55))); // 00b74
        if (ex) v11 = asuint(fadd(asfloat(v11), asfloat(v40))); // 00b78
        if (ex) v22 = asuint(fadd(fmul(asfloat(v11), asfloat(v11)), asfloat(v22))); // 00b7c
        if (ex) v22 = asuint(fadd(fmul(asfloat(v37), asfloat(v37)), asfloat(v22))); // 00b80
        if (ex) v56 = asuint(rsq_(asfloat(v22))); // 00b84
        if (ex) v22 = asuint(fsub(1.0f, asfloat(v58))); // 00b88
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v56))); // 00b8c
        if (ex) v40 = asuint(fmul(asfloat(v55), asfloat(v56))); // 00b90
        if (ex) v37 = asuint(fmul(asfloat(v37), asfloat(v56))); // 00b94
        ex = ex && (0x0u == v57); // 00b98
        j_00f48 = j_00f48 || (!ex); live = !(!ex); // 00b9c
    }
    if (live) {
        if (ex) v41 = v26 >> (0xau & 31u); // 00ba0
        if (ex) v55 = 0x0u; // 00ba4
        m18 = ex; // 00ba8
        if (ex) v54 = 0x1u & v41; // 00bb0
        if (ex) v41 = 0x0u; // 00bb4
        ex = ex && (0x1u == v54); // 00bb8
        j_00f40 = j_00f40 || (!ex); live = !(!ex); // 00bbc
    }
    if (live) {
        if (ex) v50 = asuint(fmul(255.0f, asfloat(v52))); // 00bc0
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v7))); // 00bc8
        if (ex) v58 = 0x0u; // 00bd0
        if (ex) v60 = 0x3f800000u; // 00bd4
        if (ex) v61 = v24; // 00bd8
        if (ex) v50 = uint(asfloat(v50)); // 00bdc
        if (ex) v41 = uint(asfloat(v7)); // 00be0
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v51))); // 00be4
        if (ex) v52 = v60; // 00bec
        if (ex) v59 = v58; // 00bf0
        if (ex) v51 = v50 << (0x8u & 31u); // 00bf4
        if (ex) v41 = bfe_u32(v41, 0x6u, 0x1u); // 00bf8
        if (ex) v7 = uint(asfloat(v7)); // 00c00
        if (ex) v55 = v58; // 00c04
        if (ex) v57 = v58; // 00c08
        if (ex) v56 = v60; // 00c0c
        if (ex) v62 = v25; // 00c10
        if (ex) v54 = (v51 & 0x700u) | v7; // 00c14
        if (ex) v7 = 0x8u & v50; // 00c20
        if (ex) v51 = v58; // 00c24
        if (ex) v50 = v58; // 00c28
        if (ex) v63 = v23; // 00c2c
        m20 = ex; // 00c30
        vcc = ex && (0x0u == v7); // 00c34
        if (ex) v7 = vcc ? v53 : 0x0u; // 00c38
        ex = ex && (0x7ffu != v54); // 00c3c
        j_00db8 = j_00db8 || (!ex); live = !(!ex); // 00c44
    }
    if (live) {
        if (ex) v61 = v24; // 00c50
        if (ex) v62 = v25; // 00c54
        if (ex) v63 = v23; // 00c58
        m22 = ex; // 00c5c
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v54 * STRIDE_0_1e0 + 0u); v58 = view_dword(w, 0u); v59 = view_dword(w, 1u); v60 = view_dword(w, 2u); } // 00c64
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v54 * STRIDE_0_1e0 + 12u); v50 = view_dword(w, 0u); v51 = view_dword(w, 1u); v52 = view_dword(w, 2u); } // 00c6c
        if (ex) v55 = asuint(fmul(asfloat(v59), asfloat(v51))); // 00c78
        if (ex) v55 = asuint(fadd(fmul(asfloat(v58), asfloat(v50)), asfloat(v55))); // 00c7c
        if (ex) v55 = asuint(fadd(fmul(asfloat(v60), asfloat(v52)), asfloat(v55))); // 00c80
        if (ex) v57 = asuint(fadd(fmul(fneg(asfloat(v51)), asfloat(v55)), asfloat(v59))); // 00c84
        if (ex) v64 = asuint(fadd(fmul(fneg(asfloat(v50)), asfloat(v55)), asfloat(v58))); // 00c8c
        if (ex) v55 = asuint(fadd(fmul(fneg(asfloat(v52)), asfloat(v55)), asfloat(v60))); // 00c94
        if (ex) v56 = asuint(fmul(asfloat(v57), asfloat(v57))); // 00c9c
        if (ex) v56 = asuint(fadd(fmul(asfloat(v64), asfloat(v64)), asfloat(v56))); // 00ca0
        if (ex) v56 = asuint(fadd(fmul(asfloat(v55), asfloat(v55)), asfloat(v56))); // 00ca4
        if (ex) v65 = asuint(rsq_(asfloat(v56))); // 00ca8
        if (ex) v56 = asuint(fmul(asfloat(v64), asfloat(v65))); // 00cac
        if (ex) v57 = asuint(fmul(asfloat(v57), asfloat(v65))); // 00cb0
        if (ex) v55 = asuint(fmul(asfloat(v55), asfloat(v65))); // 00cb4
        if (ex) v65 = asuint(fmul(asfloat(v58), asfloat(v52))); // 00cb8
        if (ex) v64 = asuint(fmul(asfloat(v60), asfloat(v51))); // 00cbc
        if (ex) v60 = asuint(fadd(fmul(asfloat(v60), asfloat(v50)), fneg(asfloat(v65)))); // 00cc0
        if (ex) v64 = asuint(fadd(fmul(asfloat(v59), asfloat(v52)), fneg(asfloat(v64)))); // 00cc8
        if (ex) v59 = asuint(fmul(asfloat(v59), asfloat(v50))); // 00cd0
        if (ex) v65 = asuint(fmul(asfloat(v60), asfloat(v60))); // 00cd4
        if (ex) v58 = asuint(fadd(fmul(asfloat(v58), asfloat(v51)), fneg(asfloat(v59)))); // 00cd8
        if (ex) v65 = asuint(fadd(fmul(asfloat(v64), asfloat(v64)), asfloat(v65))); // 00ce0
        if (ex) v65 = asuint(fadd(fmul(asfloat(v58), asfloat(v58)), asfloat(v65))); // 00ce4
        if (ex) v65 = asuint(rsq_(asfloat(v65))); // 00ce8
        if (ex) v59 = asuint(fmul(asfloat(v65), asfloat(v64))); // 00cec
        if (ex) v60 = asuint(fmul(asfloat(v65), asfloat(v60))); // 00cf0
        if (ex) v58 = asuint(fmul(asfloat(v65), asfloat(v58))); // 00cf4
        ex = ex && (1.0f > asfloat(v53)); // 00cf8
        j_00db8 = j_00db8 || (!ex); live = !(!ex); // 00cfc
    }
    if (live) {
        if (ex) v53 = asuint(fsub(1.0f, asfloat(v53))); // 00d08
        { uint2 w = cbv_at(e_0_840, 56u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); } // 00d10
        s0 = 0x0u; // 00d20
        s1 = 0xc00000u; // 00d24
        s2 = 0x18500000u; // 00d2c
        s3 = 0x0u; // 00d34
        if (ex) v61 = asuint(fmul(asfloat(s29), asfloat(v35))); // 00d3c
        if (ex) v62 = asuint(fmul(asfloat(s29), asfloat(v36))); // 00d40
        if (ex) { float4 t = tex(e_0_2c0).SampleLevel(SAMPLER_00000000_00c00000_18500000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v61 = asuint(t.x); v62 = asuint(t.y); } // 00d44
        if (ex) v62 = asuint(fadd(fmul(asfloat(v62), 2.0f), -1.0f)); // 00d54
        if (ex) v61 = asuint(fadd(fmul(asfloat(v61), 2.0f), -1.0f)); // 00d5c
        if (ex) v62 = asuint(fmul(asfloat(s28), asfloat(v62))); // 00d64
        if (ex) v61 = asuint(fmul(asfloat(s28), asfloat(v61))); // 00d68
        if (ex) v63 = asuint(fmul(asfloat(v60), asfloat(v62))); // 00d6c
        if (ex) v64 = asuint(fmul(asfloat(v59), asfloat(v62))); // 00d70
        if (ex) v62 = asuint(fmul(asfloat(v58), asfloat(v62))); // 00d74
        if (ex) v63 = asuint(fadd(fmul(asfloat(v57), asfloat(v61)), asfloat(v63))); // 00d78
        if (ex) v64 = asuint(fadd(fmul(asfloat(v56), asfloat(v61)), asfloat(v64))); // 00d7c
        if (ex) v62 = asuint(fadd(fmul(asfloat(v55), asfloat(v61)), asfloat(v62))); // 00d80
        if (ex) v65 = asuint(fadd(fmul(asfloat(v53), asfloat(v63)), asfloat(v25))); // 00d84
        if (ex) v61 = asuint(fadd(fmul(asfloat(v53), asfloat(v64)), asfloat(v23))); // 00d8c
        if (ex) v53 = asuint(fadd(fmul(asfloat(v53), asfloat(v62)), asfloat(v24))); // 00d94
        if (ex) v63 = asuint(fmul(asfloat(v65), asfloat(v65))); // 00d9c
        if (ex) v63 = asuint(fadd(fmul(asfloat(v61), asfloat(v61)), asfloat(v63))); // 00da0
        if (ex) v63 = asuint(fadd(fmul(asfloat(v53), asfloat(v53)), asfloat(v63))); // 00da4
        if (ex) v64 = asuint(rsq_(asfloat(v63))); // 00da8
        if (ex) v63 = asuint(fmul(asfloat(v64), asfloat(v61))); // 00dac
        if (ex) v62 = asuint(fmul(asfloat(v64), asfloat(v65))); // 00db0
        if (ex) v61 = asuint(fmul(asfloat(v64), asfloat(v53))); // 00db4
    }
    live = live || j_00db8; j_00db8 = false; // 00db8
    if (live) {
        ex = m20; // 00db8
        if (ex) v40 = asuint(fsub(asfloat(v40), asfloat(v62))); // 00dbc
        if (ex) v11 = asuint(fsub(asfloat(v11), asfloat(v63))); // 00dc0
        if (ex) v37 = asuint(fsub(asfloat(v37), asfloat(v61))); // 00dc4
        vcc = ex && (0x7ffu != v54); // 00dc8
        m0 = ex && (0.019607844f < asfloat(v7)); // 00dd0
        if (ex) v62 = asuint(fadd(fmul(asfloat(v22), asfloat(v40)), asfloat(v62))); // 00ddc
        if (ex) v63 = asuint(fadd(fmul(asfloat(v22), asfloat(v11)), asfloat(v63))); // 00de0
        if (ex) v61 = asuint(fadd(fmul(asfloat(v22), asfloat(v37)), asfloat(v61))); // 00de4
        if (ex) v53 = 0x1u | v26; // 00de8
        m0 = m0 && vcc; scc = m0; // 00dec
        if (ex) v11 = asuint(fmul(asfloat(v62), asfloat(v62))); // 00df0
        if (ex) v11 = asuint(fadd(fmul(asfloat(v63), asfloat(v63)), asfloat(v11))); // 00df4
        if (ex) v11 = asuint(fadd(fmul(asfloat(v61), asfloat(v61)), asfloat(v11))); // 00df8
        if (ex) v37 = asuint(rsq_(asfloat(v11))); // 00dfc
        if (ex) v11 = asuint(fmul(asfloat(v63), asfloat(v37))); // 00e00
        if (ex) v40 = asuint(fmul(asfloat(v62), asfloat(v37))); // 00e04
        if (ex) v37 = asuint(fmul(asfloat(v61), asfloat(v37))); // 00e08
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 00e0c
        j_00f30 = j_00f30 || (!ex); live = !(!ex); // 00e10
    }
    if (live) {
        if (ex) v36 = asuint(fadd(fmul(asfloat(v36), 2.0f), -1.0f)); // 00e1c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v35), 2.0f), -1.0f)); // 00e24
        if (ex) v39 = asuint(fmul(asfloat(v36), asfloat(v60))); // 00e2c
        if (ex) v53 = asuint(fmul(asfloat(v36), asfloat(v36))); // 00e30
        if (ex) v54 = asuint(fmul(asfloat(v36), asfloat(v59))); // 00e34
        if (ex) v36 = asuint(fmul(asfloat(v36), asfloat(v58))); // 00e38
        if (ex) v39 = asuint(fadd(fmul(asfloat(v35), asfloat(v57)), asfloat(v39))); // 00e3c
        if (ex) v53 = asuint(fadd(fmul(asfloat(v35), asfloat(v35)), asfloat(v53))); // 00e40
        if (ex) v54 = asuint(fadd(fmul(asfloat(v35), asfloat(v56)), asfloat(v54))); // 00e44
        if (ex) v36 = asuint(fadd(fmul(asfloat(v35), asfloat(v55)), asfloat(v36))); // 00e48
        if (ex) v56 = asuint(fmul(asfloat(v39), asfloat(v39))); // 00e4c
        if (ex) v53 = asuint(sqrt_(asfloat(v53))); // 00e50
        { uint2 w = cbv_at(e_0_840, 64u); s10 = view_dword(w, 0u); } // 00e58
        { uint2 w = cbv_at(e_0_840, 80u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 00e60
        if (ex) v56 = asuint(fadd(fmul(asfloat(v54), asfloat(v54)), asfloat(v56))); // 00e68
        if (ex) v56 = asuint(fadd(fmul(asfloat(v36), asfloat(v36)), asfloat(v56))); // 00e6c
        if (ex) v35 = asuint(saturate(fmul(asfloat(v53), asfloat(s0)))); // 00e74
        if (ex) v53 = asuint(rsq_(asfloat(v56))); // 00e7c
        if (ex) v35 = asuint(log2_(asfloat(v35))); // 00e80
        if (ex) v39 = asuint(fadd(fmul(asfloat(v39), fneg(asfloat(v53))), fneg(asfloat(v51)))); // 00e84
        if (ex) v54 = asuint(fadd(fmul(asfloat(v54), fneg(asfloat(v53))), fneg(asfloat(v50)))); // 00e8c
        if (ex) v36 = asuint(fadd(fmul(asfloat(v36), fneg(asfloat(v53))), fneg(asfloat(v52)))); // 00e94
        if (ex) v35 = asuint(fmul(asfloat(s2), asfloat(v35))); // 00e9c
        if (ex) v39 = asuint(fadd(fmul(asfloat(s1), asfloat(v39)), asfloat(v51))); // 00ea0
        if (ex) v53 = asuint(fadd(fmul(asfloat(s1), asfloat(v54)), asfloat(v50))); // 00ea8
        if (ex) v36 = asuint(fadd(fmul(asfloat(s1), asfloat(v36)), asfloat(v52))); // 00eb0
        if (ex) v35 = asuint(exp2_(asfloat(v35))); // 00eb8
        if (ex) v51 = asuint(fsub(asfloat(v51), asfloat(v39))); // 00ebc
        if (ex) v50 = asuint(fsub(asfloat(v50), asfloat(v53))); // 00ec0
        if (ex) v39 = asuint(fadd(fmul(asfloat(v51), asfloat(v35)), asfloat(v39))); // 00ec4
        if (ex) v51 = asuint(fsub(asfloat(v52), asfloat(v36))); // 00ec8
        if (ex) v53 = asuint(fadd(fmul(asfloat(v50), asfloat(v35)), asfloat(v53))); // 00ecc
        if (ex) v50 = asuint(fmul(asfloat(v39), asfloat(v39))); // 00ed0
        if (ex) v36 = asuint(fadd(fmul(asfloat(v51), asfloat(v35)), asfloat(v36))); // 00ed4
        if (ex) v50 = asuint(fadd(fmul(asfloat(v53), asfloat(v53)), asfloat(v50))); // 00ed8
        if (ex) v50 = asuint(fadd(fmul(asfloat(v36), asfloat(v36)), asfloat(v50))); // 00edc
        if (ex) v35 = asuint(rsq_(asfloat(v50))); // 00ee0
        if (ex) v39 = asuint(fadd(fmul(asfloat(v39), asfloat(v35)), fneg(asfloat(v25)))); // 00ee4
        if (ex) v50 = asuint(fadd(fmul(asfloat(v53), asfloat(v35)), fneg(asfloat(v23)))); // 00eec
        if (ex) v35 = asuint(fadd(fmul(asfloat(v36), asfloat(v35)), fneg(asfloat(v24)))); // 00ef4
        if (ex) v53 = 0x805u | v26; // 00efc
        if (ex) v25 = asuint(fadd(fmul(asfloat(v7), asfloat(v39)), asfloat(v25))); // 00f04
        if (ex) v23 = asuint(fadd(fmul(asfloat(v7), asfloat(v50)), asfloat(v23))); // 00f08
        if (ex) v24 = asuint(fadd(fmul(asfloat(v7), asfloat(v35)), asfloat(v24))); // 00f0c
        if (ex) v39 = s10; // 00f10
        if (ex) v36 = asuint(fmul(asfloat(v25), asfloat(v25))); // 00f14
        if (ex) v36 = asuint(fadd(fmul(asfloat(v23), asfloat(v23)), asfloat(v36))); // 00f18
        if (ex) v36 = asuint(fadd(fmul(asfloat(v24), asfloat(v24)), asfloat(v36))); // 00f1c
        if (ex) v7 = asuint(rsq_(asfloat(v36))); // 00f20
        if (ex) v23 = asuint(fmul(asfloat(v7), asfloat(v23))); // 00f24
        if (ex) v25 = asuint(fmul(asfloat(v7), asfloat(v25))); // 00f28
        if (ex) v24 = asuint(fmul(asfloat(v7), asfloat(v24))); // 00f2c
    }
    live = live || j_00f30; j_00f30 = false; // 00f30
    if (live) {
        ex = m8; // 00f30
        if (ex) v26 = v53; // 00f34
        if (ex) v55 = v22; // 00f38
        if (ex) v50 = 0x0u; // 00f3c
    }
    live = live || j_00f40; j_00f40 = false; // 00f40
    if (live) {
        ex = m18; // 00f40
        if (ex) v7 = 0x0u; // 00f44
    }
    live = live || j_00f48; j_00f48 = false; // 00f48
    if (live) {
        ex = m16 && !ex; scc = ex; // 00f48
        j_00ff8 = j_00ff8 || (!ex); live = !(!ex); // 00f4c
    }
    if (live) {
        if (ex) v35 = asuint(fmul(255.0f, asfloat(v51))); // 00f54
        vcc = ex && (0x0u != v8); // 00f5c
        if (ex) v26 = 0x10u | v26; // 00f60
        if (ex) v41 = 0x0u; // 00f64
        m0 = ex; // 00f68
        if (ex) v36 = uint(asfloat(v35)); // 00f6c
        if (ex) v35 = vcc ? v22 : 0x0u; // 00f70
        if (ex) v36 = (v36 & 0x80u) | v8; // 00f74
        ex = ex && (0x0u != v36); // 00f80
        if (ex) v7 = asuint(fmul(255.0f, asfloat(v7))); // 00f84
        if (ex) v7 = uint(asfloat(v7)); // 00f8c
        if (ex) v41 = bfe_u32(v7, 0x6u, 0x1u); // 00f90
        ex = m0; // 00f98
        if (ex) v55 = 0x0u; // 00f9c
        { bool t = vcc; m0 = ex; ex = ex && t; scc = ex; } // 00fa0
        j_00fec = j_00fec || (!ex); live = !(!ex); // 00fa4
    }
    if (live) {
        if (ex) v7 = asuint(fsub(asfloat(v40), asfloat(v25))); // 00fa8
        if (ex) v11 = asuint(fsub(asfloat(v11), asfloat(v23))); // 00fac
        if (ex) v36 = asuint(fsub(asfloat(v37), asfloat(v24))); // 00fb0
        if (ex) v55 = v22; // 00fb4
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v35)), asfloat(v25))); // 00fb8
        if (ex) v11 = asuint(fadd(fmul(asfloat(v11), asfloat(v35)), asfloat(v23))); // 00fc0
        if (ex) v35 = asuint(fadd(fmul(asfloat(v36), asfloat(v35)), asfloat(v24))); // 00fc8
        if (ex) v37 = asuint(fmul(asfloat(v7), asfloat(v7))); // 00fd0
        if (ex) v37 = asuint(fadd(fmul(asfloat(v11), asfloat(v11)), asfloat(v37))); // 00fd4
        if (ex) v37 = asuint(fadd(fmul(asfloat(v35), asfloat(v35)), asfloat(v37))); // 00fd8
        if (ex) v36 = asuint(rsq_(asfloat(v37))); // 00fdc
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v36))); // 00fe0
        if (ex) v40 = asuint(fmul(asfloat(v7), asfloat(v36))); // 00fe4
        if (ex) v37 = asuint(fmul(asfloat(v35), asfloat(v36))); // 00fe8
    }
    live = live || j_00fec; j_00fec = false; // 00fec
    if (live) {
        ex = m0; // 00fec
        if (ex) v50 = 0x0u; // 00ff0
        if (ex) v7 = v54; // 00ff4
    }
    live = live || j_00ff8; j_00ff8 = false; // 00ff8
    if (live) {
        ex = m16; // 00ff8
        if (ex) v8 = (v26 & 0x400u) | v8; // 00ffc
        m0 = ex && (0x0u != v41); // 01008
        vcc = ex && (0x0u != v8); // 01010
        m0 = vcc && m0; scc = m0; // 01014
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 01018
        j_01054 = j_01054 || (!ex); live = !(!ex); // 0101c
    }
    if (live) {
        if (ex) v8 = asuint(fsub(asfloat(v40), asfloat(v25))); // 01020
        if (ex) v22 = asuint(fsub(asfloat(v11), asfloat(v23))); // 01024
        if (ex) v25 = asuint(fadd(fmul(asfloat(v8), asfloat(v55)), asfloat(v25))); // 01028
        if (ex) v8 = asuint(fsub(asfloat(v37), asfloat(v24))); // 0102c
        if (ex) v23 = asuint(fadd(fmul(asfloat(v22), asfloat(v55)), asfloat(v23))); // 01030
        if (ex) v22 = asuint(fmul(asfloat(v25), asfloat(v25))); // 01034
        if (ex) v24 = asuint(fadd(fmul(asfloat(v8), asfloat(v55)), asfloat(v24))); // 01038
        if (ex) v22 = asuint(fadd(fmul(asfloat(v23), asfloat(v23)), asfloat(v22))); // 0103c
        if (ex) v22 = asuint(fadd(fmul(asfloat(v24), asfloat(v24)), asfloat(v22))); // 01040
        if (ex) v22 = asuint(rsq_(asfloat(v22))); // 01044
        if (ex) v23 = asuint(fmul(asfloat(v23), asfloat(v22))); // 01048
        if (ex) v25 = asuint(fmul(asfloat(v25), asfloat(v22))); // 0104c
        if (ex) v24 = asuint(fmul(asfloat(v24), asfloat(v22))); // 01050
    }
    live = live || j_01054; j_01054 = false; // 01054
    if (live) {
        ex = m26; // 01054
        if (ex) v53 = v7; // 0105c
    }
    live = live || j_01060; j_01060 = false; // 01060
    if (live) {
        ex = m24; // 01060
        if (ex) v35 = 0x7u & v30; // 01064
        m60 = ex; // 01068
        ex = ex && (0x7u == v35); // 0106c
        if (ex) v8 = 0x0u; // 01070
        if (ex) v7 = 0x0u; // 01074
        if (ex) v9 = v8; // 01078
        if (ex) v10 = v8; // 0107c
        if (ex) v22 = v8; // 01080
        if (ex) v11 = v8; // 01084
        ex = m60 && !ex; scc = ex; // 01088
        j_0ac80 = j_0ac80 || (!ex); live = !(!ex); // 0108c
    }
    if (live) {
        if (ex) v7 = 0x490u & v26; // 01090
        m62 = ex; // 01098
        ex = ex && (0x0u == v7); // 0109c
        j_05eb8 = j_05eb8 || (!ex); live = !(!ex); // 010a0
    }
    if (live) {
        if (ex) v8 = 0x0u; // 010ac
        m64 = ex; // 010b0
        if (ex) v37 = v8; // 010b4
        if (ex) v36 = v8; // 010b8
        if (ex) v11 = v8; // 010bc
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 010c4
        if (ex) v22 = asuint(fmul(asfloat(s1), asfloat(v25))); // 010d0
        if (ex) v7 = asuint(fadd(fmul(asfloat(v23), fneg(asfloat(s0))), fneg(asfloat(v22)))); // 010d4
        if (ex) v22 = v8; // 010dc
        if (ex) v7 = asuint(fadd(fmul(asfloat(s2), fneg(asfloat(v24))), asfloat(v7))); // 010e0
        if (ex) v40 = asuint(fadd(0.01f, asfloat(v7))); // 010e8
        if (ex) v7 = 0x0u; // 010f0
        ex = ex && (!(0.0f > asfloat(v40))); // 010f4
        j_05eb4 = j_05eb4 || (!ex); live = !(!ex); // 010f8
    }
    if (live) {
        if (ex) v7 = v26 >> (0x6u & 31u); // 0111c
        vcc = ex && (0.0f == asfloat(v39)); // 01120
        if (ex) v11 = 0x3f800000u; // 01124
        if (ex) v7 = 0x1u & v7; // 01128
        m0 = ex && (0x1u == v7); // 01130
        vcc = vcc && m0; scc = vcc; // 01138
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v34, v5), 0)); v22 = asuint(t.x); } // 01140
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s2 = view_dword(w, 0u); } // 0114c
        { uint2 w = cbv_at(e_1_120, 280u); s28 = view_dword(w, 0u); } // 01154
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 01160
        s3 = s28 >> (0x1u & 31u); scc = s3 != 0u; // 0116c
        s3 = 0x1u & s3; scc = s3 != 0u; // 01170
        scc = s3 == 0x1u; // 01174
        m66 = scc ? ex : false; // 01178
        if (ex) v7 = asuint(fsub(asfloat(v99), asfloat(v22))); // 01180
        if (ex) v7 = asuint(rcp_(asfloat(v7))); // 01184
        if (ex) v7 = asuint(fmul(asfloat(s2), asfloat(v7))); // 01188
        if (ex) v39 = vcc ? v7 : v9; // 0118c
        vcc = ex && !m58; scc = vcc; // 01190
        if (ex) v7 = asuint(fadd(fmul(asfloat(v43), asfloat(v39)), asfloat(s20))); // 01194
        if (ex) v8 = asuint(fadd(fmul(asfloat(v46), asfloat(v39)), asfloat(s21))); // 0119c
        if (ex) v22 = asuint(fadd(fmul(asfloat(v42), asfloat(v39)), asfloat(s22))); // 011a4
        if (ex) v55 = asuint(fadd(0.0f, asfloat(v7))); // 011ac
        if (ex) v56 = asuint(fadd(0.0f, asfloat(v8))); // 011b0
        if (ex) v57 = asuint(fadd(0.0f, asfloat(v22))); // 011b4
        j_012ec = j_012ec || (!vcc); live = !(!vcc); // 011b8
    }
    if (live) {
        if (ex) v58 = 0x0u; // 011cc
        if (ex) v59 = v58; // 011d0
        if (ex) v60 = v58; // 011d4
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 011dc
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 011e4
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 011ec
        if (ex) v7 = asuint(fmul(asfloat(s8), asfloat(v55))); // 011f8
        if (ex) v11 = asuint(fmul(asfloat(s12), asfloat(v55))); // 011fc
        if (ex) v22 = asuint(fmul(asfloat(s0), asfloat(v55))); // 01200
        if (ex) v7 = asuint(fadd(fmul(asfloat(s9), asfloat(v56)), asfloat(v7))); // 01204
        if (ex) v11 = asuint(fadd(fmul(asfloat(s13), asfloat(v56)), asfloat(v11))); // 01208
        if (ex) v22 = asuint(fadd(fmul(asfloat(s1), asfloat(v56)), asfloat(v22))); // 0120c
        if (ex) v7 = asuint(fadd(fmul(asfloat(s10), asfloat(v57)), asfloat(v7))); // 01210
        if (ex) v11 = asuint(fadd(fmul(asfloat(s14), asfloat(v57)), asfloat(v11))); // 01214
        if (ex) v22 = asuint(fadd(fmul(asfloat(s2), asfloat(v57)), asfloat(v22))); // 01218
        if (ex) v8 = asuint(fadd(asfloat(s11), asfloat(v7))); // 0121c
        if (ex) v11 = asuint(fadd(asfloat(s15), asfloat(v11))); // 01220
        if (ex) v7 = asuint(fadd(asfloat(s3), asfloat(v22))); // 01224
        if (ex) v22 = 0x3f800000u; // 01228
        if (ex) v40 = asuint(fadd(fmul(asfloat(v8), 2.0f), -1.0f)); // 0122c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v11), 2.0f), -1.0f)); // 01234
        m0 = ex && (!(abs(asfloat(v40)) > 1.0f)); // 01240
        m2 = ex && (!(abs(asfloat(v41)) > 1.0f)); // 01248
        if (ex) v36 = 0x7fffffffu & v40; // 01250
        if (ex) v37 = 0x7fffffffu & v41; // 01258
        m0 = m0 && m2; scc = m0; // 01260
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 01264
        j_012b8 = j_012b8 || (!ex); live = !(!ex); // 01268
    }
    if (live) {
        if (ex) v22 = 0x3f800000u; // 01274
        s0 = 0x92u; // 01278
        s1 = 0xc00000u; // 0127c
        s2 = 0x14500000u; // 01284
        s3 = 0x0u; // 0128c
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v8), asfloat(v11)), asfloat(v22)); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); } // 01294
        if (ex) v8 = asuint(vmax(asfloat(v36), asfloat(v37))); // 012a0
        if (ex) v8 = asuint(fadd(-0.9f, asfloat(v8))); // 012a4
        if (ex) v22 = asuint(saturate(fmul(10.0f, asfloat(v8)))); // 012ac
    }
    live = live || j_012b8; j_012b8 = false; // 012b8
    if (live) {
        ex = m18; // 012b8
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v59)), fneg(asfloat(v58)))); // 012c0
        if (ex) v7 = asuint(vmax(0.0f, asfloat(v7))); // 012c8
        if (ex) v7 = asuint(vmin(asfloat(v60), asfloat(v7))); // 012cc
        if (ex) v7 = asuint(fmul(-1.442695f, asfloat(v7))); // 012d0
        if (ex) v7 = asuint(exp2_(asfloat(v7))); // 012d8
        if (ex) v11 = asuint(saturate(fadd(asfloat(s17), asfloat(v7)))); // 012dc
        if (ex) v8 = asuint(fsub(asfloat(s16), asfloat(v11))); // 012e4
        if (ex) v11 = asuint(fadd(fmul(asfloat(v22), asfloat(v8)), asfloat(v11))); // 012e8
    }
    live = live || j_012ec; j_012ec = false; // 012ec
    if (live) {
        if (ex) v7 = uint(int(asfloat(v38))); // 012f4
        if (ex) v54 = uint(int(asfloat(v6))); // 012f8
        if (ex) v8 = 0x0u; // 012fc
        s51 = s28 & 0x2u; scc = s51 != 0u; // 01308
        if (ex) v41 = 0x3fu & v7; // 0130c
        if (ex) v40 = 0x3fu & v54; // 01310
        vcc = ex && (0x0u == v35); // 01314
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v39))); // 01318
        if (ex) v49 = asuint(fmul(asfloat(v49), asfloat(v39))); // 0131c
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v41, v40, v8), 0)); v22 = asuint(t.x); } // 01324
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 01334
        if (ex) v36 = asuint(float(s8 & 0xffu)); // 01338
        { uint2 w = cbv_at(e_1_e0, 136u); s68 = view_dword(w, 0u); s69 = view_dword(w, 1u); } // 0133c
        { uint2 w = cbv_at(e_1_e0, 336u); s52 = view_dword(w, 0u); s53 = view_dword(w, 1u); s54 = view_dword(w, 2u); s55 = view_dword(w, 3u); } // 01344
        { uint2 w = cbv_at(e_1_e0, 452u); s0 = view_dword(w, 0u); } // 0134c
        if (ex) v96 = asuint(fmul(0.618034f, asfloat(v36))); // 01354
        if (ex) v97 = asuint(fmul(0.25f, asfloat(s55))); // 01360
        scc = s0 != 0x0u; // 0136c
        m0 = ex && (0.0f < asfloat(v53)); // 01370
        m84 = scc ? ex : false; // 01378
        scc = s68 != 0x0u; // 0137c
        m70 = scc ? ex : false; // 01380
        m2 = vcc && m0; scc = m2; // 01384
        if (ex) v22 = asuint(fadd(fmul(0.618034f, asfloat(v36)), asfloat(v22))); // 0138c
        if (ex) v38 = asuint(fract_(asfloat(v22))); // 01394
        if (ex) v22 = asuint(fadd(asfloat(v38), asfloat(v38))); // 01398
        if (ex) v22 = asuint(fmul(3.1415927f, asfloat(v22))); // 0139c
        if (ex) v37 = asuint(fmul(0.15915494f, asfloat(v22))); // 013a4
        if (ex) v37 = asuint(trunc_(asfloat(v37))); // 013a8
        if (ex) v22 = asuint(fadd(fmul(asfloat(v22), 0.15915494f), fneg(asfloat(v37)))); // 013ac
        if (ex) v37 = asuint(fmul(asfloat(v47), asfloat(v39))); // 013b4
        if (ex) v51 = asuint(sin_turns(asfloat(v22))); // 013b8
        if (ex) v52 = asuint(cos_turns(asfloat(v22))); // 013bc
        if (ex) v22 = v8; // 013c0
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 013c4
        j_0141c = j_0141c || (!ex); live = !(!ex); // 013c8
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v45 * STRIDE_0_260 + 12u); v8 = view_dword(w, 0u); } // 013e0
        if (ex) v8 = v8 >> (0x10u & 31u); // 013ec
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v8 * STRIDE_0_60 + 24u); v8 = view_dword(w, 0u); } // 013f0
        if (ex) v36 = 0x300000u & v8; // 013fc
        if (ex) v22 = bfe_u32(v8, 0x14u, 0x1u); // 01404
        vcc = ex && (0x200000u == v36); // 0140c
        if (ex) v8 = vcc ? 0x1u : 0x0u; // 01414
    }
    live = live || j_0141c; j_0141c = false; // 0141c
    if (live) {
        ex = m2; // 0141c
        m2 = ex && (0x0u != v22); // 01428
        if (ex) v36 = 0x3f800000u; // 01430
        if (ex) v45 = 0x0u; // 01434
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 0143c
        scc = s8 != 0x0u; // 01448
        j_02690 = j_02690 || (!scc); live = !(!scc); // 0144c
    }
    if (live) {
        if (ex) v22 = asuint(fmul(asfloat(v25), asfloat(v46))); // 01458
        if (ex) v36 = asuint(vmin(abs(asfloat(v50)), asfloat(s90))); // 0145c
        vcc = ex && (0x6u != v44); // 01464
        if (ex) v22 = asuint(fadd(fmul(asfloat(v23), fneg(asfloat(v43))), fneg(asfloat(v22)))); // 01468
        if (ex) v36 = asuint(fmul(0.5f, asfloat(v36))); // 01470
        if (ex) v22 = asuint(fadd(fmul(asfloat(v42), fneg(asfloat(v24))), asfloat(v22))); // 01474
        if (ex) v42 = asuint(fmul(asfloat(s89), -0.5f)); // 0147c
        if (ex) v36 = vcc ? v36 : 0x0u; // 01484
        vcc = ex && m84; scc = vcc; // 01488
        if (ex) v22 = asuint(fmul(asfloat(v50), asfloat(v22))); // 0148c
        { uint2 w = cbv_at(e_1_e0, 80u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); } // 01494
        { uint2 w = cbv_at(e_1_e0, 144u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0149c
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 014a8
        if (ex) v22 = asuint(med3_f32(asfloat(v22), asfloat(v42), asfloat(s90))); // 014b0
        if (ex) v42 = asuint(fmul(asfloat(s75), asfloat(v38))); // 014b8
        m14 = ex && (0x0u != v8); // 014bc
        if (ex) v44 = asuint(fadd(fmul(1.5f, abs(asfloat(v22))), asfloat(v36))); // 014c4
        if (ex) v36 = asuint(fadd(fmul(asfloat(s54), asfloat(s33)), asfloat(v42))); // 014d0
        if (ex) v46 = asuint(fadd(fmul(asfloat(s54), asfloat(s34)), asfloat(v42))); // 014d8
        if (ex) v8 = asuint(fadd(fmul(asfloat(s54), asfloat(s32)), asfloat(v42))); // 014e0
        if (ex) v42 = asuint(fadd(fmul(asfloat(s8), asfloat(v48)), asfloat(s16))); // 014ec
        if (ex) v43 = asuint(fadd(fmul(asfloat(s9), asfloat(v49)), asfloat(s17))); // 014f4
        if (ex) v47 = s32; // 014fc
        if (ex) v45 = asuint(fadd(fmul(asfloat(s10), asfloat(v37)), asfloat(s18))); // 01500
        if (ex) v22 = asuint(fsub(0.5f, asfloat(v8))); // 01508
        if (ex) v36 = asuint(fsub(0.5f, asfloat(v36))); // 0150c
        if (ex) v46 = asuint(fsub(0.5f, asfloat(v46))); // 01510
        if (ex) v8 = asuint(vmax(abs(asfloat(v42)), abs(asfloat(v43)))); // 01514
        j_01540 = j_01540 || (!vcc); live = !(!vcc); // 0151c
    }
    if (live) {
        if (ex) v50 = asuint(fadd(-0.5f, asfloat(v45))); // 01520
        if (ex) v50 = asuint(fadd(-0.4f, abs(asfloat(v50)))); // 01524
        if (ex) v50 = asuint(vmax(0.0f, asfloat(v50))); // 01530
        if (ex) v50 = asuint(fmul(5.0000005f, asfloat(v50))); // 01534
        if (ex) v8 = asuint(vmax(asfloat(v50), asfloat(v8))); // 0153c
    }
    live = live || j_01540; j_01540 = false; // 01540
    if (live) {
        if (ex) v53 = 0x8u; // 01540
        m12 = ex; // 01544
        ex = ex && (asfloat(v8) < asfloat(v22)); // 01548
        j_015c4 = j_015c4 || (!ex); live = !(!ex); // 0154c
    }
    if (live) {
        if (ex) v22 = 0xffffffffu; // 01558
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 01560
        scc = s8 != 0x3f800000u; // 0156c
        j_015b8 = j_015b8 || (!scc); live = !(!scc); // 01570
    }
    if (live) {
        if (ex) v22 = uint(asfloat(s76)); // 01574
        if (ex) v22 = v22 * v54; // 01580
        if (ex) v22 = v22 + v7; // 01588
        if (ex) v50 = v22 >> (0x5u & 31u); // 0158c
        if (ex) v22 = 0x1u << (v22 & 31u); // 01590
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v50 * STRIDE_0_220 + 0u); v50 = view_dword(w, 0u); } // 0159c
        if (ex) v22 = v22 & v50; // 015a8
        vcc = ex && (0x0u != v22); // 015ac
        if (ex) v22 = vcc ? 0xffffffffu : 0x0u; // 015b0
    }
    live = live || j_015b8; j_015b8 = false; // 015b8
    if (live) {
        vcc = ex && (0xffffffffu == v22); // 015b8
        if (ex) v53 = vcc ? 0x9u : 0x8u; // 015bc
    }
    live = live || j_015c4; j_015c4 = false; // 015c4
    if (live) {
        ex = m12; // 015c4
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 015c8
        { uint2 w = cbv_at(e_1_e0, 208u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); s28 = view_dword(w, 4u); s29 = view_dword(w, 5u); s30 = view_dword(w, 6u); s31 = view_dword(w, 7u); s32 = view_dword(w, 8u); s33 = view_dword(w, 9u); s34 = view_dword(w, 10u); s35 = view_dword(w, 11u); s36 = view_dword(w, 12u); s37 = view_dword(w, 13u); s38 = view_dword(w, 14u); s39 = view_dword(w, 15u); } // 015d4
        vcc = ex && m84; scc = vcc; // 015dc
        if (ex) v58 = asuint(fadd(fmul(asfloat(v48), asfloat(s20)), asfloat(s28))); // 015e4
        if (ex) v59 = asuint(fadd(fmul(asfloat(v49), asfloat(s21)), asfloat(s29))); // 015ec
        if (ex) v50 = asuint(fadd(fmul(asfloat(v37), asfloat(s22)), asfloat(s30))); // 015f4
        if (ex) v22 = asuint(vmax(abs(asfloat(v58)), abs(asfloat(v59)))); // 015fc
        j_01628 = j_01628 || (!vcc); live = !(!vcc); // 01604
    }
    if (live) {
        if (ex) v60 = asuint(fadd(-0.5f, asfloat(v50))); // 01608
        if (ex) v60 = asuint(fadd(-0.4f, abs(asfloat(v60)))); // 0160c
        if (ex) v60 = asuint(vmax(0.0f, asfloat(v60))); // 01618
        if (ex) v60 = asuint(fmul(5.0000005f, asfloat(v60))); // 0161c
        if (ex) v22 = asuint(vmax(asfloat(v60), asfloat(v22))); // 01624
    }
    live = live || j_01628; j_01628 = false; // 01628
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 01628
        { uint2 w = cbv_at(e_1_e0, 208u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); s36 = view_dword(w, 8u); s37 = view_dword(w, 9u); s38 = view_dword(w, 10u); s39 = view_dword(w, 11u); s40 = view_dword(w, 12u); s41 = view_dword(w, 13u); s42 = view_dword(w, 14u); s43 = view_dword(w, 15u); } // 01634
        if (ex) v62 = 0x2u | v53; // 0163c
        vcc = ex && (asfloat(v22) < asfloat(v36)); // 01640
        if (ex) v63 = vcc ? v62 : v53; // 01644
        vcc = ex && m84; scc = vcc; // 01648
        if (ex) v60 = asuint(fadd(fmul(asfloat(v48), asfloat(s24)), asfloat(s36))); // 01650
        if (ex) v61 = asuint(fadd(fmul(asfloat(v49), asfloat(s25)), asfloat(s37))); // 01658
        if (ex) v53 = asuint(fadd(fmul(asfloat(v37), asfloat(s26)), asfloat(s38))); // 01660
        if (ex) v36 = asuint(vmax(abs(asfloat(v60)), abs(asfloat(v61)))); // 01668
        j_01694 = j_01694 || (!vcc); live = !(!vcc); // 01670
    }
    if (live) {
        if (ex) v62 = asuint(fadd(-0.5f, asfloat(v53))); // 01674
        if (ex) v62 = asuint(fadd(-0.4f, abs(asfloat(v62)))); // 01678
        if (ex) v62 = asuint(vmax(0.0f, asfloat(v62))); // 01684
        if (ex) v62 = asuint(fmul(5.0000005f, asfloat(v62))); // 01688
        if (ex) v36 = asuint(vmax(asfloat(v62), asfloat(v36))); // 01690
    }
    live = live || j_01694; j_01694 = false; // 01694
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 01694
        { uint2 w = cbv_at(e_1_e0, 208u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 0169c
        if (ex) v64 = 0x4u | v63; // 016a4
        m8 = ex && (asfloat(v36) < asfloat(v46)); // 016a8
        vcc = ex && m84; scc = vcc; // 016b0
        if (ex) v46 = m8 ? v64 : v63; // 016b4
        if (ex) v62 = asuint(fadd(fmul(asfloat(v48), asfloat(s28)), asfloat(s44))); // 016c0
        if (ex) v48 = s46; // 016c8
        if (ex) v49 = asuint(fadd(fmul(asfloat(v49), asfloat(s29)), asfloat(s45))); // 016cc
        if (ex) v48 = asuint(fadd(fmul(asfloat(s30), asfloat(v37)), asfloat(v48))); // 016d4
        if (ex) v37 = asuint(vmax(abs(asfloat(v62)), abs(asfloat(v49)))); // 016d8
        j_01704 = j_01704 || (!vcc); live = !(!vcc); // 016e0
    }
    if (live) {
        if (ex) v63 = asuint(fadd(-0.5f, asfloat(v48))); // 016e4
        if (ex) v63 = asuint(fadd(-0.4f, abs(asfloat(v63)))); // 016e8
        if (ex) v63 = asuint(vmax(0.0f, asfloat(v63))); // 016f4
        if (ex) v63 = asuint(fmul(5.0000005f, asfloat(v63))); // 016f8
        if (ex) v37 = asuint(vmax(asfloat(v63), asfloat(v37))); // 01700
    }
    live = live || j_01704; j_01704 = false; // 01704
    if (live) {
        if (ex) v63 = firstbitlow(v46); // 01704
        s43 = 0x0u; // 01720
        vcc = ex && (0x1u == v63); // 01724
        if (ex) v64 = asuint(float(int(v63))); // 01728
        m12 = ex && (0x2u == v63); // 0172c
        m10 = ex && (0x3u == v63); // 01734
        s42 = 0x14500000u; // 0173c
        if (ex) v42 = vcc ? v58 : v42; // 01744
        if (ex) v43 = vcc ? v59 : v43; // 01748
        if (ex) v46 = asuint(fadd(0.5f, asfloat(v64))); // 0174c
        s41 = 0xc00000u; // 01750
        s40 = 0x92u; // 01758
        if (ex) v42 = m12 ? v60 : v42; // 0175c
        if (ex) v43 = m12 ? v61 : v43; // 01764
        if (ex) v61 = asuint(fadd(-35.0f, asfloat(v39))); // 0176c
        if (ex) v66 = asuint(rcp_(asfloat(s52))); // 01774
        if (ex) v50 = vcc ? v50 : v45; // 01778
        if (ex) v58 = m10 ? v62 : v42; // 0177c
        if (ex) v42 = asuint(fmul(0.25f, asfloat(v46))); // 01784
        if (ex) v43 = m10 ? v49 : v43; // 0178c
        if (ex) v46 = 0x9u + v63; // 01794
        if (ex) v61 = asuint(saturate(fmul(-0.05f, asfloat(v61)))); // 01798
        if (ex) v50 = m12 ? v53 : v50; // 017a4
        if (ex) v42 = asuint(fadd(fmul(0.25f, asfloat(v43)), asfloat(v42))); // 017ac
        if (ex) v43 = asuint(fadd(0.5f, asfloat(v58))); // 017b4
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v46 * 16u + 8u); v46 = view_dword(w, 0u); } // 017bc
        if (ex) v61 = asuint(fadd(asfloat(v61), asfloat(v61))); // 017c4
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); } // 017c8
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 017e0
        if (ex) v61 = asuint(fadd(fmul(asfloat(v64), asfloat(v61)), 1.0f)); // 017e8
        { uint2 w = cbv_at(e_1_120, 292u); s31 = view_dword(w, 0u); } // 017f4
        { uint2 w = cbv_at(e_1_e0, 272u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 017fc
        { uint2 w = cbv_at(e_1_e0, 304u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 01804
        if (ex) v49 = asuint(fmul(asfloat(s29), asfloat(v25))); // 0180c
        if (ex) v49 = asuint(fadd(fmul(asfloat(s28), asfloat(v23)), asfloat(v49))); // 01810
        if (ex) v49 = asuint(fadd(fmul(asfloat(s30), asfloat(v24)), asfloat(v49))); // 01814
        if (ex) v62 = s21; // 0181c
        if (ex) v65 = s17; // 01820
        if (ex) v67 = s25; // 01824
        if (ex) v62 = vcc ? v62 : s20; // 01828
        if (ex) v65 = vcc ? v65 : s16; // 0182c
        if (ex) v64 = vcc ? v67 : s24; // 01830
        if (ex) v67 = asuint(saturate(fadd(asfloat(v49), 1.0f))); // 01834
        if (ex) v62 = m12 ? s22 : v62; // 0183c
        if (ex) v65 = m12 ? s18 : v65; // 01844
        if (ex) v45 = m10 ? s19 : v65; // 0184c
        m8 = ex && (1.0f == asfloat(v59)); // 01858
        m16 = ex && (1.0f == asfloat(v58)); // 01864
        if (ex) v58 = asuint(rcp_(asfloat(v61))); // 0186c
        if (ex) v59 = m12 ? s26 : v64; // 01870
        if (ex) v61 = m10 ? s23 : v62; // 01878
        if (ex) v62 = asuint(fmul(asfloat(v67), asfloat(v66))); // 01880
        m18 = ex && (1.0f == asfloat(v60)); // 01884
        m8 = m16 && m8; scc = m8; // 0188c
        if (ex) v53 = m10 ? s27 : v59; // 01890
        if (ex) v60 = m10 ? v48 : v50; // 01898
        if (ex) v59 = asuint(fadd(fmul(asfloat(v61), asfloat(v62)), asfloat(v45))); // 018a0
        m8 = m18 && m8; scc = m8; // 018a8
        if (ex) v44 = asuint(fmul(asfloat(v44), asfloat(v58))); // 018ac
        m16 = m8 && ex; scc = m16; // 018b0
        m8 = ex && (0.0f < asfloat(v49)); // 018b4
        m16 = m16 != ex; scc = m16; // 018bc
        if (ex) v48 = asuint(vmin(asfloat(v59), asfloat(v53))); // 018c0
    }
    // ---- exchange count 0: s_bcnt1 of s[16:17] at 018c4. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m16) InterlockedAdd(xcount[0u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_0 = xcount[0u * 2u + (gi >> 6u)];
    if (live) {
        s16 = xc_0; scc = s16 != 0u; // s_bcnt1 over the console wave: exchange count 0 // 018c4
        s18 = scc ? 0x0u : 0x1u; // 018c8
        m16 = ex && (0x0u == v63); // 018cc
        scc = s31 != 0x0u; // 018d4
        if (ex) v53 = v45; // 018d8
        if (ex) v50 = asuint(fmul(asfloat(v38), asfloat(v48))); // 018dc
        if (ex) v44 = asuint(fadd(fmul(fneg(asfloat(v44)), asfloat(v46)), asfloat(v60))); // 018e0
        m40 = ex && (s18 != 0x0u); // 018e8
        m52 = scc ? ex : false; // 018f0
        m14 = m14 && m8; scc = m14; // 018f4
        m14 = m16 && m14; scc = m14; // 018f8
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 018fc
        if (ex) v49 = asuint(fsub(1.0f, abs(asfloat(v49)))); // 01900
        if (ex) v49 = asuint(fadd(fmul(7.0f, asfloat(v49)), 2.0f)); // 01908
        if (ex) v50 = asuint(fadd(fmul(asfloat(v48), asfloat(v49)), asfloat(v50))); // 01914
        if (ex) v53 = asuint(fmul(asfloat(v45), asfloat(v49))); // 01918
        ex = m14; // 0191c
        if (ex) v48 = asuint(fadd(asfloat(v53), asfloat(v50))); // 01930
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v11))); // 01934
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(v48))); // 01938
        if (ex) v48 = asuint(saturate(fmul(1.3333334f, asfloat(v49)))); // 0193c
        { uint2 w = cbv_at(e_0_860, 1852u); s42 = view_dword(w, 0u); } // 0194c
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 01954
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0195c
        s14 = s42 & 0x3u; scc = s14 != 0u; // 01968
        if (ex) v49 = asuint(fsub(asfloat(v57), asfloat(s18))); // 0196c
        scc = s14 != 0x0u; // 01970
        m18 = scc ? ex : false; // 01974
        m14 = ex && (asfloat(s31) > asfloat(v49)); // 01978
        m14 = m14 && m18; scc = m14; // 01980
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 01984
        j_01c64 = j_01c64 || (!ex); live = !(!ex); // 01988
    }
    if (live) {
        if (ex) v53 = s30; // 01994
        if (ex) v58 = s29; // 01998
        if (ex) v60 = s28; // 0199c
        s18 = s42 & 0x8u; scc = s18 != 0u; // 019a0
        scc = s18 != 0x0u; // 019a4
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 019ac
        if (ex) v50 = s34; // 019b8
        if (ex) v57 = s33; // 019bc
        if (ex) v59 = s32; // 019c0
        j_01b88 = j_01b88 || (!scc); live = !(!scc); // 019c4
    }
    if (live) {
        if (ex) v50 = asuint(fsub(asfloat(v55), asfloat(s16))); // 019c8
        if (ex) v53 = asuint(fsub(asfloat(v56), asfloat(s17))); // 019cc
        s44 = 0x92u; // 019d8
        s45 = 0xc00000u; // 019dc
        s46 = 0x14500000u; // 019e4
        s47 = 0x0u; // 019ec
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 019f4
        if (ex) v55 = asuint(fmul(asfloat(s22), 0.5f)); // 01a00
        if (ex) v56 = asuint(fmul(asfloat(s23), 0.5f)); // 01a08
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(s22)), asfloat(s20))); // 01a10
        if (ex) v58 = asuint(fadd(fmul(0.5f, asfloat(s23)), asfloat(s21))); // 01a18
        if (ex) v59 = asuint(rcp_(asfloat(s18))); // 01a20
        if (ex) v57 = asuint(fsub(asfloat(v50), asfloat(v57))); // 01a24
        if (ex) v58 = asuint(fsub(asfloat(v53), asfloat(v58))); // 01a28
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 01a2c
        if (ex) v56 = asuint(rcp_(asfloat(v56))); // 01a30
        if (ex) v55 = asuint(saturate(fmul(abs(asfloat(v57)), asfloat(v55)))); // 01a34
        if (ex) v57 = asuint(rcp_(asfloat(s22))); // 01a3c
        if (ex) v56 = asuint(saturate(fmul(abs(asfloat(v58)), asfloat(v56)))); // 01a40
        if (ex) v63 = asuint(vmax(asfloat(v55), asfloat(v56))); // 01a48
        if (ex) v55 = asuint(fsub(asfloat(v50), asfloat(s20))); // 01a4c
        if (ex) v56 = asuint(fsub(asfloat(v53), asfloat(s21))); // 01a50
        if (ex) v50 = asuint(fsub(asfloat(v50), asfloat(s16))); // 01a54
        if (ex) v53 = asuint(fsub(asfloat(v53), asfloat(s17))); // 01a58
        if (ex) v63 = asuint(fadd(-0.8f, asfloat(v63))); // 01a5c
        if (ex) v64 = asuint(fmul(asfloat(v55), asfloat(v57))); // 01a64
        if (ex) v55 = asuint(rcp_(asfloat(s23))); // 01a68
        if (ex) v50 = asuint(fmul(asfloat(v50), asfloat(v59))); // 01a74
        if (ex) v63 = asuint(saturate(fmul(5.0000005f, asfloat(v63)))); // 01a78
        if (ex) v59 = asuint(rcp_(asfloat(s19))); // 01a84
        if (ex) v66 = asuint(fadd(fmul(-2.0f, asfloat(v63)), 3.0f)); // 01a88
        if (ex) v65 = asuint(fadd(fmul(fneg(asfloat(v56)), asfloat(v55)), 1.0f)); // 01a90
        if (ex) v66 = asuint(fmul(asfloat(v63), asfloat(v66))); // 01a98
        if (ex) v53 = asuint(fadd(fmul(fneg(asfloat(v53)), asfloat(v59)), 1.0f)); // 01a9c
        if (ex) v63 = asuint(fmul(asfloat(v63), asfloat(v66))); // 01aa4
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 01aac
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v50), asfloat(v53)), 0.0f); v59 = asuint(t.x); v60 = asuint(t.y); v61 = asuint(t.z); v62 = asuint(t.w); } // 01ac8
        if (ex) v59 = asuint(fsub(asfloat(v59), asfloat(v55))); // 01ae4
        if (ex) v60 = asuint(fsub(asfloat(v60), asfloat(v56))); // 01ae8
        if (ex) v61 = asuint(fsub(asfloat(v61), asfloat(v57))); // 01aec
        if (ex) v62 = asuint(fsub(asfloat(v62), asfloat(v58))); // 01af0
        if (ex) v66 = asuint(fadd(fmul(asfloat(v59), asfloat(v63)), asfloat(v55))); // 01af4
        if (ex) v67 = asuint(fadd(fmul(asfloat(v60), asfloat(v63)), asfloat(v56))); // 01afc
        if (ex) v68 = asuint(fadd(fmul(asfloat(v61), asfloat(v63)), asfloat(v57))); // 01b04
        if (ex) v69 = asuint(fadd(fmul(asfloat(v62), asfloat(v63)), asfloat(v58))); // 01b0c
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 01b18
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v50), asfloat(v53)), 0.0f); v59 = asuint(t.x); v60 = asuint(t.y); v61 = asuint(t.z); v62 = asuint(t.w); } // 01b34
        if (ex) v50 = asuint(fsub(asfloat(v59), asfloat(v55))); // 01b44
        if (ex) v53 = asuint(fsub(asfloat(v60), asfloat(v56))); // 01b48
        if (ex) v59 = asuint(fsub(asfloat(v61), asfloat(v57))); // 01b4c
        if (ex) v60 = asuint(fsub(asfloat(v62), asfloat(v58))); // 01b50
        if (ex) v55 = asuint(fadd(fmul(asfloat(v50), asfloat(v63)), asfloat(v55))); // 01b54
        if (ex) v53 = asuint(fadd(fmul(asfloat(v53), asfloat(v63)), asfloat(v56))); // 01b58
        if (ex) v56 = asuint(fadd(fmul(asfloat(v59), asfloat(v63)), asfloat(v57))); // 01b60
        if (ex) v61 = asuint(fadd(fmul(asfloat(v60), asfloat(v63)), asfloat(v58))); // 01b68
        if (ex) v59 = asuint(fmul(asfloat(v66), asfloat(v69))); // 01b70
        if (ex) v57 = asuint(fmul(asfloat(v67), asfloat(v69))); // 01b74
        if (ex) v50 = asuint(fmul(asfloat(v68), asfloat(v69))); // 01b78
        if (ex) v58 = asuint(fmul(asfloat(v53), asfloat(v61))); // 01b7c
        if (ex) v60 = asuint(fmul(asfloat(v55), asfloat(v61))); // 01b80
        if (ex) v53 = asuint(fmul(asfloat(v56), asfloat(v61))); // 01b84
    }
    live = live || j_01b88; j_01b88 = false; // 01b88
    if (live) {
        s16 = s42 & 0x28u; scc = s16 != 0u; // 01b88
        scc = s16 == 0x28u; // 01b8c
        j_01bac = j_01bac || (!scc); live = !(!scc); // 01b90
    }
    if (live) {
        if (ex) v59 = asuint(fmul(asfloat(s32), asfloat(v59))); // 01b94
        if (ex) v57 = asuint(fmul(asfloat(s33), asfloat(v57))); // 01b98
        if (ex) v50 = asuint(fmul(asfloat(s34), asfloat(v50))); // 01b9c
        if (ex) v60 = asuint(fmul(asfloat(s28), asfloat(v60))); // 01ba0
        if (ex) v58 = asuint(fmul(asfloat(s29), asfloat(v58))); // 01ba4
        if (ex) v53 = asuint(fmul(asfloat(s30), asfloat(v53))); // 01ba8
    }
    live = live || j_01bac; j_01bac = false; // 01bac
    if (live) {
        s16 = s42 & 0x10u; scc = s16 != 0u; // 01bac
        scc = s16 != 0x0u; // 01bb0
        j_01c00 = j_01c00 || (!scc); live = !(!scc); // 01bb4
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 01bc4
        if (ex) v55 = asuint(fsub(asfloat(s16), asfloat(v59))); // 01bd0
        if (ex) v56 = asuint(fsub(asfloat(s17), asfloat(v57))); // 01bd4
        if (ex) v61 = asuint(fsub(asfloat(s18), asfloat(v50))); // 01bd8
        if (ex) v62 = asuint(fsub(asfloat(s20), asfloat(v60))); // 01bdc
        if (ex) v63 = asuint(fsub(asfloat(s21), asfloat(v58))); // 01be0
        if (ex) v64 = asuint(fsub(asfloat(s22), asfloat(v53))); // 01be4
        if (ex) v59 = asuint(fadd(fmul(asfloat(s19), asfloat(v55)), asfloat(v59))); // 01be8
        if (ex) v57 = asuint(fadd(fmul(asfloat(s19), asfloat(v56)), asfloat(v57))); // 01bec
        if (ex) v50 = asuint(fadd(fmul(asfloat(s19), asfloat(v61)), asfloat(v50))); // 01bf0
        if (ex) v60 = asuint(fadd(fmul(asfloat(s19), asfloat(v62)), asfloat(v60))); // 01bf4
        if (ex) v58 = asuint(fadd(fmul(asfloat(s19), asfloat(v63)), asfloat(v58))); // 01bf8
        if (ex) v53 = asuint(fadd(fmul(asfloat(s19), asfloat(v64)), asfloat(v53))); // 01bfc
    }
    live = live || j_01c00; j_01c00 = false; // 01c00
    if (live) {
        if (ex) v55 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 01c08
        if (ex) v56 = asuint(vmax(asfloat(v60), asfloat(v59))); // 01c14
        if (ex) v57 = asuint(vmax(asfloat(v58), asfloat(v57))); // 01c18
        if (ex) v49 = asuint(fsub(asfloat(s31), asfloat(v49))); // 01c1c
        if (ex) v50 = asuint(vmax(asfloat(v53), asfloat(v50))); // 01c20
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 01c24
        if (ex) v53 = asuint(fadd(asfloat(v56), asfloat(v57))); // 01c28
        if (ex) v50 = asuint(fadd(asfloat(v53), asfloat(v50))); // 01c2c
        if (ex) v49 = asuint(fmul(asfloat(v49), asfloat(v55))); // 01c30
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 01c38
        if (ex) v49 = asuint(vmax(0.0f, asfloat(v49))); // 01c40
        if (ex) v49 = asuint(fmul(asfloat(v50), asfloat(v49))); // 01c44
        if (ex) v49 = asuint(fmul(asfloat(s16), asfloat(v49))); // 01c4c
        if (ex) v49 = asuint(fmul(-1.442695f, asfloat(v49))); // 01c50
        if (ex) v49 = asuint(exp2_(asfloat(v49))); // 01c58
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v49))); // 01c5c
        if (ex) v48 = asuint(vmax(asfloat(v48), asfloat(v49))); // 01c60
    }
    live = live || j_01c64; j_01c64 = false; // 01c64
    if (live) {
        ex = m14; // 01c64
        if (ex) v48 = asuint(saturate(vmax(asfloat(v48), asfloat(v48)))); // 01c78
        if (ex) v53 = 0x8u & v30; // 01c80
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 01c88
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 01c90
        if (ex) v49 = s24; // 01c9c
        if (ex) v47 = vcc ? s21 : v47; // 01ca0
        if (ex) v50 = asuint(fadd(fmul(asfloat(s17), asfloat(v48)), asfloat(s16))); // 01ca8
        m20 = ex; // 01cb0
        if (ex) v48 = vcc ? s25 : v49; // 01cb4
        if (ex) v47 = m12 ? s22 : v47; // 01cbc
        if (ex) v49 = m12 ? s26 : v48; // 01cc4
        if (ex) v48 = m10 ? s23 : v47; // 01ccc
        if (ex) v47 = m10 ? s27 : v49; // 01cd4
        if (ex) v49 = asuint(fmul(asfloat(v47), asfloat(v50))); // 01cdc
        if (ex) v50 = 0x3f800000u; // 01ce0
        ex = ex && (0x0u == v53); // 01ce4
        j_01d08 = j_01d08 || (!ex); live = !(!ex); // 01ce8
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v7, v54), 0)); v50 = asuint(t.x); } // 01cfc
    }
    live = live || j_01d08; j_01d08 = false; // 01d08
    if (live) {
        ex = m20; // 01d08
        if (ex) v47 = 0x0u; // 01d0c
        m20 = ex; // 01d10
        ex = ex && (0.0f < asfloat(v50)); // 01d18
        j_01d50 = j_01d50 || (!ex); live = !(!ex); // 01d1c
    }
    if (live) {
        if (ex) v47 = v50; // 01d28
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 01d30
        if (ex) v7 = asuint(fadd(asfloat(s14), -1.0f)); // 01d3c
        if (ex) v7 = asuint(fadd(fmul(asfloat(v50), asfloat(v7)), 1.0f)); // 01d44
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v7))); // 01d4c
    }
    live = live || j_01d50; j_01d50 = false; // 01d50
    if (live) {
        ex = m20; // 01d50
        vcc = ex && m40; scc = vcc; // 01d54
        j_026a8 = j_026a8 || (!vcc); live = !(!vcc); // 01d58
    }
    if (live) {
        vcc = ex && (2.0f > asfloat(v48)); // 01d5c
        m12 = m10 || vcc; scc = m12; // 01d60
        vcc = ex && m52; scc = vcc; // 01d64
        if (ex) v53 = m12 ? 0x1u : 0x0u; // 01d68
        j_01dec = j_01dec || (!vcc); live = !(!vcc); // 01d70
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 01d74
        m12 = m12 != true; scc = m12; // 01d78
        { bool t = m12; m24 = ex; ex = ex && t; scc = ex; } // 01d7c
        j_01ddc = j_01ddc || (!ex); live = !(!ex); // 01d80
    }
    if (live) {
        s20 = 0x92u; // 01d8c
        s21 = 0xc00000u; // 01d90
        s22 = 0x14000000u; // 01d98
        s23 = 0x0u; // 01d9c
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v53 = asuint(t.x); v54 = asuint(t.y); } // 01da4
        if (ex) v7 = asuint(fsub(asfloat(v44), asfloat(v53))); // 01db4
        if (ex) v50 = asuint(fadd(fmul(0.5f, asfloat(v46)), asfloat(v54))); // 01db8
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 01dc0
        vcc = ex && (asfloat(v44) > asfloat(v50)); // 01dc4
        m12 = ex && (!(2.0f < asfloat(v7))); // 01dc8
        m12 = m12 || vcc; scc = m12; // 01dd0
        if (ex) v7 = m12 ? 0xffffffffu : 0x0u; // 01dd4
    }
    live = live || j_01ddc; j_01ddc = false; // 01ddc
    if (live) {
        ex = m24; // 01ddc
        vcc = ex && (0xffffffffu == v7); // 01de0
        if (ex) v53 = vcc ? 0x1u : 0x0u; // 01de4
    }
    live = live || j_01dec; j_01dec = false; // 01dec
    if (live) {
        if (ex) v7 = asuint(fadd(asfloat(s54), asfloat(s54))); // 01df4
        if (ex) v50 = asuint(fadd(asfloat(v97), asfloat(v97))); // 01dfc
        if (ex) v54 = asuint(fadd(0.0f, asfloat(v44))); // 01e00
        if (ex) v55 = v43; // 01e04
        s20 = 0x3092u; // 01e08
        if (ex) v57 = asuint(fmul(asfloat(v52), asfloat(v7))); // 01e0c
        if (ex) v58 = asuint(fmul(asfloat(v51), asfloat(v50))); // 01e10
        if (ex) v56 = asuint(fmul(asfloat(v51), asfloat(v7))); // 01e14
        if (ex) v59 = asuint(fmul(asfloat(v52), asfloat(v50))); // 01e18
        if (ex) v7 = asuint(fadd(fmul(asfloat(v51), asfloat(v7)), asfloat(v43))); // 01e1c
        if (ex) v50 = asuint(fadd(fmul(asfloat(v52), asfloat(v50)), asfloat(v42))); // 01e24
        if (ex) v57 = asuint(fadd(fmul(fneg(asfloat(v57)), 0.5f), asfloat(v43))); // 01e2c
        if (ex) v58 = asuint(fadd(fmul(0.5f, asfloat(v58)), asfloat(v42))); // 01e34
        s21 = 0xc00000u; // 01e3c
        s22 = 0x18500000u; // 01e44
        s23 = 0x0u; // 01e4c
        if (ex) v55 = asuint(fadd(fmul(0.25f, asfloat(v56)), asfloat(v55))); // 01e50
        if (ex) v56 = asuint(fadd(fmul(0.25f, fneg(asfloat(v59))), asfloat(v42))); // 01e58
        m36 = ex; // 01e64
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v7), asfloat(v50)), asfloat(v54)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 01e6c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v57), asfloat(v58)), asfloat(v54)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 01e78
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v55), asfloat(v56)), asfloat(v54)), 0.0f, 0.0f, 0.0f); v54 = asuint(t.x); } // 01e84
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v50))); // 01e94
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v54))); // 01e9c
        if (ex) v50 = asuint(fmul(0.33333334f, asfloat(v7))); // 01ea0
        if (ex) v7 = 0x0u; // 01ea8
        ex = ex && (0x0u == v53); // 01eac
        j_0267c = j_0267c || (!ex); live = !(!ex); // 01eb0
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v50))); // 01eb4
        if (ex) v53 = 0x0u; // 01ebc
        m12 = m8 != true; scc = m12; // 01ec0
        m12 = m12 || vcc; scc = m12; // 01ec4
        { bool t = m12; m38 = ex; ex = ex && t; scc = ex; } // 01ec8
        j_02670 = j_02670 || (!ex); live = !(!ex); // 01ecc
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v51), asfloat(v48))); // 01ed0
        if (ex) v51 = asuint(fmul(asfloat(v52), asfloat(v48))); // 01ed4
        if (ex) v52 = v43; // 01ee0
        if (ex) v53 = v42; // 01ee4
        if (ex) v54 = asuint(fmul(asfloat(s54), asfloat(v7))); // 01ee8
        if (ex) v55 = asuint(fmul(asfloat(v97), asfloat(v51))); // 01eec
        if (ex) v7 = asuint(fmul(asfloat(v97), asfloat(v7))); // 01ef0
        if (ex) v51 = asuint(fmul(asfloat(s54), asfloat(v51))); // 01ef4
        s20 = 0x92u; // 01ef8
        if (ex) v56 = asuint(fmul(-0.9659258f, asfloat(v54))); // 01efc
        if (ex) v57 = asuint(fmul(0.9659258f, asfloat(v55))); // 01f04
        if (ex) v59 = asuint(fmul(-0.70710665f, asfloat(v7))); // 01f0c
        if (ex) v58 = asuint(fmul(-0.70710665f, asfloat(v51))); // 01f14
        if (ex) v60 = asuint(fmul(-0.25881916f, asfloat(v54))); // 01f1c
        if (ex) v56 = asuint(fadd(fmul(0.25881907f, asfloat(v51)), asfloat(v56))); // 01f24
        if (ex) v57 = asuint(fadd(fmul(0.25881907f, asfloat(v7)), asfloat(v57))); // 01f2c
        if (ex) v61 = asuint(fmul(0.25881916f, asfloat(v55))); // 01f34
        if (ex) v58 = asuint(fadd(fmul(0.7071069f, asfloat(v54)), asfloat(v58))); // 01f3c
        if (ex) v59 = asuint(fadd(fmul(-0.7071069f, asfloat(v55)), asfloat(v59))); // 01f44
        if (ex) v52 = asuint(fadd(fmul(0.044194173f, asfloat(v56)), asfloat(v52))); // 01f4c
        if (ex) v56 = v43; // 01f54
        if (ex) v53 = asuint(fadd(fmul(0.044194173f, asfloat(v57)), asfloat(v53))); // 01f58
        if (ex) v57 = v42; // 01f60
        s21 = 0xc00000u; // 01f64
        s22 = 0x14000000u; // 01f6c
        s23 = 0x0u; // 01f70
        if (ex) v62 = asuint(fmul(-0.9659257f, asfloat(v7))); // 01f74
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v53)), 0.0f); v52 = asuint(t.x); } // 01f80
        if (ex) v56 = asuint(fadd(fmul(0.095090725f, asfloat(v58)), asfloat(v56))); // 01f8c
        if (ex) v57 = asuint(fadd(fmul(0.095090725f, asfloat(v59)), asfloat(v57))); // 01f94
        if (ex) v59 = asuint(fmul(-0.9659257f, asfloat(v51))); // 01f9c
        if (ex) v60 = asuint(fadd(fmul(0.9659258f, asfloat(v51)), asfloat(v60))); // 01fa4
        if (ex) v53 = v43; // 01fac
        if (ex) v61 = asuint(fadd(fmul(0.9659258f, asfloat(v7)), asfloat(v61))); // 01fb0
        if (ex) v58 = v42; // 01fb8
        if (ex) v63 = asuint(fmul(-0.70710677f, asfloat(v55))); // 01fbc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v57)), 0.0f); v56 = asuint(t.x); } // 01fc4
        if (ex) v53 = asuint(fadd(fmul(0.157518f, asfloat(v60)), asfloat(v53))); // 01fd0
        if (ex) v59 = asuint(fadd(fmul(-0.25881943f, asfloat(v54)), asfloat(v59))); // 01fd8
        if (ex) v58 = asuint(fadd(fmul(0.157518f, asfloat(v61)), asfloat(v58))); // 01fe0
        if (ex) v57 = v43; // 01fe8
        if (ex) v61 = asuint(fmul(0.70710677f, asfloat(v54))); // 01fec
        if (ex) v62 = asuint(fadd(fmul(0.25881943f, asfloat(v55)), asfloat(v62))); // 01ff4
        if (ex) v60 = v42; // 01ffc
        if (ex) v64 = asuint(fmul(-0.2588195f, asfloat(v7))); // 02000
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v53), asfloat(v58)), 0.0f); v53 = asuint(t.x); } // 02008
        if (ex) v57 = asuint(fadd(fmul(0.22963966f, asfloat(v59)), asfloat(v57))); // 02014
        if (ex) v61 = asuint(fadd(fmul(0.7071068f, asfloat(v51)), asfloat(v61))); // 0201c
        if (ex) v60 = asuint(fadd(fmul(0.22963966f, asfloat(v62)), asfloat(v60))); // 02024
        if (ex) v58 = v43; // 0202c
        if (ex) v62 = asuint(fmul(-0.2588195f, asfloat(v51))); // 02030
        if (ex) v63 = asuint(fadd(fmul(0.7071068f, asfloat(v7)), asfloat(v63))); // 02038
        if (ex) v59 = v42; // 02040
        if (ex) v65 = asuint(fmul(-0.25881726f, asfloat(v7))); // 02044
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v60)), 0.0f); v57 = asuint(t.x); } // 0204c
        if (ex) v58 = asuint(fadd(fmul(0.31029314f, asfloat(v61)), asfloat(v58))); // 02058
        if (ex) v62 = asuint(fadd(fmul(-0.9659257f, asfloat(v54)), asfloat(v62))); // 02060
        if (ex) v59 = asuint(fadd(fmul(0.31029314f, asfloat(v63)), asfloat(v59))); // 02068
        if (ex) v60 = v43; // 02070
        if (ex) v63 = asuint(fmul(-0.25881726f, asfloat(v51))); // 02074
        if (ex) v64 = asuint(fadd(fmul(0.9659257f, asfloat(v55)), asfloat(v64))); // 0207c
        if (ex) v61 = v42; // 02084
        if (ex) v66 = asuint(fmul(0.70710707f, asfloat(v55))); // 02088
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v58 = asuint(t.x); } // 02090
        if (ex) v60 = asuint(fadd(fmul(0.3986559f, asfloat(v62)), asfloat(v60))); // 0209c
        if (ex) v63 = asuint(fadd(fmul(0.9659263f, asfloat(v54)), asfloat(v63))); // 020a4
        if (ex) v61 = asuint(fadd(fmul(0.3986559f, asfloat(v64)), asfloat(v61))); // 020ac
        if (ex) v59 = v43; // 020b4
        if (ex) v64 = asuint(fmul(-0.70710707f, asfloat(v54))); // 020b8
        if (ex) v65 = asuint(fadd(fmul(-0.9659263f, asfloat(v55)), asfloat(v65))); // 020c0
        if (ex) v62 = v42; // 020c8
        if (ex) v67 = asuint(fmul(-0.96592563f, asfloat(v7))); // 020cc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v60 = asuint(t.x); } // 020d4
        if (ex) v59 = asuint(fadd(fmul(0.49410588f, asfloat(v63)), asfloat(v59))); // 020e0
        if (ex) v64 = asuint(fadd(fmul(0.70710653f, asfloat(v51)), asfloat(v64))); // 020e8
        if (ex) v62 = asuint(fadd(fmul(0.49410588f, asfloat(v65)), asfloat(v62))); // 020f0
        if (ex) v61 = v43; // 020f8
        if (ex) v65 = asuint(fmul(-0.96592563f, asfloat(v51))); // 020fc
        if (ex) v66 = asuint(fadd(fmul(0.70710653f, asfloat(v7)), asfloat(v66))); // 02104
        if (ex) v63 = v42; // 0210c
        if (ex) v68 = asuint(fmul(-0.258816f, asfloat(v55))); // 02110
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v62)), 0.0f); v59 = asuint(t.x); } // 02118
        if (ex) v61 = asuint(fadd(fmul(0.5961513f, asfloat(v64)), asfloat(v61))); // 02124
        if (ex) v65 = asuint(fadd(fmul(0.25881982f, asfloat(v54)), asfloat(v65))); // 0212c
        if (ex) v63 = asuint(fadd(fmul(0.5961513f, asfloat(v66)), asfloat(v63))); // 02134
        if (ex) v62 = v43; // 0213c
        if (ex) v66 = asuint(fmul(0.258816f, asfloat(v54))); // 02140
        if (ex) v67 = asuint(fadd(fmul(-0.25881982f, asfloat(v55)), asfloat(v67))); // 02148
        if (ex) v64 = v42; // 02150
        if (ex) v69 = asuint(fmul(-0.70710796f, asfloat(v7))); // 02154
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v63)), 0.0f); v61 = asuint(t.x); } // 0215c
        if (ex) v62 = asuint(fadd(fmul(0.7043906f, asfloat(v65)), asfloat(v62))); // 02168
        if (ex) v66 = asuint(fadd(fmul(0.96592665f, asfloat(v51)), asfloat(v66))); // 02170
        if (ex) v64 = asuint(fadd(fmul(0.7043906f, asfloat(v67)), asfloat(v64))); // 02178
        if (ex) v63 = v43; // 02180
        if (ex) v67 = asuint(fmul(-0.70710796f, asfloat(v51))); // 02184
        if (ex) v68 = asuint(fadd(fmul(0.96592665f, asfloat(v7)), asfloat(v68))); // 0218c
        if (ex) v65 = v42; // 02194
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v64)), 0.0f); v62 = asuint(t.x); } // 02198
        if (ex) v63 = asuint(fadd(fmul(0.8184876f, asfloat(v66)), asfloat(v63))); // 021a4
        if (ex) v67 = asuint(fadd(fmul(-0.70710564f, asfloat(v54)), asfloat(v67))); // 021ac
        if (ex) v64 = v43; // 021b4
        if (ex) v54 = asuint(fmul(0.96592575f, asfloat(v54))); // 021b8
        if (ex) v65 = asuint(fadd(fmul(0.8184876f, asfloat(v68)), asfloat(v65))); // 021c0
        if (ex) v69 = asuint(fadd(fmul(0.70710564f, asfloat(v55)), asfloat(v69))); // 021c8
        if (ex) v66 = v42; // 021d0
        if (ex) v55 = asuint(fmul(-0.96592575f, asfloat(v55))); // 021d4
        if (ex) v54 = asuint(fadd(fmul(0.25881922f, asfloat(v51)), asfloat(v54))); // 021dc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v65)), 0.0f); v63 = asuint(t.x); } // 021e4
        if (ex) v64 = asuint(fadd(fmul(0.9381556f, asfloat(v67)), asfloat(v64))); // 021f0
        if (ex) v66 = asuint(fadd(fmul(0.9381556f, asfloat(v69)), asfloat(v66))); // 021f8
        if (ex) v55 = asuint(fadd(fmul(0.25881922f, asfloat(v7)), asfloat(v55))); // 02200
        if (ex) v7 = v43; // 02208
        if (ex) v51 = v42; // 0220c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v64), asfloat(v66)), 0.0f); v64 = asuint(t.x); } // 02210
        if (ex) v7 = asuint(fadd(fmul(1.0631465f, asfloat(v54)), asfloat(v7))); // 0221c
        if (ex) v51 = asuint(fadd(fmul(1.0631465f, asfloat(v55)), asfloat(v51))); // 02224
        if (ex) v54 = asuint(fadd(fmul(asfloat(v47), 0.5f), 0.5f)); // 0222c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v7), asfloat(v51)), 0.0f); v7 = asuint(t.x); } // 02234
        if (ex) v51 = asuint(fadd(asfloat(v45), asfloat(v45))); // 02240
        if (ex) v51 = asuint(fmul(asfloat(v54), asfloat(v51))); // 02244
        if (ex) v51 = asuint(fmul(asfloat(v48), asfloat(v51))); // 02248
        if (ex) v54 = asuint(fadd(fmul(0.044194173f, fneg(asfloat(v51))), asfloat(v44))); // 0224c
        if (ex) v55 = asuint(fadd(fmul(0.095090725f, fneg(asfloat(v51))), asfloat(v44))); // 02258
        if (ex) v65 = asuint(fadd(fmul(0.22963966f, fneg(asfloat(v51))), asfloat(v44))); // 02264
        if (ex) v67 = asuint(fadd(fmul(0.31029314f, fneg(asfloat(v51))), asfloat(v44))); // 02270
        if (ex) v68 = asuint(fadd(fmul(0.3986559f, fneg(asfloat(v51))), asfloat(v44))); // 0227c
        if (ex) v69 = asuint(fadd(fmul(0.49410588f, fneg(asfloat(v51))), asfloat(v44))); // 02288
        m22 = ex && (asfloat(v54) > asfloat(v52)); // 02298
        if (ex) v54 = asuint(fadd(fmul(0.157518f, fneg(asfloat(v51))), asfloat(v44))); // 022a0
        m18 = ex && (asfloat(v55) > asfloat(v56)); // 022b0
        if (ex) v55 = m22 ? 0x3f74afb1u : 0x0u; // 022b8
        if (ex) v66 = asuint(fadd(0.0f, asfloat(v55))); // 022c4
        if (ex) v52 = asuint(fadd(fmul(asfloat(v52), asfloat(v55)), 0.0f)); // 022c8
        vcc = ex && (asfloat(v54) > asfloat(v53)); // 022d4
        if (ex) v54 = m18 ? 0x3f67a822u : 0x0u; // 022d8
        if (ex) v66 = asuint(fadd(asfloat(v66), asfloat(v54))); // 022e4
        if (ex) v52 = asuint(fadd(fmul(asfloat(v56), asfloat(v54)), asfloat(v52))); // 022e8
        m12 = ex && (asfloat(v65) > asfloat(v57)); // 022f0
        if (ex) v65 = vcc ? 0x3f57ace6u : 0x0u; // 022f8
        if (ex) v66 = asuint(fadd(asfloat(v66), asfloat(v65))); // 02304
        if (ex) v52 = asuint(fadd(fmul(asfloat(v53), asfloat(v65)), asfloat(v52))); // 02308
        m14 = ex && (asfloat(v67) > asfloat(v58)); // 02310
        if (ex) v67 = m12 ? 0x3f453656u : 0x0u; // 02318
        if (ex) v55 = asuint(fadd(asfloat(v66), asfloat(v67))); // 02324
        if (ex) v66 = asuint(fadd(fmul(0.5961513f, fneg(asfloat(v51))), asfloat(v44))); // 02328
        if (ex) v52 = asuint(fadd(fmul(asfloat(v57), asfloat(v67)), asfloat(v52))); // 02334
        m16 = ex && (asfloat(v68) > asfloat(v60)); // 0233c
        if (ex) v68 = m14 ? 0x3f3090a1u : 0x0u; // 02344
        if (ex) v57 = asuint(fadd(fmul(0.9381556f, fneg(asfloat(v51))), asfloat(v44))); // 02350
        if (ex) v54 = asuint(fadd(asfloat(v55), asfloat(v68))); // 0235c
        if (ex) v55 = asuint(fadd(fmul(0.7043906f, fneg(asfloat(v51))), asfloat(v44))); // 02360
        if (ex) v52 = asuint(fadd(fmul(asfloat(v58), asfloat(v68)), asfloat(v52))); // 0236c
        m20 = ex && (asfloat(v69) > asfloat(v59)); // 02374
        if (ex) v69 = m16 ? 0x3f19f1b0u : 0x0u; // 0237c
        if (ex) v56 = m20 ? 0x3f018247u : 0x0u; // 02388
        if (ex) v53 = asuint(fadd(asfloat(v54), asfloat(v69))); // 02394
        if (ex) v54 = asuint(fadd(fmul(0.8184876f, fneg(asfloat(v51))), asfloat(v44))); // 02398
        if (ex) v52 = asuint(fadd(fmul(asfloat(v60), asfloat(v69)), asfloat(v52))); // 023a4
        m24 = ex && (asfloat(v66) > asfloat(v61)); // 023ac
        if (ex) v51 = asuint(fadd(fmul(1.0631465f, fneg(asfloat(v51))), asfloat(v44))); // 023b4
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v56))); // 023c0
        if (ex) v52 = asuint(fadd(fmul(asfloat(v59), asfloat(v56)), asfloat(v52))); // 023c4
        m26 = ex && (asfloat(v55) > asfloat(v62)); // 023cc
        if (ex) v55 = m24 ? 0x3ecec542u : 0x0u; // 023d4
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v55))); // 023e0
        if (ex) v52 = asuint(fadd(fmul(asfloat(v61), asfloat(v55)), asfloat(v52))); // 023e4
        m28 = ex && (asfloat(v54) > asfloat(v63)); // 023ec
        if (ex) v54 = m26 ? 0x3e975a1eu : 0x0u; // 023f4
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v54))); // 02400
        m30 = ex && (asfloat(v57) > asfloat(v64)); // 02408
        if (ex) v57 = m28 ? 0x3e39de64u : 0x0u; // 02410
        if (ex) v52 = asuint(fadd(fmul(asfloat(v62), asfloat(v54)), asfloat(v52))); // 0241c
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v57))); // 02420
        if (ex) v52 = asuint(fadd(fmul(asfloat(v63), asfloat(v57)), asfloat(v52))); // 02424
        m32 = ex && (asfloat(v51) > asfloat(v7)); // 0242c
        if (ex) v51 = m30 ? 0x3d7d5090u : 0x0u; // 02434
        if (ex) v56 = m32 ? 0xbd8152f0u : 0x0u; // 02440
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v51))); // 0244c
        if (ex) v52 = asuint(fadd(fmul(asfloat(v64), asfloat(v51)), asfloat(v52))); // 02450
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v56))); // 02454
        if (ex) v52 = asuint(fadd(fmul(asfloat(v7), asfloat(v56)), asfloat(v52))); // 02458
        if (ex) v54 = asuint(vmax(1e-05f, asfloat(v53))); // 0245c
        m34 = ex && (!(0.0f == asfloat(v53))); // 02464
        if (ex) v53 = asuint(fmul(0.0009765625f, asfloat(v50))); // 0246c
        if (ex) v51 = asuint(rcp_(asfloat(v54))); // 02474
        if (ex) v53 = m8 ? 0x3a800000u : v53; // 02478
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v51)), asfloat(v52)), asfloat(v44))); // 02484
        if (ex) v51 = asuint(rcp_(asfloat(v48))); // 0248c
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 02490
        if (ex) v7 = m34 ? v7 : 0x0u; // 02494
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v51)))); // 0249c
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 024a4
        if (ex) v51 = asuint(fmul(asfloat(v7), asfloat(v7))); // 024ac
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 024b0
        if (ex) v52 = asuint(vmin(0.0019531249f, asfloat(v51))); // 024bc
        if (ex) v54 = asuint(vmin(0.009042246f, asfloat(v51))); // 024c4
        if (ex) v55 = asuint(vmin(0.02481192f, asfloat(v51))); // 024cc
        if (ex) v56 = asuint(vmin(0.052734375f, asfloat(v51))); // 024d4
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v7))); // 024dc
        if (ex) v52 = asuint(saturate(fadd(-0.0009765625f, asfloat(v52)))); // 024e0
        if (ex) v54 = asuint(saturate(fadd(-0.0019531249f, asfloat(v54)))); // 024ec
        if (ex) v55 = asuint(saturate(fadd(-0.009042246f, asfloat(v55)))); // 024f8
        if (ex) v56 = asuint(saturate(fadd(-0.02481192f, asfloat(v56)))); // 02504
        if (ex) v52 = m22 ? 0x0u : v52; // 02510
        if (ex) v54 = m18 ? 0x0u : v54; // 02518
        if (ex) v55 = vcc ? 0x0u : v55; // 02520
        if (ex) v56 = m12 ? 0x0u : v56; // 02528
        if (ex) v52 = asuint(fadd(asfloat(v53), asfloat(v52))); // 02530
        if (ex) v53 = asuint(vmin(0.096281834f, asfloat(v51))); // 02534
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v54))); // 0253c
        if (ex) v54 = asuint(vmin(0.15892652f, asfloat(v51))); // 02540
        if (ex) v53 = asuint(saturate(fadd(-0.052734375f, asfloat(v53)))); // 02548
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 02554
        if (ex) v55 = asuint(vmin(0.24414061f, asfloat(v51))); // 02558
        if (ex) v54 = asuint(saturate(fadd(-0.096281834f, asfloat(v54)))); // 02560
        if (ex) v53 = m14 ? 0x0u : v53; // 0256c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v56))); // 02574
        if (ex) v56 = asuint(vmin(0.35539636f, asfloat(v51))); // 02578
        if (ex) v55 = asuint(saturate(fadd(-0.15892652f, asfloat(v55)))); // 02580
        if (ex) v54 = m16 ? 0x0u : v54; // 0258c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v53))); // 02594
        if (ex) v53 = asuint(vmin(0.4961661f, asfloat(v51))); // 02598
        if (ex) v56 = asuint(saturate(fadd(-0.24414061f, asfloat(v56)))); // 025a0
        if (ex) v55 = m20 ? 0x0u : v55; // 025ac
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v54))); // 025b4
        if (ex) v54 = asuint(vmin(0.66992193f, asfloat(v51))); // 025b8
        if (ex) v53 = asuint(saturate(fadd(-0.35539636f, asfloat(v53)))); // 025c0
        if (ex) v56 = m24 ? 0x0u : v56; // 025cc
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 025d4
        if (ex) v55 = asuint(vmin(0.8801359f, asfloat(v51))); // 025d8
        if (ex) v54 = asuint(saturate(fadd(-0.4961661f, asfloat(v54)))); // 025e0
        if (ex) v53 = m26 ? 0x0u : v53; // 025ec
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v56))); // 025f4
        if (ex) v55 = asuint(saturate(fadd(-0.66992193f, asfloat(v55)))); // 025f8
        if (ex) v56 = asuint(vmin(1.1302804f, asfloat(v51))); // 02604
        if (ex) v54 = m28 ? 0x0u : v54; // 0260c
        if (ex) v51 = asuint(rcp_(asfloat(v51))); // 02614
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v53))); // 02618
        if (ex) v55 = m30 ? 0x0u : v55; // 0261c
        if (ex) v53 = asuint(saturate(fadd(-0.8801359f, asfloat(v56)))); // 02624
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v54))); // 02630
        if (ex) v53 = m32 ? 0x0u : v53; // 02634
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 0263c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v53))); // 02640
        if (ex) v51 = asuint(fmul(asfloat(v52), asfloat(v51))); // 02644
        if (ex) v50 = asuint(fmul(asfloat(v50), asfloat(v51))); // 02648
        if (ex) v50 = m8 ? v50 : v51; // 0264c
        if (ex) v51 = 0x40400000u; // 02654
        if (ex) v53 = asuint(fmul(asfloat(v50), asfloat(v50))); // 0265c
        if (ex) v51 = asuint(fadd(fmul(-2.0f, asfloat(v50)), asfloat(v51))); // 02660
        if (ex) v50 = asuint(fadd(fmul(asfloat(v53), asfloat(v51)), fneg(asfloat(v53)))); // 02664
        if (ex) v53 = asuint(fadd(fmul(asfloat(v7), asfloat(v50)), asfloat(v53))); // 0266c
    }
    live = live || j_02670; j_02670 = false; // 02670
    if (live) {
        ex = m38; // 02670
        if (ex) v7 = 0x1u; // 02674
        if (ex) v50 = v53; // 02678
    }
    live = live || j_0267c; j_0267c = false; // 0267c
    if (live) {
        ex = m36; // 0267c
        if (ex) v55 = 0x3f800000u; // 02680
        if (ex) v54 = v55; // 02684
        if (ex) v53 = v55; // 02688
        j_03620 = j_03620 || (true); live = !(true); // 0268c
    }
    live = live || j_02690; j_02690 = false; // 02690
    if (live) {
        if (ex) v8 = v36; // 02690
        if (ex) v37 = v36; // 02694
        if (ex) v22 = v45; // 02698
        if (ex) v40 = v45; // 0269c
        if (ex) v7 = 0x0u; // 026a0
        j_03e00 = j_03e00 || (true); live = !(true); // 026a4
    }
    live = live || j_026a8; j_026a8 = false; // 026a8
    if (live) {
        if (ex) v7 = asuint(fadd(asfloat(s54), asfloat(s54))); // 026b0
        if (ex) v50 = asuint(fadd(asfloat(v97), asfloat(v97))); // 026b8
        if (ex) v53 = asuint(fadd(0.0f, asfloat(v44))); // 026bc
        if (ex) v54 = v43; // 026c0
        s20 = 0x3092u; // 026c4
        if (ex) v56 = asuint(fmul(asfloat(v52), asfloat(v7))); // 026c8
        if (ex) v57 = asuint(fmul(asfloat(v51), asfloat(v50))); // 026cc
        if (ex) v55 = asuint(fmul(asfloat(v51), asfloat(v7))); // 026d0
        if (ex) v58 = asuint(fmul(asfloat(v52), asfloat(v50))); // 026d4
        if (ex) v7 = asuint(fadd(fmul(asfloat(v51), asfloat(v7)), asfloat(v43))); // 026d8
        if (ex) v50 = asuint(fadd(fmul(asfloat(v52), asfloat(v50)), asfloat(v42))); // 026e0
        if (ex) v56 = asuint(fadd(fmul(fneg(asfloat(v56)), 0.5f), asfloat(v43))); // 026e8
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(v57)), asfloat(v42))); // 026f0
        s21 = 0xc00000u; // 026f8
        s22 = 0x18500000u; // 02700
        s23 = 0x0u; // 02708
        if (ex) v54 = asuint(fadd(fmul(0.25f, asfloat(v55)), asfloat(v54))); // 0270c
        if (ex) v55 = asuint(fadd(fmul(0.25f, fneg(asfloat(v58))), asfloat(v42))); // 02714
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v7), asfloat(v50)), asfloat(v53)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 02724
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v56), asfloat(v57)), asfloat(v53)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 02730
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v54), asfloat(v55)), asfloat(v53)), 0.0f, 0.0f, 0.0f); v53 = asuint(t.x); } // 0273c
        m12 = m8 != true; scc = m12; // 0274c
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v50))); // 02754
        if (ex) v50 = 0x0u; // 02758
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v53))); // 02760
        if (ex) v53 = 0x3f800000u; // 02764
        if (ex) v7 = asuint(fmul(0.33333334f, asfloat(v7))); // 02768
        if (ex) v54 = v53; // 02770
        if (ex) v55 = v53; // 02774
        vcc = ex && (!(0.0001f > asfloat(v7))); // 02778
        m12 = m12 || vcc; scc = m12; // 02780
        { bool t = m12; m84 = ex; ex = ex && t; scc = ex; } // 02784
        j_03614 = j_03614 || (!ex); live = !(!ex); // 02788
    }
    if (live) {
        if (ex) v54 = asuint(fmul(asfloat(v51), asfloat(v48))); // 0278c
        if (ex) v55 = asuint(fmul(asfloat(v52), asfloat(v48))); // 02790
        if (ex) v56 = v43; // 0279c
        if (ex) v57 = v42; // 027a0
        if (ex) v50 = asuint(fmul(asfloat(s54), asfloat(v54))); // 027a4
        if (ex) v53 = asuint(fmul(asfloat(v97), asfloat(v55))); // 027a8
        if (ex) v55 = asuint(fmul(asfloat(s54), asfloat(v55))); // 027ac
        if (ex) v54 = asuint(fmul(asfloat(v97), asfloat(v54))); // 027b0
        s28 = 0x92u; // 027b4
        if (ex) v58 = asuint(fmul(-0.9659258f, asfloat(v50))); // 027b8
        if (ex) v59 = asuint(fmul(0.9659258f, asfloat(v53))); // 027c0
        if (ex) v60 = asuint(fmul(-0.70710665f, asfloat(v55))); // 027c8
        if (ex) v61 = asuint(fmul(-0.70710665f, asfloat(v54))); // 027d0
        if (ex) v62 = asuint(fmul(-0.25881916f, asfloat(v50))); // 027d8
        if (ex) v58 = asuint(fadd(fmul(0.25881907f, asfloat(v55)), asfloat(v58))); // 027e0
        if (ex) v59 = asuint(fadd(fmul(0.25881907f, asfloat(v54)), asfloat(v59))); // 027e8
        if (ex) v63 = asuint(fmul(0.25881916f, asfloat(v53))); // 027f0
        if (ex) v60 = asuint(fadd(fmul(0.7071069f, asfloat(v50)), asfloat(v60))); // 027f8
        if (ex) v61 = asuint(fadd(fmul(-0.7071069f, asfloat(v53)), asfloat(v61))); // 02800
        if (ex) v56 = asuint(fadd(fmul(0.044194173f, asfloat(v58)), asfloat(v56))); // 02808
        if (ex) v58 = v43; // 02810
        if (ex) v57 = asuint(fadd(fmul(0.044194173f, asfloat(v59)), asfloat(v57))); // 02814
        if (ex) v59 = v42; // 0281c
        s29 = 0xc00000u; // 02820
        s30 = 0x14000000u; // 02828
        s31 = 0x0u; // 0282c
        if (ex) v65 = asuint(fmul(-0.9659257f, asfloat(v55))); // 02830
        if (ex) v66 = asuint(fmul(-0.9659257f, asfloat(v54))); // 02838
        if (ex) v58 = asuint(fadd(fmul(0.095090725f, asfloat(v60)), asfloat(v58))); // 02840
        if (ex) v59 = asuint(fadd(fmul(0.095090725f, asfloat(v61)), asfloat(v59))); // 02848
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v57)), 0.0f); v64 = asuint(t.x); } // 02854
        if (ex) v62 = asuint(fadd(fmul(0.9659258f, asfloat(v55)), asfloat(v62))); // 02860
        if (ex) v60 = v43; // 02868
        if (ex) v63 = asuint(fadd(fmul(0.9659258f, asfloat(v54)), asfloat(v63))); // 0286c
        if (ex) v61 = v42; // 02874
        if (ex) v68 = asuint(fmul(0.70710677f, asfloat(v50))); // 02878
        if (ex) v69 = asuint(fmul(-0.70710677f, asfloat(v53))); // 02880
        if (ex) v60 = asuint(fadd(fmul(0.157518f, asfloat(v62)), asfloat(v60))); // 02888
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v67 = asuint(t.x); } // 02890
        if (ex) v61 = asuint(fadd(fmul(0.157518f, asfloat(v63)), asfloat(v61))); // 0289c
        if (ex) v65 = asuint(fadd(fmul(-0.25881943f, asfloat(v50)), asfloat(v65))); // 028a4
        if (ex) v62 = v43; // 028ac
        if (ex) v66 = asuint(fadd(fmul(0.25881943f, asfloat(v53)), asfloat(v66))); // 028b0
        if (ex) v63 = v42; // 028b8
        if (ex) v71 = asuint(fmul(-0.2588195f, asfloat(v55))); // 028bc
        if (ex) v72 = asuint(fmul(-0.2588195f, asfloat(v54))); // 028c4
        if (ex) v62 = asuint(fadd(fmul(0.22963966f, asfloat(v65)), asfloat(v62))); // 028cc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v70 = asuint(t.x); } // 028d4
        if (ex) v63 = asuint(fadd(fmul(0.22963966f, asfloat(v66)), asfloat(v63))); // 028e0
        if (ex) v68 = asuint(fadd(fmul(0.7071068f, asfloat(v55)), asfloat(v68))); // 028e8
        if (ex) v65 = v43; // 028f0
        if (ex) v69 = asuint(fadd(fmul(0.7071068f, asfloat(v54)), asfloat(v69))); // 028f4
        if (ex) v66 = v42; // 028fc
        if (ex) v74 = asuint(fmul(-0.25881726f, asfloat(v55))); // 02900
        if (ex) v75 = asuint(fmul(-0.25881726f, asfloat(v54))); // 02908
        if (ex) v65 = asuint(fadd(fmul(0.31029314f, asfloat(v68)), asfloat(v65))); // 02910
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v73 = asuint(t.x); } // 02918
        if (ex) v66 = asuint(fadd(fmul(0.31029314f, asfloat(v69)), asfloat(v66))); // 02924
        if (ex) v71 = asuint(fadd(fmul(-0.9659257f, asfloat(v50)), asfloat(v71))); // 0292c
        if (ex) v68 = v43; // 02934
        if (ex) v72 = asuint(fadd(fmul(0.9659257f, asfloat(v53)), asfloat(v72))); // 02938
        if (ex) v69 = v42; // 02940
        if (ex) v77 = asuint(fmul(-0.70710707f, asfloat(v50))); // 02944
        if (ex) v78 = asuint(fmul(0.70710707f, asfloat(v53))); // 0294c
        if (ex) v68 = asuint(fadd(fmul(0.3986559f, asfloat(v71)), asfloat(v68))); // 02954
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v76 = asuint(t.x); } // 0295c
        if (ex) v69 = asuint(fadd(fmul(0.3986559f, asfloat(v72)), asfloat(v69))); // 02968
        if (ex) v74 = asuint(fadd(fmul(0.9659263f, asfloat(v50)), asfloat(v74))); // 02970
        if (ex) v71 = v43; // 02978
        if (ex) v75 = asuint(fadd(fmul(-0.9659263f, asfloat(v53)), asfloat(v75))); // 0297c
        if (ex) v72 = v42; // 02984
        if (ex) v80 = asuint(fmul(-0.96592563f, asfloat(v55))); // 02988
        if (ex) v81 = asuint(fmul(-0.96592563f, asfloat(v54))); // 02990
        if (ex) v71 = asuint(fadd(fmul(0.49410588f, asfloat(v74)), asfloat(v71))); // 02998
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v68), asfloat(v69)), 0.0f); v79 = asuint(t.x); } // 029a0
        if (ex) v72 = asuint(fadd(fmul(0.49410588f, asfloat(v75)), asfloat(v72))); // 029ac
        if (ex) v77 = asuint(fadd(fmul(0.70710653f, asfloat(v55)), asfloat(v77))); // 029b4
        if (ex) v74 = v43; // 029bc
        if (ex) v78 = asuint(fadd(fmul(0.70710653f, asfloat(v54)), asfloat(v78))); // 029c0
        if (ex) v75 = v42; // 029c8
        if (ex) v83 = asuint(fmul(0.258816f, asfloat(v50))); // 029cc
        if (ex) v84 = asuint(fmul(-0.258816f, asfloat(v53))); // 029d4
        if (ex) v74 = asuint(fadd(fmul(0.5961513f, asfloat(v77)), asfloat(v74))); // 029dc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v71), asfloat(v72)), 0.0f); v82 = asuint(t.x); } // 029e4
        if (ex) v75 = asuint(fadd(fmul(0.5961513f, asfloat(v78)), asfloat(v75))); // 029f0
        if (ex) v80 = asuint(fadd(fmul(0.25881982f, asfloat(v50)), asfloat(v80))); // 029f8
        if (ex) v77 = v43; // 02a00
        if (ex) v81 = asuint(fadd(fmul(-0.25881982f, asfloat(v53)), asfloat(v81))); // 02a04
        if (ex) v78 = v42; // 02a0c
        if (ex) v86 = asuint(fmul(-0.70710796f, asfloat(v55))); // 02a10
        if (ex) v87 = asuint(fmul(-0.70710796f, asfloat(v54))); // 02a18
        if (ex) v77 = asuint(fadd(fmul(0.7043906f, asfloat(v80)), asfloat(v77))); // 02a20
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v74), asfloat(v75)), 0.0f); v85 = asuint(t.x); } // 02a28
        if (ex) v78 = asuint(fadd(fmul(0.7043906f, asfloat(v81)), asfloat(v78))); // 02a34
        if (ex) v83 = asuint(fadd(fmul(0.96592665f, asfloat(v55)), asfloat(v83))); // 02a3c
        if (ex) v80 = v43; // 02a44
        if (ex) v84 = asuint(fadd(fmul(0.96592665f, asfloat(v54)), asfloat(v84))); // 02a48
        if (ex) v81 = v42; // 02a50
        if (ex) v89 = asuint(fmul(0.96592575f, asfloat(v50))); // 02a54
        if (ex) v90 = asuint(fmul(-0.96592575f, asfloat(v53))); // 02a5c
        if (ex) v80 = asuint(fadd(fmul(0.8184876f, asfloat(v83)), asfloat(v80))); // 02a64
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v77), asfloat(v78)), 0.0f); v88 = asuint(t.x); } // 02a6c
        if (ex) v81 = asuint(fadd(fmul(0.8184876f, asfloat(v84)), asfloat(v81))); // 02a78
        if (ex) v86 = asuint(fadd(fmul(-0.70710564f, asfloat(v50)), asfloat(v86))); // 02a80
        if (ex) v83 = v43; // 02a88
        if (ex) v87 = asuint(fadd(fmul(0.70710564f, asfloat(v53)), asfloat(v87))); // 02a8c
        if (ex) v84 = v42; // 02a94
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v80), asfloat(v81)), 0.0f); v91 = asuint(t.x); } // 02a98
        if (ex) v89 = asuint(fadd(fmul(0.25881922f, asfloat(v55)), asfloat(v89))); // 02aa4
        if (ex) v83 = asuint(fadd(fmul(0.9381556f, asfloat(v86)), asfloat(v83))); // 02aac
        if (ex) v86 = v43; // 02ab4
        if (ex) v84 = asuint(fadd(fmul(0.9381556f, asfloat(v87)), asfloat(v84))); // 02ab8
        if (ex) v90 = asuint(fadd(fmul(0.25881922f, asfloat(v54)), asfloat(v90))); // 02ac0
        if (ex) v87 = v42; // 02ac8
        if (ex) v86 = asuint(fadd(fmul(1.0631465f, asfloat(v89)), asfloat(v86))); // 02ad4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v83), asfloat(v84)), 0.0f); v92 = asuint(t.x); } // 02adc
        if (ex) v87 = asuint(fadd(fmul(1.0631465f, asfloat(v90)), asfloat(v87))); // 02ae8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v86), asfloat(v87)), 0.0f); v89 = asuint(t.x); } // 02af0
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v57)), 0.0f); v56 = asuint(t.x); } // 02b00
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v57 = asuint(t.x); } // 02b0c
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v58 = asuint(t.x); } // 02b18
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v59 = asuint(t.x); } // 02b24
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v60 = asuint(t.x); } // 02b30
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v68), asfloat(v69)), 0.0f); v61 = asuint(t.x); } // 02b3c
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v71), asfloat(v72)), 0.0f); v62 = asuint(t.x); } // 02b48
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v74), asfloat(v75)), 0.0f); v63 = asuint(t.x); } // 02b54
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v77), asfloat(v78)), 0.0f); v65 = asuint(t.x); } // 02b60
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v80), asfloat(v81)), 0.0f); v66 = asuint(t.x); } // 02b6c
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v83), asfloat(v84)), 0.0f); v68 = asuint(t.x); } // 02b78
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v86), asfloat(v87)), 0.0f); v69 = asuint(t.x); } // 02b84
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v71 = asuint(t.x); } // 02b90
        if (ex) v72 = asuint(fadd(asfloat(v45), asfloat(v45))); // 02b9c
        if (ex) v74 = asuint(fadd(fmul(asfloat(v47), 0.5f), 0.5f)); // 02ba0
        if (ex) v72 = asuint(fmul(asfloat(v74), asfloat(v72))); // 02ba8
        if (ex) v72 = asuint(fmul(asfloat(v48), asfloat(v72))); // 02bac
        if (ex) v74 = asuint(fadd(fmul(0.044194173f, fneg(asfloat(v72))), asfloat(v44))); // 02bb0
        if (ex) v75 = asuint(fadd(fmul(0.095090725f, fneg(asfloat(v72))), asfloat(v44))); // 02bbc
        if (ex) v77 = asuint(fadd(fmul(0.157518f, fneg(asfloat(v72))), asfloat(v44))); // 02bc8
        if (ex) v80 = asuint(fadd(fmul(0.22963966f, fneg(asfloat(v72))), asfloat(v44))); // 02bd4
        if (ex) v84 = asuint(fadd(fmul(0.31029314f, fneg(asfloat(v72))), asfloat(v44))); // 02be0
        if (ex) v87 = asuint(fadd(fmul(0.3986559f, fneg(asfloat(v72))), asfloat(v44))); // 02bec
        if (ex) v93 = asuint(fadd(fmul(0.49410588f, fneg(asfloat(v72))), asfloat(v44))); // 02bf8
        m44 = ex && (asfloat(v74) > asfloat(v64)); // 02c08
        if (ex) v78 = m44 ? 0x3f74afb1u : 0x0u; // 02c10
        m42 = ex && (asfloat(v75) > asfloat(v67)); // 02c20
        if (ex) v83 = asuint(fadd(0.0f, asfloat(v78))); // 02c28
        if (ex) v64 = asuint(fadd(fmul(asfloat(v64), asfloat(v78)), 0.0f)); // 02c2c
        if (ex) v81 = m42 ? 0x3f67a822u : 0x0u; // 02c34
        m40 = ex && (asfloat(v77) > asfloat(v70)); // 02c44
        if (ex) v83 = asuint(fadd(asfloat(v83), asfloat(v81))); // 02c4c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v67), asfloat(v81)), asfloat(v64))); // 02c50
        if (ex) v86 = m40 ? 0x3f57ace6u : 0x0u; // 02c54
        m38 = ex && (asfloat(v80) > asfloat(v73)); // 02c64
        if (ex) v83 = asuint(fadd(asfloat(v83), asfloat(v86))); // 02c6c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v70), asfloat(v86)), asfloat(v64))); // 02c70
        if (ex) v70 = asuint(fadd(fmul(0.8184876f, fneg(asfloat(v72))), asfloat(v44))); // 02c74
        if (ex) v90 = m38 ? 0x3f453656u : 0x0u; // 02c80
        m32 = ex && (asfloat(v84) > asfloat(v76)); // 02c90
        if (ex) v78 = asuint(fadd(asfloat(v83), asfloat(v90))); // 02c98
        if (ex) v83 = asuint(fadd(fmul(0.5961513f, fneg(asfloat(v72))), asfloat(v44))); // 02c9c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v73), asfloat(v90)), asfloat(v64))); // 02ca8
        if (ex) v73 = asuint(fadd(fmul(0.9381556f, fneg(asfloat(v72))), asfloat(v44))); // 02cac
        if (ex) v94 = m32 ? 0x3f3090a1u : 0x0u; // 02cb8
        m22 = ex && (asfloat(v87) > asfloat(v79)); // 02cc8
        if (ex) v67 = asuint(fadd(asfloat(v78), asfloat(v94))); // 02cd0
        if (ex) v78 = asuint(fadd(fmul(0.7043906f, fneg(asfloat(v72))), asfloat(v44))); // 02cd4
        if (ex) v64 = asuint(fadd(fmul(asfloat(v76), asfloat(v94)), asfloat(v64))); // 02ce0
        if (ex) v72 = asuint(fadd(fmul(1.0631465f, fneg(asfloat(v72))), asfloat(v44))); // 02ce4
        if (ex) v95 = m22 ? 0x3f19f1b0u : 0x0u; // 02cf0
        m24 = ex && (asfloat(v93) > asfloat(v82)); // 02d00
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v95))); // 02d08
        if (ex) v64 = asuint(fadd(fmul(asfloat(v79), asfloat(v95)), asfloat(v64))); // 02d0c
        if (ex) v81 = m24 ? 0x3f018247u : 0x0u; // 02d10
        m26 = ex && (asfloat(v83) > asfloat(v85)); // 02d20
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v81))); // 02d28
        if (ex) v64 = asuint(fadd(fmul(asfloat(v82), asfloat(v81)), asfloat(v64))); // 02d2c
        if (ex) v82 = asuint(fmul(0.0009765625f, asfloat(v7))); // 02d30
        if (ex) v86 = m26 ? 0x3ecec542u : 0x0u; // 02d38
        if (ex) v82 = m8 ? 0x3a800000u : v82; // 02d44
        m28 = ex && (asfloat(v78) > asfloat(v88)); // 02d54
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v86))); // 02d5c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v85), asfloat(v86)), asfloat(v64))); // 02d60
        if (ex) v85 = asuint(rcp_(asfloat(v48))); // 02d64
        if (ex) v90 = m28 ? 0x3e975a1eu : 0x0u; // 02d68
        m30 = ex && (asfloat(v70) > asfloat(v91)); // 02d78
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v90))); // 02d80
        if (ex) v76 = m30 ? 0x3e39de64u : 0x0u; // 02d84
        if (ex) v64 = asuint(fadd(fmul(asfloat(v88), asfloat(v90)), asfloat(v64))); // 02d90
        m34 = ex && (asfloat(v73) > asfloat(v92)); // 02d98
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v76))); // 02da0
        if (ex) v64 = asuint(fadd(fmul(asfloat(v91), asfloat(v76)), asfloat(v64))); // 02da4
        if (ex) v79 = m34 ? 0x3d7d5090u : 0x0u; // 02da8
        m36 = ex && (asfloat(v72) > asfloat(v89)); // 02db8
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v79))); // 02dc0
        if (ex) v64 = asuint(fadd(fmul(asfloat(v92), asfloat(v79)), asfloat(v64))); // 02dc4
        if (ex) v81 = m36 ? 0xbd8152f0u : 0x0u; // 02dc8
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v81))); // 02dd4
        m20 = ex && (asfloat(v74) > asfloat(v56)); // 02ddc
        m18 = ex && (asfloat(v75) > asfloat(v57)); // 02de8
        if (ex) v64 = asuint(fadd(fmul(asfloat(v89), asfloat(v81)), asfloat(v64))); // 02df0
        m16 = ex && (asfloat(v77) > asfloat(v58)); // 02df8
        if (ex) v76 = asuint(vmax(1e-05f, asfloat(v67))); // 02e00
        if (ex) v75 = m20 ? 0x3f74afb1u : 0x0u; // 02e08
        m46 = ex && (asfloat(v93) > asfloat(v62)); // 02e18
        m14 = ex && (asfloat(v80) > asfloat(v59)); // 02e20
        m12 = ex && (asfloat(v84) > asfloat(v60)); // 02e28
        if (ex) v74 = asuint(rcp_(asfloat(v76))); // 02e30
        if (ex) v77 = asuint(mul_legacy(asfloat(v75), asfloat(v56))); // 02e34
        if (ex) v76 = m18 ? 0x3f67a822u : 0x0u; // 02e38
        if (ex) v56 = m16 ? 0x3f57ace6u : 0x0u; // 02e44
        vcc = ex && (asfloat(v87) > asfloat(v61)); // 02e50
        if (ex) v77 = asuint(fmad(asfloat(v76), asfloat(v57), asfloat(v77))); // 02e54
        if (ex) v57 = m46 ? 0x3f018247u : 0x0u; // 02e58
        m46 = ex && (!(0.0f == asfloat(v67))); // 02e64
        if (ex) v64 = asuint(fadd(fmul(fneg(asfloat(v64)), asfloat(v74)), asfloat(v44))); // 02e6c
        if (ex) v74 = asuint(fadd(asfloat(v76), asfloat(v75))); // 02e74
        if (ex) v75 = m14 ? 0x3f453656u : 0x0u; // 02e78
        if (ex) v77 = asuint(fmad(asfloat(v56), asfloat(v58), asfloat(v77))); // 02e84
        if (ex) v64 = asuint(fmul(asfloat(v49), asfloat(v64))); // 02e88
        if (ex) v74 = asuint(fadd(asfloat(v74), asfloat(v56))); // 02e8c
        if (ex) v77 = asuint(fmad(asfloat(v75), asfloat(v59), asfloat(v77))); // 02e90
        if (ex) v56 = m46 ? v64 : 0x0u; // 02e94
        if (ex) v64 = m12 ? 0x3f3090a1u : 0x0u; // 02e9c
        if (ex) v67 = asuint(fadd(asfloat(v74), asfloat(v75))); // 02ea8
        m46 = ex && (asfloat(v83) > asfloat(v63)); // 02eb0
        if (ex) v74 = vcc ? 0x3f19f1b0u : 0x0u; // 02eb8
        if (ex) v56 = asuint(saturate(fmul(asfloat(v56), asfloat(v85)))); // 02ec4
        if (ex) v77 = asuint(fmad(asfloat(v64), asfloat(v60), asfloat(v77))); // 02ecc
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v64))); // 02ed0
        if (ex) v58 = m46 ? 0x3ecec542u : 0x0u; // 02ed4
        m46 = ex && (asfloat(v78) > asfloat(v65)); // 02ee4
        if (ex) v56 = asuint(vmax(0.03125f, asfloat(v56))); // 02eec
        if (ex) v77 = asuint(fmad(asfloat(v74), asfloat(v61), asfloat(v77))); // 02ef4
        if (ex) v64 = asuint(fadd(asfloat(v67), asfloat(v74))); // 02ef8
        if (ex) v59 = m46 ? 0x3e975a1eu : 0x0u; // 02efc
        if (ex) v67 = asuint(fmul(asfloat(v56), asfloat(v56))); // 02f08
        m46 = ex && (asfloat(v70) > asfloat(v66)); // 02f10
        if (ex) v77 = asuint(fmad(asfloat(v57), asfloat(v62), asfloat(v77))); // 02f18
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v57))); // 02f1c
        if (ex) v70 = asuint(vmin(0.0019531249f, asfloat(v67))); // 02f20
        if (ex) v62 = asuint(vmin(0.009042246f, asfloat(v67))); // 02f28
        if (ex) v77 = asuint(fmad(asfloat(v58), asfloat(v63), asfloat(v77))); // 02f30
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v58))); // 02f34
        if (ex) v58 = asuint(vmin(0.02481192f, asfloat(v67))); // 02f38
        if (ex) v70 = asuint(saturate(fadd(-0.0009765625f, asfloat(v70)))); // 02f40
        if (ex) v62 = asuint(saturate(fadd(-0.0019531249f, asfloat(v62)))); // 02f4c
        if (ex) v60 = m46 ? 0x3e39de64u : 0x0u; // 02f58
        if (ex) v77 = asuint(fmad(asfloat(v59), asfloat(v65), asfloat(v77))); // 02f64
        if (ex) v58 = asuint(saturate(fadd(-0.009042246f, asfloat(v58)))); // 02f68
        if (ex) v63 = m44 ? 0x0u : v70; // 02f74
        if (ex) v70 = asuint(vmin(0.052734375f, asfloat(v67))); // 02f7c
        if (ex) v62 = m42 ? 0x0u : v62; // 02f84
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v59))); // 02f8c
        if (ex) v59 = asuint(vmin(0.096281834f, asfloat(v67))); // 02f90
        if (ex) v63 = asuint(fadd(asfloat(v82), asfloat(v63))); // 02f98
        if (ex) v65 = asuint(saturate(fadd(-0.02481192f, asfloat(v70)))); // 02f9c
        if (ex) v58 = m40 ? 0x0u : v58; // 02fa8
        m46 = ex && (asfloat(v73) > asfloat(v68)); // 02fb4
        if (ex) v59 = asuint(saturate(fadd(-0.052734375f, asfloat(v59)))); // 02fbc
        if (ex) v62 = asuint(fadd(asfloat(v63), asfloat(v62))); // 02fc8
        if (ex) v63 = asuint(fadd(asfloat(v64), asfloat(v60))); // 02fcc
        if (ex) v64 = asuint(vmin(0.15892652f, asfloat(v67))); // 02fd0
        if (ex) v65 = m38 ? 0x0u : v65; // 02fd8
        if (ex) v77 = asuint(fmad(asfloat(v60), asfloat(v66), asfloat(v77))); // 02fe0
        if (ex) v58 = asuint(fadd(asfloat(v62), asfloat(v58))); // 02fe4
        if (ex) v60 = asuint(vmin(0.24414061f, asfloat(v67))); // 02fe8
        if (ex) v62 = asuint(saturate(fadd(-0.096281834f, asfloat(v64)))); // 02ff0
        if (ex) v59 = m32 ? 0x0u : v59; // 02ffc
        if (ex) v61 = m46 ? 0x3d7d5090u : 0x0u; // 03004
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v65))); // 03010
        if (ex) v60 = asuint(saturate(fadd(-0.15892652f, asfloat(v60)))); // 03014
        m46 = ex && (asfloat(v72) > asfloat(v69)); // 03024
        if (ex) v64 = asuint(vmin(0.35539636f, asfloat(v67))); // 0302c
        if (ex) v62 = m22 ? 0x0u : v62; // 03034
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v59))); // 0303c
        if (ex) v59 = asuint(vmin(0.4961661f, asfloat(v67))); // 03040
        if (ex) v57 = m46 ? 0xbd8152f0u : 0x0u; // 03048
        if (ex) v77 = asuint(fmad(asfloat(v61), asfloat(v68), asfloat(v77))); // 03054
        if (ex) v63 = asuint(fadd(asfloat(v63), asfloat(v61))); // 03058
        if (ex) v61 = asuint(saturate(fadd(-0.24414061f, asfloat(v64)))); // 0305c
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v62))); // 03068
        if (ex) v60 = m24 ? 0x0u : v60; // 0306c
        if (ex) v59 = asuint(saturate(fadd(-0.35539636f, asfloat(v59)))); // 03074
        if (ex) v62 = asuint(fadd(asfloat(v63), asfloat(v57))); // 03080
        if (ex) v63 = asuint(vmin(0.66992193f, asfloat(v67))); // 03084
        if (ex) v61 = m26 ? 0x0u : v61; // 0308c
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v60))); // 03094
        if (ex) v64 = asuint(vmin(0.8801359f, asfloat(v67))); // 03098
        if (ex) v60 = asuint(vmax(1e-05f, asfloat(v62))); // 030a0
        if (ex) v63 = asuint(saturate(fadd(-0.4961661f, asfloat(v63)))); // 030a8
        if (ex) v59 = m28 ? 0x0u : v59; // 030b4
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v61))); // 030bc
        if (ex) v61 = asuint(vmin(1.1302804f, asfloat(v67))); // 030c0
        if (ex) v60 = asuint(rcp_(asfloat(v60))); // 030c8
        if (ex) v64 = asuint(saturate(fadd(-0.66992193f, asfloat(v64)))); // 030cc
        if (ex) v63 = m30 ? 0x0u : v63; // 030d8
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v59))); // 030e0
        if (ex) v77 = asuint(fmad(asfloat(v57), asfloat(v69), asfloat(v77))); // 030e4
        if (ex) v57 = asuint(saturate(fadd(-0.8801359f, asfloat(v61)))); // 030e8
        if (ex) v59 = m34 ? 0x0u : v64; // 030f4
        if (ex) v61 = asuint(rcp_(asfloat(v67))); // 030fc
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v63))); // 03100
        m22 = ex && ((0.0f < asfloat(v62)) || (0.0f > asfloat(v62))); // 03104
        if (ex) v60 = asuint(fmad(asfloat(v77), fneg(asfloat(v60)), asfloat(v44))); // 0310c
        if (ex) v57 = m36 ? 0x0u : v57; // 03114
        if (ex) v59 = asuint(fadd(asfloat(v58), asfloat(v59))); // 0311c
        if (ex) v58 = 0x3f800000u; // 03120
        if (ex) v63 = asuint(mul_legacy(asfloat(v60), asfloat(v49))); // 03124
        if (ex) v57 = asuint(fadd(asfloat(v59), asfloat(v57))); // 03128
        if (ex) v60 = v58; // 0312c
        if (ex) v59 = m22 ? v63 : 0x0u; // 03130
        m22 = ex; // 03138
        if (ex) v57 = asuint(fmul(asfloat(v57), asfloat(v61))); // 0313c
        if (ex) v61 = v58; // 03140
        ex = ex && (asfloat(v44) > asfloat(v71)); // 03148
        j_03240 = j_03240 || (!ex); live = !(!ex); // 0314c
    }
    if (live) {
        if (ex) v58 = asuint(mul_legacy(0.25f, asfloat(v51))); // 03158
        if (ex) v61 = asuint(fadd(asfloat(v51), asfloat(v51))); // 03160
        if (ex) v60 = asuint(mul_legacy(0.5f, asfloat(v52))); // 03164
        if (ex) v51 = asuint(mul_legacy(0.5f, asfloat(v51))); // 03168
        s35 = 0x0u; // 0316c
        if (ex) v58 = asuint(fmad(asfloat(s55), asfloat(v58), asfloat(v42))); // 03170
        if (ex) v63 = asuint(fmad(asfloat(s54), asfloat(v61), asfloat(v43))); // 03178
        if (ex) v64 = asuint(fmad(asfloat(s55), asfloat(v60), asfloat(v42))); // 03180
        if (ex) v60 = asuint(fmad(asfloat(s54), fneg(asfloat(v52)), asfloat(v43))); // 03188
        if (ex) v52 = asuint(mul_legacy(-0.125f, asfloat(v52))); // 03190
        s34 = 0x14500000u; // 03198
        s33 = 0xc00000u; // 031a0
        s32 = 0x92u; // 031a8
        if (ex) v51 = asuint(fmad(asfloat(s54), asfloat(v51), asfloat(v43))); // 031ac
        if (ex) v52 = asuint(fmad(asfloat(s55), asfloat(v52), asfloat(v42))); // 031b4
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v60), asfloat(v58)), asfloat(v44)); v60 = asuint(t.x); v61 = asuint(t.y); v62 = asuint(t.z); } // 031c0
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v63), asfloat(v64)), asfloat(v44)); v63 = asuint(t.x); v64 = asuint(t.y); v65 = asuint(t.z); } // 031cc
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v51), asfloat(v52)), asfloat(v44)); v66 = asuint(t.x); v67 = asuint(t.y); v68 = asuint(t.z); } // 031d8
        if (ex) v51 = asuint(fadd(asfloat(v60), asfloat(v63))); // 031e8
        if (ex) v52 = asuint(fadd(asfloat(v61), asfloat(v64))); // 031ec
        if (ex) v58 = asuint(fadd(asfloat(v62), asfloat(v65))); // 031f0
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v66))); // 031f8
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v67))); // 031fc
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v68))); // 03200
        if (ex) v51 = asuint(fmad(0.33333334f, asfloat(v51), -1.0f)); // 03204
        if (ex) v52 = asuint(fmad(0.33333334f, asfloat(v52), -1.0f)); // 03210
        if (ex) v58 = asuint(fmad(0.33333334f, asfloat(v58), -1.0f)); // 0321c
        if (ex) v61 = asuint(fmad(asfloat(v51), asfloat(v7), 1.0f)); // 03228
        if (ex) v60 = asuint(fmad(asfloat(v52), asfloat(v7), 1.0f)); // 03230
        if (ex) v58 = asuint(fmad(asfloat(v58), asfloat(v7), 1.0f)); // 03238
    }
    live = live || j_03240; j_03240 = false; // 03240
    if (live) {
        ex = m22; // 03240
        if (ex) v51 = asuint(mul_legacy(0.8660254f, asfloat(v55))); // 0324c
        if (ex) v52 = asuint(mul_legacy(0.8660254f, asfloat(v54))); // 03254
        if (ex) v64 = v53; // 0325c
        if (ex) v62 = v42; // 03260
        if (ex) v63 = v43; // 03264
        if (ex) v51 = asuint(fmad(-0.50000006f, asfloat(v50), fneg(asfloat(v51)))); // 03268
        if (ex) v52 = asuint(fmad(0.50000006f, asfloat(v53), fneg(asfloat(v52)))); // 03274
        if (ex) v66 = asuint(mul_legacy(0.50000024f, asfloat(v53))); // 03280
        if (ex) v64 = asuint(fmad(-3.3776624e-07f, asfloat(v54), asfloat(v64))); // 03288
        if (ex) v65 = v42; // 03290
        if (ex) v67 = asuint(mul_legacy(0.50000024f, asfloat(v50))); // 03294
        if (ex) v63 = asuint(fmad(0.125f, asfloat(v51), asfloat(v63))); // 0329c
        if (ex) v62 = asuint(fmad(0.125f, asfloat(v52), asfloat(v62))); // 032a4
        if (ex) v68 = v43; // 032ac
        if (ex) v69 = asuint(fmad(-3.3776624e-07f, asfloat(v55), fneg(asfloat(v50)))); // 032b0
        s35 = 0x0u; // 032bc
        s34 = 0x14000000u; // 032c0
        s33 = 0xc00000u; // 032c4
        s32 = 0x92u; // 032cc
        if (ex) v70 = asuint(mul_legacy(0.5000007f, asfloat(v50))); // 032d0
        if (ex) v68 = asuint(fmad(0.26895714f, asfloat(v69), asfloat(v68))); // 032d8
        if (ex) v51 = asuint(fmad(0.86602527f, asfloat(v55), fneg(asfloat(v67)))); // 032e0
        if (ex) v52 = v43; // 032ec
        if (ex) v67 = asuint(mul_legacy(0.5000007f, asfloat(v53))); // 032f0
        if (ex) v65 = asuint(fmad(0.26895714f, asfloat(v64), asfloat(v65))); // 032f8
        if (ex) v66 = asuint(fmad(0.86602527f, asfloat(v54), asfloat(v66))); // 03300
        if (ex) v69 = v42; // 03308
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v62)), 0.0f); v62 = asuint(t.x); v63 = asuint(t.y); v64 = asuint(t.z); } // 03310
        if (ex) v74 = v50; // 0331c
        if (ex) v52 = asuint(fmad(0.44552818f, asfloat(v51), asfloat(v52))); // 03320
        if (ex) v70 = asuint(fmad(0.86602503f, asfloat(v55), asfloat(v70))); // 03328
        if (ex) v72 = v43; // 03330
        if (ex) v71 = asuint(fmad(0.86602503f, asfloat(v54), fneg(asfloat(v67)))); // 03334
        if (ex) v73 = v42; // 03340
        if (ex) v69 = asuint(fmad(0.44552818f, asfloat(v66), asfloat(v69))); // 03344
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v68), asfloat(v65)), 0.0f); v65 = asuint(t.x); v66 = asuint(t.y); v67 = asuint(t.z); } // 0334c
        if (ex) v74 = asuint(fmad(5.9624405e-08f, asfloat(v55), asfloat(v74))); // 03358
        if (ex) v75 = v43; // 03360
        if (ex) v51 = asuint(mul_legacy(0.866025f, asfloat(v54))); // 03364
        if (ex) v54 = asuint(fmad(5.9624405e-08f, asfloat(v54), fneg(asfloat(v53)))); // 0336c
        if (ex) v76 = v42; // 03378
        if (ex) v73 = asuint(fmad(0.649519f, asfloat(v71), asfloat(v73))); // 0337c
        if (ex) v72 = asuint(fmad(0.649519f, asfloat(v70), asfloat(v72))); // 03384
        if (ex) v55 = asuint(mul_legacy(0.866025f, asfloat(v55))); // 0338c
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v69)), 0.0f); v68 = asuint(t.x); v69 = asuint(t.y); v70 = asuint(t.z); } // 03394
        if (ex) v76 = asuint(fmad(0.87764156f, asfloat(v54), asfloat(v76))); // 033a0
        if (ex) v75 = asuint(fmad(0.87764156f, asfloat(v74), asfloat(v75))); // 033a8
        if (ex) v53 = asuint(fmad(-0.5000008f, asfloat(v53), fneg(asfloat(v51)))); // 033b0
        if (ex) v77 = v42; // 033bc
        if (ex) v54 = asuint(fmad(0.5000008f, asfloat(v50), fneg(asfloat(v55)))); // 033c0
        if (ex) v71 = v43; // 033cc
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v72), asfloat(v73)), 0.0f); v50 = asuint(t.x); v51 = asuint(t.y); v52 = asuint(t.z); } // 033d0
        if (ex) v74 = asuint(rcp_(asfloat(v48))); // 033dc
        if (ex) v77 = asuint(fmad(1.1275692f, asfloat(v53), asfloat(v77))); // 033e0
        if (ex) v7 = asuint(fmul(asfloat(v7), asfloat(v57))); // 033e8
        if (ex) v71 = asuint(fmad(1.1275692f, asfloat(v54), asfloat(v71))); // 033ec
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v75), asfloat(v76)), 0.0f); v53 = asuint(t.x); v54 = asuint(t.y); v55 = asuint(t.z); } // 033f4
        if (ex) v56 = asuint(saturate(fmul(3.0f, asfloat(v56)))); // 03400
        if (ex) v7 = m8 ? v7 : v57; // 0340c
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v71), asfloat(v77)), 0.0f); v71 = asuint(t.x); v72 = asuint(t.y); v73 = asuint(t.z); } // 03414
        if (ex) v57 = 0x40400000u; // 03420
        if (ex) v59 = asuint(saturate(mul_legacy(asfloat(v59), asfloat(v74)))); // 03428
        if (ex) v57 = asuint(fadd(fmul(-2.0f, asfloat(v7)), asfloat(v57))); // 03430
        if (ex) v59 = asuint(vmax(0.03125f, asfloat(v59))); // 03434
        if (ex) v59 = asuint(mul_legacy(asfloat(v59), asfloat(v59))); // 0343c
        if (ex) v74 = asuint(vmin(0.015625f, asfloat(v59))); // 03440
        if (ex) v75 = asuint(vmin(0.07233794f, asfloat(v59))); // 03448
        if (ex) v76 = asuint(vmin(0.19849536f, asfloat(v59))); // 03450
        if (ex) v77 = asuint(vmin(0.42187497f, asfloat(v59))); // 03458
        if (ex) v74 = asuint(saturate(fadd(-0.0009765625f, asfloat(v74)))); // 03460
        if (ex) v75 = asuint(saturate(fadd(-0.015625f, asfloat(v75)))); // 0346c
        if (ex) v76 = asuint(saturate(fadd(-0.07233794f, asfloat(v76)))); // 03478
        if (ex) v77 = asuint(saturate(fadd(-0.19849536f, asfloat(v77)))); // 03484
        if (ex) v64 = asuint(mul_legacy(asfloat(v74), asfloat(v64))); // 03494
        if (ex) v63 = asuint(mul_legacy(asfloat(v74), asfloat(v63))); // 03498
        if (ex) v62 = asuint(mul_legacy(asfloat(v74), asfloat(v62))); // 0349c
        if (ex) v64 = m20 ? v64 : v74; // 034a0
        if (ex) v63 = m20 ? v63 : v74; // 034a8
        if (ex) v62 = m20 ? v62 : v74; // 034b0
        if (ex) v65 = asuint(mul_legacy(asfloat(v75), asfloat(v65))); // 034bc
        if (ex) v66 = asuint(mul_legacy(asfloat(v75), asfloat(v66))); // 034c0
        if (ex) v67 = asuint(mul_legacy(asfloat(v75), asfloat(v67))); // 034c4
        if (ex) v64 = asuint(fmad(0.0009765625f, asfloat(v58), asfloat(v64))); // 034c8
        if (ex) v74 = asuint(vmin(0.77025473f, asfloat(v59))); // 034d0
        if (ex) v63 = asuint(fmad(0.0009765625f, asfloat(v60), asfloat(v63))); // 034d8
        if (ex) v66 = m18 ? v66 : v75; // 034e0
        if (ex) v67 = m18 ? v67 : v75; // 034e8
        if (ex) v65 = m18 ? v65 : v75; // 034f0
        if (ex) v62 = asuint(fmad(0.0009765625f, asfloat(v61), asfloat(v62))); // 034f8
        if (ex) v68 = asuint(mul_legacy(asfloat(v76), asfloat(v68))); // 03504
        if (ex) v70 = asuint(mul_legacy(asfloat(v76), asfloat(v70))); // 03508
        if (ex) v69 = asuint(mul_legacy(asfloat(v76), asfloat(v69))); // 0350c
        if (ex) v60 = asuint(saturate(fadd(-0.42187497f, asfloat(v74)))); // 03510
        if (ex) v58 = asuint(vmin(1.2714123f, asfloat(v59))); // 0351c
        if (ex) v61 = m16 ? v68 : v76; // 03524
        if (ex) v50 = asuint(mul_legacy(asfloat(v77), asfloat(v50))); // 03530
        if (ex) v51 = asuint(mul_legacy(asfloat(v77), asfloat(v51))); // 03534
        if (ex) v52 = asuint(mul_legacy(asfloat(v77), asfloat(v52))); // 03538
        if (ex) v68 = m16 ? v69 : v76; // 0353c
        if (ex) v63 = asuint(fadd(asfloat(v63), asfloat(v66))); // 03544
        if (ex) v62 = asuint(fadd(asfloat(v62), asfloat(v65))); // 03548
        if (ex) v69 = m16 ? v70 : v76; // 0354c
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v67))); // 03554
        if (ex) v58 = asuint(saturate(fadd(-0.77025473f, asfloat(v58)))); // 03558
        if (ex) v55 = asuint(mul_legacy(asfloat(v60), asfloat(v55))); // 03568
        if (ex) v54 = asuint(mul_legacy(asfloat(v60), asfloat(v54))); // 0356c
        if (ex) v53 = asuint(mul_legacy(asfloat(v60), asfloat(v53))); // 03570
        if (ex) v61 = asuint(fadd(asfloat(v62), asfloat(v61))); // 03574
        if (ex) v52 = m14 ? v52 : v77; // 03578
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v69))); // 03580
        if (ex) v51 = m14 ? v51 : v77; // 03584
        if (ex) v63 = asuint(fadd(asfloat(v63), asfloat(v68))); // 0358c
        if (ex) v50 = m14 ? v50 : v77; // 03590
        if (ex) v62 = asuint(mul_legacy(asfloat(v58), asfloat(v71))); // 0359c
        if (ex) v65 = asuint(mul_legacy(asfloat(v58), asfloat(v72))); // 035a0
        if (ex) v66 = asuint(mul_legacy(asfloat(v58), asfloat(v73))); // 035a4
        if (ex) v53 = m12 ? v53 : v60; // 035a8
        if (ex) v54 = m12 ? v54 : v60; // 035b0
        if (ex) v51 = asuint(fadd(asfloat(v63), asfloat(v51))); // 035b8
        if (ex) v55 = m12 ? v55 : v60; // 035bc
        if (ex) v60 = asuint(fadd(asfloat(v61), asfloat(v50))); // 035c4
        if (ex) v52 = asuint(fadd(asfloat(v64), asfloat(v52))); // 035c8
        if (ex) v50 = asuint(fmul(asfloat(v7), asfloat(v7))); // 035cc
        if (ex) v7 = asuint(rcp_(asfloat(v59))); // 035d0
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v54))); // 035d4
        if (ex) v61 = vcc ? v65 : v58; // 035d8
        if (ex) v59 = vcc ? v66 : v58; // 035dc
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 035e0
        if (ex) v58 = vcc ? v62 : v58; // 035e4
        if (ex) v53 = asuint(fadd(asfloat(v60), asfloat(v53))); // 035e8
        if (ex) v54 = asuint(fmul(asfloat(v47), asfloat(v56))); // 035ec
        if (ex) v55 = asuint(fadd(fmul(asfloat(v50), asfloat(v57)), fneg(asfloat(v50)))); // 035f0
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v61))); // 035f8
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v59))); // 035fc
        if (ex) v56 = asuint(fadd(asfloat(v53), asfloat(v58))); // 03600
        if (ex) v50 = asuint(fadd(fmul(asfloat(v55), asfloat(v54)), asfloat(v50))); // 03604
        if (ex) v54 = asuint(mul_legacy(asfloat(v51), asfloat(v7))); // 03608
        if (ex) v53 = asuint(mul_legacy(asfloat(v52), asfloat(v7))); // 0360c
        if (ex) v55 = asuint(mul_legacy(asfloat(v56), asfloat(v7))); // 03610
    }
    live = live || j_03614; j_03614 = false; // 03614
    if (live) {
        ex = m84; // 03614
        if (ex) v7 = 0x1u; // 03618
    }
    live = live || j_03620; j_03620 = false; // 03620
    // ---- exchange first 0: v_readfirstlane at 03620 (the test that all lanes' v50 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[0u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v50;
    GroupMemoryBarrierWithGroupSync();
    uint xf_0 = xval[(gi & ~63u) + min(xfirst[0u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s12 = xf_0; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 0) // 03620
        if (ex) v51 = v50; // 03624
        vcc = ex && (asfloat(s12) == asfloat(v50)); // 03628
        m12 = vcc != ex; scc = m12; // 0362c
    }
    // ---- exchange count 1: s_bcnt1 of s[12:13] at 03630. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m12) InterlockedAdd(xcount[1u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_1 = xcount[1u * 2u + (gi >> 6u)];
    if (live) {
        s12 = xc_1; scc = s12 != 0u; // s_bcnt1 over the console wave: exchange count 1 // 03630
        j_03d64 = j_03d64 || (!scc); live = !(!scc); // 03634
    }
    if (live) {
        if (ex) v7 = 0x1u ^ v41; // 03640
        if (ex) v41 = 0x0u; // 03644
        vcc = ex && (2.0f > asfloat(v48)); // 03648
        m10 = m10 || vcc; scc = m10; // 0364c
        vcc = ex && m52; scc = vcc; // 03650
        if (ex) v52 = m10 ? 0x1u : 0x0u; // 03654
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v7, v40, v41), 0)); v7 = asuint(t.x); } // 03660
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v96))); // 03670
        if (ex) v7 = asuint(fract_(asfloat(v7))); // 03674
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v7))); // 03678
        if (ex) v7 = asuint(fmul(3.1415927f, asfloat(v7))); // 0367c
        if (ex) v40 = asuint(fmul(0.15915494f, asfloat(v7))); // 03684
        if (ex) v40 = asuint(trunc_(asfloat(v40))); // 03688
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), 0.15915494f), fneg(asfloat(v40)))); // 0368c
        if (ex) v40 = asuint(sin_turns(asfloat(v7))); // 03694
        if (ex) v41 = asuint(cos_turns(asfloat(v7))); // 03698
        j_03718 = j_03718 || (!vcc); live = !(!vcc); // 0369c
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 036a0
        m10 = m10 != true; scc = m10; // 036a4
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 036a8
        j_03708 = j_03708 || (!ex); live = !(!ex); // 036ac
    }
    if (live) {
        s20 = 0x92u; // 036b8
        s21 = 0xc00000u; // 036bc
        s22 = 0x14000000u; // 036c4
        s23 = 0x0u; // 036c8
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v51 = asuint(t.x); v52 = asuint(t.y); } // 036d0
        if (ex) v7 = asuint(fsub(asfloat(v44), asfloat(v51))); // 036e0
        if (ex) v46 = asuint(fadd(fmul(0.5f, asfloat(v46)), asfloat(v52))); // 036e4
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 036ec
        vcc = ex && (asfloat(v44) > asfloat(v46)); // 036f0
        m10 = ex && (!(2.0f < asfloat(v7))); // 036f4
        m10 = m10 || vcc; scc = m10; // 036fc
        if (ex) v7 = m10 ? 0xffffffffu : 0x0u; // 03700
    }
    live = live || j_03708; j_03708 = false; // 03708
    if (live) {
        ex = m24; // 03708
        vcc = ex && (0xffffffffu == v7); // 0370c
        if (ex) v52 = vcc ? 0x1u : 0x0u; // 03710
    }
    live = live || j_03718; j_03718 = false; // 03718
    if (live) {
        if (ex) v7 = asuint(fadd(asfloat(s54), asfloat(s54))); // 03720
        if (ex) v46 = asuint(fadd(asfloat(v97), asfloat(v97))); // 03728
        if (ex) v51 = asuint(fadd(0.0f, asfloat(v44))); // 0372c
        if (ex) v56 = v43; // 03730
        s20 = 0x3092u; // 03734
        if (ex) v58 = asuint(fmul(asfloat(v7), asfloat(v41))); // 03738
        if (ex) v59 = asuint(fmul(asfloat(v46), asfloat(v40))); // 0373c
        if (ex) v57 = asuint(fmul(asfloat(v7), asfloat(v40))); // 03740
        if (ex) v60 = asuint(fmul(asfloat(v46), asfloat(v41))); // 03744
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v40)), asfloat(v43))); // 03748
        if (ex) v46 = asuint(fadd(fmul(asfloat(v46), asfloat(v41)), asfloat(v42))); // 03750
        if (ex) v58 = asuint(fadd(fmul(fneg(asfloat(v58)), 0.5f), asfloat(v43))); // 03758
        if (ex) v59 = asuint(fadd(fmul(0.5f, asfloat(v59)), asfloat(v42))); // 03760
        s21 = 0xc00000u; // 03768
        s22 = 0x18500000u; // 03770
        s23 = 0x0u; // 03778
        if (ex) v56 = asuint(fadd(fmul(0.25f, asfloat(v57)), asfloat(v56))); // 0377c
        if (ex) v57 = asuint(fadd(fmul(0.25f, fneg(asfloat(v60))), asfloat(v42))); // 03784
        m26 = ex; // 03790
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v7), asfloat(v46)), asfloat(v51)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 03798
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v58), asfloat(v59)), asfloat(v51)), 0.0f, 0.0f, 0.0f); v46 = asuint(t.x); } // 037a4
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v56), asfloat(v57)), asfloat(v51)), 0.0f, 0.0f, 0.0f); v51 = asuint(t.x); } // 037b0
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v46))); // 037c0
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v51))); // 037c8
        if (ex) v51 = asuint(fmul(0.33333334f, asfloat(v7))); // 037cc
        if (ex) v7 = 0x0u; // 037d4
        ex = ex && (0x0u == v52); // 037d8
        j_03d60 = j_03d60 || (!ex); live = !(!ex); // 037dc
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v51))); // 037e0
        if (ex) v46 = 0x0u; // 037e8
        m10 = m8 != true; scc = m10; // 037ec
        m10 = m10 || vcc; scc = m10; // 037f0
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 037f4
        j_03d54 = j_03d54 || (!ex); live = !(!ex); // 037f8
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v48), asfloat(v40))); // 037fc
        if (ex) v40 = asuint(fmul(asfloat(v48), asfloat(v41))); // 03800
        if (ex) v41 = v43; // 0380c
        if (ex) v56 = v42; // 03810
        if (ex) v46 = asuint(fmul(asfloat(s54), asfloat(v7))); // 03814
        if (ex) v52 = asuint(fmul(asfloat(v97), asfloat(v40))); // 03818
        if (ex) v40 = asuint(fmul(asfloat(s54), asfloat(v40))); // 0381c
        if (ex) v7 = asuint(fmul(asfloat(v97), asfloat(v7))); // 03820
        s20 = 0x92u; // 03824
        if (ex) v57 = asuint(fmul(-0.9238795f, asfloat(v46))); // 03828
        if (ex) v58 = asuint(fmul(0.9238795f, asfloat(v52))); // 03830
        if (ex) v60 = asuint(fmul(-0.9238795f, asfloat(v40))); // 03838
        if (ex) v61 = asuint(fmul(0.92387974f, asfloat(v40))); // 03840
        s21 = 0xc00000u; // 03848
        if (ex) v57 = asuint(fadd(fmul(0.38268343f, asfloat(v40)), asfloat(v57))); // 03850
        if (ex) v58 = asuint(fadd(fmul(0.38268343f, asfloat(v7)), asfloat(v58))); // 03858
        s22 = 0x14000000u; // 03860
        s23 = 0x0u; // 03864
        if (ex) v59 = v43; // 03868
        if (ex) v41 = asuint(fadd(fmul(0.081189886f, asfloat(v57)), asfloat(v41))); // 0386c
        if (ex) v56 = asuint(fadd(fmul(0.081189886f, asfloat(v58)), asfloat(v56))); // 03874
        if (ex) v57 = asuint(fmul(-0.9238795f, asfloat(v7))); // 0387c
        if (ex) v58 = v61; // 03884
        if (ex) v60 = asuint(fadd(fmul(0.38268343f, asfloat(v46)), asfloat(v60))); // 03888
        if (ex) v64 = v43; // 03890
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v56)), 0.0f); v41 = asuint(t.x); } // 03898
        if (ex) v56 = asuint(fmul(-0.38268298f, asfloat(v52))); // 038a4
        if (ex) v58 = asuint(fadd(fmul(0.38268298f, asfloat(v46)), asfloat(v58))); // 038ac
        if (ex) v59 = asuint(fadd(fmul(0.17469282f, asfloat(v60)), asfloat(v59))); // 038b4
        if (ex) v57 = asuint(fadd(fmul(-0.38268343f, asfloat(v52)), asfloat(v57))); // 038bc
        if (ex) v60 = v42; // 038c4
        if (ex) v56 = asuint(fadd(fmul(0.92387974f, asfloat(v7)), asfloat(v56))); // 038c8
        if (ex) v65 = v42; // 038d0
        if (ex) v63 = asuint(fmul(0.3826839f, asfloat(v7))); // 038d4
        if (ex) v62 = asuint(fmul(0.3826839f, asfloat(v40))); // 038dc
        if (ex) v60 = asuint(fadd(fmul(0.17469282f, asfloat(v57)), asfloat(v60))); // 038e4
        if (ex) v64 = asuint(fadd(fmul(0.28937906f, asfloat(v58)), asfloat(v64))); // 038ec
        if (ex) v65 = asuint(fadd(fmul(0.28937906f, asfloat(v56)), asfloat(v65))); // 038f4
        if (ex) v56 = asuint(fmul(-0.38268384f, asfloat(v40))); // 038fc
        if (ex) v66 = asuint(fadd(fmul(-0.9238793f, asfloat(v46)), fneg(asfloat(v62)))); // 03904
        if (ex) v67 = v43; // 03910
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v60)), 0.0f); v57 = asuint(t.x); } // 03914
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v58 = asuint(t.x); } // 03920
        if (ex) v59 = asuint(fmul(-0.38268384f, asfloat(v7))); // 0392c
        if (ex) v63 = asuint(fadd(fmul(0.9238793f, asfloat(v52)), fneg(asfloat(v63)))); // 03934
        if (ex) v68 = v42; // 03940
        if (ex) v64 = asuint(fmul(0.3826839f, asfloat(v52))); // 03944
        if (ex) v67 = asuint(fadd(fmul(0.421875f, asfloat(v66)), asfloat(v67))); // 0394c
        if (ex) v56 = asuint(fadd(fmul(0.9238794f, asfloat(v46)), asfloat(v56))); // 03954
        if (ex) v65 = v43; // 0395c
        if (ex) v68 = asuint(fadd(fmul(0.421875f, asfloat(v63)), asfloat(v68))); // 03960
        if (ex) v63 = asuint(fmul(-0.3826839f, asfloat(v46))); // 03968
        if (ex) v59 = asuint(fadd(fmul(-0.9238794f, asfloat(v52)), asfloat(v59))); // 03970
        if (ex) v66 = v42; // 03978
        if (ex) v65 = asuint(fadd(fmul(0.5700449f, asfloat(v56)), asfloat(v65))); // 0397c
        if (ex) v56 = asuint(fmul(-0.92387974f, asfloat(v7))); // 03984
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v67), asfloat(v68)), 0.0f); v60 = asuint(t.x); } // 0398c
        if (ex) v63 = asuint(fadd(fmul(0.9238793f, asfloat(v40)), asfloat(v63))); // 03998
        if (ex) v40 = v43; // 039a0
        if (ex) v66 = asuint(fadd(fmul(0.5700449f, asfloat(v59)), asfloat(v66))); // 039a4
        if (ex) v64 = asuint(fadd(fmul(0.9238793f, asfloat(v7)), asfloat(v64))); // 039ac
        if (ex) v67 = v42; // 039b4
        if (ex) v59 = asuint(fadd(fmul(-0.38268295f, asfloat(v46)), fneg(asfloat(v61)))); // 039b8
        if (ex) v61 = v43; // 039c4
        if (ex) v40 = asuint(fadd(fmul(0.7323776f, asfloat(v63)), asfloat(v40))); // 039c8
        if (ex) v56 = asuint(fadd(fmul(0.38268295f, asfloat(v52)), asfloat(v56))); // 039d0
        if (ex) v67 = asuint(fadd(fmul(0.7323776f, asfloat(v64)), asfloat(v67))); // 039d8
        if (ex) v63 = v42; // 039e0
        if (ex) v52 = asuint(fmul(-0.9238793f, asfloat(v52))); // 039e4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v64 = asuint(t.x); } // 039ec
        if (ex) v62 = asuint(fadd(fmul(0.9238793f, asfloat(v46)), asfloat(v62))); // 039f8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v40), asfloat(v67)), 0.0f); v40 = asuint(t.x); } // 03a00
        if (ex) v61 = asuint(fadd(fmul(0.90773046f, asfloat(v59)), asfloat(v61))); // 03a0c
        if (ex) v52 = asuint(fadd(fmul(0.3826839f, asfloat(v7)), asfloat(v52))); // 03a14
        if (ex) v63 = asuint(fadd(fmul(0.90773046f, asfloat(v56)), asfloat(v63))); // 03a1c
        if (ex) v43 = asuint(fadd(fmul(1.0952f, asfloat(v62)), asfloat(v43))); // 03a24
        if (ex) v42 = asuint(fadd(fmul(1.0952f, asfloat(v52)), asfloat(v42))); // 03a2c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v63)), 0.0f); v7 = asuint(t.x); } // 03a34
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 03a40
        if (ex) v43 = asuint(fadd(asfloat(v45), asfloat(v45))); // 03a4c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v47), 0.5f), 0.5f)); // 03a50
        if (ex) v43 = asuint(fmul(asfloat(v45), asfloat(v43))); // 03a58
        if (ex) v43 = asuint(fmul(asfloat(v48), asfloat(v43))); // 03a5c
        if (ex) v45 = asuint(fadd(fmul(0.081189886f, fneg(asfloat(v43))), asfloat(v44))); // 03a60
        if (ex) v46 = asuint(fadd(fmul(0.17469282f, fneg(asfloat(v43))), asfloat(v44))); // 03a6c
        if (ex) v52 = asuint(fadd(fmul(0.421875f, fneg(asfloat(v43))), asfloat(v44))); // 03a78
        if (ex) v59 = asuint(fadd(fmul(0.5700449f, fneg(asfloat(v43))), asfloat(v44))); // 03a84
        if (ex) v61 = asuint(fadd(fmul(0.7323776f, fneg(asfloat(v43))), asfloat(v44))); // 03a90
        if (ex) v62 = asuint(fadd(fmul(0.90773046f, fneg(asfloat(v43))), asfloat(v44))); // 03a9c
        m18 = ex && (asfloat(v45) > asfloat(v41)); // 03aac
        if (ex) v45 = asuint(fadd(fmul(0.28937906f, fneg(asfloat(v43))), asfloat(v44))); // 03ab4
        if (ex) v43 = asuint(fadd(fmul(1.0952f, fneg(asfloat(v43))), asfloat(v44))); // 03ac0
        vcc = ex && (asfloat(v46) > asfloat(v57)); // 03ad0
        if (ex) v46 = m18 ? 0x3f6b3724u : 0x0u; // 03ad4
        m16 = ex && (asfloat(v45) > asfloat(v58)); // 03ae4
        if (ex) v56 = vcc ? 0x3f534755u : 0x0u; // 03aec
        if (ex) v45 = asuint(fadd(0.0f, asfloat(v46))); // 03af8
        if (ex) v41 = asuint(fadd(fmul(asfloat(v41), asfloat(v46)), 0.0f)); // 03afc
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v56))); // 03b04
        if (ex) v41 = asuint(fadd(fmul(asfloat(v57), asfloat(v56)), asfloat(v41))); // 03b08
        m10 = ex && (asfloat(v52) > asfloat(v60)); // 03b10
        if (ex) v52 = m16 ? 0x3f35eb41u : 0x0u; // 03b18
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v52))); // 03b24
        if (ex) v41 = asuint(fadd(fmul(asfloat(v58), asfloat(v52)), asfloat(v41))); // 03b28
        m12 = ex && (asfloat(v59) > asfloat(v64)); // 03b30
        if (ex) v59 = m10 ? 0x3f140000u : 0x0u; // 03b38
        m14 = ex && (asfloat(v61) > asfloat(v40)); // 03b48
        if (ex) v61 = m12 ? 0x3edc2314u : 0x0u; // 03b50
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v59))); // 03b5c
        if (ex) v46 = m14 ? 0x3e8905ceu : 0x0u; // 03b60
        if (ex) v41 = asuint(fadd(fmul(asfloat(v60), asfloat(v59)), asfloat(v41))); // 03b6c
        m20 = ex && (asfloat(v62) > asfloat(v7)); // 03b74
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v61))); // 03b7c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v64), asfloat(v61)), asfloat(v41))); // 03b80
        m22 = ex && (asfloat(v43) > asfloat(v42)); // 03b88
        if (ex) v43 = m20 ? 0x3dbcf7d0u : 0x0u; // 03b90
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v46))); // 03b9c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v40), asfloat(v46)), asfloat(v41))); // 03ba0
        if (ex) v52 = m22 ? 0xbdc2f830u : 0x0u; // 03ba4
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v43))); // 03bb0
        if (ex) v41 = asuint(fadd(fmul(asfloat(v7), asfloat(v43)), asfloat(v41))); // 03bb4
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v52))); // 03bb8
        if (ex) v41 = asuint(fadd(fmul(asfloat(v42), asfloat(v52)), asfloat(v41))); // 03bbc
        if (ex) v42 = asuint(fmul(0.0009765625f, asfloat(v51))); // 03bc0
        if (ex) v40 = asuint(vmax(1e-05f, asfloat(v45))); // 03bc8
        m24 = ex && (!(0.0f == asfloat(v45))); // 03bd0
        if (ex) v42 = m8 ? 0x3a800000u : v42; // 03bd8
        if (ex) v7 = asuint(rcp_(asfloat(v40))); // 03be4
        if (ex) v40 = asuint(rcp_(asfloat(v48))); // 03be8
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v7)), asfloat(v41)), asfloat(v44))); // 03bec
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 03bf4
        if (ex) v7 = m24 ? v7 : 0x0u; // 03bf8
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v40)))); // 03c00
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 03c08
        if (ex) v40 = asuint(fmul(asfloat(v7), asfloat(v7))); // 03c10
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 03c14
        if (ex) v41 = asuint(vmin(0.0065917973f, asfloat(v40))); // 03c20
        if (ex) v43 = asuint(vmin(0.030517584f, asfloat(v40))); // 03c28
        if (ex) v44 = asuint(vmin(0.08374024f, asfloat(v40))); // 03c30
        if (ex) v45 = asuint(vmin(0.17797852f, asfloat(v40))); // 03c38
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v7))); // 03c40
        if (ex) v41 = asuint(saturate(fadd(-0.0009765625f, asfloat(v41)))); // 03c44
        if (ex) v43 = asuint(saturate(fadd(-0.0065917973f, asfloat(v43)))); // 03c50
        if (ex) v44 = asuint(saturate(fadd(-0.030517584f, asfloat(v44)))); // 03c5c
        if (ex) v45 = asuint(saturate(fadd(-0.08374024f, asfloat(v45)))); // 03c68
        if (ex) v41 = m18 ? 0x0u : v41; // 03c74
        if (ex) v43 = vcc ? 0x0u : v43; // 03c7c
        if (ex) v44 = m16 ? 0x0u : v44; // 03c84
        if (ex) v45 = m10 ? 0x0u : v45; // 03c8c
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 03c94
        if (ex) v42 = asuint(vmin(0.32495117f, asfloat(v40))); // 03c98
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v43))); // 03ca0
        if (ex) v43 = asuint(vmin(0.53637695f, asfloat(v40))); // 03ca4
        if (ex) v42 = asuint(saturate(fadd(-0.17797852f, asfloat(v42)))); // 03cac
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v44))); // 03cb8
        if (ex) v44 = asuint(vmin(0.8239746f, asfloat(v40))); // 03cbc
        if (ex) v43 = asuint(saturate(fadd(-0.32495117f, asfloat(v43)))); // 03cc4
        if (ex) v42 = m12 ? 0x0u : v42; // 03cd0
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v45))); // 03cd8
        if (ex) v44 = asuint(saturate(fadd(-0.53637695f, asfloat(v44)))); // 03cdc
        if (ex) v45 = asuint(vmin(1.1994629f, asfloat(v40))); // 03ce8
        if (ex) v43 = m14 ? 0x0u : v43; // 03cf0
        if (ex) v40 = asuint(rcp_(asfloat(v40))); // 03cf8
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v42))); // 03cfc
        if (ex) v44 = m20 ? 0x0u : v44; // 03d00
        if (ex) v42 = asuint(saturate(fadd(-0.8239746f, asfloat(v45)))); // 03d08
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v43))); // 03d14
        if (ex) v42 = m22 ? 0x0u : v42; // 03d18
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v44))); // 03d20
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v42))); // 03d24
        if (ex) v40 = asuint(fmul(asfloat(v41), asfloat(v40))); // 03d28
        if (ex) v41 = asuint(fmul(asfloat(v51), asfloat(v40))); // 03d2c
        if (ex) v40 = m8 ? v41 : v40; // 03d30
        if (ex) v41 = 0x40400000u; // 03d38
        if (ex) v46 = asuint(fmul(asfloat(v40), asfloat(v40))); // 03d40
        if (ex) v41 = asuint(fadd(fmul(-2.0f, asfloat(v40)), asfloat(v41))); // 03d44
        if (ex) v40 = asuint(fadd(fmul(asfloat(v46), asfloat(v41)), fneg(asfloat(v46)))); // 03d48
        if (ex) v46 = asuint(fadd(fmul(asfloat(v7), asfloat(v40)), asfloat(v46))); // 03d50
    }
    live = live || j_03d54; j_03d54 = false; // 03d54
    if (live) {
        ex = m28; // 03d54
        if (ex) v7 = 0x1u; // 03d58
        if (ex) v51 = v46; // 03d5c
    }
    live = live || j_03d60; j_03d60 = false; // 03d60
    if (live) {
        ex = m26; // 03d60
    }
    live = live || j_03d64; j_03d64 = false; // 03d64
    if (live) {
        if (ex) v40 = 0x0u; // 03d64
        if (ex) v45 = 0x3f800000u; // 03d68
        vcc = ex && m70; scc = vcc; // 03d6c
        j_03dc4 = j_03dc4 || (!vcc); live = !(!vcc); // 03d70
    }
    if (live) {
        if (ex) v8 = asuint(vmin(vmin(asfloat(v8), asfloat(v22)), asfloat(v36))); // 03d74
        if (ex) v22 = uint(int(asfloat(s69))); // 03d7c
        if (ex) v8 = asuint(vmin(1.0f, asfloat(v8))); // 03d80
        s8 = v22; // v_readfirstlane: this lane (made from scalars) // 03d84
        if (ex) v22 = asuint(vmin(asfloat(v8), asfloat(v37))); // 03d88
        scc = s8 == 0x3u; // 03d8c
        m8 = scc ? ex : false; // 03d90
        if (ex) v8 = m8 ? v8 : v22; // 03d94
        s8 = 0x41855556u; // 03d9c
        if (ex) v8 = asuint(fadd(fmul(asfloat(v8), asfloat(s8)), -7.0f)); // 03da4
        if (ex) v22 = asuint(saturate(vmax(asfloat(v8), asfloat(v8)))); // 03db0
        if (ex) v45 = asuint(saturate(fadd(asfloat(v8), 1.0f))); // 03db8
        if (ex) v40 = asuint(fmul(asfloat(v22), asfloat(v22))); // 03dc0
    }
    live = live || j_03dc4; j_03dc4 = false; // 03dc4
    if (live) {
        if (ex) v22 = asuint(saturate(fadd(asfloat(v50), asfloat(v40)))); // 03dc4
        if (ex) v41 = asuint(saturate(fadd(asfloat(v40), 1.0f))); // 03dcc
        if (ex) v42 = asuint(saturate(fadd(asfloat(v51), asfloat(v40)))); // 03dd4
        if (ex) v8 = asuint(saturate(fadd(asfloat(v40), asfloat(v55)))); // 03ddc
        if (ex) v37 = asuint(saturate(fadd(asfloat(v40), asfloat(v54)))); // 03de4
        if (ex) v36 = asuint(saturate(fadd(asfloat(v40), asfloat(v53)))); // 03dec
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v41))); // 03df4
        if (ex) v40 = asuint(fmul(asfloat(v41), asfloat(v42))); // 03df8
    }
    live = live || j_03e00; j_03e00 = false; // 03e00
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 03e00
        j_03e54 = j_03e54 || (!ex); live = !(!ex); // 03e04
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 03e14
        if (ex) v41 = asuint(fmul(asfloat(s9), asfloat(v25))); // 03e20
        if (ex) v41 = asuint(fadd(fmul(asfloat(s8), asfloat(v23)), asfloat(v41))); // 03e24
        if (ex) v41 = asuint(fadd(fmul(asfloat(s10), asfloat(v24)), asfloat(v41))); // 03e28
        if (ex) v41 = asuint(saturate(fmul(5.0f, asfloat(v41)))); // 03e2c
        if (ex) v42 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 03e38
        if (ex) v42 = asuint(fmul(asfloat(v41), asfloat(v42))); // 03e40
        if (ex) v41 = asuint(saturate(fadd(fmul(fneg(asfloat(v41)), asfloat(v42)), 1.0f))); // 03e44
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v41))); // 03e4c
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v41))); // 03e50
    }
    live = live || j_03e54; j_03e54 = false; // 03e54
    if (live) {
        ex = m2; // 03e54
        vcc = ex && (0.0001f < asfloat(v22)); // 03e58
        m2 = ex && (0.0001f < asfloat(v40)); // 03e60
        if (ex) v41 = asuint(fmul(asfloat(v11), asfloat(v22))); // 03e6c
        if (ex) v42 = asuint(fmul(asfloat(v11), asfloat(v40))); // 03e70
        vcc = vcc || m2; scc = vcc; // 03e74
        if (ex) v11 = vcc ? v41 : v22; // 03e78
        if (ex) v22 = vcc ? v42 : v40; // 03e7c
        vcc = ex && (0.0001f < asfloat(v11)); // 03e80
        m2 = ex && (0.0001f < asfloat(v22)); // 03e88
        m2 = vcc || m2; scc = m2; // 03e94
        { bool t = m2; m28 = ex; ex = ex && t; scc = ex; } // 03e98
        j_05e70 = j_05e70 || (!ex); live = !(!ex); // 03e9c
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v45))); // 03ea0
        vcc = ex && !m56; scc = vcc; // 03ea4
        j_04290 = j_04290 || (!vcc); live = !(!vcc); // 03ea8
    }
    if (live) {
        if (ex) v41 = m66 ? 0x0u : v40; // 03eac
        scc = s51 == 0x0u; // 03eb4
        j_04254 = j_04254 || (!scc); live = !(!scc); // 03eb8
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 03ec8
        if (ex) v42 = s3 + v5; // 03ed4
        if (ex) v43 = s2 + v34; // 03ed8
        m2 = ex; // 03edc
        if (ex) v42 = asuint(float(v42)); // 03ee0
        if (ex) v43 = asuint(float(v43)); // 03ee4
        if (ex) v42 = asuint(fmul(0.33333334f, asfloat(v42))); // 03ee8
        if (ex) v43 = asuint(fmul(0.33333334f, asfloat(v43))); // 03ef0
        if (ex) v44 = asuint(fract_(asfloat(v42))); // 03ef8
        vcc = ex && (asfloat(v42) >= fneg(asfloat(v42))); // 03efc
        if (ex) v42 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 03f04
        if (ex) v44 = asuint(fract_(asfloat(v43))); // 03f0c
        vcc = ex && (asfloat(v43) >= fneg(asfloat(v43))); // 03f10
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 03f18
        if (ex) v43 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 03f20
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 03f28
        if (ex) v42 = asuint(fadd(fmul(3.0f, asfloat(v43)), asfloat(v42))); // 03f30
        if (ex) v42 = uint(int(asfloat(v42))); // 03f38
        if (ex) v42 = s88 + v42; // 03f3c
        if (ex) v43 = mul_hi_u32(0x38e38e39u, v42); // 03f40
        if (ex) v43 = v43 >> (0x1u & 31u); // 03f4c
        if (ex) v43 = (v43 << (0x3u & 31u)) + v43; // 03f50
        if (ex) v43 = v42 - v43; // 03f58
        if (ex) v42 = 0x3f666666u; // 03f5c
        ex = ex && (0x0u != v43); // 03f64
        if (ex) v42 = (v43 << (0x2u & 31u)) + 0x1cu; // 03f68
        if (ex) v42 = 0x1cu & v42; // 03f70
        if (ex) v42 = bfe_u32(0x18476352u, v42, 0x4u); // 03f74
        if (ex) v42 = asuint(float(v42 & 0xffu)); // 03f80
        if (ex) v42 = asuint(fmul(0.1f, asfloat(v42))); // 03f84
        ex = m2; // 03f8c
        if (ex) v42 = asuint(fmul(3.1415927f, asfloat(v42))); // 03f90
        if (ex) v44 = asuint(float(v5)); // 03f98
        if (ex) v51 = v5 >> (0x1u & 31u); // 03fac
        if (ex) v43 = asuint(fmul(0.15915494f, asfloat(v42))); // 03fb0
        if (ex) v46 = v44; // 03fb4
        if (ex) v48 = v44; // 03fb8
        if (ex) v43 = asuint(trunc_(asfloat(v43))); // 03fbc
        if (ex) v42 = asuint(fadd(fmul(asfloat(v42), 0.15915494f), fneg(asfloat(v43)))); // 03fc0
        if (ex) v43 = asuint(float(v34)); // 03fc8
        if (ex) v34 = v34 >> (0x1u & 31u); // 03fcc
        if (ex) v45 = asuint(cos_turns(asfloat(v42))); // 03fd0
        if (ex) v47 = v43; // 03fd4
        if (ex) v42 = asuint(sin_turns(asfloat(v42))); // 03fd8
        if (ex) v46 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v46))); // 03fdc
        if (ex) v49 = asuint(fadd(fmul(1.05f, fneg(asfloat(v45))), asfloat(v43))); // 03fe4
        if (ex) v43 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v43))); // 03ff0
        if (ex) v47 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v47))); // 03ff8
        if (ex) v48 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v48))); // 04000
        if (ex) v46 = uint(asfloat(v46)); // 04008
        if (ex) v42 = asuint(fadd(fmul(1.05f, fneg(asfloat(v42))), asfloat(v44))); // 0400c
        if (ex) v44 = uint(asfloat(v49)); // 04018
        if (ex) v47 = uint(asfloat(v47)); // 0401c
        if (ex) v45 = uint(asfloat(v48)); // 04020
        if (ex) v46 = v46 >> (0x1u & 31u); // 04024
        if (ex) v43 = uint(asfloat(v43)); // 04028
        if (ex) v42 = uint(asfloat(v42)); // 0402c
        if (ex) v47 = v47 >> (0x1u & 31u); // 04030
        if (ex) v45 = v45 >> (0x1u & 31u); // 04034
        if (ex) v44 = v44 >> (0x1u & 31u); // 04038
        if (ex) v43 = v43 >> (0x1u & 31u); // 0403c
        if (ex) v42 = v42 >> (0x1u & 31u); // 04040
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v47, v46), 0)); v48 = asuint(t.x); } // 04048
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v45), 0)); v49 = asuint(t.x); } // 04054
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v43, v42), 0)); v50 = asuint(t.x); } // 04060
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v47, v46), 0)); v46 = asuint(t.x); } // 0406c
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v42), 0)); v47 = asuint(t.x); } // 04078
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v45), 0)); v45 = asuint(t.x); } // 04084
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v43, v42), 0)); v43 = asuint(t.x); } // 04090
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v42), 0)); v42 = asuint(t.x); } // 0409c
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v51), 0)); v34 = asuint(t.x); } // 040a8
        if (ex) v44 = asuint(rcp_(abs(asfloat(v48)))); // 040b8
        if (ex) v48 = asuint(rcp_(abs(asfloat(v49)))); // 040c4
        if (ex) v51 = bfe_u32(v45, 0xdu, 0x1u); // 040d0
        if (ex) v45 = asuint(float(v45 & 0xffu)); // 040d8
        if (ex) v53 = bfe_u32(v43, 0xdu, 0x1u); // 040e0
        if (ex) v44 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 040e8
        if (ex) v49 = asuint(rcp_(abs(asfloat(v50)))); // 040f0
        if (ex) v51 = asuint(float(v51 & 0xffu)); // 040f8
        if (ex) v43 = asuint(float(v43 & 0xffu)); // 040fc
        if (ex) v45 = asuint(fmul(0.003921569f, asfloat(v45))); // 04100
        m2 = ex && (0.075f > abs(asfloat(v44))); // 04108
        if (ex) v44 = asuint(rcp_(abs(asfloat(v47)))); // 04114
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v48)), 1.0f)); // 0411c
        if (ex) v47 = asuint(float(v46 & 0xffu)); // 04124
        if (ex) v46 = bfe_u32(v46, 0xdu, 0x1u); // 04128
        if (ex) v50 = m2 ? 0x3f800000u : 0x0u; // 04130
        m2 = ex && (0.075f > abs(asfloat(v48))); // 04138
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v49)), 1.0f)); // 04144
        if (ex) v47 = asuint(fmul(0.003921569f, asfloat(v47))); // 0414c
        if (ex) v52 = asuint(fadd(0.0f, asfloat(v50))); // 04154
        if (ex) v39 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 04158
        if (ex) v49 = m2 ? 0x3f800000u : 0x0u; // 04160
        m2 = ex && (0.075f > abs(asfloat(v48))); // 04168
        if (ex) v46 = asuint(float(v46 & 0xffu)); // 04174
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v47))); // 04178
        if (ex) v48 = asuint(fadd(asfloat(v52), asfloat(v49))); // 0417c
        if (ex) v44 = m2 ? 0x3f800000u : 0x0u; // 04180
        m2 = ex && (0.075f > abs(asfloat(v39))); // 04188
        if (ex) v52 = bfe_u32(v42, 0xdu, 0x1u); // 04198
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 041a0
        if (ex) v51 = asuint(float(v53 & 0xffu)); // 041a4
        if (ex) v39 = asuint(float(v42 & 0xffu)); // 041a8
        if (ex) v42 = asuint(fmul(0.003921569f, asfloat(v43))); // 041ac
        if (ex) v43 = asuint(fmul(asfloat(v45), asfloat(v45))); // 041b4
        if (ex) v45 = asuint(fadd(fmul(asfloat(v50), asfloat(v47)), 0.0f)); // 041b8
        if (ex) v47 = m2 ? 0x3f800000u : 0x0u; // 041c0
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v44))); // 041c8
        if (ex) v50 = v34 >> (0xdu & 31u); // 041d0
        if (ex) v52 = asuint(float(v52 & 0xffu)); // 041d4
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 041d8
        if (ex) v34 = asuint(float(v34 & 0xffu)); // 041dc
        if (ex) v39 = asuint(fmul(0.003921569f, asfloat(v39))); // 041e0
        if (ex) v45 = asuint(fadd(fmul(asfloat(v49), asfloat(v43)), asfloat(v45))); // 041e8
        if (ex) v42 = asuint(fmul(asfloat(v42), asfloat(v42))); // 041ec
        if (ex) v43 = asuint(fadd(asfloat(v48), asfloat(v47))); // 041f0
        if (ex) v48 = 0x1u & v50; // 041f4
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v52))); // 041f8
        if (ex) v34 = asuint(fmul(0.003921569f, asfloat(v34))); // 041fc
        if (ex) v45 = asuint(fadd(fmul(asfloat(v44), asfloat(v42)), asfloat(v45))); // 04204
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v39))); // 04208
        if (ex) v42 = asuint(rcp_(asfloat(v43))); // 0420c
        vcc = ex && (0x1u == v48); // 04210
        m2 = ex && (0.0f < asfloat(v46)); // 04214
        if (ex) v34 = asuint(fmul(asfloat(v34), asfloat(v34))); // 0421c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v47), asfloat(v39)), asfloat(v45))); // 04220
        vcc = vcc || m2; scc = vcc; // 04224
        m2 = ex && (0.0f == asfloat(v43)); // 04228
        if (ex) v34 = vcc ? 0x0u : v34; // 04230
        if (ex) v39 = asuint(fmul(asfloat(v42), asfloat(v45))); // 04238
        if (ex) v34 = m2 ? v34 : v39; // 0423c
        if (ex) v39 = asuint(saturate(fadd(asfloat(v41), asfloat(v34)))); // 04244
        if (ex) v41 = vcc ? v34 : v39; // 0424c
        j_04288 = j_04288 || (true); live = !(true); // 04250
    }
    live = live || j_04254; j_04254 = false; // 04254
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v5), 0)); v34 = asuint(t.x); } // 04260
        if (ex) v34 = asuint(float(v34 & 0xffu)); // 04270
        if (ex) v34 = asuint(fmul(0.003921569f, asfloat(v34))); // 04274
        if (ex) v41 = asuint(saturate(fadd(fmul(asfloat(v34), asfloat(v34)), asfloat(v41)))); // 0427c
    }
    live = live || j_04288; j_04288 = false; // 04288
    if (live) {
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v41))); // 04288
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v41))); // 0428c
    }
    live = live || j_04290; j_04290 = false; // 04290
    if (live) {
        vcc = ex && (0.0001f < asfloat(v11)); // 04290
        m2 = ex && (0.0001f < asfloat(v22)); // 04298
        m2 = vcc || m2; scc = m2; // 042a4
        { bool t = m2; m30 = ex; ex = ex && t; scc = ex; } // 042a8
        j_05e70 = j_05e70 || (!ex); live = !(!ex); // 042ac
    }
    if (live) {
        if (ex) v34 = v30 >> (0x3u & 31u); // 042c0
        if (ex) v39 = asuint(saturate(fadd(asfloat(v40), asfloat(v40)))); // 042c4
        if (ex) v41 = 0x3u & v30; // 042cc
        if (ex) v42 = asuint(fmul(asfloat(v9), asfloat(v23))); // 042d0
        if (ex) v34 = 0x1u & v34; // 042d4
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v39))); // 042d8
        vcc = ex && (0x1u == v41); // 042dc
        if (ex) v39 = asuint(fmul(asfloat(v9), asfloat(v24))); // 042e0
        m2 = ex && (0.0f == asfloat(v40)); // 042e4
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 042f0
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 042f8
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 04300
        m8 = ex && (0x1u == v34); // 0430c
        if (ex) v34 = asuint(fmul(asfloat(v9), asfloat(v25))); // 04314
        m10 = vcc || m8; scc = m10; // 04318
        vcc = m10 && m2; scc = vcc; // 0431c
        if (ex) v28 = asuint(fadd(fmul(asfloat(s19), asfloat(v42)), asfloat(v28))); // 04324
        if (ex) v29 = asuint(fadd(fmul(asfloat(s19), asfloat(v34)), asfloat(v29))); // 04328
        if (ex) v27 = asuint(fadd(fmul(asfloat(s19), asfloat(v39)), asfloat(v27))); // 0432c
        scc = s20 != 0x0u; // 04330
        m32 = scc ? ex : false; // 04334
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 04338
        j_0435c = j_0435c || (!ex); live = !(!ex); // 0433c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 0434c
        if (ex) v34 = s15; // 04358
    }
    live = live || j_0435c; j_0435c = false; // 0435c
    if (live) {
        ex = m10 && !ex; scc = ex; // 0435c
        j_04384 = j_04384 || (!ex); live = !(!ex); // 04360
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 04370
        if (ex) v34 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(s17))); // 0437c
    }
    live = live || j_04384; j_04384 = false; // 04384
    if (live) {
        ex = m10; // 04384
        if (ex) v41 = s16; // 04388
        if (ex) v42 = s18; // 0438c
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 04390
        j_043b4 = j_043b4 || (!ex); live = !(!ex); // 04394
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 043a4
        if (ex) v42 = s15; // 043b0
    }
    live = live || j_043b4; j_043b4 = false; // 043b4
    if (live) {
        ex = m10 && !ex; scc = ex; // 043b4
        j_043d8 = j_043d8 || (!ex); live = !(!ex); // 043b8
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 043c8
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v42))); // 043d4
    }
    live = live || j_043d8; j_043d8 = false; // 043d8
    if (live) {
        ex = m10; // 043d8
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 043e8
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 043f0
        j_04400 = j_04400 || (!ex); live = !(!ex); // 043f4
    }
    if (live) {
        if (ex) v39 = s18; // 043fc
    }
    live = live || j_04400; j_04400 = false; // 04400
    if (live) {
        ex = m10 && !ex; scc = ex; // 04400
        j_04414 = j_04414 || (!ex); live = !(!ex); // 04404
    }
    if (live) {
        if (ex) v39 = asuint(fadd(fmul(asfloat(v40), asfloat(s17)), asfloat(s16))); // 0440c
    }
    live = live || j_04414; j_04414 = false; // 04414
    if (live) {
        ex = m10; // 04414
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 04418
        j_04440 = j_04440 || (!ex); live = !(!ex); // 0441c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 04430
        if (ex) v43 = s15; // 0443c
    }
    live = live || j_04440; j_04440 = false; // 04440
    if (live) {
        ex = m10 && !ex; scc = ex; // 04440
        j_0446c = j_0446c || (!ex); live = !(!ex); // 04444
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 04458
        if (ex) v43 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v41))); // 04464
    }
    live = live || j_0446c; j_0446c = false; // 0446c
    if (live) {
        ex = m10; // 0446c
        m10 = m2 != true; scc = m10; // 04470
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 04474
        j_044dc = j_044dc || (!ex); live = !(!ex); // 04478
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 04488
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 04490
        if (ex) v41 = asuint(fsub(asfloat(s17), asfloat(s16))); // 0449c
        if (ex) v44 = asuint(fsub(asfloat(v9), asfloat(s16))); // 044a4
        if (ex) v45 = asuint(fsub(asfloat(s18), asfloat(v39))); // 044a8
        if (ex) v46 = asuint(fsub(asfloat(s19), asfloat(v43))); // 044ac
        if (ex) v47 = asuint(fsub(asfloat(s15), asfloat(v42))); // 044b0
        if (ex) v41 = asuint(rcp_(asfloat(v41))); // 044b4
        if (ex) v41 = asuint(saturate(fmul(asfloat(v44), asfloat(v41)))); // 044b8
        if (ex) v44 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 044c0
        if (ex) v44 = asuint(fmul(asfloat(v41), asfloat(v44))); // 044c8
        if (ex) v41 = asuint(fmul(asfloat(v41), asfloat(v44))); // 044cc
        if (ex) v39 = asuint(fadd(fmul(asfloat(v45), asfloat(v41)), asfloat(v39))); // 044d0
        if (ex) v43 = asuint(fadd(fmul(asfloat(v41), asfloat(v46)), asfloat(v43))); // 044d4
        if (ex) v42 = asuint(fadd(fmul(asfloat(v41), asfloat(v47)), asfloat(v42))); // 044d8
    }
    live = live || j_044dc; j_044dc = false; // 044dc
    if (live) {
        ex = m10; // 044dc
        if (ex) v41 = 0x3f666666u; // 044e0
        m8 = m8 != true; scc = m8; // 044e8
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 044f0
        j_04514 = j_04514 || (!ex); live = !(!ex); // 044f4
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 04504
        if (ex) v41 = s8; // 04510
    }
    live = live || j_04514; j_04514 = false; // 04514
    if (live) {
        ex = m16; // 04514
        if (ex) v30 = v30 >> (0x6u & 31u); // 04518
        if (ex) v30 = 0x1u & v30; // 0451c
        m8 = ex && (0x1u == v30); // 04520
        m8 = m8 || vcc; scc = m8; // 04528
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0452c
        j_0456c = j_0456c || (!ex); live = !(!ex); // 04530
    }
    if (live) {
        if (ex) v30 = asuint(fmul(asfloat(v31), asfloat(v25))); // 04534
        if (ex) v44 = 0x3ba3d70au; // 04538
        if (ex) v30 = asuint(fadd(fmul(asfloat(v33), asfloat(v23)), asfloat(v30))); // 04540
        if (ex) v44 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v44))); // 04544
        if (ex) v30 = asuint(fadd(fmul(asfloat(v32), asfloat(v24)), asfloat(v30))); // 0454c
        if (ex) v30 = asuint(fmul(asfloat(v30), asfloat(v30))); // 04550
        if (ex) v30 = asuint(saturate(fadd(fmul(fneg(asfloat(v30)), asfloat(v30)), 1.0f))); // 04554
        if (ex) v30 = asuint(fmul(asfloat(v44), asfloat(v30))); // 0455c
        if (ex) v28 = asuint(fadd(fmul(asfloat(v33), asfloat(v30)), asfloat(v28))); // 04560
        if (ex) v29 = asuint(fadd(fmul(asfloat(v31), asfloat(v30)), asfloat(v29))); // 04564
        if (ex) v27 = asuint(fadd(fmul(asfloat(v32), asfloat(v30)), asfloat(v27))); // 04568
    }
    live = live || j_0456c; j_0456c = false; // 0456c
    if (live) {
        ex = m16 && !ex; scc = ex; // 0456c
        j_045d0 = j_045d0 || (!ex); live = !(!ex); // 04570
    }
    if (live) {
        if (ex) v26 = 0xc20u & v26; // 04574
        m10 = ex && (0x5u != v35); // 0457c
        m8 = ex && (0x0u == v26); // 04584
        m0 = m0 && m8; scc = m0; // 0458c
        m0 = m0 && m10; scc = m0; // 04590
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 04594
        if (ex) v26 = asuint(fmul(asfloat(v31), asfloat(v25))); // 04598
        if (ex) v30 = 0x3ba3d70au; // 0459c
        if (ex) v26 = asuint(fadd(fmul(asfloat(v33), asfloat(v23)), asfloat(v26))); // 045a4
        if (ex) v30 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v30))); // 045a8
        if (ex) v26 = asuint(fadd(fmul(asfloat(v32), asfloat(v24)), asfloat(v26))); // 045b0
        if (ex) v26 = asuint(fmul(asfloat(v26), asfloat(v26))); // 045b4
        if (ex) v26 = asuint(saturate(fadd(fmul(fneg(asfloat(v26)), asfloat(v26)), 1.0f))); // 045b8
        if (ex) v26 = asuint(fmul(asfloat(v30), asfloat(v26))); // 045c0
        if (ex) v28 = asuint(fadd(fmul(asfloat(v33), asfloat(v26)), asfloat(v28))); // 045c4
        if (ex) v29 = asuint(fadd(fmul(asfloat(v31), asfloat(v26)), asfloat(v29))); // 045c8
        if (ex) v27 = asuint(fadd(fmul(asfloat(v32), asfloat(v26)), asfloat(v27))); // 045cc
    }
    live = live || j_045d0; j_045d0 = false; // 045d0
    if (live) {
        ex = m16; // 045d0
        if (ex) v26 = 0x3ecccccdu; // 045dc
        if (ex) v26 = vcc ? v26 : 0x40200000u; // 045e4
        if (ex) v26 = asuint(vmax(asfloat(v9), asfloat(v26))); // 045ec
        if (ex) v30 = asuint(fmul(asfloat(v43), asfloat(v26))); // 045f0
        if (ex) v26 = asuint(sqrt_(asfloat(v42))); // 045f4
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 045fc
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 04604
        j_04628 = j_04628 || (!ex); live = !(!ex); // 04608
    }
    if (live) {
        if (ex) v31 = 0x3e4ccccdu; // 0460c
        if (ex) v31 = vcc ? v31 : 0x41000000u; // 04614
        if (ex) v32 = asuint(vmin(asfloat(v31), asfloat(v30))); // 0461c
        if (ex) v31 = s8; // 04624
    }
    live = live || j_04628; j_04628 = false; // 04628
    if (live) {
        ex = m2 && !ex; scc = ex; // 04628
        j_0466c = j_0466c || (!ex); live = !(!ex); // 0462c
    }
    if (live) {
        if (ex) v31 = asuint(fadd(fmul(0.65f, asfloat(v40)), 1.0f)); // 04630
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 04640
        if (ex) v32 = s0; // 04648
        m0 = ex && (asfloat(v40) > asfloat(v38)); // 0464c
        if (ex) v30 = asuint(fadd(fmul(asfloat(v31), asfloat(v30)), -8.0f)); // 04654
        if (ex) v31 = m0 ? v32 : s8; // 0465c
        if (ex) v32 = asuint(fadd(fmul(asfloat(v40), asfloat(v30)), 8.0f)); // 04664
    }
    live = live || j_0466c; j_0466c = false; // 0466c
    if (live) {
        ex = m2; // 0466c
        if (ex) v33 = asuint(fmul(asfloat(s13), asfloat(v25))); // 04670
        if (ex) v25 = asuint(fmul(asfloat(s12), asfloat(v32))); // 04674
        if (ex) v30 = asuint(fmul(asfloat(s13), asfloat(v32))); // 04678
        if (ex) v32 = asuint(fmul(asfloat(s14), asfloat(v32))); // 0467c
        m8 = vcc != true; scc = m8; // 04684
        if (ex) v33 = asuint(fadd(fmul(asfloat(s12), asfloat(v23)), asfloat(v33))); // 04688
        if (ex) v23 = 0xfffffffdu + v35; // 0468c
        if (ex) v33 = asuint(fadd(fmul(asfloat(s14), asfloat(v24)), asfloat(v33))); // 04690
        m0 = ex && (0x1u < v23); // 04694
        if (ex) v24 = 0x3c4ccccdu; // 0469c
        m2 = ex && (-0.0f > asfloat(v33)); // 046a4
        m0 = m0 && m8; scc = m0; // 046b0
        if (ex) v23 = m2 ? 0x3f800000u : 0x0u; // 046b4
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 046bc
        j_046e0 = j_046e0 || (!ex); live = !(!ex); // 046c0
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 046d0
        if (ex) v24 = s0; // 046dc
    }
    live = live || j_046e0; j_046e0 = false; // 046e0
    if (live) {
        ex = m8; // 046e0
        if (ex) v33 = 0x3f933333u; // 046fc
        if (ex) v40 = asuint(fsub(asfloat(v28), asfloat(v25))); // 04704
        if (ex) v35 = 0x40c00000u; // 04708
        if (ex) v30 = asuint(fsub(asfloat(v29), asfloat(v30))); // 04710
        if (ex) v32 = asuint(fsub(asfloat(v27), asfloat(v32))); // 04714
        if (ex) v25 = vcc ? v33 : 0x3fa00000u; // 04718
        if (ex) v45 = m32 ? 0x40000000u : 0x3f800000u; // 04720
        if (ex) v33 = vcc ? v35 : 0x42000000u; // 04728
        if (ex) v44 = v31 >> (0x2u & 31u); // 04730
        if (ex) v46 = v31 >> (0x9u & 31u); // 04734
        if (ex) v46 = 0x1u & v46; // 04738
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04740
        { uint2 w = cbv_at(e_1_100, 360u); s34 = view_dword(w, 0u); s35 = view_dword(w, 1u); } // 04748
        { uint2 w = cbv_at(e_1_100, 376u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); } // 04750
        if (ex) v35 = asuint(fmul(asfloat(s9), asfloat(v40))); // 0475c
        if (ex) v42 = asuint(fmul(asfloat(s11), asfloat(v40))); // 04760
        if (ex) v43 = asuint(fmul(asfloat(s8), asfloat(v40))); // 04764
        if (ex) v50 = asuint(fmul(asfloat(s35), asfloat(v28))); // 04768
        if (ex) v28 = asuint(fmul(asfloat(s34), asfloat(v28))); // 0476c
        if (ex) v35 = asuint(fadd(fmul(asfloat(s13), asfloat(v30)), asfloat(v35))); // 04770
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v30)), asfloat(v42))); // 04774
        if (ex) v43 = asuint(fadd(fmul(asfloat(s12), asfloat(v30)), asfloat(v43))); // 04778
        { uint2 w = cbv_at(e_1_100, 392u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 0477c
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); } // 04784
        if (ex) v35 = asuint(fadd(fmul(asfloat(s17), asfloat(v32)), asfloat(v35))); // 0478c
        if (ex) v42 = asuint(fadd(fmul(asfloat(s19), asfloat(v32)), asfloat(v42))); // 04790
        if (ex) v43 = asuint(fadd(fmul(asfloat(s16), asfloat(v32)), asfloat(v43))); // 04794
        { uint2 w = cbv_at(e_1_100, 408u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 04798
        if (ex) v50 = asuint(fadd(fmul(asfloat(s33), asfloat(v29)), asfloat(v50))); // 047a0
        if (ex) v35 = asuint(fadd(asfloat(s21), asfloat(v35))); // 047a4
        if (ex) v42 = asuint(fadd(asfloat(s23), asfloat(v42))); // 047a8
        if (ex) v28 = asuint(fadd(fmul(asfloat(s32), asfloat(v29)), asfloat(v28))); // 047ac
        if (ex) v47 = asuint(fmul(-0.5f, asfloat(v35))); // 047b0
        if (ex) v48 = asuint(rcp_(asfloat(v42))); // 047b4
        if (ex) v49 = asuint(fmul(0.5f, asfloat(v42))); // 047b8
        if (ex) v47 = asuint(fadd(fmul(0.5f, asfloat(v42)), asfloat(v47))); // 047bc
        if (ex) v35 = asuint(rcp_(asfloat(v33))); // 047c0
        if (ex) v33 = asuint(fadd(asfloat(s20), asfloat(v43))); // 047c4
        if (ex) v50 = asuint(fadd(fmul(asfloat(s9), asfloat(v27)), asfloat(v50))); // 047cc
        if (ex) v28 = asuint(fadd(fmul(asfloat(s8), asfloat(v27)), asfloat(v28))); // 047d0
        if (ex) v49 = asuint(fadd(fmul(0.5f, asfloat(v33)), asfloat(v49))); // 047d4
        if (ex) v33 = asuint(fadd(fmul(asfloat(v47), asfloat(v48)), fneg(asfloat(v4)))); // 047d8
        if (ex) v29 = asuint(fadd(asfloat(s1), asfloat(v50))); // 047e0
        if (ex) v28 = asuint(fadd(asfloat(s0), asfloat(v28))); // 047e4
        m0 = ex; // 047e8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v49), asfloat(v48)), fneg(asfloat(v10)))); // 047ec
        if (ex) v42 = asuint(fmul(asfloat(v33), asfloat(v35))); // 047f4
        if (ex) v33 = asuint(fmul(asfloat(s10), asfloat(v40))); // 047f8
        if (ex) v27 = asuint(rcp_(asfloat(v29))); // 047fc
        if (ex) v29 = 0x1u & v44; // 04800
        if (ex) v43 = asuint(fmul(asfloat(v43), asfloat(v35))); // 04804
        if (ex) v40 = asuint(fmul(asfloat(s13), asfloat(v42))); // 04808
        if (ex) v33 = asuint(fadd(fmul(asfloat(s14), asfloat(v30)), asfloat(v33))); // 0480c
        vcc = ex && (0x1u == v29); // 04810
        if (ex) v30 = asuint(fmul(asfloat(s12), asfloat(v43))); // 04814
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v40))); // 04818
        if (ex) v33 = asuint(fadd(fmul(asfloat(s18), asfloat(v32)), asfloat(v33))); // 0481c
        if (ex) v32 = asuint(fmul(asfloat(v49), asfloat(v48))); // 04820
        if (ex) v49 = asuint(fmul(asfloat(v45), asfloat(v42))); // 04824
        if (ex) v40 = asuint(fadd(fmul(asfloat(v30), asfloat(v30)), asfloat(v40))); // 04828
        if (ex) v44 = asuint(fadd(asfloat(s22), asfloat(v33))); // 0482c
        if (ex) v33 = asuint(fmul(asfloat(v47), asfloat(v48))); // 04830
        if (ex) v30 = asuint(sqrt_(asfloat(v40))); // 04834
        if (ex) v40 = asuint(fmul(asfloat(v28), asfloat(v27))); // 04838
        if (ex) v28 = vcc ? v39 : v34; // 0483c
        if (ex) v27 = 0x3f800000u; // 04840
        if (ex) v29 = asuint(fadd(fmul(asfloat(v44), asfloat(v48)), fneg(asfloat(v40)))); // 04844
        if (ex) v44 = asuint(fmul(asfloat(v44), asfloat(v48))); // 0484c
        if (ex) v30 = asuint(rcp_(asfloat(v30))); // 04850
        if (ex) v39 = asuint(fmul(asfloat(v29), asfloat(v35))); // 04854
        if (ex) v29 = vcc ? v41 : v26; // 04858
        if (ex) v41 = asuint(fmul(asfloat(v45), asfloat(v43))); // 0485c
        if (ex) v45 = asuint(fmul(asfloat(v45), asfloat(v39))); // 04860
        if (ex) v10 = asuint(fadd(fmul(asfloat(v41), asfloat(v30)), asfloat(v10))); // 04864
        if (ex) v41 = asuint(fadd(fmul(asfloat(v49), asfloat(v30)), asfloat(v4))); // 04868
        if (ex) v40 = asuint(fadd(fmul(asfloat(v45), asfloat(v30)), asfloat(v40))); // 04870
        if (ex) v30 = 0xffffffffu; // 04874
        ex = ex && (0x1u == v46); // 04878
        if (ex) v27 = asuint(fsub(asfloat(v44), asfloat(v40))); // 0487c
        if (ex) v30 = asuint(fsub(asfloat(v40), asfloat(v27))); // 04880
        if (ex) v27 = asuint(vmax(abs(asfloat(v27)), asfloat(v30))); // 04884
        if (ex) v30 = 0x0u; // 0488c
        ex = m0; // 04890
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v10))); // 0489c
        if (ex) v46 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v41))); // 048a4
        if (ex) v47 = 0x20u & v31; // 048ac
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v40))); // 048b0
        m24 = ex; // 048b8
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 048c0
        s1 = 0xc00000u; // 048c8
        s2 = 0x14000000u; // 048d0
        s3 = 0x0u; // 048d4
        s32 = s0 << (0x5u & 31u); scc = s32 != 0u; // 048dc
        s0 = 0x1b6u; // 048e0
        heap0 = s32; // the heap view at that byte offset // 048e4
        if (ex) { float4 t = heap_tex(heap0).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v46)), 0.0f); v44 = asuint(t.x); } // 048f0
        vcc = ex && (0.0f > asfloat(v44)); // 04900
        if (ex) v46 = 0x7fffffffu & v44; // 04904
        if (ex) v44 = vcc ? v26 : v29; // 0490c
        ex = ex && (0x0u == v47); // 04910
        j_055d4 = j_055d4 || (!ex); live = !(!ex); // 04914
    }
    if (live) {
        m26 = ex; // 04918
        ex = ex && (0xffffffffu == v30); // 0491c
        j_0497c = j_0497c || (!ex); live = !(!ex); // 04920
    }
    if (live) {
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v46))); // 0492c
        if (ex) v33 = vcc ? v28 : v34; // 04930
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v45))); // 04934
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0493c
        m2 = ex; // 04944
        if (ex) v32 = asuint(fadd(asfloat(s23), asfloat(v32))); // 0494c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04950
        if (ex) v33 = asuint(fmul(asfloat(v33), asfloat(v32))); // 04954
        if (ex) v32 = 0x3f800000u; // 04958
        ex = ex && (asfloat(v47) < asfloat(v33)); // 0495c
        m0 = ex && (asfloat(v46) < asfloat(v45)); // 04960
        if (ex) v32 = m0 ? asuint(0.0f) : asuint(-1.0f); // 04968
        if (ex) v32 = asuint(fadd(fmul(asfloat(v44), asfloat(v32)), 1.0f)); // 04970
        ex = m2; // 04978
    }
    live = live || j_0497c; j_0497c = false; // 0497c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0497c
        if (ex) v32 = asuint(fsub(asfloat(v45), asfloat(v46))); // 04980
        if (ex) v33 = asuint(fmul(asfloat(v35), asfloat(v27))); // 04984
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 04988
        if (ex) v32 = asuint(fadd(fmul(asfloat(v35), asfloat(v27)), asfloat(v32))); // 0498c
        m0 = ex && (abs(asfloat(v32)) < asfloat(v33)); // 04990
        if (ex) v32 = m0 ? v44 : 0x3f800000u; // 04998
        ex = m26; // 049a0
        heap1 = s32; // the heap view at that byte offset // 049a4
        if (ex) v33 = asuint(fadd(asfloat(v43), asfloat(v10))); // 049ac
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 049b0
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 049b4
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v42))); // 049b8
        s0 = 0x1b6u; // 049bc
        s1 = 0xc00000u; // 049c0
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v33))); // 049c8
        s2 = 0x14000000u; // 049d0
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 049d4
        s3 = 0x0u; // 049dc
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v40))); // 049e0
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v39))); // 049e4
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 049e8
        if (ex) { float4 t = heap_tex(heap1).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 049f4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 04a00
        m2 = ex; // 04a04
        m0 = ex && (0.0f > asfloat(v42)); // 04a0c
        if (ex) v42 = 0x7fffffffu & v42; // 04a14
        if (ex) v35 = m0 ? v26 : v29; // 04a1c
        ex = ex && (0xffffffffu == v30); // 04a24
        j_04a88 = j_04a88 || (!ex); live = !(!ex); // 04a28
    }
    if (live) {
        if (ex) v46 = asuint(fsub(1.0f, asfloat(v42))); // 04a34
        if (ex) v47 = m0 ? v28 : v34; // 04a38
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v39))); // 04a40
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04a48
        m8 = ex; // 04a54
        if (ex) v46 = asuint(fadd(asfloat(s23), asfloat(v46))); // 04a58
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 04a5c
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v46))); // 04a60
        if (ex) v46 = 0x3f800000u; // 04a64
        ex = ex && (asfloat(v48) < asfloat(v47)); // 04a68
        m0 = ex && (asfloat(v42) < asfloat(v39)); // 04a6c
        if (ex) v39 = m0 ? asuint(0.0f) : asuint(-1.0f); // 04a74
        if (ex) v46 = asuint(fadd(fmul(asfloat(v35), asfloat(v39)), 1.0f)); // 04a7c
        ex = m8; // 04a84
    }
    live = live || j_04a88; j_04a88 = false; // 04a88
    if (live) {
        ex = m2 && !ex; scc = ex; // 04a88
        if (ex) v39 = asuint(fsub(asfloat(v39), asfloat(v42))); // 04a8c
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 04a90
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 04a94
        if (ex) v39 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v39))); // 04a98
        m0 = ex && (abs(asfloat(v39)) < asfloat(v42)); // 04a9c
        if (ex) v46 = m0 ? v35 : 0x3f800000u; // 04aa4
        ex = m2; // 04aac
        heap2 = s32; // the heap view at that byte offset // 04ab0
        if (ex) v39 = asuint(fadd(asfloat(v44), asfloat(v41))); // 04ab8
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v44))); // 04abc
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v33))); // 04ac0
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 04ac4
        s0 = 0x1b6u; // 04ac8
        s1 = 0xc00000u; // 04acc
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v39))); // 04ad4
        s2 = 0x14000000u; // 04adc
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 04ae0
        s3 = 0x0u; // 04ae8
        if (ex) v40 = asuint(fadd(asfloat(v45), asfloat(v40))); // 04aec
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v45))); // 04af0
        if (ex) { float4 t = heap_tex(heap2).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v41)), 0.0f); v41 = asuint(t.x); } // 04af8
        if (ex) v33 = asuint(fmul(asfloat(v32), asfloat(v46))); // 04b04
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v10))); // 04b08
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 04b0c
        m2 = ex; // 04b14
        m0 = ex && (0.0f > asfloat(v41)); // 04b1c
        if (ex) v41 = 0x7fffffffu & v41; // 04b24
        if (ex) v10 = m0 ? v26 : v29; // 04b2c
        ex = ex && (0xffffffffu == v30); // 04b34
        j_04b98 = j_04b98 || (!ex); live = !(!ex); // 04b38
    }
    if (live) {
        if (ex) v43 = asuint(fsub(1.0f, asfloat(v41))); // 04b44
        if (ex) v47 = m0 ? v28 : v34; // 04b48
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v32))); // 04b50
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04b58
        m8 = ex; // 04b64
        if (ex) v43 = asuint(fadd(asfloat(s23), asfloat(v43))); // 04b68
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v48))); // 04b6c
        if (ex) v48 = 0x3f800000u; // 04b70
        if (ex) v43 = asuint(fmul(asfloat(v47), asfloat(v43))); // 04b74
        ex = ex && (asfloat(v49) < asfloat(v43)); // 04b78
        m0 = ex && (asfloat(v41) < asfloat(v32)); // 04b7c
        if (ex) v32 = m0 ? asuint(0.0f) : asuint(-1.0f); // 04b84
        if (ex) v48 = asuint(fadd(fmul(asfloat(v10), asfloat(v32)), 1.0f)); // 04b8c
        ex = m8; // 04b94
    }
    live = live || j_04b98; j_04b98 = false; // 04b98
    if (live) {
        ex = m2 && !ex; scc = ex; // 04b98
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v41))); // 04b9c
        if (ex) v41 = asuint(fmul(asfloat(v46), asfloat(v27))); // 04ba0
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 04ba4
        if (ex) v32 = asuint(fadd(fmul(asfloat(v46), asfloat(v27)), asfloat(v32))); // 04ba8
        m0 = ex && (abs(asfloat(v32)) < asfloat(v41)); // 04bac
        if (ex) v48 = m0 ? v10 : 0x3f800000u; // 04bb4
        ex = m2; // 04bbc
        heap3 = s32; // the heap view at that byte offset // 04bc0
        if (ex) v47 = asuint(fadd(asfloat(v44), asfloat(v39))); // 04bc8
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v35))); // 04bcc
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v42))); // 04bd0
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v44))); // 04bd4
        s0 = 0x1b6u; // 04bd8
        s1 = 0xc00000u; // 04bdc
        s2 = 0x14000000u; // 04be4
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v41))); // 04be8
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v47))); // 04bf0
        s3 = 0x0u; // 04bf8
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 04bfc
        if (ex) { float4 t = heap_tex(heap3).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v32)), 0.0f); v35 = asuint(t.x); } // 04c04
        if (ex) v32 = asuint(fadd(asfloat(v45), asfloat(v40))); // 04c10
        if (ex) v10 = asuint(fmul(asfloat(v33), asfloat(v48))); // 04c14
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v46))); // 04c18
        m2 = ex; // 04c1c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v32))); // 04c20
        m0 = ex && (0.0f > asfloat(v35)); // 04c2c
        if (ex) v35 = 0x7fffffffu & v35; // 04c34
        if (ex) v33 = m0 ? v26 : v29; // 04c3c
        ex = ex && (0xffffffffu == v30); // 04c44
        j_04ca8 = j_04ca8 || (!ex); live = !(!ex); // 04c48
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v35))); // 04c54
        if (ex) v46 = m0 ? v28 : v34; // 04c58
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v45))); // 04c60
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04c68
        m8 = ex; // 04c74
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 04c78
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 04c7c
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 04c80
        if (ex) v44 = 0x3f800000u; // 04c84
        ex = ex && (asfloat(v48) < asfloat(v46)); // 04c88
        m0 = ex && (asfloat(v35) < asfloat(v45)); // 04c8c
        if (ex) v35 = m0 ? asuint(0.0f) : asuint(-1.0f); // 04c94
        if (ex) v44 = asuint(fadd(fmul(asfloat(v33), asfloat(v35)), 1.0f)); // 04c9c
        ex = m8; // 04ca4
    }
    live = live || j_04ca8; j_04ca8 = false; // 04ca8
    if (live) {
        ex = m2 && !ex; scc = ex; // 04ca8
        if (ex) v35 = asuint(fsub(asfloat(v45), asfloat(v35))); // 04cac
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 04cb0
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 04cb4
        if (ex) v35 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v35))); // 04cb8
        m0 = ex && (abs(asfloat(v35)) < asfloat(v44)); // 04cbc
        if (ex) v44 = m0 ? v33 : 0x3f800000u; // 04cc4
        ex = m2; // 04ccc
        heap4 = s32; // the heap view at that byte offset // 04cd0
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v42))); // 04cd8
        if (ex) v42 = asuint(fadd(asfloat(v42), asfloat(v47))); // 04cdc
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v43))); // 04ce0
        if (ex) v41 = asuint(fadd(asfloat(v43), asfloat(v41))); // 04ce4
        s3 = 0x0u; // 04ce8
        s2 = 0x14000000u; // 04cec
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v42))); // 04cf0
        s1 = 0xc00000u; // 04cf8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 04d00
        s0 = 0x1b6u; // 04d08
        if (ex) v31 = 0x10u & v31; // 04d0c
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 04d10
        m26 = ex; // 04d14
        if (ex) { float4 t = heap_tex(heap4).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v45)), 0.0f); v45 = asuint(t.x); } // 04d1c
        m0 = ex && (0x0u == v31); // 04d28
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v39))); // 04d30
        if (ex) v43 = asuint(fadd(asfloat(v39), asfloat(v32))); // 04d34
        if (ex) v39 = asuint(fmul(asfloat(v10), asfloat(v44))); // 04d38
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v43))); // 04d3c
        m2 = ex && (0.0f > asfloat(v45)); // 04d48
        if (ex) v45 = 0x7fffffffu & v45; // 04d50
        m8 = m0 || m2; scc = m8; // 04d58
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 04d5c
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 04d64
        if (ex) v10 = m2 ? v26 : v46; // 04d68
        ex = ex && (0xffffffffu == v30); // 04d70
        j_04dd4 = j_04dd4 || (!ex); live = !(!ex); // 04d74
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 04d80
        if (ex) v46 = m2 ? v28 : v34; // 04d84
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v32))); // 04d8c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04d94
        m8 = ex; // 04da0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 04da4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04da8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 04dac
        if (ex) v44 = 0x3f800000u; // 04db0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 04db4
        m2 = ex && (asfloat(v45) < asfloat(v32)); // 04db8
        if (ex) v32 = m2 ? asuint(0.0f) : asuint(-1.0f); // 04dc0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v32), asfloat(v10)), 1.0f)); // 04dc8
        ex = m8; // 04dd0
    }
    live = live || j_04dd4; j_04dd4 = false; // 04dd4
    if (live) {
        ex = m26 && !ex; scc = ex; // 04dd4
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v45))); // 04dd8
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 04ddc
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 04de0
        if (ex) v32 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v32))); // 04de4
        m2 = ex && (abs(asfloat(v32)) < asfloat(v44)); // 04de8
        if (ex) v44 = m2 ? v10 : 0x3f800000u; // 04df0
        ex = m26; // 04df8
        heap5 = s32; // the heap view at that byte offset // 04dfc
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v35))); // 04e04
        if (ex) v42 = asuint(fadd(asfloat(v35), asfloat(v42))); // 04e08
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v33))); // 04e0c
        if (ex) v41 = asuint(fadd(asfloat(v33), asfloat(v41))); // 04e10
        s19 = 0x0u; // 04e14
        s18 = 0x14000000u; // 04e18
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v42))); // 04e1c
        s17 = 0xc00000u; // 04e24
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 04e2c
        s16 = 0x1b6u; // 04e34
        if (ex) v43 = asuint(fadd(asfloat(v31), asfloat(v43))); // 04e38
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 04e3c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 04e40
        m26 = ex; // 04e44
        if (ex) { float4 t = heap_tex(heap5).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v35)), 0.0f); v45 = asuint(t.x); } // 04e4c
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v31))); // 04e58
        m2 = ex && (0.0f > asfloat(v45)); // 04e60
        if (ex) v45 = 0x7fffffffu & v45; // 04e68
        m8 = m0 || m2; scc = m8; // 04e70
        if (ex) v35 = m8 ? 0x3f800000u : 0x0u; // 04e74
        if (ex) v31 = asuint(fmul(asfloat(v29), asfloat(v35))); // 04e7c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 04e80
        if (ex) v31 = m2 ? v26 : v31; // 04e88
        ex = ex && (0xffffffffu == v30); // 04e90
        j_04ef4 = j_04ef4 || (!ex); live = !(!ex); // 04e94
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 04ea0
        if (ex) v46 = m2 ? v28 : v34; // 04ea4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v35))); // 04eac
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04eb4
        m8 = ex; // 04ec0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 04ec4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04ec8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 04ecc
        if (ex) v44 = 0x3f800000u; // 04ed0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 04ed4
        m2 = ex && (asfloat(v45) < asfloat(v35)); // 04ed8
        if (ex) v35 = m2 ? asuint(0.0f) : asuint(-1.0f); // 04ee0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v35), asfloat(v31)), 1.0f)); // 04ee8
        ex = m8; // 04ef0
    }
    live = live || j_04ef4; j_04ef4 = false; // 04ef4
    if (live) {
        ex = m26 && !ex; scc = ex; // 04ef4
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v45))); // 04ef8
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 04efc
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 04f00
        if (ex) v35 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v35))); // 04f04
        m2 = ex && (abs(asfloat(v35)) < asfloat(v44)); // 04f08
        if (ex) v44 = m2 ? v31 : 0x3f800000u; // 04f10
        ex = m26; // 04f18
        heap6 = s32; // the heap view at that byte offset // 04f1c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v32))); // 04f24
        if (ex) v32 = asuint(fadd(asfloat(v32), asfloat(v42))); // 04f28
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 04f2c
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 04f30
        s19 = 0x0u; // 04f34
        s18 = 0x14000000u; // 04f38
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v32))); // 04f3c
        s17 = 0xc00000u; // 04f44
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v41))); // 04f4c
        s16 = 0x1b6u; // 04f54
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 04f58
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 04f5c
        m26 = ex; // 04f60
        if (ex) { float4 t = heap_tex(heap6).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v45 = asuint(t.x); } // 04f68
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v33))); // 04f74
        if (ex) v42 = asuint(fadd(asfloat(v33), asfloat(v43))); // 04f78
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 04f7c
        m2 = ex && (0.0f > asfloat(v45)); // 04f88
        if (ex) v45 = 0x7fffffffu & v45; // 04f90
        m8 = m0 || m2; scc = m8; // 04f98
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 04f9c
        if (ex) v33 = asuint(fmul(asfloat(v29), asfloat(v46))); // 04fa4
        if (ex) v33 = m2 ? v26 : v33; // 04fa8
        ex = ex && (0xffffffffu == v30); // 04fb0
        j_05014 = j_05014 || (!ex); live = !(!ex); // 04fb4
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 04fc0
        if (ex) v46 = m2 ? v28 : v34; // 04fc4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v43))); // 04fcc
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 04fd4
        m8 = ex; // 04fe0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 04fe4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 04fe8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 04fec
        if (ex) v44 = 0x3f800000u; // 04ff0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 04ff4
        m2 = ex && (asfloat(v45) < asfloat(v43)); // 04ff8
        if (ex) v43 = m2 ? asuint(0.0f) : asuint(-1.0f); // 05000
        if (ex) v44 = asuint(fadd(fmul(asfloat(v43), asfloat(v33)), 1.0f)); // 05008
        ex = m8; // 05010
    }
    live = live || j_05014; j_05014 = false; // 05014
    if (live) {
        ex = m26 && !ex; scc = ex; // 05014
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v45))); // 05018
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 0501c
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 05020
        if (ex) v43 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v43))); // 05024
        m2 = ex && (abs(asfloat(v43)) < asfloat(v44)); // 05028
        if (ex) v44 = m2 ? v33 : 0x3f800000u; // 05030
        ex = m26; // 05038
        heap7 = s32; // the heap view at that byte offset // 0503c
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v32))); // 05044
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v35))); // 05048
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v31))); // 0504c
        if (ex) v41 = asuint(fadd(asfloat(v31), asfloat(v41))); // 05050
        s19 = 0x0u; // 05054
        s18 = 0x14000000u; // 05058
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 0505c
        s17 = 0xc00000u; // 05064
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v41))); // 0506c
        s16 = 0x1b6u; // 05074
        if (ex) v42 = asuint(fadd(asfloat(v10), asfloat(v42))); // 05078
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 0507c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 05080
        m26 = ex; // 05084
        if (ex) { float4 t = heap_tex(heap7).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 0508c
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 05098
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v42))); // 0509c
        m2 = ex && (0.0f > asfloat(v35)); // 050a8
        m8 = m0 || m2; scc = m8; // 050b0
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 050b4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 050bc
        if (ex) v45 = 0x7fffffffu & v35; // 050c0
        if (ex) v35 = m2 ? v26 : v46; // 050c8
        ex = ex && (0xffffffffu == v30); // 050d0
        j_05134 = j_05134 || (!ex); live = !(!ex); // 050d4
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 050e0
        if (ex) v46 = m2 ? v28 : v34; // 050e4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v10))); // 050ec
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 050f4
        m8 = ex; // 05100
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 05104
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05108
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 0510c
        if (ex) v44 = 0x3f800000u; // 05110
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05114
        m2 = ex && (asfloat(v45) < asfloat(v10)); // 05118
        if (ex) v10 = m2 ? asuint(0.0f) : asuint(-1.0f); // 05120
        if (ex) v44 = asuint(fadd(fmul(asfloat(v10), asfloat(v35)), 1.0f)); // 05128
        ex = m8; // 05130
    }
    live = live || j_05134; j_05134 = false; // 05134
    if (live) {
        ex = m26 && !ex; scc = ex; // 05134
        if (ex) v10 = asuint(fsub(asfloat(v10), asfloat(v45))); // 05138
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 0513c
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 05140
        if (ex) v10 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v10))); // 05144
        m2 = ex && (abs(asfloat(v10)) < asfloat(v44)); // 05148
        if (ex) v44 = m2 ? v35 : 0x3f800000u; // 05150
        ex = m26; // 05158
        heap8 = s32; // the heap view at that byte offset // 0515c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v33))); // 05164
        if (ex) v43 = asuint(fadd(asfloat(v33), asfloat(v43))); // 05168
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v32))); // 0516c
        if (ex) v41 = asuint(fadd(asfloat(v32), asfloat(v41))); // 05170
        s19 = 0x0u; // 05174
        s18 = 0x14000000u; // 05178
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 0517c
        s17 = 0xc00000u; // 05184
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 0518c
        s16 = 0x1b6u; // 05194
        if (ex) v42 = asuint(fadd(asfloat(v31), asfloat(v42))); // 05198
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 0519c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 051a0
        m26 = ex; // 051a4
        if (ex) { float4 t = heap_tex(heap8).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v33)), 0.0f); v33 = asuint(t.x); } // 051ac
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v31))); // 051b8
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v42))); // 051bc
        m2 = ex && (0.0f > asfloat(v33)); // 051c8
        m8 = m0 || m2; scc = m8; // 051d0
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 051d4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 051dc
        if (ex) v45 = 0x7fffffffu & v33; // 051e0
        if (ex) v33 = m2 ? v26 : v46; // 051e8
        ex = ex && (0xffffffffu == v30); // 051f0
        j_05254 = j_05254 || (!ex); live = !(!ex); // 051f4
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 05200
        if (ex) v46 = m2 ? v28 : v34; // 05204
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v31))); // 0520c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05214
        m8 = ex; // 05220
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 05224
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05228
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 0522c
        if (ex) v44 = 0x3f800000u; // 05230
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05234
        m2 = ex && (asfloat(v45) < asfloat(v31)); // 05238
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 05240
        if (ex) v44 = asuint(fadd(fmul(asfloat(v31), asfloat(v33)), 1.0f)); // 05248
        ex = m8; // 05250
    }
    live = live || j_05254; j_05254 = false; // 05254
    if (live) {
        ex = m26 && !ex; scc = ex; // 05254
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v45))); // 05258
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 0525c
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 05260
        if (ex) v31 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v31))); // 05264
        m2 = ex && (abs(asfloat(v31)) < asfloat(v44)); // 05268
        if (ex) v44 = m2 ? v33 : 0x3f800000u; // 05270
        ex = m26; // 05278
        heap9 = s32; // the heap view at that byte offset // 0527c
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v35))); // 05284
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v43))); // 05288
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0528c
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 05290
        s19 = 0x0u; // 05294
        s18 = 0x14000000u; // 05298
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 0529c
        s17 = 0xc00000u; // 052a4
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v41))); // 052ac
        s16 = 0x1b6u; // 052b4
        if (ex) v42 = asuint(fadd(asfloat(v32), asfloat(v42))); // 052b8
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 052bc
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 052c0
        m26 = ex; // 052c4
        if (ex) { float4 t = heap_tex(heap9).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 052cc
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v32))); // 052d8
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 052dc
        m2 = ex && (0.0f > asfloat(v35)); // 052e8
        m8 = m0 || m2; scc = m8; // 052f0
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 052f4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 052fc
        if (ex) v45 = 0x7fffffffu & v35; // 05300
        if (ex) v35 = m2 ? v26 : v46; // 05308
        ex = ex && (0xffffffffu == v30); // 05310
        j_05374 = j_05374 || (!ex); live = !(!ex); // 05314
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 05320
        if (ex) v46 = m2 ? v28 : v34; // 05324
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v32))); // 0532c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05334
        m8 = ex; // 05340
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 05344
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05348
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 0534c
        if (ex) v44 = 0x3f800000u; // 05350
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05354
        m2 = ex && (asfloat(v45) < asfloat(v32)); // 05358
        if (ex) v32 = m2 ? asuint(0.0f) : asuint(-1.0f); // 05360
        if (ex) v44 = asuint(fadd(fmul(asfloat(v32), asfloat(v35)), 1.0f)); // 05368
        ex = m8; // 05370
    }
    live = live || j_05374; j_05374 = false; // 05374
    if (live) {
        ex = m26 && !ex; scc = ex; // 05374
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v45))); // 05378
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 0537c
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 05380
        if (ex) v32 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v32))); // 05384
        m2 = ex && (abs(asfloat(v32)) < asfloat(v44)); // 05388
        if (ex) v44 = m2 ? v35 : 0x3f800000u; // 05390
        ex = m26; // 05398
        heap10 = s32; // the heap view at that byte offset // 0539c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v33))); // 053a4
        if (ex) v43 = asuint(fadd(asfloat(v33), asfloat(v43))); // 053a8
        if (ex) v33 = asuint(fadd(asfloat(v31), asfloat(v41))); // 053ac
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v31))); // 053b0
        s19 = 0x0u; // 053b4
        s18 = 0x14000000u; // 053b8
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 053bc
        s17 = 0xc00000u; // 053c4
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v33))); // 053cc
        s16 = 0x1b6u; // 053d4
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 053d8
        m26 = ex; // 053dc
        if (ex) { float4 t = heap_tex(heap10).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v41)), 0.0f); v46 = asuint(t.x); } // 053e4
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 053f0
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v42))); // 053f4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v40))); // 053f8
        m2 = ex && (0.0f > asfloat(v46)); // 05400
        if (ex) v44 = 0x7fffffffu & v46; // 05408
        m8 = m0 || m2; scc = m8; // 05410
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 05414
        if (ex) v42 = asuint(fmul(asfloat(v29), asfloat(v45))); // 0541c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v41))); // 05420
        if (ex) v42 = m2 ? v26 : v42; // 05428
        ex = ex && (0xffffffffu == v30); // 05430
        j_05494 = j_05494 || (!ex); live = !(!ex); // 05434
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v44))); // 05440
        if (ex) v46 = m2 ? v28 : v34; // 05444
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v45))); // 0544c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05454
        m8 = ex; // 05460
        if (ex) v40 = asuint(fadd(asfloat(s23), asfloat(v40))); // 05464
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05468
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v40))); // 0546c
        if (ex) v40 = 0x3f800000u; // 05470
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05474
        m2 = ex && (asfloat(v44) < asfloat(v45)); // 05478
        if (ex) v40 = m2 ? asuint(0.0f) : asuint(-1.0f); // 05480
        if (ex) v40 = asuint(fadd(fmul(asfloat(v40), asfloat(v42)), 1.0f)); // 05488
        ex = m8; // 05490
    }
    live = live || j_05494; j_05494 = false; // 05494
    if (live) {
        ex = m26 && !ex; scc = ex; // 05494
        if (ex) v40 = asuint(fsub(asfloat(v45), asfloat(v44))); // 05498
        if (ex) v44 = asuint(fmul(asfloat(v10), asfloat(v27))); // 0549c
        if (ex) v42 = asuint(fsub(1.0f, asfloat(v42))); // 054a0
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 054a4
        m2 = ex && (abs(asfloat(v40)) < asfloat(v44)); // 054a8
        if (ex) v40 = m2 ? v42 : 0x3f800000u; // 054b0
        ex = m26; // 054b8
        heap11 = s32; // the heap view at that byte offset // 054bc
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v35))); // 054c4
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v43))); // 054c8
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v32))); // 054cc
        if (ex) v32 = asuint(fadd(asfloat(v32), asfloat(v33))); // 054d0
        s19 = 0x0u; // 054d4
        s18 = 0x14000000u; // 054d8
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 054dc
        s17 = 0xc00000u; // 054e0
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v32))); // 054e8
        s16 = 0x1b6u; // 054ec
        m26 = ex; // 054f0
        if (ex) { float4 t = heap_tex(heap11).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v35)), 0.0f); v32 = asuint(t.x); } // 054f8
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v31))); // 05504
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v41))); // 05508
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v31))); // 0550c
        m2 = ex && (0.0f > asfloat(v32)); // 05514
        if (ex) v32 = 0x7fffffffu & v32; // 0551c
        m0 = m0 || m2; scc = m0; // 05524
        if (ex) v33 = m0 ? 0x3f800000u : 0x0u; // 05528
        if (ex) v33 = asuint(fmul(asfloat(v29), asfloat(v33))); // 05530
        if (ex) v29 = asuint(fmul(asfloat(v39), asfloat(v40))); // 05534
        if (ex) v26 = m2 ? v26 : v33; // 05538
        ex = ex && (0xffffffffu == v30); // 05540
        j_055a4 = j_055a4 || (!ex); live = !(!ex); // 05544
    }
    if (live) {
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v32))); // 05550
        if (ex) v28 = m2 ? v28 : v34; // 05554
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v31))); // 0555c
        m2 = ex; // 05560
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05568
        if (ex) v10 = asuint(fadd(asfloat(s23), asfloat(v10))); // 05574
        if (ex) v30 = asuint(fadd(asfloat(s23), asfloat(v30))); // 05578
        if (ex) v28 = asuint(fmul(asfloat(v28), asfloat(v10))); // 0557c
        if (ex) v10 = 0x3f800000u; // 05580
        ex = ex && (asfloat(v30) < asfloat(v28)); // 05584
        m0 = ex && (asfloat(v32) < asfloat(v31)); // 05588
        if (ex) v10 = m0 ? asuint(0.0f) : asuint(-1.0f); // 05590
        if (ex) v10 = asuint(fadd(fmul(asfloat(v10), asfloat(v26)), 1.0f)); // 05598
        ex = m2; // 055a0
    }
    live = live || j_055a4; j_055a4 = false; // 055a4
    if (live) {
        ex = m26 && !ex; scc = ex; // 055a4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v10))); // 055a8
        if (ex) v25 = asuint(fsub(asfloat(v31), asfloat(v32))); // 055ac
        if (ex) v28 = asuint(fmul(asfloat(v10), asfloat(v27))); // 055b0
        if (ex) v25 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v25))); // 055b4
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v26))); // 055b8
        m0 = ex && (abs(asfloat(v25)) < asfloat(v28)); // 055bc
        if (ex) v10 = m0 ? v10 : 0x3f800000u; // 055c4
        ex = m26; // 055cc
        if (ex) v32 = asuint(fmul(asfloat(v29), asfloat(v10))); // 055d0
    }
    live = live || j_055d4; j_055d4 = false; // 055d4
    if (live) {
        ex = m24 && !ex; scc = ex; // 055d4
        j_05e44 = j_05e44 || (!ex); live = !(!ex); // 055d8
    }
    if (live) {
        m26 = ex; // 055dc
        ex = ex && (0xffffffffu == v30); // 055e0
        j_0563c = j_0563c || (!ex); live = !(!ex); // 055e4
    }
    if (live) {
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v46))); // 055f0
        if (ex) v47 = vcc ? v28 : v34; // 055f4
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v45))); // 055f8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05600
        m0 = ex; // 05608
        if (ex) v31 = asuint(fadd(asfloat(s23), asfloat(v31))); // 05610
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 05614
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v31))); // 05618
        if (ex) v31 = 0x3f800000u; // 0561c
        ex = ex && (asfloat(v48) < asfloat(v47)); // 05620
        vcc = ex && (asfloat(v46) < asfloat(v45)); // 05624
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 05628
        if (ex) v31 = asuint(fadd(fmul(asfloat(v44), asfloat(v31)), 1.0f)); // 05630
        ex = m0; // 05638
    }
    live = live || j_0563c; j_0563c = false; // 0563c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0563c
        if (ex) v31 = asuint(fsub(asfloat(v45), asfloat(v46))); // 05640
        if (ex) v45 = asuint(fmul(asfloat(v35), asfloat(v27))); // 05644
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 05648
        if (ex) v31 = asuint(fadd(fmul(asfloat(v35), asfloat(v27)), asfloat(v31))); // 0564c
        vcc = ex && (abs(asfloat(v31)) < asfloat(v45)); // 05650
        if (ex) v31 = vcc ? v44 : 0x3f800000u; // 05658
        ex = m26; // 0565c
        heap12 = s32; // the heap view at that byte offset // 05660
        if (ex) v44 = asuint(fadd(asfloat(v43), asfloat(v10))); // 05668
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0566c
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 05670
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v42))); // 05674
        s0 = 0x1b6u; // 05678
        s1 = 0xc00000u; // 0567c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v44))); // 05684
        s2 = 0x14000000u; // 0568c
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v46)), asfloat(v41))); // 05690
        s3 = 0x0u; // 05698
        if (ex) v45 = asuint(fadd(asfloat(v39), asfloat(v40))); // 0569c
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 056a0
        m26 = ex; // 056a4
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v45))); // 056a8
        if (ex) { float4 t = heap_tex(heap12).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 056b4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 056c0
        vcc = ex && (0.0f > asfloat(v42)); // 056c8
        if (ex) v42 = 0x7fffffffu & v42; // 056cc
        if (ex) v35 = vcc ? v26 : v29; // 056d4
        ex = ex && (0xffffffffu == v30); // 056d8
        j_05734 = j_05734 || (!ex); live = !(!ex); // 056dc
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v42))); // 056e8
        if (ex) v48 = vcc ? v28 : v34; // 056ec
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v40))); // 056f0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 056f8
        m0 = ex; // 05700
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05708
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 0570c
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 05710
        if (ex) v47 = 0x3f800000u; // 05714
        ex = ex && (asfloat(v49) < asfloat(v48)); // 05718
        vcc = ex && (asfloat(v42) < asfloat(v40)); // 0571c
        if (ex) v40 = vcc ? asuint(0.0f) : asuint(-1.0f); // 05720
        if (ex) v47 = asuint(fadd(fmul(asfloat(v35), asfloat(v40)), 1.0f)); // 05728
        ex = m0; // 05730
    }
    live = live || j_05734; j_05734 = false; // 05734
    if (live) {
        ex = m26 && !ex; scc = ex; // 05734
        if (ex) v40 = asuint(fsub(asfloat(v40), asfloat(v42))); // 05738
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 0573c
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 05740
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 05744
        vcc = ex && (abs(asfloat(v40)) < asfloat(v42)); // 05748
        if (ex) v47 = vcc ? v35 : 0x3f800000u; // 05750
        ex = m26; // 05754
        heap13 = s32; // the heap view at that byte offset // 05758
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v44))); // 05760
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 05764
        if (ex) v40 = asuint(fadd(asfloat(v46), asfloat(v41))); // 05768
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v46))); // 0576c
        s0 = 0x1b6u; // 05770
        s1 = 0xc00000u; // 05774
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 0577c
        s2 = 0x14000000u; // 05784
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 05788
        s3 = 0x0u; // 05790
        m26 = ex; // 05794
        if (ex) { float4 t = heap_tex(heap13).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v44)), 0.0f); v46 = asuint(t.x); } // 0579c
        if (ex) v41 = asuint(fadd(asfloat(v39), asfloat(v45))); // 057a8
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v39))); // 057ac
        if (ex) v39 = asuint(fmul(asfloat(v31), asfloat(v47))); // 057b0
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v10))); // 057b4
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 057b8
        vcc = ex && (0.0f > asfloat(v46)); // 057c4
        if (ex) v46 = 0x7fffffffu & v46; // 057c8
        if (ex) v10 = vcc ? v26 : v29; // 057d0
        ex = ex && (0xffffffffu == v30); // 057d4
        j_05830 = j_05830 || (!ex); live = !(!ex); // 057d8
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v46))); // 057e4
        if (ex) v48 = vcc ? v28 : v34; // 057e8
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v31))); // 057ec
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 057f4
        m0 = ex; // 057fc
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05804
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 05808
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 0580c
        if (ex) v47 = 0x3f800000u; // 05810
        ex = ex && (asfloat(v49) < asfloat(v48)); // 05814
        vcc = ex && (asfloat(v46) < asfloat(v31)); // 05818
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0581c
        if (ex) v47 = asuint(fadd(fmul(asfloat(v10), asfloat(v31)), 1.0f)); // 05824
        ex = m0; // 0582c
    }
    live = live || j_05830; j_05830 = false; // 05830
    if (live) {
        ex = m26 && !ex; scc = ex; // 05830
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v46))); // 05834
        if (ex) v46 = asuint(fmul(asfloat(v45), asfloat(v27))); // 05838
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 0583c
        if (ex) v31 = asuint(fadd(fmul(asfloat(v45), asfloat(v27)), asfloat(v31))); // 05840
        vcc = ex && (abs(asfloat(v31)) < asfloat(v46)); // 05844
        if (ex) v47 = vcc ? v10 : 0x3f800000u; // 0584c
        ex = m26; // 05850
        heap14 = s32; // the heap view at that byte offset // 05854
        if (ex) v46 = asuint(fadd(asfloat(v42), asfloat(v35))); // 0585c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v42))); // 05860
        if (ex) v40 = asuint(fadd(asfloat(v43), asfloat(v40))); // 05864
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v43))); // 05868
        s0 = 0x1b6u; // 0586c
        s1 = 0xc00000u; // 05870
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v46))); // 05878
        s2 = 0x14000000u; // 05880
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v40))); // 05884
        s3 = 0x0u; // 0588c
        if (ex) v43 = asuint(fmul(asfloat(v39), asfloat(v47))); // 05890
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 05894
        m26 = ex; // 05898
        if (ex) { float4 t = heap_tex(heap14).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v42)), 0.0f); v48 = asuint(t.x); } // 058a0
        if (ex) v42 = asuint(fadd(asfloat(v44), asfloat(v41))); // 058ac
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v44))); // 058b0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v42))); // 058b4
        vcc = ex && (0.0f > asfloat(v48)); // 058c0
        if (ex) v47 = 0x7fffffffu & v48; // 058c4
        if (ex) v41 = vcc ? v26 : v29; // 058cc
        ex = ex && (0xffffffffu == v30); // 058d0
        j_0592c = j_0592c || (!ex); live = !(!ex); // 058d4
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v47))); // 058e0
        if (ex) v48 = vcc ? v28 : v34; // 058e4
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v44))); // 058e8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 058f0
        m0 = ex; // 058f8
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 05900
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 05904
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v45))); // 05908
        if (ex) v45 = 0x3f800000u; // 0590c
        ex = ex && (asfloat(v49) < asfloat(v48)); // 05910
        vcc = ex && (asfloat(v47) < asfloat(v44)); // 05914
        if (ex) v44 = vcc ? asuint(0.0f) : asuint(-1.0f); // 05918
        if (ex) v45 = asuint(fadd(fmul(asfloat(v41), asfloat(v44)), 1.0f)); // 05920
        ex = m0; // 05928
    }
    live = live || j_0592c; j_0592c = false; // 0592c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0592c
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(v47))); // 05930
        if (ex) v45 = asuint(fmul(asfloat(v39), asfloat(v27))); // 05934
        if (ex) v41 = asuint(fsub(1.0f, asfloat(v41))); // 05938
        if (ex) v44 = asuint(fadd(fmul(asfloat(v39), asfloat(v27)), asfloat(v44))); // 0593c
        vcc = ex && (abs(asfloat(v44)) < asfloat(v45)); // 05940
        if (ex) v45 = vcc ? v41 : 0x3f800000u; // 05948
        ex = m26; // 0594c
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v46))); // 05958
        if (ex) v40 = asuint(fadd(asfloat(v31), asfloat(v40))); // 0595c
        s0 = 0x1b6u; // 05960
        s1 = 0xc00000u; // 05964
        s2 = 0x14000000u; // 0596c
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v41))); // 05970
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v40))); // 05974
        s3 = 0x0u; // 05978
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v41))); // 0597c
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v40))); // 05984
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v33)), 0.0f); v32 = asuint(t.x); } // 05990
        vcc = ex && (0.0f > asfloat(v32)); // 059a0
        if (ex) v32 = asuint(fmul(asfloat(v43), asfloat(v45))); // 059a4
    }
    // ---- exchange count 2: s_bcnt1 of vcc at 059a8. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[2u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_2 = xcount[2u * 2u + (gi >> 6u)];
    if (live) {
        s0 = xc_2; scc = s0 != 0u; // s_bcnt1 over the console wave: exchange count 2 // 059a8
        j_05e44 = j_05e44 || (!scc); live = !(!scc); // 059ac
    }
    if (live) {
        if (ex) v33 = asuint(fadd(asfloat(v35), asfloat(v42))); // 059b0
        s33 = 0x4u; // 059b4
    }
    [loop] for (;;) { // the loop 059b8-05e40 (back edge at 05e40)
    bool again_059b8 = false;
    live = live || j_059b8; j_059b8 = false; // 059b8
    if (live) {
        heap15 = s32; // the heap view at that byte offset // 059b8
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v10))); // 059c0
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v31))); // 059c4
        s0 = 0x1b6u; // 059c8
        s1 = 0xc00000u; // 059cc
        s2 = 0x14000000u; // 059d4
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 059d8
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 059e0
        s3 = 0x0u; // 059e8
        m26 = ex; // 059ec
        if (ex) { float4 t = heap_tex(heap15).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v31)), 0.0f); v31 = asuint(t.x); } // 059f4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 05a00
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v33))); // 05a04
        vcc = ex && (0.0f > asfloat(v31)); // 05a10
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 05a14
        if (ex) v45 = asuint(fmul(asfloat(v29), asfloat(v42))); // 05a1c
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v39))); // 05a20
        if (ex) v39 = 0x7fffffffu & v31; // 05a24
        if (ex) v31 = vcc ? v26 : v45; // 05a2c
        ex = ex && (0xffffffffu == v30); // 05a30
        j_05a98 = j_05a98 || (!ex); live = !(!ex); // 05a34
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v39))); // 05a40
        if (ex) v46 = vcc ? v28 : v34; // 05a44
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v35))); // 05a48
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05a50
        m0 = ex; // 05a58
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 05a60
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05a64
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 05a68
        if (ex) v45 = 0x3f800000u; // 05a6c
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05a70
        vcc = ex && (asfloat(v39) < asfloat(v35)); // 05a78
        if (ex) v35 = vcc ? asuint(0.0f) : asuint(-1.0f); // 05a7c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v35), asfloat(v31)), 1.0f)); // 05a84
        ex = m0; // 05a90
    }
    live = live || j_05a98; j_05a98 = false; // 05a98
    if (live) {
        ex = m26 && !ex; scc = ex; // 05a98
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v39))); // 05aa0
        if (ex) v39 = asuint(fmul(asfloat(v27), asfloat(v42))); // 05aa4
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 05aa8
        if (ex) v35 = asuint(fadd(fmul(asfloat(v27), asfloat(v42)), asfloat(v35))); // 05aac
        vcc = ex && (abs(asfloat(v35)) < asfloat(v39)); // 05ab0
        if (ex) v45 = vcc ? v31 : 0x3f800000u; // 05ab8
        ex = m26; // 05ac0
        heap16 = s32; // the heap view at that byte offset // 05ac4
        if (ex) v31 = asuint(fadd(asfloat(v44), asfloat(v41))); // 05acc
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v40))); // 05ad0
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v43))); // 05ad4
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v44))); // 05ad8
        s0 = 0x1b6u; // 05adc
        s1 = 0xc00000u; // 05ae0
        s2 = 0x14000000u; // 05ae8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v40)), asfloat(v35))); // 05aec
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v31))); // 05af4
        s3 = 0x0u; // 05afc
        if (ex) v33 = asuint(fadd(asfloat(v10), asfloat(v33))); // 05b00
        m26 = ex; // 05b04
        if (ex) { float4 t = heap_tex(heap16).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v39), asfloat(v43)), 0.0f); v44 = asuint(t.x); } // 05b0c
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v10))); // 05b18
        if (ex) v10 = asuint(fmul(asfloat(v32), asfloat(v45))); // 05b1c
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v42))); // 05b20
        vcc = ex && (0.0f > asfloat(v44)); // 05b28
        if (ex) v45 = 0x7fffffffu & v44; // 05b2c
        if (ex) v43 = vcc ? 0x3f800000u : 0x0u; // 05b34
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v43))); // 05b3c
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v33))); // 05b40
        if (ex) v42 = vcc ? v26 : v46; // 05b48
        ex = ex && (0xffffffffu == v30); // 05b4c
        j_05bb8 = j_05bb8 || (!ex); live = !(!ex); // 05b50
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 05b60
        if (ex) v46 = vcc ? v28 : v34; // 05b64
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v43))); // 05b68
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05b70
        m0 = ex; // 05b78
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 05b80
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05b84
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 05b88
        if (ex) v44 = 0x3f800000u; // 05b8c
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05b90
        vcc = ex && (asfloat(v45) < asfloat(v43)); // 05b98
        if (ex) v43 = vcc ? asuint(0.0f) : asuint(-1.0f); // 05b9c
        if (ex) v44 = asuint(fadd(fmul(asfloat(v43), asfloat(v42)), 1.0f)); // 05ba4
        ex = m0; // 05bb0
    }
    live = live || j_05bb8; j_05bb8 = false; // 05bb8
    if (live) {
        ex = m26 && !ex; scc = ex; // 05bb8
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v45))); // 05bc0
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v32))); // 05bc4
        if (ex) v42 = asuint(fsub(1.0f, asfloat(v42))); // 05bc8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v27), asfloat(v32)), asfloat(v43))); // 05bcc
        vcc = ex && (abs(asfloat(v43)) < asfloat(v44)); // 05bd0
        if (ex) v44 = vcc ? v42 : 0x3f800000u; // 05bd8
        ex = m26; // 05be0
        heap17 = s32; // the heap view at that byte offset // 05be4
        if (ex) v31 = asuint(fadd(asfloat(v41), asfloat(v31))); // 05bec
        if (ex) v35 = asuint(fadd(asfloat(v40), asfloat(v35))); // 05bf0
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v41))); // 05bf4
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v40))); // 05bf8
        s0 = 0x1b6u; // 05bfc
        s1 = 0xc00000u; // 05c00
        s2 = 0x14000000u; // 05c08
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v31))); // 05c0c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 05c14
        s3 = 0x0u; // 05c1c
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 05c20
        m26 = ex; // 05c24
        if (ex) { float4 t = heap_tex(heap17).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v40), asfloat(v41)), 0.0f); v45 = asuint(t.x); } // 05c2c
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v33))); // 05c38
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v39))); // 05c3c
        if (ex) v33 = asuint(fmul(asfloat(v10), asfloat(v44))); // 05c40
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v32))); // 05c44
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v40))); // 05c48
        vcc = ex && (0.0f > asfloat(v45)); // 05c54
        if (ex) v44 = 0x7fffffffu & v45; // 05c58
        if (ex) v46 = vcc ? 0x3f800000u : 0x0u; // 05c60
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 05c68
        if (ex) v10 = vcc ? v26 : v46; // 05c6c
        ex = ex && (0xffffffffu == v30); // 05c70
        j_05cd8 = j_05cd8 || (!ex); live = !(!ex); // 05c74
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v44))); // 05c80
        if (ex) v46 = vcc ? v28 : v34; // 05c84
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v32))); // 05c88
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05c90
        m0 = ex; // 05c98
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 05ca0
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05ca4
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 05ca8
        if (ex) v45 = 0x3f800000u; // 05cac
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05cb0
        vcc = ex && (asfloat(v44) < asfloat(v32)); // 05cb8
        if (ex) v32 = vcc ? asuint(0.0f) : asuint(-1.0f); // 05cbc
        if (ex) v45 = asuint(fadd(fmul(asfloat(v32), asfloat(v10)), 1.0f)); // 05cc4
        ex = m0; // 05cd0
    }
    live = live || j_05cd8; j_05cd8 = false; // 05cd8
    if (live) {
        ex = m26 && !ex; scc = ex; // 05cd8
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v44))); // 05ce0
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v39))); // 05ce4
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 05ce8
        if (ex) v32 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v32))); // 05cec
        vcc = ex && (abs(asfloat(v32)) < asfloat(v44)); // 05cf0
        if (ex) v45 = vcc ? v10 : 0x3f800000u; // 05cf8
        ex = m26; // 05d00
        heap18 = s32; // the heap view at that byte offset // 05d04
        if (ex) v32 = asuint(fadd(asfloat(v43), asfloat(v31))); // 05d0c
        if (ex) v44 = asuint(fadd(asfloat(v42), asfloat(v35))); // 05d10
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v42))); // 05d14
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v43))); // 05d18
        s0 = 0x1b6u; // 05d1c
        s1 = 0xc00000u; // 05d20
        s2 = 0x14000000u; // 05d28
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v44))); // 05d2c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v32))); // 05d34
        s3 = 0x0u; // 05d3c
        if (ex) v40 = asuint(fadd(asfloat(v41), asfloat(v40))); // 05d40
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 05d44
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 05d48
        m26 = ex; // 05d4c
        if (ex) { float4 t = heap_tex(heap18).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v42)), 0.0f); v43 = asuint(t.x); } // 05d54
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v41))); // 05d60
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v40))); // 05d64
        vcc = ex && (0.0f > asfloat(v43)); // 05d70
        if (ex) v43 = 0x7fffffffu & v43; // 05d74
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 05d7c
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v42))); // 05d84
        if (ex) v42 = asuint(fmul(asfloat(v33), asfloat(v45))); // 05d88
        if (ex) v33 = vcc ? v26 : v46; // 05d8c
        ex = ex && (0xffffffffu == v30); // 05d90
        j_05df8 = j_05df8 || (!ex); live = !(!ex); // 05d94
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v43))); // 05da0
        if (ex) v46 = vcc ? v28 : v34; // 05da4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v41))); // 05da8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05db0
        m0 = ex; // 05db8
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 05dc0
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 05dc4
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 05dc8
        if (ex) v45 = 0x3f800000u; // 05dcc
        ex = ex && (asfloat(v47) < asfloat(v46)); // 05dd0
        vcc = ex && (asfloat(v43) < asfloat(v41)); // 05dd8
        if (ex) v41 = vcc ? asuint(0.0f) : asuint(-1.0f); // 05ddc
        if (ex) v45 = asuint(fadd(fmul(asfloat(v41), asfloat(v33)), 1.0f)); // 05de4
        ex = m0; // 05df0
    }
    live = live || j_05df8; j_05df8 = false; // 05df8
    if (live) {
        ex = m26 && !ex; scc = ex; // 05df8
        if (ex) v41 = asuint(fsub(asfloat(v41), asfloat(v43))); // 05e00
        if (ex) v43 = asuint(fmul(asfloat(v27), asfloat(v39))); // 05e04
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 05e08
        if (ex) v41 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v41))); // 05e0c
        vcc = ex && (abs(asfloat(v41)) < asfloat(v43)); // 05e10
        if (ex) v45 = vcc ? v33 : 0x3f800000u; // 05e18
        ex = m26; // 05e20
        { int a = int(s33), b = int(0x1u); int r = a + b; s0 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 05e24
        if (ex) v33 = asuint(fadd(asfloat(v35), asfloat(v40))); // 05e28
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v32))); // 05e2c
        if (ex) v40 = asuint(fadd(asfloat(v31), asfloat(v44))); // 05e30
        if (ex) v32 = asuint(fmul(asfloat(v42), asfloat(v45))); // 05e34
        { int a = int(s0), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 05e38
        scc = s33 == 0xcu; // 05e3c
        again_059b8 = !scc; // 05e40
    }
    if (!again_059b8) break;
    } // the loop 059b8
    live = live || j_05e44; j_05e44 = false; // 05e44
    if (live) {
        ex = m24; // 05e44
        if (ex) v10 = asuint(fadd(-1.0f, asfloat(v32))); // 05e48
        if (ex) v9 = asuint(saturate(fmul(asfloat(v9), asfloat(v24)))); // 05e4c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v23), asfloat(v10)), 1.0f)); // 05e54
        if (ex) v23 = asuint(fsub(asfloat(v32), asfloat(v10))); // 05e5c
        if (ex) v10 = asuint(saturate(fadd(fmul(asfloat(v9), asfloat(v23)), asfloat(v10)))); // 05e60
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v10))); // 05e68
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v10))); // 05e6c
    }
    live = live || j_05e70; j_05e70 = false; // 05e70
    if (live) {
        ex = m28; // 05e70
        if (ex) v9 = asuint(fsub(1.0f, asfloat(v11))); // 05e7c
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v22))); // 05e80
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v8))); // 05e84
        if (ex) v24 = asuint(fsub(1.0f, asfloat(v37))); // 05e88
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v36))); // 05e8c
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 05e94
        if (ex) v11 = asuint(fmad(asfloat(s0), asfloat(v9), asfloat(v11))); // 05ea0
        if (ex) v22 = asuint(fadd(fmul(asfloat(s0), asfloat(v10)), asfloat(v22))); // 05ea4
        if (ex) v8 = asuint(fmad(asfloat(s0), asfloat(v23), asfloat(v8))); // 05ea8
        if (ex) v37 = asuint(fmad(asfloat(s0), asfloat(v24), asfloat(v37))); // 05eac
        if (ex) v36 = asuint(fmad(asfloat(s0), asfloat(v25), asfloat(v36))); // 05eb0
    }
    live = live || j_05eb4; j_05eb4 = false; // 05eb4
    if (live) {
        ex = m64; // 05eb4
    }
    live = live || j_05eb8; j_05eb8 = false; // 05eb8
    if (live) {
        ex = m62 && !ex; scc = ex; // 05eb8
        j_0ac74 = j_0ac74 || (!ex); live = !(!ex); // 05ebc
    }
    if (live) {
        if (ex) v7 = v26 >> (0x6u & 31u); // 05ee0
        vcc = ex && (0.0f == asfloat(v39)); // 05ee4
        if (ex) v11 = 0x3f800000u; // 05ee8
        if (ex) v7 = 0x1u & v7; // 05eec
        m0 = ex && (0x1u == v7); // 05ef0
        vcc = vcc && m0; scc = vcc; // 05ef8
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v34, v5), 0)); v22 = asuint(t.x); } // 05f00
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s2 = view_dword(w, 0u); } // 05f0c
        { uint2 w = cbv_at(e_1_120, 280u); s28 = view_dword(w, 0u); } // 05f14
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 05f20
        s3 = s28 >> (0x1u & 31u); scc = s3 != 0u; // 05f2c
        s3 = 0x1u & s3; scc = s3 != 0u; // 05f30
        scc = s3 == 0x1u; // 05f34
        m64 = scc ? ex : false; // 05f38
        if (ex) v7 = asuint(fsub(asfloat(v99), asfloat(v22))); // 05f40
        if (ex) v7 = asuint(rcp_(asfloat(v7))); // 05f44
        if (ex) v7 = asuint(fmul(asfloat(s2), asfloat(v7))); // 05f48
        if (ex) v39 = vcc ? v7 : v9; // 05f4c
        vcc = ex && !m58; scc = vcc; // 05f50
        if (ex) v7 = asuint(fadd(fmul(asfloat(v43), asfloat(v39)), asfloat(s20))); // 05f54
        if (ex) v8 = asuint(fadd(fmul(asfloat(v46), asfloat(v39)), asfloat(s21))); // 05f5c
        if (ex) v22 = asuint(fadd(fmul(asfloat(v42), asfloat(v39)), asfloat(s22))); // 05f64
        if (ex) v55 = asuint(fadd(0.0f, asfloat(v7))); // 05f6c
        if (ex) v56 = asuint(fadd(0.0f, asfloat(v8))); // 05f70
        if (ex) v57 = asuint(fadd(0.0f, asfloat(v22))); // 05f74
        j_060ac = j_060ac || (!vcc); live = !(!vcc); // 05f78
    }
    if (live) {
        if (ex) v58 = 0x0u; // 05f8c
        if (ex) v59 = v58; // 05f90
        if (ex) v60 = v58; // 05f94
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 05f9c
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 05fa4
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 05fac
        if (ex) v7 = asuint(fmul(asfloat(s8), asfloat(v55))); // 05fb8
        if (ex) v11 = asuint(fmul(asfloat(s12), asfloat(v55))); // 05fbc
        if (ex) v22 = asuint(fmul(asfloat(s0), asfloat(v55))); // 05fc0
        if (ex) v7 = asuint(fadd(fmul(asfloat(s9), asfloat(v56)), asfloat(v7))); // 05fc4
        if (ex) v11 = asuint(fadd(fmul(asfloat(s13), asfloat(v56)), asfloat(v11))); // 05fc8
        if (ex) v22 = asuint(fadd(fmul(asfloat(s1), asfloat(v56)), asfloat(v22))); // 05fcc
        if (ex) v7 = asuint(fadd(fmul(asfloat(s10), asfloat(v57)), asfloat(v7))); // 05fd0
        if (ex) v11 = asuint(fadd(fmul(asfloat(s14), asfloat(v57)), asfloat(v11))); // 05fd4
        if (ex) v22 = asuint(fadd(fmul(asfloat(s2), asfloat(v57)), asfloat(v22))); // 05fd8
        if (ex) v8 = asuint(fadd(asfloat(s11), asfloat(v7))); // 05fdc
        if (ex) v11 = asuint(fadd(asfloat(s15), asfloat(v11))); // 05fe0
        if (ex) v7 = asuint(fadd(asfloat(s3), asfloat(v22))); // 05fe4
        if (ex) v22 = 0x3f800000u; // 05fe8
        if (ex) v40 = asuint(fadd(fmul(asfloat(v8), 2.0f), -1.0f)); // 05fec
        if (ex) v41 = asuint(fadd(fmul(asfloat(v11), 2.0f), -1.0f)); // 05ff4
        m0 = ex && (!(abs(asfloat(v40)) > 1.0f)); // 06000
        m2 = ex && (!(abs(asfloat(v41)) > 1.0f)); // 06008
        if (ex) v36 = 0x7fffffffu & v40; // 06010
        if (ex) v37 = 0x7fffffffu & v41; // 06018
        m0 = m0 && m2; scc = m0; // 06020
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 06024
        j_06078 = j_06078 || (!ex); live = !(!ex); // 06028
    }
    if (live) {
        if (ex) v22 = 0x3f800000u; // 06034
        s0 = 0x92u; // 06038
        s1 = 0xc00000u; // 0603c
        s2 = 0x14500000u; // 06044
        s3 = 0x0u; // 0604c
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v8), asfloat(v11)), asfloat(v22)); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); } // 06054
        if (ex) v8 = asuint(vmax(asfloat(v36), asfloat(v37))); // 06060
        if (ex) v8 = asuint(fadd(-0.9f, asfloat(v8))); // 06064
        if (ex) v22 = asuint(saturate(fmul(10.0f, asfloat(v8)))); // 0606c
    }
    live = live || j_06078; j_06078 = false; // 06078
    if (live) {
        ex = m18; // 06078
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v59)), fneg(asfloat(v58)))); // 06080
        if (ex) v7 = asuint(vmax(0.0f, asfloat(v7))); // 06088
        if (ex) v7 = asuint(vmin(asfloat(v60), asfloat(v7))); // 0608c
        if (ex) v7 = asuint(fmul(-1.442695f, asfloat(v7))); // 06090
        if (ex) v7 = asuint(exp2_(asfloat(v7))); // 06098
        if (ex) v11 = asuint(saturate(fadd(asfloat(s17), asfloat(v7)))); // 0609c
        if (ex) v8 = asuint(fsub(asfloat(s16), asfloat(v11))); // 060a4
        if (ex) v11 = asuint(fadd(fmul(asfloat(v22), asfloat(v8)), asfloat(v11))); // 060a8
    }
    live = live || j_060ac; j_060ac = false; // 060ac
    if (live) {
        if (ex) v7 = uint(int(asfloat(v38))); // 060b4
        if (ex) v54 = uint(int(asfloat(v6))); // 060b8
        if (ex) v8 = 0x0u; // 060bc
        s51 = s28 & 0x2u; scc = s51 != 0u; // 060c8
        if (ex) v41 = 0x3fu & v7; // 060cc
        if (ex) v40 = 0x3fu & v54; // 060d0
        vcc = ex && (0x0u == v35); // 060d4
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v39))); // 060d8
        if (ex) v49 = asuint(fmul(asfloat(v49), asfloat(v39))); // 060dc
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v41, v40, v8), 0)); v22 = asuint(t.x); } // 060e4
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 060f4
        if (ex) v36 = asuint(float(s8 & 0xffu)); // 060f8
        { uint2 w = cbv_at(e_1_e0, 136u); s66 = view_dword(w, 0u); s67 = view_dword(w, 1u); } // 060fc
        { uint2 w = cbv_at(e_1_e0, 336u); s52 = view_dword(w, 0u); s53 = view_dword(w, 1u); s54 = view_dword(w, 2u); s55 = view_dword(w, 3u); } // 06104
        { uint2 w = cbv_at(e_1_e0, 452u); s0 = view_dword(w, 0u); } // 0610c
        if (ex) v96 = asuint(fmul(0.618034f, asfloat(v36))); // 06114
        if (ex) v97 = asuint(fmul(0.25f, asfloat(s55))); // 06120
        scc = s0 != 0x0u; // 0612c
        m0 = ex && (0.0f < asfloat(v53)); // 06130
        m70 = scc ? ex : false; // 06138
        scc = s66 != 0x0u; // 0613c
        m68 = scc ? ex : false; // 06140
        m2 = vcc && m0; scc = m2; // 06144
        if (ex) v22 = asuint(fadd(fmul(0.618034f, asfloat(v36)), asfloat(v22))); // 0614c
        if (ex) v38 = asuint(fract_(asfloat(v22))); // 06154
        if (ex) v22 = asuint(fadd(asfloat(v38), asfloat(v38))); // 06158
        if (ex) v22 = asuint(fmul(3.1415927f, asfloat(v22))); // 0615c
        if (ex) v37 = asuint(fmul(0.15915494f, asfloat(v22))); // 06164
        if (ex) v37 = asuint(trunc_(asfloat(v37))); // 06168
        if (ex) v22 = asuint(fadd(fmul(asfloat(v22), 0.15915494f), fneg(asfloat(v37)))); // 0616c
        if (ex) v37 = asuint(fmul(asfloat(v47), asfloat(v39))); // 06174
        if (ex) v51 = asuint(sin_turns(asfloat(v22))); // 06178
        if (ex) v52 = asuint(cos_turns(asfloat(v22))); // 0617c
        if (ex) v22 = v8; // 06180
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 06184
        j_061dc = j_061dc || (!ex); live = !(!ex); // 06188
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v45 * STRIDE_0_260 + 12u); v8 = view_dword(w, 0u); } // 061a0
        if (ex) v8 = v8 >> (0x10u & 31u); // 061ac
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v8 * STRIDE_0_60 + 24u); v8 = view_dword(w, 0u); } // 061b0
        if (ex) v36 = 0x300000u & v8; // 061bc
        if (ex) v22 = bfe_u32(v8, 0x14u, 0x1u); // 061c4
        vcc = ex && (0x200000u == v36); // 061cc
        if (ex) v8 = vcc ? 0x1u : 0x0u; // 061d4
    }
    live = live || j_061dc; j_061dc = false; // 061dc
    if (live) {
        ex = m2; // 061dc
        m2 = ex && (0x0u != v22); // 061e8
        if (ex) v36 = 0x3f800000u; // 061f0
        if (ex) v45 = 0x0u; // 061f4
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 061fc
        scc = s8 != 0x0u; // 06208
        j_07450 = j_07450 || (!scc); live = !(!scc); // 0620c
    }
    if (live) {
        if (ex) v22 = asuint(fmul(asfloat(v25), asfloat(v46))); // 06218
        if (ex) v36 = asuint(vmin(abs(asfloat(v50)), asfloat(s90))); // 0621c
        vcc = ex && (0x6u != v44); // 06224
        if (ex) v22 = asuint(fadd(fmul(asfloat(v23), fneg(asfloat(v43))), fneg(asfloat(v22)))); // 06228
        if (ex) v36 = asuint(fmul(0.5f, asfloat(v36))); // 06230
        if (ex) v22 = asuint(fadd(fmul(asfloat(v42), fneg(asfloat(v24))), asfloat(v22))); // 06234
        if (ex) v42 = asuint(fmul(asfloat(s89), -0.5f)); // 0623c
        if (ex) v36 = vcc ? v36 : 0x0u; // 06244
        vcc = ex && m70; scc = vcc; // 06248
        if (ex) v22 = asuint(fmul(asfloat(v50), asfloat(v22))); // 0624c
        { uint2 w = cbv_at(e_1_e0, 80u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); } // 06254
        { uint2 w = cbv_at(e_1_e0, 144u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0625c
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 06268
        if (ex) v22 = asuint(med3_f32(asfloat(v22), asfloat(v42), asfloat(s90))); // 06270
        if (ex) v42 = asuint(fmul(asfloat(s75), asfloat(v38))); // 06278
        m14 = ex && (0x0u != v8); // 0627c
        if (ex) v44 = asuint(fadd(fmul(1.5f, abs(asfloat(v22))), asfloat(v36))); // 06284
        if (ex) v36 = asuint(fadd(fmul(asfloat(s54), asfloat(s33)), asfloat(v42))); // 06290
        if (ex) v46 = asuint(fadd(fmul(asfloat(s54), asfloat(s34)), asfloat(v42))); // 06298
        if (ex) v8 = asuint(fadd(fmul(asfloat(s54), asfloat(s32)), asfloat(v42))); // 062a0
        if (ex) v42 = asuint(fadd(fmul(asfloat(s8), asfloat(v48)), asfloat(s16))); // 062ac
        if (ex) v43 = asuint(fadd(fmul(asfloat(s9), asfloat(v49)), asfloat(s17))); // 062b4
        if (ex) v47 = s32; // 062bc
        if (ex) v45 = asuint(fadd(fmul(asfloat(s10), asfloat(v37)), asfloat(s18))); // 062c0
        if (ex) v22 = asuint(fsub(0.5f, asfloat(v8))); // 062c8
        if (ex) v36 = asuint(fsub(0.5f, asfloat(v36))); // 062cc
        if (ex) v46 = asuint(fsub(0.5f, asfloat(v46))); // 062d0
        if (ex) v8 = asuint(vmax(abs(asfloat(v42)), abs(asfloat(v43)))); // 062d4
        j_06300 = j_06300 || (!vcc); live = !(!vcc); // 062dc
    }
    if (live) {
        if (ex) v50 = asuint(fadd(-0.5f, asfloat(v45))); // 062e0
        if (ex) v50 = asuint(fadd(-0.4f, abs(asfloat(v50)))); // 062e4
        if (ex) v50 = asuint(vmax(0.0f, asfloat(v50))); // 062f0
        if (ex) v50 = asuint(fmul(5.0000005f, asfloat(v50))); // 062f4
        if (ex) v8 = asuint(vmax(asfloat(v50), asfloat(v8))); // 062fc
    }
    live = live || j_06300; j_06300 = false; // 06300
    if (live) {
        if (ex) v53 = 0x8u; // 06300
        m12 = ex; // 06304
        ex = ex && (asfloat(v8) < asfloat(v22)); // 06308
        j_06384 = j_06384 || (!ex); live = !(!ex); // 0630c
    }
    if (live) {
        if (ex) v22 = 0xffffffffu; // 06318
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 06320
        scc = s8 != 0x3f800000u; // 0632c
        j_06378 = j_06378 || (!scc); live = !(!scc); // 06330
    }
    if (live) {
        if (ex) v22 = uint(asfloat(s76)); // 06334
        if (ex) v22 = v22 * v54; // 06340
        if (ex) v22 = v22 + v7; // 06348
        if (ex) v50 = v22 >> (0x5u & 31u); // 0634c
        if (ex) v22 = 0x1u << (v22 & 31u); // 06350
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v50 * STRIDE_0_220 + 0u); v50 = view_dword(w, 0u); } // 0635c
        if (ex) v22 = v22 & v50; // 06368
        vcc = ex && (0x0u != v22); // 0636c
        if (ex) v22 = vcc ? 0xffffffffu : 0x0u; // 06370
    }
    live = live || j_06378; j_06378 = false; // 06378
    if (live) {
        vcc = ex && (0xffffffffu == v22); // 06378
        if (ex) v53 = vcc ? 0x9u : 0x8u; // 0637c
    }
    live = live || j_06384; j_06384 = false; // 06384
    if (live) {
        ex = m12; // 06384
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 06388
        { uint2 w = cbv_at(e_1_e0, 208u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); s28 = view_dword(w, 4u); s29 = view_dword(w, 5u); s30 = view_dword(w, 6u); s31 = view_dword(w, 7u); s32 = view_dword(w, 8u); s33 = view_dword(w, 9u); s34 = view_dword(w, 10u); s35 = view_dword(w, 11u); s36 = view_dword(w, 12u); s37 = view_dword(w, 13u); s38 = view_dword(w, 14u); s39 = view_dword(w, 15u); } // 06394
        vcc = ex && m70; scc = vcc; // 0639c
        if (ex) v58 = asuint(fadd(fmul(asfloat(v48), asfloat(s20)), asfloat(s28))); // 063a4
        if (ex) v59 = asuint(fadd(fmul(asfloat(v49), asfloat(s21)), asfloat(s29))); // 063ac
        if (ex) v50 = asuint(fadd(fmul(asfloat(v37), asfloat(s22)), asfloat(s30))); // 063b4
        if (ex) v22 = asuint(vmax(abs(asfloat(v58)), abs(asfloat(v59)))); // 063bc
        j_063e8 = j_063e8 || (!vcc); live = !(!vcc); // 063c4
    }
    if (live) {
        if (ex) v60 = asuint(fadd(-0.5f, asfloat(v50))); // 063c8
        if (ex) v60 = asuint(fadd(-0.4f, abs(asfloat(v60)))); // 063cc
        if (ex) v60 = asuint(vmax(0.0f, asfloat(v60))); // 063d8
        if (ex) v60 = asuint(fmul(5.0000005f, asfloat(v60))); // 063dc
        if (ex) v22 = asuint(vmax(asfloat(v60), asfloat(v22))); // 063e4
    }
    live = live || j_063e8; j_063e8 = false; // 063e8
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 063e8
        { uint2 w = cbv_at(e_1_e0, 208u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); s36 = view_dword(w, 8u); s37 = view_dword(w, 9u); s38 = view_dword(w, 10u); s39 = view_dword(w, 11u); s40 = view_dword(w, 12u); s41 = view_dword(w, 13u); s42 = view_dword(w, 14u); s43 = view_dword(w, 15u); } // 063f4
        if (ex) v62 = 0x2u | v53; // 063fc
        vcc = ex && (asfloat(v22) < asfloat(v36)); // 06400
        if (ex) v63 = vcc ? v62 : v53; // 06404
        vcc = ex && m70; scc = vcc; // 06408
        if (ex) v60 = asuint(fadd(fmul(asfloat(v48), asfloat(s24)), asfloat(s36))); // 06410
        if (ex) v61 = asuint(fadd(fmul(asfloat(v49), asfloat(s25)), asfloat(s37))); // 06418
        if (ex) v53 = asuint(fadd(fmul(asfloat(v37), asfloat(s26)), asfloat(s38))); // 06420
        if (ex) v36 = asuint(vmax(abs(asfloat(v60)), abs(asfloat(v61)))); // 06428
        j_06454 = j_06454 || (!vcc); live = !(!vcc); // 06430
    }
    if (live) {
        if (ex) v62 = asuint(fadd(-0.5f, asfloat(v53))); // 06434
        if (ex) v62 = asuint(fadd(-0.4f, abs(asfloat(v62)))); // 06438
        if (ex) v62 = asuint(vmax(0.0f, asfloat(v62))); // 06444
        if (ex) v62 = asuint(fmul(5.0000005f, asfloat(v62))); // 06448
        if (ex) v36 = asuint(vmax(asfloat(v62), asfloat(v36))); // 06450
    }
    live = live || j_06454; j_06454 = false; // 06454
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 06454
        { uint2 w = cbv_at(e_1_e0, 208u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 0645c
        if (ex) v64 = 0x4u | v63; // 06464
        m8 = ex && (asfloat(v36) < asfloat(v46)); // 06468
        vcc = ex && m70; scc = vcc; // 06470
        if (ex) v46 = m8 ? v64 : v63; // 06474
        if (ex) v62 = asuint(fadd(fmul(asfloat(v48), asfloat(s28)), asfloat(s44))); // 06480
        if (ex) v48 = s46; // 06488
        if (ex) v49 = asuint(fadd(fmul(asfloat(v49), asfloat(s29)), asfloat(s45))); // 0648c
        if (ex) v48 = asuint(fadd(fmul(asfloat(s30), asfloat(v37)), asfloat(v48))); // 06494
        if (ex) v37 = asuint(vmax(abs(asfloat(v62)), abs(asfloat(v49)))); // 06498
        j_064c4 = j_064c4 || (!vcc); live = !(!vcc); // 064a0
    }
    if (live) {
        if (ex) v63 = asuint(fadd(-0.5f, asfloat(v48))); // 064a4
        if (ex) v63 = asuint(fadd(-0.4f, abs(asfloat(v63)))); // 064a8
        if (ex) v63 = asuint(vmax(0.0f, asfloat(v63))); // 064b4
        if (ex) v63 = asuint(fmul(5.0000005f, asfloat(v63))); // 064b8
        if (ex) v37 = asuint(vmax(asfloat(v63), asfloat(v37))); // 064c0
    }
    live = live || j_064c4; j_064c4 = false; // 064c4
    if (live) {
        if (ex) v63 = firstbitlow(v46); // 064c4
        s43 = 0x0u; // 064e0
        vcc = ex && (0x1u == v63); // 064e4
        if (ex) v64 = asuint(float(int(v63))); // 064e8
        m12 = ex && (0x2u == v63); // 064ec
        m10 = ex && (0x3u == v63); // 064f4
        s42 = 0x14500000u; // 064fc
        if (ex) v42 = vcc ? v58 : v42; // 06504
        if (ex) v43 = vcc ? v59 : v43; // 06508
        if (ex) v46 = asuint(fadd(0.5f, asfloat(v64))); // 0650c
        s41 = 0xc00000u; // 06510
        s40 = 0x92u; // 06518
        if (ex) v42 = m12 ? v60 : v42; // 0651c
        if (ex) v43 = m12 ? v61 : v43; // 06524
        if (ex) v61 = asuint(fadd(-35.0f, asfloat(v39))); // 0652c
        if (ex) v66 = asuint(rcp_(asfloat(s52))); // 06534
        if (ex) v50 = vcc ? v50 : v45; // 06538
        if (ex) v58 = m10 ? v62 : v42; // 0653c
        if (ex) v42 = asuint(fmul(0.25f, asfloat(v46))); // 06544
        if (ex) v43 = m10 ? v49 : v43; // 0654c
        if (ex) v46 = 0x9u + v63; // 06554
        if (ex) v61 = asuint(saturate(fmul(-0.05f, asfloat(v61)))); // 06558
        if (ex) v50 = m12 ? v53 : v50; // 06564
        if (ex) v42 = asuint(fadd(fmul(0.25f, asfloat(v43)), asfloat(v42))); // 0656c
        if (ex) v43 = asuint(fadd(0.5f, asfloat(v58))); // 06574
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v46 * 16u + 8u); v46 = view_dword(w, 0u); } // 0657c
        if (ex) v61 = asuint(fadd(asfloat(v61), asfloat(v61))); // 06584
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v58 = asuint(t.x); v59 = asuint(t.y); v60 = asuint(t.z); } // 06588
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 065a0
        if (ex) v61 = asuint(fadd(fmul(asfloat(v64), asfloat(v61)), 1.0f)); // 065a8
        { uint2 w = cbv_at(e_1_120, 292u); s31 = view_dword(w, 0u); } // 065b4
        { uint2 w = cbv_at(e_1_e0, 272u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 065bc
        { uint2 w = cbv_at(e_1_e0, 304u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 065c4
        if (ex) v49 = asuint(fmul(asfloat(s29), asfloat(v25))); // 065cc
        if (ex) v49 = asuint(fadd(fmul(asfloat(s28), asfloat(v23)), asfloat(v49))); // 065d0
        if (ex) v49 = asuint(fadd(fmul(asfloat(s30), asfloat(v24)), asfloat(v49))); // 065d4
        if (ex) v62 = s21; // 065dc
        if (ex) v65 = s17; // 065e0
        if (ex) v67 = s25; // 065e4
        if (ex) v62 = vcc ? v62 : s20; // 065e8
        if (ex) v65 = vcc ? v65 : s16; // 065ec
        if (ex) v64 = vcc ? v67 : s24; // 065f0
        if (ex) v67 = asuint(saturate(fadd(asfloat(v49), 1.0f))); // 065f4
        if (ex) v62 = m12 ? s22 : v62; // 065fc
        if (ex) v65 = m12 ? s18 : v65; // 06604
        if (ex) v45 = m10 ? s19 : v65; // 0660c
        m8 = ex && (1.0f == asfloat(v59)); // 06618
        m16 = ex && (1.0f == asfloat(v58)); // 06624
        if (ex) v58 = asuint(rcp_(asfloat(v61))); // 0662c
        if (ex) v59 = m12 ? s26 : v64; // 06630
        if (ex) v61 = m10 ? s23 : v62; // 06638
        if (ex) v62 = asuint(fmul(asfloat(v67), asfloat(v66))); // 06640
        m18 = ex && (1.0f == asfloat(v60)); // 06644
        m8 = m16 && m8; scc = m8; // 0664c
        if (ex) v53 = m10 ? s27 : v59; // 06650
        if (ex) v60 = m10 ? v48 : v50; // 06658
        if (ex) v59 = asuint(fadd(fmul(asfloat(v61), asfloat(v62)), asfloat(v45))); // 06660
        m8 = m18 && m8; scc = m8; // 06668
        if (ex) v44 = asuint(fmul(asfloat(v44), asfloat(v58))); // 0666c
        m16 = m8 && ex; scc = m16; // 06670
        m8 = ex && (0.0f < asfloat(v49)); // 06674
        m16 = m16 != ex; scc = m16; // 0667c
        if (ex) v48 = asuint(vmin(asfloat(v59), asfloat(v53))); // 06680
    }
    // ---- exchange count 3: s_bcnt1 of s[16:17] at 06684. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m16) InterlockedAdd(xcount[3u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_3 = xcount[3u * 2u + (gi >> 6u)];
    if (live) {
        s16 = xc_3; scc = s16 != 0u; // s_bcnt1 over the console wave: exchange count 3 // 06684
        s18 = scc ? 0x0u : 0x1u; // 06688
        m16 = ex && (0x0u == v63); // 0668c
        scc = s31 != 0x0u; // 06694
        if (ex) v53 = v45; // 06698
        if (ex) v50 = asuint(fmul(asfloat(v38), asfloat(v48))); // 0669c
        if (ex) v44 = asuint(fadd(fmul(fneg(asfloat(v44)), asfloat(v46)), asfloat(v60))); // 066a0
        m40 = ex && (s18 != 0x0u); // 066a8
        m52 = scc ? ex : false; // 066b0
        m14 = m14 && m8; scc = m14; // 066b4
        m14 = m16 && m14; scc = m14; // 066b8
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 066bc
        if (ex) v49 = asuint(fsub(1.0f, abs(asfloat(v49)))); // 066c0
        if (ex) v49 = asuint(fadd(fmul(7.0f, asfloat(v49)), 2.0f)); // 066c8
        if (ex) v50 = asuint(fadd(fmul(asfloat(v48), asfloat(v49)), asfloat(v50))); // 066d4
        if (ex) v53 = asuint(fmul(asfloat(v45), asfloat(v49))); // 066d8
        ex = m14; // 066dc
        if (ex) v48 = asuint(fadd(asfloat(v53), asfloat(v50))); // 066f0
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v11))); // 066f4
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(v48))); // 066f8
        if (ex) v48 = asuint(saturate(fmul(1.3333334f, asfloat(v49)))); // 066fc
        { uint2 w = cbv_at(e_0_860, 1852u); s42 = view_dword(w, 0u); } // 0670c
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 06714
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0671c
        s14 = s42 & 0x3u; scc = s14 != 0u; // 06728
        if (ex) v49 = asuint(fsub(asfloat(v57), asfloat(s18))); // 0672c
        scc = s14 != 0x0u; // 06730
        m18 = scc ? ex : false; // 06734
        m14 = ex && (asfloat(s31) > asfloat(v49)); // 06738
        m14 = m14 && m18; scc = m14; // 06740
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 06744
        j_06a24 = j_06a24 || (!ex); live = !(!ex); // 06748
    }
    if (live) {
        if (ex) v53 = s30; // 06754
        if (ex) v58 = s29; // 06758
        if (ex) v60 = s28; // 0675c
        s18 = s42 & 0x8u; scc = s18 != 0u; // 06760
        scc = s18 != 0x0u; // 06764
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 0676c
        if (ex) v50 = s34; // 06778
        if (ex) v57 = s33; // 0677c
        if (ex) v59 = s32; // 06780
        j_06948 = j_06948 || (!scc); live = !(!scc); // 06784
    }
    if (live) {
        if (ex) v50 = asuint(fsub(asfloat(v55), asfloat(s16))); // 06788
        if (ex) v53 = asuint(fsub(asfloat(v56), asfloat(s17))); // 0678c
        s44 = 0x92u; // 06798
        s45 = 0xc00000u; // 0679c
        s46 = 0x14500000u; // 067a4
        s47 = 0x0u; // 067ac
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 067b4
        if (ex) v55 = asuint(fmul(asfloat(s22), 0.5f)); // 067c0
        if (ex) v56 = asuint(fmul(asfloat(s23), 0.5f)); // 067c8
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(s22)), asfloat(s20))); // 067d0
        if (ex) v58 = asuint(fadd(fmul(0.5f, asfloat(s23)), asfloat(s21))); // 067d8
        if (ex) v59 = asuint(rcp_(asfloat(s18))); // 067e0
        if (ex) v57 = asuint(fsub(asfloat(v50), asfloat(v57))); // 067e4
        if (ex) v58 = asuint(fsub(asfloat(v53), asfloat(v58))); // 067e8
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 067ec
        if (ex) v56 = asuint(rcp_(asfloat(v56))); // 067f0
        if (ex) v55 = asuint(saturate(fmul(abs(asfloat(v57)), asfloat(v55)))); // 067f4
        if (ex) v57 = asuint(rcp_(asfloat(s22))); // 067fc
        if (ex) v56 = asuint(saturate(fmul(abs(asfloat(v58)), asfloat(v56)))); // 06800
        if (ex) v63 = asuint(vmax(asfloat(v55), asfloat(v56))); // 06808
        if (ex) v55 = asuint(fsub(asfloat(v50), asfloat(s20))); // 0680c
        if (ex) v56 = asuint(fsub(asfloat(v53), asfloat(s21))); // 06810
        if (ex) v50 = asuint(fsub(asfloat(v50), asfloat(s16))); // 06814
        if (ex) v53 = asuint(fsub(asfloat(v53), asfloat(s17))); // 06818
        if (ex) v63 = asuint(fadd(-0.8f, asfloat(v63))); // 0681c
        if (ex) v64 = asuint(fmul(asfloat(v55), asfloat(v57))); // 06824
        if (ex) v55 = asuint(rcp_(asfloat(s23))); // 06828
        if (ex) v50 = asuint(fmul(asfloat(v50), asfloat(v59))); // 06834
        if (ex) v63 = asuint(saturate(fmul(5.0000005f, asfloat(v63)))); // 06838
        if (ex) v59 = asuint(rcp_(asfloat(s19))); // 06844
        if (ex) v66 = asuint(fadd(fmul(-2.0f, asfloat(v63)), 3.0f)); // 06848
        if (ex) v65 = asuint(fadd(fmul(fneg(asfloat(v56)), asfloat(v55)), 1.0f)); // 06850
        if (ex) v66 = asuint(fmul(asfloat(v63), asfloat(v66))); // 06858
        if (ex) v53 = asuint(fadd(fmul(fneg(asfloat(v53)), asfloat(v59)), 1.0f)); // 0685c
        if (ex) v63 = asuint(fmul(asfloat(v63), asfloat(v66))); // 06864
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 0686c
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v50), asfloat(v53)), 0.0f); v59 = asuint(t.x); v60 = asuint(t.y); v61 = asuint(t.z); v62 = asuint(t.w); } // 06888
        if (ex) v59 = asuint(fsub(asfloat(v59), asfloat(v55))); // 068a4
        if (ex) v60 = asuint(fsub(asfloat(v60), asfloat(v56))); // 068a8
        if (ex) v61 = asuint(fsub(asfloat(v61), asfloat(v57))); // 068ac
        if (ex) v62 = asuint(fsub(asfloat(v62), asfloat(v58))); // 068b0
        if (ex) v66 = asuint(fadd(fmul(asfloat(v59), asfloat(v63)), asfloat(v55))); // 068b4
        if (ex) v67 = asuint(fadd(fmul(asfloat(v60), asfloat(v63)), asfloat(v56))); // 068bc
        if (ex) v68 = asuint(fadd(fmul(asfloat(v61), asfloat(v63)), asfloat(v57))); // 068c4
        if (ex) v69 = asuint(fadd(fmul(asfloat(v62), asfloat(v63)), asfloat(v58))); // 068cc
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v55 = asuint(t.x); v56 = asuint(t.y); v57 = asuint(t.z); v58 = asuint(t.w); } // 068d8
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v50), asfloat(v53)), 0.0f); v59 = asuint(t.x); v60 = asuint(t.y); v61 = asuint(t.z); v62 = asuint(t.w); } // 068f4
        if (ex) v50 = asuint(fsub(asfloat(v59), asfloat(v55))); // 06904
        if (ex) v53 = asuint(fsub(asfloat(v60), asfloat(v56))); // 06908
        if (ex) v59 = asuint(fsub(asfloat(v61), asfloat(v57))); // 0690c
        if (ex) v60 = asuint(fsub(asfloat(v62), asfloat(v58))); // 06910
        if (ex) v55 = asuint(fadd(fmul(asfloat(v50), asfloat(v63)), asfloat(v55))); // 06914
        if (ex) v53 = asuint(fadd(fmul(asfloat(v53), asfloat(v63)), asfloat(v56))); // 06918
        if (ex) v56 = asuint(fadd(fmul(asfloat(v59), asfloat(v63)), asfloat(v57))); // 06920
        if (ex) v61 = asuint(fadd(fmul(asfloat(v60), asfloat(v63)), asfloat(v58))); // 06928
        if (ex) v59 = asuint(fmul(asfloat(v66), asfloat(v69))); // 06930
        if (ex) v57 = asuint(fmul(asfloat(v67), asfloat(v69))); // 06934
        if (ex) v50 = asuint(fmul(asfloat(v68), asfloat(v69))); // 06938
        if (ex) v58 = asuint(fmul(asfloat(v53), asfloat(v61))); // 0693c
        if (ex) v60 = asuint(fmul(asfloat(v55), asfloat(v61))); // 06940
        if (ex) v53 = asuint(fmul(asfloat(v56), asfloat(v61))); // 06944
    }
    live = live || j_06948; j_06948 = false; // 06948
    if (live) {
        s16 = s42 & 0x28u; scc = s16 != 0u; // 06948
        scc = s16 == 0x28u; // 0694c
        j_0696c = j_0696c || (!scc); live = !(!scc); // 06950
    }
    if (live) {
        if (ex) v59 = asuint(fmul(asfloat(s32), asfloat(v59))); // 06954
        if (ex) v57 = asuint(fmul(asfloat(s33), asfloat(v57))); // 06958
        if (ex) v50 = asuint(fmul(asfloat(s34), asfloat(v50))); // 0695c
        if (ex) v60 = asuint(fmul(asfloat(s28), asfloat(v60))); // 06960
        if (ex) v58 = asuint(fmul(asfloat(s29), asfloat(v58))); // 06964
        if (ex) v53 = asuint(fmul(asfloat(s30), asfloat(v53))); // 06968
    }
    live = live || j_0696c; j_0696c = false; // 0696c
    if (live) {
        s16 = s42 & 0x10u; scc = s16 != 0u; // 0696c
        scc = s16 != 0x0u; // 06970
        j_069c0 = j_069c0 || (!scc); live = !(!scc); // 06974
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 06984
        if (ex) v55 = asuint(fsub(asfloat(s16), asfloat(v59))); // 06990
        if (ex) v56 = asuint(fsub(asfloat(s17), asfloat(v57))); // 06994
        if (ex) v61 = asuint(fsub(asfloat(s18), asfloat(v50))); // 06998
        if (ex) v62 = asuint(fsub(asfloat(s20), asfloat(v60))); // 0699c
        if (ex) v63 = asuint(fsub(asfloat(s21), asfloat(v58))); // 069a0
        if (ex) v64 = asuint(fsub(asfloat(s22), asfloat(v53))); // 069a4
        if (ex) v59 = asuint(fadd(fmul(asfloat(s19), asfloat(v55)), asfloat(v59))); // 069a8
        if (ex) v57 = asuint(fadd(fmul(asfloat(s19), asfloat(v56)), asfloat(v57))); // 069ac
        if (ex) v50 = asuint(fadd(fmul(asfloat(s19), asfloat(v61)), asfloat(v50))); // 069b0
        if (ex) v60 = asuint(fadd(fmul(asfloat(s19), asfloat(v62)), asfloat(v60))); // 069b4
        if (ex) v58 = asuint(fadd(fmul(asfloat(s19), asfloat(v63)), asfloat(v58))); // 069b8
        if (ex) v53 = asuint(fadd(fmul(asfloat(s19), asfloat(v64)), asfloat(v53))); // 069bc
    }
    live = live || j_069c0; j_069c0 = false; // 069c0
    if (live) {
        if (ex) v55 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 069c8
        if (ex) v56 = asuint(vmax(asfloat(v60), asfloat(v59))); // 069d4
        if (ex) v57 = asuint(vmax(asfloat(v58), asfloat(v57))); // 069d8
        if (ex) v49 = asuint(fsub(asfloat(s31), asfloat(v49))); // 069dc
        if (ex) v50 = asuint(vmax(asfloat(v53), asfloat(v50))); // 069e0
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 069e4
        if (ex) v53 = asuint(fadd(asfloat(v56), asfloat(v57))); // 069e8
        if (ex) v50 = asuint(fadd(asfloat(v53), asfloat(v50))); // 069ec
        if (ex) v49 = asuint(fmul(asfloat(v49), asfloat(v55))); // 069f0
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 069f8
        if (ex) v49 = asuint(vmax(0.0f, asfloat(v49))); // 06a00
        if (ex) v49 = asuint(fmul(asfloat(v50), asfloat(v49))); // 06a04
        if (ex) v49 = asuint(fmul(asfloat(s16), asfloat(v49))); // 06a0c
        if (ex) v49 = asuint(fmul(-1.442695f, asfloat(v49))); // 06a10
        if (ex) v49 = asuint(exp2_(asfloat(v49))); // 06a18
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v49))); // 06a1c
        if (ex) v48 = asuint(vmax(asfloat(v48), asfloat(v49))); // 06a20
    }
    live = live || j_06a24; j_06a24 = false; // 06a24
    if (live) {
        ex = m14; // 06a24
        if (ex) v48 = asuint(saturate(vmax(asfloat(v48), asfloat(v48)))); // 06a38
        if (ex) v53 = 0x8u & v30; // 06a40
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 06a48
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 06a50
        if (ex) v49 = s24; // 06a5c
        if (ex) v47 = vcc ? s21 : v47; // 06a60
        if (ex) v50 = asuint(fadd(fmul(asfloat(s17), asfloat(v48)), asfloat(s16))); // 06a68
        m20 = ex; // 06a70
        if (ex) v48 = vcc ? s25 : v49; // 06a74
        if (ex) v47 = m12 ? s22 : v47; // 06a7c
        if (ex) v49 = m12 ? s26 : v48; // 06a84
        if (ex) v48 = m10 ? s23 : v47; // 06a8c
        if (ex) v47 = m10 ? s27 : v49; // 06a94
        if (ex) v49 = asuint(fmul(asfloat(v47), asfloat(v50))); // 06a9c
        if (ex) v50 = 0x3f800000u; // 06aa0
        ex = ex && (0x0u == v53); // 06aa4
        j_06ac8 = j_06ac8 || (!ex); live = !(!ex); // 06aa8
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v7, v54), 0)); v50 = asuint(t.x); } // 06abc
    }
    live = live || j_06ac8; j_06ac8 = false; // 06ac8
    if (live) {
        ex = m20; // 06ac8
        if (ex) v47 = 0x0u; // 06acc
        m20 = ex; // 06ad0
        ex = ex && (0.0f < asfloat(v50)); // 06ad8
        j_06b10 = j_06b10 || (!ex); live = !(!ex); // 06adc
    }
    if (live) {
        if (ex) v47 = v50; // 06ae8
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 06af0
        if (ex) v7 = asuint(fadd(asfloat(s14), -1.0f)); // 06afc
        if (ex) v7 = asuint(fadd(fmul(asfloat(v50), asfloat(v7)), 1.0f)); // 06b04
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v7))); // 06b0c
    }
    live = live || j_06b10; j_06b10 = false; // 06b10
    if (live) {
        ex = m20; // 06b10
        vcc = ex && m40; scc = vcc; // 06b14
        j_07468 = j_07468 || (!vcc); live = !(!vcc); // 06b18
    }
    if (live) {
        vcc = ex && (2.0f > asfloat(v48)); // 06b1c
        m12 = m10 || vcc; scc = m12; // 06b20
        vcc = ex && m52; scc = vcc; // 06b24
        if (ex) v53 = m12 ? 0x1u : 0x0u; // 06b28
        j_06bac = j_06bac || (!vcc); live = !(!vcc); // 06b30
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 06b34
        m12 = m12 != true; scc = m12; // 06b38
        { bool t = m12; m24 = ex; ex = ex && t; scc = ex; } // 06b3c
        j_06b9c = j_06b9c || (!ex); live = !(!ex); // 06b40
    }
    if (live) {
        s20 = 0x92u; // 06b4c
        s21 = 0xc00000u; // 06b50
        s22 = 0x14000000u; // 06b58
        s23 = 0x0u; // 06b5c
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v53 = asuint(t.x); v54 = asuint(t.y); } // 06b64
        if (ex) v7 = asuint(fsub(asfloat(v44), asfloat(v53))); // 06b74
        if (ex) v50 = asuint(fadd(fmul(0.5f, asfloat(v46)), asfloat(v54))); // 06b78
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 06b80
        vcc = ex && (asfloat(v44) > asfloat(v50)); // 06b84
        m12 = ex && (!(2.0f < asfloat(v7))); // 06b88
        m12 = m12 || vcc; scc = m12; // 06b90
        if (ex) v7 = m12 ? 0xffffffffu : 0x0u; // 06b94
    }
    live = live || j_06b9c; j_06b9c = false; // 06b9c
    if (live) {
        ex = m24; // 06b9c
        vcc = ex && (0xffffffffu == v7); // 06ba0
        if (ex) v53 = vcc ? 0x1u : 0x0u; // 06ba4
    }
    live = live || j_06bac; j_06bac = false; // 06bac
    if (live) {
        if (ex) v7 = asuint(fadd(asfloat(s54), asfloat(s54))); // 06bb4
        if (ex) v50 = asuint(fadd(asfloat(v97), asfloat(v97))); // 06bbc
        if (ex) v54 = asuint(fadd(0.0f, asfloat(v44))); // 06bc0
        if (ex) v55 = v43; // 06bc4
        s20 = 0x3092u; // 06bc8
        if (ex) v57 = asuint(fmul(asfloat(v52), asfloat(v7))); // 06bcc
        if (ex) v58 = asuint(fmul(asfloat(v51), asfloat(v50))); // 06bd0
        if (ex) v56 = asuint(fmul(asfloat(v51), asfloat(v7))); // 06bd4
        if (ex) v59 = asuint(fmul(asfloat(v52), asfloat(v50))); // 06bd8
        if (ex) v7 = asuint(fadd(fmul(asfloat(v51), asfloat(v7)), asfloat(v43))); // 06bdc
        if (ex) v50 = asuint(fadd(fmul(asfloat(v52), asfloat(v50)), asfloat(v42))); // 06be4
        if (ex) v57 = asuint(fadd(fmul(fneg(asfloat(v57)), 0.5f), asfloat(v43))); // 06bec
        if (ex) v58 = asuint(fadd(fmul(0.5f, asfloat(v58)), asfloat(v42))); // 06bf4
        s21 = 0xc00000u; // 06bfc
        s22 = 0x18500000u; // 06c04
        s23 = 0x0u; // 06c0c
        if (ex) v55 = asuint(fadd(fmul(0.25f, asfloat(v56)), asfloat(v55))); // 06c10
        if (ex) v56 = asuint(fadd(fmul(0.25f, fneg(asfloat(v59))), asfloat(v42))); // 06c18
        m36 = ex; // 06c24
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v7), asfloat(v50)), asfloat(v54)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 06c2c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v57), asfloat(v58)), asfloat(v54)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 06c38
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v55), asfloat(v56)), asfloat(v54)), 0.0f, 0.0f, 0.0f); v54 = asuint(t.x); } // 06c44
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v50))); // 06c54
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v54))); // 06c5c
        if (ex) v50 = asuint(fmul(0.33333334f, asfloat(v7))); // 06c60
        if (ex) v7 = 0x0u; // 06c68
        ex = ex && (0x0u == v53); // 06c6c
        j_0743c = j_0743c || (!ex); live = !(!ex); // 06c70
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v50))); // 06c74
        if (ex) v53 = 0x0u; // 06c7c
        m12 = m8 != true; scc = m12; // 06c80
        m12 = m12 || vcc; scc = m12; // 06c84
        { bool t = m12; m38 = ex; ex = ex && t; scc = ex; } // 06c88
        j_07430 = j_07430 || (!ex); live = !(!ex); // 06c8c
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v51), asfloat(v48))); // 06c90
        if (ex) v51 = asuint(fmul(asfloat(v52), asfloat(v48))); // 06c94
        if (ex) v52 = v43; // 06ca0
        if (ex) v53 = v42; // 06ca4
        if (ex) v54 = asuint(fmul(asfloat(s54), asfloat(v7))); // 06ca8
        if (ex) v55 = asuint(fmul(asfloat(v97), asfloat(v51))); // 06cac
        if (ex) v7 = asuint(fmul(asfloat(v97), asfloat(v7))); // 06cb0
        if (ex) v51 = asuint(fmul(asfloat(s54), asfloat(v51))); // 06cb4
        s20 = 0x92u; // 06cb8
        if (ex) v56 = asuint(fmul(-0.9659258f, asfloat(v54))); // 06cbc
        if (ex) v57 = asuint(fmul(0.9659258f, asfloat(v55))); // 06cc4
        if (ex) v59 = asuint(fmul(-0.70710665f, asfloat(v7))); // 06ccc
        if (ex) v58 = asuint(fmul(-0.70710665f, asfloat(v51))); // 06cd4
        if (ex) v60 = asuint(fmul(-0.25881916f, asfloat(v54))); // 06cdc
        if (ex) v56 = asuint(fadd(fmul(0.25881907f, asfloat(v51)), asfloat(v56))); // 06ce4
        if (ex) v57 = asuint(fadd(fmul(0.25881907f, asfloat(v7)), asfloat(v57))); // 06cec
        if (ex) v61 = asuint(fmul(0.25881916f, asfloat(v55))); // 06cf4
        if (ex) v58 = asuint(fadd(fmul(0.7071069f, asfloat(v54)), asfloat(v58))); // 06cfc
        if (ex) v59 = asuint(fadd(fmul(-0.7071069f, asfloat(v55)), asfloat(v59))); // 06d04
        if (ex) v52 = asuint(fadd(fmul(0.044194173f, asfloat(v56)), asfloat(v52))); // 06d0c
        if (ex) v56 = v43; // 06d14
        if (ex) v53 = asuint(fadd(fmul(0.044194173f, asfloat(v57)), asfloat(v53))); // 06d18
        if (ex) v57 = v42; // 06d20
        s21 = 0xc00000u; // 06d24
        s22 = 0x14000000u; // 06d2c
        s23 = 0x0u; // 06d30
        if (ex) v62 = asuint(fmul(-0.9659257f, asfloat(v7))); // 06d34
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v53)), 0.0f); v52 = asuint(t.x); } // 06d40
        if (ex) v56 = asuint(fadd(fmul(0.095090725f, asfloat(v58)), asfloat(v56))); // 06d4c
        if (ex) v57 = asuint(fadd(fmul(0.095090725f, asfloat(v59)), asfloat(v57))); // 06d54
        if (ex) v59 = asuint(fmul(-0.9659257f, asfloat(v51))); // 06d5c
        if (ex) v60 = asuint(fadd(fmul(0.9659258f, asfloat(v51)), asfloat(v60))); // 06d64
        if (ex) v53 = v43; // 06d6c
        if (ex) v61 = asuint(fadd(fmul(0.9659258f, asfloat(v7)), asfloat(v61))); // 06d70
        if (ex) v58 = v42; // 06d78
        if (ex) v63 = asuint(fmul(-0.70710677f, asfloat(v55))); // 06d7c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v57)), 0.0f); v56 = asuint(t.x); } // 06d84
        if (ex) v53 = asuint(fadd(fmul(0.157518f, asfloat(v60)), asfloat(v53))); // 06d90
        if (ex) v59 = asuint(fadd(fmul(-0.25881943f, asfloat(v54)), asfloat(v59))); // 06d98
        if (ex) v58 = asuint(fadd(fmul(0.157518f, asfloat(v61)), asfloat(v58))); // 06da0
        if (ex) v57 = v43; // 06da8
        if (ex) v61 = asuint(fmul(0.70710677f, asfloat(v54))); // 06dac
        if (ex) v62 = asuint(fadd(fmul(0.25881943f, asfloat(v55)), asfloat(v62))); // 06db4
        if (ex) v60 = v42; // 06dbc
        if (ex) v64 = asuint(fmul(-0.2588195f, asfloat(v7))); // 06dc0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v53), asfloat(v58)), 0.0f); v53 = asuint(t.x); } // 06dc8
        if (ex) v57 = asuint(fadd(fmul(0.22963966f, asfloat(v59)), asfloat(v57))); // 06dd4
        if (ex) v61 = asuint(fadd(fmul(0.7071068f, asfloat(v51)), asfloat(v61))); // 06ddc
        if (ex) v60 = asuint(fadd(fmul(0.22963966f, asfloat(v62)), asfloat(v60))); // 06de4
        if (ex) v58 = v43; // 06dec
        if (ex) v62 = asuint(fmul(-0.2588195f, asfloat(v51))); // 06df0
        if (ex) v63 = asuint(fadd(fmul(0.7071068f, asfloat(v7)), asfloat(v63))); // 06df8
        if (ex) v59 = v42; // 06e00
        if (ex) v65 = asuint(fmul(-0.25881726f, asfloat(v7))); // 06e04
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v60)), 0.0f); v57 = asuint(t.x); } // 06e0c
        if (ex) v58 = asuint(fadd(fmul(0.31029314f, asfloat(v61)), asfloat(v58))); // 06e18
        if (ex) v62 = asuint(fadd(fmul(-0.9659257f, asfloat(v54)), asfloat(v62))); // 06e20
        if (ex) v59 = asuint(fadd(fmul(0.31029314f, asfloat(v63)), asfloat(v59))); // 06e28
        if (ex) v60 = v43; // 06e30
        if (ex) v63 = asuint(fmul(-0.25881726f, asfloat(v51))); // 06e34
        if (ex) v64 = asuint(fadd(fmul(0.9659257f, asfloat(v55)), asfloat(v64))); // 06e3c
        if (ex) v61 = v42; // 06e44
        if (ex) v66 = asuint(fmul(0.70710707f, asfloat(v55))); // 06e48
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v58 = asuint(t.x); } // 06e50
        if (ex) v60 = asuint(fadd(fmul(0.3986559f, asfloat(v62)), asfloat(v60))); // 06e5c
        if (ex) v63 = asuint(fadd(fmul(0.9659263f, asfloat(v54)), asfloat(v63))); // 06e64
        if (ex) v61 = asuint(fadd(fmul(0.3986559f, asfloat(v64)), asfloat(v61))); // 06e6c
        if (ex) v59 = v43; // 06e74
        if (ex) v64 = asuint(fmul(-0.70710707f, asfloat(v54))); // 06e78
        if (ex) v65 = asuint(fadd(fmul(-0.9659263f, asfloat(v55)), asfloat(v65))); // 06e80
        if (ex) v62 = v42; // 06e88
        if (ex) v67 = asuint(fmul(-0.96592563f, asfloat(v7))); // 06e8c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v60 = asuint(t.x); } // 06e94
        if (ex) v59 = asuint(fadd(fmul(0.49410588f, asfloat(v63)), asfloat(v59))); // 06ea0
        if (ex) v64 = asuint(fadd(fmul(0.70710653f, asfloat(v51)), asfloat(v64))); // 06ea8
        if (ex) v62 = asuint(fadd(fmul(0.49410588f, asfloat(v65)), asfloat(v62))); // 06eb0
        if (ex) v61 = v43; // 06eb8
        if (ex) v65 = asuint(fmul(-0.96592563f, asfloat(v51))); // 06ebc
        if (ex) v66 = asuint(fadd(fmul(0.70710653f, asfloat(v7)), asfloat(v66))); // 06ec4
        if (ex) v63 = v42; // 06ecc
        if (ex) v68 = asuint(fmul(-0.258816f, asfloat(v55))); // 06ed0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v62)), 0.0f); v59 = asuint(t.x); } // 06ed8
        if (ex) v61 = asuint(fadd(fmul(0.5961513f, asfloat(v64)), asfloat(v61))); // 06ee4
        if (ex) v65 = asuint(fadd(fmul(0.25881982f, asfloat(v54)), asfloat(v65))); // 06eec
        if (ex) v63 = asuint(fadd(fmul(0.5961513f, asfloat(v66)), asfloat(v63))); // 06ef4
        if (ex) v62 = v43; // 06efc
        if (ex) v66 = asuint(fmul(0.258816f, asfloat(v54))); // 06f00
        if (ex) v67 = asuint(fadd(fmul(-0.25881982f, asfloat(v55)), asfloat(v67))); // 06f08
        if (ex) v64 = v42; // 06f10
        if (ex) v69 = asuint(fmul(-0.70710796f, asfloat(v7))); // 06f14
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v63)), 0.0f); v61 = asuint(t.x); } // 06f1c
        if (ex) v62 = asuint(fadd(fmul(0.7043906f, asfloat(v65)), asfloat(v62))); // 06f28
        if (ex) v66 = asuint(fadd(fmul(0.96592665f, asfloat(v51)), asfloat(v66))); // 06f30
        if (ex) v64 = asuint(fadd(fmul(0.7043906f, asfloat(v67)), asfloat(v64))); // 06f38
        if (ex) v63 = v43; // 06f40
        if (ex) v67 = asuint(fmul(-0.70710796f, asfloat(v51))); // 06f44
        if (ex) v68 = asuint(fadd(fmul(0.96592665f, asfloat(v7)), asfloat(v68))); // 06f4c
        if (ex) v65 = v42; // 06f54
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v64)), 0.0f); v62 = asuint(t.x); } // 06f58
        if (ex) v63 = asuint(fadd(fmul(0.8184876f, asfloat(v66)), asfloat(v63))); // 06f64
        if (ex) v67 = asuint(fadd(fmul(-0.70710564f, asfloat(v54)), asfloat(v67))); // 06f6c
        if (ex) v64 = v43; // 06f74
        if (ex) v54 = asuint(fmul(0.96592575f, asfloat(v54))); // 06f78
        if (ex) v65 = asuint(fadd(fmul(0.8184876f, asfloat(v68)), asfloat(v65))); // 06f80
        if (ex) v69 = asuint(fadd(fmul(0.70710564f, asfloat(v55)), asfloat(v69))); // 06f88
        if (ex) v66 = v42; // 06f90
        if (ex) v55 = asuint(fmul(-0.96592575f, asfloat(v55))); // 06f94
        if (ex) v54 = asuint(fadd(fmul(0.25881922f, asfloat(v51)), asfloat(v54))); // 06f9c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v65)), 0.0f); v63 = asuint(t.x); } // 06fa4
        if (ex) v64 = asuint(fadd(fmul(0.9381556f, asfloat(v67)), asfloat(v64))); // 06fb0
        if (ex) v66 = asuint(fadd(fmul(0.9381556f, asfloat(v69)), asfloat(v66))); // 06fb8
        if (ex) v55 = asuint(fadd(fmul(0.25881922f, asfloat(v7)), asfloat(v55))); // 06fc0
        if (ex) v7 = v43; // 06fc8
        if (ex) v51 = v42; // 06fcc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v64), asfloat(v66)), 0.0f); v64 = asuint(t.x); } // 06fd0
        if (ex) v7 = asuint(fadd(fmul(1.0631465f, asfloat(v54)), asfloat(v7))); // 06fdc
        if (ex) v51 = asuint(fadd(fmul(1.0631465f, asfloat(v55)), asfloat(v51))); // 06fe4
        if (ex) v54 = asuint(fadd(fmul(asfloat(v47), 0.5f), 0.5f)); // 06fec
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v7), asfloat(v51)), 0.0f); v7 = asuint(t.x); } // 06ff4
        if (ex) v51 = asuint(fadd(asfloat(v45), asfloat(v45))); // 07000
        if (ex) v51 = asuint(fmul(asfloat(v54), asfloat(v51))); // 07004
        if (ex) v51 = asuint(fmul(asfloat(v48), asfloat(v51))); // 07008
        if (ex) v54 = asuint(fadd(fmul(0.044194173f, fneg(asfloat(v51))), asfloat(v44))); // 0700c
        if (ex) v55 = asuint(fadd(fmul(0.095090725f, fneg(asfloat(v51))), asfloat(v44))); // 07018
        if (ex) v65 = asuint(fadd(fmul(0.22963966f, fneg(asfloat(v51))), asfloat(v44))); // 07024
        if (ex) v67 = asuint(fadd(fmul(0.31029314f, fneg(asfloat(v51))), asfloat(v44))); // 07030
        if (ex) v68 = asuint(fadd(fmul(0.3986559f, fneg(asfloat(v51))), asfloat(v44))); // 0703c
        if (ex) v69 = asuint(fadd(fmul(0.49410588f, fneg(asfloat(v51))), asfloat(v44))); // 07048
        m22 = ex && (asfloat(v54) > asfloat(v52)); // 07058
        if (ex) v54 = asuint(fadd(fmul(0.157518f, fneg(asfloat(v51))), asfloat(v44))); // 07060
        m18 = ex && (asfloat(v55) > asfloat(v56)); // 07070
        if (ex) v55 = m22 ? 0x3f74afb1u : 0x0u; // 07078
        if (ex) v66 = asuint(fadd(0.0f, asfloat(v55))); // 07084
        if (ex) v52 = asuint(fadd(fmul(asfloat(v52), asfloat(v55)), 0.0f)); // 07088
        vcc = ex && (asfloat(v54) > asfloat(v53)); // 07094
        if (ex) v54 = m18 ? 0x3f67a822u : 0x0u; // 07098
        if (ex) v66 = asuint(fadd(asfloat(v66), asfloat(v54))); // 070a4
        if (ex) v52 = asuint(fadd(fmul(asfloat(v56), asfloat(v54)), asfloat(v52))); // 070a8
        m12 = ex && (asfloat(v65) > asfloat(v57)); // 070b0
        if (ex) v65 = vcc ? 0x3f57ace6u : 0x0u; // 070b8
        if (ex) v66 = asuint(fadd(asfloat(v66), asfloat(v65))); // 070c4
        if (ex) v52 = asuint(fadd(fmul(asfloat(v53), asfloat(v65)), asfloat(v52))); // 070c8
        m14 = ex && (asfloat(v67) > asfloat(v58)); // 070d0
        if (ex) v67 = m12 ? 0x3f453656u : 0x0u; // 070d8
        if (ex) v55 = asuint(fadd(asfloat(v66), asfloat(v67))); // 070e4
        if (ex) v66 = asuint(fadd(fmul(0.5961513f, fneg(asfloat(v51))), asfloat(v44))); // 070e8
        if (ex) v52 = asuint(fadd(fmul(asfloat(v57), asfloat(v67)), asfloat(v52))); // 070f4
        m16 = ex && (asfloat(v68) > asfloat(v60)); // 070fc
        if (ex) v68 = m14 ? 0x3f3090a1u : 0x0u; // 07104
        if (ex) v57 = asuint(fadd(fmul(0.9381556f, fneg(asfloat(v51))), asfloat(v44))); // 07110
        if (ex) v54 = asuint(fadd(asfloat(v55), asfloat(v68))); // 0711c
        if (ex) v55 = asuint(fadd(fmul(0.7043906f, fneg(asfloat(v51))), asfloat(v44))); // 07120
        if (ex) v52 = asuint(fadd(fmul(asfloat(v58), asfloat(v68)), asfloat(v52))); // 0712c
        m20 = ex && (asfloat(v69) > asfloat(v59)); // 07134
        if (ex) v69 = m16 ? 0x3f19f1b0u : 0x0u; // 0713c
        if (ex) v56 = m20 ? 0x3f018247u : 0x0u; // 07148
        if (ex) v53 = asuint(fadd(asfloat(v54), asfloat(v69))); // 07154
        if (ex) v54 = asuint(fadd(fmul(0.8184876f, fneg(asfloat(v51))), asfloat(v44))); // 07158
        if (ex) v52 = asuint(fadd(fmul(asfloat(v60), asfloat(v69)), asfloat(v52))); // 07164
        m24 = ex && (asfloat(v66) > asfloat(v61)); // 0716c
        if (ex) v51 = asuint(fadd(fmul(1.0631465f, fneg(asfloat(v51))), asfloat(v44))); // 07174
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v56))); // 07180
        if (ex) v52 = asuint(fadd(fmul(asfloat(v59), asfloat(v56)), asfloat(v52))); // 07184
        m26 = ex && (asfloat(v55) > asfloat(v62)); // 0718c
        if (ex) v55 = m24 ? 0x3ecec542u : 0x0u; // 07194
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v55))); // 071a0
        if (ex) v52 = asuint(fadd(fmul(asfloat(v61), asfloat(v55)), asfloat(v52))); // 071a4
        m28 = ex && (asfloat(v54) > asfloat(v63)); // 071ac
        if (ex) v54 = m26 ? 0x3e975a1eu : 0x0u; // 071b4
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v54))); // 071c0
        m30 = ex && (asfloat(v57) > asfloat(v64)); // 071c8
        if (ex) v57 = m28 ? 0x3e39de64u : 0x0u; // 071d0
        if (ex) v52 = asuint(fadd(fmul(asfloat(v62), asfloat(v54)), asfloat(v52))); // 071dc
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v57))); // 071e0
        if (ex) v52 = asuint(fadd(fmul(asfloat(v63), asfloat(v57)), asfloat(v52))); // 071e4
        m32 = ex && (asfloat(v51) > asfloat(v7)); // 071ec
        if (ex) v51 = m30 ? 0x3d7d5090u : 0x0u; // 071f4
        if (ex) v56 = m32 ? 0xbd8152f0u : 0x0u; // 07200
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v51))); // 0720c
        if (ex) v52 = asuint(fadd(fmul(asfloat(v64), asfloat(v51)), asfloat(v52))); // 07210
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v56))); // 07214
        if (ex) v52 = asuint(fadd(fmul(asfloat(v7), asfloat(v56)), asfloat(v52))); // 07218
        if (ex) v54 = asuint(vmax(1e-05f, asfloat(v53))); // 0721c
        m34 = ex && (!(0.0f == asfloat(v53))); // 07224
        if (ex) v53 = asuint(fmul(0.0009765625f, asfloat(v50))); // 0722c
        if (ex) v51 = asuint(rcp_(asfloat(v54))); // 07234
        if (ex) v53 = m8 ? 0x3a800000u : v53; // 07238
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v51)), asfloat(v52)), asfloat(v44))); // 07244
        if (ex) v51 = asuint(rcp_(asfloat(v48))); // 0724c
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 07250
        if (ex) v7 = m34 ? v7 : 0x0u; // 07254
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v51)))); // 0725c
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 07264
        if (ex) v51 = asuint(fmul(asfloat(v7), asfloat(v7))); // 0726c
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 07270
        if (ex) v52 = asuint(vmin(0.0019531249f, asfloat(v51))); // 0727c
        if (ex) v54 = asuint(vmin(0.009042246f, asfloat(v51))); // 07284
        if (ex) v55 = asuint(vmin(0.02481192f, asfloat(v51))); // 0728c
        if (ex) v56 = asuint(vmin(0.052734375f, asfloat(v51))); // 07294
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v7))); // 0729c
        if (ex) v52 = asuint(saturate(fadd(-0.0009765625f, asfloat(v52)))); // 072a0
        if (ex) v54 = asuint(saturate(fadd(-0.0019531249f, asfloat(v54)))); // 072ac
        if (ex) v55 = asuint(saturate(fadd(-0.009042246f, asfloat(v55)))); // 072b8
        if (ex) v56 = asuint(saturate(fadd(-0.02481192f, asfloat(v56)))); // 072c4
        if (ex) v52 = m22 ? 0x0u : v52; // 072d0
        if (ex) v54 = m18 ? 0x0u : v54; // 072d8
        if (ex) v55 = vcc ? 0x0u : v55; // 072e0
        if (ex) v56 = m12 ? 0x0u : v56; // 072e8
        if (ex) v52 = asuint(fadd(asfloat(v53), asfloat(v52))); // 072f0
        if (ex) v53 = asuint(vmin(0.096281834f, asfloat(v51))); // 072f4
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v54))); // 072fc
        if (ex) v54 = asuint(vmin(0.15892652f, asfloat(v51))); // 07300
        if (ex) v53 = asuint(saturate(fadd(-0.052734375f, asfloat(v53)))); // 07308
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 07314
        if (ex) v55 = asuint(vmin(0.24414061f, asfloat(v51))); // 07318
        if (ex) v54 = asuint(saturate(fadd(-0.096281834f, asfloat(v54)))); // 07320
        if (ex) v53 = m14 ? 0x0u : v53; // 0732c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v56))); // 07334
        if (ex) v56 = asuint(vmin(0.35539636f, asfloat(v51))); // 07338
        if (ex) v55 = asuint(saturate(fadd(-0.15892652f, asfloat(v55)))); // 07340
        if (ex) v54 = m16 ? 0x0u : v54; // 0734c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v53))); // 07354
        if (ex) v53 = asuint(vmin(0.4961661f, asfloat(v51))); // 07358
        if (ex) v56 = asuint(saturate(fadd(-0.24414061f, asfloat(v56)))); // 07360
        if (ex) v55 = m20 ? 0x0u : v55; // 0736c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v54))); // 07374
        if (ex) v54 = asuint(vmin(0.66992193f, asfloat(v51))); // 07378
        if (ex) v53 = asuint(saturate(fadd(-0.35539636f, asfloat(v53)))); // 07380
        if (ex) v56 = m24 ? 0x0u : v56; // 0738c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 07394
        if (ex) v55 = asuint(vmin(0.8801359f, asfloat(v51))); // 07398
        if (ex) v54 = asuint(saturate(fadd(-0.4961661f, asfloat(v54)))); // 073a0
        if (ex) v53 = m26 ? 0x0u : v53; // 073ac
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v56))); // 073b4
        if (ex) v55 = asuint(saturate(fadd(-0.66992193f, asfloat(v55)))); // 073b8
        if (ex) v56 = asuint(vmin(1.1302804f, asfloat(v51))); // 073c4
        if (ex) v54 = m28 ? 0x0u : v54; // 073cc
        if (ex) v51 = asuint(rcp_(asfloat(v51))); // 073d4
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v53))); // 073d8
        if (ex) v55 = m30 ? 0x0u : v55; // 073dc
        if (ex) v53 = asuint(saturate(fadd(-0.8801359f, asfloat(v56)))); // 073e4
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v54))); // 073f0
        if (ex) v53 = m32 ? 0x0u : v53; // 073f4
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 073fc
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v53))); // 07400
        if (ex) v51 = asuint(fmul(asfloat(v52), asfloat(v51))); // 07404
        if (ex) v50 = asuint(fmul(asfloat(v50), asfloat(v51))); // 07408
        if (ex) v50 = m8 ? v50 : v51; // 0740c
        if (ex) v51 = 0x40400000u; // 07414
        if (ex) v53 = asuint(fmul(asfloat(v50), asfloat(v50))); // 0741c
        if (ex) v51 = asuint(fadd(fmul(-2.0f, asfloat(v50)), asfloat(v51))); // 07420
        if (ex) v50 = asuint(fadd(fmul(asfloat(v53), asfloat(v51)), fneg(asfloat(v53)))); // 07424
        if (ex) v53 = asuint(fadd(fmul(asfloat(v7), asfloat(v50)), asfloat(v53))); // 0742c
    }
    live = live || j_07430; j_07430 = false; // 07430
    if (live) {
        ex = m38; // 07430
        if (ex) v7 = 0x1u; // 07434
        if (ex) v50 = v53; // 07438
    }
    live = live || j_0743c; j_0743c = false; // 0743c
    if (live) {
        ex = m36; // 0743c
        if (ex) v55 = 0x3f800000u; // 07440
        if (ex) v54 = v55; // 07444
        if (ex) v53 = v55; // 07448
        j_083e0 = j_083e0 || (true); live = !(true); // 0744c
    }
    live = live || j_07450; j_07450 = false; // 07450
    if (live) {
        if (ex) v8 = v36; // 07450
        if (ex) v37 = v36; // 07454
        if (ex) v22 = v45; // 07458
        if (ex) v40 = v45; // 0745c
        if (ex) v7 = 0x0u; // 07460
        j_08bc0 = j_08bc0 || (true); live = !(true); // 07464
    }
    live = live || j_07468; j_07468 = false; // 07468
    if (live) {
        if (ex) v7 = asuint(fadd(asfloat(s54), asfloat(s54))); // 07470
        if (ex) v50 = asuint(fadd(asfloat(v97), asfloat(v97))); // 07478
        if (ex) v53 = asuint(fadd(0.0f, asfloat(v44))); // 0747c
        if (ex) v54 = v43; // 07480
        s20 = 0x3092u; // 07484
        if (ex) v56 = asuint(fmul(asfloat(v52), asfloat(v7))); // 07488
        if (ex) v57 = asuint(fmul(asfloat(v51), asfloat(v50))); // 0748c
        if (ex) v55 = asuint(fmul(asfloat(v51), asfloat(v7))); // 07490
        if (ex) v58 = asuint(fmul(asfloat(v52), asfloat(v50))); // 07494
        if (ex) v7 = asuint(fadd(fmul(asfloat(v51), asfloat(v7)), asfloat(v43))); // 07498
        if (ex) v50 = asuint(fadd(fmul(asfloat(v52), asfloat(v50)), asfloat(v42))); // 074a0
        if (ex) v56 = asuint(fadd(fmul(fneg(asfloat(v56)), 0.5f), asfloat(v43))); // 074a8
        if (ex) v57 = asuint(fadd(fmul(0.5f, asfloat(v57)), asfloat(v42))); // 074b0
        s21 = 0xc00000u; // 074b8
        s22 = 0x18500000u; // 074c0
        s23 = 0x0u; // 074c8
        if (ex) v54 = asuint(fadd(fmul(0.25f, asfloat(v55)), asfloat(v54))); // 074cc
        if (ex) v55 = asuint(fadd(fmul(0.25f, fneg(asfloat(v58))), asfloat(v42))); // 074d4
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v7), asfloat(v50)), asfloat(v53)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 074e4
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v56), asfloat(v57)), asfloat(v53)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 074f0
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v54), asfloat(v55)), asfloat(v53)), 0.0f, 0.0f, 0.0f); v53 = asuint(t.x); } // 074fc
        m12 = m8 != true; scc = m12; // 0750c
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v50))); // 07514
        if (ex) v50 = 0x0u; // 07518
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v53))); // 07520
        if (ex) v53 = 0x3f800000u; // 07524
        if (ex) v7 = asuint(fmul(0.33333334f, asfloat(v7))); // 07528
        if (ex) v54 = v53; // 07530
        if (ex) v55 = v53; // 07534
        vcc = ex && (!(0.0001f > asfloat(v7))); // 07538
        m12 = m12 || vcc; scc = m12; // 07540
        { bool t = m12; m70 = ex; ex = ex && t; scc = ex; } // 07544
        j_083d4 = j_083d4 || (!ex); live = !(!ex); // 07548
    }
    if (live) {
        if (ex) v54 = asuint(fmul(asfloat(v51), asfloat(v48))); // 0754c
        if (ex) v55 = asuint(fmul(asfloat(v52), asfloat(v48))); // 07550
        if (ex) v56 = v43; // 0755c
        if (ex) v57 = v42; // 07560
        if (ex) v50 = asuint(fmul(asfloat(s54), asfloat(v54))); // 07564
        if (ex) v53 = asuint(fmul(asfloat(v97), asfloat(v55))); // 07568
        if (ex) v55 = asuint(fmul(asfloat(s54), asfloat(v55))); // 0756c
        if (ex) v54 = asuint(fmul(asfloat(v97), asfloat(v54))); // 07570
        s28 = 0x92u; // 07574
        if (ex) v58 = asuint(fmul(-0.9659258f, asfloat(v50))); // 07578
        if (ex) v59 = asuint(fmul(0.9659258f, asfloat(v53))); // 07580
        if (ex) v60 = asuint(fmul(-0.70710665f, asfloat(v55))); // 07588
        if (ex) v61 = asuint(fmul(-0.70710665f, asfloat(v54))); // 07590
        if (ex) v62 = asuint(fmul(-0.25881916f, asfloat(v50))); // 07598
        if (ex) v58 = asuint(fadd(fmul(0.25881907f, asfloat(v55)), asfloat(v58))); // 075a0
        if (ex) v59 = asuint(fadd(fmul(0.25881907f, asfloat(v54)), asfloat(v59))); // 075a8
        if (ex) v63 = asuint(fmul(0.25881916f, asfloat(v53))); // 075b0
        if (ex) v60 = asuint(fadd(fmul(0.7071069f, asfloat(v50)), asfloat(v60))); // 075b8
        if (ex) v61 = asuint(fadd(fmul(-0.7071069f, asfloat(v53)), asfloat(v61))); // 075c0
        if (ex) v56 = asuint(fadd(fmul(0.044194173f, asfloat(v58)), asfloat(v56))); // 075c8
        if (ex) v58 = v43; // 075d0
        if (ex) v57 = asuint(fadd(fmul(0.044194173f, asfloat(v59)), asfloat(v57))); // 075d4
        if (ex) v59 = v42; // 075dc
        s29 = 0xc00000u; // 075e0
        s30 = 0x14000000u; // 075e8
        s31 = 0x0u; // 075ec
        if (ex) v65 = asuint(fmul(-0.9659257f, asfloat(v55))); // 075f0
        if (ex) v66 = asuint(fmul(-0.9659257f, asfloat(v54))); // 075f8
        if (ex) v58 = asuint(fadd(fmul(0.095090725f, asfloat(v60)), asfloat(v58))); // 07600
        if (ex) v59 = asuint(fadd(fmul(0.095090725f, asfloat(v61)), asfloat(v59))); // 07608
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v57)), 0.0f); v64 = asuint(t.x); } // 07614
        if (ex) v62 = asuint(fadd(fmul(0.9659258f, asfloat(v55)), asfloat(v62))); // 07620
        if (ex) v60 = v43; // 07628
        if (ex) v63 = asuint(fadd(fmul(0.9659258f, asfloat(v54)), asfloat(v63))); // 0762c
        if (ex) v61 = v42; // 07634
        if (ex) v68 = asuint(fmul(0.70710677f, asfloat(v50))); // 07638
        if (ex) v69 = asuint(fmul(-0.70710677f, asfloat(v53))); // 07640
        if (ex) v60 = asuint(fadd(fmul(0.157518f, asfloat(v62)), asfloat(v60))); // 07648
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v67 = asuint(t.x); } // 07650
        if (ex) v61 = asuint(fadd(fmul(0.157518f, asfloat(v63)), asfloat(v61))); // 0765c
        if (ex) v65 = asuint(fadd(fmul(-0.25881943f, asfloat(v50)), asfloat(v65))); // 07664
        if (ex) v62 = v43; // 0766c
        if (ex) v66 = asuint(fadd(fmul(0.25881943f, asfloat(v53)), asfloat(v66))); // 07670
        if (ex) v63 = v42; // 07678
        if (ex) v71 = asuint(fmul(-0.2588195f, asfloat(v55))); // 0767c
        if (ex) v72 = asuint(fmul(-0.2588195f, asfloat(v54))); // 07684
        if (ex) v62 = asuint(fadd(fmul(0.22963966f, asfloat(v65)), asfloat(v62))); // 0768c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v70 = asuint(t.x); } // 07694
        if (ex) v63 = asuint(fadd(fmul(0.22963966f, asfloat(v66)), asfloat(v63))); // 076a0
        if (ex) v68 = asuint(fadd(fmul(0.7071068f, asfloat(v55)), asfloat(v68))); // 076a8
        if (ex) v65 = v43; // 076b0
        if (ex) v69 = asuint(fadd(fmul(0.7071068f, asfloat(v54)), asfloat(v69))); // 076b4
        if (ex) v66 = v42; // 076bc
        if (ex) v74 = asuint(fmul(-0.25881726f, asfloat(v55))); // 076c0
        if (ex) v75 = asuint(fmul(-0.25881726f, asfloat(v54))); // 076c8
        if (ex) v65 = asuint(fadd(fmul(0.31029314f, asfloat(v68)), asfloat(v65))); // 076d0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v73 = asuint(t.x); } // 076d8
        if (ex) v66 = asuint(fadd(fmul(0.31029314f, asfloat(v69)), asfloat(v66))); // 076e4
        if (ex) v71 = asuint(fadd(fmul(-0.9659257f, asfloat(v50)), asfloat(v71))); // 076ec
        if (ex) v68 = v43; // 076f4
        if (ex) v72 = asuint(fadd(fmul(0.9659257f, asfloat(v53)), asfloat(v72))); // 076f8
        if (ex) v69 = v42; // 07700
        if (ex) v77 = asuint(fmul(-0.70710707f, asfloat(v50))); // 07704
        if (ex) v78 = asuint(fmul(0.70710707f, asfloat(v53))); // 0770c
        if (ex) v68 = asuint(fadd(fmul(0.3986559f, asfloat(v71)), asfloat(v68))); // 07714
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v76 = asuint(t.x); } // 0771c
        if (ex) v69 = asuint(fadd(fmul(0.3986559f, asfloat(v72)), asfloat(v69))); // 07728
        if (ex) v74 = asuint(fadd(fmul(0.9659263f, asfloat(v50)), asfloat(v74))); // 07730
        if (ex) v71 = v43; // 07738
        if (ex) v75 = asuint(fadd(fmul(-0.9659263f, asfloat(v53)), asfloat(v75))); // 0773c
        if (ex) v72 = v42; // 07744
        if (ex) v80 = asuint(fmul(-0.96592563f, asfloat(v55))); // 07748
        if (ex) v81 = asuint(fmul(-0.96592563f, asfloat(v54))); // 07750
        if (ex) v71 = asuint(fadd(fmul(0.49410588f, asfloat(v74)), asfloat(v71))); // 07758
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v68), asfloat(v69)), 0.0f); v79 = asuint(t.x); } // 07760
        if (ex) v72 = asuint(fadd(fmul(0.49410588f, asfloat(v75)), asfloat(v72))); // 0776c
        if (ex) v77 = asuint(fadd(fmul(0.70710653f, asfloat(v55)), asfloat(v77))); // 07774
        if (ex) v74 = v43; // 0777c
        if (ex) v78 = asuint(fadd(fmul(0.70710653f, asfloat(v54)), asfloat(v78))); // 07780
        if (ex) v75 = v42; // 07788
        if (ex) v83 = asuint(fmul(0.258816f, asfloat(v50))); // 0778c
        if (ex) v84 = asuint(fmul(-0.258816f, asfloat(v53))); // 07794
        if (ex) v74 = asuint(fadd(fmul(0.5961513f, asfloat(v77)), asfloat(v74))); // 0779c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v71), asfloat(v72)), 0.0f); v82 = asuint(t.x); } // 077a4
        if (ex) v75 = asuint(fadd(fmul(0.5961513f, asfloat(v78)), asfloat(v75))); // 077b0
        if (ex) v80 = asuint(fadd(fmul(0.25881982f, asfloat(v50)), asfloat(v80))); // 077b8
        if (ex) v77 = v43; // 077c0
        if (ex) v81 = asuint(fadd(fmul(-0.25881982f, asfloat(v53)), asfloat(v81))); // 077c4
        if (ex) v78 = v42; // 077cc
        if (ex) v86 = asuint(fmul(-0.70710796f, asfloat(v55))); // 077d0
        if (ex) v87 = asuint(fmul(-0.70710796f, asfloat(v54))); // 077d8
        if (ex) v77 = asuint(fadd(fmul(0.7043906f, asfloat(v80)), asfloat(v77))); // 077e0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v74), asfloat(v75)), 0.0f); v85 = asuint(t.x); } // 077e8
        if (ex) v78 = asuint(fadd(fmul(0.7043906f, asfloat(v81)), asfloat(v78))); // 077f4
        if (ex) v83 = asuint(fadd(fmul(0.96592665f, asfloat(v55)), asfloat(v83))); // 077fc
        if (ex) v80 = v43; // 07804
        if (ex) v84 = asuint(fadd(fmul(0.96592665f, asfloat(v54)), asfloat(v84))); // 07808
        if (ex) v81 = v42; // 07810
        if (ex) v89 = asuint(fmul(0.96592575f, asfloat(v50))); // 07814
        if (ex) v90 = asuint(fmul(-0.96592575f, asfloat(v53))); // 0781c
        if (ex) v80 = asuint(fadd(fmul(0.8184876f, asfloat(v83)), asfloat(v80))); // 07824
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v77), asfloat(v78)), 0.0f); v88 = asuint(t.x); } // 0782c
        if (ex) v81 = asuint(fadd(fmul(0.8184876f, asfloat(v84)), asfloat(v81))); // 07838
        if (ex) v86 = asuint(fadd(fmul(-0.70710564f, asfloat(v50)), asfloat(v86))); // 07840
        if (ex) v83 = v43; // 07848
        if (ex) v87 = asuint(fadd(fmul(0.70710564f, asfloat(v53)), asfloat(v87))); // 0784c
        if (ex) v84 = v42; // 07854
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v80), asfloat(v81)), 0.0f); v91 = asuint(t.x); } // 07858
        if (ex) v89 = asuint(fadd(fmul(0.25881922f, asfloat(v55)), asfloat(v89))); // 07864
        if (ex) v83 = asuint(fadd(fmul(0.9381556f, asfloat(v86)), asfloat(v83))); // 0786c
        if (ex) v86 = v43; // 07874
        if (ex) v84 = asuint(fadd(fmul(0.9381556f, asfloat(v87)), asfloat(v84))); // 07878
        if (ex) v90 = asuint(fadd(fmul(0.25881922f, asfloat(v54)), asfloat(v90))); // 07880
        if (ex) v87 = v42; // 07888
        if (ex) v86 = asuint(fadd(fmul(1.0631465f, asfloat(v89)), asfloat(v86))); // 07894
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v83), asfloat(v84)), 0.0f); v92 = asuint(t.x); } // 0789c
        if (ex) v87 = asuint(fadd(fmul(1.0631465f, asfloat(v90)), asfloat(v87))); // 078a8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v86), asfloat(v87)), 0.0f); v89 = asuint(t.x); } // 078b0
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v57)), 0.0f); v56 = asuint(t.x); } // 078c0
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v57 = asuint(t.x); } // 078cc
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v58 = asuint(t.x); } // 078d8
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v59 = asuint(t.x); } // 078e4
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v60 = asuint(t.x); } // 078f0
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v68), asfloat(v69)), 0.0f); v61 = asuint(t.x); } // 078fc
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v71), asfloat(v72)), 0.0f); v62 = asuint(t.x); } // 07908
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v74), asfloat(v75)), 0.0f); v63 = asuint(t.x); } // 07914
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v77), asfloat(v78)), 0.0f); v65 = asuint(t.x); } // 07920
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v80), asfloat(v81)), 0.0f); v66 = asuint(t.x); } // 0792c
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v83), asfloat(v84)), 0.0f); v68 = asuint(t.x); } // 07938
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v86), asfloat(v87)), 0.0f); v69 = asuint(t.x); } // 07944
        if (ex) { float4 t = tex(e_0_420).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v71 = asuint(t.x); } // 07950
        if (ex) v72 = asuint(fadd(asfloat(v45), asfloat(v45))); // 0795c
        if (ex) v74 = asuint(fadd(fmul(asfloat(v47), 0.5f), 0.5f)); // 07960
        if (ex) v72 = asuint(fmul(asfloat(v74), asfloat(v72))); // 07968
        if (ex) v72 = asuint(fmul(asfloat(v48), asfloat(v72))); // 0796c
        if (ex) v74 = asuint(fadd(fmul(0.044194173f, fneg(asfloat(v72))), asfloat(v44))); // 07970
        if (ex) v75 = asuint(fadd(fmul(0.095090725f, fneg(asfloat(v72))), asfloat(v44))); // 0797c
        if (ex) v77 = asuint(fadd(fmul(0.157518f, fneg(asfloat(v72))), asfloat(v44))); // 07988
        if (ex) v80 = asuint(fadd(fmul(0.22963966f, fneg(asfloat(v72))), asfloat(v44))); // 07994
        if (ex) v84 = asuint(fadd(fmul(0.31029314f, fneg(asfloat(v72))), asfloat(v44))); // 079a0
        if (ex) v87 = asuint(fadd(fmul(0.3986559f, fneg(asfloat(v72))), asfloat(v44))); // 079ac
        if (ex) v93 = asuint(fadd(fmul(0.49410588f, fneg(asfloat(v72))), asfloat(v44))); // 079b8
        m44 = ex && (asfloat(v74) > asfloat(v64)); // 079c8
        if (ex) v78 = m44 ? 0x3f74afb1u : 0x0u; // 079d0
        m42 = ex && (asfloat(v75) > asfloat(v67)); // 079e0
        if (ex) v83 = asuint(fadd(0.0f, asfloat(v78))); // 079e8
        if (ex) v64 = asuint(fadd(fmul(asfloat(v64), asfloat(v78)), 0.0f)); // 079ec
        if (ex) v81 = m42 ? 0x3f67a822u : 0x0u; // 079f4
        m40 = ex && (asfloat(v77) > asfloat(v70)); // 07a04
        if (ex) v83 = asuint(fadd(asfloat(v83), asfloat(v81))); // 07a0c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v67), asfloat(v81)), asfloat(v64))); // 07a10
        if (ex) v86 = m40 ? 0x3f57ace6u : 0x0u; // 07a14
        m38 = ex && (asfloat(v80) > asfloat(v73)); // 07a24
        if (ex) v83 = asuint(fadd(asfloat(v83), asfloat(v86))); // 07a2c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v70), asfloat(v86)), asfloat(v64))); // 07a30
        if (ex) v70 = asuint(fadd(fmul(0.8184876f, fneg(asfloat(v72))), asfloat(v44))); // 07a34
        if (ex) v90 = m38 ? 0x3f453656u : 0x0u; // 07a40
        m32 = ex && (asfloat(v84) > asfloat(v76)); // 07a50
        if (ex) v78 = asuint(fadd(asfloat(v83), asfloat(v90))); // 07a58
        if (ex) v83 = asuint(fadd(fmul(0.5961513f, fneg(asfloat(v72))), asfloat(v44))); // 07a5c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v73), asfloat(v90)), asfloat(v64))); // 07a68
        if (ex) v73 = asuint(fadd(fmul(0.9381556f, fneg(asfloat(v72))), asfloat(v44))); // 07a6c
        if (ex) v94 = m32 ? 0x3f3090a1u : 0x0u; // 07a78
        m22 = ex && (asfloat(v87) > asfloat(v79)); // 07a88
        if (ex) v67 = asuint(fadd(asfloat(v78), asfloat(v94))); // 07a90
        if (ex) v78 = asuint(fadd(fmul(0.7043906f, fneg(asfloat(v72))), asfloat(v44))); // 07a94
        if (ex) v64 = asuint(fadd(fmul(asfloat(v76), asfloat(v94)), asfloat(v64))); // 07aa0
        if (ex) v72 = asuint(fadd(fmul(1.0631465f, fneg(asfloat(v72))), asfloat(v44))); // 07aa4
        if (ex) v95 = m22 ? 0x3f19f1b0u : 0x0u; // 07ab0
        m24 = ex && (asfloat(v93) > asfloat(v82)); // 07ac0
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v95))); // 07ac8
        if (ex) v64 = asuint(fadd(fmul(asfloat(v79), asfloat(v95)), asfloat(v64))); // 07acc
        if (ex) v81 = m24 ? 0x3f018247u : 0x0u; // 07ad0
        m26 = ex && (asfloat(v83) > asfloat(v85)); // 07ae0
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v81))); // 07ae8
        if (ex) v64 = asuint(fadd(fmul(asfloat(v82), asfloat(v81)), asfloat(v64))); // 07aec
        if (ex) v82 = asuint(fmul(0.0009765625f, asfloat(v7))); // 07af0
        if (ex) v86 = m26 ? 0x3ecec542u : 0x0u; // 07af8
        if (ex) v82 = m8 ? 0x3a800000u : v82; // 07b04
        m28 = ex && (asfloat(v78) > asfloat(v88)); // 07b14
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v86))); // 07b1c
        if (ex) v64 = asuint(fadd(fmul(asfloat(v85), asfloat(v86)), asfloat(v64))); // 07b20
        if (ex) v85 = asuint(rcp_(asfloat(v48))); // 07b24
        if (ex) v90 = m28 ? 0x3e975a1eu : 0x0u; // 07b28
        m30 = ex && (asfloat(v70) > asfloat(v91)); // 07b38
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v90))); // 07b40
        if (ex) v76 = m30 ? 0x3e39de64u : 0x0u; // 07b44
        if (ex) v64 = asuint(fadd(fmul(asfloat(v88), asfloat(v90)), asfloat(v64))); // 07b50
        m34 = ex && (asfloat(v73) > asfloat(v92)); // 07b58
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v76))); // 07b60
        if (ex) v64 = asuint(fadd(fmul(asfloat(v91), asfloat(v76)), asfloat(v64))); // 07b64
        if (ex) v79 = m34 ? 0x3d7d5090u : 0x0u; // 07b68
        m36 = ex && (asfloat(v72) > asfloat(v89)); // 07b78
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v79))); // 07b80
        if (ex) v64 = asuint(fadd(fmul(asfloat(v92), asfloat(v79)), asfloat(v64))); // 07b84
        if (ex) v81 = m36 ? 0xbd8152f0u : 0x0u; // 07b88
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v81))); // 07b94
        m20 = ex && (asfloat(v74) > asfloat(v56)); // 07b9c
        m18 = ex && (asfloat(v75) > asfloat(v57)); // 07ba8
        if (ex) v64 = asuint(fadd(fmul(asfloat(v89), asfloat(v81)), asfloat(v64))); // 07bb0
        m16 = ex && (asfloat(v77) > asfloat(v58)); // 07bb8
        if (ex) v76 = asuint(vmax(1e-05f, asfloat(v67))); // 07bc0
        if (ex) v75 = m20 ? 0x3f74afb1u : 0x0u; // 07bc8
        m46 = ex && (asfloat(v93) > asfloat(v62)); // 07bd8
        m14 = ex && (asfloat(v80) > asfloat(v59)); // 07be0
        m12 = ex && (asfloat(v84) > asfloat(v60)); // 07be8
        if (ex) v74 = asuint(rcp_(asfloat(v76))); // 07bf0
        if (ex) v77 = asuint(mul_legacy(asfloat(v75), asfloat(v56))); // 07bf4
        if (ex) v76 = m18 ? 0x3f67a822u : 0x0u; // 07bf8
        if (ex) v56 = m16 ? 0x3f57ace6u : 0x0u; // 07c04
        vcc = ex && (asfloat(v87) > asfloat(v61)); // 07c10
        if (ex) v77 = asuint(fmad(asfloat(v76), asfloat(v57), asfloat(v77))); // 07c14
        if (ex) v57 = m46 ? 0x3f018247u : 0x0u; // 07c18
        m46 = ex && (!(0.0f == asfloat(v67))); // 07c24
        if (ex) v64 = asuint(fadd(fmul(fneg(asfloat(v64)), asfloat(v74)), asfloat(v44))); // 07c2c
        if (ex) v74 = asuint(fadd(asfloat(v76), asfloat(v75))); // 07c34
        if (ex) v75 = m14 ? 0x3f453656u : 0x0u; // 07c38
        if (ex) v77 = asuint(fmad(asfloat(v56), asfloat(v58), asfloat(v77))); // 07c44
        if (ex) v64 = asuint(fmul(asfloat(v49), asfloat(v64))); // 07c48
        if (ex) v74 = asuint(fadd(asfloat(v74), asfloat(v56))); // 07c4c
        if (ex) v77 = asuint(fmad(asfloat(v75), asfloat(v59), asfloat(v77))); // 07c50
        if (ex) v56 = m46 ? v64 : 0x0u; // 07c54
        if (ex) v64 = m12 ? 0x3f3090a1u : 0x0u; // 07c5c
        if (ex) v67 = asuint(fadd(asfloat(v74), asfloat(v75))); // 07c68
        m46 = ex && (asfloat(v83) > asfloat(v63)); // 07c70
        if (ex) v74 = vcc ? 0x3f19f1b0u : 0x0u; // 07c78
        if (ex) v56 = asuint(saturate(fmul(asfloat(v56), asfloat(v85)))); // 07c84
        if (ex) v77 = asuint(fmad(asfloat(v64), asfloat(v60), asfloat(v77))); // 07c8c
        if (ex) v67 = asuint(fadd(asfloat(v67), asfloat(v64))); // 07c90
        if (ex) v58 = m46 ? 0x3ecec542u : 0x0u; // 07c94
        m46 = ex && (asfloat(v78) > asfloat(v65)); // 07ca4
        if (ex) v56 = asuint(vmax(0.03125f, asfloat(v56))); // 07cac
        if (ex) v77 = asuint(fmad(asfloat(v74), asfloat(v61), asfloat(v77))); // 07cb4
        if (ex) v64 = asuint(fadd(asfloat(v67), asfloat(v74))); // 07cb8
        if (ex) v59 = m46 ? 0x3e975a1eu : 0x0u; // 07cbc
        if (ex) v67 = asuint(fmul(asfloat(v56), asfloat(v56))); // 07cc8
        m46 = ex && (asfloat(v70) > asfloat(v66)); // 07cd0
        if (ex) v77 = asuint(fmad(asfloat(v57), asfloat(v62), asfloat(v77))); // 07cd8
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v57))); // 07cdc
        if (ex) v70 = asuint(vmin(0.0019531249f, asfloat(v67))); // 07ce0
        if (ex) v62 = asuint(vmin(0.009042246f, asfloat(v67))); // 07ce8
        if (ex) v77 = asuint(fmad(asfloat(v58), asfloat(v63), asfloat(v77))); // 07cf0
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v58))); // 07cf4
        if (ex) v58 = asuint(vmin(0.02481192f, asfloat(v67))); // 07cf8
        if (ex) v70 = asuint(saturate(fadd(-0.0009765625f, asfloat(v70)))); // 07d00
        if (ex) v62 = asuint(saturate(fadd(-0.0019531249f, asfloat(v62)))); // 07d0c
        if (ex) v60 = m46 ? 0x3e39de64u : 0x0u; // 07d18
        if (ex) v77 = asuint(fmad(asfloat(v59), asfloat(v65), asfloat(v77))); // 07d24
        if (ex) v58 = asuint(saturate(fadd(-0.009042246f, asfloat(v58)))); // 07d28
        if (ex) v63 = m44 ? 0x0u : v70; // 07d34
        if (ex) v70 = asuint(vmin(0.052734375f, asfloat(v67))); // 07d3c
        if (ex) v62 = m42 ? 0x0u : v62; // 07d44
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v59))); // 07d4c
        if (ex) v59 = asuint(vmin(0.096281834f, asfloat(v67))); // 07d50
        if (ex) v63 = asuint(fadd(asfloat(v82), asfloat(v63))); // 07d58
        if (ex) v65 = asuint(saturate(fadd(-0.02481192f, asfloat(v70)))); // 07d5c
        if (ex) v58 = m40 ? 0x0u : v58; // 07d68
        m46 = ex && (asfloat(v73) > asfloat(v68)); // 07d74
        if (ex) v59 = asuint(saturate(fadd(-0.052734375f, asfloat(v59)))); // 07d7c
        if (ex) v62 = asuint(fadd(asfloat(v63), asfloat(v62))); // 07d88
        if (ex) v63 = asuint(fadd(asfloat(v64), asfloat(v60))); // 07d8c
        if (ex) v64 = asuint(vmin(0.15892652f, asfloat(v67))); // 07d90
        if (ex) v65 = m38 ? 0x0u : v65; // 07d98
        if (ex) v77 = asuint(fmad(asfloat(v60), asfloat(v66), asfloat(v77))); // 07da0
        if (ex) v58 = asuint(fadd(asfloat(v62), asfloat(v58))); // 07da4
        if (ex) v60 = asuint(vmin(0.24414061f, asfloat(v67))); // 07da8
        if (ex) v62 = asuint(saturate(fadd(-0.096281834f, asfloat(v64)))); // 07db0
        if (ex) v59 = m32 ? 0x0u : v59; // 07dbc
        if (ex) v61 = m46 ? 0x3d7d5090u : 0x0u; // 07dc4
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v65))); // 07dd0
        if (ex) v60 = asuint(saturate(fadd(-0.15892652f, asfloat(v60)))); // 07dd4
        m46 = ex && (asfloat(v72) > asfloat(v69)); // 07de4
        if (ex) v64 = asuint(vmin(0.35539636f, asfloat(v67))); // 07dec
        if (ex) v62 = m22 ? 0x0u : v62; // 07df4
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v59))); // 07dfc
        if (ex) v59 = asuint(vmin(0.4961661f, asfloat(v67))); // 07e00
        if (ex) v57 = m46 ? 0xbd8152f0u : 0x0u; // 07e08
        if (ex) v77 = asuint(fmad(asfloat(v61), asfloat(v68), asfloat(v77))); // 07e14
        if (ex) v63 = asuint(fadd(asfloat(v63), asfloat(v61))); // 07e18
        if (ex) v61 = asuint(saturate(fadd(-0.24414061f, asfloat(v64)))); // 07e1c
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v62))); // 07e28
        if (ex) v60 = m24 ? 0x0u : v60; // 07e2c
        if (ex) v59 = asuint(saturate(fadd(-0.35539636f, asfloat(v59)))); // 07e34
        if (ex) v62 = asuint(fadd(asfloat(v63), asfloat(v57))); // 07e40
        if (ex) v63 = asuint(vmin(0.66992193f, asfloat(v67))); // 07e44
        if (ex) v61 = m26 ? 0x0u : v61; // 07e4c
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v60))); // 07e54
        if (ex) v64 = asuint(vmin(0.8801359f, asfloat(v67))); // 07e58
        if (ex) v60 = asuint(vmax(1e-05f, asfloat(v62))); // 07e60
        if (ex) v63 = asuint(saturate(fadd(-0.4961661f, asfloat(v63)))); // 07e68
        if (ex) v59 = m28 ? 0x0u : v59; // 07e74
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v61))); // 07e7c
        if (ex) v61 = asuint(vmin(1.1302804f, asfloat(v67))); // 07e80
        if (ex) v60 = asuint(rcp_(asfloat(v60))); // 07e88
        if (ex) v64 = asuint(saturate(fadd(-0.66992193f, asfloat(v64)))); // 07e8c
        if (ex) v63 = m30 ? 0x0u : v63; // 07e98
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v59))); // 07ea0
        if (ex) v77 = asuint(fmad(asfloat(v57), asfloat(v69), asfloat(v77))); // 07ea4
        if (ex) v57 = asuint(saturate(fadd(-0.8801359f, asfloat(v61)))); // 07ea8
        if (ex) v59 = m34 ? 0x0u : v64; // 07eb4
        if (ex) v61 = asuint(rcp_(asfloat(v67))); // 07ebc
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v63))); // 07ec0
        m22 = ex && ((0.0f < asfloat(v62)) || (0.0f > asfloat(v62))); // 07ec4
        if (ex) v60 = asuint(fmad(asfloat(v77), fneg(asfloat(v60)), asfloat(v44))); // 07ecc
        if (ex) v57 = m36 ? 0x0u : v57; // 07ed4
        if (ex) v59 = asuint(fadd(asfloat(v58), asfloat(v59))); // 07edc
        if (ex) v58 = 0x3f800000u; // 07ee0
        if (ex) v63 = asuint(mul_legacy(asfloat(v60), asfloat(v49))); // 07ee4
        if (ex) v57 = asuint(fadd(asfloat(v59), asfloat(v57))); // 07ee8
        if (ex) v60 = v58; // 07eec
        if (ex) v59 = m22 ? v63 : 0x0u; // 07ef0
        m22 = ex; // 07ef8
        if (ex) v57 = asuint(fmul(asfloat(v57), asfloat(v61))); // 07efc
        if (ex) v61 = v58; // 07f00
        ex = ex && (asfloat(v44) > asfloat(v71)); // 07f08
        j_08000 = j_08000 || (!ex); live = !(!ex); // 07f0c
    }
    if (live) {
        if (ex) v58 = asuint(mul_legacy(0.25f, asfloat(v51))); // 07f18
        if (ex) v61 = asuint(fadd(asfloat(v51), asfloat(v51))); // 07f20
        if (ex) v60 = asuint(mul_legacy(0.5f, asfloat(v52))); // 07f24
        if (ex) v51 = asuint(mul_legacy(0.5f, asfloat(v51))); // 07f28
        s35 = 0x0u; // 07f2c
        if (ex) v58 = asuint(fmad(asfloat(s55), asfloat(v58), asfloat(v42))); // 07f30
        if (ex) v63 = asuint(fmad(asfloat(s54), asfloat(v61), asfloat(v43))); // 07f38
        if (ex) v64 = asuint(fmad(asfloat(s55), asfloat(v60), asfloat(v42))); // 07f40
        if (ex) v60 = asuint(fmad(asfloat(s54), fneg(asfloat(v52)), asfloat(v43))); // 07f48
        if (ex) v52 = asuint(mul_legacy(-0.125f, asfloat(v52))); // 07f50
        s34 = 0x14500000u; // 07f58
        s33 = 0xc00000u; // 07f60
        s32 = 0x92u; // 07f68
        if (ex) v51 = asuint(fmad(asfloat(s54), asfloat(v51), asfloat(v43))); // 07f6c
        if (ex) v52 = asuint(fmad(asfloat(s55), asfloat(v52), asfloat(v42))); // 07f74
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v60), asfloat(v58)), asfloat(v44)); v60 = asuint(t.x); v61 = asuint(t.y); v62 = asuint(t.z); } // 07f80
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v63), asfloat(v64)), asfloat(v44)); v63 = asuint(t.x); v64 = asuint(t.y); v65 = asuint(t.z); } // 07f8c
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v51), asfloat(v52)), asfloat(v44)); v66 = asuint(t.x); v67 = asuint(t.y); v68 = asuint(t.z); } // 07f98
        if (ex) v51 = asuint(fadd(asfloat(v60), asfloat(v63))); // 07fa8
        if (ex) v52 = asuint(fadd(asfloat(v61), asfloat(v64))); // 07fac
        if (ex) v58 = asuint(fadd(asfloat(v62), asfloat(v65))); // 07fb0
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v66))); // 07fb8
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v67))); // 07fbc
        if (ex) v58 = asuint(fadd(asfloat(v58), asfloat(v68))); // 07fc0
        if (ex) v51 = asuint(fmad(0.33333334f, asfloat(v51), -1.0f)); // 07fc4
        if (ex) v52 = asuint(fmad(0.33333334f, asfloat(v52), -1.0f)); // 07fd0
        if (ex) v58 = asuint(fmad(0.33333334f, asfloat(v58), -1.0f)); // 07fdc
        if (ex) v61 = asuint(fmad(asfloat(v51), asfloat(v7), 1.0f)); // 07fe8
        if (ex) v60 = asuint(fmad(asfloat(v52), asfloat(v7), 1.0f)); // 07ff0
        if (ex) v58 = asuint(fmad(asfloat(v58), asfloat(v7), 1.0f)); // 07ff8
    }
    live = live || j_08000; j_08000 = false; // 08000
    if (live) {
        ex = m22; // 08000
        if (ex) v51 = asuint(mul_legacy(0.8660254f, asfloat(v55))); // 0800c
        if (ex) v52 = asuint(mul_legacy(0.8660254f, asfloat(v54))); // 08014
        if (ex) v64 = v53; // 0801c
        if (ex) v62 = v42; // 08020
        if (ex) v63 = v43; // 08024
        if (ex) v51 = asuint(fmad(-0.50000006f, asfloat(v50), fneg(asfloat(v51)))); // 08028
        if (ex) v52 = asuint(fmad(0.50000006f, asfloat(v53), fneg(asfloat(v52)))); // 08034
        if (ex) v66 = asuint(mul_legacy(0.50000024f, asfloat(v53))); // 08040
        if (ex) v64 = asuint(fmad(-3.3776624e-07f, asfloat(v54), asfloat(v64))); // 08048
        if (ex) v65 = v42; // 08050
        if (ex) v67 = asuint(mul_legacy(0.50000024f, asfloat(v50))); // 08054
        if (ex) v63 = asuint(fmad(0.125f, asfloat(v51), asfloat(v63))); // 0805c
        if (ex) v62 = asuint(fmad(0.125f, asfloat(v52), asfloat(v62))); // 08064
        if (ex) v68 = v43; // 0806c
        if (ex) v69 = asuint(fmad(-3.3776624e-07f, asfloat(v55), fneg(asfloat(v50)))); // 08070
        s35 = 0x0u; // 0807c
        s34 = 0x14000000u; // 08080
        s33 = 0xc00000u; // 08084
        s32 = 0x92u; // 0808c
        if (ex) v70 = asuint(mul_legacy(0.5000007f, asfloat(v50))); // 08090
        if (ex) v68 = asuint(fmad(0.26895714f, asfloat(v69), asfloat(v68))); // 08098
        if (ex) v51 = asuint(fmad(0.86602527f, asfloat(v55), fneg(asfloat(v67)))); // 080a0
        if (ex) v52 = v43; // 080ac
        if (ex) v67 = asuint(mul_legacy(0.5000007f, asfloat(v53))); // 080b0
        if (ex) v65 = asuint(fmad(0.26895714f, asfloat(v64), asfloat(v65))); // 080b8
        if (ex) v66 = asuint(fmad(0.86602527f, asfloat(v54), asfloat(v66))); // 080c0
        if (ex) v69 = v42; // 080c8
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v62)), 0.0f); v62 = asuint(t.x); v63 = asuint(t.y); v64 = asuint(t.z); } // 080d0
        if (ex) v74 = v50; // 080dc
        if (ex) v52 = asuint(fmad(0.44552818f, asfloat(v51), asfloat(v52))); // 080e0
        if (ex) v70 = asuint(fmad(0.86602503f, asfloat(v55), asfloat(v70))); // 080e8
        if (ex) v72 = v43; // 080f0
        if (ex) v71 = asuint(fmad(0.86602503f, asfloat(v54), fneg(asfloat(v67)))); // 080f4
        if (ex) v73 = v42; // 08100
        if (ex) v69 = asuint(fmad(0.44552818f, asfloat(v66), asfloat(v69))); // 08104
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v68), asfloat(v65)), 0.0f); v65 = asuint(t.x); v66 = asuint(t.y); v67 = asuint(t.z); } // 0810c
        if (ex) v74 = asuint(fmad(5.9624405e-08f, asfloat(v55), asfloat(v74))); // 08118
        if (ex) v75 = v43; // 08120
        if (ex) v51 = asuint(mul_legacy(0.866025f, asfloat(v54))); // 08124
        if (ex) v54 = asuint(fmad(5.9624405e-08f, asfloat(v54), fneg(asfloat(v53)))); // 0812c
        if (ex) v76 = v42; // 08138
        if (ex) v73 = asuint(fmad(0.649519f, asfloat(v71), asfloat(v73))); // 0813c
        if (ex) v72 = asuint(fmad(0.649519f, asfloat(v70), asfloat(v72))); // 08144
        if (ex) v55 = asuint(mul_legacy(0.866025f, asfloat(v55))); // 0814c
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v69)), 0.0f); v68 = asuint(t.x); v69 = asuint(t.y); v70 = asuint(t.z); } // 08154
        if (ex) v76 = asuint(fmad(0.87764156f, asfloat(v54), asfloat(v76))); // 08160
        if (ex) v75 = asuint(fmad(0.87764156f, asfloat(v74), asfloat(v75))); // 08168
        if (ex) v53 = asuint(fmad(-0.5000008f, asfloat(v53), fneg(asfloat(v51)))); // 08170
        if (ex) v77 = v42; // 0817c
        if (ex) v54 = asuint(fmad(0.5000008f, asfloat(v50), fneg(asfloat(v55)))); // 08180
        if (ex) v71 = v43; // 0818c
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v72), asfloat(v73)), 0.0f); v50 = asuint(t.x); v51 = asuint(t.y); v52 = asuint(t.z); } // 08190
        if (ex) v74 = asuint(rcp_(asfloat(v48))); // 0819c
        if (ex) v77 = asuint(fmad(1.1275692f, asfloat(v53), asfloat(v77))); // 081a0
        if (ex) v7 = asuint(fmul(asfloat(v7), asfloat(v57))); // 081a8
        if (ex) v71 = asuint(fmad(1.1275692f, asfloat(v54), asfloat(v71))); // 081ac
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v75), asfloat(v76)), 0.0f); v53 = asuint(t.x); v54 = asuint(t.y); v55 = asuint(t.z); } // 081b4
        if (ex) v56 = asuint(saturate(fmul(3.0f, asfloat(v56)))); // 081c0
        if (ex) v7 = m8 ? v7 : v57; // 081cc
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v71), asfloat(v77)), 0.0f); v71 = asuint(t.x); v72 = asuint(t.y); v73 = asuint(t.z); } // 081d4
        if (ex) v57 = 0x40400000u; // 081e0
        if (ex) v59 = asuint(saturate(mul_legacy(asfloat(v59), asfloat(v74)))); // 081e8
        if (ex) v57 = asuint(fadd(fmul(-2.0f, asfloat(v7)), asfloat(v57))); // 081f0
        if (ex) v59 = asuint(vmax(0.03125f, asfloat(v59))); // 081f4
        if (ex) v59 = asuint(mul_legacy(asfloat(v59), asfloat(v59))); // 081fc
        if (ex) v74 = asuint(vmin(0.015625f, asfloat(v59))); // 08200
        if (ex) v75 = asuint(vmin(0.07233794f, asfloat(v59))); // 08208
        if (ex) v76 = asuint(vmin(0.19849536f, asfloat(v59))); // 08210
        if (ex) v77 = asuint(vmin(0.42187497f, asfloat(v59))); // 08218
        if (ex) v74 = asuint(saturate(fadd(-0.0009765625f, asfloat(v74)))); // 08220
        if (ex) v75 = asuint(saturate(fadd(-0.015625f, asfloat(v75)))); // 0822c
        if (ex) v76 = asuint(saturate(fadd(-0.07233794f, asfloat(v76)))); // 08238
        if (ex) v77 = asuint(saturate(fadd(-0.19849536f, asfloat(v77)))); // 08244
        if (ex) v64 = asuint(mul_legacy(asfloat(v74), asfloat(v64))); // 08254
        if (ex) v63 = asuint(mul_legacy(asfloat(v74), asfloat(v63))); // 08258
        if (ex) v62 = asuint(mul_legacy(asfloat(v74), asfloat(v62))); // 0825c
        if (ex) v64 = m20 ? v64 : v74; // 08260
        if (ex) v63 = m20 ? v63 : v74; // 08268
        if (ex) v62 = m20 ? v62 : v74; // 08270
        if (ex) v65 = asuint(mul_legacy(asfloat(v75), asfloat(v65))); // 0827c
        if (ex) v66 = asuint(mul_legacy(asfloat(v75), asfloat(v66))); // 08280
        if (ex) v67 = asuint(mul_legacy(asfloat(v75), asfloat(v67))); // 08284
        if (ex) v64 = asuint(fmad(0.0009765625f, asfloat(v58), asfloat(v64))); // 08288
        if (ex) v74 = asuint(vmin(0.77025473f, asfloat(v59))); // 08290
        if (ex) v63 = asuint(fmad(0.0009765625f, asfloat(v60), asfloat(v63))); // 08298
        if (ex) v66 = m18 ? v66 : v75; // 082a0
        if (ex) v67 = m18 ? v67 : v75; // 082a8
        if (ex) v65 = m18 ? v65 : v75; // 082b0
        if (ex) v62 = asuint(fmad(0.0009765625f, asfloat(v61), asfloat(v62))); // 082b8
        if (ex) v68 = asuint(mul_legacy(asfloat(v76), asfloat(v68))); // 082c4
        if (ex) v70 = asuint(mul_legacy(asfloat(v76), asfloat(v70))); // 082c8
        if (ex) v69 = asuint(mul_legacy(asfloat(v76), asfloat(v69))); // 082cc
        if (ex) v60 = asuint(saturate(fadd(-0.42187497f, asfloat(v74)))); // 082d0
        if (ex) v58 = asuint(vmin(1.2714123f, asfloat(v59))); // 082dc
        if (ex) v61 = m16 ? v68 : v76; // 082e4
        if (ex) v50 = asuint(mul_legacy(asfloat(v77), asfloat(v50))); // 082f0
        if (ex) v51 = asuint(mul_legacy(asfloat(v77), asfloat(v51))); // 082f4
        if (ex) v52 = asuint(mul_legacy(asfloat(v77), asfloat(v52))); // 082f8
        if (ex) v68 = m16 ? v69 : v76; // 082fc
        if (ex) v63 = asuint(fadd(asfloat(v63), asfloat(v66))); // 08304
        if (ex) v62 = asuint(fadd(asfloat(v62), asfloat(v65))); // 08308
        if (ex) v69 = m16 ? v70 : v76; // 0830c
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v67))); // 08314
        if (ex) v58 = asuint(saturate(fadd(-0.77025473f, asfloat(v58)))); // 08318
        if (ex) v55 = asuint(mul_legacy(asfloat(v60), asfloat(v55))); // 08328
        if (ex) v54 = asuint(mul_legacy(asfloat(v60), asfloat(v54))); // 0832c
        if (ex) v53 = asuint(mul_legacy(asfloat(v60), asfloat(v53))); // 08330
        if (ex) v61 = asuint(fadd(asfloat(v62), asfloat(v61))); // 08334
        if (ex) v52 = m14 ? v52 : v77; // 08338
        if (ex) v64 = asuint(fadd(asfloat(v64), asfloat(v69))); // 08340
        if (ex) v51 = m14 ? v51 : v77; // 08344
        if (ex) v63 = asuint(fadd(asfloat(v63), asfloat(v68))); // 0834c
        if (ex) v50 = m14 ? v50 : v77; // 08350
        if (ex) v62 = asuint(mul_legacy(asfloat(v58), asfloat(v71))); // 0835c
        if (ex) v65 = asuint(mul_legacy(asfloat(v58), asfloat(v72))); // 08360
        if (ex) v66 = asuint(mul_legacy(asfloat(v58), asfloat(v73))); // 08364
        if (ex) v53 = m12 ? v53 : v60; // 08368
        if (ex) v54 = m12 ? v54 : v60; // 08370
        if (ex) v51 = asuint(fadd(asfloat(v63), asfloat(v51))); // 08378
        if (ex) v55 = m12 ? v55 : v60; // 0837c
        if (ex) v60 = asuint(fadd(asfloat(v61), asfloat(v50))); // 08384
        if (ex) v52 = asuint(fadd(asfloat(v64), asfloat(v52))); // 08388
        if (ex) v50 = asuint(fmul(asfloat(v7), asfloat(v7))); // 0838c
        if (ex) v7 = asuint(rcp_(asfloat(v59))); // 08390
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v54))); // 08394
        if (ex) v61 = vcc ? v65 : v58; // 08398
        if (ex) v59 = vcc ? v66 : v58; // 0839c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 083a0
        if (ex) v58 = vcc ? v62 : v58; // 083a4
        if (ex) v53 = asuint(fadd(asfloat(v60), asfloat(v53))); // 083a8
        if (ex) v54 = asuint(fmul(asfloat(v47), asfloat(v56))); // 083ac
        if (ex) v55 = asuint(fadd(fmul(asfloat(v50), asfloat(v57)), fneg(asfloat(v50)))); // 083b0
        if (ex) v51 = asuint(fadd(asfloat(v51), asfloat(v61))); // 083b8
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v59))); // 083bc
        if (ex) v56 = asuint(fadd(asfloat(v53), asfloat(v58))); // 083c0
        if (ex) v50 = asuint(fadd(fmul(asfloat(v55), asfloat(v54)), asfloat(v50))); // 083c4
        if (ex) v54 = asuint(mul_legacy(asfloat(v51), asfloat(v7))); // 083c8
        if (ex) v53 = asuint(mul_legacy(asfloat(v52), asfloat(v7))); // 083cc
        if (ex) v55 = asuint(mul_legacy(asfloat(v56), asfloat(v7))); // 083d0
    }
    live = live || j_083d4; j_083d4 = false; // 083d4
    if (live) {
        ex = m70; // 083d4
        if (ex) v7 = 0x1u; // 083d8
    }
    live = live || j_083e0; j_083e0 = false; // 083e0
    // ---- exchange first 1: v_readfirstlane at 083e0 (the test that all lanes' v50 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[1u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v50;
    GroupMemoryBarrierWithGroupSync();
    uint xf_1 = xval[(gi & ~63u) + min(xfirst[1u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s12 = xf_1; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 1) // 083e0
        if (ex) v51 = v50; // 083e4
        vcc = ex && (asfloat(s12) == asfloat(v50)); // 083e8
        m12 = vcc != ex; scc = m12; // 083ec
    }
    // ---- exchange count 4: s_bcnt1 of s[12:13] at 083f0. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m12) InterlockedAdd(xcount[4u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_4 = xcount[4u * 2u + (gi >> 6u)];
    if (live) {
        s12 = xc_4; scc = s12 != 0u; // s_bcnt1 over the console wave: exchange count 4 // 083f0
        j_08b24 = j_08b24 || (!scc); live = !(!scc); // 083f4
    }
    if (live) {
        if (ex) v7 = 0x1u ^ v41; // 08400
        if (ex) v41 = 0x0u; // 08404
        vcc = ex && (2.0f > asfloat(v48)); // 08408
        m10 = m10 || vcc; scc = m10; // 0840c
        vcc = ex && m52; scc = vcc; // 08410
        if (ex) v52 = m10 ? 0x1u : 0x0u; // 08414
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v7, v40, v41), 0)); v7 = asuint(t.x); } // 08420
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v96))); // 08430
        if (ex) v7 = asuint(fract_(asfloat(v7))); // 08434
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v7))); // 08438
        if (ex) v7 = asuint(fmul(3.1415927f, asfloat(v7))); // 0843c
        if (ex) v40 = asuint(fmul(0.15915494f, asfloat(v7))); // 08444
        if (ex) v40 = asuint(trunc_(asfloat(v40))); // 08448
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), 0.15915494f), fneg(asfloat(v40)))); // 0844c
        if (ex) v40 = asuint(sin_turns(asfloat(v7))); // 08454
        if (ex) v41 = asuint(cos_turns(asfloat(v7))); // 08458
        j_084d8 = j_084d8 || (!vcc); live = !(!vcc); // 0845c
    }
    if (live) {
        if (ex) v7 = 0xffffffffu; // 08460
        m10 = m10 != true; scc = m10; // 08464
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 08468
        j_084c8 = j_084c8 || (!ex); live = !(!ex); // 0846c
    }
    if (live) {
        s20 = 0x92u; // 08478
        s21 = 0xc00000u; // 0847c
        s22 = 0x14000000u; // 08484
        s23 = 0x0u; // 08488
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v51 = asuint(t.x); v52 = asuint(t.y); } // 08490
        if (ex) v7 = asuint(fsub(asfloat(v44), asfloat(v51))); // 084a0
        if (ex) v46 = asuint(fadd(fmul(0.5f, asfloat(v46)), asfloat(v52))); // 084a4
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 084ac
        vcc = ex && (asfloat(v44) > asfloat(v46)); // 084b0
        m10 = ex && (!(2.0f < asfloat(v7))); // 084b4
        m10 = m10 || vcc; scc = m10; // 084bc
        if (ex) v7 = m10 ? 0xffffffffu : 0x0u; // 084c0
    }
    live = live || j_084c8; j_084c8 = false; // 084c8
    if (live) {
        ex = m24; // 084c8
        vcc = ex && (0xffffffffu == v7); // 084cc
        if (ex) v52 = vcc ? 0x1u : 0x0u; // 084d0
    }
    live = live || j_084d8; j_084d8 = false; // 084d8
    if (live) {
        if (ex) v7 = asuint(fadd(asfloat(s54), asfloat(s54))); // 084e0
        if (ex) v46 = asuint(fadd(asfloat(v97), asfloat(v97))); // 084e8
        if (ex) v51 = asuint(fadd(0.0f, asfloat(v44))); // 084ec
        if (ex) v56 = v43; // 084f0
        s20 = 0x3092u; // 084f4
        if (ex) v58 = asuint(fmul(asfloat(v7), asfloat(v41))); // 084f8
        if (ex) v59 = asuint(fmul(asfloat(v46), asfloat(v40))); // 084fc
        if (ex) v57 = asuint(fmul(asfloat(v7), asfloat(v40))); // 08500
        if (ex) v60 = asuint(fmul(asfloat(v46), asfloat(v41))); // 08504
        if (ex) v7 = asuint(fadd(fmul(asfloat(v7), asfloat(v40)), asfloat(v43))); // 08508
        if (ex) v46 = asuint(fadd(fmul(asfloat(v46), asfloat(v41)), asfloat(v42))); // 08510
        if (ex) v58 = asuint(fadd(fmul(fneg(asfloat(v58)), 0.5f), asfloat(v43))); // 08518
        if (ex) v59 = asuint(fadd(fmul(0.5f, asfloat(v59)), asfloat(v42))); // 08520
        s21 = 0xc00000u; // 08528
        s22 = 0x18500000u; // 08530
        s23 = 0x0u; // 08538
        if (ex) v56 = asuint(fadd(fmul(0.25f, asfloat(v57)), asfloat(v56))); // 0853c
        if (ex) v57 = asuint(fadd(fmul(0.25f, fneg(asfloat(v60))), asfloat(v42))); // 08544
        m26 = ex; // 08550
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v7), asfloat(v46)), asfloat(v51)), 0.0f, 0.0f, 0.0f); v7 = asuint(t.x); } // 08558
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v58), asfloat(v59)), asfloat(v51)), 0.0f, 0.0f, 0.0f); v46 = asuint(t.x); } // 08564
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v56), asfloat(v57)), asfloat(v51)), 0.0f, 0.0f, 0.0f); v51 = asuint(t.x); } // 08570
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v46))); // 08580
        if (ex) v7 = asuint(fadd(asfloat(v7), asfloat(v51))); // 08588
        if (ex) v51 = asuint(fmul(0.33333334f, asfloat(v7))); // 0858c
        if (ex) v7 = 0x0u; // 08594
        ex = ex && (0x0u == v52); // 08598
        j_08b20 = j_08b20 || (!ex); live = !(!ex); // 0859c
    }
    if (live) {
        vcc = ex && (!(0.0001f > asfloat(v51))); // 085a0
        if (ex) v46 = 0x0u; // 085a8
        m10 = m8 != true; scc = m10; // 085ac
        m10 = m10 || vcc; scc = m10; // 085b0
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 085b4
        j_08b14 = j_08b14 || (!ex); live = !(!ex); // 085b8
    }
    if (live) {
        if (ex) v7 = asuint(fmul(asfloat(v48), asfloat(v40))); // 085bc
        if (ex) v40 = asuint(fmul(asfloat(v48), asfloat(v41))); // 085c0
        if (ex) v41 = v43; // 085cc
        if (ex) v56 = v42; // 085d0
        if (ex) v46 = asuint(fmul(asfloat(s54), asfloat(v7))); // 085d4
        if (ex) v52 = asuint(fmul(asfloat(v97), asfloat(v40))); // 085d8
        if (ex) v40 = asuint(fmul(asfloat(s54), asfloat(v40))); // 085dc
        if (ex) v7 = asuint(fmul(asfloat(v97), asfloat(v7))); // 085e0
        s20 = 0x92u; // 085e4
        if (ex) v57 = asuint(fmul(-0.9238795f, asfloat(v46))); // 085e8
        if (ex) v58 = asuint(fmul(0.9238795f, asfloat(v52))); // 085f0
        if (ex) v60 = asuint(fmul(-0.9238795f, asfloat(v40))); // 085f8
        if (ex) v61 = asuint(fmul(0.92387974f, asfloat(v40))); // 08600
        s21 = 0xc00000u; // 08608
        if (ex) v57 = asuint(fadd(fmul(0.38268343f, asfloat(v40)), asfloat(v57))); // 08610
        if (ex) v58 = asuint(fadd(fmul(0.38268343f, asfloat(v7)), asfloat(v58))); // 08618
        s22 = 0x14000000u; // 08620
        s23 = 0x0u; // 08624
        if (ex) v59 = v43; // 08628
        if (ex) v41 = asuint(fadd(fmul(0.081189886f, asfloat(v57)), asfloat(v41))); // 0862c
        if (ex) v56 = asuint(fadd(fmul(0.081189886f, asfloat(v58)), asfloat(v56))); // 08634
        if (ex) v57 = asuint(fmul(-0.9238795f, asfloat(v7))); // 0863c
        if (ex) v58 = v61; // 08644
        if (ex) v60 = asuint(fadd(fmul(0.38268343f, asfloat(v46)), asfloat(v60))); // 08648
        if (ex) v64 = v43; // 08650
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v56)), 0.0f); v41 = asuint(t.x); } // 08658
        if (ex) v56 = asuint(fmul(-0.38268298f, asfloat(v52))); // 08664
        if (ex) v58 = asuint(fadd(fmul(0.38268298f, asfloat(v46)), asfloat(v58))); // 0866c
        if (ex) v59 = asuint(fadd(fmul(0.17469282f, asfloat(v60)), asfloat(v59))); // 08674
        if (ex) v57 = asuint(fadd(fmul(-0.38268343f, asfloat(v52)), asfloat(v57))); // 0867c
        if (ex) v60 = v42; // 08684
        if (ex) v56 = asuint(fadd(fmul(0.92387974f, asfloat(v7)), asfloat(v56))); // 08688
        if (ex) v65 = v42; // 08690
        if (ex) v63 = asuint(fmul(0.3826839f, asfloat(v7))); // 08694
        if (ex) v62 = asuint(fmul(0.3826839f, asfloat(v40))); // 0869c
        if (ex) v60 = asuint(fadd(fmul(0.17469282f, asfloat(v57)), asfloat(v60))); // 086a4
        if (ex) v64 = asuint(fadd(fmul(0.28937906f, asfloat(v58)), asfloat(v64))); // 086ac
        if (ex) v65 = asuint(fadd(fmul(0.28937906f, asfloat(v56)), asfloat(v65))); // 086b4
        if (ex) v56 = asuint(fmul(-0.38268384f, asfloat(v40))); // 086bc
        if (ex) v66 = asuint(fadd(fmul(-0.9238793f, asfloat(v46)), fneg(asfloat(v62)))); // 086c4
        if (ex) v67 = v43; // 086d0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v60)), 0.0f); v57 = asuint(t.x); } // 086d4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v58 = asuint(t.x); } // 086e0
        if (ex) v59 = asuint(fmul(-0.38268384f, asfloat(v7))); // 086ec
        if (ex) v63 = asuint(fadd(fmul(0.9238793f, asfloat(v52)), fneg(asfloat(v63)))); // 086f4
        if (ex) v68 = v42; // 08700
        if (ex) v64 = asuint(fmul(0.3826839f, asfloat(v52))); // 08704
        if (ex) v67 = asuint(fadd(fmul(0.421875f, asfloat(v66)), asfloat(v67))); // 0870c
        if (ex) v56 = asuint(fadd(fmul(0.9238794f, asfloat(v46)), asfloat(v56))); // 08714
        if (ex) v65 = v43; // 0871c
        if (ex) v68 = asuint(fadd(fmul(0.421875f, asfloat(v63)), asfloat(v68))); // 08720
        if (ex) v63 = asuint(fmul(-0.3826839f, asfloat(v46))); // 08728
        if (ex) v59 = asuint(fadd(fmul(-0.9238794f, asfloat(v52)), asfloat(v59))); // 08730
        if (ex) v66 = v42; // 08738
        if (ex) v65 = asuint(fadd(fmul(0.5700449f, asfloat(v56)), asfloat(v65))); // 0873c
        if (ex) v56 = asuint(fmul(-0.92387974f, asfloat(v7))); // 08744
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v67), asfloat(v68)), 0.0f); v60 = asuint(t.x); } // 0874c
        if (ex) v63 = asuint(fadd(fmul(0.9238793f, asfloat(v40)), asfloat(v63))); // 08758
        if (ex) v40 = v43; // 08760
        if (ex) v66 = asuint(fadd(fmul(0.5700449f, asfloat(v59)), asfloat(v66))); // 08764
        if (ex) v64 = asuint(fadd(fmul(0.9238793f, asfloat(v7)), asfloat(v64))); // 0876c
        if (ex) v67 = v42; // 08774
        if (ex) v59 = asuint(fadd(fmul(-0.38268295f, asfloat(v46)), fneg(asfloat(v61)))); // 08778
        if (ex) v61 = v43; // 08784
        if (ex) v40 = asuint(fadd(fmul(0.7323776f, asfloat(v63)), asfloat(v40))); // 08788
        if (ex) v56 = asuint(fadd(fmul(0.38268295f, asfloat(v52)), asfloat(v56))); // 08790
        if (ex) v67 = asuint(fadd(fmul(0.7323776f, asfloat(v64)), asfloat(v67))); // 08798
        if (ex) v63 = v42; // 087a0
        if (ex) v52 = asuint(fmul(-0.9238793f, asfloat(v52))); // 087a4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v64 = asuint(t.x); } // 087ac
        if (ex) v62 = asuint(fadd(fmul(0.9238793f, asfloat(v46)), asfloat(v62))); // 087b8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v40), asfloat(v67)), 0.0f); v40 = asuint(t.x); } // 087c0
        if (ex) v61 = asuint(fadd(fmul(0.90773046f, asfloat(v59)), asfloat(v61))); // 087cc
        if (ex) v52 = asuint(fadd(fmul(0.3826839f, asfloat(v7)), asfloat(v52))); // 087d4
        if (ex) v63 = asuint(fadd(fmul(0.90773046f, asfloat(v56)), asfloat(v63))); // 087dc
        if (ex) v43 = asuint(fadd(fmul(1.0952f, asfloat(v62)), asfloat(v43))); // 087e4
        if (ex) v42 = asuint(fadd(fmul(1.0952f, asfloat(v52)), asfloat(v42))); // 087ec
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v63)), 0.0f); v7 = asuint(t.x); } // 087f4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 08800
        if (ex) v43 = asuint(fadd(asfloat(v45), asfloat(v45))); // 0880c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v47), 0.5f), 0.5f)); // 08810
        if (ex) v43 = asuint(fmul(asfloat(v45), asfloat(v43))); // 08818
        if (ex) v43 = asuint(fmul(asfloat(v48), asfloat(v43))); // 0881c
        if (ex) v45 = asuint(fadd(fmul(0.081189886f, fneg(asfloat(v43))), asfloat(v44))); // 08820
        if (ex) v46 = asuint(fadd(fmul(0.17469282f, fneg(asfloat(v43))), asfloat(v44))); // 0882c
        if (ex) v52 = asuint(fadd(fmul(0.421875f, fneg(asfloat(v43))), asfloat(v44))); // 08838
        if (ex) v59 = asuint(fadd(fmul(0.5700449f, fneg(asfloat(v43))), asfloat(v44))); // 08844
        if (ex) v61 = asuint(fadd(fmul(0.7323776f, fneg(asfloat(v43))), asfloat(v44))); // 08850
        if (ex) v62 = asuint(fadd(fmul(0.90773046f, fneg(asfloat(v43))), asfloat(v44))); // 0885c
        m18 = ex && (asfloat(v45) > asfloat(v41)); // 0886c
        if (ex) v45 = asuint(fadd(fmul(0.28937906f, fneg(asfloat(v43))), asfloat(v44))); // 08874
        if (ex) v43 = asuint(fadd(fmul(1.0952f, fneg(asfloat(v43))), asfloat(v44))); // 08880
        vcc = ex && (asfloat(v46) > asfloat(v57)); // 08890
        if (ex) v46 = m18 ? 0x3f6b3724u : 0x0u; // 08894
        m16 = ex && (asfloat(v45) > asfloat(v58)); // 088a4
        if (ex) v56 = vcc ? 0x3f534755u : 0x0u; // 088ac
        if (ex) v45 = asuint(fadd(0.0f, asfloat(v46))); // 088b8
        if (ex) v41 = asuint(fadd(fmul(asfloat(v41), asfloat(v46)), 0.0f)); // 088bc
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v56))); // 088c4
        if (ex) v41 = asuint(fadd(fmul(asfloat(v57), asfloat(v56)), asfloat(v41))); // 088c8
        m10 = ex && (asfloat(v52) > asfloat(v60)); // 088d0
        if (ex) v52 = m16 ? 0x3f35eb41u : 0x0u; // 088d8
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v52))); // 088e4
        if (ex) v41 = asuint(fadd(fmul(asfloat(v58), asfloat(v52)), asfloat(v41))); // 088e8
        m12 = ex && (asfloat(v59) > asfloat(v64)); // 088f0
        if (ex) v59 = m10 ? 0x3f140000u : 0x0u; // 088f8
        m14 = ex && (asfloat(v61) > asfloat(v40)); // 08908
        if (ex) v61 = m12 ? 0x3edc2314u : 0x0u; // 08910
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v59))); // 0891c
        if (ex) v46 = m14 ? 0x3e8905ceu : 0x0u; // 08920
        if (ex) v41 = asuint(fadd(fmul(asfloat(v60), asfloat(v59)), asfloat(v41))); // 0892c
        m20 = ex && (asfloat(v62) > asfloat(v7)); // 08934
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v61))); // 0893c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v64), asfloat(v61)), asfloat(v41))); // 08940
        m22 = ex && (asfloat(v43) > asfloat(v42)); // 08948
        if (ex) v43 = m20 ? 0x3dbcf7d0u : 0x0u; // 08950
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v46))); // 0895c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v40), asfloat(v46)), asfloat(v41))); // 08960
        if (ex) v52 = m22 ? 0xbdc2f830u : 0x0u; // 08964
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v43))); // 08970
        if (ex) v41 = asuint(fadd(fmul(asfloat(v7), asfloat(v43)), asfloat(v41))); // 08974
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v52))); // 08978
        if (ex) v41 = asuint(fadd(fmul(asfloat(v42), asfloat(v52)), asfloat(v41))); // 0897c
        if (ex) v42 = asuint(fmul(0.0009765625f, asfloat(v51))); // 08980
        if (ex) v40 = asuint(vmax(1e-05f, asfloat(v45))); // 08988
        m24 = ex && (!(0.0f == asfloat(v45))); // 08990
        if (ex) v42 = m8 ? 0x3a800000u : v42; // 08998
        if (ex) v7 = asuint(rcp_(asfloat(v40))); // 089a4
        if (ex) v40 = asuint(rcp_(asfloat(v48))); // 089a8
        if (ex) v7 = asuint(fadd(fmul(fneg(asfloat(v7)), asfloat(v41)), asfloat(v44))); // 089ac
        if (ex) v7 = asuint(fmul(asfloat(v49), asfloat(v7))); // 089b4
        if (ex) v7 = m24 ? v7 : 0x0u; // 089b8
        if (ex) v7 = asuint(saturate(fmul(asfloat(v7), asfloat(v40)))); // 089c0
        if (ex) v7 = asuint(vmax(0.03125f, asfloat(v7))); // 089c8
        if (ex) v40 = asuint(fmul(asfloat(v7), asfloat(v7))); // 089d0
        if (ex) v7 = asuint(saturate(fmul(3.0f, asfloat(v7)))); // 089d4
        if (ex) v41 = asuint(vmin(0.0065917973f, asfloat(v40))); // 089e0
        if (ex) v43 = asuint(vmin(0.030517584f, asfloat(v40))); // 089e8
        if (ex) v44 = asuint(vmin(0.08374024f, asfloat(v40))); // 089f0
        if (ex) v45 = asuint(vmin(0.17797852f, asfloat(v40))); // 089f8
        if (ex) v7 = asuint(fmul(asfloat(v47), asfloat(v7))); // 08a00
        if (ex) v41 = asuint(saturate(fadd(-0.0009765625f, asfloat(v41)))); // 08a04
        if (ex) v43 = asuint(saturate(fadd(-0.0065917973f, asfloat(v43)))); // 08a10
        if (ex) v44 = asuint(saturate(fadd(-0.030517584f, asfloat(v44)))); // 08a1c
        if (ex) v45 = asuint(saturate(fadd(-0.08374024f, asfloat(v45)))); // 08a28
        if (ex) v41 = m18 ? 0x0u : v41; // 08a34
        if (ex) v43 = vcc ? 0x0u : v43; // 08a3c
        if (ex) v44 = m16 ? 0x0u : v44; // 08a44
        if (ex) v45 = m10 ? 0x0u : v45; // 08a4c
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 08a54
        if (ex) v42 = asuint(vmin(0.32495117f, asfloat(v40))); // 08a58
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v43))); // 08a60
        if (ex) v43 = asuint(vmin(0.53637695f, asfloat(v40))); // 08a64
        if (ex) v42 = asuint(saturate(fadd(-0.17797852f, asfloat(v42)))); // 08a6c
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v44))); // 08a78
        if (ex) v44 = asuint(vmin(0.8239746f, asfloat(v40))); // 08a7c
        if (ex) v43 = asuint(saturate(fadd(-0.32495117f, asfloat(v43)))); // 08a84
        if (ex) v42 = m12 ? 0x0u : v42; // 08a90
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v45))); // 08a98
        if (ex) v44 = asuint(saturate(fadd(-0.53637695f, asfloat(v44)))); // 08a9c
        if (ex) v45 = asuint(vmin(1.1994629f, asfloat(v40))); // 08aa8
        if (ex) v43 = m14 ? 0x0u : v43; // 08ab0
        if (ex) v40 = asuint(rcp_(asfloat(v40))); // 08ab8
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v42))); // 08abc
        if (ex) v44 = m20 ? 0x0u : v44; // 08ac0
        if (ex) v42 = asuint(saturate(fadd(-0.8239746f, asfloat(v45)))); // 08ac8
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v43))); // 08ad4
        if (ex) v42 = m22 ? 0x0u : v42; // 08ad8
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v44))); // 08ae0
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v42))); // 08ae4
        if (ex) v40 = asuint(fmul(asfloat(v41), asfloat(v40))); // 08ae8
        if (ex) v41 = asuint(fmul(asfloat(v51), asfloat(v40))); // 08aec
        if (ex) v40 = m8 ? v41 : v40; // 08af0
        if (ex) v41 = 0x40400000u; // 08af8
        if (ex) v46 = asuint(fmul(asfloat(v40), asfloat(v40))); // 08b00
        if (ex) v41 = asuint(fadd(fmul(-2.0f, asfloat(v40)), asfloat(v41))); // 08b04
        if (ex) v40 = asuint(fadd(fmul(asfloat(v46), asfloat(v41)), fneg(asfloat(v46)))); // 08b08
        if (ex) v46 = asuint(fadd(fmul(asfloat(v7), asfloat(v40)), asfloat(v46))); // 08b10
    }
    live = live || j_08b14; j_08b14 = false; // 08b14
    if (live) {
        ex = m28; // 08b14
        if (ex) v7 = 0x1u; // 08b18
        if (ex) v51 = v46; // 08b1c
    }
    live = live || j_08b20; j_08b20 = false; // 08b20
    if (live) {
        ex = m26; // 08b20
    }
    live = live || j_08b24; j_08b24 = false; // 08b24
    if (live) {
        if (ex) v40 = 0x0u; // 08b24
        if (ex) v45 = 0x3f800000u; // 08b28
        vcc = ex && m68; scc = vcc; // 08b2c
        j_08b84 = j_08b84 || (!vcc); live = !(!vcc); // 08b30
    }
    if (live) {
        if (ex) v8 = asuint(vmin(vmin(asfloat(v8), asfloat(v22)), asfloat(v36))); // 08b34
        if (ex) v22 = uint(int(asfloat(s67))); // 08b3c
        if (ex) v8 = asuint(vmin(1.0f, asfloat(v8))); // 08b40
        s8 = v22; // v_readfirstlane: this lane (made from scalars) // 08b44
        if (ex) v22 = asuint(vmin(asfloat(v8), asfloat(v37))); // 08b48
        scc = s8 == 0x3u; // 08b4c
        m8 = scc ? ex : false; // 08b50
        if (ex) v8 = m8 ? v8 : v22; // 08b54
        s8 = 0x41855556u; // 08b5c
        if (ex) v8 = asuint(fadd(fmul(asfloat(v8), asfloat(s8)), -7.0f)); // 08b64
        if (ex) v22 = asuint(saturate(vmax(asfloat(v8), asfloat(v8)))); // 08b70
        if (ex) v45 = asuint(saturate(fadd(asfloat(v8), 1.0f))); // 08b78
        if (ex) v40 = asuint(fmul(asfloat(v22), asfloat(v22))); // 08b80
    }
    live = live || j_08b84; j_08b84 = false; // 08b84
    if (live) {
        if (ex) v22 = asuint(saturate(fadd(asfloat(v50), asfloat(v40)))); // 08b84
        if (ex) v41 = asuint(saturate(fadd(asfloat(v40), 1.0f))); // 08b8c
        if (ex) v42 = asuint(saturate(fadd(asfloat(v51), asfloat(v40)))); // 08b94
        if (ex) v8 = asuint(saturate(fadd(asfloat(v40), asfloat(v55)))); // 08b9c
        if (ex) v37 = asuint(saturate(fadd(asfloat(v40), asfloat(v54)))); // 08ba4
        if (ex) v36 = asuint(saturate(fadd(asfloat(v40), asfloat(v53)))); // 08bac
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v41))); // 08bb4
        if (ex) v40 = asuint(fmul(asfloat(v41), asfloat(v42))); // 08bb8
    }
    live = live || j_08bc0; j_08bc0 = false; // 08bc0
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 08bc0
        j_08c14 = j_08c14 || (!ex); live = !(!ex); // 08bc4
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 08bd4
        if (ex) v41 = asuint(fmul(asfloat(s9), asfloat(v25))); // 08be0
        if (ex) v41 = asuint(fadd(fmul(asfloat(s8), asfloat(v23)), asfloat(v41))); // 08be4
        if (ex) v41 = asuint(fadd(fmul(asfloat(s10), asfloat(v24)), asfloat(v41))); // 08be8
        if (ex) v41 = asuint(saturate(fmul(5.0f, asfloat(v41)))); // 08bec
        if (ex) v42 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 08bf8
        if (ex) v42 = asuint(fmul(asfloat(v41), asfloat(v42))); // 08c00
        if (ex) v41 = asuint(saturate(fadd(fmul(fneg(asfloat(v41)), asfloat(v42)), 1.0f))); // 08c04
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v41))); // 08c0c
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v41))); // 08c10
    }
    live = live || j_08c14; j_08c14 = false; // 08c14
    if (live) {
        ex = m2; // 08c14
        vcc = ex && (0.0001f < asfloat(v22)); // 08c18
        m2 = ex && (0.0001f < asfloat(v40)); // 08c20
        if (ex) v41 = asuint(fmul(asfloat(v11), asfloat(v22))); // 08c2c
        if (ex) v42 = asuint(fmul(asfloat(v11), asfloat(v40))); // 08c30
        vcc = vcc || m2; scc = vcc; // 08c34
        if (ex) v11 = vcc ? v41 : v22; // 08c38
        if (ex) v22 = vcc ? v42 : v40; // 08c3c
        vcc = ex && (0.0001f < asfloat(v11)); // 08c40
        m2 = ex && (0.0001f < asfloat(v22)); // 08c48
        m2 = vcc || m2; scc = m2; // 08c54
        { bool t = m2; m28 = ex; ex = ex && t; scc = ex; } // 08c58
        j_0ac30 = j_0ac30 || (!ex); live = !(!ex); // 08c5c
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v45))); // 08c60
        vcc = ex && !m56; scc = vcc; // 08c64
        j_09050 = j_09050 || (!vcc); live = !(!vcc); // 08c68
    }
    if (live) {
        if (ex) v41 = m64 ? 0x0u : v40; // 08c6c
        scc = s51 == 0x0u; // 08c74
        j_09014 = j_09014 || (!scc); live = !(!scc); // 08c78
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 08c88
        if (ex) v42 = s3 + v5; // 08c94
        if (ex) v43 = s2 + v34; // 08c98
        m2 = ex; // 08c9c
        if (ex) v42 = asuint(float(v42)); // 08ca0
        if (ex) v43 = asuint(float(v43)); // 08ca4
        if (ex) v42 = asuint(fmul(0.33333334f, asfloat(v42))); // 08ca8
        if (ex) v43 = asuint(fmul(0.33333334f, asfloat(v43))); // 08cb0
        if (ex) v44 = asuint(fract_(asfloat(v42))); // 08cb8
        vcc = ex && (asfloat(v42) >= fneg(asfloat(v42))); // 08cbc
        if (ex) v42 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 08cc4
        if (ex) v44 = asuint(fract_(asfloat(v43))); // 08ccc
        vcc = ex && (asfloat(v43) >= fneg(asfloat(v43))); // 08cd0
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 08cd8
        if (ex) v43 = vcc ? asuint(asfloat(v44)) : asuint(fneg(asfloat(v44))); // 08ce0
        if (ex) v42 = asuint(fmul(3.0f, asfloat(v42))); // 08ce8
        if (ex) v42 = asuint(fadd(fmul(3.0f, asfloat(v43)), asfloat(v42))); // 08cf0
        if (ex) v42 = uint(int(asfloat(v42))); // 08cf8
        if (ex) v42 = s88 + v42; // 08cfc
        if (ex) v43 = mul_hi_u32(0x38e38e39u, v42); // 08d00
        if (ex) v43 = v43 >> (0x1u & 31u); // 08d0c
        if (ex) v43 = (v43 << (0x3u & 31u)) + v43; // 08d10
        if (ex) v43 = v42 - v43; // 08d18
        if (ex) v42 = 0x3f666666u; // 08d1c
        ex = ex && (0x0u != v43); // 08d24
        if (ex) v42 = (v43 << (0x2u & 31u)) + 0x1cu; // 08d28
        if (ex) v42 = 0x1cu & v42; // 08d30
        if (ex) v42 = bfe_u32(0x18476352u, v42, 0x4u); // 08d34
        if (ex) v42 = asuint(float(v42 & 0xffu)); // 08d40
        if (ex) v42 = asuint(fmul(0.1f, asfloat(v42))); // 08d44
        ex = m2; // 08d4c
        if (ex) v42 = asuint(fmul(3.1415927f, asfloat(v42))); // 08d50
        if (ex) v44 = asuint(float(v5)); // 08d58
        if (ex) v51 = v5 >> (0x1u & 31u); // 08d6c
        if (ex) v43 = asuint(fmul(0.15915494f, asfloat(v42))); // 08d70
        if (ex) v46 = v44; // 08d74
        if (ex) v48 = v44; // 08d78
        if (ex) v43 = asuint(trunc_(asfloat(v43))); // 08d7c
        if (ex) v42 = asuint(fadd(fmul(asfloat(v42), 0.15915494f), fneg(asfloat(v43)))); // 08d80
        if (ex) v43 = asuint(float(v34)); // 08d88
        if (ex) v34 = v34 >> (0x1u & 31u); // 08d8c
        if (ex) v45 = asuint(cos_turns(asfloat(v42))); // 08d90
        if (ex) v47 = v43; // 08d94
        if (ex) v42 = asuint(sin_turns(asfloat(v42))); // 08d98
        if (ex) v46 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v46))); // 08d9c
        if (ex) v49 = asuint(fadd(fmul(1.05f, fneg(asfloat(v45))), asfloat(v43))); // 08da4
        if (ex) v43 = asuint(fadd(fmul(1.05f, asfloat(v45)), asfloat(v43))); // 08db0
        if (ex) v47 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v47))); // 08db8
        if (ex) v48 = asuint(fadd(fmul(1.05f, asfloat(v42)), asfloat(v48))); // 08dc0
        if (ex) v46 = uint(asfloat(v46)); // 08dc8
        if (ex) v42 = asuint(fadd(fmul(1.05f, fneg(asfloat(v42))), asfloat(v44))); // 08dcc
        if (ex) v44 = uint(asfloat(v49)); // 08dd8
        if (ex) v47 = uint(asfloat(v47)); // 08ddc
        if (ex) v45 = uint(asfloat(v48)); // 08de0
        if (ex) v46 = v46 >> (0x1u & 31u); // 08de4
        if (ex) v43 = uint(asfloat(v43)); // 08de8
        if (ex) v42 = uint(asfloat(v42)); // 08dec
        if (ex) v47 = v47 >> (0x1u & 31u); // 08df0
        if (ex) v45 = v45 >> (0x1u & 31u); // 08df4
        if (ex) v44 = v44 >> (0x1u & 31u); // 08df8
        if (ex) v43 = v43 >> (0x1u & 31u); // 08dfc
        if (ex) v42 = v42 >> (0x1u & 31u); // 08e00
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v47, v46), 0)); v48 = asuint(t.x); } // 08e08
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v45), 0)); v49 = asuint(t.x); } // 08e14
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v43, v42), 0)); v50 = asuint(t.x); } // 08e20
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v47, v46), 0)); v46 = asuint(t.x); } // 08e2c
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v44, v42), 0)); v47 = asuint(t.x); } // 08e38
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v45), 0)); v45 = asuint(t.x); } // 08e44
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v43, v42), 0)); v43 = asuint(t.x); } // 08e50
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v44, v42), 0)); v42 = asuint(t.x); } // 08e5c
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v51), 0)); v34 = asuint(t.x); } // 08e68
        if (ex) v44 = asuint(rcp_(abs(asfloat(v48)))); // 08e78
        if (ex) v48 = asuint(rcp_(abs(asfloat(v49)))); // 08e84
        if (ex) v51 = bfe_u32(v45, 0xdu, 0x1u); // 08e90
        if (ex) v45 = asuint(float(v45 & 0xffu)); // 08e98
        if (ex) v53 = bfe_u32(v43, 0xdu, 0x1u); // 08ea0
        if (ex) v44 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 08ea8
        if (ex) v49 = asuint(rcp_(abs(asfloat(v50)))); // 08eb0
        if (ex) v51 = asuint(float(v51 & 0xffu)); // 08eb8
        if (ex) v43 = asuint(float(v43 & 0xffu)); // 08ebc
        if (ex) v45 = asuint(fmul(0.003921569f, asfloat(v45))); // 08ec0
        m2 = ex && (0.075f > abs(asfloat(v44))); // 08ec8
        if (ex) v44 = asuint(rcp_(abs(asfloat(v47)))); // 08ed4
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v48)), 1.0f)); // 08edc
        if (ex) v47 = asuint(float(v46 & 0xffu)); // 08ee4
        if (ex) v46 = bfe_u32(v46, 0xdu, 0x1u); // 08ee8
        if (ex) v50 = m2 ? 0x3f800000u : 0x0u; // 08ef0
        m2 = ex && (0.075f > abs(asfloat(v48))); // 08ef8
        if (ex) v48 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v49)), 1.0f)); // 08f04
        if (ex) v47 = asuint(fmul(0.003921569f, asfloat(v47))); // 08f0c
        if (ex) v52 = asuint(fadd(0.0f, asfloat(v50))); // 08f14
        if (ex) v39 = asuint(fadd(fmul(fneg(abs(asfloat(v39))), asfloat(v44)), 1.0f)); // 08f18
        if (ex) v49 = m2 ? 0x3f800000u : 0x0u; // 08f20
        m2 = ex && (0.075f > abs(asfloat(v48))); // 08f28
        if (ex) v46 = asuint(float(v46 & 0xffu)); // 08f34
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v47))); // 08f38
        if (ex) v48 = asuint(fadd(asfloat(v52), asfloat(v49))); // 08f3c
        if (ex) v44 = m2 ? 0x3f800000u : 0x0u; // 08f40
        m2 = ex && (0.075f > abs(asfloat(v39))); // 08f48
        if (ex) v52 = bfe_u32(v42, 0xdu, 0x1u); // 08f58
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 08f60
        if (ex) v51 = asuint(float(v53 & 0xffu)); // 08f64
        if (ex) v39 = asuint(float(v42 & 0xffu)); // 08f68
        if (ex) v42 = asuint(fmul(0.003921569f, asfloat(v43))); // 08f6c
        if (ex) v43 = asuint(fmul(asfloat(v45), asfloat(v45))); // 08f74
        if (ex) v45 = asuint(fadd(fmul(asfloat(v50), asfloat(v47)), 0.0f)); // 08f78
        if (ex) v47 = m2 ? 0x3f800000u : 0x0u; // 08f80
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v44))); // 08f88
        if (ex) v50 = v34 >> (0xdu & 31u); // 08f90
        if (ex) v52 = asuint(float(v52 & 0xffu)); // 08f94
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 08f98
        if (ex) v34 = asuint(float(v34 & 0xffu)); // 08f9c
        if (ex) v39 = asuint(fmul(0.003921569f, asfloat(v39))); // 08fa0
        if (ex) v45 = asuint(fadd(fmul(asfloat(v49), asfloat(v43)), asfloat(v45))); // 08fa8
        if (ex) v42 = asuint(fmul(asfloat(v42), asfloat(v42))); // 08fac
        if (ex) v43 = asuint(fadd(asfloat(v48), asfloat(v47))); // 08fb0
        if (ex) v48 = 0x1u & v50; // 08fb4
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v52))); // 08fb8
        if (ex) v34 = asuint(fmul(0.003921569f, asfloat(v34))); // 08fbc
        if (ex) v45 = asuint(fadd(fmul(asfloat(v44), asfloat(v42)), asfloat(v45))); // 08fc4
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v39))); // 08fc8
        if (ex) v42 = asuint(rcp_(asfloat(v43))); // 08fcc
        vcc = ex && (0x1u == v48); // 08fd0
        m2 = ex && (0.0f < asfloat(v46)); // 08fd4
        if (ex) v34 = asuint(fmul(asfloat(v34), asfloat(v34))); // 08fdc
        if (ex) v45 = asuint(fadd(fmul(asfloat(v47), asfloat(v39)), asfloat(v45))); // 08fe0
        vcc = vcc || m2; scc = vcc; // 08fe4
        m2 = ex && (0.0f == asfloat(v43)); // 08fe8
        if (ex) v34 = vcc ? 0x0u : v34; // 08ff0
        if (ex) v39 = asuint(fmul(asfloat(v42), asfloat(v45))); // 08ff8
        if (ex) v34 = m2 ? v34 : v39; // 08ffc
        if (ex) v39 = asuint(saturate(fadd(asfloat(v41), asfloat(v34)))); // 09004
        if (ex) v41 = vcc ? v34 : v39; // 0900c
        j_09048 = j_09048 || (true); live = !(true); // 09010
    }
    live = live || j_09014; j_09014 = false; // 09014
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v5), 0)); v34 = asuint(t.x); } // 09020
        if (ex) v34 = asuint(float(v34 & 0xffu)); // 09030
        if (ex) v34 = asuint(fmul(0.003921569f, asfloat(v34))); // 09034
        if (ex) v41 = asuint(saturate(fadd(fmul(asfloat(v34), asfloat(v34)), asfloat(v41)))); // 0903c
    }
    live = live || j_09048; j_09048 = false; // 09048
    if (live) {
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v41))); // 09048
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v41))); // 0904c
    }
    live = live || j_09050; j_09050 = false; // 09050
    if (live) {
        vcc = ex && (0.0001f < asfloat(v11)); // 09050
        m2 = ex && (0.0001f < asfloat(v22)); // 09058
        m2 = vcc || m2; scc = m2; // 09064
        { bool t = m2; m30 = ex; ex = ex && t; scc = ex; } // 09068
        j_0ac30 = j_0ac30 || (!ex); live = !(!ex); // 0906c
    }
    if (live) {
        if (ex) v34 = v30 >> (0x3u & 31u); // 09080
        if (ex) v39 = asuint(saturate(fadd(asfloat(v40), asfloat(v40)))); // 09084
        if (ex) v41 = 0x3u & v30; // 0908c
        if (ex) v42 = asuint(fmul(asfloat(v9), asfloat(v23))); // 09090
        if (ex) v34 = 0x1u & v34; // 09094
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v39))); // 09098
        vcc = ex && (0x1u == v41); // 0909c
        if (ex) v39 = asuint(fmul(asfloat(v9), asfloat(v24))); // 090a0
        m2 = ex && (0.0f == asfloat(v40)); // 090a4
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 090b0
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 090b8
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 090c0
        m8 = ex && (0x1u == v34); // 090cc
        if (ex) v34 = asuint(fmul(asfloat(v9), asfloat(v25))); // 090d4
        m10 = vcc || m8; scc = m10; // 090d8
        vcc = m10 && m2; scc = vcc; // 090dc
        if (ex) v28 = asuint(fadd(fmul(asfloat(s19), asfloat(v42)), asfloat(v28))); // 090e4
        if (ex) v29 = asuint(fadd(fmul(asfloat(s19), asfloat(v34)), asfloat(v29))); // 090e8
        if (ex) v27 = asuint(fadd(fmul(asfloat(s19), asfloat(v39)), asfloat(v27))); // 090ec
        scc = s20 != 0x0u; // 090f0
        m32 = scc ? ex : false; // 090f4
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 090f8
        j_0911c = j_0911c || (!ex); live = !(!ex); // 090fc
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 0910c
        if (ex) v34 = s15; // 09118
    }
    live = live || j_0911c; j_0911c = false; // 0911c
    if (live) {
        ex = m10 && !ex; scc = ex; // 0911c
        j_09144 = j_09144 || (!ex); live = !(!ex); // 09120
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 09130
        if (ex) v34 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(s17))); // 0913c
    }
    live = live || j_09144; j_09144 = false; // 09144
    if (live) {
        ex = m10; // 09144
        if (ex) v41 = s16; // 09148
        if (ex) v42 = s18; // 0914c
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 09150
        j_09174 = j_09174 || (!ex); live = !(!ex); // 09154
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 09164
        if (ex) v42 = s15; // 09170
    }
    live = live || j_09174; j_09174 = false; // 09174
    if (live) {
        ex = m10 && !ex; scc = ex; // 09174
        j_09198 = j_09198 || (!ex); live = !(!ex); // 09178
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 09188
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v42))); // 09194
    }
    live = live || j_09198; j_09198 = false; // 09198
    if (live) {
        ex = m10; // 09198
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 091a8
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 091b0
        j_091c0 = j_091c0 || (!ex); live = !(!ex); // 091b4
    }
    if (live) {
        if (ex) v39 = s18; // 091bc
    }
    live = live || j_091c0; j_091c0 = false; // 091c0
    if (live) {
        ex = m10 && !ex; scc = ex; // 091c0
        j_091d4 = j_091d4 || (!ex); live = !(!ex); // 091c4
    }
    if (live) {
        if (ex) v39 = asuint(fadd(fmul(asfloat(v40), asfloat(s17)), asfloat(s16))); // 091cc
    }
    live = live || j_091d4; j_091d4 = false; // 091d4
    if (live) {
        ex = m10; // 091d4
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 091d8
        j_09200 = j_09200 || (!ex); live = !(!ex); // 091dc
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 091f0
        if (ex) v43 = s15; // 091fc
    }
    live = live || j_09200; j_09200 = false; // 09200
    if (live) {
        ex = m10 && !ex; scc = ex; // 09200
        j_0922c = j_0922c || (!ex); live = !(!ex); // 09204
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 09218
        if (ex) v43 = asuint(fadd(fmul(asfloat(s15), asfloat(v40)), asfloat(v41))); // 09224
    }
    live = live || j_0922c; j_0922c = false; // 0922c
    if (live) {
        ex = m10; // 0922c
        m10 = m2 != true; scc = m10; // 09230
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 09234
        j_0929c = j_0929c || (!ex); live = !(!ex); // 09238
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 09248
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 09250
        if (ex) v41 = asuint(fsub(asfloat(s17), asfloat(s16))); // 0925c
        if (ex) v44 = asuint(fsub(asfloat(v9), asfloat(s16))); // 09264
        if (ex) v45 = asuint(fsub(asfloat(s18), asfloat(v39))); // 09268
        if (ex) v46 = asuint(fsub(asfloat(s19), asfloat(v43))); // 0926c
        if (ex) v47 = asuint(fsub(asfloat(s15), asfloat(v42))); // 09270
        if (ex) v41 = asuint(rcp_(asfloat(v41))); // 09274
        if (ex) v41 = asuint(saturate(fmul(asfloat(v44), asfloat(v41)))); // 09278
        if (ex) v44 = asuint(fadd(fmul(-2.0f, asfloat(v41)), 3.0f)); // 09280
        if (ex) v44 = asuint(fmul(asfloat(v41), asfloat(v44))); // 09288
        if (ex) v41 = asuint(fmul(asfloat(v41), asfloat(v44))); // 0928c
        if (ex) v39 = asuint(fadd(fmul(asfloat(v45), asfloat(v41)), asfloat(v39))); // 09290
        if (ex) v43 = asuint(fadd(fmul(asfloat(v41), asfloat(v46)), asfloat(v43))); // 09294
        if (ex) v42 = asuint(fadd(fmul(asfloat(v41), asfloat(v47)), asfloat(v42))); // 09298
    }
    live = live || j_0929c; j_0929c = false; // 0929c
    if (live) {
        ex = m10; // 0929c
        if (ex) v41 = 0x3f666666u; // 092a0
        m8 = m8 != true; scc = m8; // 092a8
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 092b0
        j_092d4 = j_092d4 || (!ex); live = !(!ex); // 092b4
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 092c4
        if (ex) v41 = s8; // 092d0
    }
    live = live || j_092d4; j_092d4 = false; // 092d4
    if (live) {
        ex = m16; // 092d4
        if (ex) v30 = v30 >> (0x6u & 31u); // 092d8
        if (ex) v30 = 0x1u & v30; // 092dc
        m8 = ex && (0x1u == v30); // 092e0
        m8 = m8 || vcc; scc = m8; // 092e8
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 092ec
        j_0932c = j_0932c || (!ex); live = !(!ex); // 092f0
    }
    if (live) {
        if (ex) v26 = asuint(fmul(asfloat(v31), asfloat(v25))); // 092f4
        if (ex) v30 = 0x3ba3d70au; // 092f8
        if (ex) v26 = asuint(fadd(fmul(asfloat(v33), asfloat(v23)), asfloat(v26))); // 09300
        if (ex) v30 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v30))); // 09304
        if (ex) v26 = asuint(fadd(fmul(asfloat(v32), asfloat(v24)), asfloat(v26))); // 0930c
        if (ex) v26 = asuint(fmul(asfloat(v26), asfloat(v26))); // 09310
        if (ex) v26 = asuint(saturate(fadd(fmul(fneg(asfloat(v26)), asfloat(v26)), 1.0f))); // 09314
        if (ex) v26 = asuint(fmul(asfloat(v30), asfloat(v26))); // 0931c
        if (ex) v28 = asuint(fadd(fmul(asfloat(v33), asfloat(v26)), asfloat(v28))); // 09320
        if (ex) v29 = asuint(fadd(fmul(asfloat(v31), asfloat(v26)), asfloat(v29))); // 09324
        if (ex) v27 = asuint(fadd(fmul(asfloat(v32), asfloat(v26)), asfloat(v27))); // 09328
    }
    live = live || j_0932c; j_0932c = false; // 0932c
    if (live) {
        ex = m16 && !ex; scc = ex; // 0932c
        j_09390 = j_09390 || (!ex); live = !(!ex); // 09330
    }
    if (live) {
        if (ex) v26 = 0xc20u & v26; // 09334
        m10 = ex && (0x5u != v35); // 0933c
        m8 = ex && (0x0u == v26); // 09344
        m0 = m0 && m8; scc = m0; // 0934c
        m0 = m0 && m10; scc = m0; // 09350
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 09354
        if (ex) v26 = asuint(fmul(asfloat(v31), asfloat(v25))); // 09358
        if (ex) v30 = 0x3ba3d70au; // 0935c
        if (ex) v26 = asuint(fadd(fmul(asfloat(v33), asfloat(v23)), asfloat(v26))); // 09364
        if (ex) v30 = asuint(fadd(fmul(0.005f, asfloat(v38)), asfloat(v30))); // 09368
        if (ex) v26 = asuint(fadd(fmul(asfloat(v32), asfloat(v24)), asfloat(v26))); // 09370
        if (ex) v26 = asuint(fmul(asfloat(v26), asfloat(v26))); // 09374
        if (ex) v26 = asuint(saturate(fadd(fmul(fneg(asfloat(v26)), asfloat(v26)), 1.0f))); // 09378
        if (ex) v26 = asuint(fmul(asfloat(v30), asfloat(v26))); // 09380
        if (ex) v28 = asuint(fadd(fmul(asfloat(v33), asfloat(v26)), asfloat(v28))); // 09384
        if (ex) v29 = asuint(fadd(fmul(asfloat(v31), asfloat(v26)), asfloat(v29))); // 09388
        if (ex) v27 = asuint(fadd(fmul(asfloat(v32), asfloat(v26)), asfloat(v27))); // 0938c
    }
    live = live || j_09390; j_09390 = false; // 09390
    if (live) {
        ex = m16; // 09390
        if (ex) v26 = 0x3ecccccdu; // 0939c
        if (ex) v26 = vcc ? v26 : 0x40200000u; // 093a4
        if (ex) v26 = asuint(vmax(asfloat(v9), asfloat(v26))); // 093ac
        if (ex) v30 = asuint(fmul(asfloat(v43), asfloat(v26))); // 093b0
        if (ex) v26 = asuint(sqrt_(asfloat(v42))); // 093b4
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 093bc
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 093c4
        j_093e8 = j_093e8 || (!ex); live = !(!ex); // 093c8
    }
    if (live) {
        if (ex) v31 = 0x3e4ccccdu; // 093cc
        if (ex) v31 = vcc ? v31 : 0x41000000u; // 093d4
        if (ex) v32 = asuint(vmin(asfloat(v31), asfloat(v30))); // 093dc
        if (ex) v31 = s8; // 093e4
    }
    live = live || j_093e8; j_093e8 = false; // 093e8
    if (live) {
        ex = m2 && !ex; scc = ex; // 093e8
        j_0942c = j_0942c || (!ex); live = !(!ex); // 093ec
    }
    if (live) {
        if (ex) v31 = asuint(fadd(fmul(0.65f, asfloat(v40)), 1.0f)); // 093f0
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 09400
        if (ex) v32 = s0; // 09408
        m0 = ex && (asfloat(v40) > asfloat(v38)); // 0940c
        if (ex) v30 = asuint(fadd(fmul(asfloat(v31), asfloat(v30)), -8.0f)); // 09414
        if (ex) v31 = m0 ? v32 : s8; // 0941c
        if (ex) v32 = asuint(fadd(fmul(asfloat(v40), asfloat(v30)), 8.0f)); // 09424
    }
    live = live || j_0942c; j_0942c = false; // 0942c
    if (live) {
        ex = m2; // 0942c
        if (ex) v33 = asuint(fmul(asfloat(s13), asfloat(v25))); // 09430
        if (ex) v25 = asuint(fmul(asfloat(s12), asfloat(v32))); // 09434
        if (ex) v30 = asuint(fmul(asfloat(s13), asfloat(v32))); // 09438
        if (ex) v32 = asuint(fmul(asfloat(s14), asfloat(v32))); // 0943c
        m8 = vcc != true; scc = m8; // 09444
        if (ex) v33 = asuint(fadd(fmul(asfloat(s12), asfloat(v23)), asfloat(v33))); // 09448
        if (ex) v23 = 0xfffffffdu + v35; // 0944c
        if (ex) v33 = asuint(fadd(fmul(asfloat(s14), asfloat(v24)), asfloat(v33))); // 09450
        m0 = ex && (0x1u < v23); // 09454
        if (ex) v24 = 0x3c4ccccdu; // 0945c
        m2 = ex && (-0.0f > asfloat(v33)); // 09464
        m0 = m0 && m8; scc = m0; // 09470
        if (ex) v23 = m2 ? 0x3f800000u : 0x0u; // 09474
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 0947c
        j_094a0 = j_094a0 || (!ex); live = !(!ex); // 09480
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 09490
        if (ex) v24 = s0; // 0949c
    }
    live = live || j_094a0; j_094a0 = false; // 094a0
    if (live) {
        ex = m8; // 094a0
        if (ex) v33 = 0x3f933333u; // 094bc
        if (ex) v40 = asuint(fsub(asfloat(v28), asfloat(v25))); // 094c4
        if (ex) v35 = 0x40c00000u; // 094c8
        if (ex) v30 = asuint(fsub(asfloat(v29), asfloat(v30))); // 094d0
        if (ex) v32 = asuint(fsub(asfloat(v27), asfloat(v32))); // 094d4
        if (ex) v25 = vcc ? v33 : 0x3fa00000u; // 094d8
        if (ex) v45 = m32 ? 0x40000000u : 0x3f800000u; // 094e0
        if (ex) v33 = vcc ? v35 : 0x42000000u; // 094e8
        if (ex) v44 = v31 >> (0x2u & 31u); // 094f0
        if (ex) v46 = v31 >> (0x9u & 31u); // 094f4
        if (ex) v46 = 0x1u & v46; // 094f8
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09500
        { uint2 w = cbv_at(e_1_100, 360u); s34 = view_dword(w, 0u); s35 = view_dword(w, 1u); } // 09508
        { uint2 w = cbv_at(e_1_100, 376u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); } // 09510
        if (ex) v35 = asuint(fmul(asfloat(s9), asfloat(v40))); // 0951c
        if (ex) v42 = asuint(fmul(asfloat(s11), asfloat(v40))); // 09520
        if (ex) v43 = asuint(fmul(asfloat(s8), asfloat(v40))); // 09524
        if (ex) v50 = asuint(fmul(asfloat(s35), asfloat(v28))); // 09528
        if (ex) v28 = asuint(fmul(asfloat(s34), asfloat(v28))); // 0952c
        if (ex) v35 = asuint(fadd(fmul(asfloat(s13), asfloat(v30)), asfloat(v35))); // 09530
        if (ex) v42 = asuint(fadd(fmul(asfloat(s15), asfloat(v30)), asfloat(v42))); // 09534
        if (ex) v43 = asuint(fadd(fmul(asfloat(s12), asfloat(v30)), asfloat(v43))); // 09538
        { uint2 w = cbv_at(e_1_100, 392u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 0953c
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); } // 09544
        if (ex) v35 = asuint(fadd(fmul(asfloat(s17), asfloat(v32)), asfloat(v35))); // 0954c
        if (ex) v42 = asuint(fadd(fmul(asfloat(s19), asfloat(v32)), asfloat(v42))); // 09550
        if (ex) v43 = asuint(fadd(fmul(asfloat(s16), asfloat(v32)), asfloat(v43))); // 09554
        { uint2 w = cbv_at(e_1_100, 408u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 09558
        if (ex) v50 = asuint(fadd(fmul(asfloat(s33), asfloat(v29)), asfloat(v50))); // 09560
        if (ex) v35 = asuint(fadd(asfloat(s21), asfloat(v35))); // 09564
        if (ex) v42 = asuint(fadd(asfloat(s23), asfloat(v42))); // 09568
        if (ex) v28 = asuint(fadd(fmul(asfloat(s32), asfloat(v29)), asfloat(v28))); // 0956c
        if (ex) v47 = asuint(fmul(-0.5f, asfloat(v35))); // 09570
        if (ex) v48 = asuint(rcp_(asfloat(v42))); // 09574
        if (ex) v49 = asuint(fmul(0.5f, asfloat(v42))); // 09578
        if (ex) v47 = asuint(fadd(fmul(0.5f, asfloat(v42)), asfloat(v47))); // 0957c
        if (ex) v35 = asuint(rcp_(asfloat(v33))); // 09580
        if (ex) v33 = asuint(fadd(asfloat(s20), asfloat(v43))); // 09584
        if (ex) v50 = asuint(fadd(fmul(asfloat(s9), asfloat(v27)), asfloat(v50))); // 0958c
        if (ex) v28 = asuint(fadd(fmul(asfloat(s8), asfloat(v27)), asfloat(v28))); // 09590
        if (ex) v49 = asuint(fadd(fmul(0.5f, asfloat(v33)), asfloat(v49))); // 09594
        if (ex) v33 = asuint(fadd(fmul(asfloat(v47), asfloat(v48)), fneg(asfloat(v4)))); // 09598
        if (ex) v29 = asuint(fadd(asfloat(s1), asfloat(v50))); // 095a0
        if (ex) v28 = asuint(fadd(asfloat(s0), asfloat(v28))); // 095a4
        m0 = ex; // 095a8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v49), asfloat(v48)), fneg(asfloat(v10)))); // 095ac
        if (ex) v42 = asuint(fmul(asfloat(v33), asfloat(v35))); // 095b4
        if (ex) v33 = asuint(fmul(asfloat(s10), asfloat(v40))); // 095b8
        if (ex) v27 = asuint(rcp_(asfloat(v29))); // 095bc
        if (ex) v29 = 0x1u & v44; // 095c0
        if (ex) v43 = asuint(fmul(asfloat(v43), asfloat(v35))); // 095c4
        if (ex) v40 = asuint(fmul(asfloat(s13), asfloat(v42))); // 095c8
        if (ex) v33 = asuint(fadd(fmul(asfloat(s14), asfloat(v30)), asfloat(v33))); // 095cc
        vcc = ex && (0x1u == v29); // 095d0
        if (ex) v30 = asuint(fmul(asfloat(s12), asfloat(v43))); // 095d4
        if (ex) v40 = asuint(fmul(asfloat(v40), asfloat(v40))); // 095d8
        if (ex) v33 = asuint(fadd(fmul(asfloat(s18), asfloat(v32)), asfloat(v33))); // 095dc
        if (ex) v32 = asuint(fmul(asfloat(v49), asfloat(v48))); // 095e0
        if (ex) v49 = asuint(fmul(asfloat(v45), asfloat(v42))); // 095e4
        if (ex) v40 = asuint(fadd(fmul(asfloat(v30), asfloat(v30)), asfloat(v40))); // 095e8
        if (ex) v44 = asuint(fadd(asfloat(s22), asfloat(v33))); // 095ec
        if (ex) v33 = asuint(fmul(asfloat(v47), asfloat(v48))); // 095f0
        if (ex) v30 = asuint(sqrt_(asfloat(v40))); // 095f4
        if (ex) v40 = asuint(fmul(asfloat(v28), asfloat(v27))); // 095f8
        if (ex) v28 = vcc ? v39 : v34; // 095fc
        if (ex) v27 = 0x3f800000u; // 09600
        if (ex) v29 = asuint(fadd(fmul(asfloat(v44), asfloat(v48)), fneg(asfloat(v40)))); // 09604
        if (ex) v44 = asuint(fmul(asfloat(v44), asfloat(v48))); // 0960c
        if (ex) v30 = asuint(rcp_(asfloat(v30))); // 09610
        if (ex) v39 = asuint(fmul(asfloat(v29), asfloat(v35))); // 09614
        if (ex) v29 = vcc ? v41 : v26; // 09618
        if (ex) v41 = asuint(fmul(asfloat(v45), asfloat(v43))); // 0961c
        if (ex) v45 = asuint(fmul(asfloat(v45), asfloat(v39))); // 09620
        if (ex) v10 = asuint(fadd(fmul(asfloat(v41), asfloat(v30)), asfloat(v10))); // 09624
        if (ex) v41 = asuint(fadd(fmul(asfloat(v49), asfloat(v30)), asfloat(v4))); // 09628
        if (ex) v40 = asuint(fadd(fmul(asfloat(v45), asfloat(v30)), asfloat(v40))); // 09630
        if (ex) v30 = 0xffffffffu; // 09634
        ex = ex && (0x1u == v46); // 09638
        if (ex) v27 = asuint(fsub(asfloat(v44), asfloat(v40))); // 0963c
        if (ex) v30 = asuint(fsub(asfloat(v40), asfloat(v27))); // 09640
        if (ex) v27 = asuint(vmax(abs(asfloat(v27)), asfloat(v30))); // 09644
        if (ex) v30 = 0x0u; // 0964c
        ex = m0; // 09650
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v10))); // 0965c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v41))); // 09664
        if (ex) v47 = 0x20u & v31; // 0966c
        if (ex) v46 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v40))); // 09670
        m24 = ex; // 09678
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 09680
        s1 = 0xc00000u; // 09688
        s2 = 0x14000000u; // 09690
        s3 = 0x0u; // 09694
        s32 = s0 << (0x5u & 31u); scc = s32 != 0u; // 0969c
        s0 = 0x1b6u; // 096a0
        heap19 = s32; // the heap view at that byte offset // 096a4
        if (ex) { float4 t = heap_tex(heap19).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v44), asfloat(v45)), 0.0f); v44 = asuint(t.x); } // 096b0
        vcc = ex && (0.0f > asfloat(v44)); // 096c0
        if (ex) v45 = 0x7fffffffu & v44; // 096c4
        if (ex) v44 = vcc ? v26 : v29; // 096cc
        ex = ex && (0x0u == v47); // 096d0
        j_0a394 = j_0a394 || (!ex); live = !(!ex); // 096d4
    }
    if (live) {
        m26 = ex; // 096d8
        ex = ex && (0xffffffffu == v30); // 096dc
        j_0973c = j_0973c || (!ex); live = !(!ex); // 096e0
    }
    if (live) {
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v45))); // 096ec
        if (ex) v33 = vcc ? v28 : v34; // 096f0
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v46))); // 096f4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 096fc
        m2 = ex; // 09704
        if (ex) v32 = asuint(fadd(asfloat(s23), asfloat(v32))); // 0970c
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 09710
        if (ex) v33 = asuint(fmul(asfloat(v33), asfloat(v32))); // 09714
        if (ex) v32 = 0x3f800000u; // 09718
        ex = ex && (asfloat(v47) < asfloat(v33)); // 0971c
        m0 = ex && (asfloat(v45) < asfloat(v46)); // 09720
        if (ex) v32 = m0 ? asuint(0.0f) : asuint(-1.0f); // 09728
        if (ex) v32 = asuint(fadd(fmul(asfloat(v44), asfloat(v32)), 1.0f)); // 09730
        ex = m2; // 09738
    }
    live = live || j_0973c; j_0973c = false; // 0973c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0973c
        if (ex) v32 = asuint(fsub(asfloat(v46), asfloat(v45))); // 09740
        if (ex) v33 = asuint(fmul(asfloat(v35), asfloat(v27))); // 09744
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 09748
        if (ex) v32 = asuint(fadd(fmul(asfloat(v35), asfloat(v27)), asfloat(v32))); // 0974c
        m0 = ex && (abs(asfloat(v32)) < asfloat(v33)); // 09750
        if (ex) v32 = m0 ? v44 : 0x3f800000u; // 09758
        ex = m26; // 09760
        heap20 = s32; // the heap view at that byte offset // 09764
        if (ex) v33 = asuint(fadd(asfloat(v43), asfloat(v10))); // 0976c
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 09770
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 09774
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v42))); // 09778
        s0 = 0x1b6u; // 0977c
        s1 = 0xc00000u; // 09780
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v33))); // 09788
        s2 = 0x14000000u; // 09790
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 09794
        s3 = 0x0u; // 0979c
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v40))); // 097a0
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v39))); // 097a4
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 097a8
        if (ex) { float4 t = heap_tex(heap20).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 097b4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 097c0
        m2 = ex; // 097c4
        m0 = ex && (0.0f > asfloat(v42)); // 097cc
        if (ex) v42 = 0x7fffffffu & v42; // 097d4
        if (ex) v35 = m0 ? v26 : v29; // 097dc
        ex = ex && (0xffffffffu == v30); // 097e4
        j_09848 = j_09848 || (!ex); live = !(!ex); // 097e8
    }
    if (live) {
        if (ex) v46 = asuint(fsub(1.0f, asfloat(v42))); // 097f4
        if (ex) v47 = m0 ? v28 : v34; // 097f8
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v39))); // 09800
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09808
        m8 = ex; // 09814
        if (ex) v46 = asuint(fadd(asfloat(s23), asfloat(v46))); // 09818
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 0981c
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v46))); // 09820
        if (ex) v46 = 0x3f800000u; // 09824
        ex = ex && (asfloat(v48) < asfloat(v47)); // 09828
        m0 = ex && (asfloat(v42) < asfloat(v39)); // 0982c
        if (ex) v39 = m0 ? asuint(0.0f) : asuint(-1.0f); // 09834
        if (ex) v46 = asuint(fadd(fmul(asfloat(v35), asfloat(v39)), 1.0f)); // 0983c
        ex = m8; // 09844
    }
    live = live || j_09848; j_09848 = false; // 09848
    if (live) {
        ex = m2 && !ex; scc = ex; // 09848
        if (ex) v39 = asuint(fsub(asfloat(v39), asfloat(v42))); // 0984c
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 09850
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 09854
        if (ex) v39 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v39))); // 09858
        m0 = ex && (abs(asfloat(v39)) < asfloat(v42)); // 0985c
        if (ex) v46 = m0 ? v35 : 0x3f800000u; // 09864
        ex = m2; // 0986c
        heap21 = s32; // the heap view at that byte offset // 09870
        if (ex) v39 = asuint(fadd(asfloat(v44), asfloat(v41))); // 09878
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v44))); // 0987c
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v33))); // 09880
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 09884
        s0 = 0x1b6u; // 09888
        s1 = 0xc00000u; // 0988c
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v39))); // 09894
        s2 = 0x14000000u; // 0989c
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 098a0
        s3 = 0x0u; // 098a8
        if (ex) v40 = asuint(fadd(asfloat(v45), asfloat(v40))); // 098ac
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v45))); // 098b0
        if (ex) { float4 t = heap_tex(heap21).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v41)), 0.0f); v43 = asuint(t.x); } // 098b8
        if (ex) v33 = asuint(fmul(asfloat(v32), asfloat(v46))); // 098c4
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v10))); // 098c8
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v45)), asfloat(v40))); // 098cc
        m2 = ex; // 098d4
        m0 = ex && (0.0f > asfloat(v43)); // 098dc
        if (ex) v32 = 0x7fffffffu & v43; // 098e4
        if (ex) v10 = m0 ? v26 : v29; // 098ec
        ex = ex && (0xffffffffu == v30); // 098f4
        j_09958 = j_09958 || (!ex); live = !(!ex); // 098f8
    }
    if (live) {
        if (ex) v43 = asuint(fsub(1.0f, asfloat(v32))); // 09904
        if (ex) v47 = m0 ? v28 : v34; // 09908
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v41))); // 09910
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09918
        m8 = ex; // 09924
        if (ex) v43 = asuint(fadd(asfloat(s23), asfloat(v43))); // 09928
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v48))); // 0992c
        if (ex) v48 = 0x3f800000u; // 09930
        if (ex) v43 = asuint(fmul(asfloat(v47), asfloat(v43))); // 09934
        ex = ex && (asfloat(v49) < asfloat(v43)); // 09938
        m0 = ex && (asfloat(v32) < asfloat(v41)); // 0993c
        if (ex) v32 = m0 ? asuint(0.0f) : asuint(-1.0f); // 09944
        if (ex) v48 = asuint(fadd(fmul(asfloat(v10), asfloat(v32)), 1.0f)); // 0994c
        ex = m8; // 09954
    }
    live = live || j_09958; j_09958 = false; // 09958
    if (live) {
        ex = m2 && !ex; scc = ex; // 09958
        if (ex) v32 = asuint(fsub(asfloat(v41), asfloat(v32))); // 0995c
        if (ex) v41 = asuint(fmul(asfloat(v46), asfloat(v27))); // 09960
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 09964
        if (ex) v32 = asuint(fadd(fmul(asfloat(v46), asfloat(v27)), asfloat(v32))); // 09968
        m0 = ex && (abs(asfloat(v32)) < asfloat(v41)); // 0996c
        if (ex) v48 = m0 ? v10 : 0x3f800000u; // 09974
        ex = m2; // 0997c
        heap22 = s32; // the heap view at that byte offset // 09980
        if (ex) v47 = asuint(fadd(asfloat(v44), asfloat(v39))); // 09988
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v35))); // 0998c
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v42))); // 09990
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v44))); // 09994
        s0 = 0x1b6u; // 09998
        s1 = 0xc00000u; // 0999c
        s2 = 0x14000000u; // 099a4
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v41))); // 099a8
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v47))); // 099b0
        s3 = 0x0u; // 099b8
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 099bc
        if (ex) { float4 t = heap_tex(heap22).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v32)), 0.0f); v44 = asuint(t.x); } // 099c4
        if (ex) v32 = asuint(fadd(asfloat(v45), asfloat(v40))); // 099d0
        if (ex) v10 = asuint(fmul(asfloat(v33), asfloat(v48))); // 099d4
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v46))); // 099d8
        m2 = ex; // 099dc
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v32))); // 099e0
        m0 = ex && (0.0f > asfloat(v44)); // 099ec
        if (ex) v45 = 0x7fffffffu & v44; // 099f4
        if (ex) v33 = m0 ? v26 : v29; // 099fc
        ex = ex && (0xffffffffu == v30); // 09a04
        j_09a68 = j_09a68 || (!ex); live = !(!ex); // 09a08
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 09a14
        if (ex) v46 = m0 ? v28 : v34; // 09a18
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v35))); // 09a20
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09a28
        m8 = ex; // 09a34
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 09a38
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 09a3c
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 09a40
        if (ex) v44 = 0x3f800000u; // 09a44
        ex = ex && (asfloat(v48) < asfloat(v46)); // 09a48
        m0 = ex && (asfloat(v45) < asfloat(v35)); // 09a4c
        if (ex) v35 = m0 ? asuint(0.0f) : asuint(-1.0f); // 09a54
        if (ex) v44 = asuint(fadd(fmul(asfloat(v33), asfloat(v35)), 1.0f)); // 09a5c
        ex = m8; // 09a64
    }
    live = live || j_09a68; j_09a68 = false; // 09a68
    if (live) {
        ex = m2 && !ex; scc = ex; // 09a68
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v45))); // 09a6c
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 09a70
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 09a74
        if (ex) v35 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v35))); // 09a78
        m0 = ex && (abs(asfloat(v35)) < asfloat(v44)); // 09a7c
        if (ex) v44 = m0 ? v33 : 0x3f800000u; // 09a84
        ex = m2; // 09a8c
        heap23 = s32; // the heap view at that byte offset // 09a90
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v42))); // 09a98
        if (ex) v42 = asuint(fadd(asfloat(v42), asfloat(v47))); // 09a9c
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v43))); // 09aa0
        if (ex) v41 = asuint(fadd(asfloat(v43), asfloat(v41))); // 09aa4
        s3 = 0x0u; // 09aa8
        s2 = 0x14000000u; // 09aac
        if (ex) v45 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v42))); // 09ab0
        s1 = 0xc00000u; // 09ab8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v41))); // 09ac0
        s0 = 0x1b6u; // 09ac8
        if (ex) v31 = 0x10u & v31; // 09acc
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 09ad0
        m26 = ex; // 09ad4
        if (ex) { float4 t = heap_tex(heap23).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v45)), 0.0f); v45 = asuint(t.x); } // 09adc
        m0 = ex && (0x0u == v31); // 09ae8
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v39))); // 09af0
        if (ex) v43 = asuint(fadd(asfloat(v39), asfloat(v32))); // 09af4
        if (ex) v39 = asuint(fmul(asfloat(v10), asfloat(v44))); // 09af8
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v43))); // 09afc
        m2 = ex && (0.0f > asfloat(v45)); // 09b08
        if (ex) v45 = 0x7fffffffu & v45; // 09b10
        m8 = m0 || m2; scc = m8; // 09b18
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 09b1c
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 09b24
        if (ex) v10 = m2 ? v26 : v46; // 09b28
        ex = ex && (0xffffffffu == v30); // 09b30
        j_09b94 = j_09b94 || (!ex); live = !(!ex); // 09b34
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 09b40
        if (ex) v46 = m2 ? v28 : v34; // 09b44
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v32))); // 09b4c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09b54
        m8 = ex; // 09b60
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 09b64
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 09b68
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 09b6c
        if (ex) v44 = 0x3f800000u; // 09b70
        ex = ex && (asfloat(v47) < asfloat(v46)); // 09b74
        m2 = ex && (asfloat(v45) < asfloat(v32)); // 09b78
        if (ex) v32 = m2 ? asuint(0.0f) : asuint(-1.0f); // 09b80
        if (ex) v44 = asuint(fadd(fmul(asfloat(v32), asfloat(v10)), 1.0f)); // 09b88
        ex = m8; // 09b90
    }
    live = live || j_09b94; j_09b94 = false; // 09b94
    if (live) {
        ex = m26 && !ex; scc = ex; // 09b94
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v45))); // 09b98
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 09b9c
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 09ba0
        if (ex) v32 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v32))); // 09ba4
        m2 = ex && (abs(asfloat(v32)) < asfloat(v44)); // 09ba8
        if (ex) v44 = m2 ? v10 : 0x3f800000u; // 09bb0
        ex = m26; // 09bb8
        heap24 = s32; // the heap view at that byte offset // 09bbc
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v35))); // 09bc4
        if (ex) v42 = asuint(fadd(asfloat(v35), asfloat(v42))); // 09bc8
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v33))); // 09bcc
        if (ex) v41 = asuint(fadd(asfloat(v33), asfloat(v41))); // 09bd0
        s19 = 0x0u; // 09bd4
        s18 = 0x14000000u; // 09bd8
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v42))); // 09bdc
        s17 = 0xc00000u; // 09be4
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 09bec
        s16 = 0x1b6u; // 09bf4
        if (ex) v43 = asuint(fadd(asfloat(v31), asfloat(v43))); // 09bf8
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 09bfc
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 09c00
        m26 = ex; // 09c04
        if (ex) { float4 t = heap_tex(heap24).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 09c0c
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v31))); // 09c18
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 09c1c
        m2 = ex && (0.0f > asfloat(v35)); // 09c28
        m8 = m0 || m2; scc = m8; // 09c30
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 09c34
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 09c3c
        if (ex) v45 = 0x7fffffffu & v35; // 09c40
        if (ex) v35 = m2 ? v26 : v46; // 09c48
        ex = ex && (0xffffffffu == v30); // 09c50
        j_09cb4 = j_09cb4 || (!ex); live = !(!ex); // 09c54
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 09c60
        if (ex) v46 = m2 ? v28 : v34; // 09c64
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v31))); // 09c6c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09c74
        m8 = ex; // 09c80
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 09c84
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 09c88
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 09c8c
        if (ex) v44 = 0x3f800000u; // 09c90
        ex = ex && (asfloat(v47) < asfloat(v46)); // 09c94
        m2 = ex && (asfloat(v45) < asfloat(v31)); // 09c98
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 09ca0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v31), asfloat(v35)), 1.0f)); // 09ca8
        ex = m8; // 09cb0
    }
    live = live || j_09cb4; j_09cb4 = false; // 09cb4
    if (live) {
        ex = m26 && !ex; scc = ex; // 09cb4
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v45))); // 09cb8
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 09cbc
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 09cc0
        if (ex) v31 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v31))); // 09cc4
        m2 = ex && (abs(asfloat(v31)) < asfloat(v44)); // 09cc8
        if (ex) v44 = m2 ? v35 : 0x3f800000u; // 09cd0
        ex = m26; // 09cd8
        heap25 = s32; // the heap view at that byte offset // 09cdc
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v32))); // 09ce4
        if (ex) v32 = asuint(fadd(asfloat(v32), asfloat(v42))); // 09ce8
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 09cec
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 09cf0
        s19 = 0x0u; // 09cf4
        s18 = 0x14000000u; // 09cf8
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v32))); // 09cfc
        s17 = 0xc00000u; // 09d04
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v41))); // 09d0c
        s16 = 0x1b6u; // 09d14
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 09d18
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 09d1c
        m26 = ex; // 09d20
        if (ex) { float4 t = heap_tex(heap25).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v45 = asuint(t.x); } // 09d28
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v33))); // 09d34
        if (ex) v42 = asuint(fadd(asfloat(v33), asfloat(v43))); // 09d38
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 09d3c
        m2 = ex && (0.0f > asfloat(v45)); // 09d48
        if (ex) v45 = 0x7fffffffu & v45; // 09d50
        m8 = m0 || m2; scc = m8; // 09d58
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 09d5c
        if (ex) v33 = asuint(fmul(asfloat(v29), asfloat(v46))); // 09d64
        if (ex) v33 = m2 ? v26 : v33; // 09d68
        ex = ex && (0xffffffffu == v30); // 09d70
        j_09dd4 = j_09dd4 || (!ex); live = !(!ex); // 09d74
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 09d80
        if (ex) v46 = m2 ? v28 : v34; // 09d84
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v43))); // 09d8c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09d94
        m8 = ex; // 09da0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 09da4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 09da8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 09dac
        if (ex) v44 = 0x3f800000u; // 09db0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 09db4
        m2 = ex && (asfloat(v45) < asfloat(v43)); // 09db8
        if (ex) v43 = m2 ? asuint(0.0f) : asuint(-1.0f); // 09dc0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v43), asfloat(v33)), 1.0f)); // 09dc8
        ex = m8; // 09dd0
    }
    live = live || j_09dd4; j_09dd4 = false; // 09dd4
    if (live) {
        ex = m26 && !ex; scc = ex; // 09dd4
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v45))); // 09dd8
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 09ddc
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 09de0
        if (ex) v43 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v43))); // 09de4
        m2 = ex && (abs(asfloat(v43)) < asfloat(v44)); // 09de8
        if (ex) v44 = m2 ? v33 : 0x3f800000u; // 09df0
        ex = m26; // 09df8
        heap26 = s32; // the heap view at that byte offset // 09dfc
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v32))); // 09e04
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v35))); // 09e08
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v31))); // 09e0c
        if (ex) v41 = asuint(fadd(asfloat(v31), asfloat(v41))); // 09e10
        s19 = 0x0u; // 09e14
        s18 = 0x14000000u; // 09e18
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 09e1c
        s17 = 0xc00000u; // 09e24
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v41))); // 09e2c
        s16 = 0x1b6u; // 09e34
        if (ex) v42 = asuint(fadd(asfloat(v10), asfloat(v42))); // 09e38
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 09e3c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 09e40
        m26 = ex; // 09e44
        if (ex) { float4 t = heap_tex(heap26).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v35)), 0.0f); v45 = asuint(t.x); } // 09e4c
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 09e58
        m2 = ex && (0.0f > asfloat(v45)); // 09e60
        if (ex) v45 = 0x7fffffffu & v45; // 09e68
        m8 = m0 || m2; scc = m8; // 09e70
        if (ex) v35 = m8 ? 0x3f800000u : 0x0u; // 09e74
        if (ex) v10 = asuint(fmul(asfloat(v29), asfloat(v35))); // 09e7c
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v42))); // 09e80
        if (ex) v10 = m2 ? v26 : v10; // 09e88
        ex = ex && (0xffffffffu == v30); // 09e90
        j_09ef4 = j_09ef4 || (!ex); live = !(!ex); // 09e94
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 09ea0
        if (ex) v46 = m2 ? v28 : v34; // 09ea4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v35))); // 09eac
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09eb4
        m8 = ex; // 09ec0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 09ec4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 09ec8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 09ecc
        if (ex) v44 = 0x3f800000u; // 09ed0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 09ed4
        m2 = ex && (asfloat(v45) < asfloat(v35)); // 09ed8
        if (ex) v35 = m2 ? asuint(0.0f) : asuint(-1.0f); // 09ee0
        if (ex) v44 = asuint(fadd(fmul(asfloat(v35), asfloat(v10)), 1.0f)); // 09ee8
        ex = m8; // 09ef0
    }
    live = live || j_09ef4; j_09ef4 = false; // 09ef4
    if (live) {
        ex = m26 && !ex; scc = ex; // 09ef4
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v45))); // 09ef8
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 09efc
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 09f00
        if (ex) v35 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v35))); // 09f04
        m2 = ex && (abs(asfloat(v35)) < asfloat(v44)); // 09f08
        if (ex) v44 = m2 ? v10 : 0x3f800000u; // 09f10
        ex = m26; // 09f18
        heap27 = s32; // the heap view at that byte offset // 09f1c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v33))); // 09f24
        if (ex) v43 = asuint(fadd(asfloat(v33), asfloat(v43))); // 09f28
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v32))); // 09f2c
        if (ex) v41 = asuint(fadd(asfloat(v32), asfloat(v41))); // 09f30
        s19 = 0x0u; // 09f34
        s18 = 0x14000000u; // 09f38
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 09f3c
        s17 = 0xc00000u; // 09f44
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v41))); // 09f4c
        s16 = 0x1b6u; // 09f54
        if (ex) v42 = asuint(fadd(asfloat(v31), asfloat(v42))); // 09f58
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 09f5c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 09f60
        m26 = ex; // 09f64
        if (ex) { float4 t = heap_tex(heap27).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v33)), 0.0f); v33 = asuint(t.x); } // 09f6c
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v31))); // 09f78
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v42))); // 09f7c
        m2 = ex && (0.0f > asfloat(v33)); // 09f88
        m8 = m0 || m2; scc = m8; // 09f90
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 09f94
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 09f9c
        if (ex) v45 = 0x7fffffffu & v33; // 09fa0
        if (ex) v33 = m2 ? v26 : v46; // 09fa8
        ex = ex && (0xffffffffu == v30); // 09fb0
        j_0a014 = j_0a014 || (!ex); live = !(!ex); // 09fb4
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 09fc0
        if (ex) v46 = m2 ? v28 : v34; // 09fc4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v31))); // 09fcc
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 09fd4
        m8 = ex; // 09fe0
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 09fe4
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 09fe8
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 09fec
        if (ex) v44 = 0x3f800000u; // 09ff0
        ex = ex && (asfloat(v47) < asfloat(v46)); // 09ff4
        m2 = ex && (asfloat(v45) < asfloat(v31)); // 09ff8
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0a000
        if (ex) v44 = asuint(fadd(fmul(asfloat(v31), asfloat(v33)), 1.0f)); // 0a008
        ex = m8; // 0a010
    }
    live = live || j_0a014; j_0a014 = false; // 0a014
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a014
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v45))); // 0a018
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 0a01c
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 0a020
        if (ex) v31 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v31))); // 0a024
        m2 = ex && (abs(asfloat(v31)) < asfloat(v44)); // 0a028
        if (ex) v44 = m2 ? v33 : 0x3f800000u; // 0a030
        ex = m26; // 0a038
        heap28 = s32; // the heap view at that byte offset // 0a03c
        if (ex) v33 = asuint(fmul(asfloat(v25), asfloat(v35))); // 0a044
        if (ex) v43 = asuint(fadd(asfloat(v35), asfloat(v43))); // 0a048
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0a04c
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v41))); // 0a050
        s19 = 0x0u; // 0a054
        s18 = 0x14000000u; // 0a058
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v43))); // 0a05c
        s17 = 0xc00000u; // 0a064
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v41))); // 0a06c
        s16 = 0x1b6u; // 0a074
        if (ex) v42 = asuint(fadd(asfloat(v32), asfloat(v42))); // 0a078
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v40))); // 0a07c
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 0a080
        m26 = ex; // 0a084
        if (ex) { float4 t = heap_tex(heap28).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 0a08c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v32))); // 0a098
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v42))); // 0a09c
        m2 = ex && (0.0f > asfloat(v35)); // 0a0a8
        m8 = m0 || m2; scc = m8; // 0a0b0
        if (ex) v45 = m8 ? 0x3f800000u : 0x0u; // 0a0b4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v45))); // 0a0bc
        if (ex) v45 = 0x7fffffffu & v35; // 0a0c0
        if (ex) v35 = m2 ? v26 : v46; // 0a0c8
        ex = ex && (0xffffffffu == v30); // 0a0d0
        j_0a134 = j_0a134 || (!ex); live = !(!ex); // 0a0d4
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 0a0e0
        if (ex) v46 = m2 ? v28 : v34; // 0a0e4
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v32))); // 0a0ec
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a0f4
        m8 = ex; // 0a100
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 0a104
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0a108
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 0a10c
        if (ex) v44 = 0x3f800000u; // 0a110
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0a114
        m2 = ex && (asfloat(v45) < asfloat(v32)); // 0a118
        if (ex) v32 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0a120
        if (ex) v44 = asuint(fadd(fmul(asfloat(v32), asfloat(v35)), 1.0f)); // 0a128
        ex = m8; // 0a130
    }
    live = live || j_0a134; j_0a134 = false; // 0a134
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a134
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v45))); // 0a138
        if (ex) v44 = asuint(fmul(asfloat(v40), asfloat(v27))); // 0a13c
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0a140
        if (ex) v32 = asuint(fadd(fmul(asfloat(v40), asfloat(v27)), asfloat(v32))); // 0a144
        m2 = ex && (abs(asfloat(v32)) < asfloat(v44)); // 0a148
        if (ex) v44 = m2 ? v35 : 0x3f800000u; // 0a150
        ex = m26; // 0a158
        heap29 = s32; // the heap view at that byte offset // 0a15c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v33))); // 0a164
        if (ex) v43 = asuint(fadd(asfloat(v33), asfloat(v43))); // 0a168
        if (ex) v33 = asuint(fadd(asfloat(v31), asfloat(v41))); // 0a16c
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v31))); // 0a170
        s19 = 0x0u; // 0a174
        s18 = 0x14000000u; // 0a178
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v43))); // 0a17c
        s17 = 0xc00000u; // 0a184
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v33))); // 0a18c
        s16 = 0x1b6u; // 0a194
        if (ex) v39 = asuint(fmul(asfloat(v39), asfloat(v44))); // 0a198
        m26 = ex; // 0a19c
        if (ex) { float4 t = heap_tex(heap29).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v41)), 0.0f); v45 = asuint(t.x); } // 0a1a4
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0a1b0
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v42))); // 0a1b4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v40))); // 0a1b8
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v41))); // 0a1bc
        m2 = ex && (0.0f > asfloat(v45)); // 0a1c8
        if (ex) v45 = 0x7fffffffu & v45; // 0a1d0
        m8 = m0 || m2; scc = m8; // 0a1d8
        if (ex) v46 = m8 ? 0x3f800000u : 0x0u; // 0a1dc
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 0a1e4
        if (ex) v44 = m2 ? v26 : v46; // 0a1e8
        ex = ex && (0xffffffffu == v30); // 0a1f0
        j_0a254 = j_0a254 || (!ex); live = !(!ex); // 0a1f4
    }
    if (live) {
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v45))); // 0a200
        if (ex) v46 = m2 ? v28 : v34; // 0a204
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v42))); // 0a20c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a214
        m8 = ex; // 0a220
        if (ex) v40 = asuint(fadd(asfloat(s23), asfloat(v40))); // 0a224
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0a228
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v40))); // 0a22c
        if (ex) v40 = 0x3f800000u; // 0a230
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0a234
        m2 = ex && (asfloat(v45) < asfloat(v42)); // 0a238
        if (ex) v40 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0a240
        if (ex) v40 = asuint(fadd(fmul(asfloat(v40), asfloat(v44)), 1.0f)); // 0a248
        ex = m8; // 0a250
    }
    live = live || j_0a254; j_0a254 = false; // 0a254
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a254
        if (ex) v40 = asuint(fsub(asfloat(v42), asfloat(v45))); // 0a258
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 0a25c
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 0a260
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 0a264
        m2 = ex && (abs(asfloat(v40)) < asfloat(v42)); // 0a268
        if (ex) v40 = m2 ? v44 : 0x3f800000u; // 0a270
        ex = m26; // 0a278
        heap30 = s32; // the heap view at that byte offset // 0a27c
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v35))); // 0a284
        if (ex) v35 = asuint(fadd(asfloat(v35), asfloat(v43))); // 0a288
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v32))); // 0a28c
        if (ex) v32 = asuint(fadd(asfloat(v32), asfloat(v33))); // 0a290
        s19 = 0x0u; // 0a294
        s18 = 0x14000000u; // 0a298
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 0a29c
        s17 = 0xc00000u; // 0a2a0
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v32))); // 0a2a8
        s16 = 0x1b6u; // 0a2ac
        m26 = ex; // 0a2b0
        if (ex) { float4 t = heap_tex(heap30).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v35)), 0.0f); v32 = asuint(t.x); } // 0a2b8
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v31))); // 0a2c4
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v41))); // 0a2c8
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v31))); // 0a2cc
        m2 = ex && (0.0f > asfloat(v32)); // 0a2d4
        if (ex) v32 = 0x7fffffffu & v32; // 0a2dc
        m0 = m0 || m2; scc = m0; // 0a2e4
        if (ex) v33 = m0 ? 0x3f800000u : 0x0u; // 0a2e8
        if (ex) v33 = asuint(fmul(asfloat(v29), asfloat(v33))); // 0a2f0
        if (ex) v29 = asuint(fmul(asfloat(v39), asfloat(v40))); // 0a2f4
        if (ex) v26 = m2 ? v26 : v33; // 0a2f8
        ex = ex && (0xffffffffu == v30); // 0a300
        j_0a364 = j_0a364 || (!ex); live = !(!ex); // 0a304
    }
    if (live) {
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v32))); // 0a310
        if (ex) v28 = m2 ? v28 : v34; // 0a314
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v31))); // 0a31c
        m2 = ex; // 0a320
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a328
        if (ex) v10 = asuint(fadd(asfloat(s23), asfloat(v10))); // 0a334
        if (ex) v30 = asuint(fadd(asfloat(s23), asfloat(v30))); // 0a338
        if (ex) v28 = asuint(fmul(asfloat(v28), asfloat(v10))); // 0a33c
        if (ex) v10 = 0x3f800000u; // 0a340
        ex = ex && (asfloat(v30) < asfloat(v28)); // 0a344
        m0 = ex && (asfloat(v32) < asfloat(v31)); // 0a348
        if (ex) v10 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0a350
        if (ex) v10 = asuint(fadd(fmul(asfloat(v10), asfloat(v26)), 1.0f)); // 0a358
        ex = m2; // 0a360
    }
    live = live || j_0a364; j_0a364 = false; // 0a364
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a364
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0a368
        if (ex) v25 = asuint(fsub(asfloat(v31), asfloat(v32))); // 0a36c
        if (ex) v28 = asuint(fmul(asfloat(v10), asfloat(v27))); // 0a370
        if (ex) v25 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v25))); // 0a374
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v26))); // 0a378
        m0 = ex && (abs(asfloat(v25)) < asfloat(v28)); // 0a37c
        if (ex) v10 = m0 ? v10 : 0x3f800000u; // 0a384
        ex = m26; // 0a38c
        if (ex) v32 = asuint(fmul(asfloat(v29), asfloat(v10))); // 0a390
    }
    live = live || j_0a394; j_0a394 = false; // 0a394
    if (live) {
        ex = m24 && !ex; scc = ex; // 0a394
        j_0ac04 = j_0ac04 || (!ex); live = !(!ex); // 0a398
    }
    if (live) {
        m26 = ex; // 0a39c
        ex = ex && (0xffffffffu == v30); // 0a3a0
        j_0a3fc = j_0a3fc || (!ex); live = !(!ex); // 0a3a4
    }
    if (live) {
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v45))); // 0a3b0
        if (ex) v47 = vcc ? v28 : v34; // 0a3b4
        if (ex) v48 = asuint(fsub(1.0f, asfloat(v46))); // 0a3b8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a3c0
        m0 = ex; // 0a3c8
        if (ex) v31 = asuint(fadd(asfloat(s23), asfloat(v31))); // 0a3d0
        if (ex) v48 = asuint(fadd(asfloat(s23), asfloat(v48))); // 0a3d4
        if (ex) v47 = asuint(fmul(asfloat(v47), asfloat(v31))); // 0a3d8
        if (ex) v31 = 0x3f800000u; // 0a3dc
        ex = ex && (asfloat(v48) < asfloat(v47)); // 0a3e0
        vcc = ex && (asfloat(v45) < asfloat(v46)); // 0a3e4
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0a3e8
        if (ex) v31 = asuint(fadd(fmul(asfloat(v44), asfloat(v31)), 1.0f)); // 0a3f0
        ex = m0; // 0a3f8
    }
    live = live || j_0a3fc; j_0a3fc = false; // 0a3fc
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a3fc
        if (ex) v31 = asuint(fsub(asfloat(v46), asfloat(v45))); // 0a400
        if (ex) v45 = asuint(fmul(asfloat(v35), asfloat(v27))); // 0a404
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 0a408
        if (ex) v31 = asuint(fadd(fmul(asfloat(v35), asfloat(v27)), asfloat(v31))); // 0a40c
        vcc = ex && (abs(asfloat(v31)) < asfloat(v45)); // 0a410
        if (ex) v31 = vcc ? v44 : 0x3f800000u; // 0a418
        ex = m26; // 0a41c
        heap31 = s32; // the heap view at that byte offset // 0a420
        if (ex) v44 = asuint(fadd(asfloat(v43), asfloat(v10))); // 0a428
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0a42c
        if (ex) v41 = asuint(fadd(asfloat(v42), asfloat(v41))); // 0a430
        if (ex) v46 = asuint(fmul(asfloat(v25), asfloat(v42))); // 0a434
        s0 = 0x1b6u; // 0a438
        s1 = 0xc00000u; // 0a43c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v44))); // 0a444
        s2 = 0x14000000u; // 0a44c
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v46)), asfloat(v41))); // 0a450
        s3 = 0x0u; // 0a458
        if (ex) v45 = asuint(fadd(asfloat(v39), asfloat(v40))); // 0a45c
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 0a460
        m26 = ex; // 0a464
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v45))); // 0a468
        if (ex) { float4 t = heap_tex(heap31).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v42)), 0.0f); v42 = asuint(t.x); } // 0a474
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 0a480
        vcc = ex && (0.0f > asfloat(v42)); // 0a488
        if (ex) v42 = 0x7fffffffu & v42; // 0a48c
        if (ex) v35 = vcc ? v26 : v29; // 0a494
        ex = ex && (0xffffffffu == v30); // 0a498
        j_0a4f4 = j_0a4f4 || (!ex); live = !(!ex); // 0a49c
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v42))); // 0a4a8
        if (ex) v48 = vcc ? v28 : v34; // 0a4ac
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v40))); // 0a4b0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a4b8
        m0 = ex; // 0a4c0
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0a4c8
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 0a4cc
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 0a4d0
        if (ex) v47 = 0x3f800000u; // 0a4d4
        ex = ex && (asfloat(v49) < asfloat(v48)); // 0a4d8
        vcc = ex && (asfloat(v42) < asfloat(v40)); // 0a4dc
        if (ex) v40 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0a4e0
        if (ex) v47 = asuint(fadd(fmul(asfloat(v35), asfloat(v40)), 1.0f)); // 0a4e8
        ex = m0; // 0a4f0
    }
    live = live || j_0a4f4; j_0a4f4 = false; // 0a4f4
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a4f4
        if (ex) v40 = asuint(fsub(asfloat(v40), asfloat(v42))); // 0a4f8
        if (ex) v42 = asuint(fmul(asfloat(v10), asfloat(v27))); // 0a4fc
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0a500
        if (ex) v40 = asuint(fadd(fmul(asfloat(v10), asfloat(v27)), asfloat(v40))); // 0a504
        vcc = ex && (abs(asfloat(v40)) < asfloat(v42)); // 0a508
        if (ex) v47 = vcc ? v35 : 0x3f800000u; // 0a510
        ex = m26; // 0a514
        heap32 = s32; // the heap view at that byte offset // 0a518
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v44))); // 0a520
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0a524
        if (ex) v40 = asuint(fadd(asfloat(v46), asfloat(v41))); // 0a528
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v46))); // 0a52c
        s0 = 0x1b6u; // 0a530
        s1 = 0xc00000u; // 0a534
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 0a53c
        s2 = 0x14000000u; // 0a544
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 0a548
        s3 = 0x0u; // 0a550
        m26 = ex; // 0a554
        if (ex) { float4 t = heap_tex(heap32).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v44)), 0.0f); v46 = asuint(t.x); } // 0a55c
        if (ex) v41 = asuint(fadd(asfloat(v39), asfloat(v45))); // 0a568
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v39))); // 0a56c
        if (ex) v39 = asuint(fmul(asfloat(v31), asfloat(v47))); // 0a570
        if (ex) v45 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0a574
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 0a578
        vcc = ex && (0.0f > asfloat(v46)); // 0a584
        if (ex) v46 = 0x7fffffffu & v46; // 0a588
        if (ex) v10 = vcc ? v26 : v29; // 0a590
        ex = ex && (0xffffffffu == v30); // 0a594
        j_0a5f0 = j_0a5f0 || (!ex); live = !(!ex); // 0a598
    }
    if (live) {
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v46))); // 0a5a4
        if (ex) v48 = vcc ? v28 : v34; // 0a5a8
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v31))); // 0a5ac
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a5b4
        m0 = ex; // 0a5bc
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0a5c4
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 0a5c8
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v47))); // 0a5cc
        if (ex) v47 = 0x3f800000u; // 0a5d0
        ex = ex && (asfloat(v49) < asfloat(v48)); // 0a5d4
        vcc = ex && (asfloat(v46) < asfloat(v31)); // 0a5d8
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0a5dc
        if (ex) v47 = asuint(fadd(fmul(asfloat(v10), asfloat(v31)), 1.0f)); // 0a5e4
        ex = m0; // 0a5ec
    }
    live = live || j_0a5f0; j_0a5f0 = false; // 0a5f0
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a5f0
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v46))); // 0a5f4
        if (ex) v46 = asuint(fmul(asfloat(v45), asfloat(v27))); // 0a5f8
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 0a5fc
        if (ex) v31 = asuint(fadd(fmul(asfloat(v45), asfloat(v27)), asfloat(v31))); // 0a600
        vcc = ex && (abs(asfloat(v31)) < asfloat(v46)); // 0a604
        if (ex) v47 = vcc ? v10 : 0x3f800000u; // 0a60c
        ex = m26; // 0a610
        heap33 = s32; // the heap view at that byte offset // 0a614
        if (ex) v46 = asuint(fadd(asfloat(v42), asfloat(v35))); // 0a61c
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v42))); // 0a620
        if (ex) v40 = asuint(fadd(asfloat(v43), asfloat(v40))); // 0a624
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0a628
        s0 = 0x1b6u; // 0a62c
        s1 = 0xc00000u; // 0a630
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v46))); // 0a638
        s2 = 0x14000000u; // 0a640
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v40))); // 0a644
        s3 = 0x0u; // 0a64c
        if (ex) v43 = asuint(fmul(asfloat(v39), asfloat(v47))); // 0a650
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v45))); // 0a654
        m26 = ex; // 0a658
        if (ex) { float4 t = heap_tex(heap33).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v42)), 0.0f); v48 = asuint(t.x); } // 0a660
        if (ex) v42 = asuint(fadd(asfloat(v44), asfloat(v41))); // 0a66c
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v44))); // 0a670
        if (ex) v44 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v42))); // 0a674
        vcc = ex && (0.0f > asfloat(v48)); // 0a680
        if (ex) v47 = 0x7fffffffu & v48; // 0a684
        if (ex) v41 = vcc ? v26 : v29; // 0a68c
        ex = ex && (0xffffffffu == v30); // 0a690
        j_0a6ec = j_0a6ec || (!ex); live = !(!ex); // 0a694
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v47))); // 0a6a0
        if (ex) v48 = vcc ? v28 : v34; // 0a6a4
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v44))); // 0a6a8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a6b0
        m0 = ex; // 0a6b8
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 0a6c0
        if (ex) v49 = asuint(fadd(asfloat(s23), asfloat(v49))); // 0a6c4
        if (ex) v48 = asuint(fmul(asfloat(v48), asfloat(v45))); // 0a6c8
        if (ex) v45 = 0x3f800000u; // 0a6cc
        ex = ex && (asfloat(v49) < asfloat(v48)); // 0a6d0
        vcc = ex && (asfloat(v47) < asfloat(v44)); // 0a6d4
        if (ex) v44 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0a6d8
        if (ex) v45 = asuint(fadd(fmul(asfloat(v41), asfloat(v44)), 1.0f)); // 0a6e0
        ex = m0; // 0a6e8
    }
    live = live || j_0a6ec; j_0a6ec = false; // 0a6ec
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a6ec
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(v47))); // 0a6f0
        if (ex) v45 = asuint(fmul(asfloat(v39), asfloat(v27))); // 0a6f4
        if (ex) v41 = asuint(fsub(1.0f, asfloat(v41))); // 0a6f8
        if (ex) v44 = asuint(fadd(fmul(asfloat(v39), asfloat(v27)), asfloat(v44))); // 0a6fc
        vcc = ex && (abs(asfloat(v44)) < asfloat(v45)); // 0a700
        if (ex) v45 = vcc ? v41 : 0x3f800000u; // 0a708
        ex = m26; // 0a70c
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v46))); // 0a718
        if (ex) v40 = asuint(fadd(asfloat(v31), asfloat(v40))); // 0a71c
        s0 = 0x1b6u; // 0a720
        s1 = 0xc00000u; // 0a724
        s2 = 0x14000000u; // 0a72c
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v41))); // 0a730
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v40))); // 0a734
        s3 = 0x0u; // 0a738
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v32)), asfloat(v41))); // 0a73c
        if (ex) v33 = asuint(fadd(fmul(asfloat(v38), asfloat(v33)), asfloat(v40))); // 0a744
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v33)), 0.0f); v32 = asuint(t.x); } // 0a750
        vcc = ex && (0.0f > asfloat(v32)); // 0a760
        if (ex) v32 = asuint(fmul(asfloat(v43), asfloat(v45))); // 0a764
    }
    // ---- exchange count 5: s_bcnt1 of vcc at 0a768. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[5u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_5 = xcount[5u * 2u + (gi >> 6u)];
    if (live) {
        s0 = xc_5; scc = s0 != 0u; // s_bcnt1 over the console wave: exchange count 5 // 0a768
        j_0ac04 = j_0ac04 || (!scc); live = !(!scc); // 0a76c
    }
    if (live) {
        if (ex) v33 = asuint(fadd(asfloat(v35), asfloat(v42))); // 0a770
        s33 = 0x4u; // 0a774
    }
    [loop] for (;;) { // the loop 0a778-0ac00 (back edge at 0ac00)
    bool again_0a778 = false;
    live = live || j_0a778; j_0a778 = false; // 0a778
    if (live) {
        heap34 = s32; // the heap view at that byte offset // 0a778
        if (ex) v44 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0a780
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v31))); // 0a784
        s0 = 0x1b6u; // 0a788
        s1 = 0xc00000u; // 0a78c
        s2 = 0x14000000u; // 0a794
        if (ex) v10 = asuint(fadd(fmul(asfloat(v38), asfloat(v44)), asfloat(v41))); // 0a798
        if (ex) v31 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v40))); // 0a7a0
        s3 = 0x0u; // 0a7a8
        m26 = ex; // 0a7ac
        if (ex) { float4 t = heap_tex(heap34).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v10), asfloat(v31)), 0.0f); v31 = asuint(t.x); } // 0a7b4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v35))); // 0a7c0
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v33))); // 0a7c4
        vcc = ex && (0.0f > asfloat(v31)); // 0a7d0
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 0a7d4
        if (ex) v45 = asuint(fmul(asfloat(v29), asfloat(v42))); // 0a7dc
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v39))); // 0a7e0
        if (ex) v39 = 0x7fffffffu & v31; // 0a7e4
        if (ex) v31 = vcc ? v26 : v45; // 0a7ec
        ex = ex && (0xffffffffu == v30); // 0a7f0
        j_0a858 = j_0a858 || (!ex); live = !(!ex); // 0a7f4
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v39))); // 0a800
        if (ex) v46 = vcc ? v28 : v34; // 0a804
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v35))); // 0a808
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a810
        m0 = ex; // 0a818
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 0a820
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0a824
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 0a828
        if (ex) v45 = 0x3f800000u; // 0a82c
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0a830
        vcc = ex && (asfloat(v39) < asfloat(v35)); // 0a838
        if (ex) v35 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0a83c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v35), asfloat(v31)), 1.0f)); // 0a844
        ex = m0; // 0a850
    }
    live = live || j_0a858; j_0a858 = false; // 0a858
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a858
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v39))); // 0a860
        if (ex) v39 = asuint(fmul(asfloat(v27), asfloat(v42))); // 0a864
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 0a868
        if (ex) v35 = asuint(fadd(fmul(asfloat(v27), asfloat(v42)), asfloat(v35))); // 0a86c
        vcc = ex && (abs(asfloat(v35)) < asfloat(v39)); // 0a870
        if (ex) v45 = vcc ? v31 : 0x3f800000u; // 0a878
        ex = m26; // 0a880
        heap35 = s32; // the heap view at that byte offset // 0a884
        if (ex) v31 = asuint(fadd(asfloat(v44), asfloat(v41))); // 0a88c
        if (ex) v35 = asuint(fadd(asfloat(v43), asfloat(v40))); // 0a890
        if (ex) v40 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0a894
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v44))); // 0a898
        s0 = 0x1b6u; // 0a89c
        s1 = 0xc00000u; // 0a8a0
        s2 = 0x14000000u; // 0a8a8
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v40)), asfloat(v35))); // 0a8ac
        if (ex) v39 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v31))); // 0a8b4
        s3 = 0x0u; // 0a8bc
        if (ex) v33 = asuint(fadd(asfloat(v10), asfloat(v33))); // 0a8c0
        m26 = ex; // 0a8c4
        if (ex) { float4 t = heap_tex(heap35).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v39), asfloat(v43)), 0.0f); v44 = asuint(t.x); } // 0a8cc
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v10))); // 0a8d8
        if (ex) v10 = asuint(fmul(asfloat(v32), asfloat(v45))); // 0a8dc
        if (ex) v32 = asuint(fmul(asfloat(v25), asfloat(v42))); // 0a8e0
        vcc = ex && (0.0f > asfloat(v44)); // 0a8e8
        if (ex) v45 = 0x7fffffffu & v44; // 0a8ec
        if (ex) v43 = vcc ? 0x3f800000u : 0x0u; // 0a8f4
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v43))); // 0a8fc
        if (ex) v43 = asuint(fadd(fmul(asfloat(v38), asfloat(v39)), asfloat(v33))); // 0a900
        if (ex) v42 = vcc ? v26 : v46; // 0a908
        ex = ex && (0xffffffffu == v30); // 0a90c
        j_0a978 = j_0a978 || (!ex); live = !(!ex); // 0a910
    }
    if (live) {
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v45))); // 0a920
        if (ex) v46 = vcc ? v28 : v34; // 0a924
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v43))); // 0a928
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0a930
        m0 = ex; // 0a938
        if (ex) v44 = asuint(fadd(asfloat(s23), asfloat(v44))); // 0a940
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0a944
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v44))); // 0a948
        if (ex) v44 = 0x3f800000u; // 0a94c
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0a950
        vcc = ex && (asfloat(v45) < asfloat(v43)); // 0a958
        if (ex) v43 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0a95c
        if (ex) v44 = asuint(fadd(fmul(asfloat(v43), asfloat(v42)), 1.0f)); // 0a964
        ex = m0; // 0a970
    }
    live = live || j_0a978; j_0a978 = false; // 0a978
    if (live) {
        ex = m26 && !ex; scc = ex; // 0a978
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v45))); // 0a980
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v32))); // 0a984
        if (ex) v42 = asuint(fsub(1.0f, asfloat(v42))); // 0a988
        if (ex) v43 = asuint(fadd(fmul(asfloat(v27), asfloat(v32)), asfloat(v43))); // 0a98c
        vcc = ex && (abs(asfloat(v43)) < asfloat(v44)); // 0a990
        if (ex) v44 = vcc ? v42 : 0x3f800000u; // 0a998
        ex = m26; // 0a9a0
        heap36 = s32; // the heap view at that byte offset // 0a9a4
        if (ex) v31 = asuint(fadd(asfloat(v41), asfloat(v31))); // 0a9ac
        if (ex) v35 = asuint(fadd(asfloat(v40), asfloat(v35))); // 0a9b0
        if (ex) v43 = asuint(fmul(asfloat(v25), asfloat(v41))); // 0a9b4
        if (ex) v42 = asuint(fmul(asfloat(v25), asfloat(v40))); // 0a9b8
        s0 = 0x1b6u; // 0a9bc
        s1 = 0xc00000u; // 0a9c0
        s2 = 0x14000000u; // 0a9c8
        if (ex) v40 = asuint(fadd(fmul(asfloat(v38), asfloat(v43)), asfloat(v31))); // 0a9cc
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v42)), asfloat(v35))); // 0a9d4
        s3 = 0x0u; // 0a9dc
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 0a9e0
        m26 = ex; // 0a9e4
        if (ex) { float4 t = heap_tex(heap36).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v40), asfloat(v41)), 0.0f); v45 = asuint(t.x); } // 0a9ec
        if (ex) v40 = asuint(fadd(asfloat(v39), asfloat(v33))); // 0a9f8
        if (ex) v41 = asuint(fmul(asfloat(v25), asfloat(v39))); // 0a9fc
        if (ex) v33 = asuint(fmul(asfloat(v10), asfloat(v44))); // 0aa00
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v32))); // 0aa04
        if (ex) v32 = asuint(fadd(fmul(asfloat(v38), asfloat(v41)), asfloat(v40))); // 0aa08
        vcc = ex && (0.0f > asfloat(v45)); // 0aa14
        if (ex) v44 = 0x7fffffffu & v45; // 0aa18
        if (ex) v46 = vcc ? 0x3f800000u : 0x0u; // 0aa20
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v46))); // 0aa28
        if (ex) v10 = vcc ? v26 : v46; // 0aa2c
        ex = ex && (0xffffffffu == v30); // 0aa30
        j_0aa98 = j_0aa98 || (!ex); live = !(!ex); // 0aa34
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v44))); // 0aa40
        if (ex) v46 = vcc ? v28 : v34; // 0aa44
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v32))); // 0aa48
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0aa50
        m0 = ex; // 0aa58
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 0aa60
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0aa64
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 0aa68
        if (ex) v45 = 0x3f800000u; // 0aa6c
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0aa70
        vcc = ex && (asfloat(v44) < asfloat(v32)); // 0aa78
        if (ex) v32 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0aa7c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v32), asfloat(v10)), 1.0f)); // 0aa84
        ex = m0; // 0aa90
    }
    live = live || j_0aa98; j_0aa98 = false; // 0aa98
    if (live) {
        ex = m26 && !ex; scc = ex; // 0aa98
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v44))); // 0aaa0
        if (ex) v44 = asuint(fmul(asfloat(v27), asfloat(v39))); // 0aaa4
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v10))); // 0aaa8
        if (ex) v32 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v32))); // 0aaac
        vcc = ex && (abs(asfloat(v32)) < asfloat(v44)); // 0aab0
        if (ex) v45 = vcc ? v10 : 0x3f800000u; // 0aab8
        ex = m26; // 0aac0
        heap37 = s32; // the heap view at that byte offset // 0aac4
        if (ex) v32 = asuint(fadd(asfloat(v43), asfloat(v31))); // 0aacc
        if (ex) v44 = asuint(fadd(asfloat(v42), asfloat(v35))); // 0aad0
        if (ex) v31 = asuint(fmul(asfloat(v25), asfloat(v42))); // 0aad4
        if (ex) v10 = asuint(fmul(asfloat(v25), asfloat(v43))); // 0aad8
        s0 = 0x1b6u; // 0aadc
        s1 = 0xc00000u; // 0aae0
        s2 = 0x14000000u; // 0aae8
        if (ex) v42 = asuint(fadd(fmul(asfloat(v38), asfloat(v31)), asfloat(v44))); // 0aaec
        if (ex) v35 = asuint(fadd(fmul(asfloat(v38), asfloat(v10)), asfloat(v32))); // 0aaf4
        s3 = 0x0u; // 0aafc
        if (ex) v40 = asuint(fadd(asfloat(v41), asfloat(v40))); // 0ab00
        if (ex) v39 = asuint(fmul(asfloat(v25), asfloat(v39))); // 0ab04
        { int a = int(s33), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 0ab08
        m26 = ex; // 0ab0c
        if (ex) { float4 t = heap_tex(heap37).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v42)), 0.0f); v43 = asuint(t.x); } // 0ab14
        if (ex) v35 = asuint(fmul(asfloat(v25), asfloat(v41))); // 0ab20
        if (ex) v41 = asuint(fadd(fmul(asfloat(v38), asfloat(v35)), asfloat(v40))); // 0ab24
        vcc = ex && (0.0f > asfloat(v43)); // 0ab30
        if (ex) v43 = 0x7fffffffu & v43; // 0ab34
        if (ex) v42 = vcc ? 0x3f800000u : 0x0u; // 0ab3c
        if (ex) v46 = asuint(fmul(asfloat(v29), asfloat(v42))); // 0ab44
        if (ex) v42 = asuint(fmul(asfloat(v33), asfloat(v45))); // 0ab48
        if (ex) v33 = vcc ? v26 : v46; // 0ab4c
        ex = ex && (0xffffffffu == v30); // 0ab50
        j_0abb8 = j_0abb8 || (!ex); live = !(!ex); // 0ab54
    }
    if (live) {
        if (ex) v45 = asuint(fsub(1.0f, asfloat(v43))); // 0ab60
        if (ex) v46 = vcc ? v28 : v34; // 0ab64
        if (ex) v47 = asuint(fsub(1.0f, asfloat(v41))); // 0ab68
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0ab70
        m0 = ex; // 0ab78
        if (ex) v45 = asuint(fadd(asfloat(s23), asfloat(v45))); // 0ab80
        if (ex) v47 = asuint(fadd(asfloat(s23), asfloat(v47))); // 0ab84
        if (ex) v46 = asuint(fmul(asfloat(v46), asfloat(v45))); // 0ab88
        if (ex) v45 = 0x3f800000u; // 0ab8c
        ex = ex && (asfloat(v47) < asfloat(v46)); // 0ab90
        vcc = ex && (asfloat(v43) < asfloat(v41)); // 0ab98
        if (ex) v41 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0ab9c
        if (ex) v45 = asuint(fadd(fmul(asfloat(v41), asfloat(v33)), 1.0f)); // 0aba4
        ex = m0; // 0abb0
    }
    live = live || j_0abb8; j_0abb8 = false; // 0abb8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0abb8
        if (ex) v41 = asuint(fsub(asfloat(v41), asfloat(v43))); // 0abc0
        if (ex) v43 = asuint(fmul(asfloat(v27), asfloat(v39))); // 0abc4
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 0abc8
        if (ex) v41 = asuint(fadd(fmul(asfloat(v27), asfloat(v39)), asfloat(v41))); // 0abcc
        vcc = ex && (abs(asfloat(v41)) < asfloat(v43)); // 0abd0
        if (ex) v45 = vcc ? v33 : 0x3f800000u; // 0abd8
        ex = m26; // 0abe0
        { int a = int(s33), b = int(0x1u); int r = a + b; s0 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 0abe4
        if (ex) v33 = asuint(fadd(asfloat(v35), asfloat(v40))); // 0abe8
        if (ex) v41 = asuint(fadd(asfloat(v10), asfloat(v32))); // 0abec
        if (ex) v40 = asuint(fadd(asfloat(v31), asfloat(v44))); // 0abf0
        if (ex) v32 = asuint(fmul(asfloat(v42), asfloat(v45))); // 0abf4
        { int a = int(s0), b = int(0x1u); int r = a + b; s33 = uint(r); scc = ((a >= 0) == (b >= 0)) && ((r >= 0) != (a >= 0)); } // 0abf8
        scc = s33 == 0xcu; // 0abfc
        again_0a778 = !scc; // 0ac00
    }
    if (!again_0a778) break;
    } // the loop 0a778
    live = live || j_0ac04; j_0ac04 = false; // 0ac04
    if (live) {
        ex = m24; // 0ac04
        if (ex) v10 = asuint(fadd(-1.0f, asfloat(v32))); // 0ac08
        if (ex) v9 = asuint(saturate(fmul(asfloat(v9), asfloat(v24)))); // 0ac0c
        if (ex) v10 = asuint(fadd(fmul(asfloat(v23), asfloat(v10)), 1.0f)); // 0ac14
        if (ex) v23 = asuint(fsub(asfloat(v32), asfloat(v10))); // 0ac1c
        if (ex) v10 = asuint(saturate(fadd(fmul(asfloat(v9), asfloat(v23)), asfloat(v10)))); // 0ac20
        if (ex) v11 = asuint(fmul(asfloat(v11), asfloat(v10))); // 0ac28
        if (ex) v22 = asuint(fmul(asfloat(v22), asfloat(v10))); // 0ac2c
    }
    live = live || j_0ac30; j_0ac30 = false; // 0ac30
    if (live) {
        ex = m28; // 0ac30
        if (ex) v9 = asuint(fsub(1.0f, asfloat(v11))); // 0ac3c
        if (ex) v10 = asuint(fsub(1.0f, asfloat(v22))); // 0ac40
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v8))); // 0ac44
        if (ex) v24 = asuint(fsub(1.0f, asfloat(v37))); // 0ac48
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v36))); // 0ac4c
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 0ac54
        if (ex) v11 = asuint(fmad(asfloat(s0), asfloat(v9), asfloat(v11))); // 0ac60
        if (ex) v22 = asuint(fadd(fmul(asfloat(s0), asfloat(v10)), asfloat(v22))); // 0ac64
        if (ex) v8 = asuint(fmad(asfloat(s0), asfloat(v23), asfloat(v8))); // 0ac68
        if (ex) v37 = asuint(fmad(asfloat(s0), asfloat(v24), asfloat(v37))); // 0ac6c
        if (ex) v36 = asuint(fmad(asfloat(s0), asfloat(v25), asfloat(v36))); // 0ac70
    }
    live = live || j_0ac74; j_0ac74 = false; // 0ac74
    if (live) {
        ex = m62; // 0ac74
        if (ex) v9 = v37; // 0ac78
        if (ex) v10 = v36; // 0ac7c
    }
    live = live || j_0ac80; j_0ac80 = false; // 0ac80
    if (live) {
        ex = m60; // 0ac80
        if (ex) v20 = (v20 ^ 0x1u) + s86; // 0ac8c
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v1, v0), 0)); v23 = asuint(t.x); } // 0aca0
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v20, v0), 0)); v24 = asuint(t.x); } // 0acac
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s0 = view_dword(w, 0u); } // 0acb8
        if (ex) v23 = asuint(fsub(asfloat(v99), asfloat(v23))); // 0acc4
        if (ex) v24 = asuint(fsub(asfloat(v99), asfloat(v24))); // 0accc
        if (ex) v23 = asuint(rcp_(asfloat(v23))); // 0acd0
        if (ex) v24 = asuint(rcp_(asfloat(v24))); // 0acd4
        if (ex) v23 = asuint(fmul(asfloat(s0), asfloat(v23))); // 0acdc
        if (ex) v24 = asuint(fmul(asfloat(s0), asfloat(v24))); // 0ace0
        if (ex) v25 = asuint(vmin(asfloat(v24), asfloat(v23))); // 0ace4
    }
    // ---- exchange min 0: the wave reduction 0ace8-0ad34. The min of v25 over the console wave's lanes in EXEC (the others give +inf),
    // as DPP8, row_mirror, permlanex16 and readlane make it: through group memory, by an order-preserving
    // key of the float (-0 below +0, as v_min_f32; a NaN is passed over, as v_min_f32 passes over it). ----
    if (live && ex && !is_nan(asfloat(v25))) InterlockedMin(xmin[0u * 2u + (gi >> 6u)], fkey(asfloat(v25)));
    GroupMemoryBarrierWithGroupSync();
    uint xr_min_0 = funkey(xmin[0u * 2u + (gi >> 6u)]);
    if (live) {
        m0 = ex; s2 = xr_min_0; // s_or_saveexec -1 .. v_readlane 0: the wave's min (exchange min 0) // 0ace8
        ex = m0; // 0ad3c
        if (ex) v25 = asuint(vmax(asfloat(v24), asfloat(v23))); // 0ad40
    }
    // ---- exchange max 0: the wave reduction 0ad44-0ad90. The max of v25 over the console wave's lanes in EXEC (the others give -inf),
    // as DPP8, row_mirror, permlanex16 and readlane make it: through group memory, by an order-preserving
    // key of the float (-0 below +0, as v_max_f32; a NaN is passed over, as v_max_f32 passes over it). ----
    if (live && ex && !is_nan(asfloat(v25))) InterlockedMax(xmax[0u * 2u + (gi >> 6u)], fkey(asfloat(v25)));
    GroupMemoryBarrierWithGroupSync();
    uint xr_max_0 = funkey(xmax[0u * 2u + (gi >> 6u)]);
    if (live) {
        m0 = ex; s3 = xr_max_0; // s_or_saveexec -1 .. v_readlane 0: the wave's max (exchange max 0) // 0ad44
        ex = m0; // 0ad98
        if (ex) v25 = asuint(rcp_(abs(asfloat(s2)))); // 0ad9c
        if (ex) v25 = asuint(fadd(fmul(fneg(abs(asfloat(s3))), asfloat(v25)), 1.0f)); // 0ada4
        m0 = ex && (0.01f > abs(asfloat(v25))); // 0adac
        if (ex) v25 = 0xffffffffu; // 0adb8
        vcc = ex && m0; scc = vcc; // 0adbc
        j_0ade8 = j_0ade8 || (vcc); live = !(vcc); // 0adc0
    }
    if (live) {
        if (ex) v23 = asuint(rcp_(abs(asfloat(v23)))); // 0adc4
        if (ex) v23 = asuint(fadd(fmul(fneg(abs(asfloat(v24))), asfloat(v23)), 1.0f)); // 0adcc
        m0 = ex && (!(0.01f < abs(asfloat(v23)))); // 0add4
        if (ex) v25 = m0 ? 0xffffffffu : 0x0u; // 0ade0
    }
    live = live || j_0ade8; j_0ade8 = false; // 0ade8
    if (live) {
        vcc = ex && (0xffffffffu == v25); // 0ade8
        if (ex) v23 = 0x0u; // 0adec
        m0 = vcc != true; scc = m0; // 0adf0
        { bool t = m0; m16 = ex; ex = ex && t; scc = ex; } // 0adf4
        j_0ae94 = j_0ae94 || (!ex); live = !(!ex); // 0adf8
    }
    if (live) {
        if (ex) v23 = 0x1u; // 0ae04
        { uint2 w = cbv_at(e_1_e0, 396u); s0 = view_dword(w, 0u); } // 0ae0c
        scc = s0 == 0x0u; // 0ae18
        j_0ae94 = j_0ae94 || (scc); live = !(scc); // 0ae1c
    }
    if (live) {
        if (ex) v23 = min(gi & 63u, 32u) + 0x0u; // v_mbcnt_lo of all lanes: the lanes below in 0..31 // 0ae20
        s2 = gi & 63u; // s_ff1 of EXEC: this lane, as the first (what it selects is the same for every lane) // 0ae28
        m0 = ex; // 0ae2c
        if (ex) v24 = ((gi & 63u) > 32u ? (gi & 63u) - 32u : 0u) + v23; // v_mbcnt_hi of all lanes // 0ae30
        if (ex) v23 = 0x0u; // 0ae38
        ex = ex && (int(s2) == int(v24)); // 0ae3c
        j_0ae80 = j_0ae80 || (!ex); live = !(!ex); // 0ae40
    }
    if (live) {
        s2 = s86 >> (0x4u & 31u); scc = s2 != 0u; // 0ae4c
        s3 = s87 >> (0x4u & 31u); scc = s3 != 0u; // 0ae50
        if (ex) v23 = s2; // 0ae54
        if (ex) v24 = s3; // 0ae58
        if (ex) { float4 t = tex(e_1_a0).Load(int3(uint2(v23, v24), 0)); v23 = asuint(t.x); } // 0ae60
        s2 = v23; // v_readfirstlane: this lane (made from scalars) // 0ae70
        s2 = bfe_u32(s2, 0x10006u & 31u, (0x10006u >> 16u) & 127u); scc = s2 != 0u; // 0ae74
        if (ex) v23 = s2; // 0ae7c
    }
    live = live || j_0ae80; j_0ae80 = false; // 0ae80
    if (live) {
        ex = m0; // 0ae80
        s0 = v23; // v_readfirstlane: this lane (made from scalars) // 0ae84
        scc = s0 != 0x0u; // 0ae88
        s0 = scc ? 0x1u : 0x0u; // 0ae8c
        if (ex) v23 = s0; // 0ae90
    }
    live = live || j_0ae94; j_0ae94 = false; // 0ae94
    if (live) {
        ex = m16; // 0ae94
        m60 = ex; // 0ae98
        ex = ex && (0x0u != v23); // 0ae9c
        j_14ac8 = j_14ac8 || (!ex); live = !(!ex); // 0aea0
    }
    if (live) {
        if (ex) v36 = asuint(float(int(v20))); // 0aeac
        if (ex) v16 = asuint(fsub(1.0f, asfloat(v16))); // 0aec0
        if (ex) v30 = uint(asfloat(v36)); // 0aec4
        if (ex) v28 = asuint(fadd(0.5f, asfloat(v36))); // 0aec8
        if (ex) v16 = asuint(fadd(asfloat(s83), asfloat(v16))); // 0aecc
        if (ex) { float4 t = tex(e_0_680).Load(int3(uint2(v30, v5), 0)); v22 = asuint(t.x); v23 = asuint(t.y); v24 = asuint(t.z); v25 = asuint(t.w); } // 0aed4
        if (ex) { float4 t = tex(e_0_3c0).Load(int3(uint2(v30, v5), 0)); v26 = asuint(t.w); } // 0aefc
        if (ex) { float4 t = tex(e_0_560).Load(int3(uint2(v30, v5), 0)); v41 = asuint(t.x); v42 = asuint(t.z); v43 = asuint(t.w); } // 0af08
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v30, v5), 0)); v29 = asuint(t.x); } // 0af18
        if (ex) { float4 t = tex(e_0_440).Load(int3(uint2(v30, v5), 0)); v31 = asuint(t.y); v32 = asuint(t.z); v33 = asuint(t.w); } // 0af24
        if (ex) { float4 t = tex(e_0_320).Load(int3(uint2(v30, v5), 0)); v27 = asuint(t.y); } // 0af30
        { uint2 w = cbv_at(e_1_e0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0af54
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 0af5c
        s0 = 0x40b84a12u; // 0af64
        if (ex) v16 = asuint(mul_legacy(asfloat(s15), asfloat(v16))); // 0af70
        if (ex) v23 = asuint(mul_legacy(255.0f, asfloat(v23))); // 0af78
        if (ex) v24 = asuint(mul_legacy(255.0f, asfloat(v24))); // 0af80
        if (ex) v25 = asuint(mul_legacy(255.0f, asfloat(v25))); // 0af88
        if (ex) v26 = asuint(mul_legacy(255.0f, asfloat(v26))); // 0af94
        if (ex) v23 = uint(asfloat(v23)); // 0af9c
        if (ex) v24 = uint(asfloat(v24)); // 0afa0
        if (ex) v23 = (v24 << (0x8u & 31u)) | v23; // 0afa4
        if (ex) v24 = uint(asfloat(v25)); // 0afac
        if (ex) v24 = (v24 << (0x10u & 31u)) | v23; // 0afb0
        if (ex) v23 = 0xfffu & v23; // 0afb8
        if (ex) v24 = bfe_u32(v24, 0xcu, 0xcu); // 0afc0
        if (ex) v23 = asuint(float(v23)); // 0afc8
        if (ex) v24 = asuint(float(v24)); // 0afcc
        if (ex) v25 = asuint(fmad(0.0004884005f, asfloat(v23), -1.0f)); // 0afd0
        if (ex) v24 = asuint(fmad(0.0004884005f, asfloat(v24), -1.0f)); // 0afdc
        if (ex) v23 = asuint(fsub(1.0f, abs(asfloat(v25)))); // 0afe8
        vcc = ex && (0.0f <= asfloat(v24)); // 0aff0
        if (ex) v40 = asuint(fsub(asfloat(v23), abs(asfloat(v24)))); // 0aff4
        if (ex) v23 = asuint(mul_legacy(asfloat(s78), asfloat(v28))); // 0affc
        if (ex) v28 = asuint(saturate(vmax(fneg(asfloat(v40)), fneg(asfloat(v40))))); // 0b000
        if (ex) v34 = asuint(fmad(asfloat(v23), 2.0f, -1.0f)); // 0b008
        if (ex) v35 = vcc ? asuint(fneg(asfloat(v28))) : asuint(asfloat(v28)); // 0b010
        vcc = ex && (0.0f <= asfloat(v25)); // 0b018
        if (ex) v34 = asuint(fadd(asfloat(s82), asfloat(v34))); // 0b01c
        if (ex) v44 = asuint(fadd(asfloat(v35), asfloat(v24))); // 0b020
        if (ex) v28 = vcc ? asuint(fneg(asfloat(v28))) : asuint(asfloat(v28)); // 0b024
        if (ex) v24 = asuint(mul_legacy(asfloat(s11), asfloat(v34))); // 0b02c
        if (ex) v34 = asuint(mul_legacy(255.0f, asfloat(v43))); // 0b034
        if (ex) v35 = asuint(fmad(asfloat(v41), 2.0f, -1.0f)); // 0b03c
        if (ex) v45 = asuint(fadd(asfloat(v28), asfloat(v25))); // 0b044
        if (ex) v25 = asuint(mul_legacy(asfloat(v44), asfloat(v44))); // 0b048
        if (ex) v12 = asuint(fmad(asfloat(s8), asfloat(v24), asfloat(v12))); // 0b04c
        if (ex) v14 = asuint(fmad(asfloat(s9), asfloat(v24), asfloat(v14))); // 0b050
        if (ex) v13 = asuint(fmad(asfloat(s10), asfloat(v24), asfloat(v13))); // 0b054
        if (ex) v24 = asuint(fmad(asfloat(v41), asfloat(s0), -2.879521f)); // 0b058
        if (ex) v25 = asuint(fmad(asfloat(v45), asfloat(v45), asfloat(v25))); // 0b064
        if (ex) v12 = asuint(fmad(asfloat(s12), asfloat(v16), asfloat(v12))); // 0b068
        if (ex) v14 = asuint(fmad(asfloat(s13), asfloat(v16), asfloat(v14))); // 0b06c
        if (ex) v28 = asuint(mul_legacy(255.0f, asfloat(v42))); // 0b070
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), abs(asfloat(v35)))); // 0b078
        if (ex) v25 = asuint(fmad(asfloat(v40), asfloat(v40), asfloat(v25))); // 0b080
        if (ex) v39 = asuint(mul_legacy(asfloat(s18), asfloat(v12))); // 0b084
        if (ex) v38 = asuint(mul_legacy(asfloat(s17), asfloat(v12))); // 0b088
        if (ex) v37 = asuint(mul_legacy(asfloat(s16), asfloat(v12))); // 0b08c
        if (ex) v13 = asuint(fmad(asfloat(s14), asfloat(v16), asfloat(v13))); // 0b090
        if (ex) v43 = asuint(rsq_(asfloat(v25))); // 0b094
        if (ex) v39 = asuint(fmad(asfloat(s22), asfloat(v14), asfloat(v39))); // 0b098
        if (ex) v38 = asuint(fmad(asfloat(s21), asfloat(v14), asfloat(v38))); // 0b09c
        if (ex) v37 = asuint(fmad(asfloat(s20), asfloat(v14), asfloat(v37))); // 0b0a0
        if (ex) v25 = uint(asfloat(v26)); // 0b0a4
        if (ex) v26 = uint(asfloat(v34)); // 0b0a8
        if (ex) v35 = uint(asfloat(v28)); // 0b0ac
        if (ex) v42 = asuint(mul_legacy(asfloat(s89), asfloat(v24))); // 0b0b0
        if (ex) v28 = 0x0u; // 0b0b4
        if (ex) v34 = 0x1fu & v25; // 0b0b8
        if (ex) v39 = asuint(fmad(asfloat(s74), asfloat(v13), asfloat(v39))); // 0b0bc
        if (ex) v35 = (v26 << (0x8u & 31u)) | v35; // 0b0c0
        if (ex) v38 = asuint(fmad(asfloat(s73), asfloat(v13), asfloat(v38))); // 0b0c8
        if (ex) v37 = asuint(fmad(asfloat(s72), asfloat(v13), asfloat(v37))); // 0b0cc
        if (ex) v16 = 0x7fffffffu & v29; // 0b0d4
        if (ex) v24 = asuint(mul_legacy(asfloat(v43), asfloat(v40))); // 0b0dc
        if (ex) v25 = asuint(mul_legacy(asfloat(v44), asfloat(v43))); // 0b0e0
        if (ex) v26 = asuint(mul_legacy(asfloat(v45), asfloat(v43))); // 0b0e4
        m0 = ex; // 0b0e8
        ex = ex && (0x0u != v34); // 0b0ec
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b0f0
    }
    if (live) {
        if (ex) v28 = 0x1u; // 0b0f4
        m2 = ex; // 0b0f8
        ex = ex && (0x1u != v34); // 0b0fc
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b100
    }
    if (live) {
        if (ex) v28 = 0x4u; // 0b104
        m8 = ex; // 0b108
        ex = ex && (0x2u != v34); // 0b10c
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b110
    }
    if (live) {
        if (ex) v28 = 0x2u; // 0b114
        m10 = ex; // 0b118
        ex = ex && (0x3u != v34); // 0b11c
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b120
    }
    if (live) {
        if (ex) v28 = 0x40u; // 0b124
        m12 = ex; // 0b128
        ex = ex && (0x4u != v34); // 0b12c
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b130
    }
    if (live) {
        if (ex) v28 = 0x10u; // 0b134
        m14 = ex; // 0b138
        ex = ex && (0x5u != v34); // 0b13c
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b140
    }
    if (live) {
        if (ex) v28 = 0x80u; // 0b144
        m16 = ex; // 0b14c
        ex = ex && (0x6u != v34); // 0b150
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b154
    }
    if (live) {
        if (ex) v28 = 0x8u; // 0b158
        m18 = ex; // 0b15c
        ex = ex && (0x7u != v34); // 0b160
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b164
    }
    if (live) {
        if (ex) v28 = 0x1000u; // 0b168
        m20 = ex; // 0b170
        ex = ex && (0x8u != v34); // 0b174
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b178
    }
    if (live) {
        if (ex) v28 = 0x200u; // 0b17c
        m22 = ex; // 0b184
        ex = ex && (0x9u != v34); // 0b188
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b18c
    }
    if (live) {
        if (ex) v28 = 0x4000u; // 0b190
        m24 = ex; // 0b198
        ex = ex && (0xau != v34); // 0b19c
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b1a0
    }
    if (live) {
        if (ex) v28 = 0x8000u; // 0b1a4
        m26 = ex; // 0b1ac
        ex = ex && (0xbu != v34); // 0b1b0
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b1b4
    }
    if (live) {
        if (ex) v28 = 0x18000u; // 0b1b8
        m28 = ex; // 0b1c0
        ex = ex && (0xcu != v34); // 0b1c4
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b1c8
    }
    if (live) {
        if (ex) v28 = 0x40000u; // 0b1cc
        m30 = ex; // 0b1d4
        ex = ex && (0x1cu != v34); // 0b1d8
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b1dc
    }
    if (live) {
        if (ex) v28 = 0x2020u; // 0b1e0
        m32 = ex; // 0b1e8
        ex = ex && (0x1du != v34); // 0b1ec
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b1f0
    }
    if (live) {
        if (ex) v28 = 0x5u; // 0b1f4
        m34 = ex; // 0b1f8
        ex = ex && (0xdu != v34); // 0b1fc
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b200
    }
    if (live) {
        if (ex) v28 = 0x8001u; // 0b204
        m36 = ex; // 0b20c
        ex = ex && (0xeu != v34); // 0b210
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b214
    }
    if (live) {
        if (ex) v28 = 0x18001u; // 0b218
        m38 = ex; // 0b220
        ex = ex && (0xfu != v34); // 0b224
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b228
    }
    if (live) {
        if (ex) v28 = 0x3u; // 0b22c
        m40 = ex; // 0b230
        ex = ex && (0x10u != v34); // 0b234
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b238
    }
    if (live) {
        if (ex) v28 = 0x1001u; // 0b23c
        m42 = ex; // 0b244
        ex = ex && (0x11u != v34); // 0b248
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b24c
    }
    if (live) {
        if (ex) v28 = 0xcu; // 0b250
        m44 = ex; // 0b254
        ex = ex && (0x12u != v34); // 0b258
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b25c
    }
    if (live) {
        if (ex) v28 = 0x2cu; // 0b260
        m46 = ex; // 0b264
        ex = ex && (0x13u != v34); // 0b268
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b26c
    }
    if (live) {
        if (ex) v28 = 0xau; // 0b270
        m52 = ex; // 0b274
        ex = ex && (0x14u != v34); // 0b278
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b27c
    }
    if (live) {
        if (ex) v28 = 0x422u; // 0b280
        m54 = ex; // 0b288
        ex = ex && (0x15u != v34); // 0b28c
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b290
    }
    if (live) {
        if (ex) v28 = 0x622u; // 0b294
        m62 = ex; // 0b29c
        ex = ex && (0x16u != v34); // 0b2a0
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b2a4
    }
    if (live) {
        if (ex) v28 = 0x240u; // 0b2a8
        m64 = ex; // 0b2b0
        ex = ex && (0x17u != v34); // 0b2b4
        j_0b2f8 = j_0b2f8 || (!ex); live = !(!ex); // 0b2b8
    }
    if (live) {
        if (ex) v28 = 0x8040u; // 0b2bc
        m66 = ex; // 0b2c4
        ex = ex && (0x18u != v34); // 0b2c8
        if (ex) v28 = 0x8200u; // 0b2cc
        m68 = ex; // 0b2d4
        ex = ex && (0x19u != v34); // 0b2d8
        vcc = ex && (0x1bu == v34); // 0b2dc
        if (ex) v28 = vcc ? 0x21010u : 0x0u; // 0b2e0
        vcc = ex && (0x1au != v34); // 0b2ec
        if (ex) v28 = vcc ? v28 : 0x21000u; // 0b2f0
    }
    live = live || j_0b2f8; j_0b2f8 = false; // 0b2f8
    if (live) {
        ex = m0; // 0b2f8
        if (ex) v29 = asuint(float(int(v30))); // 0b2fc
        if (ex) v16 = asuint(fsub(asfloat(v99), asfloat(v16))); // 0b308
        if (ex) v45 = v33; // 0b310
        m24 = ex; // 0b314
        vcc = ex && (asfloat(v29) == asfloat(v98)); // 0b318
        if (ex) v16 = asuint(rcp_(asfloat(v16))); // 0b31c
        if (ex) v40 = vcc ? 0xffffffffu : 0x1u; // 0b320
        if (ex) v43 = v40 + v30; // 0b328
        vcc = ex && (v40 != v15); // 0b32c
        if (ex) v43 = med3_i32(v43, 0x0u, s77); // 0b330
        if (ex) v15 = vcc ? asuint(-1.0f) : asuint(1.0f); // 0b338
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v43, v18), 0)); v18 = asuint(t.x); } // 0b344
        if (ex) v43 = med3_i32(v30, 0x0u, s77); // 0b350
        if (ex) { float4 t = tex(e_0_540).Load(int3(uint2(v43, v17), 0)); v43 = asuint(t.x); } // 0b358
        if (ex) v17 = asuint(fadd(asfloat(v19), asfloat(v19))); // 0b36c
        if (ex) v19 = asuint(fmul(fadd(asfloat(v29), 0.5f), 2.0f)); // 0b370
        if (ex) v29 = asuint(fmul(asfloat(asuint(float(int(v40)))), 2.0f)); // 0b378
        if (ex) v17 = asuint(fmad(fneg(asfloat(v17)), asfloat(s79), 1.0f)); // 0b380
        if (ex) v19 = asuint(fmad(asfloat(v19), asfloat(s78), -1.0f)); // 0b388
        if (ex) v44 = asuint(fmad(asfloat(s49), asfloat(v17), asfloat(s50))); // 0b390
        if (ex) v21 = asuint(fsub(asfloat(v17), asfloat(v21))); // 0b398
        if (ex) v29 = asuint(fmad(asfloat(v29), asfloat(s78), asfloat(v19))); // 0b39c
        if (ex) v44 = asuint(fmad(asfloat(s48), asfloat(v29), asfloat(v44))); // 0b3a4
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 0b3ac
        if (ex) v46 = asuint(fmad(asfloat(s11), asfloat(v17), asfloat(s12))); // 0b3b8
        if (ex) v47 = asuint(fmad(asfloat(s14), asfloat(v17), asfloat(s15))); // 0b3c0
        if (ex) v48 = asuint(fmad(asfloat(s11), asfloat(v21), asfloat(s12))); // 0b3c8
        if (ex) v16 = asuint(mul_legacy(asfloat(s8), asfloat(v16))); // 0b3d0
        if (ex) v46 = asuint(fmad(asfloat(s10), asfloat(v29), asfloat(v46))); // 0b3d4
        if (ex) v47 = asuint(fmad(asfloat(s13), asfloat(v29), asfloat(v47))); // 0b3d8
        if (ex) v29 = asuint(fmad(asfloat(s49), asfloat(v21), asfloat(s50))); // 0b3dc
        if (ex) v21 = asuint(fmad(asfloat(s14), asfloat(v21), asfloat(s15))); // 0b3e4
        if (ex) v48 = asuint(fmad(asfloat(s10), asfloat(v19), asfloat(v48))); // 0b3ec
        if (ex) v29 = asuint(fmad(asfloat(s48), asfloat(v19), asfloat(v29))); // 0b3f0
        if (ex) v21 = asuint(fmad(asfloat(s13), asfloat(v19), asfloat(v21))); // 0b3f4
        if (ex) v19 = asuint(mul_legacy(asfloat(v16), asfloat(v13))); // 0b3f8
        if (ex) v17 = asuint(fsub(asfloat(v99), abs(asfloat(v18)))); // 0b400
        if (ex) v18 = asuint(mul_legacy(asfloat(v16), asfloat(v14))); // 0b408
        if (ex) v17 = asuint(rcp_(asfloat(v17))); // 0b40c
        if (ex) v43 = asuint(fsub(asfloat(v99), abs(asfloat(v43)))); // 0b414
        if (ex) v43 = asuint(rcp_(asfloat(v43))); // 0b41c
        if (ex) v49 = asuint(mul_legacy(asfloat(s8), asfloat(v17))); // 0b420
        if (ex) v17 = asuint(mul_legacy(asfloat(v16), asfloat(v12))); // 0b424
        if (ex) v47 = asuint(fmad(asfloat(v47), asfloat(v49), fneg(asfloat(v18)))); // 0b428
        if (ex) v43 = asuint(mul_legacy(asfloat(s8), asfloat(v43))); // 0b430
        if (ex) v44 = asuint(fmad(asfloat(v44), asfloat(v49), fneg(asfloat(v19)))); // 0b434
        if (ex) v46 = asuint(fmad(asfloat(v46), asfloat(v49), fneg(asfloat(v17)))); // 0b43c
        if (ex) v29 = asuint(fmad(asfloat(v29), asfloat(v43), fneg(asfloat(v19)))); // 0b444
        if (ex) v48 = asuint(fmad(asfloat(v48), asfloat(v43), fneg(asfloat(v17)))); // 0b44c
        if (ex) v21 = asuint(fmad(asfloat(v21), asfloat(v43), fneg(asfloat(v18)))); // 0b454
        if (ex) v43 = asuint(mul_legacy(asfloat(v29), asfloat(v47))); // 0b45c
        if (ex) v43 = asuint(fmad(asfloat(v21), asfloat(v44), fneg(asfloat(v43)))); // 0b460
        if (ex) v44 = asuint(mul_legacy(asfloat(v48), asfloat(v44))); // 0b468
        if (ex) v21 = asuint(mul_legacy(asfloat(v21), asfloat(v46))); // 0b46c
        if (ex) v29 = asuint(fmad(asfloat(v29), asfloat(v46), fneg(asfloat(v44)))); // 0b470
        if (ex) v21 = asuint(fmad(asfloat(v48), asfloat(v47), fneg(asfloat(v21)))); // 0b478
        if (ex) v44 = asuint(mul_legacy(asfloat(v29), asfloat(v29))); // 0b480
        if (ex) v44 = asuint(fmad(asfloat(v43), asfloat(v43), asfloat(v44))); // 0b484
        if (ex) v44 = asuint(fmad(asfloat(v21), asfloat(v21), asfloat(v44))); // 0b488
        if (ex) v44 = asuint(rsq_(asfloat(v44))); // 0b48c
        if (ex) v15 = asuint(mul_legacy(asfloat(v44), asfloat(v15))); // 0b490
        if (ex) v29 = asuint(mul_legacy(asfloat(v15), asfloat(v29))); // 0b494
        if (ex) v43 = asuint(mul_legacy(asfloat(v15), asfloat(v43))); // 0b498
        if (ex) v44 = asuint(mul_legacy(asfloat(v15), asfloat(v21))); // 0b49c
        if (ex) v40 = asuint(mul_legacy(asfloat(v29), asfloat(v29))); // 0b4a0
        if (ex) v40 = asuint(fmad(asfloat(v43), asfloat(v43), asfloat(v40))); // 0b4a4
        if (ex) v40 = asuint(fmad(asfloat(v44), asfloat(v44), asfloat(v40))); // 0b4a8
        if (ex) v46 = asuint(rsq_(asfloat(v40))); // 0b4ac
        if (ex) v40 = asuint(fsub(1.0f, asfloat(v22))); // 0b4b0
        if (ex) v22 = 0x80u & v28; // 0b4b4
        if (ex) v21 = asuint(mul_legacy(asfloat(v29), asfloat(v46))); // 0b4bc
        if (ex) v15 = asuint(mul_legacy(asfloat(v43), asfloat(v46))); // 0b4c0
        if (ex) v29 = asuint(mul_legacy(asfloat(v44), asfloat(v46))); // 0b4c4
        ex = ex && (0x0u == v22); // 0b4c8
        j_0bca0 = j_0bca0 || (!ex); live = !(!ex); // 0b4cc
    }
    if (live) {
        if (ex) v22 = 0x2400u & v28; // 0b4d0
        m26 = ex; // 0b4d8
        ex = ex && (0x0u == v22); // 0b4dc
        j_0b6a4 = j_0b6a4 || (!ex); live = !(!ex); // 0b4e0
    }
    if (live) {
        if (ex) v22 = 0x5u & v28; // 0b4e4
        if (ex) v31 = 0x0u; // 0b4e8
        m8 = ex; // 0b4ec
        ex = ex && (0x5u != v22); // 0b4f0
        j_0b6a0 = j_0b6a0 || (!ex); live = !(!ex); // 0b4f4
    }
    if (live) {
        if (ex) v22 = 0x8001u & v28; // 0b4f8
        if (ex) v31 = 0x3u & v28; // 0b500
        if (ex) v32 = 0x1001u & v28; // 0b504
        m2 = ex && (0x8001u == v22); // 0b50c
        vcc = ex && (0x3u == v31); // 0b518
        m0 = ex && (0x1001u == v32); // 0b51c
        if (ex) v31 = 0x0u; // 0b528
        m2 = m2 || vcc; scc = m2; // 0b52c
        m0 = m0 || m2; scc = m0; // 0b530
        m0 = m0 != true; scc = m0; // 0b534
        { bool t = m0; m2 = ex; ex = ex && t; scc = ex; } // 0b538
        j_0b6a0 = j_0b6a0 || (!ex); live = !(!ex); // 0b53c
    }
    if (live) {
        if (ex) v22 = 0xcu & v28; // 0b540
        m10 = ex; // 0b544
        ex = ex && (0xcu == v22); // 0b548
        if (ex) v22 = 0x10u | v28; // 0b54c
        vcc = ex && (0.0f < asfloat(v33)); // 0b550
        if (ex) v22 = vcc ? v22 : v28; // 0b554
        ex = m10 && !ex; scc = ex; // 0b558
        j_0b694 = j_0b694 || (!ex); live = !(!ex); // 0b55c
    }
    if (live) {
        if (ex) v22 = 0xau & v28; // 0b560
        m12 = ex; // 0b564
        ex = ex && (0xau == v22); // 0b568
        if (ex) v22 = 0x10u | v28; // 0b56c
        vcc = ex && (0.0f < asfloat(v33)); // 0b570
        if (ex) v22 = vcc ? v22 : v28; // 0b574
        ex = m12 && !ex; scc = ex; // 0b578
        j_0b694 = j_0b694 || (!ex); live = !(!ex); // 0b57c
    }
    if (live) {
        if (ex) v31 = 0x8040u & v28; // 0b580
        if (ex) v22 = 0x0u; // 0b588
        m14 = ex; // 0b58c
        ex = ex && (0x8040u != v31); // 0b590
        j_0b688 = j_0b688 || (!ex); live = !(!ex); // 0b598
    }
    if (live) {
        if (ex) v22 = 0x1000u & v28; // 0b59c
        m16 = ex; // 0b5a4
        ex = ex && (0x0u == v22); // 0b5a8
        j_0b638 = j_0b638 || (!ex); live = !(!ex); // 0b5ac
    }
    if (live) {
        if (ex) v22 = 0x10u & v28; // 0b5b0
        m18 = ex; // 0b5b4
        ex = ex && (0x0u == v22); // 0b5b8
        j_0b5f8 = j_0b5f8 || (!ex); live = !(!ex); // 0b5bc
    }
    if (live) {
        if (ex) v32 = 0x4201u & v28; // 0b5c0
        if (ex) v22 = 0x0u; // 0b5c8
        if (ex) v31 = v28; // 0b5cc
        m20 = ex; // 0b5d0
        ex = ex && (0x0u == v32); // 0b5d4
        vcc = ex && (0x0u != v28); // 0b5d8
        m0 = ex && (0.0f < asfloat(v33)); // 0b5dc
        if (ex) v31 = 0x10u | v28; // 0b5e4
        vcc = m0 && vcc; scc = vcc; // 0b5e8
        if (ex) v22 = vcc ? v33 : 0x0u; // 0b5ec
        if (ex) v31 = vcc ? v31 : v28; // 0b5f0
        ex = m20; // 0b5f4
    }
    live = live || j_0b5f8; j_0b5f8 = false; // 0b5f8
    if (live) {
        ex = m18 && !ex; scc = ex; // 0b5f8
        j_0b634 = j_0b634 || (!ex); live = !(!ex); // 0b5fc
    }
    if (live) {
        m0 = ex; // 0b600
        ex = ex && (0x1bu == v34); // 0b604
        if (ex) v22 = asuint(mul_legacy(255.0f, asfloat(v33))); // 0b608
        if (ex) v22 = uint(asfloat(v22)); // 0b610
        if (ex) v22 = bfe_u32(v22, 0x4u, 0x4u); // 0b614
        if (ex) v22 = asuint(float(v22 & 0xffu)); // 0b61c
        if (ex) v45 = asuint(mul_legacy(0.06666667f, asfloat(v22))); // 0b620
        ex = m0; // 0b628
        if (ex) v22 = v45; // 0b62c
        if (ex) v31 = v28; // 0b630
    }
    live = live || j_0b634; j_0b634 = false; // 0b634
    if (live) {
        ex = m18; // 0b634
    }
    live = live || j_0b638; j_0b638 = false; // 0b638
    if (live) {
        ex = m16 && !ex; scc = ex; // 0b638
        j_0b680 = j_0b680 || (!ex); live = !(!ex); // 0b63c
    }
    if (live) {
        if (ex) v31 = 0x20010u & v28; // 0b640
        if (ex) v22 = 0x0u; // 0b648
        m0 = ex; // 0b64c
        ex = ex && (0x20010u == v31); // 0b650
        if (ex) v22 = asuint(mul_legacy(255.0f, asfloat(v33))); // 0b658
        if (ex) v22 = uint(asfloat(v22)); // 0b660
        if (ex) v22 = bfe_u32(v22, 0x4u, 0x4u); // 0b664
        if (ex) v22 = asuint(float(v22 & 0xffu)); // 0b66c
        if (ex) v22 = asuint(mul_legacy(0.06666667f, asfloat(v22))); // 0b670
        ex = m0; // 0b678
        if (ex) v31 = v28; // 0b67c
    }
    live = live || j_0b680; j_0b680 = false; // 0b680
    if (live) {
        ex = m16; // 0b680
        if (ex) v28 = v31; // 0b684
    }
    live = live || j_0b688; j_0b688 = false; // 0b688
    if (live) {
        ex = m14; // 0b688
        if (ex) v45 = v22; // 0b68c
        if (ex) v22 = v28; // 0b690
    }
    live = live || j_0b694; j_0b694 = false; // 0b694
    if (live) {
        ex = m10; // 0b694
        if (ex) v31 = v45; // 0b698
        if (ex) v28 = v22; // 0b69c
    }
    live = live || j_0b6a0; j_0b6a0 = false; // 0b6a0
    if (live) {
        ex = m8; // 0b6a0
    }
    live = live || j_0b6a4; j_0b6a4 = false; // 0b6a4
    if (live) {
        ex = m26 && !ex; scc = ex; // 0b6a4
        j_0bc98 = j_0bc98 || (!ex); live = !(!ex); // 0b6a8
    }
    if (live) {
        if (ex) v22 = asuint(float(v5)); // 0b6c4
        if (ex) v33 = asuint(float(v30)); // 0b6c8
        if (ex) v54 = 0x2000u & v28; // 0b6cc
        if (ex) v33 = asuint(fmad(asfloat(s76), asfloat(v22), asfloat(v33))); // 0b6d4
        if (ex) v22 = uint(asfloat(v33)); // 0b6d8
        if (ex) v33 = v22 >> (0x5u & 31u); // 0b6dc
        if (ex) v22 = 0x1u << (v22 & 31u); // 0b6e0
        if (ex) { float4 t = tex(e_0_480).Load(int3(uint2(v30, v5), 0)); v43 = asuint(t.x); v44 = asuint(t.y); v45 = asuint(t.z); v46 = asuint(t.w); } // 0b6ec
        m16 = ex; // 0b6fc
        if (ex) v51 = typed_x(e_0_a0, v33); // 0b700
        if (ex) { float4 t = tex(e_0_740).Load(int3(uint2(v30, v5), 0)); v47 = asuint(t.x); v48 = asuint(t.y); v49 = asuint(t.z); v50 = asuint(t.w); } // 0b708
        if (ex) v33 = asuint(mul_legacy(255.0f, asfloat(v43))); // 0b718
        if (ex) v43 = asuint(mul_legacy(255.0f, asfloat(v44))); // 0b720
        if (ex) v44 = asuint(mul_legacy(255.0f, asfloat(v45))); // 0b728
        if (ex) v22 = v22 & v51; // 0b734
        if (ex) v33 = uint(asfloat(v33)); // 0b738
        if (ex) v43 = uint(asfloat(v43)); // 0b73c
        if (ex) v44 = uint(asfloat(v44)); // 0b740
        if (ex) v33 = (v43 << (0x8u & 31u)) | v33; // 0b744
        if (ex) v43 = (v44 << (0x10u & 31u)) | v33; // 0b74c
        if (ex) v33 = 0xfffu & v33; // 0b754
        if (ex) v43 = bfe_u32(v43, 0xcu, 0xcu); // 0b75c
        if (ex) v33 = asuint(float(v33)); // 0b764
        if (ex) v43 = asuint(float(v43)); // 0b768
        if (ex) v33 = asuint(fmad(0.0004884005f, asfloat(v33), -1.0f)); // 0b76c
        if (ex) v43 = asuint(fmad(0.0004884005f, asfloat(v43), -1.0f)); // 0b778
        if (ex) v44 = asuint(fsub(1.0f, abs(asfloat(v33)))); // 0b784
        vcc = ex && (0.0f <= asfloat(v43)); // 0b78c
        if (ex) v52 = asuint(fsub(asfloat(v44), abs(asfloat(v43)))); // 0b790
        if (ex) v44 = asuint(saturate(vmax(fneg(asfloat(v52)), fneg(asfloat(v52))))); // 0b798
        if (ex) v45 = vcc ? asuint(fneg(asfloat(v44))) : asuint(asfloat(v44)); // 0b7a0
        vcc = ex && (0.0f <= asfloat(v33)); // 0b7a8
        if (ex) v45 = asuint(fadd(asfloat(v45), asfloat(v43))); // 0b7ac
        if (ex) v44 = vcc ? asuint(fneg(asfloat(v44))) : asuint(asfloat(v44)); // 0b7b0
        if (ex) v43 = asuint(mul_legacy(asfloat(v45), asfloat(v45))); // 0b7b8
        if (ex) v33 = asuint(fadd(asfloat(v44), asfloat(v33))); // 0b7bc
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v46))); // 0b7c0
        if (ex) v43 = asuint(fmad(asfloat(v33), asfloat(v33), asfloat(v43))); // 0b7c4
        if (ex) v43 = asuint(fmad(asfloat(v52), asfloat(v52), asfloat(v43))); // 0b7c8
        if (ex) v53 = asuint(rsq_(asfloat(v43))); // 0b7cc
        if (ex) v43 = asuint(mul_legacy(asfloat(v33), asfloat(v53))); // 0b7d0
        if (ex) v45 = asuint(mul_legacy(asfloat(v45), asfloat(v53))); // 0b7d4
        if (ex) v33 = asuint(mul_legacy(asfloat(v53), asfloat(v52))); // 0b7d8
        ex = ex && (0x0u == v54); // 0b7dc
        j_0bb8c = j_0bb8c || (!ex); live = !(!ex); // 0b7e0
    }
    if (live) {
        if (ex) v46 = v28 >> (0xau & 31u); // 0b7e4
        if (ex) v51 = 0x0u; // 0b7e8
        m18 = ex; // 0b7ec
        if (ex) v50 = 0x1u & v46; // 0b7f4
        if (ex) v46 = 0x0u; // 0b7f8
        ex = ex && (0x1u == v50); // 0b7fc
        j_0bb84 = j_0bb84 || (!ex); live = !(!ex); // 0b800
    }
    if (live) {
        if (ex) v41 = asuint(mul_legacy(255.0f, asfloat(v41))); // 0b804
        if (ex) v42 = asuint(mul_legacy(255.0f, asfloat(v48))); // 0b80c
        if (ex) v50 = 0x0u; // 0b814
        if (ex) v52 = 0x3f800000u; // 0b818
        if (ex) v57 = v26; // 0b81c
        if (ex) v46 = uint(asfloat(v41)); // 0b820
        if (ex) v41 = asuint(mul_legacy(255.0f, asfloat(v47))); // 0b824
        if (ex) v47 = uint(asfloat(v42)); // 0b82c
        if (ex) v58 = v25; // 0b830
        if (ex) v59 = v24; // 0b834
        if (ex) v46 = bfe_u32(v46, 0x6u, 0x1u); // 0b838
        if (ex) v41 = uint(asfloat(v41)); // 0b840
        if (ex) v42 = v47 << (0x8u & 31u); // 0b844
        if (ex) v51 = v50; // 0b848
        if (ex) v53 = v50; // 0b84c
        if (ex) v48 = v50; // 0b850
        if (ex) v54 = v50; // 0b854
        if (ex) v42 = (v42 & 0x700u) | v41; // 0b858
        if (ex) v41 = 0x8u & v47; // 0b864
        if (ex) v47 = v52; // 0b868
        if (ex) v56 = v52; // 0b86c
        if (ex) v55 = v50; // 0b870
        m20 = ex; // 0b874
        vcc = ex && (0x0u == v41); // 0b878
        if (ex) v41 = vcc ? v49 : 0x0u; // 0b87c
        ex = ex && (0x7ffu != v42); // 0b880
        j_0b9fc = j_0b9fc || (!ex); live = !(!ex); // 0b888
    }
    if (live) {
        if (ex) v57 = v26; // 0b894
        if (ex) v58 = v25; // 0b898
        if (ex) v59 = v24; // 0b89c
        m22 = ex; // 0b8a0
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v42 * STRIDE_0_1e0 + 0u); v54 = view_dword(w, 0u); v55 = view_dword(w, 1u); v56 = view_dword(w, 2u); } // 0b8a8
        if (ex) { uint2 w = raw_at(e_0_1e0, sh_0_1e0, v42 * STRIDE_0_1e0 + 12u); v50 = view_dword(w, 0u); v51 = view_dword(w, 1u); v52 = view_dword(w, 2u); } // 0b8b0
        if (ex) v47 = asuint(mul_legacy(asfloat(v55), asfloat(v51))); // 0b8bc
        if (ex) v47 = asuint(fmad(asfloat(v54), asfloat(v50), asfloat(v47))); // 0b8c0
        if (ex) v47 = asuint(fmad(asfloat(v56), asfloat(v52), asfloat(v47))); // 0b8c4
        if (ex) v48 = asuint(fmad(asfloat(v51), fneg(asfloat(v47)), asfloat(v55))); // 0b8c8
        if (ex) v60 = asuint(fmad(asfloat(v50), fneg(asfloat(v47)), asfloat(v54))); // 0b8d0
        if (ex) v61 = asuint(fmad(asfloat(v52), fneg(asfloat(v47)), asfloat(v56))); // 0b8d8
        if (ex) v53 = asuint(mul_legacy(asfloat(v48), asfloat(v48))); // 0b8e0
        if (ex) v53 = asuint(fmad(asfloat(v60), asfloat(v60), asfloat(v53))); // 0b8e4
        if (ex) v53 = asuint(fmad(asfloat(v61), asfloat(v61), asfloat(v53))); // 0b8e8
        if (ex) v62 = asuint(rsq_(asfloat(v53))); // 0b8ec
        if (ex) v53 = asuint(mul_legacy(asfloat(v48), asfloat(v62))); // 0b8f0
        if (ex) v48 = asuint(mul_legacy(asfloat(v61), asfloat(v62))); // 0b8f4
        if (ex) v61 = asuint(mul_legacy(asfloat(v52), asfloat(v54))); // 0b8f8
        if (ex) v47 = asuint(mul_legacy(asfloat(v60), asfloat(v62))); // 0b8fc
        if (ex) v60 = asuint(mul_legacy(asfloat(v51), asfloat(v56))); // 0b900
        if (ex) v56 = asuint(fmad(asfloat(v50), asfloat(v56), fneg(asfloat(v61)))); // 0b904
        if (ex) v60 = asuint(fmad(asfloat(v52), asfloat(v55), fneg(asfloat(v60)))); // 0b90c
        if (ex) v55 = asuint(mul_legacy(asfloat(v50), asfloat(v55))); // 0b914
        if (ex) v61 = asuint(mul_legacy(asfloat(v56), asfloat(v56))); // 0b918
        if (ex) v55 = asuint(fmad(asfloat(v51), asfloat(v54), fneg(asfloat(v55)))); // 0b91c
        if (ex) v61 = asuint(fmad(asfloat(v60), asfloat(v60), asfloat(v61))); // 0b924
        if (ex) v61 = asuint(fmad(asfloat(v55), asfloat(v55), asfloat(v61))); // 0b928
        if (ex) v61 = asuint(rsq_(asfloat(v61))); // 0b92c
        if (ex) v54 = asuint(mul_legacy(asfloat(v60), asfloat(v61))); // 0b930
        if (ex) v56 = asuint(mul_legacy(asfloat(v56), asfloat(v61))); // 0b934
        if (ex) v55 = asuint(mul_legacy(asfloat(v55), asfloat(v61))); // 0b938
        ex = ex && (1.0f > asfloat(v49)); // 0b93c
        j_0b9fc = j_0b9fc || (!ex); live = !(!ex); // 0b940
    }
    if (live) {
        if (ex) v49 = asuint(fsub(1.0f, asfloat(v49))); // 0b94c
        { uint2 w = cbv_at(e_0_840, 56u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); } // 0b954
        s0 = 0x0u; // 0b964
        s1 = 0xc00000u; // 0b968
        s2 = 0x18500000u; // 0b970
        s3 = 0x0u; // 0b978
        if (ex) v57 = asuint(mul_legacy(asfloat(s29), asfloat(v31))); // 0b980
        if (ex) v58 = asuint(mul_legacy(asfloat(s29), asfloat(v32))); // 0b984
        if (ex) { float4 t = tex(e_0_2c0).SampleLevel(SAMPLER_00000000_00c00000_18500000_00000000, float2(asfloat(v57), asfloat(v58)), 0.0f); v57 = asuint(t.x); v58 = asuint(t.y); } // 0b988
        if (ex) v58 = asuint(fmad(asfloat(v58), 2.0f, -1.0f)); // 0b998
        if (ex) v57 = asuint(fmad(asfloat(v57), 2.0f, -1.0f)); // 0b9a0
        if (ex) v58 = asuint(mul_legacy(asfloat(s28), asfloat(v58))); // 0b9a8
        if (ex) v57 = asuint(mul_legacy(asfloat(s28), asfloat(v57))); // 0b9ac
        if (ex) v59 = asuint(mul_legacy(asfloat(v58), asfloat(v56))); // 0b9b0
        if (ex) v60 = asuint(mul_legacy(asfloat(v58), asfloat(v54))); // 0b9b4
        if (ex) v58 = asuint(mul_legacy(asfloat(v58), asfloat(v55))); // 0b9b8
        if (ex) v59 = asuint(fmad(asfloat(v57), asfloat(v53), asfloat(v59))); // 0b9bc
        if (ex) v60 = asuint(fmad(asfloat(v57), asfloat(v47), asfloat(v60))); // 0b9c0
        if (ex) v58 = asuint(fmad(asfloat(v57), asfloat(v48), asfloat(v58))); // 0b9c4
        if (ex) v59 = asuint(fmad(asfloat(v59), asfloat(v49), asfloat(v25))); // 0b9c8
        if (ex) v57 = asuint(fmad(asfloat(v60), asfloat(v49), asfloat(v26))); // 0b9d0
        if (ex) v49 = asuint(fmad(asfloat(v58), asfloat(v49), asfloat(v24))); // 0b9d8
        if (ex) v60 = asuint(mul_legacy(asfloat(v59), asfloat(v59))); // 0b9e0
        if (ex) v60 = asuint(fmad(asfloat(v57), asfloat(v57), asfloat(v60))); // 0b9e4
        if (ex) v60 = asuint(fmad(asfloat(v49), asfloat(v49), asfloat(v60))); // 0b9e8
        if (ex) v60 = asuint(rsq_(asfloat(v60))); // 0b9ec
        if (ex) v58 = asuint(mul_legacy(asfloat(v59), asfloat(v60))); // 0b9f0
        if (ex) v57 = asuint(mul_legacy(asfloat(v57), asfloat(v60))); // 0b9f4
        if (ex) v59 = asuint(mul_legacy(asfloat(v49), asfloat(v60))); // 0b9f8
    }
    live = live || j_0b9fc; j_0b9fc = false; // 0b9fc
    if (live) {
        ex = m20; // 0b9fc
        if (ex) v45 = asuint(fsub(asfloat(v45), asfloat(v58))); // 0ba00
        if (ex) v43 = asuint(fsub(asfloat(v43), asfloat(v57))); // 0ba04
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v59))); // 0ba08
        m0 = ex && (0x7ffu != v42); // 0ba0c
        vcc = ex && (0.019607844f < asfloat(v41)); // 0ba18
        if (ex) v58 = asuint(fmad(asfloat(v45), asfloat(v44), asfloat(v58))); // 0ba20
        if (ex) v57 = asuint(fmad(asfloat(v43), asfloat(v44), asfloat(v57))); // 0ba24
        if (ex) v59 = asuint(fmad(asfloat(v33), asfloat(v44), asfloat(v59))); // 0ba28
        if (ex) v42 = 0x1u | v28; // 0ba2c
        m0 = vcc && m0; scc = m0; // 0ba30
        if (ex) v43 = asuint(mul_legacy(asfloat(v58), asfloat(v58))); // 0ba34
        if (ex) v43 = asuint(fmad(asfloat(v57), asfloat(v57), asfloat(v43))); // 0ba38
        if (ex) v43 = asuint(fmad(asfloat(v59), asfloat(v59), asfloat(v43))); // 0ba3c
        if (ex) v33 = asuint(rsq_(asfloat(v43))); // 0ba40
        if (ex) v43 = asuint(mul_legacy(asfloat(v33), asfloat(v57))); // 0ba44
        if (ex) v45 = asuint(mul_legacy(asfloat(v33), asfloat(v58))); // 0ba48
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v59))); // 0ba4c
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 0ba50
        j_0bb74 = j_0bb74 || (!ex); live = !(!ex); // 0ba54
    }
    if (live) {
        if (ex) v32 = asuint(fmad(asfloat(v32), 2.0f, -1.0f)); // 0ba60
        if (ex) v31 = asuint(fmad(asfloat(v31), 2.0f, -1.0f)); // 0ba68
        if (ex) v40 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 0ba70
        if (ex) v42 = asuint(mul_legacy(asfloat(v53), asfloat(v31))); // 0ba74
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v31))); // 0ba78
        if (ex) v40 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v40))); // 0ba7c
        if (ex) v42 = asuint(fmad(asfloat(v56), asfloat(v32), asfloat(v42))); // 0ba80
        if (ex) v31 = asuint(mul_legacy(asfloat(v48), asfloat(v31))); // 0ba84
        if (ex) v47 = asuint(fmad(asfloat(v54), asfloat(v32), asfloat(v47))); // 0ba88
        if (ex) v40 = asuint(sqrt_(asfloat(v40))); // 0ba8c
        if (ex) v48 = asuint(mul_legacy(asfloat(v42), asfloat(v42))); // 0ba90
        if (ex) v31 = asuint(fmad(asfloat(v55), asfloat(v32), asfloat(v31))); // 0ba94
        { uint2 w = cbv_at(e_0_840, 64u); s10 = view_dword(w, 0u); } // 0ba9c
        { uint2 w = cbv_at(e_0_840, 80u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 0baa4
        if (ex) v48 = asuint(fmad(asfloat(v47), asfloat(v47), asfloat(v48))); // 0baac
        if (ex) v48 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v48))); // 0bab0
        if (ex) v32 = asuint(saturate(mul_legacy(asfloat(s0), asfloat(v40)))); // 0bab8
        if (ex) v40 = asuint(rsq_(asfloat(v48))); // 0bac0
        if (ex) v32 = asuint(log2_(asfloat(v32))); // 0bac4
        if (ex) v42 = asuint(fmad(fneg(asfloat(v42)), asfloat(v40), fneg(asfloat(v51)))); // 0bac8
        if (ex) v47 = asuint(fmad(fneg(asfloat(v47)), asfloat(v40), fneg(asfloat(v50)))); // 0bad0
        if (ex) v31 = asuint(fmad(fneg(asfloat(v31)), asfloat(v40), fneg(asfloat(v52)))); // 0bad8
        if (ex) v32 = asuint(mul_legacy(asfloat(s2), asfloat(v32))); // 0bae0
        if (ex) v48 = asuint(mul_legacy(asfloat(s1), asfloat(v42))); // 0bae4
        if (ex) v51 = asuint(fmad(asfloat(s1), asfloat(v42), asfloat(v51))); // 0bae8
        if (ex) v40 = asuint(mul_legacy(asfloat(s1), asfloat(v47))); // 0baec
        if (ex) v50 = asuint(fmad(asfloat(s1), asfloat(v47), asfloat(v50))); // 0baf0
        if (ex) v32 = asuint(exp2_(asfloat(v32))); // 0baf4
        if (ex) v42 = asuint(mul_legacy(asfloat(s1), asfloat(v31))); // 0baf8
        if (ex) v52 = asuint(fmad(asfloat(s1), asfloat(v31), asfloat(v52))); // 0bafc
        if (ex) v51 = asuint(fmad(fneg(asfloat(v32)), asfloat(v48), asfloat(v51))); // 0bb00
        if (ex) v50 = asuint(fmad(fneg(asfloat(v32)), asfloat(v40), asfloat(v50))); // 0bb08
        if (ex) v52 = asuint(fmad(fneg(asfloat(v32)), asfloat(v42), asfloat(v52))); // 0bb10
        if (ex) v42 = 0x805u | v28; // 0bb18
        if (ex) v31 = asuint(mul_legacy(asfloat(v51), asfloat(v51))); // 0bb20
        if (ex) v31 = asuint(fmad(asfloat(v50), asfloat(v50), asfloat(v31))); // 0bb24
        if (ex) v31 = asuint(fmad(asfloat(v52), asfloat(v52), asfloat(v31))); // 0bb28
        if (ex) v31 = asuint(rsq_(asfloat(v31))); // 0bb2c
        if (ex) v32 = asuint(fmad(asfloat(v51), asfloat(v31), fneg(asfloat(v25)))); // 0bb30
        if (ex) v40 = asuint(fmad(asfloat(v50), asfloat(v31), fneg(asfloat(v26)))); // 0bb38
        if (ex) v31 = asuint(fmad(asfloat(v52), asfloat(v31), fneg(asfloat(v24)))); // 0bb40
        if (ex) v25 = asuint(fmad(asfloat(v32), asfloat(v41), asfloat(v25))); // 0bb48
        if (ex) v26 = asuint(fmad(asfloat(v40), asfloat(v41), asfloat(v26))); // 0bb4c
        if (ex) v24 = asuint(fmad(asfloat(v31), asfloat(v41), asfloat(v24))); // 0bb50
        if (ex) v40 = s10; // 0bb54
        if (ex) v32 = asuint(mul_legacy(asfloat(v25), asfloat(v25))); // 0bb58
        if (ex) v32 = asuint(fmad(asfloat(v26), asfloat(v26), asfloat(v32))); // 0bb5c
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v24), asfloat(v32))); // 0bb60
        if (ex) v31 = asuint(rsq_(asfloat(v32))); // 0bb64
        if (ex) v26 = asuint(mul_legacy(asfloat(v26), asfloat(v31))); // 0bb68
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v31))); // 0bb6c
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v31))); // 0bb70
    }
    live = live || j_0bb74; j_0bb74 = false; // 0bb74
    if (live) {
        ex = m8; // 0bb74
        if (ex) v28 = v42; // 0bb78
        if (ex) v51 = v44; // 0bb7c
        if (ex) v42 = 0x0u; // 0bb80
    }
    live = live || j_0bb84; j_0bb84 = false; // 0bb84
    if (live) {
        ex = m18; // 0bb84
        if (ex) v31 = 0x0u; // 0bb88
    }
    live = live || j_0bb8c; j_0bb8c = false; // 0bb8c
    if (live) {
        ex = m16 && !ex; scc = ex; // 0bb8c
        j_0bc3c = j_0bc3c || (!ex); live = !(!ex); // 0bb90
    }
    if (live) {
        if (ex) v31 = asuint(mul_legacy(255.0f, asfloat(v47))); // 0bb98
        vcc = ex && (0x0u != v22); // 0bba0
        if (ex) v28 = 0x10u | v28; // 0bba4
        if (ex) v46 = 0x0u; // 0bba8
        m0 = ex; // 0bbac
        if (ex) v32 = uint(asfloat(v31)); // 0bbb0
        if (ex) v31 = vcc ? v44 : 0x0u; // 0bbb4
        if (ex) v32 = (v32 & 0x80u) | v22; // 0bbb8
        ex = ex && (0x0u != v32); // 0bbc4
        if (ex) v32 = asuint(mul_legacy(255.0f, asfloat(v41))); // 0bbc8
        if (ex) v32 = uint(asfloat(v32)); // 0bbd0
        if (ex) v46 = bfe_u32(v32, 0x6u, 0x1u); // 0bbd4
        ex = m0; // 0bbdc
        if (ex) v51 = 0x0u; // 0bbe0
        { bool t = vcc; m0 = ex; ex = ex && t; scc = ex; } // 0bbe4
        j_0bc30 = j_0bc30 || (!ex); live = !(!ex); // 0bbe8
    }
    if (live) {
        if (ex) v32 = asuint(fsub(asfloat(v45), asfloat(v25))); // 0bbec
        if (ex) v41 = asuint(fsub(asfloat(v43), asfloat(v26))); // 0bbf0
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v24))); // 0bbf4
        if (ex) v51 = v44; // 0bbf8
        if (ex) v32 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v25))); // 0bbfc
        if (ex) v41 = asuint(fmad(asfloat(v31), asfloat(v41), asfloat(v26))); // 0bc04
        if (ex) v31 = asuint(fmad(asfloat(v31), asfloat(v33), asfloat(v24))); // 0bc0c
        if (ex) v42 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 0bc14
        if (ex) v42 = asuint(fmad(asfloat(v41), asfloat(v41), asfloat(v42))); // 0bc18
        if (ex) v42 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v42))); // 0bc1c
        if (ex) v33 = asuint(rsq_(asfloat(v42))); // 0bc20
        if (ex) v43 = asuint(mul_legacy(asfloat(v33), asfloat(v41))); // 0bc24
        if (ex) v45 = asuint(mul_legacy(asfloat(v33), asfloat(v32))); // 0bc28
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v31))); // 0bc2c
    }
    live = live || j_0bc30; j_0bc30 = false; // 0bc30
    if (live) {
        ex = m0; // 0bc30
        if (ex) v42 = 0x0u; // 0bc34
        if (ex) v31 = v50; // 0bc38
    }
    live = live || j_0bc3c; j_0bc3c = false; // 0bc3c
    if (live) {
        ex = m16; // 0bc3c
        if (ex) v22 = (v28 & 0x400u) | v22; // 0bc40
        m0 = ex && (0x0u != v46); // 0bc4c
        vcc = ex && (0x0u != v22); // 0bc54
        m0 = vcc && m0; scc = m0; // 0bc58
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 0bc5c
        j_0bc98 = j_0bc98 || (!ex); live = !(!ex); // 0bc60
    }
    if (live) {
        if (ex) v22 = asuint(fsub(asfloat(v45), asfloat(v25))); // 0bc64
        if (ex) v32 = asuint(fsub(asfloat(v43), asfloat(v26))); // 0bc68
        if (ex) v25 = asuint(fmad(asfloat(v51), asfloat(v22), asfloat(v25))); // 0bc6c
        if (ex) v22 = asuint(fsub(asfloat(v33), asfloat(v24))); // 0bc70
        if (ex) v26 = asuint(fmad(asfloat(v51), asfloat(v32), asfloat(v26))); // 0bc74
        if (ex) v32 = asuint(mul_legacy(asfloat(v25), asfloat(v25))); // 0bc78
        if (ex) v24 = asuint(fmad(asfloat(v51), asfloat(v22), asfloat(v24))); // 0bc7c
        if (ex) v32 = asuint(fmad(asfloat(v26), asfloat(v26), asfloat(v32))); // 0bc80
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v24), asfloat(v32))); // 0bc84
        if (ex) v22 = asuint(rsq_(asfloat(v32))); // 0bc88
        if (ex) v26 = asuint(mul_legacy(asfloat(v22), asfloat(v26))); // 0bc8c
        if (ex) v25 = asuint(mul_legacy(asfloat(v22), asfloat(v25))); // 0bc90
        if (ex) v24 = asuint(mul_legacy(asfloat(v22), asfloat(v24))); // 0bc94
    }
    live = live || j_0bc98; j_0bc98 = false; // 0bc98
    if (live) {
        ex = m26; // 0bc98
        if (ex) v45 = v31; // 0bc9c
    }
    live = live || j_0bca0; j_0bca0 = false; // 0bca0
    if (live) {
        ex = m24; // 0bca0
        if (ex) v31 = 0x7u & v27; // 0bca4
        if (ex) v22 = 0x0u; // 0bca8
        m62 = ex; // 0bcac
        ex = ex && (0x7u != v31); // 0bcb0
        j_14ac8 = j_14ac8 || (!ex); live = !(!ex); // 0bcb4
    }
    if (live) {
        if (ex) v22 = 0x490u & v28; // 0bcb8
        m64 = ex; // 0bcc0
        ex = ex && (0x0u == v22); // 0bcc4
        j_10484 = j_10484 || (!ex); live = !(!ex); // 0bcc8
    }
    if (live) {
        if (ex) v22 = 0x0u; // 0bcd4
        m66 = ex; // 0bcd8
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 0bce0
        if (ex) v32 = asuint(mul_legacy(asfloat(s1), asfloat(v25))); // 0bcec
        if (ex) v32 = asuint(fmad(asfloat(v26), fneg(asfloat(s0)), fneg(asfloat(v32)))); // 0bcf0
        if (ex) v32 = asuint(fmad(fneg(asfloat(v24)), asfloat(s2), asfloat(v32))); // 0bcf8
        if (ex) v32 = asuint(fadd(0.01f, asfloat(v32))); // 0bd00
        ex = ex && (0.0f <= asfloat(v32)); // 0bd08
        j_10480 = j_10480 || (!ex); live = !(!ex); // 0bd0c
    }
    if (live) {
        if (ex) v32 = v28 >> (0x6u & 31u); // 0bd18
        vcc = ex && (0.0f == asfloat(v40)); // 0bd1c
        if (ex) v32 = 0x1u & v32; // 0bd20
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v30, v5), 0)); v22 = asuint(t.x); } // 0bd28
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s25 = view_dword(w, 0u); } // 0bd54
        { uint2 w = cbv_at(e_1_120, 280u); s24 = view_dword(w, 0u); } // 0bd5c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0bd64
        m0 = ex && (0x1u == v32); // 0bd70
        vcc = vcc && m0; scc = vcc; // 0bd78
        s2 = s24 >> (0x1u & 31u); scc = s2 != 0u; // 0bd80
        s0 = 0x1u & s2; scc = s0 != 0u; // 0bd84
        scc = s0 == 0x1u; // 0bd88
        m68 = scc ? ex : false; // 0bd8c
        if (ex) v22 = asuint(fsub(asfloat(v99), asfloat(v22))); // 0bd94
        if (ex) v22 = asuint(rcp_(asfloat(v22))); // 0bd98
        if (ex) v22 = asuint(mul_legacy(asfloat(s25), asfloat(v22))); // 0bd9c
        if (ex) v33 = vcc ? v22 : v16; // 0bda0
        if (ex) v22 = 0x3f800000u; // 0bda4
        vcc = ex && !m58; scc = vcc; // 0bda8
        if (ex) v51 = asuint(fmad(asfloat(v33), asfloat(v13), asfloat(s22))); // 0bdac
        if (ex) v46 = asuint(fmad(asfloat(v33), asfloat(v14), asfloat(s21))); // 0bdb4
        if (ex) v50 = asuint(fmad(asfloat(v33), asfloat(v12), asfloat(s20))); // 0bdbc
        j_0bef8 = j_0bef8 || (!vcc); live = !(!vcc); // 0bdc4
    }
    if (live) {
        if (ex) v49 = 0x0u; // 0bdd8
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 0bde0
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 0bde8
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 0bdf0
        if (ex) v22 = asuint(mul_legacy(asfloat(s8), asfloat(v50))); // 0bdfc
        if (ex) v40 = asuint(mul_legacy(asfloat(s12), asfloat(v50))); // 0be00
        if (ex) v41 = asuint(mul_legacy(asfloat(s0), asfloat(v50))); // 0be04
        if (ex) v22 = asuint(fmad(asfloat(s9), asfloat(v46), asfloat(v22))); // 0be08
        if (ex) v40 = asuint(fmad(asfloat(s13), asfloat(v46), asfloat(v40))); // 0be0c
        if (ex) v41 = asuint(fmad(asfloat(s1), asfloat(v46), asfloat(v41))); // 0be10
        if (ex) v22 = asuint(fmad(asfloat(s10), asfloat(v51), asfloat(v22))); // 0be14
        if (ex) v40 = asuint(fmad(asfloat(s14), asfloat(v51), asfloat(v40))); // 0be18
        if (ex) v41 = asuint(fmad(asfloat(s2), asfloat(v51), asfloat(v41))); // 0be1c
        if (ex) v32 = asuint(fadd(asfloat(s11), asfloat(v22))); // 0be20
        if (ex) v40 = asuint(fadd(asfloat(s15), asfloat(v40))); // 0be24
        if (ex) v22 = asuint(fadd(asfloat(s3), asfloat(v41))); // 0be28
        if (ex) v41 = 0x3f800000u; // 0be2c
        if (ex) v47 = asuint(fmad(asfloat(v32), 2.0f, -1.0f)); // 0be30
        if (ex) v48 = asuint(fmad(asfloat(v40), 2.0f, -1.0f)); // 0be38
        m0 = ex && (abs(asfloat(v47)) <= 1.0f); // 0be44
        m2 = ex && (abs(asfloat(v48)) <= 1.0f); // 0be4c
        if (ex) v43 = 0x7fffffffu & v47; // 0be54
        if (ex) v44 = 0x7fffffffu & v48; // 0be5c
        if (ex) v48 = v49; // 0be64
        if (ex) v47 = v49; // 0be68
        m0 = m0 && m2; scc = m0; // 0be6c
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 0be70
        j_0bec4 = j_0bec4 || (!ex); live = !(!ex); // 0be74
    }
    if (live) {
        if (ex) v41 = 0x3f800000u; // 0be80
        s0 = 0x92u; // 0be84
        s1 = 0xc00000u; // 0be88
        s2 = 0x14500000u; // 0be90
        s3 = 0x0u; // 0be98
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v32), asfloat(v40)), asfloat(v41)); v47 = asuint(t.x); v48 = asuint(t.y); v49 = asuint(t.z); } // 0bea0
        if (ex) v32 = asuint(vmax(asfloat(v43), asfloat(v44))); // 0beac
        if (ex) v32 = asuint(fadd(-0.9f, asfloat(v32))); // 0beb0
        if (ex) v41 = asuint(saturate(mul_legacy(10.0f, asfloat(v32)))); // 0beb8
    }
    live = live || j_0bec4; j_0bec4 = false; // 0bec4
    if (live) {
        ex = m18; // 0bec4
        if (ex) v22 = asuint(fmad(asfloat(v48), asfloat(v22), fneg(asfloat(v47)))); // 0becc
        if (ex) v22 = asuint(vmax(0.0f, asfloat(v22))); // 0bed4
        if (ex) v22 = asuint(vmin(asfloat(v49), asfloat(v22))); // 0bed8
        if (ex) v22 = asuint(mul_legacy(-1.442695f, asfloat(v22))); // 0bedc
        if (ex) v22 = asuint(exp2_(asfloat(v22))); // 0bee4
        if (ex) v22 = asuint(saturate(fadd(asfloat(v22), asfloat(s17)))); // 0bee8
        if (ex) v32 = asuint(fsub(asfloat(s16), asfloat(v22))); // 0bef0
        if (ex) v22 = asuint(fmad(asfloat(v32), asfloat(v41), asfloat(v22))); // 0bef4
    }
    live = live || j_0bef8; j_0bef8 = false; // 0bef8
    if (live) {
        if (ex) v44 = uint(int(asfloat(v36))); // 0bf00
        if (ex) v49 = uint(int(asfloat(v6))); // 0bf04
        if (ex) v52 = 0x0u; // 0bf08
        s77 = s24 & 0x2u; scc = s77 != 0u; // 0bf14
        if (ex) v40 = 0x3fu & v44; // 0bf18
        if (ex) v36 = 0x3fu & v49; // 0bf1c
        vcc = ex && (0x0u == v31); // 0bf20
        if (ex) v38 = asuint(mul_legacy(asfloat(v33), asfloat(v38))); // 0bf24
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v40, v36, v52), 0)); v32 = asuint(t.x); } // 0bf2c
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 0bf3c
        if (ex) v41 = asuint(float(s8 & 0xffu)); // 0bf40
        { uint2 w = cbv_at(e_1_e0, 136u); s70 = view_dword(w, 0u); s71 = view_dword(w, 1u); } // 0bf44
        { uint2 w = cbv_at(e_1_e0, 452u); s0 = view_dword(w, 0u); } // 0bf4c
        scc = s0 != 0x0u; // 0bf58
        m0 = ex && (0.0f < asfloat(v45)); // 0bf5c
        if (ex) v45 = v52; // 0bf64
        m78 = scc ? ex : false; // 0bf68
        scc = s70 != 0x0u; // 0bf6c
        m72 = scc ? ex : false; // 0bf70
        m2 = vcc && m0; scc = m2; // 0bf74
        if (ex) v32 = asuint(fmad(0.618034f, asfloat(v41), asfloat(v32))); // 0bf7c
        if (ex) v41 = asuint(mul_legacy(0.618034f, asfloat(v41))); // 0bf84
        if (ex) v32 = asuint(fract_(asfloat(v32))); // 0bf8c
        if (ex) v43 = asuint(trunc_(asfloat(v32))); // 0bf90
        if (ex) v47 = asuint(fsub(asfloat(v32), asfloat(v43))); // 0bf94
        if (ex) v43 = asuint(mul_legacy(asfloat(v33), asfloat(v37))); // 0bf98
        if (ex) v37 = asuint(mul_legacy(asfloat(v33), asfloat(v39))); // 0bf9c
        if (ex) v48 = asuint(sin_turns(asfloat(v47))); // 0bfa0
        if (ex) v47 = asuint(cos_turns(asfloat(v47))); // 0bfa4
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0bfa8
        j_0c000 = j_0c000 || (!ex); live = !(!ex); // 0bfac
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v35 * STRIDE_0_260 + 12u); v35 = view_dword(w, 0u); } // 0bfc4
        if (ex) v35 = v35 >> (0x10u & 31u); // 0bfd0
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v35 * STRIDE_0_60 + 24u); v35 = view_dword(w, 0u); } // 0bfd4
        if (ex) v39 = 0x300000u & v35; // 0bfe0
        if (ex) v52 = bfe_u32(v35, 0x14u, 0x1u); // 0bfe8
        vcc = ex && (0x200000u == v39); // 0bff0
        if (ex) v45 = vcc ? 0x1u : 0x0u; // 0bff8
    }
    live = live || j_0c000; j_0c000 = false; // 0c000
    if (live) {
        ex = m2; // 0c000
        if (ex) v39 = 0x0u; // 0c00c
        m2 = ex && (0x0u != v52); // 0c010
        if (ex) v52 = v39; // 0c018
        if (ex) v35 = v39; // 0c01c
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 0c024
        scc = s8 != 0x0u; // 0c030
        j_0e080 = j_0e080 || (!scc); live = !(!scc); // 0c034
    }
    if (live) {
        if (ex) v14 = asuint(mul_legacy(asfloat(v25), asfloat(v14))); // 0c040
        vcc = ex && (0x6u != v34); // 0c044
        if (ex) v34 = asuint(fmad(fneg(asfloat(s75)), asfloat(v32), 0.5f)); // 0c048
        if (ex) v12 = asuint(fmad(asfloat(v26), fneg(asfloat(v12)), fneg(asfloat(v14)))); // 0c050
        if (ex) v14 = asuint(fmul(vmin(abs(asfloat(v42)), asfloat(s90)), 0.5f)); // 0c058
        if (ex) v12 = asuint(fmad(fneg(asfloat(v24)), asfloat(v13), asfloat(v12))); // 0c060
        if (ex) v13 = asuint(mul_legacy(asfloat(s89), -0.5f)); // 0c068
        if (ex) v39 = vcc ? v14 : 0x0u; // 0c070
        vcc = ex && m78; scc = vcc; // 0c074
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v42))); // 0c078
        { uint2 w = cbv_at(e_1_e0, 80u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); } // 0c080
        { uint2 w = cbv_at(e_1_e0, 336u); s48 = view_dword(w, 0u); s49 = view_dword(w, 1u); s50 = view_dword(w, 2u); s51 = view_dword(w, 3u); } // 0c088
        { uint2 w = cbv_at(e_1_e0, 144u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0c090
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 0c09c
        if (ex) v12 = asuint(med3_f32(asfloat(v12), asfloat(v13), asfloat(s90))); // 0c0a4
        m14 = ex && (0x0u != v45); // 0c0ac
        if (ex) v39 = asuint(fmad(1.5f, abs(asfloat(v12)), asfloat(v39))); // 0c0b4
        if (ex) v45 = s32; // 0c0c0
        if (ex) v35 = asuint(mul_legacy(0.25f, asfloat(s51))); // 0c0c4
        if (ex) v13 = asuint(fmad(asfloat(s32), fneg(asfloat(s50)), asfloat(v34))); // 0c0d0
        if (ex) v52 = asuint(fmad(asfloat(s8), asfloat(v43), asfloat(s16))); // 0c0dc
        if (ex) v53 = asuint(fmad(asfloat(s9), asfloat(v38), asfloat(s17))); // 0c0e4
        if (ex) v14 = asuint(fmad(asfloat(s33), fneg(asfloat(s50)), asfloat(v34))); // 0c0ec
        if (ex) v34 = asuint(fmad(fneg(asfloat(s50)), asfloat(s34), asfloat(v34))); // 0c0f4
        if (ex) v42 = asuint(fmad(asfloat(s10), asfloat(v37), asfloat(s18))); // 0c0fc
        if (ex) v12 = asuint(vmax(abs(asfloat(v52)), abs(asfloat(v53)))); // 0c104
        j_0c130 = j_0c130 || (!vcc); live = !(!vcc); // 0c10c
    }
    if (live) {
        if (ex) v54 = asuint(fadd(-0.5f, asfloat(v42))); // 0c110
        if (ex) v54 = asuint(fadd(-0.4f, abs(asfloat(v54)))); // 0c114
        if (ex) v54 = asuint(vmax(0.0f, asfloat(v54))); // 0c120
        if (ex) v54 = asuint(mul_legacy(5.0000005f, asfloat(v54))); // 0c124
        if (ex) v12 = asuint(vmax(asfloat(v54), asfloat(v12))); // 0c12c
    }
    live = live || j_0c130; j_0c130 = false; // 0c130
    if (live) {
        if (ex) v55 = 0x8u; // 0c130
        m12 = ex; // 0c134
        ex = ex && (asfloat(v12) < asfloat(v13)); // 0c138
        j_0c1b4 = j_0c1b4 || (!ex); live = !(!ex); // 0c13c
    }
    if (live) {
        if (ex) v13 = 0xffffffffu; // 0c148
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 0c150
        scc = s8 != 0x3f800000u; // 0c15c
        j_0c1a8 = j_0c1a8 || (!scc); live = !(!scc); // 0c160
    }
    if (live) {
        if (ex) v13 = uint(asfloat(s76)); // 0c164
        if (ex) v13 = v13 * v49; // 0c170
        if (ex) v13 = v13 + v44; // 0c178
        if (ex) v54 = v13 >> (0x5u & 31u); // 0c17c
        if (ex) v13 = 0x1u << (v13 & 31u); // 0c180
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v54 * STRIDE_0_220 + 0u); v54 = view_dword(w, 0u); } // 0c18c
        if (ex) v13 = v13 & v54; // 0c198
        vcc = ex && (0x0u != v13); // 0c19c
        if (ex) v13 = vcc ? 0xffffffffu : 0x0u; // 0c1a0
    }
    live = live || j_0c1a8; j_0c1a8 = false; // 0c1a8
    if (live) {
        vcc = ex && (0xffffffffu == v13); // 0c1a8
        if (ex) v55 = vcc ? 0x9u : 0x8u; // 0c1ac
    }
    live = live || j_0c1b4; j_0c1b4 = false; // 0c1b4
    if (live) {
        ex = m12; // 0c1b4
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 0c1b8
        { uint2 w = cbv_at(e_1_e0, 208u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); s28 = view_dword(w, 4u); s29 = view_dword(w, 5u); s30 = view_dword(w, 6u); s31 = view_dword(w, 7u); s32 = view_dword(w, 8u); s33 = view_dword(w, 9u); s34 = view_dword(w, 10u); s35 = view_dword(w, 11u); s36 = view_dword(w, 12u); s37 = view_dword(w, 13u); s38 = view_dword(w, 14u); s39 = view_dword(w, 15u); } // 0c1c4
        vcc = ex && m78; scc = vcc; // 0c1cc
        if (ex) v57 = asuint(fmad(asfloat(s20), asfloat(v43), asfloat(s28))); // 0c1d4
        if (ex) v58 = asuint(fmad(asfloat(s21), asfloat(v38), asfloat(s29))); // 0c1dc
        if (ex) v54 = asuint(fmad(asfloat(s22), asfloat(v37), asfloat(s30))); // 0c1e4
        if (ex) v13 = asuint(vmax(abs(asfloat(v57)), abs(asfloat(v58)))); // 0c1ec
        j_0c218 = j_0c218 || (!vcc); live = !(!vcc); // 0c1f4
    }
    if (live) {
        if (ex) v56 = asuint(fadd(-0.5f, asfloat(v54))); // 0c1f8
        if (ex) v56 = asuint(fadd(-0.4f, abs(asfloat(v56)))); // 0c1fc
        if (ex) v56 = asuint(vmax(0.0f, asfloat(v56))); // 0c208
        if (ex) v56 = asuint(mul_legacy(5.0000005f, asfloat(v56))); // 0c20c
        if (ex) v13 = asuint(vmax(asfloat(v56), asfloat(v13))); // 0c214
    }
    live = live || j_0c218; j_0c218 = false; // 0c218
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 0c218
        { uint2 w = cbv_at(e_1_e0, 208u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); s36 = view_dword(w, 8u); s37 = view_dword(w, 9u); s38 = view_dword(w, 10u); s39 = view_dword(w, 11u); s40 = view_dword(w, 12u); s41 = view_dword(w, 13u); s42 = view_dword(w, 14u); s43 = view_dword(w, 15u); } // 0c224
        if (ex) v56 = 0x2u | v55; // 0c22c
        vcc = ex && (asfloat(v13) < asfloat(v14)); // 0c230
        if (ex) v61 = vcc ? v56 : v55; // 0c234
        vcc = ex && m78; scc = vcc; // 0c238
        if (ex) v59 = asuint(fmad(asfloat(s24), asfloat(v43), asfloat(s36))); // 0c240
        if (ex) v60 = asuint(fmad(asfloat(s25), asfloat(v38), asfloat(s37))); // 0c248
        if (ex) v55 = asuint(fmad(asfloat(s26), asfloat(v37), asfloat(s38))); // 0c250
        if (ex) v14 = asuint(vmax(abs(asfloat(v59)), abs(asfloat(v60)))); // 0c258
        j_0c284 = j_0c284 || (!vcc); live = !(!vcc); // 0c260
    }
    if (live) {
        if (ex) v56 = asuint(fadd(-0.5f, asfloat(v55))); // 0c264
        if (ex) v56 = asuint(fadd(-0.4f, abs(asfloat(v56)))); // 0c268
        if (ex) v56 = asuint(vmax(0.0f, asfloat(v56))); // 0c274
        if (ex) v56 = asuint(mul_legacy(5.0000005f, asfloat(v56))); // 0c278
        if (ex) v14 = asuint(vmax(asfloat(v56), asfloat(v14))); // 0c280
    }
    live = live || j_0c284; j_0c284 = false; // 0c284
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 0c284
        { uint2 w = cbv_at(e_1_e0, 208u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 0c28c
        if (ex) v62 = 0x4u | v61; // 0c294
        vcc = ex && (asfloat(v14) < asfloat(v34)); // 0c298
        if (ex) v61 = vcc ? v62 : v61; // 0c29c
        vcc = ex && m78; scc = vcc; // 0c2a0
        if (ex) v56 = s46; // 0c2a8
        if (ex) v43 = asuint(fmad(asfloat(s28), asfloat(v43), asfloat(s44))); // 0c2ac
        if (ex) v38 = asuint(fmad(asfloat(s29), asfloat(v38), asfloat(s45))); // 0c2b4
        if (ex) v56 = asuint(fmad(asfloat(s30), asfloat(v37), asfloat(v56))); // 0c2bc
        if (ex) v34 = asuint(vmax(abs(asfloat(v43)), abs(asfloat(v38)))); // 0c2c0
        j_0c2ec = j_0c2ec || (!vcc); live = !(!vcc); // 0c2c8
    }
    if (live) {
        if (ex) v37 = asuint(fadd(-0.5f, asfloat(v56))); // 0c2cc
        if (ex) v37 = asuint(fadd(-0.4f, abs(asfloat(v37)))); // 0c2d0
        if (ex) v37 = asuint(vmax(0.0f, asfloat(v37))); // 0c2dc
        if (ex) v37 = asuint(mul_legacy(5.0000005f, asfloat(v37))); // 0c2e0
        if (ex) v34 = asuint(vmax(asfloat(v37), asfloat(v34))); // 0c2e8
    }
    live = live || j_0c2ec; j_0c2ec = false; // 0c2ec
    if (live) {
        if (ex) v61 = firstbitlow(v61); // 0c2ec
        s43 = 0x0u; // 0c308
        vcc = ex && (0x1u == v61); // 0c30c
        m12 = ex && (0x2u == v61); // 0c310
        m10 = ex && (0x3u == v61); // 0c318
        s42 = 0x14500000u; // 0c320
        s41 = 0xc00000u; // 0c328
        if (ex) v37 = vcc ? v58 : v53; // 0c330
        if (ex) v52 = vcc ? v57 : v52; // 0c334
        if (ex) v53 = asuint(float(int(v61))); // 0c338
        s40 = 0x92u; // 0c33c
        if (ex) v64 = asuint(rcp_(asfloat(s48))); // 0c340
        if (ex) v37 = m12 ? v60 : v37; // 0c344
        if (ex) v52 = m12 ? v59 : v52; // 0c34c
        if (ex) v57 = asuint(fadd(0.5f, asfloat(v53))); // 0c354
        if (ex) v60 = asuint(fadd(-35.0f, asfloat(v33))); // 0c358
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v53))); // 0c360
        if (ex) v37 = m10 ? v38 : v37; // 0c364
        if (ex) v38 = m10 ? v43 : v52; // 0c36c
        if (ex) v42 = vcc ? v54 : v42; // 0c374
        if (ex) v60 = asuint(saturate(mul_legacy(-0.05f, asfloat(v60)))); // 0c378
        if (ex) v43 = asuint(fadd(asfloat(v57), asfloat(v37))); // 0c384
        if (ex) v37 = asuint(fadd(0.5f, asfloat(v38))); // 0c388
        if (ex) v55 = m12 ? v55 : v42; // 0c38c
        if (ex) v53 = asuint(fmad(asfloat(v53), asfloat(v60), 1.0f)); // 0c394
        if (ex) v38 = asuint(mul_legacy(0.25f, asfloat(v43))); // 0c39c
        if (ex) v43 = 0x9u + v61; // 0c3a4
        if (ex) v54 = asuint(rcp_(asfloat(v53))); // 0c3a8
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v37), asfloat(v38)), 0.0f); v57 = asuint(t.x); v58 = asuint(t.y); v59 = asuint(t.z); } // 0c3b0
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v43 * 16u + 8u); v43 = view_dword(w, 0u); } // 0c3bc
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0c3d0
        { uint2 w = cbv_at(e_1_120, 292u); s32 = view_dword(w, 0u); } // 0c3dc
        { uint2 w = cbv_at(e_1_e0, 272u); s20 = view_dword(w, 0u); s21 = view_dword(w, 1u); s22 = view_dword(w, 2u); s23 = view_dword(w, 3u); s24 = view_dword(w, 4u); s25 = view_dword(w, 5u); s26 = view_dword(w, 6u); s27 = view_dword(w, 7u); } // 0c3e4
        { uint2 w = cbv_at(e_1_e0, 304u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 0c3ec
        if (ex) v52 = asuint(mul_legacy(asfloat(s17), asfloat(v25))); // 0c3f4
        if (ex) v52 = asuint(fmad(asfloat(s16), asfloat(v26), asfloat(v52))); // 0c3f8
        if (ex) v52 = asuint(fmad(asfloat(s18), asfloat(v24), asfloat(v52))); // 0c3fc
        if (ex) v62 = s25; // 0c404
        if (ex) v63 = s21; // 0c408
        if (ex) v62 = vcc ? v62 : s24; // 0c40c
        if (ex) v60 = vcc ? v63 : s20; // 0c410
        if (ex) v63 = s29; // 0c414
        if (ex) v53 = vcc ? v63 : s28; // 0c418
        m8 = ex && (1.0f == asfloat(v58)); // 0c420
        m16 = ex && (1.0f == asfloat(v57)); // 0c428
        if (ex) v57 = m12 ? s26 : v62; // 0c430
        if (ex) v58 = m12 ? s22 : v60; // 0c438
        if (ex) v60 = asuint(saturate(fadd(asfloat(v52), 1.0f))); // 0c440
        m18 = ex && (1.0f == asfloat(v59)); // 0c448
        m8 = m16 && m8; scc = m8; // 0c450
        if (ex) v59 = m12 ? s30 : v53; // 0c454
        if (ex) v42 = m10 ? s23 : v58; // 0c45c
        if (ex) v57 = m10 ? s27 : v57; // 0c464
        if (ex) v58 = asuint(mul_legacy(asfloat(v60), asfloat(v64))); // 0c46c
        m8 = m18 && m8; scc = m8; // 0c470
        if (ex) v53 = m10 ? v56 : v55; // 0c474
        m16 = m8 && ex; scc = m16; // 0c47c
        if (ex) v56 = asuint(mul_legacy(asfloat(v54), asfloat(v39))); // 0c480
        m16 = m16 != ex; scc = m16; // 0c484
        if (ex) v54 = m10 ? s31 : v59; // 0c488
        if (ex) v57 = asuint(fmad(asfloat(v58), asfloat(v57), asfloat(v42))); // 0c490
        m8 = ex && (0.0f < asfloat(v52)); // 0c498
    }
    // ---- exchange count 6: s_bcnt1 of s[16:17] at 0c4a0. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m16) InterlockedAdd(xcount[6u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_6 = xcount[6u * 2u + (gi >> 6u)];
    if (live) {
        s16 = xc_6; scc = s16 != 0u; // s_bcnt1 over the console wave: exchange count 6 // 0c4a0
        s18 = scc ? 0x0u : 0x1u; // 0c4a4
        m16 = ex && (0x0u == v61); // 0c4a8
        scc = s32 != 0x0u; // 0c4b0
        if (ex) v55 = v32; // 0c4b4
        if (ex) v39 = v42; // 0c4b8
        if (ex) v54 = asuint(vmin(asfloat(v57), asfloat(v54))); // 0c4bc
        if (ex) v53 = asuint(fmad(fneg(asfloat(v56)), asfloat(v43), asfloat(v53))); // 0c4c4
        m42 = ex && (s18 != 0x0u); // 0c4cc
        m40 = scc ? ex : false; // 0c4d4
        m14 = m14 && m8; scc = m14; // 0c4d8
        m14 = m16 && m14; scc = m14; // 0c4dc
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 0c4e0
        if (ex) v39 = asuint(fsub(1.0f, abs(asfloat(v52)))); // 0c4e4
        if (ex) v39 = asuint(fmad(7.0f, asfloat(v39), 2.0f)); // 0c4ec
        if (ex) v55 = asuint(fadd(asfloat(v39), asfloat(v32))); // 0c4f8
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v42))); // 0c4fc
        ex = m14; // 0c500
        if (ex) v39 = asuint(fsub(asfloat(v53), asfloat(v39))); // 0c514
        if (ex) v52 = asuint(fsub(1.0f, asfloat(v22))); // 0c518
        if (ex) v39 = asuint(fmad(fneg(asfloat(v54)), asfloat(v55), asfloat(v39))); // 0c51c
        if (ex) v52 = asuint(saturate(mul_legacy(1.3333334f, asfloat(v52)))); // 0c524
        { uint2 w = cbv_at(e_0_860, 1852u); s44 = view_dword(w, 0u); } // 0c534
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 0c53c
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0c544
        s14 = s44 & 0x3u; scc = s14 != 0u; // 0c550
        if (ex) v51 = asuint(fsub(asfloat(v51), asfloat(s18))); // 0c554
        scc = s14 != 0x0u; // 0c558
        m18 = scc ? ex : false; // 0c55c
        m14 = ex && (asfloat(s31) > asfloat(v51)); // 0c560
        m14 = m14 && m18; scc = m14; // 0c568
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 0c56c
        j_0c850 = j_0c850 || (!ex); live = !(!ex); // 0c570
    }
    if (live) {
        if (ex) v53 = s30; // 0c57c
        if (ex) v55 = s29; // 0c580
        if (ex) v56 = s28; // 0c584
        s18 = s44 & 0x8u; scc = s18 != 0u; // 0c588
        scc = s18 != 0x0u; // 0c58c
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 0c594
        if (ex) v54 = s34; // 0c5a0
        if (ex) v57 = s33; // 0c5a4
        if (ex) v58 = s32; // 0c5a8
        j_0c774 = j_0c774 || (!scc); live = !(!scc); // 0c5ac
    }
    if (live) {
        if (ex) v50 = asuint(fsub(asfloat(v50), asfloat(s16))); // 0c5b0
        if (ex) v46 = asuint(fsub(asfloat(v46), asfloat(s17))); // 0c5b4
        s92 = 0x92u; // 0c5c0
        s93 = 0xc00000u; // 0c5c4
        s94 = 0x14500000u; // 0c5cc
        s95 = 0x0u; // 0c5d4
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0c5dc
        if (ex) v55 = asuint(mul_legacy(asfloat(s22), 0.5f)); // 0c5e8
        if (ex) v56 = asuint(mul_legacy(asfloat(s23), 0.5f)); // 0c5f0
        if (ex) v57 = asuint(fmad(-0.5f, asfloat(s22), asfloat(v50))); // 0c5f8
        if (ex) v58 = asuint(fmad(-0.5f, asfloat(s23), asfloat(v46))); // 0c600
        if (ex) v53 = asuint(rcp_(asfloat(s22))); // 0c608
        if (ex) v57 = asuint(fsub(asfloat(v57), asfloat(s20))); // 0c60c
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(s21))); // 0c610
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 0c614
        if (ex) v56 = asuint(rcp_(asfloat(v56))); // 0c618
        if (ex) v55 = asuint(saturate(mul_legacy(abs(asfloat(v57)), asfloat(v55)))); // 0c61c
        if (ex) v54 = asuint(rcp_(asfloat(s23))); // 0c624
        if (ex) v56 = asuint(saturate(mul_legacy(abs(asfloat(v58)), asfloat(v56)))); // 0c628
        if (ex) v57 = asuint(rcp_(asfloat(s18))); // 0c630
        if (ex) v61 = asuint(vmax(asfloat(v55), asfloat(v56))); // 0c634
        if (ex) v55 = asuint(fsub(asfloat(v50), asfloat(s20))); // 0c638
        if (ex) v56 = asuint(fsub(asfloat(v46), asfloat(s21))); // 0c63c
        if (ex) v50 = asuint(fsub(asfloat(v50), asfloat(s16))); // 0c648
        if (ex) v58 = asuint(rcp_(asfloat(s19))); // 0c64c
        if (ex) v62 = asuint(mul_legacy(asfloat(v55), asfloat(v53))); // 0c650
        if (ex) v63 = asuint(fmad(fneg(asfloat(v56)), asfloat(v54), 1.0f)); // 0c654
        if (ex) v46 = asuint(fsub(asfloat(v46), asfloat(s17))); // 0c65c
        if (ex) v50 = asuint(mul_legacy(asfloat(v50), asfloat(v57))); // 0c660
        if (ex) v61 = asuint(fadd(-0.8f, asfloat(v61))); // 0c664
        if (ex) v46 = asuint(fmad(fneg(asfloat(v46)), asfloat(v58), 1.0f)); // 0c66c
        if (ex) v61 = asuint(saturate(mul_legacy(5.0000005f, asfloat(v61)))); // 0c674
        if (ex) v64 = asuint(fadd(fmul(-2.0f, asfloat(v61)), 3.0f)); // 0c680
        if (ex) v61 = asuint(mul_legacy(asfloat(v61), asfloat(v61))); // 0c688
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v53 = asuint(t.x); v54 = asuint(t.y); v55 = asuint(t.z); v56 = asuint(t.w); } // 0c690
        if (ex) v61 = asuint(mul_legacy(asfloat(v61), asfloat(v64))); // 0c6a8
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v50), asfloat(v46)), 0.0f); v57 = asuint(t.x); v58 = asuint(t.y); v59 = asuint(t.z); v60 = asuint(t.w); } // 0c6b0
        if (ex) v57 = asuint(fsub(asfloat(v57), asfloat(v53))); // 0c6cc
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(v54))); // 0c6d0
        if (ex) v59 = asuint(fsub(asfloat(v59), asfloat(v55))); // 0c6d4
        if (ex) v60 = asuint(fsub(asfloat(v60), asfloat(v56))); // 0c6d8
        if (ex) v64 = asuint(fmad(asfloat(v61), asfloat(v57), asfloat(v53))); // 0c6dc
        if (ex) v65 = asuint(fmad(asfloat(v61), asfloat(v58), asfloat(v54))); // 0c6e4
        if (ex) v66 = asuint(fmad(asfloat(v61), asfloat(v59), asfloat(v55))); // 0c6ec
        if (ex) v67 = asuint(fmad(asfloat(v61), asfloat(v60), asfloat(v56))); // 0c6f4
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v53 = asuint(t.x); v54 = asuint(t.y); v55 = asuint(t.z); v56 = asuint(t.w); } // 0c700
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v50), asfloat(v46)), 0.0f); v57 = asuint(t.x); v58 = asuint(t.y); v59 = asuint(t.z); v60 = asuint(t.w); } // 0c71c
        if (ex) v46 = asuint(fsub(asfloat(v57), asfloat(v53))); // 0c72c
        if (ex) v50 = asuint(fsub(asfloat(v58), asfloat(v54))); // 0c730
        if (ex) v57 = asuint(fsub(asfloat(v59), asfloat(v55))); // 0c734
        if (ex) v58 = asuint(fsub(asfloat(v60), asfloat(v56))); // 0c738
        if (ex) v46 = asuint(fmad(asfloat(v61), asfloat(v46), asfloat(v53))); // 0c73c
        if (ex) v50 = asuint(fmad(asfloat(v61), asfloat(v50), asfloat(v54))); // 0c744
        if (ex) v53 = asuint(fmad(asfloat(v61), asfloat(v57), asfloat(v55))); // 0c74c
        if (ex) v59 = asuint(fmad(asfloat(v61), asfloat(v58), asfloat(v56))); // 0c754
        if (ex) v58 = asuint(mul_legacy(asfloat(v64), asfloat(v67))); // 0c75c
        if (ex) v57 = asuint(mul_legacy(asfloat(v65), asfloat(v67))); // 0c760
        if (ex) v54 = asuint(mul_legacy(asfloat(v66), asfloat(v67))); // 0c764
        if (ex) v56 = asuint(mul_legacy(asfloat(v46), asfloat(v59))); // 0c768
        if (ex) v55 = asuint(mul_legacy(asfloat(v50), asfloat(v59))); // 0c76c
        if (ex) v53 = asuint(mul_legacy(asfloat(v53), asfloat(v59))); // 0c770
    }
    live = live || j_0c774; j_0c774 = false; // 0c774
    if (live) {
        s16 = s44 & 0x28u; scc = s16 != 0u; // 0c774
        scc = s16 == 0x28u; // 0c778
        j_0c798 = j_0c798 || (!scc); live = !(!scc); // 0c77c
    }
    if (live) {
        if (ex) v58 = asuint(mul_legacy(asfloat(s32), asfloat(v58))); // 0c780
        if (ex) v57 = asuint(mul_legacy(asfloat(s33), asfloat(v57))); // 0c784
        if (ex) v54 = asuint(mul_legacy(asfloat(s34), asfloat(v54))); // 0c788
        if (ex) v56 = asuint(mul_legacy(asfloat(s28), asfloat(v56))); // 0c78c
        if (ex) v55 = asuint(mul_legacy(asfloat(s29), asfloat(v55))); // 0c790
        if (ex) v53 = asuint(mul_legacy(asfloat(s30), asfloat(v53))); // 0c794
    }
    live = live || j_0c798; j_0c798 = false; // 0c798
    if (live) {
        s16 = s44 & 0x10u; scc = s16 != 0u; // 0c798
        scc = s16 != 0x0u; // 0c79c
        j_0c7ec = j_0c7ec || (!scc); live = !(!scc); // 0c7a0
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0c7b0
        if (ex) v46 = asuint(fsub(asfloat(s16), asfloat(v58))); // 0c7bc
        if (ex) v50 = asuint(fsub(asfloat(s17), asfloat(v57))); // 0c7c0
        if (ex) v59 = asuint(fsub(asfloat(s18), asfloat(v54))); // 0c7c4
        if (ex) v60 = asuint(fsub(asfloat(s20), asfloat(v56))); // 0c7c8
        if (ex) v61 = asuint(fsub(asfloat(s21), asfloat(v55))); // 0c7cc
        if (ex) v62 = asuint(fsub(asfloat(s22), asfloat(v53))); // 0c7d0
        if (ex) v58 = asuint(fmad(asfloat(s19), asfloat(v46), asfloat(v58))); // 0c7d4
        if (ex) v57 = asuint(fmad(asfloat(s19), asfloat(v50), asfloat(v57))); // 0c7d8
        if (ex) v54 = asuint(fmad(asfloat(s19), asfloat(v59), asfloat(v54))); // 0c7dc
        if (ex) v56 = asuint(fmad(asfloat(s19), asfloat(v60), asfloat(v56))); // 0c7e0
        if (ex) v55 = asuint(fmad(asfloat(s19), asfloat(v61), asfloat(v55))); // 0c7e4
        if (ex) v53 = asuint(fmad(asfloat(s19), asfloat(v62), asfloat(v53))); // 0c7e8
    }
    live = live || j_0c7ec; j_0c7ec = false; // 0c7ec
    if (live) {
        if (ex) v46 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 0c7f4
        if (ex) v50 = asuint(vmax(asfloat(v56), asfloat(v58))); // 0c800
        if (ex) v55 = asuint(vmax(asfloat(v55), asfloat(v57))); // 0c804
        if (ex) v53 = asuint(vmax(asfloat(v53), asfloat(v54))); // 0c808
        if (ex) v51 = asuint(fsub(asfloat(s31), asfloat(v51))); // 0c80c
        if (ex) v46 = asuint(rcp_(asfloat(v46))); // 0c810
        if (ex) v50 = asuint(fadd(asfloat(v55), asfloat(v50))); // 0c814
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v53))); // 0c818
        if (ex) v46 = asuint(mul_legacy(asfloat(v51), asfloat(v46))); // 0c81c
        if (ex) v50 = asuint(mul_legacy(-1.442695f, asfloat(v50))); // 0c820
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 0c82c
        if (ex) v46 = asuint(vmax(0.0f, asfloat(v46))); // 0c834
        if (ex) v46 = asuint(mul_legacy(asfloat(v50), asfloat(v46))); // 0c838
        if (ex) v46 = asuint(mul_legacy(asfloat(s16), asfloat(v46))); // 0c840
        if (ex) v46 = asuint(exp2_(asfloat(v46))); // 0c844
        if (ex) v46 = asuint(fsub(1.0f, asfloat(v46))); // 0c848
        if (ex) v52 = asuint(vmax(asfloat(v52), asfloat(v46))); // 0c84c
    }
    live = live || j_0c850; j_0c850 = false; // 0c850
    if (live) {
        ex = m14; // 0c850
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 0c85c
        if (ex) v46 = asuint(saturate(vmax(asfloat(v52), asfloat(v52)))); // 0c864
        if (ex) v51 = 0x8u & v27; // 0c86c
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 0c874
        if (ex) v45 = vcc ? s21 : v45; // 0c87c
        if (ex) v46 = asuint(fmad(asfloat(s17), asfloat(v46), asfloat(s16))); // 0c884
        m20 = ex; // 0c88c
        if (ex) v45 = m12 ? s22 : v45; // 0c890
        if (ex) v45 = m10 ? s23 : v45; // 0c898
        if (ex) v50 = s24; // 0c8a4
        if (ex) v50 = vcc ? s25 : v50; // 0c8a8
        if (ex) v50 = m12 ? s26 : v50; // 0c8b0
        if (ex) v50 = m10 ? s27 : v50; // 0c8b8
        if (ex) v46 = asuint(mul_legacy(asfloat(v46), asfloat(v50))); // 0c8c0
        if (ex) v50 = 0x3f800000u; // 0c8c4
        ex = ex && (0x0u == v51); // 0c8c8
        j_0c8ec = j_0c8ec || (!ex); live = !(!ex); // 0c8cc
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v44, v49), 0)); v50 = asuint(t.x); } // 0c8e0
    }
    live = live || j_0c8ec; j_0c8ec = false; // 0c8ec
    if (live) {
        ex = m20; // 0c8ec
        if (ex) v44 = 0x0u; // 0c8f0
        m20 = ex; // 0c8f4
        ex = ex && (0.0f < asfloat(v50)); // 0c8fc
        j_0c928 = j_0c928 || (!ex); live = !(!ex); // 0c900
    }
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 0c904
        if (ex) v44 = asuint(fadd(asfloat(s14), -1.0f)); // 0c910
        if (ex) v44 = asuint(fmad(asfloat(v44), asfloat(v50), 1.0f)); // 0c918
        if (ex) v45 = asuint(mul_legacy(asfloat(v44), asfloat(v45))); // 0c920
        if (ex) v44 = v50; // 0c924
    }
    live = live || j_0c928; j_0c928 = false; // 0c928
    if (live) {
        ex = m20; // 0c928
        vcc = ex && m42; scc = vcc; // 0c92c
        j_0d01c = j_0d01c || (!vcc); live = !(!vcc); // 0c930
    }
    if (live) {
        vcc = ex && (2.0f > asfloat(v45)); // 0c934
        m12 = m10 || vcc; scc = m12; // 0c938
        vcc = ex && m40; scc = vcc; // 0c93c
        if (ex) v51 = m12 ? 0x1u : 0x0u; // 0c940
        j_0c9c0 = j_0c9c0 || (!vcc); live = !(!vcc); // 0c948
    }
    if (live) {
        if (ex) v49 = 0xffffffffu; // 0c94c
        m12 = m12 != true; scc = m12; // 0c950
        { bool t = m12; m24 = ex; ex = ex && t; scc = ex; } // 0c954
        j_0c9b0 = j_0c9b0 || (!ex); live = !(!ex); // 0c958
    }
    if (live) {
        s20 = 0x92u; // 0c964
        s21 = 0xc00000u; // 0c968
        s22 = 0x14000000u; // 0c970
        s23 = 0x0u; // 0c974
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v38)), 0.0f); v49 = asuint(t.x); v50 = asuint(t.y); } // 0c97c
        if (ex) v49 = asuint(fsub(asfloat(v39), asfloat(v49))); // 0c98c
        if (ex) v50 = asuint(fmad(0.5f, asfloat(v43), asfloat(v50))); // 0c990
        if (ex) v49 = asuint(mul_legacy(asfloat(v49), asfloat(v46))); // 0c994
        vcc = ex && (asfloat(v39) > asfloat(v50)); // 0c998
        m12 = ex && (!(2.0f < asfloat(v49))); // 0c99c
        m12 = m12 || vcc; scc = m12; // 0c9a4
        if (ex) v49 = m12 ? 0xffffffffu : 0x0u; // 0c9a8
    }
    live = live || j_0c9b0; j_0c9b0 = false; // 0c9b0
    if (live) {
        ex = m24; // 0c9b0
        vcc = ex && (0xffffffffu == v49); // 0c9b4
        if (ex) v51 = vcc ? 0x1u : 0x0u; // 0c9b8
    }
    live = live || j_0c9c0; j_0c9c0 = false; // 0c9c0
    if (live) {
        if (ex) v49 = asuint(mul_legacy(0.25f, asfloat(v48))); // 0c9c8
        if (ex) v50 = asuint(mul_legacy(0.5f, asfloat(v47))); // 0c9d0
        if (ex) v52 = asuint(fadd(asfloat(v48), asfloat(v48))); // 0c9d4
        if (ex) v54 = asuint(mul_legacy(-0.125f, asfloat(v47))); // 0c9d8
        if (ex) v55 = asuint(mul_legacy(0.5f, asfloat(v48))); // 0c9e0
        if (ex) v49 = asuint(fmad(asfloat(s51), asfloat(v49), asfloat(v38))); // 0c9e4
        if (ex) v50 = asuint(fmad(asfloat(s51), asfloat(v50), asfloat(v38))); // 0c9ec
        if (ex) v52 = asuint(fmad(asfloat(s50), asfloat(v52), asfloat(v37))); // 0c9f4
        if (ex) v53 = asuint(fmad(asfloat(s50), fneg(asfloat(v47)), asfloat(v37))); // 0c9fc
        s23 = 0x0u; // 0ca04
        s22 = 0x18500000u; // 0ca08
        s21 = 0xc00000u; // 0ca10
        s20 = 0x3092u; // 0ca18
        if (ex) v55 = asuint(fmad(asfloat(s50), asfloat(v55), asfloat(v37))); // 0ca1c
        if (ex) v54 = asuint(fmad(asfloat(s51), asfloat(v54), asfloat(v38))); // 0ca24
        m28 = ex; // 0ca2c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v53), asfloat(v49)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v49 = asuint(t.x); } // 0ca34
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v52), asfloat(v50)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 0ca40
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v55), asfloat(v54)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v52 = asuint(t.x); } // 0ca4c
        if (ex) v49 = asuint(fadd(asfloat(v50), asfloat(v49))); // 0ca5c
        if (ex) v50 = asuint(fadd(asfloat(v49), asfloat(v52))); // 0ca64
        if (ex) v49 = asuint(mul_legacy(0.33333334f, asfloat(v50))); // 0ca68
        ex = ex && (0x0u == v51); // 0ca70
        j_0d014 = j_0d014 || (!ex); live = !(!ex); // 0ca74
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v49)); // 0ca78
        if (ex) v51 = 0x0u; // 0ca80
        m12 = m8 != true; scc = m12; // 0ca84
        m12 = m12 || vcc; scc = m12; // 0ca88
        { bool t = m12; m30 = ex; ex = ex && t; scc = ex; } // 0ca8c
        j_0d00c = j_0d00c || (!ex); live = !(!ex); // 0ca90
    }
    if (live) {
        if (ex) v48 = asuint(mul_legacy(asfloat(v45), asfloat(v48))); // 0ca94
        if (ex) v47 = asuint(mul_legacy(asfloat(v45), asfloat(v47))); // 0ca98
        if (ex) v51 = v37; // 0caa4
        if (ex) v52 = v38; // 0caa8
        if (ex) v53 = asuint(mul_legacy(asfloat(s50), asfloat(v48))); // 0caac
        if (ex) v54 = asuint(mul_legacy(asfloat(v47), asfloat(v35))); // 0cab0
        if (ex) v47 = asuint(mul_legacy(asfloat(s50), asfloat(v47))); // 0cab4
        if (ex) v48 = asuint(mul_legacy(asfloat(v48), asfloat(v35))); // 0cab8
        s20 = 0x92u; // 0cabc
        if (ex) v55 = asuint(mul_legacy(0.9238795f, asfloat(v53))); // 0cac0
        if (ex) v56 = asuint(mul_legacy(0.9238795f, asfloat(v54))); // 0cac8
        if (ex) v57 = asuint(mul_legacy(0.9238795f, asfloat(v47))); // 0cad0
        if (ex) v58 = asuint(mul_legacy(0.9238795f, asfloat(v48))); // 0cad8
        if (ex) v59 = asuint(mul_legacy(0.92387974f, asfloat(v47))); // 0cae0
        if (ex) v55 = asuint(fmad(0.38268343f, asfloat(v47), fneg(asfloat(v55)))); // 0cae8
        if (ex) v56 = asuint(fmad(0.38268343f, asfloat(v48), asfloat(v56))); // 0caf4
        if (ex) v57 = asuint(fmad(0.38268343f, asfloat(v53), fneg(asfloat(v57)))); // 0cafc
        if (ex) v58 = asuint(fmad(-0.38268343f, asfloat(v54), fneg(asfloat(v58)))); // 0cb08
        s21 = 0xc00000u; // 0cb14
        if (ex) v51 = asuint(fmad(0.081189886f, asfloat(v55), asfloat(v51))); // 0cb1c
        if (ex) v55 = v37; // 0cb24
        if (ex) v52 = asuint(fmad(0.081189886f, asfloat(v56), asfloat(v52))); // 0cb28
        if (ex) v56 = v38; // 0cb30
        s22 = 0x14000000u; // 0cb34
        s23 = 0x0u; // 0cb38
        if (ex) v55 = asuint(fmad(0.17469282f, asfloat(v57), asfloat(v55))); // 0cb3c
        if (ex) v57 = v59; // 0cb44
        if (ex) v56 = asuint(fmad(0.17469282f, asfloat(v58), asfloat(v56))); // 0cb48
        if (ex) v58 = asuint(mul_legacy(0.38268298f, asfloat(v54))); // 0cb50
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v52)), 0.0f); v51 = asuint(t.x); } // 0cb5c
        if (ex) v60 = asuint(mul_legacy(0.3826839f, asfloat(v47))); // 0cb68
        if (ex) v57 = asuint(fmad(0.38268298f, asfloat(v53), asfloat(v57))); // 0cb70
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v55), asfloat(v56)), 0.0f); v52 = asuint(t.x); } // 0cb78
        if (ex) v56 = v37; // 0cb84
        if (ex) v55 = asuint(fmad(0.92387974f, asfloat(v48), fneg(asfloat(v58)))); // 0cb88
        if (ex) v58 = v38; // 0cb94
        if (ex) v62 = asuint(mul_legacy(0.3826839f, asfloat(v48))); // 0cb98
        if (ex) v63 = v38; // 0cba0
        if (ex) v56 = asuint(fmad(0.28937906f, asfloat(v57), asfloat(v56))); // 0cba4
        if (ex) v57 = v37; // 0cbac
        if (ex) v58 = asuint(fmad(0.28937906f, asfloat(v55), asfloat(v58))); // 0cbb0
        if (ex) v55 = asuint(fmad(-0.9238793f, asfloat(v53), fneg(asfloat(v60)))); // 0cbb8
        if (ex) v62 = asuint(fmad(0.9238793f, asfloat(v54), fneg(asfloat(v62)))); // 0cbc4
        if (ex) v64 = asuint(mul_legacy(0.38268384f, asfloat(v47))); // 0cbd0
        if (ex) v65 = v37; // 0cbd8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v58)), 0.0f); v56 = asuint(t.x); } // 0cbdc
        if (ex) v57 = asuint(fmad(0.421875f, asfloat(v55), asfloat(v57))); // 0cbe8
        if (ex) v55 = asuint(mul_legacy(0.38268384f, asfloat(v48))); // 0cbf0
        if (ex) v63 = asuint(fmad(0.421875f, asfloat(v62), asfloat(v63))); // 0cbf8
        if (ex) v58 = asuint(fmad(0.9238794f, asfloat(v53), fneg(asfloat(v64)))); // 0cc00
        if (ex) v64 = asuint(mul_legacy(0.3826839f, asfloat(v54))); // 0cc0c
        if (ex) v62 = asuint(mul_legacy(0.3826839f, asfloat(v53))); // 0cc14
        if (ex) v55 = asuint(fmad(-0.9238794f, asfloat(v54), fneg(asfloat(v55)))); // 0cc1c
        if (ex) v66 = v38; // 0cc28
        if (ex) v65 = asuint(fmad(0.5700449f, asfloat(v58), asfloat(v65))); // 0cc2c
        if (ex) v61 = asuint(mul_legacy(0.92387974f, asfloat(v48))); // 0cc34
        if (ex) v47 = asuint(fmad(0.9238793f, asfloat(v47), fneg(asfloat(v62)))); // 0cc3c
        if (ex) v62 = v37; // 0cc48
        if (ex) v66 = asuint(fmad(0.5700449f, asfloat(v55), asfloat(v66))); // 0cc4c
        if (ex) v64 = asuint(fmad(0.9238793f, asfloat(v48), asfloat(v64))); // 0cc54
        if (ex) v67 = v38; // 0cc5c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v63)), 0.0f); v57 = asuint(t.x); } // 0cc60
        if (ex) v62 = asuint(fmad(0.7323776f, asfloat(v47), asfloat(v62))); // 0cc6c
        if (ex) v47 = asuint(fmad(-0.38268295f, asfloat(v53), fneg(asfloat(v59)))); // 0cc74
        if (ex) v58 = v37; // 0cc80
        if (ex) v55 = asuint(fmad(0.38268295f, asfloat(v54), fneg(asfloat(v61)))); // 0cc84
        if (ex) v59 = v38; // 0cc90
        if (ex) v67 = asuint(fmad(0.7323776f, asfloat(v64), asfloat(v67))); // 0cc94
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v61 = asuint(t.x); } // 0cc9c
        if (ex) v54 = asuint(mul_legacy(0.9238793f, asfloat(v54))); // 0cca8
        if (ex) v58 = asuint(fmad(0.90773046f, asfloat(v47), asfloat(v58))); // 0ccb0
        if (ex) v59 = asuint(fmad(0.90773046f, asfloat(v55), asfloat(v59))); // 0ccb8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v67)), 0.0f); v62 = asuint(t.x); } // 0ccc0
        if (ex) v60 = asuint(fmad(0.9238793f, asfloat(v53), asfloat(v60))); // 0cccc
        if (ex) v47 = asuint(fmad(0.3826839f, asfloat(v48), fneg(asfloat(v54)))); // 0ccd4
        if (ex) v48 = v37; // 0cce0
        if (ex) v53 = v38; // 0cce4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v54 = asuint(t.x); } // 0cce8
        if (ex) v55 = v39; // 0ccf4
        if (ex) v58 = v39; // 0ccf8
        if (ex) v48 = asuint(fmad(1.0952f, asfloat(v60), asfloat(v48))); // 0ccfc
        if (ex) v53 = asuint(fmad(1.0952f, asfloat(v47), asfloat(v53))); // 0cd04
        if (ex) v59 = v39; // 0cd0c
        if (ex) v60 = v39; // 0cd10
        if (ex) v65 = v39; // 0cd14
        if (ex) v50 = asuint(mul_legacy(0.00032552084f, asfloat(v50))); // 0cd18
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v48), asfloat(v53)), 0.0f); v47 = asuint(t.x); } // 0cd20
        if (ex) v48 = asuint(fmul(fmad(asfloat(v44), 0.5f, 0.5f), 2.0f)); // 0cd2c
        if (ex) v53 = v39; // 0cd34
        if (ex) v50 = m8 ? 0x3a800000u : v50; // 0cd38
        if (ex) v48 = asuint(mul_legacy(asfloat(v45), asfloat(v48))); // 0cd44
        if (ex) v48 = asuint(mul_legacy(asfloat(v48), asfloat(v42))); // 0cd48
        if (ex) v53 = asuint(fmad(-0.081189886f, asfloat(v48), asfloat(v53))); // 0cd4c
        if (ex) v55 = asuint(fmad(-0.17469282f, asfloat(v48), asfloat(v55))); // 0cd54
        if (ex) v58 = asuint(fmad(-0.28937906f, asfloat(v48), asfloat(v58))); // 0cd5c
        if (ex) v59 = asuint(fmad(-0.421875f, asfloat(v48), asfloat(v59))); // 0cd64
        if (ex) v60 = asuint(fmad(-0.5700449f, asfloat(v48), asfloat(v60))); // 0cd6c
        if (ex) v65 = asuint(fmad(-1.0952f, asfloat(v48), asfloat(v65))); // 0cd74
        m14 = ex && (asfloat(v53) > asfloat(v51)); // 0cd80
        if (ex) v53 = v39; // 0cd88
        vcc = ex && (asfloat(v55) > asfloat(v52)); // 0cd90
        if (ex) v55 = m14 ? 0x3f6b3724u : 0x0u; // 0cd94
        if (ex) v53 = asuint(fmad(-0.7323776f, asfloat(v48), asfloat(v53))); // 0cda0
        if (ex) v63 = vcc ? 0x3f534755u : 0x0u; // 0cda8
        if (ex) v51 = asuint(mul_legacy(asfloat(v55), asfloat(v51))); // 0cdb4
        if (ex) v51 = asuint(fmad(asfloat(v63), asfloat(v52), asfloat(v51))); // 0cdb8
        m16 = ex && (asfloat(v58) > asfloat(v56)); // 0cdc0
        if (ex) v58 = v39; // 0cdc8
        if (ex) v64 = m16 ? 0x3f35eb41u : 0x0u; // 0cdcc
        if (ex) v58 = asuint(fmad(-0.90773046f, asfloat(v48), asfloat(v58))); // 0cdd8
        if (ex) v51 = asuint(fmad(asfloat(v64), asfloat(v56), asfloat(v51))); // 0cde0
        m12 = ex && (asfloat(v59) > asfloat(v57)); // 0cde8
        if (ex) v59 = asuint(fadd(asfloat(v63), asfloat(v55))); // 0cdf0
        if (ex) v59 = asuint(fadd(asfloat(v59), asfloat(v64))); // 0cdf4
        m18 = ex && (asfloat(v60) > asfloat(v61)); // 0cdfc
        if (ex) v60 = m12 ? 0x3f140000u : 0x0u; // 0ce04
        m20 = ex && (asfloat(v53) > asfloat(v62)); // 0ce14
        if (ex) v53 = m18 ? 0x3edc2314u : 0x0u; // 0ce1c
        if (ex) v55 = asuint(fadd(asfloat(v59), asfloat(v60))); // 0ce28
        if (ex) v51 = asuint(fmad(asfloat(v60), asfloat(v57), asfloat(v51))); // 0ce2c
        m22 = ex && (asfloat(v58) > asfloat(v54)); // 0ce34
        if (ex) v48 = m20 ? 0x3e8905ceu : 0x0u; // 0ce3c
        if (ex) v52 = asuint(fadd(asfloat(v55), asfloat(v53))); // 0ce48
        if (ex) v51 = asuint(fmad(asfloat(v53), asfloat(v61), asfloat(v51))); // 0ce4c
        if (ex) v55 = m22 ? 0x3dbcf7d0u : 0x0u; // 0ce50
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v48))); // 0ce5c
        if (ex) v51 = asuint(fmad(asfloat(v48), asfloat(v62), asfloat(v51))); // 0ce60
        m24 = ex && (asfloat(v65) > asfloat(v47)); // 0ce68
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 0ce70
        if (ex) v51 = asuint(fmad(asfloat(v55), asfloat(v54), asfloat(v51))); // 0ce74
        if (ex) v56 = m24 ? 0xbdc2f830u : 0x0u; // 0ce78
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v56))); // 0ce84
        if (ex) v51 = asuint(fmad(asfloat(v56), asfloat(v47), asfloat(v51))); // 0ce88
        if (ex) v48 = asuint(vmax(1e-05f, asfloat(v52))); // 0ce8c
        m26 = ex && ((0.0f < asfloat(v52)) || (0.0f > asfloat(v52))); // 0ce94
        if (ex) v48 = asuint(rcp_(asfloat(v48))); // 0ce9c
        if (ex) v47 = asuint(fmad(asfloat(v48), fneg(asfloat(v51)), asfloat(v39))); // 0cea0
        if (ex) v48 = asuint(rcp_(asfloat(v45))); // 0cea8
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v46))); // 0ceac
        if (ex) v47 = m26 ? v47 : 0x0u; // 0ceb0
        if (ex) v47 = asuint(saturate(mul_legacy(asfloat(v47), asfloat(v48)))); // 0ceb8
        if (ex) v47 = asuint(vmax(0.03125f, asfloat(v47))); // 0cec0
        if (ex) v48 = asuint(mul_legacy(asfloat(v47), asfloat(v47))); // 0cec8
        if (ex) v47 = asuint(saturate(mul_legacy(3.0f, asfloat(v47)))); // 0cecc
        if (ex) v51 = asuint(vmin(0.0065917973f, asfloat(v48))); // 0ced8
        if (ex) v52 = asuint(vmin(0.030517584f, asfloat(v48))); // 0cee0
        if (ex) v53 = asuint(vmin(0.08374024f, asfloat(v48))); // 0cee8
        if (ex) v54 = asuint(vmin(0.17797852f, asfloat(v48))); // 0cef0
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v44))); // 0cef8
        if (ex) v51 = asuint(saturate(fadd(-0.0009765625f, asfloat(v51)))); // 0cefc
        if (ex) v52 = asuint(saturate(fadd(-0.0065917973f, asfloat(v52)))); // 0cf08
        if (ex) v53 = asuint(saturate(fadd(-0.030517584f, asfloat(v53)))); // 0cf14
        if (ex) v54 = asuint(saturate(fadd(-0.08374024f, asfloat(v54)))); // 0cf20
        if (ex) v51 = m14 ? 0x0u : v51; // 0cf2c
        if (ex) v52 = vcc ? 0x0u : v52; // 0cf34
        if (ex) v53 = m16 ? 0x0u : v53; // 0cf3c
        if (ex) v54 = m12 ? 0x0u : v54; // 0cf44
        if (ex) v50 = asuint(fadd(asfloat(v51), asfloat(v50))); // 0cf4c
        if (ex) v51 = asuint(vmin(0.32495117f, asfloat(v48))); // 0cf50
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v52))); // 0cf58
        if (ex) v52 = asuint(vmin(0.53637695f, asfloat(v48))); // 0cf5c
        if (ex) v51 = asuint(saturate(fadd(-0.17797852f, asfloat(v51)))); // 0cf64
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v53))); // 0cf70
        if (ex) v53 = asuint(vmin(0.8239746f, asfloat(v48))); // 0cf74
        if (ex) v52 = asuint(saturate(fadd(-0.32495117f, asfloat(v52)))); // 0cf7c
        if (ex) v51 = m18 ? 0x0u : v51; // 0cf88
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v54))); // 0cf90
        if (ex) v53 = asuint(saturate(fadd(-0.53637695f, asfloat(v53)))); // 0cf94
        if (ex) v54 = asuint(vmin(1.1994629f, asfloat(v48))); // 0cfa0
        if (ex) v52 = m20 ? 0x0u : v52; // 0cfa8
        if (ex) v48 = asuint(rcp_(asfloat(v48))); // 0cfb0
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v51))); // 0cfb4
        if (ex) v53 = m22 ? 0x0u : v53; // 0cfb8
        if (ex) v51 = asuint(saturate(fadd(-0.8239746f, asfloat(v54)))); // 0cfc0
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v52))); // 0cfcc
        if (ex) v51 = m24 ? 0x0u : v51; // 0cfd0
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v53))); // 0cfd8
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v51))); // 0cfdc
        if (ex) v48 = asuint(mul_legacy(asfloat(v50), asfloat(v48))); // 0cfe0
        if (ex) v49 = asuint(mul_legacy(asfloat(v48), asfloat(v49))); // 0cfe4
        if (ex) v48 = m8 ? v49 : v48; // 0cfe8
        if (ex) v51 = asuint(mul_legacy(asfloat(v48), asfloat(v48))); // 0cff0
        if (ex) v48 = asuint(fmad(asfloat(v48), -2.0f, 3.0f)); // 0cff4
        if (ex) v48 = asuint(fmad(asfloat(v51), asfloat(v48), fneg(asfloat(v51)))); // 0d000
        if (ex) v51 = asuint(fmad(asfloat(v47), asfloat(v48), asfloat(v51))); // 0d008
    }
    live = live || j_0d00c; j_0d00c = false; // 0d00c
    if (live) {
        ex = m30; // 0d00c
        if (ex) v49 = v51; // 0d010
    }
    live = live || j_0d014; j_0d014 = false; // 0d014
    if (live) {
        ex = m28; // 0d014
        j_0d8c8 = j_0d8c8 || (true); live = !(true); // 0d018
    }
    live = live || j_0d01c; j_0d01c = false; // 0d01c
    if (live) {
        if (ex) v49 = asuint(mul_legacy(0.25f, asfloat(v48))); // 0d024
        if (ex) v50 = asuint(mul_legacy(0.5f, asfloat(v47))); // 0d02c
        if (ex) v51 = asuint(fadd(asfloat(v48), asfloat(v48))); // 0d030
        if (ex) v53 = asuint(mul_legacy(-0.125f, asfloat(v47))); // 0d034
        if (ex) v54 = asuint(mul_legacy(0.5f, asfloat(v48))); // 0d03c
        if (ex) v49 = asuint(fmad(asfloat(s51), asfloat(v49), asfloat(v38))); // 0d040
        if (ex) v50 = asuint(fmad(asfloat(s51), asfloat(v50), asfloat(v38))); // 0d048
        if (ex) v51 = asuint(fmad(asfloat(s50), asfloat(v51), asfloat(v37))); // 0d050
        if (ex) v52 = asuint(fmad(asfloat(s50), fneg(asfloat(v47)), asfloat(v37))); // 0d058
        s23 = 0x0u; // 0d060
        s22 = 0x18500000u; // 0d064
        s21 = 0xc00000u; // 0d06c
        s20 = 0x3092u; // 0d074
        if (ex) v54 = asuint(fmad(asfloat(s50), asfloat(v54), asfloat(v37))); // 0d078
        if (ex) v53 = asuint(fmad(asfloat(s51), asfloat(v53), asfloat(v38))); // 0d080
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v52), asfloat(v49)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v49 = asuint(t.x); } // 0d08c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v51), asfloat(v50)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 0d098
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v54), asfloat(v53)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v51 = asuint(t.x); } // 0d0a4
        m12 = m8 != true; scc = m12; // 0d0b4
        if (ex) v49 = asuint(fadd(asfloat(v50), asfloat(v49))); // 0d0bc
        if (ex) v51 = asuint(fadd(asfloat(v49), asfloat(v51))); // 0d0c4
        if (ex) v49 = 0x0u; // 0d0c8
        if (ex) v50 = asuint(mul_legacy(0.33333334f, asfloat(v51))); // 0d0cc
        vcc = ex && (0.0001f <= asfloat(v50)); // 0d0d4
        m12 = m12 || vcc; scc = m12; // 0d0dc
        { bool t = m12; m36 = ex; ex = ex && t; scc = ex; } // 0d0e0
        j_0d8c4 = j_0d8c4 || (!ex); live = !(!ex); // 0d0e4
    }
    if (live) {
        if (ex) v48 = asuint(mul_legacy(asfloat(v45), asfloat(v48))); // 0d0e8
        if (ex) v47 = asuint(mul_legacy(asfloat(v45), asfloat(v47))); // 0d0ec
        if (ex) v49 = v37; // 0d0f8
        if (ex) v52 = v38; // 0d0fc
        if (ex) v53 = asuint(mul_legacy(asfloat(s50), asfloat(v48))); // 0d100
        if (ex) v54 = asuint(mul_legacy(asfloat(v47), asfloat(v35))); // 0d104
        if (ex) v48 = asuint(mul_legacy(asfloat(v48), asfloat(v35))); // 0d108
        if (ex) v47 = asuint(mul_legacy(asfloat(s50), asfloat(v47))); // 0d10c
        s20 = 0x92u; // 0d110
        if (ex) v55 = asuint(mul_legacy(0.9659258f, asfloat(v53))); // 0d114
        if (ex) v56 = asuint(mul_legacy(0.9659258f, asfloat(v54))); // 0d11c
        if (ex) v58 = asuint(mul_legacy(0.70710665f, asfloat(v48))); // 0d124
        if (ex) v57 = asuint(mul_legacy(0.70710665f, asfloat(v47))); // 0d12c
        if (ex) v60 = asuint(mul_legacy(0.25881916f, asfloat(v54))); // 0d134
        if (ex) v55 = asuint(fmad(0.25881907f, asfloat(v47), fneg(asfloat(v55)))); // 0d13c
        if (ex) v56 = asuint(fmad(0.25881907f, asfloat(v48), asfloat(v56))); // 0d148
        if (ex) v59 = asuint(mul_legacy(0.25881916f, asfloat(v53))); // 0d150
        s21 = 0xc00000u; // 0d158
        s22 = 0x14000000u; // 0d160
        if (ex) v49 = asuint(fmad(0.044194173f, asfloat(v55), asfloat(v49))); // 0d164
        if (ex) v52 = asuint(fmad(0.044194173f, asfloat(v56), asfloat(v52))); // 0d16c
        if (ex) v55 = asuint(fmad(0.7071069f, asfloat(v53), fneg(asfloat(v57)))); // 0d174
        if (ex) v57 = v37; // 0d180
        if (ex) v56 = asuint(fmad(-0.7071069f, asfloat(v54), fneg(asfloat(v58)))); // 0d184
        if (ex) v58 = v38; // 0d190
        s23 = 0x0u; // 0d194
        if (ex) v60 = asuint(fmad(0.9659258f, asfloat(v48), asfloat(v60))); // 0d198
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v49), asfloat(v52)), 0.0f); v49 = asuint(t.x); } // 0d1a4
        if (ex) v57 = asuint(fmad(0.095090725f, asfloat(v55), asfloat(v57))); // 0d1b0
        if (ex) v58 = asuint(fmad(0.095090725f, asfloat(v56), asfloat(v58))); // 0d1b8
        if (ex) v56 = v38; // 0d1c0
        if (ex) v52 = asuint(fmad(0.9659258f, asfloat(v47), fneg(asfloat(v59)))); // 0d1c4
        if (ex) v55 = v37; // 0d1d0
        if (ex) v59 = asuint(mul_legacy(0.9659257f, asfloat(v47))); // 0d1d4
        if (ex) v61 = asuint(mul_legacy(0.9659257f, asfloat(v48))); // 0d1dc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v58)), 0.0f); v57 = asuint(t.x); } // 0d1e4
        if (ex) v56 = asuint(fmad(0.157518f, asfloat(v60), asfloat(v56))); // 0d1f0
        if (ex) v55 = asuint(fmad(0.157518f, asfloat(v52), asfloat(v55))); // 0d1f8
        if (ex) v52 = asuint(fmad(-0.25881943f, asfloat(v53), fneg(asfloat(v59)))); // 0d200
        if (ex) v59 = v37; // 0d20c
        if (ex) v58 = asuint(fmad(0.25881943f, asfloat(v54), fneg(asfloat(v61)))); // 0d210
        if (ex) v60 = v38; // 0d21c
        if (ex) v61 = asuint(mul_legacy(0.70710677f, asfloat(v53))); // 0d220
        if (ex) v62 = asuint(mul_legacy(0.70710677f, asfloat(v54))); // 0d228
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v55), asfloat(v56)), 0.0f); v55 = asuint(t.x); } // 0d230
        if (ex) v59 = asuint(fmad(0.22963966f, asfloat(v52), asfloat(v59))); // 0d23c
        if (ex) v60 = asuint(fmad(0.22963966f, asfloat(v58), asfloat(v60))); // 0d244
        if (ex) v61 = asuint(fmad(0.7071068f, asfloat(v47), asfloat(v61))); // 0d24c
        if (ex) v56 = v37; // 0d254
        if (ex) v52 = asuint(fmad(0.7071068f, asfloat(v48), fneg(asfloat(v62)))); // 0d258
        if (ex) v58 = v38; // 0d264
        if (ex) v62 = asuint(mul_legacy(0.2588195f, asfloat(v47))); // 0d268
        if (ex) v63 = asuint(mul_legacy(0.2588195f, asfloat(v48))); // 0d270
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v60)), 0.0f); v59 = asuint(t.x); } // 0d278
        if (ex) v56 = asuint(fmad(0.31029314f, asfloat(v61), asfloat(v56))); // 0d284
        if (ex) v58 = asuint(fmad(0.31029314f, asfloat(v52), asfloat(v58))); // 0d28c
        if (ex) v52 = asuint(fmad(-0.9659257f, asfloat(v53), fneg(asfloat(v62)))); // 0d294
        if (ex) v61 = v37; // 0d2a0
        if (ex) v60 = asuint(fmad(0.9659257f, asfloat(v54), fneg(asfloat(v63)))); // 0d2a4
        if (ex) v62 = v38; // 0d2b0
        if (ex) v63 = asuint(mul_legacy(0.25881726f, asfloat(v47))); // 0d2b4
        if (ex) v64 = asuint(mul_legacy(0.25881726f, asfloat(v48))); // 0d2bc
        if (ex) v65 = asuint(mul_legacy(0.70710707f, asfloat(v54))); // 0d2c4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v58)), 0.0f); v56 = asuint(t.x); } // 0d2cc
        if (ex) v61 = asuint(fmad(0.3986559f, asfloat(v52), asfloat(v61))); // 0d2d8
        if (ex) v62 = asuint(fmad(0.3986559f, asfloat(v60), asfloat(v62))); // 0d2e0
        if (ex) v52 = asuint(fmad(0.9659263f, asfloat(v53), fneg(asfloat(v63)))); // 0d2e8
        if (ex) v60 = v37; // 0d2f4
        if (ex) v58 = asuint(fmad(-0.9659263f, asfloat(v54), fneg(asfloat(v64)))); // 0d2f8
        if (ex) v63 = v38; // 0d304
        if (ex) v64 = asuint(mul_legacy(0.70710707f, asfloat(v53))); // 0d308
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v61 = asuint(t.x); } // 0d310
        if (ex) v60 = asuint(fmad(0.49410588f, asfloat(v52), asfloat(v60))); // 0d31c
        if (ex) v65 = asuint(fmad(0.70710653f, asfloat(v48), asfloat(v65))); // 0d324
        if (ex) v63 = asuint(fmad(0.49410588f, asfloat(v58), asfloat(v63))); // 0d32c
        if (ex) v62 = v38; // 0d334
        if (ex) v52 = asuint(fmad(0.70710653f, asfloat(v47), fneg(asfloat(v64)))); // 0d338
        if (ex) v58 = v37; // 0d344
        if (ex) v64 = asuint(mul_legacy(0.96592563f, asfloat(v47))); // 0d348
        if (ex) v66 = asuint(mul_legacy(0.96592563f, asfloat(v48))); // 0d350
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v63)), 0.0f); v60 = asuint(t.x); } // 0d358
        if (ex) v62 = asuint(fmad(0.5961513f, asfloat(v65), asfloat(v62))); // 0d364
        if (ex) v58 = asuint(fmad(0.5961513f, asfloat(v52), asfloat(v58))); // 0d36c
        if (ex) v52 = asuint(fmad(0.25881982f, asfloat(v53), fneg(asfloat(v64)))); // 0d374
        if (ex) v64 = v37; // 0d380
        if (ex) v63 = asuint(fmad(-0.25881982f, asfloat(v54), fneg(asfloat(v66)))); // 0d384
        if (ex) v65 = v38; // 0d390
        if (ex) v66 = asuint(mul_legacy(0.258816f, asfloat(v53))); // 0d394
        if (ex) v67 = asuint(mul_legacy(0.258816f, asfloat(v54))); // 0d39c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v62)), 0.0f); v58 = asuint(t.x); } // 0d3a4
        if (ex) v64 = asuint(fmad(0.7043906f, asfloat(v52), asfloat(v64))); // 0d3b0
        if (ex) v65 = asuint(fmad(0.7043906f, asfloat(v63), asfloat(v65))); // 0d3b8
        if (ex) v66 = asuint(fmad(0.96592665f, asfloat(v47), asfloat(v66))); // 0d3c0
        if (ex) v62 = v37; // 0d3c8
        if (ex) v52 = asuint(fmad(0.96592665f, asfloat(v48), fneg(asfloat(v67)))); // 0d3cc
        if (ex) v63 = v38; // 0d3d8
        if (ex) v67 = asuint(mul_legacy(0.70710796f, asfloat(v47))); // 0d3dc
        if (ex) v68 = asuint(mul_legacy(0.70710796f, asfloat(v48))); // 0d3e4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v64), asfloat(v65)), 0.0f); v64 = asuint(t.x); } // 0d3ec
        if (ex) v62 = asuint(fmad(0.8184876f, asfloat(v66), asfloat(v62))); // 0d3f8
        if (ex) v63 = asuint(fmad(0.8184876f, asfloat(v52), asfloat(v63))); // 0d400
        if (ex) v52 = asuint(fmad(-0.70710564f, asfloat(v53), fneg(asfloat(v67)))); // 0d408
        if (ex) v65 = asuint(fmad(0.70710564f, asfloat(v54), fneg(asfloat(v68)))); // 0d414
        if (ex) v66 = v37; // 0d420
        if (ex) v67 = v38; // 0d424
        if (ex) v53 = asuint(mul_legacy(0.96592575f, asfloat(v53))); // 0d428
        if (ex) v54 = asuint(mul_legacy(0.96592575f, asfloat(v54))); // 0d430
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v62 = asuint(t.x); } // 0d438
        if (ex) v66 = asuint(fmad(0.9381556f, asfloat(v52), asfloat(v66))); // 0d444
        if (ex) v67 = asuint(fmad(0.9381556f, asfloat(v65), asfloat(v67))); // 0d44c
        if (ex) v53 = asuint(fmad(0.25881922f, asfloat(v47), asfloat(v53))); // 0d454
        if (ex) v47 = asuint(fmad(0.25881922f, asfloat(v48), fneg(asfloat(v54)))); // 0d45c
        if (ex) v48 = v37; // 0d468
        if (ex) v52 = v38; // 0d46c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v66), asfloat(v67)), 0.0f); v54 = asuint(t.x); } // 0d470
        if (ex) v63 = v39; // 0d47c
        if (ex) v65 = v39; // 0d480
        if (ex) v48 = asuint(fmad(1.0631465f, asfloat(v53), asfloat(v48))); // 0d484
        if (ex) v52 = asuint(fmad(1.0631465f, asfloat(v47), asfloat(v52))); // 0d48c
        if (ex) v53 = v39; // 0d494
        if (ex) v66 = v39; // 0d498
        if (ex) v67 = v39; // 0d49c
        if (ex) v68 = v39; // 0d4a0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v48), asfloat(v52)), 0.0f); v47 = asuint(t.x); } // 0d4a4
        if (ex) v48 = asuint(fmul(fmad(asfloat(v44), 0.5f, 0.5f), 2.0f)); // 0d4b0
        if (ex) v52 = v39; // 0d4b8
        if (ex) v69 = v39; // 0d4bc
        if (ex) v70 = v39; // 0d4c0
        if (ex) v71 = v39; // 0d4c4
        if (ex) v48 = asuint(mul_legacy(asfloat(v45), asfloat(v48))); // 0d4c8
        if (ex) v73 = v39; // 0d4cc
        if (ex) v51 = asuint(mul_legacy(0.00032552084f, asfloat(v51))); // 0d4d0
        if (ex) v48 = asuint(mul_legacy(asfloat(v48), asfloat(v42))); // 0d4d8
        if (ex) v51 = m8 ? 0x3a800000u : v51; // 0d4dc
        if (ex) v52 = asuint(fmad(-0.044194173f, asfloat(v48), asfloat(v52))); // 0d4e8
        if (ex) v53 = asuint(fmad(-0.095090725f, asfloat(v48), asfloat(v53))); // 0d4f0
        if (ex) v63 = asuint(fmad(-0.157518f, asfloat(v48), asfloat(v63))); // 0d4f8
        if (ex) v65 = asuint(fmad(-0.22963966f, asfloat(v48), asfloat(v65))); // 0d500
        if (ex) v66 = asuint(fmad(-0.31029314f, asfloat(v48), asfloat(v66))); // 0d508
        if (ex) v67 = asuint(fmad(-0.3986559f, asfloat(v48), asfloat(v67))); // 0d510
        if (ex) v68 = asuint(fmad(-0.49410588f, asfloat(v48), asfloat(v68))); // 0d518
        if (ex) v69 = asuint(fmad(-0.5961513f, asfloat(v48), asfloat(v69))); // 0d520
        if (ex) v70 = asuint(fmad(-0.7043906f, asfloat(v48), asfloat(v70))); // 0d528
        if (ex) v71 = asuint(fmad(-0.9381556f, asfloat(v48), asfloat(v71))); // 0d530
        if (ex) v73 = asuint(fmad(-1.0631465f, asfloat(v48), asfloat(v73))); // 0d538
        m20 = ex && (asfloat(v52) > asfloat(v49)); // 0d544
        if (ex) v52 = v39; // 0d54c
        if (ex) v52 = asuint(fmad(-0.8184876f, asfloat(v48), asfloat(v52))); // 0d550
        m12 = ex && (asfloat(v53) > asfloat(v57)); // 0d55c
        if (ex) v53 = m20 ? 0x3f74afb1u : 0x0u; // 0d564
        if (ex) v49 = asuint(mul_legacy(asfloat(v53), asfloat(v49))); // 0d570
        vcc = ex && (asfloat(v63) > asfloat(v55)); // 0d578
        if (ex) v63 = m12 ? 0x3f67a822u : 0x0u; // 0d57c
        if (ex) v72 = asuint(fadd(asfloat(v63), asfloat(v53))); // 0d588
        if (ex) v49 = asuint(fmad(asfloat(v63), asfloat(v57), asfloat(v49))); // 0d58c
        m14 = ex && (asfloat(v65) > asfloat(v59)); // 0d594
        if (ex) v65 = vcc ? 0x3f57ace6u : 0x0u; // 0d59c
        if (ex) v72 = asuint(fadd(asfloat(v72), asfloat(v65))); // 0d5a8
        if (ex) v49 = asuint(fmad(asfloat(v65), asfloat(v55), asfloat(v49))); // 0d5ac
        m16 = ex && (asfloat(v66) > asfloat(v56)); // 0d5b4
        if (ex) v66 = m14 ? 0x3f453656u : 0x0u; // 0d5bc
        if (ex) v53 = asuint(fadd(asfloat(v72), asfloat(v66))); // 0d5c8
        if (ex) v49 = asuint(fmad(asfloat(v66), asfloat(v59), asfloat(v49))); // 0d5cc
        m18 = ex && (asfloat(v67) > asfloat(v61)); // 0d5d4
        if (ex) v67 = m16 ? 0x3f3090a1u : 0x0u; // 0d5dc
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v67))); // 0d5e8
        if (ex) v49 = asuint(fmad(asfloat(v67), asfloat(v56), asfloat(v49))); // 0d5ec
        m22 = ex && (asfloat(v68) > asfloat(v60)); // 0d5f4
        if (ex) v68 = m18 ? 0x3f19f1b0u : 0x0u; // 0d5fc
        if (ex) v57 = m22 ? 0x3f018247u : 0x0u; // 0d608
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v68))); // 0d614
        if (ex) v49 = asuint(fmad(asfloat(v68), asfloat(v61), asfloat(v49))); // 0d618
        m24 = ex && (asfloat(v69) > asfloat(v58)); // 0d620
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v57))); // 0d628
        if (ex) v49 = asuint(fmad(asfloat(v57), asfloat(v60), asfloat(v49))); // 0d62c
        if (ex) v55 = m24 ? 0x3ecec542u : 0x0u; // 0d630
        m26 = ex && (asfloat(v70) > asfloat(v64)); // 0d640
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v55))); // 0d648
        if (ex) v49 = asuint(fmad(asfloat(v55), asfloat(v58), asfloat(v49))); // 0d64c
        m28 = ex && (asfloat(v52) > asfloat(v62)); // 0d654
        if (ex) v52 = m26 ? 0x3e975a1eu : 0x0u; // 0d65c
        if (ex) v48 = m28 ? 0x3e39de64u : 0x0u; // 0d668
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v52))); // 0d674
        m30 = ex && (asfloat(v71) > asfloat(v54)); // 0d67c
        if (ex) v49 = asuint(fmad(asfloat(v52), asfloat(v64), asfloat(v49))); // 0d684
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v48))); // 0d688
        if (ex) v56 = m30 ? 0x3d7d5090u : 0x0u; // 0d68c
        if (ex) v49 = asuint(fmad(asfloat(v48), asfloat(v62), asfloat(v49))); // 0d698
        m32 = ex && (asfloat(v73) > asfloat(v47)); // 0d6a0
        if (ex) v53 = asuint(fadd(asfloat(v53), asfloat(v56))); // 0d6a8
        if (ex) v49 = asuint(fmad(asfloat(v56), asfloat(v54), asfloat(v49))); // 0d6ac
        if (ex) v57 = m32 ? 0xbd8152f0u : 0x0u; // 0d6b0
        if (ex) v52 = asuint(fadd(asfloat(v53), asfloat(v57))); // 0d6bc
        if (ex) v49 = asuint(fmad(asfloat(v57), asfloat(v47), asfloat(v49))); // 0d6c0
        if (ex) v48 = asuint(vmax(1e-05f, asfloat(v52))); // 0d6c4
        m34 = ex && ((0.0f < asfloat(v52)) || (0.0f > asfloat(v52))); // 0d6cc
        if (ex) v48 = asuint(rcp_(asfloat(v48))); // 0d6d4
        if (ex) v47 = asuint(fmad(asfloat(v48), fneg(asfloat(v49)), asfloat(v39))); // 0d6d8
        if (ex) v48 = asuint(rcp_(asfloat(v45))); // 0d6e0
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v46))); // 0d6e4
        if (ex) v47 = m34 ? v47 : 0x0u; // 0d6e8
        if (ex) v47 = asuint(saturate(mul_legacy(asfloat(v47), asfloat(v48)))); // 0d6f0
        if (ex) v47 = asuint(vmax(0.03125f, asfloat(v47))); // 0d6f8
        if (ex) v48 = asuint(mul_legacy(asfloat(v47), asfloat(v47))); // 0d700
        if (ex) v47 = asuint(saturate(mul_legacy(3.0f, asfloat(v47)))); // 0d704
        if (ex) v49 = asuint(vmin(0.0019531249f, asfloat(v48))); // 0d710
        if (ex) v52 = asuint(vmin(0.009042246f, asfloat(v48))); // 0d718
        if (ex) v53 = asuint(vmin(0.02481192f, asfloat(v48))); // 0d720
        if (ex) v54 = asuint(vmin(0.052734375f, asfloat(v48))); // 0d728
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v44))); // 0d730
        if (ex) v49 = asuint(saturate(fadd(-0.0009765625f, asfloat(v49)))); // 0d734
        if (ex) v52 = asuint(saturate(fadd(-0.0019531249f, asfloat(v52)))); // 0d740
        if (ex) v53 = asuint(saturate(fadd(-0.009042246f, asfloat(v53)))); // 0d74c
        if (ex) v54 = asuint(saturate(fadd(-0.02481192f, asfloat(v54)))); // 0d758
        if (ex) v49 = m20 ? 0x0u : v49; // 0d764
        if (ex) v52 = m12 ? 0x0u : v52; // 0d76c
        if (ex) v53 = vcc ? 0x0u : v53; // 0d774
        if (ex) v54 = m14 ? 0x0u : v54; // 0d77c
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 0d784
        if (ex) v51 = asuint(vmin(0.096281834f, asfloat(v48))); // 0d788
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 0d790
        if (ex) v52 = asuint(vmin(0.15892652f, asfloat(v48))); // 0d794
        if (ex) v51 = asuint(saturate(fadd(-0.052734375f, asfloat(v51)))); // 0d79c
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v53))); // 0d7a8
        if (ex) v53 = asuint(vmin(0.24414061f, asfloat(v48))); // 0d7ac
        if (ex) v52 = asuint(saturate(fadd(-0.096281834f, asfloat(v52)))); // 0d7b4
        if (ex) v51 = m16 ? 0x0u : v51; // 0d7c0
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v54))); // 0d7c8
        if (ex) v54 = asuint(vmin(0.35539636f, asfloat(v48))); // 0d7cc
        if (ex) v53 = asuint(saturate(fadd(-0.15892652f, asfloat(v53)))); // 0d7d4
        if (ex) v52 = m18 ? 0x0u : v52; // 0d7e0
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 0d7e8
        if (ex) v51 = asuint(vmin(0.4961661f, asfloat(v48))); // 0d7ec
        if (ex) v54 = asuint(saturate(fadd(-0.24414061f, asfloat(v54)))); // 0d7f4
        if (ex) v53 = m22 ? 0x0u : v53; // 0d800
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 0d808
        if (ex) v52 = asuint(vmin(0.66992193f, asfloat(v48))); // 0d80c
        if (ex) v51 = asuint(saturate(fadd(-0.35539636f, asfloat(v51)))); // 0d814
        if (ex) v54 = m24 ? 0x0u : v54; // 0d820
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v53))); // 0d828
        if (ex) v53 = asuint(vmin(0.8801359f, asfloat(v48))); // 0d82c
        if (ex) v52 = asuint(saturate(fadd(-0.4961661f, asfloat(v52)))); // 0d834
        if (ex) v51 = m26 ? 0x0u : v51; // 0d840
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v54))); // 0d848
        if (ex) v53 = asuint(saturate(fadd(-0.66992193f, asfloat(v53)))); // 0d84c
        if (ex) v54 = asuint(vmin(1.1302804f, asfloat(v48))); // 0d858
        if (ex) v52 = m28 ? 0x0u : v52; // 0d860
        if (ex) v48 = asuint(rcp_(asfloat(v48))); // 0d868
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 0d86c
        if (ex) v53 = m30 ? 0x0u : v53; // 0d870
        if (ex) v51 = asuint(saturate(fadd(-0.8801359f, asfloat(v54)))); // 0d878
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 0d884
        if (ex) v51 = m32 ? 0x0u : v51; // 0d888
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v53))); // 0d890
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 0d894
        if (ex) v48 = asuint(mul_legacy(asfloat(v49), asfloat(v48))); // 0d898
        if (ex) v49 = asuint(mul_legacy(asfloat(v48), asfloat(v50))); // 0d89c
        if (ex) v48 = m8 ? v49 : v48; // 0d8a0
        if (ex) v49 = asuint(mul_legacy(asfloat(v48), asfloat(v48))); // 0d8a8
        if (ex) v48 = asuint(fmad(asfloat(v48), -2.0f, 3.0f)); // 0d8ac
        if (ex) v48 = asuint(fmad(asfloat(v49), asfloat(v48), fneg(asfloat(v49)))); // 0d8b8
        if (ex) v49 = asuint(fmad(asfloat(v47), asfloat(v48), asfloat(v49))); // 0d8c0
    }
    live = live || j_0d8c4; j_0d8c4 = false; // 0d8c4
    if (live) {
        ex = m36; // 0d8c4
    }
    live = live || j_0d8c8; j_0d8c8 = false; // 0d8c8
    // ---- exchange first 2: v_readfirstlane at 0d8c8 (the test that all lanes' v49 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[2u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v49;
    GroupMemoryBarrierWithGroupSync();
    uint xf_2 = xval[(gi & ~63u) + min(xfirst[2u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s12 = xf_2; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 2) // 0d8c8
        if (ex) v47 = v49; // 0d8cc
        vcc = ex && (asfloat(s12) == asfloat(v49)); // 0d8d0
        m12 = vcc != ex; scc = m12; // 0d8d4
    }
    // ---- exchange count 7: s_bcnt1 of s[12:13] at 0d8d8. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m12) InterlockedAdd(xcount[7u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_7 = xcount[7u * 2u + (gi >> 6u)];
    if (live) {
        s12 = xc_7; scc = s12 != 0u; // s_bcnt1 over the console wave: exchange count 7 // 0d8d8
        j_0e004 = j_0e004 || (!scc); live = !(!scc); // 0d8dc
    }
    if (live) {
        if (ex) v40 = 0x1u ^ v40; // 0d8e8
        if (ex) v47 = 0x0u; // 0d8ec
        vcc = ex && (2.0f > asfloat(v45)); // 0d8f0
        m10 = m10 || vcc; scc = m10; // 0d8f4
        vcc = ex && m40; scc = vcc; // 0d8f8
        if (ex) v48 = m10 ? 0x1u : 0x0u; // 0d8fc
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v40, v36, v47), 0)); v36 = asuint(t.x); } // 0d908
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v41))); // 0d918
        if (ex) v36 = asuint(fract_(asfloat(v36))); // 0d91c
        if (ex) v40 = asuint(trunc_(asfloat(v36))); // 0d920
        if (ex) v36 = asuint(fsub(asfloat(v36), asfloat(v40))); // 0d924
        if (ex) v40 = asuint(sin_turns(asfloat(v36))); // 0d928
        if (ex) v41 = asuint(cos_turns(asfloat(v36))); // 0d92c
        j_0d9ac = j_0d9ac || (!vcc); live = !(!vcc); // 0d930
    }
    if (live) {
        if (ex) v36 = 0xffffffffu; // 0d934
        m10 = m10 != true; scc = m10; // 0d938
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 0d93c
        j_0d99c = j_0d99c || (!ex); live = !(!ex); // 0d940
    }
    if (live) {
        s20 = 0x92u; // 0d94c
        s21 = 0xc00000u; // 0d950
        s22 = 0x14000000u; // 0d958
        s23 = 0x0u; // 0d95c
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v38)), 0.0f); v47 = asuint(t.x); v48 = asuint(t.y); } // 0d964
        if (ex) v36 = asuint(fsub(asfloat(v39), asfloat(v47))); // 0d974
        if (ex) v43 = asuint(fmad(0.5f, asfloat(v43), asfloat(v48))); // 0d978
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v46))); // 0d980
        vcc = ex && (asfloat(v39) > asfloat(v43)); // 0d984
        m10 = ex && (!(2.0f < asfloat(v36))); // 0d988
        m10 = m10 || vcc; scc = m10; // 0d990
        if (ex) v36 = m10 ? 0xffffffffu : 0x0u; // 0d994
    }
    live = live || j_0d99c; j_0d99c = false; // 0d99c
    if (live) {
        ex = m24; // 0d99c
        vcc = ex && (0xffffffffu == v36); // 0d9a0
        if (ex) v48 = vcc ? 0x1u : 0x0u; // 0d9a4
    }
    live = live || j_0d9ac; j_0d9ac = false; // 0d9ac
    if (live) {
        if (ex) v36 = asuint(mul_legacy(asfloat(s51), 0.5f)); // 0d9b4
        if (ex) v43 = asuint(fadd(asfloat(s50), asfloat(s50))); // 0d9bc
        if (ex) v51 = asuint(mul_legacy(-0.125f, asfloat(s51))); // 0d9c4
        if (ex) v52 = asuint(mul_legacy(asfloat(s50), 0.5f)); // 0d9d0
        if (ex) v47 = asuint(fmad(asfloat(v35), asfloat(v40), asfloat(v38))); // 0d9d8
        if (ex) v36 = asuint(fmad(asfloat(v36), asfloat(v41), asfloat(v38))); // 0d9e0
        if (ex) v43 = asuint(fmad(asfloat(v43), asfloat(v40), asfloat(v37))); // 0d9e8
        if (ex) v50 = asuint(fmad(asfloat(v41), fneg(asfloat(s50)), asfloat(v37))); // 0d9f0
        s23 = 0x0u; // 0d9f8
        s22 = 0x18500000u; // 0d9fc
        s21 = 0xc00000u; // 0da04
        s20 = 0x3092u; // 0da0c
        if (ex) v52 = asuint(fmad(asfloat(v52), asfloat(v40), asfloat(v37))); // 0da10
        if (ex) v51 = asuint(fmad(asfloat(v51), asfloat(v41), asfloat(v38))); // 0da18
        m26 = ex; // 0da20
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v50), asfloat(v47)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v47 = asuint(t.x); } // 0da28
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v43), asfloat(v36)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v36 = asuint(t.x); } // 0da34
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v52), asfloat(v51)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v43 = asuint(t.x); } // 0da40
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v47))); // 0da50
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v43))); // 0da58
        if (ex) v47 = asuint(mul_legacy(0.33333334f, asfloat(v36))); // 0da5c
        ex = ex && (0x0u == v48); // 0da64
        j_0e000 = j_0e000 || (!ex); live = !(!ex); // 0da68
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v47)); // 0da6c
        if (ex) v43 = 0x0u; // 0da74
        m10 = m8 != true; scc = m10; // 0da78
        m10 = m10 || vcc; scc = m10; // 0da7c
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 0da80
        j_0dff8 = j_0dff8 || (!ex); live = !(!ex); // 0da84
    }
    if (live) {
        if (ex) v40 = asuint(mul_legacy(asfloat(v40), asfloat(v45))); // 0da88
        if (ex) v41 = asuint(mul_legacy(asfloat(v41), asfloat(v45))); // 0da8c
        if (ex) v43 = v37; // 0da98
        if (ex) v48 = v38; // 0da9c
        if (ex) v50 = asuint(mul_legacy(asfloat(s50), asfloat(v40))); // 0daa0
        if (ex) v40 = asuint(mul_legacy(asfloat(v40), asfloat(v35))); // 0daa4
        if (ex) v51 = asuint(mul_legacy(asfloat(s50), asfloat(v41))); // 0daa8
        if (ex) v35 = asuint(mul_legacy(asfloat(v41), asfloat(v35))); // 0daac
        s20 = 0x92u; // 0dab0
        if (ex) v41 = asuint(mul_legacy(0.9238795f, asfloat(v50))); // 0dab4
        if (ex) v52 = asuint(mul_legacy(0.38268343f, asfloat(v40))); // 0dabc
        if (ex) v53 = asuint(mul_legacy(0.9238795f, asfloat(v51))); // 0dac4
        if (ex) v54 = asuint(mul_legacy(0.9238795f, asfloat(v40))); // 0dacc
        if (ex) v55 = asuint(mul_legacy(0.92387974f, asfloat(v51))); // 0dad4
        if (ex) v41 = asuint(fmad(0.38268343f, asfloat(v51), fneg(asfloat(v41)))); // 0dadc
        if (ex) v52 = asuint(fmad(0.9238795f, asfloat(v35), asfloat(v52))); // 0dae8
        if (ex) v53 = asuint(fmad(0.38268343f, asfloat(v50), fneg(asfloat(v53)))); // 0daf0
        if (ex) v54 = asuint(fmad(-0.38268343f, asfloat(v35), fneg(asfloat(v54)))); // 0dafc
        s21 = 0xc00000u; // 0db08
        if (ex) v43 = asuint(fmad(0.081189886f, asfloat(v41), asfloat(v43))); // 0db10
        if (ex) v41 = v37; // 0db18
        if (ex) v48 = asuint(fmad(0.081189886f, asfloat(v52), asfloat(v48))); // 0db1c
        if (ex) v52 = v38; // 0db24
        s22 = 0x14000000u; // 0db28
        s23 = 0x0u; // 0db2c
        if (ex) v41 = asuint(fmad(0.17469282f, asfloat(v53), asfloat(v41))); // 0db30
        if (ex) v53 = v55; // 0db38
        if (ex) v52 = asuint(fmad(0.17469282f, asfloat(v54), asfloat(v52))); // 0db3c
        if (ex) v54 = asuint(mul_legacy(0.38268298f, asfloat(v35))); // 0db44
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v43), asfloat(v48)), 0.0f); v43 = asuint(t.x); } // 0db50
        if (ex) v56 = asuint(mul_legacy(0.3826839f, asfloat(v51))); // 0db5c
        if (ex) v53 = asuint(fmad(0.38268298f, asfloat(v50), asfloat(v53))); // 0db64
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v41), asfloat(v52)), 0.0f); v41 = asuint(t.x); } // 0db6c
        if (ex) v52 = v37; // 0db78
        if (ex) v48 = asuint(fmad(0.92387974f, asfloat(v40), fneg(asfloat(v54)))); // 0db7c
        if (ex) v54 = v38; // 0db88
        if (ex) v58 = asuint(mul_legacy(0.3826839f, asfloat(v40))); // 0db8c
        if (ex) v59 = v38; // 0db94
        if (ex) v52 = asuint(fmad(0.28937906f, asfloat(v53), asfloat(v52))); // 0db98
        if (ex) v53 = v37; // 0dba0
        if (ex) v54 = asuint(fmad(0.28937906f, asfloat(v48), asfloat(v54))); // 0dba4
        if (ex) v48 = asuint(fmad(-0.9238793f, asfloat(v50), fneg(asfloat(v56)))); // 0dbac
        if (ex) v58 = asuint(fmad(0.9238793f, asfloat(v35), fneg(asfloat(v58)))); // 0dbb8
        if (ex) v60 = asuint(mul_legacy(0.38268384f, asfloat(v51))); // 0dbc4
        if (ex) v61 = v37; // 0dbcc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v54)), 0.0f); v52 = asuint(t.x); } // 0dbd0
        if (ex) v53 = asuint(fmad(0.421875f, asfloat(v48), asfloat(v53))); // 0dbdc
        if (ex) v48 = asuint(mul_legacy(0.38268384f, asfloat(v40))); // 0dbe4
        if (ex) v59 = asuint(fmad(0.421875f, asfloat(v58), asfloat(v59))); // 0dbec
        if (ex) v54 = asuint(fmad(0.9238794f, asfloat(v50), fneg(asfloat(v60)))); // 0dbf4
        if (ex) v60 = asuint(mul_legacy(0.9238793f, asfloat(v40))); // 0dc00
        if (ex) v58 = asuint(mul_legacy(0.3826839f, asfloat(v50))); // 0dc08
        if (ex) v48 = asuint(fmad(-0.9238794f, asfloat(v35), fneg(asfloat(v48)))); // 0dc10
        if (ex) v62 = v38; // 0dc1c
        if (ex) v61 = asuint(fmad(0.5700449f, asfloat(v54), asfloat(v61))); // 0dc20
        if (ex) v57 = asuint(mul_legacy(0.92387974f, asfloat(v40))); // 0dc28
        if (ex) v51 = asuint(fmad(0.9238793f, asfloat(v51), fneg(asfloat(v58)))); // 0dc30
        if (ex) v58 = v37; // 0dc3c
        if (ex) v62 = asuint(fmad(0.5700449f, asfloat(v48), asfloat(v62))); // 0dc40
        if (ex) v60 = asuint(fmad(0.3826839f, asfloat(v35), asfloat(v60))); // 0dc48
        if (ex) v63 = v38; // 0dc50
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v53), asfloat(v59)), 0.0f); v53 = asuint(t.x); } // 0dc54
        if (ex) v58 = asuint(fmad(0.7323776f, asfloat(v51), asfloat(v58))); // 0dc60
        if (ex) v48 = asuint(fmad(-0.38268295f, asfloat(v50), fneg(asfloat(v55)))); // 0dc68
        if (ex) v54 = v37; // 0dc74
        if (ex) v51 = asuint(fmad(0.38268295f, asfloat(v35), fneg(asfloat(v57)))); // 0dc78
        if (ex) v55 = v38; // 0dc84
        if (ex) v35 = asuint(mul_legacy(0.9238793f, asfloat(v35))); // 0dc88
        if (ex) v63 = asuint(fmad(0.7323776f, asfloat(v60), asfloat(v63))); // 0dc90
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v57 = asuint(t.x); } // 0dc98
        if (ex) v56 = asuint(fmad(0.9238793f, asfloat(v50), asfloat(v56))); // 0dca4
        if (ex) v54 = asuint(fmad(0.90773046f, asfloat(v48), asfloat(v54))); // 0dcac
        if (ex) v55 = asuint(fmad(0.90773046f, asfloat(v51), asfloat(v55))); // 0dcb4
        if (ex) v35 = asuint(fmad(0.3826839f, asfloat(v40), fneg(asfloat(v35)))); // 0dcbc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v63)), 0.0f); v58 = asuint(t.x); } // 0dcc8
        if (ex) v37 = asuint(fmad(1.0952f, asfloat(v56), asfloat(v37))); // 0dcd4
        if (ex) v48 = v39; // 0dcdc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v54), asfloat(v55)), 0.0f); v40 = asuint(t.x); } // 0dce0
        if (ex) v38 = asuint(fmad(1.0952f, asfloat(v35), asfloat(v38))); // 0dcec
        if (ex) v50 = v39; // 0dcf4
        if (ex) v51 = v39; // 0dcf8
        if (ex) v56 = v39; // 0dcfc
        if (ex) v36 = asuint(mul_legacy(0.00032552084f, asfloat(v36))); // 0dd00
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v37), asfloat(v38)), 0.0f); v35 = asuint(t.x); } // 0dd08
        if (ex) v37 = asuint(fmul(fmad(asfloat(v44), 0.5f, 0.5f), 2.0f)); // 0dd14
        if (ex) v38 = v39; // 0dd1c
        if (ex) v36 = m8 ? 0x3a800000u : v36; // 0dd20
        if (ex) v37 = asuint(mul_legacy(asfloat(v45), asfloat(v37))); // 0dd2c
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v42))); // 0dd30
        if (ex) v42 = v39; // 0dd34
        if (ex) v38 = asuint(fmad(-0.081189886f, asfloat(v37), asfloat(v38))); // 0dd38
        if (ex) v42 = asuint(fmad(-0.17469282f, asfloat(v37), asfloat(v42))); // 0dd40
        if (ex) v48 = asuint(fmad(-0.28937906f, asfloat(v37), asfloat(v48))); // 0dd48
        if (ex) v50 = asuint(fmad(-0.421875f, asfloat(v37), asfloat(v50))); // 0dd50
        if (ex) v51 = asuint(fmad(-0.5700449f, asfloat(v37), asfloat(v51))); // 0dd58
        if (ex) v56 = asuint(fmad(-1.0952f, asfloat(v37), asfloat(v56))); // 0dd60
        m12 = ex && (asfloat(v38) > asfloat(v43)); // 0dd6c
        if (ex) v38 = v39; // 0dd74
        vcc = ex && (asfloat(v42) > asfloat(v41)); // 0dd7c
        if (ex) v42 = m12 ? 0x3f6b3724u : 0x0u; // 0dd80
        if (ex) v38 = asuint(fmad(-0.7323776f, asfloat(v37), asfloat(v38))); // 0dd8c
        if (ex) v54 = vcc ? 0x3f534755u : 0x0u; // 0dd94
        m14 = ex && (asfloat(v48) > asfloat(v52)); // 0dda4
        if (ex) v48 = v39; // 0ddac
        if (ex) v55 = m14 ? 0x3f35eb41u : 0x0u; // 0ddb0
        if (ex) v48 = asuint(fmad(-0.90773046f, asfloat(v37), asfloat(v48))); // 0ddbc
        m10 = ex && (asfloat(v50) > asfloat(v53)); // 0ddc8
        if (ex) v50 = asuint(fadd(asfloat(v54), asfloat(v42))); // 0ddd0
        if (ex) v42 = asuint(mul_legacy(asfloat(v42), asfloat(v43))); // 0ddd4
        if (ex) v50 = asuint(fadd(asfloat(v50), asfloat(v55))); // 0ddd8
        if (ex) v42 = asuint(fmad(asfloat(v54), asfloat(v41), asfloat(v42))); // 0dddc
        m16 = ex && (asfloat(v51) > asfloat(v57)); // 0dde4
        if (ex) v51 = m10 ? 0x3f140000u : 0x0u; // 0ddec
        if (ex) v42 = asuint(fmad(asfloat(v55), asfloat(v52), asfloat(v42))); // 0ddf8
        m18 = ex && (asfloat(v38) > asfloat(v58)); // 0de00
        if (ex) v38 = m16 ? 0x3edc2314u : 0x0u; // 0de08
        if (ex) v43 = asuint(fadd(asfloat(v50), asfloat(v51))); // 0de14
        m20 = ex && (asfloat(v48) > asfloat(v40)); // 0de1c
        if (ex) v42 = asuint(fmad(asfloat(v51), asfloat(v53), asfloat(v42))); // 0de24
        if (ex) v37 = m18 ? 0x3e8905ceu : 0x0u; // 0de28
        if (ex) v41 = asuint(fadd(asfloat(v43), asfloat(v38))); // 0de34
        if (ex) v43 = m20 ? 0x3dbcf7d0u : 0x0u; // 0de38
        m22 = ex && (asfloat(v56) > asfloat(v35)); // 0de48
        if (ex) v42 = asuint(fmad(asfloat(v38), asfloat(v57), asfloat(v42))); // 0de50
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v37))); // 0de54
        if (ex) v48 = m22 ? 0xbdc2f830u : 0x0u; // 0de58
        if (ex) v42 = asuint(fmad(asfloat(v37), asfloat(v58), asfloat(v42))); // 0de64
        if (ex) v41 = asuint(fadd(asfloat(v41), asfloat(v43))); // 0de68
        if (ex) v42 = asuint(fmad(asfloat(v43), asfloat(v40), asfloat(v42))); // 0de6c
        if (ex) v38 = asuint(fadd(asfloat(v41), asfloat(v48))); // 0de70
        if (ex) v42 = asuint(fmad(asfloat(v48), asfloat(v35), asfloat(v42))); // 0de74
        if (ex) v35 = asuint(rcp_(asfloat(v45))); // 0de78
        if (ex) v37 = asuint(vmax(1e-05f, asfloat(v38))); // 0de7c
        m24 = ex && ((0.0f < asfloat(v38)) || (0.0f > asfloat(v38))); // 0de84
        if (ex) v37 = asuint(rcp_(asfloat(v37))); // 0de8c
        if (ex) v39 = asuint(fmad(fneg(asfloat(v42)), asfloat(v37), asfloat(v39))); // 0de90
        if (ex) v37 = asuint(mul_legacy(asfloat(v39), asfloat(v46))); // 0de98
        if (ex) v37 = m24 ? v37 : 0x0u; // 0de9c
        if (ex) v35 = asuint(saturate(mul_legacy(asfloat(v37), asfloat(v35)))); // 0dea4
        if (ex) v35 = asuint(vmax(0.03125f, asfloat(v35))); // 0deac
        if (ex) v37 = asuint(mul_legacy(asfloat(v35), asfloat(v35))); // 0deb4
        if (ex) v35 = asuint(saturate(mul_legacy(3.0f, asfloat(v35)))); // 0deb8
        if (ex) v38 = asuint(vmin(0.0065917973f, asfloat(v37))); // 0dec4
        if (ex) v39 = asuint(vmin(0.030517584f, asfloat(v37))); // 0decc
        if (ex) v40 = asuint(vmin(0.08374024f, asfloat(v37))); // 0ded4
        if (ex) v41 = asuint(vmin(0.17797852f, asfloat(v37))); // 0dedc
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v44))); // 0dee4
        if (ex) v38 = asuint(saturate(fadd(-0.0009765625f, asfloat(v38)))); // 0dee8
        if (ex) v39 = asuint(saturate(fadd(-0.0065917973f, asfloat(v39)))); // 0def4
        if (ex) v40 = asuint(saturate(fadd(-0.030517584f, asfloat(v40)))); // 0df00
        if (ex) v41 = asuint(saturate(fadd(-0.08374024f, asfloat(v41)))); // 0df0c
        if (ex) v38 = m12 ? 0x0u : v38; // 0df18
        if (ex) v39 = vcc ? 0x0u : v39; // 0df20
        if (ex) v40 = m14 ? 0x0u : v40; // 0df28
        if (ex) v41 = m10 ? 0x0u : v41; // 0df30
        if (ex) v36 = asuint(fadd(asfloat(v38), asfloat(v36))); // 0df38
        if (ex) v38 = asuint(vmin(0.32495117f, asfloat(v37))); // 0df3c
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v39))); // 0df44
        if (ex) v39 = asuint(vmin(0.53637695f, asfloat(v37))); // 0df48
        if (ex) v38 = asuint(saturate(fadd(-0.17797852f, asfloat(v38)))); // 0df50
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v40))); // 0df5c
        if (ex) v40 = asuint(vmin(0.8239746f, asfloat(v37))); // 0df60
        if (ex) v39 = asuint(saturate(fadd(-0.32495117f, asfloat(v39)))); // 0df68
        if (ex) v38 = m16 ? 0x0u : v38; // 0df74
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v41))); // 0df7c
        if (ex) v40 = asuint(saturate(fadd(-0.53637695f, asfloat(v40)))); // 0df80
        if (ex) v41 = asuint(vmin(1.1994629f, asfloat(v37))); // 0df8c
        if (ex) v39 = m18 ? 0x0u : v39; // 0df94
        if (ex) v37 = asuint(rcp_(asfloat(v37))); // 0df9c
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v38))); // 0dfa0
        if (ex) v40 = m20 ? 0x0u : v40; // 0dfa4
        if (ex) v38 = asuint(saturate(fadd(-0.8239746f, asfloat(v41)))); // 0dfac
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v39))); // 0dfb8
        if (ex) v38 = m22 ? 0x0u : v38; // 0dfbc
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v40))); // 0dfc4
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v38))); // 0dfc8
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v37))); // 0dfcc
        if (ex) v37 = asuint(mul_legacy(asfloat(v36), asfloat(v47))); // 0dfd0
        if (ex) v36 = m8 ? v37 : v36; // 0dfd4
        if (ex) v43 = asuint(mul_legacy(asfloat(v36), asfloat(v36))); // 0dfdc
        if (ex) v36 = asuint(fmad(asfloat(v36), -2.0f, 3.0f)); // 0dfe0
        if (ex) v36 = asuint(fmad(asfloat(v43), asfloat(v36), fneg(asfloat(v43)))); // 0dfec
        if (ex) v43 = asuint(fmad(asfloat(v35), asfloat(v36), asfloat(v43))); // 0dff4
    }
    live = live || j_0dff8; j_0dff8 = false; // 0dff8
    if (live) {
        ex = m28; // 0dff8
        if (ex) v47 = v43; // 0dffc
    }
    live = live || j_0e000; j_0e000 = false; // 0e000
    if (live) {
        ex = m26; // 0e000
    }
    live = live || j_0e004; j_0e004 = false; // 0e004
    if (live) {
        if (ex) v35 = 0x3f800000u; // 0e004
        if (ex) v36 = 0x0u; // 0e008
        vcc = ex && m72; scc = vcc; // 0e00c
        j_0e060 = j_0e060 || (!vcc); live = !(!vcc); // 0e010
    }
    if (live) {
        if (ex) v12 = asuint(vmin(vmin(asfloat(v12), asfloat(v13)), asfloat(v14))); // 0e014
        if (ex) v13 = uint(int(asfloat(s71))); // 0e01c
        if (ex) v12 = asuint(vmin(1.0f, asfloat(v12))); // 0e020
        s8 = v13; // v_readfirstlane: this lane (made from scalars) // 0e024
        if (ex) v13 = asuint(vmin(asfloat(v12), asfloat(v34))); // 0e028
        scc = s8 == 0x3u; // 0e02c
        m8 = scc ? ex : false; // 0e030
        if (ex) v12 = m8 ? v12 : v13; // 0e034
        s8 = 0x41855556u; // 0e03c
        if (ex) v13 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -7.0f))); // 0e044
        if (ex) v35 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -6.0f))); // 0e050
        if (ex) v36 = asuint(mul_legacy(asfloat(v13), asfloat(v13))); // 0e05c
    }
    live = live || j_0e060; j_0e060 = false; // 0e060
    if (live) {
        if (ex) v12 = asuint(saturate(fadd(asfloat(v36), asfloat(v49)))); // 0e060
        if (ex) v13 = asuint(saturate(fadd(asfloat(v36), 1.0f))); // 0e068
        if (ex) v14 = asuint(saturate(fadd(asfloat(v36), asfloat(v47)))); // 0e070
        if (ex) v39 = asuint(mul_legacy(asfloat(v13), asfloat(v12))); // 0e078
        if (ex) v52 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 0e07c
    }
    live = live || j_0e080; j_0e080 = false; // 0e080
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0e080
        j_0e0d4 = j_0e0d4 || (!ex); live = !(!ex); // 0e084
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 0e094
        if (ex) v13 = asuint(mul_legacy(asfloat(s9), asfloat(v25))); // 0e0a0
        if (ex) v13 = asuint(fmad(asfloat(s8), asfloat(v26), asfloat(v13))); // 0e0a4
        if (ex) v13 = asuint(fmad(asfloat(s10), asfloat(v24), asfloat(v13))); // 0e0a8
        if (ex) v12 = asuint(saturate(mul_legacy(5.0f, asfloat(v13)))); // 0e0ac
        if (ex) v13 = asuint(fadd(fmul(-2.0f, asfloat(v12)), 3.0f)); // 0e0b8
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v12))); // 0e0c0
        if (ex) v14 = asuint(saturate(fmad(fneg(asfloat(v12)), asfloat(v13), 1.0f))); // 0e0c4
        if (ex) v39 = asuint(mul_legacy(asfloat(v14), asfloat(v39))); // 0e0cc
        if (ex) v52 = asuint(mul_legacy(asfloat(v14), asfloat(v52))); // 0e0d0
    }
    live = live || j_0e0d4; j_0e0d4 = false; // 0e0d4
    if (live) {
        ex = m2; // 0e0d4
        vcc = ex && (0.0001f < asfloat(v39)); // 0e0d8
        m2 = ex && (0.0001f < asfloat(v52)); // 0e0e0
        if (ex) v12 = asuint(mul_legacy(asfloat(v39), asfloat(v22))); // 0e0ec
        if (ex) v13 = asuint(mul_legacy(asfloat(v52), asfloat(v22))); // 0e0f0
        vcc = vcc || m2; scc = vcc; // 0e0f4
        if (ex) v13 = vcc ? v13 : v52; // 0e0f8
        if (ex) v22 = vcc ? v12 : v39; // 0e0fc
        m2 = ex && (0.0001f < asfloat(v13)); // 0e100
        vcc = ex && (0.0001f < asfloat(v22)); // 0e10c
        m2 = vcc || m2; scc = m2; // 0e114
        { bool t = m2; m28 = ex; ex = ex && t; scc = ex; } // 0e118
        j_1045c = j_1045c || (!ex); live = !(!ex); // 0e11c
    }
    if (live) {
        if (ex) v12 = asuint(fsub(1.0f, asfloat(v35))); // 0e120
        vcc = ex && !m56; scc = vcc; // 0e124
        j_0e4f0 = j_0e4f0 || (!vcc); live = !(!vcc); // 0e128
    }
    if (live) {
        if (ex) v14 = m68 ? 0x0u : v12; // 0e12c
        scc = s77 == 0x0u; // 0e134
        j_0e4b8 = j_0e4b8 || (!scc); live = !(!scc); // 0e138
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 0e148
        if (ex) v34 = s2 + v30; // 0e154
        if (ex) v35 = s3 + v5; // 0e158
        m2 = ex; // 0e15c
        if (ex) v34 = asuint(float(v34)); // 0e160
        if (ex) v35 = asuint(float(v35)); // 0e164
        if (ex) v34 = asuint(mul_legacy(0.33333334f, asfloat(v34))); // 0e168
        if (ex) v35 = asuint(mul_legacy(0.33333334f, asfloat(v35))); // 0e170
        if (ex) v36 = asuint(fract_(asfloat(v34))); // 0e178
        vcc = ex && (asfloat(v34) >= fneg(asfloat(v34))); // 0e17c
        if (ex) v34 = vcc ? asuint(asfloat(v36)) : asuint(fneg(asfloat(v36))); // 0e184
        if (ex) v36 = asuint(fract_(asfloat(v35))); // 0e18c
        vcc = ex && (asfloat(v35) >= fneg(asfloat(v35))); // 0e190
        if (ex) v34 = asuint(mul_legacy(3.0f, asfloat(v34))); // 0e198
        if (ex) v35 = vcc ? asuint(asfloat(v36)) : asuint(fneg(asfloat(v36))); // 0e1a0
        if (ex) v34 = asuint(fmad(9.0f, asfloat(v35), asfloat(v34))); // 0e1a8
        if (ex) v34 = uint(int(asfloat(v34))); // 0e1b0
        if (ex) v34 = s88 + v34; // 0e1b4
        if (ex) v35 = mul_hi_u32(0x38e38e39u, v34); // 0e1b8
        if (ex) v35 = v35 >> (0x1u & 31u); // 0e1c4
        if (ex) v35 = (v35 << (0x3u & 31u)) + v35; // 0e1c8
        if (ex) v35 = v34 - v35; // 0e1d0
        if (ex) v34 = 0x3f666666u; // 0e1d4
        ex = ex && (0x0u != v35); // 0e1dc
        if (ex) v34 = (v35 << (0x2u & 31u)) + 0x1cu; // 0e1e0
        if (ex) v34 = 0x1cu & v34; // 0e1e8
        if (ex) v34 = bfe_u32(0x18476352u, v34, 0x4u); // 0e1ec
        if (ex) v34 = asuint(float(v34 & 0xffu)); // 0e1f8
        if (ex) v34 = asuint(mul_legacy(0.1f, asfloat(v34))); // 0e1fc
        ex = m2; // 0e204
        if (ex) v35 = asuint(mul_legacy(0.5f, asfloat(v34))); // 0e208
        if (ex) v36 = asuint(float(v30)); // 0e20c
        if (ex) v43 = v5 >> (0x1u & 31u); // 0e220
        if (ex) v35 = asuint(trunc_(asfloat(v35))); // 0e224
        if (ex) v38 = v36; // 0e228
        if (ex) v41 = v36; // 0e22c
        if (ex) v30 = v30 >> (0x1u & 31u); // 0e230
        if (ex) v34 = asuint(fmad(asfloat(v34), 0.5f, fneg(asfloat(v35)))); // 0e234
        if (ex) v35 = asuint(float(v5)); // 0e23c
        if (ex) v37 = asuint(cos_turns(asfloat(v34))); // 0e240
        if (ex) v40 = v35; // 0e244
        if (ex) v39 = v35; // 0e248
        if (ex) v34 = asuint(sin_turns(asfloat(v34))); // 0e24c
        if (ex) v40 = asuint(fmad(1.05f, asfloat(v37), asfloat(v40))); // 0e250
        if (ex) v38 = asuint(fmad(-1.05f, asfloat(v37), asfloat(v38))); // 0e258
        if (ex) v36 = asuint(fmad(1.05f, asfloat(v37), asfloat(v36))); // 0e260
        if (ex) v39 = asuint(fmad(1.05f, asfloat(v34), asfloat(v39))); // 0e268
        if (ex) v41 = asuint(fmad(1.05f, asfloat(v34), asfloat(v41))); // 0e270
        if (ex) v35 = asuint(fmad(-1.05f, asfloat(v34), asfloat(v35))); // 0e278
        if (ex) v34 = uint(asfloat(v38)); // 0e280
        if (ex) v38 = uint(asfloat(v40)); // 0e284
        if (ex) v37 = uint(asfloat(v39)); // 0e288
        if (ex) v39 = uint(asfloat(v41)); // 0e28c
        if (ex) v36 = uint(asfloat(v36)); // 0e290
        if (ex) v35 = uint(asfloat(v35)); // 0e294
        if (ex) v38 = v38 >> (0x1u & 31u); // 0e298
        if (ex) v37 = v37 >> (0x1u & 31u); // 0e29c
        if (ex) v39 = v39 >> (0x1u & 31u); // 0e2a0
        if (ex) v34 = v34 >> (0x1u & 31u); // 0e2a4
        if (ex) v35 = v35 >> (0x1u & 31u); // 0e2a8
        if (ex) v36 = v36 >> (0x1u & 31u); // 0e2ac
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v34, v37), 0)); v40 = asuint(t.x); } // 0e2b4
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v39, v38), 0)); v41 = asuint(t.x); } // 0e2c0
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v36, v35), 0)); v42 = asuint(t.x); } // 0e2cc
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v39, v38), 0)); v38 = asuint(t.x); } // 0e2d8
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v34, v35), 0)); v39 = asuint(t.x); } // 0e2e4
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v37), 0)); v37 = asuint(t.x); } // 0e2f0
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v36, v35), 0)); v36 = asuint(t.x); } // 0e2fc
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v34, v35), 0)); v34 = asuint(t.x); } // 0e308
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v43), 0)); v30 = asuint(t.x); } // 0e314
        if (ex) v40 = asuint(rcp_(abs(asfloat(v40)))); // 0e324
        if (ex) v35 = asuint(rcp_(abs(asfloat(v41)))); // 0e330
        if (ex) v43 = bfe_u32(v37, 0xdu, 0x1u); // 0e33c
        if (ex) v44 = bfe_u32(v36, 0xdu, 0x1u); // 0e348
        if (ex) v36 = asuint(float(v36 & 0xffu)); // 0e350
        if (ex) v45 = bfe_u32(v34, 0xdu, 0x1u); // 0e358
        if (ex) v41 = asuint(rcp_(abs(asfloat(v42)))); // 0e360
        if (ex) v40 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v40), 1.0f)); // 0e368
        if (ex) v42 = asuint(float(v38 & 0xffu)); // 0e370
        if (ex) v38 = bfe_u32(v38, 0xdu, 0x1u); // 0e374
        if (ex) v43 = asuint(float(v43 & 0xffu)); // 0e37c
        if (ex) v35 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v35), 1.0f)); // 0e380
        if (ex) v39 = asuint(rcp_(abs(asfloat(v39)))); // 0e388
        m8 = ex && (0.075f > abs(asfloat(v40))); // 0e390
        if (ex) v38 = asuint(float(v38 & 0xffu)); // 0e39c
        if (ex) v40 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v41), 1.0f)); // 0e3a0
        m2 = ex && (0.075f > abs(asfloat(v35))); // 0e3a8
        if (ex) v35 = asuint(float(v37 & 0xffu)); // 0e3b4
        if (ex) v37 = asuint(mul_legacy(0.003921569f, asfloat(v42))); // 0e3b8
        if (ex) v41 = m8 ? 0x3f800000u : 0x0u; // 0e3c0
        if (ex) v38 = asuint(fadd(asfloat(v43), asfloat(v38))); // 0e3c8
        if (ex) v42 = m2 ? 0x3f800000u : 0x0u; // 0e3cc
        m2 = ex && (0.075f > abs(asfloat(v40))); // 0e3d4
        if (ex) v33 = asuint(fmad(fneg(abs(asfloat(v33))), asfloat(v39), 1.0f)); // 0e3e0
        if (ex) v35 = asuint(mul_legacy(0.003921569f, asfloat(v35))); // 0e3e8
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v37))); // 0e3f0
        if (ex) v39 = asuint(fadd(asfloat(v41), asfloat(v42))); // 0e3f4
        if (ex) v40 = m2 ? 0x3f800000u : 0x0u; // 0e3f8
        m2 = ex && (0.075f > abs(asfloat(v33))); // 0e400
        if (ex) v43 = asuint(float(v44 & 0xffu)); // 0e40c
        if (ex) v33 = asuint(float(v34 & 0xffu)); // 0e410
        if (ex) v34 = asuint(mul_legacy(0.003921569f, asfloat(v36))); // 0e414
        if (ex) v36 = asuint(mul_legacy(asfloat(v37), asfloat(v42))); // 0e41c
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v35))); // 0e420
        if (ex) v37 = m2 ? 0x3f800000u : 0x0u; // 0e424
        if (ex) v39 = asuint(fadd(asfloat(v39), asfloat(v40))); // 0e42c
        if (ex) v42 = v30 >> (0xdu & 31u); // 0e434
        if (ex) v44 = asuint(float(v45 & 0xffu)); // 0e438
        if (ex) v38 = asuint(fadd(asfloat(v38), asfloat(v43))); // 0e43c
        if (ex) v30 = asuint(float(v30 & 0xffu)); // 0e440
        if (ex) v33 = asuint(mul_legacy(0.003921569f, asfloat(v33))); // 0e444
        if (ex) v36 = asuint(fmad(asfloat(v35), asfloat(v41), asfloat(v36))); // 0e44c
        if (ex) v35 = asuint(fadd(asfloat(v39), asfloat(v37))); // 0e450
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v34))); // 0e454
        if (ex) v39 = 0x1u & v42; // 0e458
        if (ex) v38 = asuint(fadd(asfloat(v38), asfloat(v44))); // 0e45c
        if (ex) v30 = asuint(mul_legacy(0.003921569f, asfloat(v30))); // 0e460
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v33))); // 0e468
        if (ex) v36 = asuint(fmad(asfloat(v34), asfloat(v40), asfloat(v36))); // 0e46c
        if (ex) v41 = asuint(rcp_(asfloat(v35))); // 0e470
        vcc = ex && (0x1u == v39); // 0e474
        m2 = ex && (0.0f < asfloat(v38)); // 0e478
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v30))); // 0e480
        if (ex) v36 = asuint(fmad(asfloat(v33), asfloat(v37), asfloat(v36))); // 0e484
        vcc = vcc || m2; scc = vcc; // 0e488
        m2 = ex && (0.0f == asfloat(v35)); // 0e48c
        if (ex) v30 = vcc ? 0x0u : v30; // 0e494
        if (ex) v33 = asuint(mul_legacy(asfloat(v36), asfloat(v41))); // 0e49c
        if (ex) v30 = m2 ? v30 : v33; // 0e4a0
        if (ex) v14 = asuint(saturate(fadd(asfloat(v30), asfloat(v14)))); // 0e4a8
        if (ex) v14 = vcc ? v30 : v14; // 0e4b0
        j_0e4e8 = j_0e4e8 || (true); live = !(true); // 0e4b4
    }
    live = live || j_0e4b8; j_0e4b8 = false; // 0e4b8
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v5), 0)); v30 = asuint(t.x); } // 0e4c4
        if (ex) v30 = asuint(float(v30 & 0xffu)); // 0e4d4
        if (ex) v30 = asuint(mul_legacy(0.003921569f, asfloat(v30))); // 0e4d8
        if (ex) v14 = asuint(saturate(fmad(asfloat(v30), asfloat(v30), asfloat(v14)))); // 0e4e0
    }
    live = live || j_0e4e8; j_0e4e8 = false; // 0e4e8
    if (live) {
        if (ex) v22 = asuint(mul_legacy(asfloat(v14), asfloat(v22))); // 0e4e8
        if (ex) v13 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 0e4ec
    }
    live = live || j_0e4f0; j_0e4f0 = false; // 0e4f0
    if (live) {
        vcc = ex && (0.0001f < asfloat(v22)); // 0e4f0
        m2 = ex && (0.0001f < asfloat(v13)); // 0e4f8
        m2 = vcc || m2; scc = m2; // 0e504
        { bool t = m2; m30 = ex; ex = ex && t; scc = ex; } // 0e508
        j_1045c = j_1045c || (!ex); live = !(!ex); // 0e50c
    }
    if (live) {
        if (ex) v14 = v27 >> (0x3u & 31u); // 0e520
        if (ex) v30 = 0x3u & v27; // 0e524
        if (ex) v13 = asuint(saturate(fadd(fmul(asfloat(v12), -2.0f), 1.0f))); // 0e528
        if (ex) v12 = asuint(mul_legacy(asfloat(v26), asfloat(v16))); // 0e530
        if (ex) v14 = 0x1u & v14; // 0e534
        vcc = ex && (0x1u == v30); // 0e538
        m2 = ex && (0.0f == asfloat(v13)); // 0e53c
        if (ex) v30 = asuint(mul_legacy(asfloat(v24), asfloat(v16))); // 0e544
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0e54c
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 0e554
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 0e55c
        m8 = ex && (0x1u == v14); // 0e568
        if (ex) v14 = asuint(mul_legacy(asfloat(v25), asfloat(v16))); // 0e570
        m10 = vcc || m8; scc = m10; // 0e574
        vcc = m10 && m2; scc = vcc; // 0e578
        if (ex) v17 = asuint(fmad(asfloat(s19), asfloat(v12), asfloat(v17))); // 0e580
        if (ex) v18 = asuint(fmad(asfloat(s19), asfloat(v14), asfloat(v18))); // 0e584
        if (ex) v19 = asuint(fmad(asfloat(s19), asfloat(v30), asfloat(v19))); // 0e588
        scc = s20 != 0x0u; // 0e58c
        m32 = scc ? ex : false; // 0e590
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0e594
        j_0e5b8 = j_0e5b8 || (!ex); live = !(!ex); // 0e598
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 0e5a8
        if (ex) v12 = s15; // 0e5b4
    }
    live = live || j_0e5b8; j_0e5b8 = false; // 0e5b8
    if (live) {
        ex = m10 && !ex; scc = ex; // 0e5b8
        j_0e5e0 = j_0e5e0 || (!ex); live = !(!ex); // 0e5bc
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 0e5cc
        if (ex) v12 = asuint(fmad(asfloat(s15), asfloat(v13), asfloat(s17))); // 0e5d8
    }
    live = live || j_0e5e0; j_0e5e0 = false; // 0e5e0
    if (live) {
        ex = m10; // 0e5e0
        if (ex) v33 = s16; // 0e5e4
        if (ex) v14 = s18; // 0e5e8
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0e5ec
        j_0e610 = j_0e610 || (!ex); live = !(!ex); // 0e5f0
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 0e600
        if (ex) v14 = s15; // 0e60c
    }
    live = live || j_0e610; j_0e610 = false; // 0e610
    if (live) {
        ex = m10 && !ex; scc = ex; // 0e610
        j_0e634 = j_0e634 || (!ex); live = !(!ex); // 0e614
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 0e624
        if (ex) v14 = asuint(fmad(asfloat(s15), asfloat(v13), asfloat(v14))); // 0e630
    }
    live = live || j_0e634; j_0e634 = false; // 0e634
    if (live) {
        ex = m10; // 0e634
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0e644
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0e64c
        j_0e65c = j_0e65c || (!ex); live = !(!ex); // 0e650
    }
    if (live) {
        if (ex) v30 = s18; // 0e658
    }
    live = live || j_0e65c; j_0e65c = false; // 0e65c
    if (live) {
        ex = m10 && !ex; scc = ex; // 0e65c
        j_0e670 = j_0e670 || (!ex); live = !(!ex); // 0e660
    }
    if (live) {
        if (ex) v30 = asuint(fmad(asfloat(s17), asfloat(v13), asfloat(s16))); // 0e668
    }
    live = live || j_0e670; j_0e670 = false; // 0e670
    if (live) {
        ex = m10; // 0e670
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 0e674
        j_0e69c = j_0e69c || (!ex); live = !(!ex); // 0e678
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 0e68c
        if (ex) v34 = s15; // 0e698
    }
    live = live || j_0e69c; j_0e69c = false; // 0e69c
    if (live) {
        ex = m10 && !ex; scc = ex; // 0e69c
        j_0e6c8 = j_0e6c8 || (!ex); live = !(!ex); // 0e6a0
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 0e6b4
        if (ex) v34 = asuint(fmad(asfloat(s15), asfloat(v13), asfloat(v33))); // 0e6c0
    }
    live = live || j_0e6c8; j_0e6c8 = false; // 0e6c8
    if (live) {
        ex = m10; // 0e6c8
        m10 = m2 != true; scc = m10; // 0e6cc
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 0e6d0
        j_0e738 = j_0e738 || (!ex); live = !(!ex); // 0e6d4
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 0e6e4
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 0e6ec
        if (ex) v33 = asuint(fsub(asfloat(s17), asfloat(s16))); // 0e6f8
        if (ex) v35 = asuint(fsub(asfloat(v16), asfloat(s16))); // 0e700
        if (ex) v36 = asuint(fsub(asfloat(s18), asfloat(v30))); // 0e704
        if (ex) v37 = asuint(fsub(asfloat(s19), asfloat(v34))); // 0e708
        if (ex) v38 = asuint(fsub(asfloat(s15), asfloat(v14))); // 0e70c
        if (ex) v33 = asuint(rcp_(asfloat(v33))); // 0e710
        if (ex) v33 = asuint(saturate(mul_legacy(asfloat(v35), asfloat(v33)))); // 0e714
        if (ex) v35 = asuint(fadd(fmul(-2.0f, asfloat(v33)), 3.0f)); // 0e71c
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v33))); // 0e724
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v35))); // 0e728
        if (ex) v30 = asuint(fmad(asfloat(v33), asfloat(v36), asfloat(v30))); // 0e72c
        if (ex) v34 = asuint(fmad(asfloat(v37), asfloat(v33), asfloat(v34))); // 0e730
        if (ex) v14 = asuint(fmad(asfloat(v38), asfloat(v33), asfloat(v14))); // 0e734
    }
    live = live || j_0e738; j_0e738 = false; // 0e738
    if (live) {
        ex = m10; // 0e738
        if (ex) v33 = 0x3f666666u; // 0e73c
        m8 = m8 != true; scc = m8; // 0e744
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0e74c
        j_0e770 = j_0e770 || (!ex); live = !(!ex); // 0e750
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 0e760
        if (ex) v33 = s8; // 0e76c
    }
    live = live || j_0e770; j_0e770 = false; // 0e770
    if (live) {
        ex = m16; // 0e770
        if (ex) v27 = v27 >> (0x6u & 31u); // 0e774
        if (ex) v27 = 0x1u & v27; // 0e778
        m8 = ex && (0x1u == v27); // 0e77c
        m8 = m8 || vcc; scc = m8; // 0e784
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 0e788
        j_0e7cc = j_0e7cc || (!ex); live = !(!ex); // 0e78c
    }
    if (live) {
        if (ex) v27 = asuint(mul_legacy(asfloat(v21), asfloat(v25))); // 0e790
        s8 = 0x3ba3d70au; // 0e794
        if (ex) v35 = asuint(fmad(0.005f, asfloat(v32), asfloat(s8))); // 0e79c
        if (ex) v27 = asuint(fmad(asfloat(v15), asfloat(v26), asfloat(v27))); // 0e7a8
        if (ex) v27 = asuint(fmad(asfloat(v29), asfloat(v24), asfloat(v27))); // 0e7ac
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 0e7b0
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 0e7b4
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v35))); // 0e7bc
        if (ex) v17 = asuint(fmad(asfloat(v27), asfloat(v15), asfloat(v17))); // 0e7c0
        if (ex) v18 = asuint(fmad(asfloat(v27), asfloat(v21), asfloat(v18))); // 0e7c4
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 0e7c8
    }
    live = live || j_0e7cc; j_0e7cc = false; // 0e7cc
    if (live) {
        ex = m16 && !ex; scc = ex; // 0e7cc
        j_0e834 = j_0e834 || (!ex); live = !(!ex); // 0e7d0
    }
    if (live) {
        if (ex) v27 = 0xc20u & v28; // 0e7d4
        m10 = ex && (0x5u != v31); // 0e7dc
        m8 = ex && (0x0u == v27); // 0e7e4
        m0 = m0 && m8; scc = m0; // 0e7ec
        m0 = m0 && m10; scc = m0; // 0e7f0
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 0e7f4
        if (ex) v27 = asuint(mul_legacy(asfloat(v21), asfloat(v25))); // 0e7f8
        s8 = 0x3ba3d70au; // 0e7fc
        if (ex) v28 = asuint(fmad(0.005f, asfloat(v32), asfloat(s8))); // 0e804
        if (ex) v27 = asuint(fmad(asfloat(v15), asfloat(v26), asfloat(v27))); // 0e810
        if (ex) v27 = asuint(fmad(asfloat(v29), asfloat(v24), asfloat(v27))); // 0e814
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 0e818
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 0e81c
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v28))); // 0e824
        if (ex) v17 = asuint(fmad(asfloat(v27), asfloat(v15), asfloat(v17))); // 0e828
        if (ex) v18 = asuint(fmad(asfloat(v27), asfloat(v21), asfloat(v18))); // 0e82c
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 0e830
    }
    live = live || j_0e834; j_0e834 = false; // 0e834
    if (live) {
        ex = m16; // 0e834
        if (ex) v15 = 0x3ecccccdu; // 0e840
        if (ex) v15 = vcc ? v15 : 0x40200000u; // 0e848
        if (ex) v15 = asuint(vmax(asfloat(v16), asfloat(v15))); // 0e850
        if (ex) v21 = asuint(mul_legacy(asfloat(v15), asfloat(v34))); // 0e854
        if (ex) v15 = asuint(sqrt_(asfloat(v14))); // 0e858
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 0e860
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 0e868
        j_0e88c = j_0e88c || (!ex); live = !(!ex); // 0e86c
    }
    if (live) {
        if (ex) v13 = 0x3e4ccccdu; // 0e870
        if (ex) v27 = s8; // 0e87c
        if (ex) v14 = vcc ? v13 : 0x41000000u; // 0e880
        if (ex) v13 = asuint(vmin(asfloat(v14), asfloat(v21))); // 0e888
    }
    live = live || j_0e88c; j_0e88c = false; // 0e88c
    if (live) {
        ex = m2 && !ex; scc = ex; // 0e88c
        j_0e8d0 = j_0e8d0 || (!ex); live = !(!ex); // 0e890
    }
    if (live) {
        if (ex) v14 = asuint(fmad(0.65f, asfloat(v13), 1.0f)); // 0e894
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 0e8a4
        if (ex) v27 = s0; // 0e8ac
        m0 = ex && (asfloat(v13) > asfloat(v32)); // 0e8b0
        if (ex) v14 = asuint(fmad(asfloat(v21), asfloat(v14), -8.0f)); // 0e8b8
        if (ex) v27 = m0 ? v27 : s8; // 0e8c0
        if (ex) v13 = asuint(fmad(asfloat(v14), asfloat(v13), 8.0f)); // 0e8c8
    }
    live = live || j_0e8d0; j_0e8d0 = false; // 0e8d0
    if (live) {
        ex = m2; // 0e8d0
        if (ex) v14 = asuint(mul_legacy(asfloat(s13), asfloat(v25))); // 0e8d4
        if (ex) v21 = asuint(mul_legacy(asfloat(s12), asfloat(v13))); // 0e8d8
        if (ex) v25 = asuint(mul_legacy(asfloat(s14), asfloat(v13))); // 0e8dc
        m8 = vcc != true; scc = m8; // 0e8e4
        if (ex) v14 = asuint(fmad(asfloat(s12), asfloat(v26), asfloat(v14))); // 0e8e8
        if (ex) v26 = 0xfffffffdu + v31; // 0e8ec
        if (ex) v14 = asuint(fmad(asfloat(s14), asfloat(v24), asfloat(v14))); // 0e8f0
        m0 = ex && (0x1u < v26); // 0e8f4
        if (ex) v24 = asuint(mul_legacy(asfloat(s13), asfloat(v13))); // 0e8fc
        m2 = ex && (-0.0f > asfloat(v14)); // 0e900
        if (ex) v14 = 0x3c4ccccdu; // 0e90c
        m0 = m0 && m8; scc = m0; // 0e914
        if (ex) v13 = m2 ? 0x3f800000u : 0x0u; // 0e918
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 0e920
        j_0e944 = j_0e944 || (!ex); live = !(!ex); // 0e924
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 0e934
        if (ex) v14 = s0; // 0e940
    }
    live = live || j_0e944; j_0e944 = false; // 0e944
    if (live) {
        ex = m8; // 0e944
        if (ex) v21 = asuint(fsub(asfloat(v17), asfloat(v21))); // 0e960
        if (ex) v24 = asuint(fsub(asfloat(v18), asfloat(v24))); // 0e964
        if (ex) v37 = m32 ? 0x40000000u : 0x3f800000u; // 0e968
        if (ex) v25 = asuint(fsub(asfloat(v19), asfloat(v25))); // 0e970
        if (ex) v28 = 0x40c00000u; // 0e974
        if (ex) v31 = v27 >> (0x2u & 31u); // 0e97c
        if (ex) v38 = v27 >> (0x9u & 31u); // 0e980
        if (ex) v26 = 0x3f933333u; // 0e984
        if (ex) v29 = v4; // 0e98c
        if (ex) v28 = vcc ? v28 : 0x42000000u; // 0e990
        if (ex) v38 = 0x1u & v38; // 0e998
        if (ex) v28 = asuint(rcp_(asfloat(v28))); // 0e99c
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0e9a4
        { uint2 w = cbv_at(e_1_100, 360u); s36 = view_dword(w, 0u); s37 = view_dword(w, 1u); } // 0e9ac
        { uint2 w = cbv_at(e_1_100, 376u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); } // 0e9b4
        { uint2 w = cbv_at(e_1_100, 392u); s34 = view_dword(w, 0u); s35 = view_dword(w, 1u); } // 0e9bc
        if (ex) v34 = asuint(mul_legacy(asfloat(s11), asfloat(v21))); // 0e9c8
        if (ex) v35 = asuint(mul_legacy(asfloat(s9), asfloat(v21))); // 0e9cc
        if (ex) v36 = asuint(mul_legacy(asfloat(s8), asfloat(v21))); // 0e9d0
        { uint2 w = cbv_at(e_1_100, 408u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 0e9d4
        if (ex) v40 = asuint(mul_legacy(asfloat(s37), asfloat(v17))); // 0e9dc
        if (ex) v34 = asuint(fmad(asfloat(s15), asfloat(v24), asfloat(v34))); // 0e9e0
        if (ex) v35 = asuint(fmad(asfloat(s13), asfloat(v24), asfloat(v35))); // 0e9e4
        if (ex) v36 = asuint(fmad(asfloat(s12), asfloat(v24), asfloat(v36))); // 0e9e8
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 0e9ec
        if (ex) v21 = asuint(mul_legacy(asfloat(s10), asfloat(v21))); // 0e9f4
        if (ex) v34 = asuint(fmad(asfloat(s19), asfloat(v25), asfloat(v34))); // 0e9f8
        if (ex) v35 = asuint(fmad(asfloat(s17), asfloat(v25), asfloat(v35))); // 0e9fc
        if (ex) v36 = asuint(fmad(asfloat(s16), asfloat(v25), asfloat(v36))); // 0ea00
        if (ex) v40 = asuint(fmad(asfloat(s33), asfloat(v18), asfloat(v40))); // 0ea04
        if (ex) v17 = asuint(mul_legacy(asfloat(s36), asfloat(v17))); // 0ea08
        if (ex) v34 = asuint(fadd(asfloat(s23), asfloat(v34))); // 0ea0c
        if (ex) v35 = asuint(fsub(fneg(asfloat(s21)), asfloat(v35))); // 0ea10
        if (ex) v36 = asuint(fadd(asfloat(s20), asfloat(v36))); // 0ea18
        if (ex) v21 = asuint(fmad(asfloat(s14), asfloat(v24), asfloat(v21))); // 0ea1c
        if (ex) v40 = asuint(fmad(asfloat(s35), asfloat(v19), asfloat(v40))); // 0ea20
        if (ex) v39 = asuint(rcp_(asfloat(v34))); // 0ea24
        if (ex) v41 = asuint(fmul(fadd(asfloat(v35), asfloat(v34)), 0.5f)); // 0ea28
        if (ex) v42 = asuint(fmul(fadd(asfloat(v36), asfloat(v34)), 0.5f)); // 0ea30
        if (ex) v17 = asuint(fmad(asfloat(s32), asfloat(v18), asfloat(v17))); // 0ea38
        if (ex) v21 = asuint(fmad(asfloat(s18), asfloat(v25), asfloat(v21))); // 0ea3c
        if (ex) v24 = asuint(fadd(asfloat(s9), asfloat(v40))); // 0ea44
        if (ex) v17 = asuint(fmad(asfloat(s34), asfloat(v19), asfloat(v17))); // 0ea48
        if (ex) v21 = asuint(fadd(asfloat(s22), asfloat(v21))); // 0ea4c
        if (ex) v34 = asuint(fmad(asfloat(v41), asfloat(v39), fneg(asfloat(v4)))); // 0ea50
        if (ex) v18 = asuint(fmad(asfloat(v42), asfloat(v39), fneg(asfloat(v23)))); // 0ea58
        if (ex) v25 = asuint(rcp_(asfloat(v24))); // 0ea60
        if (ex) v40 = asuint(fadd(asfloat(s8), asfloat(v17))); // 0ea64
        if (ex) v36 = asuint(mul_legacy(asfloat(v21), asfloat(v39))); // 0ea68
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v28))); // 0ea6c
        if (ex) v35 = asuint(mul_legacy(asfloat(v18), asfloat(v28))); // 0ea70
        if (ex) v24 = 0x1u & v31; // 0ea74
        if (ex) v17 = vcc ? v26 : 0x3fa00000u; // 0ea78
        if (ex) v21 = 0xffffffffu; // 0ea80
        if (ex) v18 = asuint(mul_legacy(asfloat(s1), asfloat(v34))); // 0ea84
        if (ex) v31 = asuint(mul_legacy(asfloat(s0), asfloat(v35))); // 0ea88
        m0 = ex && (0x1u == v24); // 0ea90
        if (ex) v24 = asuint(fmad(asfloat(v25), fneg(asfloat(v40)), asfloat(v36))); // 0ea98
        if (ex) v26 = asuint(mul_legacy(asfloat(v41), asfloat(v39))); // 0eaa0
        if (ex) v18 = asuint(mul_legacy(asfloat(v18), asfloat(v18))); // 0eaa4
        if (ex) v19 = m0 ? v30 : v12; // 0eaa8
        if (ex) v30 = asuint(mul_legacy(asfloat(v24), asfloat(v28))); // 0eab0
        if (ex) v24 = m0 ? v33 : v15; // 0eab4
        if (ex) v18 = asuint(fmad(asfloat(v31), asfloat(v31), asfloat(v18))); // 0eabc
        if (ex) v31 = asuint(mul_legacy(asfloat(v40), asfloat(v25))); // 0eac0
        if (ex) v33 = asuint(mul_legacy(asfloat(v35), asfloat(v37))); // 0eac4
        if (ex) v40 = asuint(mul_legacy(asfloat(v34), asfloat(v37))); // 0eac8
        if (ex) v37 = asuint(mul_legacy(asfloat(v30), asfloat(v37))); // 0eacc
        if (ex) v18 = asuint(rsq_(asfloat(v18))); // 0ead0
        if (ex) v25 = asuint(mul_legacy(asfloat(v42), asfloat(v39))); // 0ead4
        m0 = ex; // 0ead8
        if (ex) v23 = asuint(fmad(asfloat(v33), asfloat(v18), asfloat(v23))); // 0eadc
        if (ex) v29 = asuint(fmad(asfloat(v40), asfloat(v18), asfloat(v29))); // 0eae0
        if (ex) v31 = asuint(fmad(asfloat(v37), asfloat(v18), asfloat(v31))); // 0eae4
        if (ex) v18 = 0x3f800000u; // 0eae8
        ex = ex && (0x1u == v38); // 0eaec
        if (ex) v18 = asuint(fsub(asfloat(v36), asfloat(v31))); // 0eaf0
        if (ex) v21 = asuint(fsub(asfloat(v31), asfloat(v18))); // 0eaf4
        if (ex) v18 = asuint(vmax(abs(asfloat(v18)), asfloat(v21))); // 0eaf8
        if (ex) v21 = 0x0u; // 0eb00
        ex = m0; // 0eb04
        if (ex) v36 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v23))); // 0eb10
        if (ex) v37 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v29))); // 0eb18
        if (ex) v38 = 0x20u & v27; // 0eb20
        if (ex) v33 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v31))); // 0eb24
        m24 = ex; // 0eb2c
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 0eb34
        s1 = 0xc00000u; // 0eb3c
        s2 = 0x14000000u; // 0eb44
        s3 = 0x0u; // 0eb48
        s32 = s0 << (0x5u & 31u); scc = s32 != 0u; // 0eb50
        s0 = 0x1b6u; // 0eb54
        heap38 = s32; // the heap view at that byte offset // 0eb58
        if (ex) { float4 t = heap_tex(heap38).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v36), asfloat(v37)), 0.0f); v36 = asuint(t.x); } // 0eb64
        vcc = ex && (0.0f > asfloat(v36)); // 0eb74
        if (ex) v36 = 0x7fffffffu & v36; // 0eb78
        if (ex) v37 = vcc ? v15 : v24; // 0eb80
        ex = ex && (0x0u == v38); // 0eb84
        j_0f840 = j_0f840 || (!ex); live = !(!ex); // 0eb88
    }
    if (live) {
        m26 = ex; // 0eb8c
        ex = ex && (0xffffffffu == v21); // 0eb90
        j_0ebf0 = j_0ebf0 || (!ex); live = !(!ex); // 0eb94
    }
    if (live) {
        if (ex) v26 = vcc ? v19 : v12; // 0eba0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0eba8
        m2 = ex; // 0ebb0
        if (ex) v25 = asuint(fadd(asfloat(s23), 1.0f)); // 0ebb8
        if (ex) v38 = asuint(fsub(asfloat(v25), asfloat(v36))); // 0ebc0
        if (ex) v39 = asuint(fsub(asfloat(v25), asfloat(v33))); // 0ebc4
        if (ex) v25 = 0x3f800000u; // 0ebc8
        if (ex) v26 = asuint(mul_legacy(asfloat(v26), asfloat(v38))); // 0ebcc
        ex = ex && (asfloat(v39) < asfloat(v26)); // 0ebd0
        m0 = ex && (asfloat(v36) < asfloat(v33)); // 0ebd4
        if (ex) v25 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0ebdc
        if (ex) v25 = asuint(fmad(asfloat(v25), asfloat(v37), 1.0f)); // 0ebe4
        ex = m2; // 0ebec
    }
    live = live || j_0ebf0; j_0ebf0 = false; // 0ebf0
    if (live) {
        ex = m26 && !ex; scc = ex; // 0ebf0
        if (ex) v33 = asuint(fmad(asfloat(v18), asfloat(v28), asfloat(v33))); // 0ebf4
        if (ex) v25 = asuint(mul_legacy(asfloat(v18), asfloat(v28))); // 0ebf8
        if (ex) v26 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0ebfc
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v37))); // 0ec00
        m0 = ex && (abs(asfloat(v26)) < asfloat(v25)); // 0ec04
        if (ex) v25 = m0 ? v33 : 0x3f800000u; // 0ec0c
        ex = m26; // 0ec14
        heap39 = s32; // the heap view at that byte offset // 0ec18
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v34))); // 0ec20
        if (ex) v26 = asuint(fadd(asfloat(v23), asfloat(v35))); // 0ec24
        if (ex) v33 = asuint(mul_legacy(asfloat(v35), asfloat(v17))); // 0ec28
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v17))); // 0ec2c
        s0 = 0x1b6u; // 0ec30
        s1 = 0xc00000u; // 0ec34
        s2 = 0x14000000u; // 0ec3c
        if (ex) v23 = asuint(fmad(asfloat(v33), asfloat(v32), asfloat(v26))); // 0ec40
        if (ex) v35 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v29))); // 0ec48
        s3 = 0x0u; // 0ec50
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v30))); // 0ec54
        if (ex) v36 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0ec58
        if (ex) v30 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v31))); // 0ec5c
        if (ex) { float4 t = heap_tex(heap39).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 0ec68
        if (ex) v23 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 0ec74
        m2 = ex; // 0ec78
        m0 = ex && (0.0f > asfloat(v35)); // 0ec80
        if (ex) v35 = 0x7fffffffu & v35; // 0ec88
        if (ex) v28 = m0 ? v15 : v24; // 0ec90
        ex = ex && (0xffffffffu == v21); // 0ec98
        j_0ecfc = j_0ecfc || (!ex); live = !(!ex); // 0ec9c
    }
    if (live) {
        if (ex) v38 = m0 ? v19 : v12; // 0eca8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0ecb4
        m8 = ex; // 0ecc0
        if (ex) v37 = asuint(fadd(asfloat(s23), 1.0f)); // 0ecc4
        if (ex) v39 = asuint(fsub(asfloat(v37), asfloat(v35))); // 0eccc
        if (ex) v40 = asuint(fsub(asfloat(v37), asfloat(v30))); // 0ecd0
        if (ex) v37 = 0x3f800000u; // 0ecd4
        if (ex) v38 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0ecd8
        ex = ex && (asfloat(v40) < asfloat(v38)); // 0ecdc
        m0 = ex && (asfloat(v35) < asfloat(v30)); // 0ece0
        if (ex) v30 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0ece8
        if (ex) v37 = asuint(fmad(asfloat(v30), asfloat(v28), 1.0f)); // 0ecf0
        ex = m8; // 0ecf8
    }
    live = live || j_0ecfc; j_0ecfc = false; // 0ecfc
    if (live) {
        ex = m2 && !ex; scc = ex; // 0ecfc
        if (ex) v30 = asuint(fmad(asfloat(v18), asfloat(v23), asfloat(v30))); // 0ed00
        if (ex) v37 = asuint(mul_legacy(asfloat(v18), asfloat(v23))); // 0ed04
        if (ex) v28 = asuint(fsub(1.0f, asfloat(v28))); // 0ed08
        if (ex) v30 = asuint(fsub(asfloat(v30), asfloat(v35))); // 0ed0c
        m0 = ex && (abs(asfloat(v30)) < asfloat(v37)); // 0ed10
        if (ex) v37 = m0 ? v28 : 0x3f800000u; // 0ed18
        ex = m2; // 0ed20
        heap40 = s32; // the heap view at that byte offset // 0ed24
        if (ex) v28 = asuint(fadd(asfloat(v26), asfloat(v33))); // 0ed2c
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v17))); // 0ed30
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v34))); // 0ed34
        if (ex) v35 = asuint(mul_legacy(asfloat(v34), asfloat(v17))); // 0ed38
        s0 = 0x1b6u; // 0ed3c
        s1 = 0xc00000u; // 0ed40
        if (ex) v26 = asuint(fmad(asfloat(v33), asfloat(v32), asfloat(v28))); // 0ed48
        s2 = 0x14000000u; // 0ed50
        if (ex) v30 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v29))); // 0ed54
        s3 = 0x0u; // 0ed5c
        if (ex) { float4 t = heap_tex(heap40).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v30)), 0.0f); v34 = asuint(t.x); } // 0ed64
        if (ex) v30 = asuint(fadd(asfloat(v31), asfloat(v36))); // 0ed70
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v17))); // 0ed74
        if (ex) v26 = asuint(mul_legacy(asfloat(v37), asfloat(v25))); // 0ed78
        if (ex) v37 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0ed7c
        m2 = ex; // 0ed80
        if (ex) v25 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v30))); // 0ed84
        m0 = ex && (0.0f > asfloat(v34)); // 0ed90
        if (ex) v31 = 0x7fffffffu & v34; // 0ed98
        if (ex) v23 = m0 ? v15 : v24; // 0eda0
        ex = ex && (0xffffffffu == v21); // 0eda8
        j_0ee0c = j_0ee0c || (!ex); live = !(!ex); // 0edac
    }
    if (live) {
        if (ex) v38 = m0 ? v19 : v12; // 0edb8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0edc4
        m8 = ex; // 0edd0
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0edd4
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v31))); // 0eddc
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v25))); // 0ede0
        if (ex) v38 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0ede4
        if (ex) v39 = 0x3f800000u; // 0ede8
        ex = ex && (asfloat(v34) < asfloat(v38)); // 0edec
        m0 = ex && (asfloat(v31) < asfloat(v25)); // 0edf0
        if (ex) v25 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0edf8
        if (ex) v39 = asuint(fmad(asfloat(v25), asfloat(v23), 1.0f)); // 0ee00
        ex = m8; // 0ee08
    }
    live = live || j_0ee0c; j_0ee0c = false; // 0ee0c
    if (live) {
        ex = m2 && !ex; scc = ex; // 0ee0c
        if (ex) v25 = asuint(fmad(asfloat(v18), asfloat(v37), asfloat(v25))); // 0ee10
        if (ex) v34 = asuint(mul_legacy(asfloat(v18), asfloat(v37))); // 0ee14
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 0ee18
        if (ex) v25 = asuint(fsub(asfloat(v25), asfloat(v31))); // 0ee1c
        m0 = ex && (abs(asfloat(v25)) < asfloat(v34)); // 0ee20
        if (ex) v39 = m0 ? v23 : 0x3f800000u; // 0ee28
        ex = m2; // 0ee30
        heap41 = s32; // the heap view at that byte offset // 0ee34
        if (ex) v38 = asuint(fadd(asfloat(v29), asfloat(v35))); // 0ee3c
        if (ex) v31 = asuint(fadd(asfloat(v28), asfloat(v33))); // 0ee40
        if (ex) v34 = asuint(mul_legacy(asfloat(v33), asfloat(v17))); // 0ee44
        if (ex) v33 = asuint(mul_legacy(asfloat(v35), asfloat(v17))); // 0ee48
        s0 = 0x1b6u; // 0ee4c
        s1 = 0xc00000u; // 0ee50
        s2 = 0x14000000u; // 0ee58
        if (ex) v23 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v31))); // 0ee5c
        if (ex) v25 = asuint(fmad(asfloat(v33), asfloat(v32), asfloat(v38))); // 0ee64
        s3 = 0x0u; // 0ee6c
        if (ex) v29 = asuint(mul_legacy(asfloat(v36), asfloat(v17))); // 0ee70
        if (ex) { float4 t = heap_tex(heap41).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v25)), 0.0f); v35 = asuint(t.x); } // 0ee78
        if (ex) v25 = asuint(fadd(asfloat(v30), asfloat(v36))); // 0ee84
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v39))); // 0ee88
        if (ex) v30 = asuint(mul_legacy(asfloat(v37), asfloat(v17))); // 0ee8c
        m2 = ex; // 0ee90
        if (ex) v28 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v25))); // 0ee94
        m0 = ex && (0.0f > asfloat(v35)); // 0eea0
        if (ex) v36 = 0x7fffffffu & v35; // 0eea8
        if (ex) v26 = m0 ? v15 : v24; // 0eeb0
        ex = ex && (0xffffffffu == v21); // 0eeb8
        j_0ef1c = j_0ef1c || (!ex); live = !(!ex); // 0eebc
    }
    if (live) {
        if (ex) v37 = m0 ? v19 : v12; // 0eec8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0eed4
        m8 = ex; // 0eee0
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0eee4
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0eeec
        if (ex) v40 = asuint(fsub(asfloat(v35), asfloat(v28))); // 0eef0
        if (ex) v35 = 0x3f800000u; // 0eef4
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v39))); // 0eef8
        ex = ex && (asfloat(v40) < asfloat(v37)); // 0eefc
        m0 = ex && (asfloat(v36) < asfloat(v28)); // 0ef00
        if (ex) v28 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0ef08
        if (ex) v35 = asuint(fmad(asfloat(v28), asfloat(v26), 1.0f)); // 0ef10
        ex = m8; // 0ef18
    }
    live = live || j_0ef1c; j_0ef1c = false; // 0ef1c
    if (live) {
        ex = m2 && !ex; scc = ex; // 0ef1c
        if (ex) v28 = asuint(fmad(asfloat(v18), asfloat(v30), asfloat(v28))); // 0ef20
        if (ex) v35 = asuint(mul_legacy(asfloat(v18), asfloat(v30))); // 0ef24
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 0ef28
        if (ex) v28 = asuint(fsub(asfloat(v28), asfloat(v36))); // 0ef2c
        m0 = ex && (abs(asfloat(v28)) < asfloat(v35)); // 0ef30
        if (ex) v35 = m0 ? v26 : 0x3f800000u; // 0ef38
        ex = m2; // 0ef40
        heap42 = s32; // the heap view at that byte offset // 0ef44
        if (ex) v28 = asuint(mul_legacy(asfloat(v33), asfloat(v17))); // 0ef4c
        if (ex) v33 = asuint(fadd(asfloat(v38), asfloat(v33))); // 0ef50
        if (ex) v26 = asuint(mul_legacy(asfloat(v34), asfloat(v17))); // 0ef54
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v34))); // 0ef58
        s3 = 0x0u; // 0ef5c
        s2 = 0x14000000u; // 0ef60
        if (ex) v36 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v33))); // 0ef64
        s1 = 0xc00000u; // 0ef6c
        if (ex) v34 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v31))); // 0ef74
        s0 = 0x1b6u; // 0ef7c
        if (ex) v27 = 0x10u & v27; // 0ef80
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0ef84
        m26 = ex; // 0ef88
        if (ex) { float4 t = heap_tex(heap42).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v36)), 0.0f); v36 = asuint(t.x); } // 0ef90
        m0 = ex && (0x0u == v27); // 0ef9c
        if (ex) v27 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 0efa4
        if (ex) v34 = asuint(fadd(asfloat(v25), asfloat(v29))); // 0efa8
        if (ex) v29 = asuint(mul_legacy(asfloat(v23), asfloat(v35))); // 0efac
        if (ex) v25 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v34))); // 0efb0
        m2 = ex && (0.0f > asfloat(v36)); // 0efbc
        if (ex) v36 = 0x7fffffffu & v36; // 0efc4
        m8 = m0 || m2; scc = m8; // 0efcc
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 0efd0
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v24))); // 0efd8
        if (ex) v23 = m2 ? v15 : v37; // 0efdc
        ex = ex && (0xffffffffu == v21); // 0efe4
        j_0f048 = j_0f048 || (!ex); live = !(!ex); // 0efe8
    }
    if (live) {
        if (ex) v37 = m2 ? v19 : v12; // 0eff4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f000
        m8 = ex; // 0f00c
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0f010
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0f018
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v25))); // 0f01c
        if (ex) v35 = 0x3f800000u; // 0f020
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0f024
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0f028
        m2 = ex && (asfloat(v36) < asfloat(v25)); // 0f02c
        if (ex) v25 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0f034
        if (ex) v35 = asuint(fmad(asfloat(v23), asfloat(v25), 1.0f)); // 0f03c
        ex = m8; // 0f044
    }
    live = live || j_0f048; j_0f048 = false; // 0f048
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f048
        if (ex) v25 = asuint(fmad(asfloat(v18), asfloat(v30), asfloat(v25))); // 0f04c
        if (ex) v35 = asuint(mul_legacy(asfloat(v18), asfloat(v30))); // 0f050
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 0f054
        if (ex) v25 = asuint(fsub(asfloat(v25), asfloat(v36))); // 0f058
        m2 = ex && (abs(asfloat(v25)) < asfloat(v35)); // 0f05c
        if (ex) v35 = m2 ? v23 : 0x3f800000u; // 0f064
        ex = m26; // 0f06c
        heap43 = s32; // the heap view at that byte offset // 0f070
        if (ex) v25 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 0f078
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v28))); // 0f07c
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v17))); // 0f080
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v26))); // 0f084
        s19 = 0x0u; // 0f088
        s18 = 0x14000000u; // 0f08c
        if (ex) v28 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v33))); // 0f090
        s17 = 0xc00000u; // 0f098
        if (ex) v26 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v31))); // 0f0a0
        s16 = 0x1b6u; // 0f0a8
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v27))); // 0f0ac
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0f0b0
        m26 = ex; // 0f0b4
        if (ex) { float4 t = heap_tex(heap43).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v28)), 0.0f); v36 = asuint(t.x); } // 0f0bc
        if (ex) v26 = asuint(mul_legacy(asfloat(v27), asfloat(v17))); // 0f0c8
        if (ex) v27 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v34))); // 0f0cc
        m2 = ex && (0.0f > asfloat(v36)); // 0f0d8
        if (ex) v36 = 0x7fffffffu & v36; // 0f0e0
        m8 = m0 || m2; scc = m8; // 0f0e8
        if (ex) v28 = m8 ? 0x3f800000u : 0x0u; // 0f0ec
        if (ex) v37 = asuint(mul_legacy(asfloat(v28), asfloat(v24))); // 0f0f4
        if (ex) v28 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 0f0f8
        if (ex) v35 = m2 ? v15 : v37; // 0f0fc
        ex = ex && (0xffffffffu == v21); // 0f104
        j_0f168 = j_0f168 || (!ex); live = !(!ex); // 0f108
    }
    if (live) {
        if (ex) v37 = m2 ? v19 : v12; // 0f114
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f120
        m8 = ex; // 0f12c
        if (ex) v29 = asuint(fadd(asfloat(s23), 1.0f)); // 0f130
        if (ex) v38 = asuint(fsub(asfloat(v29), asfloat(v36))); // 0f138
        if (ex) v39 = asuint(fsub(asfloat(v29), asfloat(v27))); // 0f13c
        if (ex) v29 = 0x3f800000u; // 0f140
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0f144
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0f148
        m2 = ex && (asfloat(v36) < asfloat(v27)); // 0f14c
        if (ex) v27 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0f154
        if (ex) v29 = asuint(fmad(asfloat(v35), asfloat(v27), 1.0f)); // 0f15c
        ex = m8; // 0f164
    }
    live = live || j_0f168; j_0f168 = false; // 0f168
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f168
        if (ex) v27 = asuint(fmad(asfloat(v18), asfloat(v30), asfloat(v27))); // 0f16c
        if (ex) v29 = asuint(mul_legacy(asfloat(v18), asfloat(v30))); // 0f170
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0f174
        if (ex) v27 = asuint(fsub(asfloat(v27), asfloat(v36))); // 0f178
        m2 = ex && (abs(asfloat(v27)) < asfloat(v29)); // 0f17c
        if (ex) v29 = m2 ? v35 : 0x3f800000u; // 0f184
        ex = m26; // 0f18c
        heap44 = s32; // the heap view at that byte offset // 0f190
        if (ex) v27 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 0f198
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v25))); // 0f19c
        if (ex) v25 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0f1a0
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v23))); // 0f1a4
        s19 = 0x0u; // 0f1a8
        s18 = 0x14000000u; // 0f1ac
        if (ex) v35 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v33))); // 0f1b0
        s17 = 0xc00000u; // 0f1b8
        if (ex) v23 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v31))); // 0f1c0
        s16 = 0x1b6u; // 0f1c8
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v26))); // 0f1cc
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0f1d0
        if (ex) v29 = asuint(mul_legacy(asfloat(v28), asfloat(v29))); // 0f1d4
        m26 = ex; // 0f1d8
        if (ex) { float4 t = heap_tex(heap44).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 0f1e0
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v17))); // 0f1ec
        m2 = ex && (0.0f > asfloat(v35)); // 0f1f4
        if (ex) v28 = 0x7fffffffu & v35; // 0f1fc
        m8 = m0 || m2; scc = m8; // 0f204
        if (ex) v36 = m8 ? 0x3f800000u : 0x0u; // 0f208
        if (ex) v26 = asuint(mul_legacy(asfloat(v36), asfloat(v24))); // 0f210
        if (ex) v36 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v34))); // 0f214
        if (ex) v26 = m2 ? v15 : v26; // 0f21c
        ex = ex && (0xffffffffu == v21); // 0f224
        j_0f288 = j_0f288 || (!ex); live = !(!ex); // 0f228
    }
    if (live) {
        if (ex) v37 = m2 ? v19 : v12; // 0f234
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f240
        m8 = ex; // 0f24c
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0f250
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v28))); // 0f258
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0f25c
        if (ex) v35 = 0x3f800000u; // 0f260
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0f264
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0f268
        m2 = ex && (asfloat(v28) < asfloat(v36)); // 0f26c
        if (ex) v28 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0f274
        if (ex) v35 = asuint(fmad(asfloat(v26), asfloat(v28), 1.0f)); // 0f27c
        ex = m8; // 0f284
    }
    live = live || j_0f288; j_0f288 = false; // 0f288
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f288
        if (ex) v36 = asuint(fmad(asfloat(v18), asfloat(v30), asfloat(v36))); // 0f28c
        if (ex) v35 = asuint(mul_legacy(asfloat(v18), asfloat(v30))); // 0f290
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 0f294
        if (ex) v28 = asuint(fsub(asfloat(v36), asfloat(v28))); // 0f298
        m2 = ex && (abs(asfloat(v28)) < asfloat(v35)); // 0f29c
        if (ex) v35 = m2 ? v26 : 0x3f800000u; // 0f2a4
        ex = m26; // 0f2ac
        heap45 = s32; // the heap view at that byte offset // 0f2b0
        if (ex) v28 = asuint(mul_legacy(asfloat(v27), asfloat(v17))); // 0f2b8
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v27))); // 0f2bc
        if (ex) v26 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 0f2c0
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v25))); // 0f2c4
        s19 = 0x0u; // 0f2c8
        s18 = 0x14000000u; // 0f2cc
        if (ex) v27 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v33))); // 0f2d0
        s17 = 0xc00000u; // 0f2d8
        if (ex) v25 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v31))); // 0f2e0
        s16 = 0x1b6u; // 0f2e8
        if (ex) v34 = asuint(fadd(asfloat(v34), asfloat(v23))); // 0f2ec
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0f2f0
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 0f2f4
        m26 = ex; // 0f2f8
        if (ex) { float4 t = heap_tex(heap45).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v27)), 0.0f); v27 = asuint(t.x); } // 0f300
        if (ex) v25 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0f30c
        if (ex) v23 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v34))); // 0f310
        m2 = ex && (0.0f > asfloat(v27)); // 0f31c
        m8 = m0 || m2; scc = m8; // 0f324
        if (ex) v36 = m8 ? 0x3f800000u : 0x0u; // 0f328
        if (ex) v37 = asuint(mul_legacy(asfloat(v36), asfloat(v24))); // 0f330
        if (ex) v36 = 0x7fffffffu & v27; // 0f334
        if (ex) v27 = m2 ? v15 : v37; // 0f33c
        ex = ex && (0xffffffffu == v21); // 0f344
        j_0f3a8 = j_0f3a8 || (!ex); live = !(!ex); // 0f348
    }
    if (live) {
        if (ex) v37 = m2 ? v19 : v12; // 0f354
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f360
        m8 = ex; // 0f36c
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 0f370
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v36))); // 0f378
        if (ex) v39 = asuint(fsub(asfloat(v35), asfloat(v23))); // 0f37c
        if (ex) v35 = 0x3f800000u; // 0f380
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0f384
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0f388
        m2 = ex && (asfloat(v36) < asfloat(v23)); // 0f38c
        if (ex) v23 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0f394
        if (ex) v35 = asuint(fmad(asfloat(v27), asfloat(v23), 1.0f)); // 0f39c
        ex = m8; // 0f3a4
    }
    live = live || j_0f3a8; j_0f3a8 = false; // 0f3a8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f3a8
        if (ex) v23 = asuint(fmad(asfloat(v18), asfloat(v30), asfloat(v23))); // 0f3ac
        if (ex) v35 = asuint(mul_legacy(asfloat(v18), asfloat(v30))); // 0f3b0
        if (ex) v27 = asuint(fsub(1.0f, asfloat(v27))); // 0f3b4
        if (ex) v23 = asuint(fsub(asfloat(v23), asfloat(v36))); // 0f3b8
        m2 = ex && (abs(asfloat(v23)) < asfloat(v35)); // 0f3bc
        if (ex) v35 = m2 ? v27 : 0x3f800000u; // 0f3c4
        ex = m26; // 0f3cc
        heap46 = s32; // the heap view at that byte offset // 0f3d0
        if (ex) v27 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 0f3d8
        if (ex) v28 = asuint(fadd(asfloat(v33), asfloat(v28))); // 0f3dc
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v17))); // 0f3e0
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v26))); // 0f3e4
        s19 = 0x0u; // 0f3e8
        s18 = 0x14000000u; // 0f3ec
        if (ex) v33 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v28))); // 0f3f0
        s17 = 0xc00000u; // 0f3f8
        if (ex) v26 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v31))); // 0f400
        s16 = 0x1b6u; // 0f408
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0f40c
        m26 = ex; // 0f410
        if (ex) { float4 t = heap_tex(heap46).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v33)), 0.0f); v36 = asuint(t.x); } // 0f418
        if (ex) v26 = asuint(mul_legacy(asfloat(v25), asfloat(v17))); // 0f424
        if (ex) v33 = asuint(fadd(asfloat(v34), asfloat(v25))); // 0f428
        if (ex) v25 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 0f42c
        if (ex) v34 = asuint(fmad(asfloat(v26), asfloat(v32), asfloat(v33))); // 0f430
        m2 = ex && (0.0f > asfloat(v36)); // 0f43c
        if (ex) v35 = 0x7fffffffu & v36; // 0f444
        m8 = m0 || m2; scc = m8; // 0f44c
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 0f450
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v24))); // 0f458
        if (ex) v29 = m2 ? v15 : v37; // 0f45c
        ex = ex && (0xffffffffu == v21); // 0f464
        j_0f4c8 = j_0f4c8 || (!ex); live = !(!ex); // 0f468
    }
    if (live) {
        if (ex) v37 = m2 ? v19 : v12; // 0f474
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f480
        m8 = ex; // 0f48c
        if (ex) v36 = asuint(fadd(asfloat(s23), 1.0f)); // 0f490
        if (ex) v38 = asuint(fsub(asfloat(v36), asfloat(v35))); // 0f498
        if (ex) v39 = asuint(fsub(asfloat(v36), asfloat(v34))); // 0f49c
        if (ex) v36 = 0x3f800000u; // 0f4a0
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0f4a4
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0f4a8
        m2 = ex && (asfloat(v35) < asfloat(v34)); // 0f4ac
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0f4b4
        if (ex) v36 = asuint(fmad(asfloat(v29), asfloat(v34), 1.0f)); // 0f4bc
        ex = m8; // 0f4c4
    }
    live = live || j_0f4c8; j_0f4c8 = false; // 0f4c8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f4c8
        if (ex) v34 = asuint(fmad(asfloat(v18), asfloat(v30), asfloat(v34))); // 0f4cc
        if (ex) v36 = asuint(mul_legacy(asfloat(v18), asfloat(v30))); // 0f4d0
        if (ex) v29 = asuint(fsub(1.0f, asfloat(v29))); // 0f4d4
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v35))); // 0f4d8
        m2 = ex && (abs(asfloat(v34)) < asfloat(v36)); // 0f4dc
        if (ex) v36 = m2 ? v29 : 0x3f800000u; // 0f4e4
        ex = m26; // 0f4ec
        heap47 = s32; // the heap view at that byte offset // 0f4f0
        if (ex) v29 = asuint(mul_legacy(asfloat(v27), asfloat(v17))); // 0f4f8
        if (ex) v27 = asuint(fadd(asfloat(v28), asfloat(v27))); // 0f4fc
        if (ex) v34 = asuint(fadd(asfloat(v31), asfloat(v23))); // 0f500
        if (ex) v28 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0f504
        s19 = 0x0u; // 0f508
        s18 = 0x14000000u; // 0f50c
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v27))); // 0f510
        s17 = 0xc00000u; // 0f518
        if (ex) v23 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v34))); // 0f520
        s16 = 0x1b6u; // 0f528
        if (ex) v33 = asuint(fadd(asfloat(v33), asfloat(v26))); // 0f52c
        if (ex) v35 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0f530
        m26 = ex; // 0f534
        if (ex) { float4 t = heap_tex(heap47).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v31)), 0.0f); v37 = asuint(t.x); } // 0f53c
        if (ex) v23 = asuint(mul_legacy(asfloat(v26), asfloat(v17))); // 0f548
        if (ex) v26 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v33))); // 0f54c
        m2 = ex && (0.0f > asfloat(v37)); // 0f558
        if (ex) v30 = 0x7fffffffu & v37; // 0f560
        m8 = m0 || m2; scc = m8; // 0f568
        if (ex) v31 = m8 ? 0x3f800000u : 0x0u; // 0f56c
        if (ex) v38 = asuint(mul_legacy(asfloat(v31), asfloat(v24))); // 0f574
        if (ex) v31 = asuint(mul_legacy(asfloat(v25), asfloat(v36))); // 0f578
        if (ex) v25 = m2 ? v15 : v38; // 0f57c
        ex = ex && (0xffffffffu == v21); // 0f584
        j_0f5e8 = j_0f5e8 || (!ex); live = !(!ex); // 0f588
    }
    if (live) {
        if (ex) v37 = m2 ? v19 : v12; // 0f594
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f5a0
        m8 = ex; // 0f5ac
        if (ex) v36 = asuint(fadd(asfloat(s23), 1.0f)); // 0f5b0
        if (ex) v38 = asuint(fsub(asfloat(v36), asfloat(v30))); // 0f5b8
        if (ex) v39 = asuint(fsub(asfloat(v36), asfloat(v26))); // 0f5bc
        if (ex) v36 = 0x3f800000u; // 0f5c0
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0f5c4
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0f5c8
        m2 = ex && (asfloat(v30) < asfloat(v26)); // 0f5cc
        if (ex) v26 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0f5d4
        if (ex) v36 = asuint(fmad(asfloat(v25), asfloat(v26), 1.0f)); // 0f5dc
        ex = m8; // 0f5e4
    }
    live = live || j_0f5e8; j_0f5e8 = false; // 0f5e8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f5e8
        if (ex) v26 = asuint(fmad(asfloat(v18), asfloat(v35), asfloat(v26))); // 0f5ec
        if (ex) v36 = asuint(mul_legacy(asfloat(v18), asfloat(v35))); // 0f5f0
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v25))); // 0f5f4
        if (ex) v26 = asuint(fsub(asfloat(v26), asfloat(v30))); // 0f5f8
        m2 = ex && (abs(asfloat(v26)) < asfloat(v36)); // 0f5fc
        if (ex) v36 = m2 ? v25 : 0x3f800000u; // 0f604
        ex = m26; // 0f60c
        heap48 = s32; // the heap view at that byte offset // 0f610
        if (ex) v26 = asuint(fadd(asfloat(v27), asfloat(v29))); // 0f618
        if (ex) v25 = asuint(mul_legacy(asfloat(v29), asfloat(v17))); // 0f61c
        if (ex) v27 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 0f620
        if (ex) v29 = asuint(fadd(asfloat(v34), asfloat(v28))); // 0f624
        s19 = 0x0u; // 0f628
        s18 = 0x14000000u; // 0f62c
        if (ex) v30 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v26))); // 0f630
        s17 = 0xc00000u; // 0f638
        if (ex) v28 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v29))); // 0f640
        s16 = 0x1b6u; // 0f648
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v36))); // 0f64c
        m26 = ex; // 0f650
        if (ex) { float4 t = heap_tex(heap48).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v28), asfloat(v30)), 0.0f); v34 = asuint(t.x); } // 0f658
        if (ex) v28 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0f664
        if (ex) v30 = asuint(fadd(asfloat(v33), asfloat(v23))); // 0f668
        if (ex) v23 = asuint(mul_legacy(asfloat(v35), asfloat(v17))); // 0f66c
        m2 = ex && (0.0f > asfloat(v34)); // 0f674
        if (ex) v35 = 0x7fffffffu & v34; // 0f67c
        m8 = m0 || m2; scc = m8; // 0f684
        if (ex) v37 = m8 ? 0x3f800000u : 0x0u; // 0f688
        if (ex) v33 = asuint(mul_legacy(asfloat(v37), asfloat(v24))); // 0f690
        if (ex) v37 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v30))); // 0f694
        if (ex) v33 = m2 ? v15 : v33; // 0f69c
        ex = ex && (0xffffffffu == v21); // 0f6a4
        j_0f708 = j_0f708 || (!ex); live = !(!ex); // 0f6a8
    }
    if (live) {
        if (ex) v36 = m2 ? v19 : v12; // 0f6b4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f6c0
        m8 = ex; // 0f6cc
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 0f6d0
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v35))); // 0f6d8
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v37))); // 0f6dc
        if (ex) v34 = 0x3f800000u; // 0f6e0
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v38))); // 0f6e4
        ex = ex && (asfloat(v39) < asfloat(v36)); // 0f6e8
        m2 = ex && (asfloat(v35) < asfloat(v37)); // 0f6ec
        if (ex) v34 = m2 ? asuint(0.0f) : asuint(-1.0f); // 0f6f4
        if (ex) v34 = asuint(fmad(asfloat(v33), asfloat(v34), 1.0f)); // 0f6fc
        ex = m8; // 0f704
    }
    live = live || j_0f708; j_0f708 = false; // 0f708
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f708
        if (ex) v37 = asuint(fmad(asfloat(v18), asfloat(v23), asfloat(v37))); // 0f70c
        if (ex) v34 = asuint(mul_legacy(asfloat(v18), asfloat(v23))); // 0f710
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 0f714
        if (ex) v35 = asuint(fsub(asfloat(v37), asfloat(v35))); // 0f718
        m2 = ex && (abs(asfloat(v35)) < asfloat(v34)); // 0f71c
        if (ex) v34 = m2 ? v33 : 0x3f800000u; // 0f724
        ex = m26; // 0f72c
        heap49 = s32; // the heap view at that byte offset // 0f730
        if (ex) v32 = asuint(mul_legacy(asfloat(v17), asfloat(v32))); // 0f738
        s16 = 0x1b6u; // 0f73c
        s17 = 0xc00000u; // 0f740
        s18 = 0x14000000u; // 0f748
        s19 = 0x0u; // 0f74c
        if (ex) v27 = asuint(fmad(asfloat(v32), asfloat(v27), asfloat(v27))); // 0f750
        if (ex) v25 = asuint(fmad(asfloat(v32), asfloat(v25), asfloat(v25))); // 0f754
        if (ex) v28 = asuint(fmad(asfloat(v32), asfloat(v28), asfloat(v28))); // 0f758
        m26 = ex; // 0f75c
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 0f760
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v26))); // 0f764
        if (ex) { float4 t = heap_tex(heap49).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v27), asfloat(v25)), 0.0f); v26 = asuint(t.x); } // 0f76c
        m2 = ex && (0.0f > asfloat(v26)); // 0f77c
        if (ex) v26 = 0x7fffffffu & v26; // 0f784
        m0 = m0 || m2; scc = m0; // 0f78c
        if (ex) v25 = m0 ? 0x3f800000u : 0x0u; // 0f790
        if (ex) v27 = asuint(mul_legacy(asfloat(v25), asfloat(v24))); // 0f798
        if (ex) v24 = asuint(mul_legacy(asfloat(v31), asfloat(v34))); // 0f79c
        if (ex) v25 = asuint(fadd(asfloat(v28), asfloat(v30))); // 0f7a0
        if (ex) v15 = m2 ? v15 : v27; // 0f7a4
        ex = ex && (0xffffffffu == v21); // 0f7ac
        j_0f810 = j_0f810 || (!ex); live = !(!ex); // 0f7b0
    }
    if (live) {
        if (ex) v12 = m2 ? v19 : v12; // 0f7bc
        m2 = ex; // 0f7c4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f7cc
        if (ex) v23 = asuint(fadd(asfloat(s23), 1.0f)); // 0f7d8
        if (ex) v19 = asuint(fsub(asfloat(v23), asfloat(v26))); // 0f7e0
        if (ex) v21 = asuint(fsub(asfloat(v23), asfloat(v25))); // 0f7e4
        if (ex) v23 = 0x3f800000u; // 0f7e8
        if (ex) v19 = asuint(mul_legacy(asfloat(v12), asfloat(v19))); // 0f7ec
        ex = ex && (asfloat(v21) < asfloat(v19)); // 0f7f0
        m0 = ex && (asfloat(v26) < asfloat(v25)); // 0f7f4
        if (ex) v12 = m0 ? asuint(0.0f) : asuint(-1.0f); // 0f7fc
        if (ex) v23 = asuint(fmad(asfloat(v15), asfloat(v12), 1.0f)); // 0f804
        ex = m2; // 0f80c
    }
    live = live || j_0f810; j_0f810 = false; // 0f810
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f810
        if (ex) v12 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0f814
        if (ex) v15 = asuint(fsub(1.0f, asfloat(v15))); // 0f818
        if (ex) v25 = asuint(fmad(asfloat(v18), asfloat(v12), asfloat(v25))); // 0f81c
        if (ex) v12 = asuint(mul_legacy(asfloat(v18), asfloat(v12))); // 0f820
        if (ex) v17 = asuint(fsub(asfloat(v25), asfloat(v26))); // 0f824
        m0 = ex && (abs(asfloat(v17)) < asfloat(v12)); // 0f828
        if (ex) v23 = m0 ? v15 : 0x3f800000u; // 0f830
        ex = m26; // 0f838
        if (ex) v23 = asuint(mul_legacy(asfloat(v24), asfloat(v23))); // 0f83c
    }
    live = live || j_0f840; j_0f840 = false; // 0f840
    if (live) {
        ex = m24 && !ex; scc = ex; // 0f840
        j_10434 = j_10434 || (!ex); live = !(!ex); // 0f844
    }
    if (live) {
        m26 = ex; // 0f848
        ex = ex && (0xffffffffu == v21); // 0f84c
        j_0f8a8 = j_0f8a8 || (!ex); live = !(!ex); // 0f850
    }
    if (live) {
        if (ex) v38 = vcc ? v19 : v12; // 0f85c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f864
        m0 = ex; // 0f86c
        if (ex) v27 = asuint(fadd(asfloat(s23), 1.0f)); // 0f874
        if (ex) v39 = asuint(fsub(asfloat(v27), asfloat(v36))); // 0f87c
        if (ex) v40 = asuint(fsub(asfloat(v27), asfloat(v33))); // 0f880
        if (ex) v27 = 0x3f800000u; // 0f884
        if (ex) v38 = asuint(mul_legacy(asfloat(v38), asfloat(v39))); // 0f888
        ex = ex && (asfloat(v40) < asfloat(v38)); // 0f88c
        vcc = ex && (asfloat(v36) < asfloat(v33)); // 0f890
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0f894
        if (ex) v27 = asuint(fmad(asfloat(v27), asfloat(v37), 1.0f)); // 0f89c
        ex = m0; // 0f8a4
    }
    live = live || j_0f8a8; j_0f8a8 = false; // 0f8a8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f8a8
        if (ex) v33 = asuint(fmad(asfloat(v18), asfloat(v28), asfloat(v33))); // 0f8ac
        if (ex) v27 = asuint(mul_legacy(asfloat(v18), asfloat(v28))); // 0f8b0
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0f8b4
        if (ex) v36 = asuint(fsub(1.0f, asfloat(v37))); // 0f8b8
        vcc = ex && (abs(asfloat(v33)) < asfloat(v27)); // 0f8bc
        if (ex) v27 = vcc ? v36 : 0x3f800000u; // 0f8c4
        ex = m26; // 0f8c8
        heap50 = s32; // the heap view at that byte offset // 0f8cc
        if (ex) v33 = asuint(fadd(asfloat(v23), asfloat(v35))); // 0f8d4
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v34))); // 0f8d8
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v17))); // 0f8dc
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v17))); // 0f8e0
        s0 = 0x1b6u; // 0f8e4
        s1 = 0xc00000u; // 0f8e8
        s2 = 0x14000000u; // 0f8f0
        if (ex) v23 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v33))); // 0f8f4
        if (ex) v36 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v29))); // 0f8fc
        s3 = 0x0u; // 0f904
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v30))); // 0f908
        m26 = ex; // 0f90c
        if (ex) { float4 t = heap_tex(heap50).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v36)), 0.0f); v37 = asuint(t.x); } // 0f914
        if (ex) v36 = asuint(mul_legacy(asfloat(v30), asfloat(v17))); // 0f920
        if (ex) v23 = asuint(mul_legacy(asfloat(v28), asfloat(v17))); // 0f924
        if (ex) v30 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v31))); // 0f928
        vcc = ex && (0.0f > asfloat(v37)); // 0f934
        if (ex) v38 = 0x7fffffffu & v37; // 0f938
        if (ex) v28 = vcc ? v15 : v24; // 0f940
        ex = ex && (0xffffffffu == v21); // 0f944
        j_0f9a0 = j_0f9a0 || (!ex); live = !(!ex); // 0f948
    }
    if (live) {
        if (ex) v39 = vcc ? v19 : v12; // 0f954
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0f95c
        m0 = ex; // 0f964
        if (ex) v37 = asuint(fadd(asfloat(s23), 1.0f)); // 0f96c
        if (ex) v40 = asuint(fsub(asfloat(v37), asfloat(v38))); // 0f974
        if (ex) v41 = asuint(fsub(asfloat(v37), asfloat(v30))); // 0f978
        if (ex) v37 = 0x3f800000u; // 0f97c
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v40))); // 0f980
        ex = ex && (asfloat(v41) < asfloat(v39)); // 0f984
        vcc = ex && (asfloat(v38) < asfloat(v30)); // 0f988
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0f98c
        if (ex) v37 = asuint(fmad(asfloat(v30), asfloat(v28), 1.0f)); // 0f994
        ex = m0; // 0f99c
    }
    live = live || j_0f9a0; j_0f9a0 = false; // 0f9a0
    if (live) {
        ex = m26 && !ex; scc = ex; // 0f9a0
        if (ex) v30 = asuint(fmad(asfloat(v18), asfloat(v23), asfloat(v30))); // 0f9a4
        if (ex) v37 = asuint(mul_legacy(asfloat(v18), asfloat(v23))); // 0f9a8
        if (ex) v28 = asuint(fsub(1.0f, asfloat(v28))); // 0f9ac
        if (ex) v30 = asuint(fsub(asfloat(v30), asfloat(v38))); // 0f9b0
        vcc = ex && (abs(asfloat(v30)) < asfloat(v37)); // 0f9b4
        if (ex) v37 = vcc ? v28 : 0x3f800000u; // 0f9bc
        ex = m26; // 0f9c0
        heap51 = s32; // the heap view at that byte offset // 0f9c4
        if (ex) v28 = asuint(fadd(asfloat(v33), asfloat(v35))); // 0f9cc
        if (ex) v29 = asuint(fadd(asfloat(v29), asfloat(v34))); // 0f9d0
        if (ex) v33 = asuint(mul_legacy(asfloat(v35), asfloat(v17))); // 0f9d4
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v17))); // 0f9d8
        s0 = 0x1b6u; // 0f9dc
        s1 = 0xc00000u; // 0f9e0
        s2 = 0x14000000u; // 0f9e8
        if (ex) v30 = asuint(fmad(asfloat(v33), asfloat(v32), asfloat(v28))); // 0f9ec
        if (ex) v35 = asuint(fmad(asfloat(v34), asfloat(v32), asfloat(v29))); // 0f9f4
        s3 = 0x0u; // 0f9fc
        if (ex) v23 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0fa00
        m26 = ex; // 0fa04
        if (ex) { float4 t = heap_tex(heap51).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v35)), 0.0f); v38 = asuint(t.x); } // 0fa0c
        if (ex) v30 = asuint(fadd(asfloat(v31), asfloat(v36))); // 0fa18
        if (ex) v35 = asuint(mul_legacy(asfloat(v36), asfloat(v17))); // 0fa1c
        if (ex) v31 = asuint(mul_legacy(asfloat(v37), asfloat(v27))); // 0fa20
        if (ex) v36 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v30))); // 0fa24
        vcc = ex && (0.0f > asfloat(v38)); // 0fa30
        if (ex) v37 = 0x7fffffffu & v38; // 0fa34
        if (ex) v27 = vcc ? v15 : v24; // 0fa3c
        ex = ex && (0xffffffffu == v21); // 0fa40
        j_0fa9c = j_0fa9c || (!ex); live = !(!ex); // 0fa44
    }
    if (live) {
        if (ex) v39 = vcc ? v19 : v12; // 0fa50
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0fa58
        m0 = ex; // 0fa60
        if (ex) v38 = asuint(fadd(asfloat(s23), 1.0f)); // 0fa68
        if (ex) v40 = asuint(fsub(asfloat(v38), asfloat(v37))); // 0fa70
        if (ex) v41 = asuint(fsub(asfloat(v38), asfloat(v36))); // 0fa74
        if (ex) v38 = 0x3f800000u; // 0fa78
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v40))); // 0fa7c
        ex = ex && (asfloat(v41) < asfloat(v39)); // 0fa80
        vcc = ex && (asfloat(v37) < asfloat(v36)); // 0fa84
        if (ex) v36 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0fa88
        if (ex) v38 = asuint(fmad(asfloat(v36), asfloat(v27), 1.0f)); // 0fa90
        ex = m0; // 0fa98
    }
    live = live || j_0fa9c; j_0fa9c = false; // 0fa9c
    if (live) {
        ex = m26 && !ex; scc = ex; // 0fa9c
        if (ex) v36 = asuint(fmad(asfloat(v18), asfloat(v23), asfloat(v36))); // 0faa0
        if (ex) v38 = asuint(mul_legacy(asfloat(v18), asfloat(v23))); // 0faa4
        if (ex) v27 = asuint(fsub(1.0f, asfloat(v27))); // 0faa8
        if (ex) v36 = asuint(fsub(asfloat(v36), asfloat(v37))); // 0faac
        vcc = ex && (abs(asfloat(v36)) < asfloat(v38)); // 0fab0
        if (ex) v38 = vcc ? v27 : 0x3f800000u; // 0fab8
        ex = m26; // 0fabc
        heap52 = s32; // the heap view at that byte offset // 0fac0
        if (ex) v36 = asuint(fadd(asfloat(v28), asfloat(v33))); // 0fac8
        if (ex) v37 = asuint(fadd(asfloat(v29), asfloat(v34))); // 0facc
        if (ex) v27 = asuint(mul_legacy(asfloat(v33), asfloat(v17))); // 0fad0
        if (ex) v28 = asuint(mul_legacy(asfloat(v34), asfloat(v17))); // 0fad4
        s0 = 0x1b6u; // 0fad8
        s1 = 0xc00000u; // 0fadc
        s2 = 0x14000000u; // 0fae4
        if (ex) v29 = asuint(fmad(asfloat(v27), asfloat(v32), asfloat(v36))); // 0fae8
        if (ex) v33 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v37))); // 0faf0
        s3 = 0x0u; // 0faf8
        m26 = ex; // 0fafc
        if (ex) { float4 t = heap_tex(heap52).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v29), asfloat(v33)), 0.0f); v33 = asuint(t.x); } // 0fb04
        if (ex) v29 = asuint(fadd(asfloat(v30), asfloat(v35))); // 0fb10
        if (ex) v30 = asuint(mul_legacy(asfloat(v35), asfloat(v17))); // 0fb14
        if (ex) v35 = asuint(mul_legacy(asfloat(v31), asfloat(v38))); // 0fb18
        if (ex) v31 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 0fb1c
        if (ex) v34 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v29))); // 0fb20
        vcc = ex && (0.0f > asfloat(v33)); // 0fb2c
        if (ex) v33 = 0x7fffffffu & v33; // 0fb30
        if (ex) v23 = vcc ? v15 : v24; // 0fb38
        ex = ex && (0xffffffffu == v21); // 0fb3c
        j_0fb98 = j_0fb98 || (!ex); live = !(!ex); // 0fb40
    }
    if (live) {
        if (ex) v39 = vcc ? v19 : v12; // 0fb4c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0fb54
        m0 = ex; // 0fb5c
        if (ex) v38 = asuint(fadd(asfloat(s23), 1.0f)); // 0fb64
        if (ex) v40 = asuint(fsub(asfloat(v38), asfloat(v33))); // 0fb6c
        if (ex) v41 = asuint(fsub(asfloat(v38), asfloat(v34))); // 0fb70
        if (ex) v38 = 0x3f800000u; // 0fb74
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v40))); // 0fb78
        ex = ex && (asfloat(v41) < asfloat(v39)); // 0fb7c
        vcc = ex && (asfloat(v33) < asfloat(v34)); // 0fb80
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0fb84
        if (ex) v38 = asuint(fmad(asfloat(v33), asfloat(v23), 1.0f)); // 0fb8c
        ex = m0; // 0fb94
    }
    live = live || j_0fb98; j_0fb98 = false; // 0fb98
    if (live) {
        ex = m26 && !ex; scc = ex; // 0fb98
        if (ex) v34 = asuint(fmad(asfloat(v18), asfloat(v31), asfloat(v34))); // 0fb9c
        if (ex) v38 = asuint(mul_legacy(asfloat(v18), asfloat(v31))); // 0fba0
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 0fba4
        if (ex) v33 = asuint(fsub(asfloat(v34), asfloat(v33))); // 0fba8
        vcc = ex && (abs(asfloat(v33)) < asfloat(v38)); // 0fbac
        if (ex) v38 = vcc ? v23 : 0x3f800000u; // 0fbb4
        ex = m26; // 0fbb8
        if (ex) v33 = asuint(fadd(asfloat(v36), asfloat(v27))); // 0fbc4
        if (ex) v34 = asuint(fadd(asfloat(v37), asfloat(v28))); // 0fbc8
        s0 = 0x1b6u; // 0fbcc
        s1 = 0xc00000u; // 0fbd0
        s2 = 0x14000000u; // 0fbd8
        if (ex) v23 = asuint(fsub(asfloat(v25), asfloat(v33))); // 0fbdc
        if (ex) v25 = asuint(fsub(asfloat(v26), asfloat(v34))); // 0fbe0
        s3 = 0x0u; // 0fbe4
        if (ex) v23 = asuint(fmad(asfloat(v23), asfloat(v32), asfloat(v33))); // 0fbe8
        if (ex) v25 = asuint(fmad(asfloat(v25), asfloat(v32), asfloat(v34))); // 0fbf0
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v25)), 0.0f); v23 = asuint(t.x); } // 0fbfc
        vcc = ex && (0.0f > asfloat(v23)); // 0fc0c
        if (ex) v23 = asuint(mul_legacy(asfloat(v35), asfloat(v38))); // 0fc10
    }
    // ---- exchange count 8: s_bcnt1 of vcc at 0fc14. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[8u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_8 = xcount[8u * 2u + (gi >> 6u)];
    if (live) {
        s8 = xc_8; scc = s8 != 0u; // s_bcnt1 over the console wave: exchange count 8 // 0fc14
        j_10434 = j_10434 || (!scc); live = !(!scc); // 0fc18
    }
    if (live) {
        heap53 = s32; // the heap view at that byte offset // 0fc1c
        if (ex) v35 = asuint(fmul(asfloat(v17), asfloat(v28))); // 0fc24
        if (ex) v36 = asuint(fmul(asfloat(v17), asfloat(v27))); // 0fc28
        if (ex) v28 = asuint(fadd(asfloat(v29), asfloat(v30))); // 0fc2c
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v30))); // 0fc30
        m26 = ex; // 0fc34
        if (ex) v26 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v34))); // 0fc38
        if (ex) v25 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v33))); // 0fc40
        if (ex) v27 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0fc48
        if (ex) { float4 t = heap_tex(heap53).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v26)), 0.0f); v26 = asuint(t.x); } // 0fc54
        vcc = ex && (0.0f > asfloat(v26)); // 0fc64
        if (ex) v30 = 0x7fffffffu & v26; // 0fc68
        if (ex) v25 = vcc ? 0x3f800000u : 0x0u; // 0fc70
        if (ex) v37 = asuint(mul_legacy(asfloat(v25), asfloat(v24))); // 0fc78
        if (ex) v25 = asuint(fmul(asfloat(v17), asfloat(v31))); // 0fc7c
        if (ex) v26 = vcc ? v15 : v37; // 0fc80
        ex = ex && (0xffffffffu == v21); // 0fc84
        j_0fce0 = j_0fce0 || (!ex); live = !(!ex); // 0fc88
    }
    if (live) {
        if (ex) v37 = vcc ? v19 : v12; // 0fc94
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0fc9c
        m0 = ex; // 0fca4
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 0fcac
        if (ex) v38 = asuint(fsub(asfloat(v31), asfloat(v30))); // 0fcb4
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v27))); // 0fcb8
        if (ex) v38 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0fcbc
        if (ex) v37 = 0x3f800000u; // 0fcc0
        ex = ex && (asfloat(v31) < asfloat(v38)); // 0fcc4
        vcc = ex && (asfloat(v30) < asfloat(v27)); // 0fcc8
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0fccc
        if (ex) v37 = asuint(fmad(asfloat(v26), asfloat(v27), 1.0f)); // 0fcd4
        ex = m0; // 0fcdc
    }
    live = live || j_0fce0; j_0fce0 = false; // 0fce0
    if (live) {
        ex = m26 && !ex; scc = ex; // 0fce0
        if (ex) v27 = asuint(fmad(asfloat(v25), asfloat(v18), asfloat(v27))); // 0fce4
        if (ex) v31 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 0fce8
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 0fcec
        if (ex) v27 = asuint(fsub(asfloat(v27), asfloat(v30))); // 0fcf0
        vcc = ex && (abs(asfloat(v27)) < asfloat(v31)); // 0fcf4
        if (ex) v37 = vcc ? v26 : 0x3f800000u; // 0fcfc
        ex = m26; // 0fd00
        heap54 = s32; // the heap view at that byte offset // 0fd04
        if (ex) v26 = asuint(fadd(asfloat(v33), asfloat(v36))); // 0fd0c
        if (ex) v31 = asuint(fmul(asfloat(v17), asfloat(v36))); // 0fd10
        if (ex) v27 = asuint(fadd(asfloat(v34), asfloat(v35))); // 0fd14
        if (ex) v30 = asuint(fmul(asfloat(v17), asfloat(v35))); // 0fd18
        s0 = 0x1b6u; // 0fd1c
        s1 = 0xc00000u; // 0fd20
        if (ex) v33 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0fd28
        s2 = 0x14000000u; // 0fd30
        if (ex) v34 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0fd34
        s3 = 0x0u; // 0fd3c
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0fd40
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 0fd44
        if (ex) v23 = asuint(mul_legacy(asfloat(v37), asfloat(v23))); // 0fd48
        if (ex) v25 = asuint(fmul(asfloat(v17), asfloat(v25))); // 0fd4c
        m26 = ex; // 0fd50
        if (ex) { float4 t = heap_tex(heap54).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v34)), 0.0f); v33 = asuint(t.x); } // 0fd58
        vcc = ex && (0.0f > asfloat(v33)); // 0fd68
        if (ex) v36 = 0x7fffffffu & v33; // 0fd6c
        if (ex) v34 = vcc ? 0x3f800000u : 0x0u; // 0fd74
        if (ex) v35 = asuint(mul_legacy(asfloat(v34), asfloat(v24))); // 0fd7c
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0fd80
        if (ex) v35 = vcc ? v15 : v35; // 0fd88
        ex = ex && (0xffffffffu == v21); // 0fd8c
        j_0fde8 = j_0fde8 || (!ex); live = !(!ex); // 0fd90
    }
    if (live) {
        if (ex) v37 = vcc ? v19 : v12; // 0fd9c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0fda4
        m0 = ex; // 0fdac
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 0fdb4
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0fdbc
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v34))); // 0fdc0
        if (ex) v33 = 0x3f800000u; // 0fdc4
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0fdc8
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0fdcc
        vcc = ex && (asfloat(v36) < asfloat(v34)); // 0fdd0
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0fdd4
        if (ex) v33 = asuint(fmad(asfloat(v35), asfloat(v33), 1.0f)); // 0fddc
        ex = m0; // 0fde4
    }
    live = live || j_0fde8; j_0fde8 = false; // 0fde8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0fde8
        if (ex) v34 = asuint(fmad(asfloat(v25), asfloat(v18), asfloat(v34))); // 0fdec
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 0fdf0
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 0fdf4
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v36))); // 0fdf8
        vcc = ex && (abs(asfloat(v34)) < asfloat(v33)); // 0fdfc
        if (ex) v33 = vcc ? v35 : 0x3f800000u; // 0fe04
        ex = m26; // 0fe08
        heap55 = s32; // the heap view at that byte offset // 0fe0c
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 0fe14
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0fe18
        if (ex) v31 = asuint(fmul(asfloat(v17), asfloat(v31))); // 0fe1c
        if (ex) v30 = asuint(fmul(asfloat(v17), asfloat(v30))); // 0fe20
        s0 = 0x1b6u; // 0fe24
        s1 = 0xc00000u; // 0fe28
        s2 = 0x14000000u; // 0fe30
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0fe34
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0fe3c
        s3 = 0x0u; // 0fe44
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0fe48
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 0fe4c
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 0fe50
        if (ex) v25 = asuint(fmul(asfloat(v17), asfloat(v25))); // 0fe54
        m26 = ex; // 0fe58
        if (ex) v36 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0fe5c
        if (ex) { float4 t = heap_tex(heap55).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v34 = asuint(t.x); } // 0fe68
        vcc = ex && (0.0f > asfloat(v34)); // 0fe78
        if (ex) v35 = vcc ? 0x3f800000u : 0x0u; // 0fe7c
        if (ex) v37 = asuint(mul_legacy(asfloat(v35), asfloat(v24))); // 0fe84
        if (ex) v35 = 0x7fffffffu & v34; // 0fe88
        if (ex) v34 = vcc ? v15 : v37; // 0fe90
        ex = ex && (0xffffffffu == v21); // 0fe94
        j_0fef0 = j_0fef0 || (!ex); live = !(!ex); // 0fe98
    }
    if (live) {
        if (ex) v37 = vcc ? v19 : v12; // 0fea4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0feac
        m0 = ex; // 0feb4
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 0febc
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v35))); // 0fec4
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0fec8
        if (ex) v33 = 0x3f800000u; // 0fecc
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0fed0
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0fed4
        vcc = ex && (asfloat(v35) < asfloat(v36)); // 0fed8
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0fedc
        if (ex) v33 = asuint(fmad(asfloat(v34), asfloat(v33), 1.0f)); // 0fee4
        ex = m0; // 0feec
    }
    live = live || j_0fef0; j_0fef0 = false; // 0fef0
    if (live) {
        ex = m26 && !ex; scc = ex; // 0fef0
        if (ex) v36 = asuint(fmad(asfloat(v25), asfloat(v18), asfloat(v36))); // 0fef4
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 0fef8
        if (ex) v34 = asuint(fsub(1.0f, asfloat(v34))); // 0fefc
        if (ex) v35 = asuint(fsub(asfloat(v36), asfloat(v35))); // 0ff00
        vcc = ex && (abs(asfloat(v35)) < asfloat(v33)); // 0ff04
        if (ex) v33 = vcc ? v34 : 0x3f800000u; // 0ff0c
        ex = m26; // 0ff10
        heap56 = s32; // the heap view at that byte offset // 0ff14
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 0ff1c
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 0ff20
        if (ex) v31 = asuint(fmul(asfloat(v17), asfloat(v31))); // 0ff24
        if (ex) v30 = asuint(fmul(asfloat(v17), asfloat(v30))); // 0ff28
        s0 = 0x1b6u; // 0ff2c
        s1 = 0xc00000u; // 0ff30
        s2 = 0x14000000u; // 0ff38
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 0ff3c
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 0ff44
        s3 = 0x0u; // 0ff4c
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 0ff50
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 0ff54
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 0ff58
        if (ex) v25 = asuint(fmul(asfloat(v17), asfloat(v25))); // 0ff5c
        m26 = ex; // 0ff60
        if (ex) { float4 t = heap_tex(heap56).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v34 = asuint(t.x); } // 0ff68
        vcc = ex && (0.0f > asfloat(v34)); // 0ff78
        if (ex) v36 = 0x7fffffffu & v34; // 0ff7c
        if (ex) v35 = vcc ? 0x3f800000u : 0x0u; // 0ff84
        if (ex) v37 = asuint(mul_legacy(asfloat(v35), asfloat(v24))); // 0ff8c
        if (ex) v35 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 0ff90
        if (ex) v34 = vcc ? v15 : v37; // 0ff98
        ex = ex && (0xffffffffu == v21); // 0ff9c
        j_0fff8 = j_0fff8 || (!ex); live = !(!ex); // 0ffa0
    }
    if (live) {
        if (ex) v37 = vcc ? v19 : v12; // 0ffac
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 0ffb4
        m0 = ex; // 0ffbc
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 0ffc4
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v36))); // 0ffcc
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v35))); // 0ffd0
        if (ex) v33 = 0x3f800000u; // 0ffd4
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 0ffd8
        ex = ex && (asfloat(v39) < asfloat(v37)); // 0ffdc
        vcc = ex && (asfloat(v36) < asfloat(v35)); // 0ffe0
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 0ffe4
        if (ex) v33 = asuint(fmad(asfloat(v34), asfloat(v33), 1.0f)); // 0ffec
        ex = m0; // 0fff4
    }
    live = live || j_0fff8; j_0fff8 = false; // 0fff8
    if (live) {
        ex = m26 && !ex; scc = ex; // 0fff8
        if (ex) v35 = asuint(fmad(asfloat(v25), asfloat(v18), asfloat(v35))); // 0fffc
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 10000
        if (ex) v34 = asuint(fsub(1.0f, asfloat(v34))); // 10004
        if (ex) v35 = asuint(fsub(asfloat(v35), asfloat(v36))); // 10008
        vcc = ex && (abs(asfloat(v35)) < asfloat(v33)); // 1000c
        if (ex) v33 = vcc ? v34 : 0x3f800000u; // 10014
        ex = m26; // 10018
        heap57 = s32; // the heap view at that byte offset // 1001c
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 10024
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 10028
        if (ex) v31 = asuint(fmul(asfloat(v17), asfloat(v31))); // 1002c
        if (ex) v30 = asuint(fmul(asfloat(v17), asfloat(v30))); // 10030
        s0 = 0x1b6u; // 10034
        s1 = 0xc00000u; // 10038
        s2 = 0x14000000u; // 10040
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 10044
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 1004c
        s3 = 0x0u; // 10054
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 10058
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 1005c
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 10060
        if (ex) v25 = asuint(fmul(asfloat(v17), asfloat(v25))); // 10064
        m26 = ex; // 10068
        if (ex) { float4 t = heap_tex(heap57).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 10070
        vcc = ex && (0.0f > asfloat(v35)); // 10080
        if (ex) v36 = 0x7fffffffu & v35; // 10084
        if (ex) v34 = vcc ? 0x3f800000u : 0x0u; // 1008c
        if (ex) v37 = asuint(mul_legacy(asfloat(v34), asfloat(v24))); // 10094
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 10098
        if (ex) v35 = vcc ? v15 : v37; // 100a0
        ex = ex && (0xffffffffu == v21); // 100a4
        j_10100 = j_10100 || (!ex); live = !(!ex); // 100a8
    }
    if (live) {
        if (ex) v37 = vcc ? v19 : v12; // 100b4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 100bc
        m0 = ex; // 100c4
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 100cc
        if (ex) v38 = asuint(fsub(asfloat(v33), asfloat(v36))); // 100d4
        if (ex) v39 = asuint(fsub(asfloat(v33), asfloat(v34))); // 100d8
        if (ex) v33 = 0x3f800000u; // 100dc
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 100e0
        ex = ex && (asfloat(v39) < asfloat(v37)); // 100e4
        vcc = ex && (asfloat(v36) < asfloat(v34)); // 100e8
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 100ec
        if (ex) v33 = asuint(fmad(asfloat(v35), asfloat(v33), 1.0f)); // 100f4
        ex = m0; // 100fc
    }
    live = live || j_10100; j_10100 = false; // 10100
    if (live) {
        ex = m26 && !ex; scc = ex; // 10100
        if (ex) v34 = asuint(fmad(asfloat(v25), asfloat(v18), asfloat(v34))); // 10104
        if (ex) v33 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 10108
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 1010c
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v36))); // 10110
        vcc = ex && (abs(asfloat(v34)) < asfloat(v33)); // 10114
        if (ex) v33 = vcc ? v35 : 0x3f800000u; // 1011c
        ex = m26; // 10120
        heap58 = s32; // the heap view at that byte offset // 10124
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v31))); // 1012c
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 10130
        if (ex) v31 = asuint(fmul(asfloat(v17), asfloat(v31))); // 10134
        if (ex) v30 = asuint(fmul(asfloat(v17), asfloat(v30))); // 10138
        s0 = 0x1b6u; // 1013c
        s1 = 0xc00000u; // 10140
        s2 = 0x14000000u; // 10148
        if (ex) v34 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v26))); // 1014c
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 10154
        s3 = 0x0u; // 1015c
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 10160
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 10164
        if (ex) v23 = asuint(mul_legacy(asfloat(v33), asfloat(v23))); // 10168
        if (ex) v25 = asuint(fmul(asfloat(v17), asfloat(v25))); // 1016c
        m26 = ex; // 10170
        if (ex) v33 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 10174
        if (ex) { float4 t = heap_tex(heap58).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v34), asfloat(v35)), 0.0f); v34 = asuint(t.x); } // 10180
        vcc = ex && (0.0f > asfloat(v34)); // 10190
        if (ex) v36 = 0x7fffffffu & v34; // 10194
        if (ex) v35 = vcc ? 0x3f800000u : 0x0u; // 1019c
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v24))); // 101a4
        if (ex) v35 = vcc ? v15 : v35; // 101a8
        ex = ex && (0xffffffffu == v21); // 101ac
        j_10208 = j_10208 || (!ex); live = !(!ex); // 101b0
    }
    if (live) {
        if (ex) v37 = vcc ? v19 : v12; // 101bc
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 101c4
        m0 = ex; // 101cc
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 101d4
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v36))); // 101dc
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v33))); // 101e0
        if (ex) v34 = 0x3f800000u; // 101e4
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 101e8
        ex = ex && (asfloat(v39) < asfloat(v37)); // 101ec
        vcc = ex && (asfloat(v36) < asfloat(v33)); // 101f0
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 101f4
        if (ex) v34 = asuint(fmad(asfloat(v35), asfloat(v33), 1.0f)); // 101fc
        ex = m0; // 10204
    }
    live = live || j_10208; j_10208 = false; // 10208
    if (live) {
        ex = m26 && !ex; scc = ex; // 10208
        if (ex) v33 = asuint(fmad(asfloat(v25), asfloat(v18), asfloat(v33))); // 1020c
        if (ex) v34 = asuint(mul_legacy(asfloat(v25), asfloat(v18))); // 10210
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 10214
        if (ex) v33 = asuint(fsub(asfloat(v33), asfloat(v36))); // 10218
        vcc = ex && (abs(asfloat(v33)) < asfloat(v34)); // 1021c
        if (ex) v34 = vcc ? v35 : 0x3f800000u; // 10224
        ex = m26; // 10228
        heap59 = s32; // the heap view at that byte offset // 1022c
        if (ex) v33 = asuint(fadd(asfloat(v26), asfloat(v31))); // 10234
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 10238
        if (ex) v31 = asuint(fmul(asfloat(v17), asfloat(v31))); // 1023c
        if (ex) v30 = asuint(fmul(asfloat(v17), asfloat(v30))); // 10240
        s0 = 0x1b6u; // 10244
        s1 = 0xc00000u; // 10248
        s2 = 0x14000000u; // 10250
        if (ex) v26 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v33))); // 10254
        if (ex) v35 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 1025c
        s3 = 0x0u; // 10264
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 10268
        if (ex) v29 = asuint(fmul(asfloat(v17), asfloat(v29))); // 1026c
        m26 = ex; // 10270
        if (ex) { float4 t = heap_tex(heap59).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v26), asfloat(v35)), 0.0f); v35 = asuint(t.x); } // 10278
        vcc = ex && (0.0f > asfloat(v35)); // 10288
        if (ex) v36 = 0x7fffffffu & v35; // 1028c
        if (ex) v26 = vcc ? 0x3f800000u : 0x0u; // 10294
        if (ex) v37 = asuint(mul_legacy(asfloat(v26), asfloat(v24))); // 1029c
        if (ex) v26 = asuint(mul_legacy(asfloat(v34), asfloat(v23))); // 102a0
        if (ex) v23 = asuint(fmul(asfloat(v17), asfloat(v25))); // 102a4
        if (ex) v25 = asuint(fmad(asfloat(v29), asfloat(v32), asfloat(v28))); // 102a8
        if (ex) v35 = vcc ? v15 : v37; // 102b0
        ex = ex && (0xffffffffu == v21); // 102b4
        j_10310 = j_10310 || (!ex); live = !(!ex); // 102b8
    }
    if (live) {
        if (ex) v37 = vcc ? v19 : v12; // 102c4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 102cc
        m0 = ex; // 102d4
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 102dc
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v36))); // 102e4
        if (ex) v39 = asuint(fsub(asfloat(v34), asfloat(v25))); // 102e8
        if (ex) v34 = 0x3f800000u; // 102ec
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v38))); // 102f0
        ex = ex && (asfloat(v39) < asfloat(v37)); // 102f4
        vcc = ex && (asfloat(v36) < asfloat(v25)); // 102f8
        if (ex) v25 = vcc ? asuint(0.0f) : asuint(-1.0f); // 102fc
        if (ex) v34 = asuint(fmad(asfloat(v35), asfloat(v25), 1.0f)); // 10304
        ex = m0; // 1030c
    }
    live = live || j_10310; j_10310 = false; // 10310
    if (live) {
        ex = m26 && !ex; scc = ex; // 10310
        if (ex) v25 = asuint(fmad(asfloat(v23), asfloat(v18), asfloat(v25))); // 10314
        if (ex) v34 = asuint(mul_legacy(asfloat(v23), asfloat(v18))); // 10318
        if (ex) v35 = asuint(fsub(1.0f, asfloat(v35))); // 1031c
        if (ex) v25 = asuint(fsub(asfloat(v25), asfloat(v36))); // 10320
        vcc = ex && (abs(asfloat(v25)) < asfloat(v34)); // 10324
        if (ex) v34 = vcc ? v35 : 0x3f800000u; // 1032c
        ex = m26; // 10330
        heap60 = s32; // the heap view at that byte offset // 10334
        if (ex) v25 = asuint(fadd(asfloat(v33), asfloat(v31))); // 1033c
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v30))); // 10340
        if (ex) v31 = asuint(fmul(asfloat(v17), asfloat(v31))); // 10344
        if (ex) v30 = asuint(fmul(asfloat(v17), asfloat(v30))); // 10348
        s0 = 0x1b6u; // 1034c
        s1 = 0xc00000u; // 10350
        s2 = 0x14000000u; // 10358
        if (ex) v25 = asuint(fmad(asfloat(v31), asfloat(v32), asfloat(v25))); // 1035c
        if (ex) v27 = asuint(fmad(asfloat(v30), asfloat(v32), asfloat(v27))); // 10360
        s3 = 0x0u; // 10364
        m26 = ex; // 10368
        if (ex) { float4 t = heap_tex(heap60).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v27)), 0.0f); v27 = asuint(t.x); } // 10370
        if (ex) v25 = asuint(fadd(asfloat(v28), asfloat(v29))); // 1037c
        if (ex) v28 = asuint(fmul(asfloat(v17), asfloat(v29))); // 10380
        if (ex) v25 = asuint(fmad(asfloat(v28), asfloat(v32), asfloat(v25))); // 10384
        vcc = ex && (0.0f > asfloat(v27)); // 1038c
        if (ex) v30 = vcc ? 0x3f800000u : 0x0u; // 10390
        if (ex) v29 = asuint(mul_legacy(asfloat(v30), asfloat(v24))); // 10398
        if (ex) v24 = asuint(mul_legacy(asfloat(v34), asfloat(v26))); // 1039c
        if (ex) v26 = 0x7fffffffu & v27; // 103a0
        if (ex) v15 = vcc ? v15 : v29; // 103a8
        ex = ex && (0xffffffffu == v21); // 103ac
        j_10408 = j_10408 || (!ex); live = !(!ex); // 103b0
    }
    if (live) {
        if (ex) v12 = vcc ? v19 : v12; // 103bc
        if (ex) v19 = 0x3f800000u; // 103c0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 103c8
        m0 = ex; // 103d0
        if (ex) v23 = asuint(fadd(asfloat(s23), 1.0f)); // 103d8
        if (ex) v18 = asuint(fsub(asfloat(v23), asfloat(v26))); // 103e0
        if (ex) v17 = asuint(fsub(asfloat(v23), asfloat(v25))); // 103e4
        if (ex) v18 = asuint(mul_legacy(asfloat(v12), asfloat(v18))); // 103e8
        ex = ex && (asfloat(v17) < asfloat(v18)); // 103ec
        vcc = ex && (asfloat(v26) < asfloat(v25)); // 103f0
        if (ex) v12 = vcc ? asuint(0.0f) : asuint(-1.0f); // 103f4
        if (ex) v19 = asuint(fmad(asfloat(v15), asfloat(v12), 1.0f)); // 103fc
        ex = m0; // 10404
    }
    live = live || j_10408; j_10408 = false; // 10408
    if (live) {
        ex = m26 && !ex; scc = ex; // 10408
        if (ex) v12 = asuint(fmul(asfloat(v17), asfloat(v23))); // 1040c
        if (ex) v15 = asuint(fsub(1.0f, asfloat(v15))); // 10410
        if (ex) v25 = asuint(fmad(asfloat(v12), asfloat(v18), asfloat(v25))); // 10414
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v18))); // 10418
        if (ex) v17 = asuint(fsub(asfloat(v25), asfloat(v26))); // 1041c
        vcc = ex && (abs(asfloat(v17)) < asfloat(v12)); // 10420
        if (ex) v19 = vcc ? v15 : 0x3f800000u; // 10428
        ex = m26; // 1042c
        if (ex) v23 = asuint(mul_legacy(asfloat(v19), asfloat(v24))); // 10430
    }
    live = live || j_10434; j_10434 = false; // 10434
    if (live) {
        ex = m24; // 10434
        if (ex) v12 = asuint(fadd(-1.0f, asfloat(v23))); // 10438
        if (ex) v12 = asuint(fmad(asfloat(v12), asfloat(v13), 1.0f)); // 1043c
        if (ex) v13 = asuint(saturate(mul_legacy(asfloat(v14), asfloat(v16)))); // 10444
        if (ex) v14 = asuint(fsub(asfloat(v23), asfloat(v12))); // 1044c
        if (ex) v12 = asuint(saturate(fmad(asfloat(v14), asfloat(v13), asfloat(v12)))); // 10450
        if (ex) v22 = asuint(mul_legacy(asfloat(v12), asfloat(v22))); // 10458
    }
    live = live || j_1045c; j_1045c = false; // 1045c
    if (live) {
        ex = m28; // 1045c
        if (ex) v12 = asuint(fsub(1.0f, asfloat(v22))); // 10468
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 10470
        if (ex) v22 = asuint(fmad(asfloat(s0), asfloat(v12), asfloat(v22))); // 1047c
    }
    live = live || j_10480; j_10480 = false; // 10480
    if (live) {
        ex = m66; // 10480
    }
    live = live || j_10484; j_10484 = false; // 10484
    if (live) {
        ex = m64 && !ex; scc = ex; // 10484
        j_14ac8 = j_14ac8 || (!ex); live = !(!ex); // 10488
    }
    if (live) {
        if (ex) v32 = v28 >> (0x6u & 31u); // 10494
        vcc = ex && (0.0f == asfloat(v40)); // 10498
        if (ex) v32 = 0x1u & v32; // 1049c
        if (ex) { float4 t = tex(e_0_4a0).Load(int3(uint2(v30, v5), 0)); v22 = asuint(t.x); } // 104a4
        { uint2 w = raw_const(e_1_80, sh_1_80, 8u); s25 = view_dword(w, 0u); } // 104d0
        { uint2 w = cbv_at(e_1_120, 280u); s24 = view_dword(w, 0u); } // 104d8
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 104e0
        m0 = ex && (0x1u == v32); // 104ec
        vcc = vcc && m0; scc = vcc; // 104f4
        s2 = s24 >> (0x1u & 31u); scc = s2 != 0u; // 104fc
        s0 = 0x1u & s2; scc = s0 != 0u; // 10500
        scc = s0 == 0x1u; // 10504
        m66 = scc ? ex : false; // 10508
        if (ex) v22 = asuint(fsub(asfloat(v99), asfloat(v22))); // 10510
        if (ex) v22 = asuint(rcp_(asfloat(v22))); // 10514
        if (ex) v22 = asuint(mul_legacy(asfloat(s25), asfloat(v22))); // 10518
        if (ex) v32 = vcc ? v22 : v16; // 1051c
        if (ex) v22 = 0x3f800000u; // 10520
        vcc = ex && !m58; scc = vcc; // 10524
        if (ex) v50 = asuint(fmad(asfloat(v32), asfloat(v13), asfloat(s22))); // 10528
        if (ex) v44 = asuint(fmad(asfloat(v32), asfloat(v14), asfloat(s21))); // 10530
        if (ex) v49 = asuint(fmad(asfloat(v32), asfloat(v12), asfloat(s20))); // 10538
        j_10674 = j_10674 || (!vcc); live = !(!vcc); // 10540
    }
    if (live) {
        if (ex) v48 = 0x0u; // 10554
        { uint2 w = raw_const(e_0_120, sh_0_120, 580u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); } // 1055c
        { uint2 w = cbv_at(e_1_e0, 528u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); } // 10564
        { uint2 w = cbv_at(e_1_e0, 560u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); s2 = view_dword(w, 2u); s3 = view_dword(w, 3u); } // 1056c
        if (ex) v22 = asuint(mul_legacy(asfloat(s8), asfloat(v49))); // 10578
        if (ex) v40 = asuint(mul_legacy(asfloat(s12), asfloat(v49))); // 1057c
        if (ex) v41 = asuint(mul_legacy(asfloat(s0), asfloat(v49))); // 10580
        if (ex) v22 = asuint(fmad(asfloat(s9), asfloat(v44), asfloat(v22))); // 10584
        if (ex) v40 = asuint(fmad(asfloat(s13), asfloat(v44), asfloat(v40))); // 10588
        if (ex) v41 = asuint(fmad(asfloat(s1), asfloat(v44), asfloat(v41))); // 1058c
        if (ex) v22 = asuint(fmad(asfloat(s10), asfloat(v50), asfloat(v22))); // 10590
        if (ex) v40 = asuint(fmad(asfloat(s14), asfloat(v50), asfloat(v40))); // 10594
        if (ex) v41 = asuint(fmad(asfloat(s2), asfloat(v50), asfloat(v41))); // 10598
        if (ex) v33 = asuint(fadd(asfloat(s11), asfloat(v22))); // 1059c
        if (ex) v40 = asuint(fadd(asfloat(s15), asfloat(v40))); // 105a0
        if (ex) v22 = asuint(fadd(asfloat(s3), asfloat(v41))); // 105a4
        if (ex) v41 = 0x3f800000u; // 105a8
        if (ex) v46 = asuint(fmad(asfloat(v33), 2.0f, -1.0f)); // 105ac
        if (ex) v47 = asuint(fmad(asfloat(v40), 2.0f, -1.0f)); // 105b4
        m0 = ex && (abs(asfloat(v46)) <= 1.0f); // 105c0
        m2 = ex && (abs(asfloat(v47)) <= 1.0f); // 105c8
        if (ex) v43 = 0x7fffffffu & v46; // 105d0
        if (ex) v51 = 0x7fffffffu & v47; // 105d8
        if (ex) v47 = v48; // 105e0
        if (ex) v46 = v48; // 105e4
        m0 = m0 && m2; scc = m0; // 105e8
        { bool t = m0; m18 = ex; ex = ex && t; scc = ex; } // 105ec
        j_10640 = j_10640 || (!ex); live = !(!ex); // 105f0
    }
    if (live) {
        if (ex) v41 = 0x3f800000u; // 105fc
        s0 = 0x92u; // 10600
        s1 = 0xc00000u; // 10604
        s2 = 0x14500000u; // 1060c
        s3 = 0x0u; // 10614
        if (ex) { float4 t = tex(e_0_4e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v33), asfloat(v40)), asfloat(v41)); v46 = asuint(t.x); v47 = asuint(t.y); v48 = asuint(t.z); } // 1061c
        if (ex) v33 = asuint(vmax(asfloat(v43), asfloat(v51))); // 10628
        if (ex) v33 = asuint(fadd(-0.9f, asfloat(v33))); // 1062c
        if (ex) v41 = asuint(saturate(mul_legacy(10.0f, asfloat(v33)))); // 10634
    }
    live = live || j_10640; j_10640 = false; // 10640
    if (live) {
        ex = m18; // 10640
        if (ex) v22 = asuint(fmad(asfloat(v47), asfloat(v22), fneg(asfloat(v46)))); // 10648
        if (ex) v22 = asuint(vmax(0.0f, asfloat(v22))); // 10650
        if (ex) v22 = asuint(vmin(asfloat(v48), asfloat(v22))); // 10654
        if (ex) v22 = asuint(mul_legacy(-1.442695f, asfloat(v22))); // 10658
        if (ex) v22 = asuint(exp2_(asfloat(v22))); // 10660
        if (ex) v22 = asuint(saturate(fadd(asfloat(v22), asfloat(s17)))); // 10664
        if (ex) v33 = asuint(fsub(asfloat(s16), asfloat(v22))); // 1066c
        if (ex) v22 = asuint(fmad(asfloat(v33), asfloat(v41), asfloat(v22))); // 10670
    }
    live = live || j_10674; j_10674 = false; // 10674
    if (live) {
        if (ex) v48 = uint(int(asfloat(v36))); // 1067c
        if (ex) v43 = uint(int(asfloat(v6))); // 10680
        if (ex) v52 = 0x0u; // 10684
        s72 = s24 & 0x2u; scc = s72 != 0u; // 10690
        if (ex) v40 = 0x3fu & v48; // 10694
        if (ex) v36 = 0x3fu & v43; // 10698
        vcc = ex && (0x0u == v31); // 1069c
        if (ex) v41 = v52; // 106a0
        if (ex) v38 = asuint(mul_legacy(asfloat(v32), asfloat(v38))); // 106a4
        if (ex) v51 = asuint(mul_legacy(asfloat(v32), asfloat(v37))); // 106a8
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v40, v36, v52), 0)); v6 = asuint(t.x); } // 106b0
        s8 = s88 & 0x3fu; scc = s8 != 0u; // 106c0
        if (ex) v53 = asuint(float(s8 & 0xffu)); // 106c4
        { uint2 w = cbv_at(e_1_e0, 136u); s58 = view_dword(w, 0u); s59 = view_dword(w, 1u); } // 106c8
        { uint2 w = cbv_at(e_1_e0, 452u); s2 = view_dword(w, 0u); } // 106d0
        m0 = ex && (0.0f < asfloat(v45)); // 106dc
        if (ex) v37 = asuint(mul_legacy(0.618034f, asfloat(v53))); // 106e4
        scc = s2 != 0x0u; // 106f0
        m70 = scc ? ex : false; // 106f4
        scc = s58 != 0x0u; // 106f8
        m68 = scc ? ex : false; // 106fc
        m2 = vcc && m0; scc = m2; // 10700
        if (ex) v6 = asuint(fmad(0.618034f, asfloat(v53), asfloat(v6))); // 10708
        if (ex) v6 = asuint(fract_(asfloat(v6))); // 10710
        if (ex) v33 = asuint(trunc_(asfloat(v6))); // 10714
        if (ex) v33 = asuint(fsub(asfloat(v6), asfloat(v33))); // 10718
        if (ex) v46 = asuint(cos_turns(asfloat(v33))); // 1071c
        if (ex) v47 = asuint(sin_turns(asfloat(v33))); // 10720
        if (ex) v33 = asuint(mul_legacy(asfloat(v32), asfloat(v39))); // 10724
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 10728
        j_10780 = j_10780 || (!ex); live = !(!ex); // 1072c
    }
    if (live) {
        if (ex) { uint2 w = raw_at(e_0_260, sh_0_260, v35 * STRIDE_0_260 + 12u); v35 = view_dword(w, 0u); } // 10744
        if (ex) v35 = v35 >> (0x10u & 31u); // 10750
        if (ex) { uint2 w = raw_at(e_0_60, sh_0_60, v35 * STRIDE_0_60 + 24u); v35 = view_dword(w, 0u); } // 10754
        if (ex) v39 = 0x300000u & v35; // 10760
        if (ex) v52 = bfe_u32(v35, 0x14u, 0x1u); // 10768
        vcc = ex && (0x200000u == v39); // 10770
        if (ex) v41 = vcc ? 0x1u : 0x0u; // 10778
    }
    live = live || j_10780; j_10780 = false; // 10780
    if (live) {
        ex = m2; // 10780
        if (ex) v39 = 0x0u; // 1078c
        m2 = ex && (0x0u != v52); // 10790
        if (ex) v45 = v39; // 10798
        if (ex) v35 = v39; // 1079c
        { uint2 w = cbv_at(e_1_e0, 60u); s8 = view_dword(w, 0u); } // 107a4
        scc = s8 != 0x0u; // 107b0
        j_127e8 = j_127e8 || (!scc); live = !(!scc); // 107b4
    }
    if (live) {
        if (ex) v14 = asuint(mul_legacy(asfloat(v25), asfloat(v14))); // 107c0
        vcc = ex && (0x6u != v34); // 107c4
        if (ex) v12 = asuint(fmad(asfloat(v26), fneg(asfloat(v12)), fneg(asfloat(v14)))); // 107c8
        if (ex) v14 = asuint(fmul(vmin(abs(asfloat(v42)), asfloat(s90)), 0.5f)); // 107d0
        if (ex) v12 = asuint(fmad(fneg(asfloat(v24)), asfloat(v13), asfloat(v12))); // 107d8
        if (ex) v13 = asuint(mul_legacy(asfloat(s89), -0.5f)); // 107e0
        if (ex) v39 = vcc ? v14 : 0x0u; // 107e8
        vcc = ex && m70; scc = vcc; // 107ec
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v42))); // 107f0
        { uint2 w = cbv_at(e_1_e0, 80u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); s32 = view_dword(w, 4u); s33 = view_dword(w, 5u); s34 = view_dword(w, 6u); s35 = view_dword(w, 7u); } // 107f8
        { uint2 w = cbv_at(e_1_e0, 336u); s48 = view_dword(w, 0u); s49 = view_dword(w, 1u); s50 = view_dword(w, 2u); s51 = view_dword(w, 3u); } // 10800
        { uint2 w = cbv_at(e_1_e0, 144u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 10808
        { uint2 w = cbv_at(e_1_e0, 208u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); s24 = view_dword(w, 8u); s25 = view_dword(w, 9u); s26 = view_dword(w, 10u); s27 = view_dword(w, 11u); s28 = view_dword(w, 12u); s29 = view_dword(w, 13u); s30 = view_dword(w, 14u); s31 = view_dword(w, 15u); } // 10814
        if (ex) v12 = asuint(med3_f32(asfloat(v12), asfloat(v13), asfloat(s90))); // 1081c
        m14 = ex && (0x0u != v41); // 10824
        if (ex) v41 = asuint(fmad(fneg(asfloat(s75)), asfloat(v6), 0.5f)); // 1082c
        if (ex) v39 = asuint(fmad(1.5f, abs(asfloat(v12)), asfloat(v39))); // 10834
        if (ex) v45 = s32; // 10840
        if (ex) v34 = asuint(mul_legacy(0.25f, asfloat(s51))); // 10844
        if (ex) v13 = asuint(fmad(asfloat(s32), fneg(asfloat(s50)), asfloat(v41))); // 10850
        if (ex) v35 = asuint(fmad(asfloat(s8), asfloat(v51), asfloat(s16))); // 1085c
        if (ex) v42 = asuint(fmad(asfloat(s9), asfloat(v38), asfloat(s17))); // 10864
        if (ex) v14 = asuint(fmad(asfloat(s33), fneg(asfloat(s50)), asfloat(v41))); // 1086c
        if (ex) v53 = asuint(fmad(asfloat(s34), fneg(asfloat(s50)), asfloat(v41))); // 10874
        if (ex) v41 = asuint(fmad(asfloat(s10), asfloat(v33), asfloat(s18))); // 1087c
        if (ex) v12 = asuint(vmax(abs(asfloat(v35)), abs(asfloat(v42)))); // 10884
        j_108b0 = j_108b0 || (!vcc); live = !(!vcc); // 1088c
    }
    if (live) {
        if (ex) v52 = asuint(fadd(-0.5f, asfloat(v41))); // 10890
        if (ex) v52 = asuint(fadd(-0.4f, abs(asfloat(v52)))); // 10894
        if (ex) v52 = asuint(vmax(0.0f, asfloat(v52))); // 108a0
        if (ex) v52 = asuint(mul_legacy(5.0000005f, asfloat(v52))); // 108a4
        if (ex) v12 = asuint(vmax(asfloat(v52), asfloat(v12))); // 108ac
    }
    live = live || j_108b0; j_108b0 = false; // 108b0
    if (live) {
        if (ex) v54 = 0x8u; // 108b0
        m12 = ex; // 108b4
        ex = ex && (asfloat(v12) < asfloat(v13)); // 108b8
        j_10934 = j_10934 || (!ex); live = !(!ex); // 108bc
    }
    if (live) {
        if (ex) v13 = 0xffffffffu; // 108c8
        { uint2 w = raw_const(e_0_140, sh_0_140, 1324u); s8 = view_dword(w, 0u); } // 108d0
        scc = s8 != 0x3f800000u; // 108dc
        j_10928 = j_10928 || (!scc); live = !(!scc); // 108e0
    }
    if (live) {
        if (ex) v13 = uint(asfloat(s76)); // 108e4
        if (ex) v13 = v13 * v43; // 108f0
        if (ex) v13 = v13 + v48; // 108f8
        if (ex) v52 = v13 >> (0x5u & 31u); // 108fc
        if (ex) v13 = 0x1u << (v13 & 31u); // 10900
        if (ex) { uint2 w = raw_at(e_0_220, sh_0_220, v52 * STRIDE_0_220 + 0u); v52 = view_dword(w, 0u); } // 1090c
        if (ex) v13 = v13 & v52; // 10918
        vcc = ex && (0x0u != v13); // 1091c
        if (ex) v13 = vcc ? 0xffffffffu : 0x0u; // 10920
    }
    live = live || j_10928; j_10928 = false; // 10928
    if (live) {
        vcc = ex && (0xffffffffu == v13); // 10928
        if (ex) v54 = vcc ? 0x9u : 0x8u; // 1092c
    }
    live = live || j_10934; j_10934 = false; // 10934
    if (live) {
        ex = m12; // 10934
        { uint2 w = cbv_at(e_1_e0, 144u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 10938
        vcc = ex && m70; scc = vcc; // 10940
        if (ex) v56 = asuint(fmad(asfloat(s36), asfloat(v51), asfloat(s20))); // 10948
        if (ex) v57 = asuint(fmad(asfloat(s37), asfloat(v38), asfloat(s21))); // 10950
        if (ex) v52 = asuint(fmad(asfloat(s38), asfloat(v33), asfloat(s22))); // 10958
        if (ex) v13 = asuint(vmax(abs(asfloat(v56)), abs(asfloat(v57)))); // 10960
        j_1098c = j_1098c || (!vcc); live = !(!vcc); // 10968
    }
    if (live) {
        if (ex) v55 = asuint(fadd(-0.5f, asfloat(v52))); // 1096c
        if (ex) v55 = asuint(fadd(-0.4f, abs(asfloat(v55)))); // 10970
        if (ex) v55 = asuint(vmax(0.0f, asfloat(v55))); // 1097c
        if (ex) v55 = asuint(mul_legacy(5.0000005f, asfloat(v55))); // 10980
        if (ex) v13 = asuint(vmax(asfloat(v55), asfloat(v13))); // 10988
    }
    live = live || j_1098c; j_1098c = false; // 1098c
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 1098c
        if (ex) v55 = 0x2u | v54; // 10994
        m8 = ex && (asfloat(v13) < asfloat(v14)); // 10998
        vcc = ex && m70; scc = vcc; // 109a0
        if (ex) v60 = m8 ? v55 : v54; // 109a4
        if (ex) v58 = asuint(fmad(asfloat(s40), asfloat(v51), asfloat(s24))); // 109b0
        if (ex) v59 = asuint(fmad(asfloat(s41), asfloat(v38), asfloat(s25))); // 109b8
        if (ex) v54 = asuint(fmad(asfloat(s42), asfloat(v33), asfloat(s26))); // 109c0
        if (ex) v14 = asuint(vmax(abs(asfloat(v58)), abs(asfloat(v59)))); // 109c8
        j_109f4 = j_109f4 || (!vcc); live = !(!vcc); // 109d0
    }
    if (live) {
        if (ex) v55 = asuint(fadd(-0.5f, asfloat(v54))); // 109d4
        if (ex) v55 = asuint(fadd(-0.4f, abs(asfloat(v55)))); // 109d8
        if (ex) v55 = asuint(vmax(0.0f, asfloat(v55))); // 109e4
        if (ex) v55 = asuint(mul_legacy(5.0000005f, asfloat(v55))); // 109e8
        if (ex) v14 = asuint(vmax(asfloat(v55), asfloat(v14))); // 109f0
    }
    live = live || j_109f4; j_109f4 = false; // 109f4
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 144u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); s36 = view_dword(w, 4u); s37 = view_dword(w, 5u); s38 = view_dword(w, 6u); s39 = view_dword(w, 7u); s40 = view_dword(w, 8u); s41 = view_dword(w, 9u); s42 = view_dword(w, 10u); s43 = view_dword(w, 11u); s44 = view_dword(w, 12u); s45 = view_dword(w, 13u); s46 = view_dword(w, 14u); s47 = view_dword(w, 15u); } // 109f4
        if (ex) v55 = s30; // 109fc
        if (ex) v61 = 0x4u | v60; // 10a00
        vcc = ex && (asfloat(v14) < asfloat(v53)); // 10a04
        if (ex) v53 = vcc ? v61 : v60; // 10a08
        vcc = ex && m70; scc = vcc; // 10a0c
        if (ex) v51 = asuint(fmad(asfloat(s44), asfloat(v51), asfloat(s28))); // 10a14
        if (ex) v38 = asuint(fmad(asfloat(s45), asfloat(v38), asfloat(s29))); // 10a1c
        if (ex) v55 = asuint(fmad(asfloat(s46), asfloat(v33), asfloat(v55))); // 10a24
        if (ex) v33 = asuint(vmax(abs(asfloat(v51)), abs(asfloat(v38)))); // 10a28
        j_10a54 = j_10a54 || (!vcc); live = !(!vcc); // 10a30
    }
    if (live) {
        if (ex) v60 = asuint(fadd(-0.5f, asfloat(v55))); // 10a34
        if (ex) v60 = asuint(fadd(-0.4f, abs(asfloat(v60)))); // 10a38
        if (ex) v60 = asuint(vmax(0.0f, asfloat(v60))); // 10a44
        if (ex) v60 = asuint(mul_legacy(5.0000005f, asfloat(v60))); // 10a48
        if (ex) v33 = asuint(vmax(asfloat(v60), asfloat(v33))); // 10a50
    }
    live = live || j_10a54; j_10a54 = false; // 10a54
    if (live) {
        if (ex) v53 = firstbitlow(v53); // 10a54
        s43 = 0x0u; // 10a70
        vcc = ex && (0x1u == v53); // 10a74
        m12 = ex && (0x2u == v53); // 10a78
        m10 = ex && (0x3u == v53); // 10a80
        if (ex) v60 = asuint(float(int(v53))); // 10a88
        s42 = 0x14500000u; // 10a8c
        if (ex) v42 = vcc ? v57 : v42; // 10a94
        if (ex) v35 = vcc ? v56 : v35; // 10a98
        s41 = 0xc00000u; // 10a9c
        if (ex) v56 = asuint(fadd(0.5f, asfloat(v60))); // 10aa4
        s40 = 0x92u; // 10aa8
        if (ex) v42 = m12 ? v59 : v42; // 10aac
        if (ex) v35 = m12 ? v58 : v35; // 10ab4
        if (ex) v59 = asuint(fadd(-35.0f, asfloat(v32))); // 10abc
        if (ex) v60 = asuint(fadd(asfloat(v60), asfloat(v60))); // 10ac4
        if (ex) v63 = asuint(rcp_(asfloat(s48))); // 10ac8
        if (ex) v38 = m10 ? v38 : v42; // 10acc
        if (ex) v35 = m10 ? v51 : v35; // 10ad4
        if (ex) v42 = 0x9u + v53; // 10adc
        if (ex) v59 = asuint(saturate(mul_legacy(-0.05f, asfloat(v59)))); // 10ae0
        if (ex) v41 = vcc ? v52 : v41; // 10aec
        if (ex) v38 = asuint(fadd(asfloat(v56), asfloat(v38))); // 10af0
        if (ex) v35 = asuint(fadd(0.5f, asfloat(v35))); // 10af4
        if (ex) { uint2 w = cbv_at_index(e_1_e0, v42 * 16u + 8u); v42 = view_dword(w, 0u); } // 10afc
        if (ex) v59 = asuint(fmad(asfloat(v60), asfloat(v59), 1.0f)); // 10b04
        if (ex) v54 = m12 ? v54 : v41; // 10b0c
        if (ex) v38 = asuint(mul_legacy(0.25f, asfloat(v38))); // 10b14
        if (ex) { float4 t = tex(e_0_3e0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v35), asfloat(v38)), 0.0f); v56 = asuint(t.x); v57 = asuint(t.y); v58 = asuint(t.z); } // 10b1c
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 10b34
        { uint2 w = cbv_at(e_1_120, 292u); s32 = view_dword(w, 0u); } // 10b40
        { uint2 w = cbv_at(e_1_e0, 272u); s20 = view_dword(w, 0u); s21 = view_dword(w, 1u); s22 = view_dword(w, 2u); s23 = view_dword(w, 3u); s24 = view_dword(w, 4u); s25 = view_dword(w, 5u); s26 = view_dword(w, 6u); s27 = view_dword(w, 7u); } // 10b48
        { uint2 w = cbv_at(e_1_e0, 304u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 10b50
        if (ex) v51 = asuint(mul_legacy(asfloat(s17), asfloat(v25))); // 10b58
        if (ex) v51 = asuint(fmad(asfloat(s16), asfloat(v26), asfloat(v51))); // 10b5c
        if (ex) v51 = asuint(fmad(asfloat(s18), asfloat(v24), asfloat(v51))); // 10b60
        if (ex) v61 = s25; // 10b68
        if (ex) v62 = s21; // 10b6c
        if (ex) v61 = vcc ? v61 : s24; // 10b70
        if (ex) v60 = vcc ? v62 : s20; // 10b74
        if (ex) v62 = s29; // 10b78
        if (ex) v52 = vcc ? v62 : s28; // 10b7c
        m8 = ex && (1.0f == asfloat(v57)); // 10b84
        m16 = ex && (1.0f == asfloat(v56)); // 10b8c
        if (ex) v57 = m12 ? s26 : v61; // 10b94
        if (ex) v56 = asuint(rcp_(asfloat(v59))); // 10b9c
        if (ex) v59 = m12 ? s22 : v60; // 10ba0
        if (ex) v60 = asuint(saturate(fadd(asfloat(v51), 1.0f))); // 10ba8
        m18 = ex && (1.0f == asfloat(v58)); // 10bb0
        m8 = m16 && m8; scc = m8; // 10bb8
        if (ex) v58 = m12 ? s30 : v52; // 10bbc
        if (ex) v41 = m10 ? s23 : v59; // 10bc4
        if (ex) v57 = m10 ? s27 : v57; // 10bcc
        if (ex) v59 = asuint(mul_legacy(asfloat(v60), asfloat(v63))); // 10bd4
        m8 = m18 && m8; scc = m8; // 10bd8
        if (ex) v52 = m10 ? v55 : v54; // 10bdc
        m16 = m8 && ex; scc = m16; // 10be4
        if (ex) v55 = asuint(mul_legacy(asfloat(v56), asfloat(v39))); // 10be8
        m16 = m16 != ex; scc = m16; // 10bec
        if (ex) v56 = m10 ? s31 : v58; // 10bf0
        if (ex) v57 = asuint(fmad(asfloat(v59), asfloat(v57), asfloat(v41))); // 10bf8
        m8 = ex && (0.0f < asfloat(v51)); // 10c00
    }
    // ---- exchange count 9: s_bcnt1 of s[16:17] at 10c08. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m16) InterlockedAdd(xcount[9u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_9 = xcount[9u * 2u + (gi >> 6u)];
    if (live) {
        s16 = xc_9; scc = s16 != 0u; // s_bcnt1 over the console wave: exchange count 9 // 10c08
        s18 = scc ? 0x0u : 0x1u; // 10c0c
        m16 = ex && (0x0u == v53); // 10c10
        scc = s32 != 0x0u; // 10c18
        if (ex) v54 = v6; // 10c1c
        if (ex) v39 = v41; // 10c20
        if (ex) v53 = asuint(vmin(asfloat(v57), asfloat(v56))); // 10c24
        if (ex) v52 = asuint(fmad(fneg(asfloat(v55)), asfloat(v42), asfloat(v52))); // 10c28
        m42 = ex && (s18 != 0x0u); // 10c30
        m40 = scc ? ex : false; // 10c38
        m14 = m14 && m8; scc = m14; // 10c3c
        m14 = m16 && m14; scc = m14; // 10c40
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 10c44
        if (ex) v39 = asuint(fsub(1.0f, abs(asfloat(v51)))); // 10c48
        if (ex) v39 = asuint(fmad(7.0f, asfloat(v39), 2.0f)); // 10c50
        if (ex) v54 = asuint(fadd(asfloat(v39), asfloat(v6))); // 10c5c
        if (ex) v39 = asuint(mul_legacy(asfloat(v39), asfloat(v41))); // 10c60
        ex = m14; // 10c64
        if (ex) v39 = asuint(fsub(asfloat(v52), asfloat(v39))); // 10c78
        if (ex) v51 = asuint(fsub(1.0f, asfloat(v22))); // 10c7c
        if (ex) v39 = asuint(fmad(fneg(asfloat(v53)), asfloat(v54), asfloat(v39))); // 10c80
        if (ex) v51 = asuint(saturate(mul_legacy(1.3333334f, asfloat(v51)))); // 10c88
        { uint2 w = cbv_at(e_0_860, 1852u); s44 = view_dword(w, 0u); } // 10c98
        { uint2 w = cbv_at(e_0_860, 1856u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); s30 = view_dword(w, 2u); s31 = view_dword(w, 3u); } // 10ca0
        { uint2 w = cbv_at(e_1_100, 192u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 10ca8
        s14 = s44 & 0x3u; scc = s14 != 0u; // 10cb4
        if (ex) v50 = asuint(fsub(asfloat(v50), asfloat(s18))); // 10cb8
        scc = s14 != 0x0u; // 10cbc
        m18 = scc ? ex : false; // 10cc0
        m14 = ex && (asfloat(s31) > asfloat(v50)); // 10cc4
        m14 = m14 && m18; scc = m14; // 10ccc
        { bool t = m14; m14 = ex; ex = ex && t; scc = ex; } // 10cd0
        j_10fb4 = j_10fb4 || (!ex); live = !(!ex); // 10cd4
    }
    if (live) {
        if (ex) v52 = s30; // 10ce0
        if (ex) v54 = s29; // 10ce4
        if (ex) v55 = s28; // 10ce8
        s18 = s44 & 0x8u; scc = s18 != 0u; // 10cec
        scc = s18 != 0x0u; // 10cf0
        { uint2 w = cbv_at(e_0_860, 1840u); s32 = view_dword(w, 0u); s33 = view_dword(w, 1u); s34 = view_dword(w, 2u); s35 = view_dword(w, 3u); } // 10cf8
        if (ex) v53 = s34; // 10d04
        if (ex) v56 = s33; // 10d08
        if (ex) v57 = s32; // 10d0c
        j_10ed8 = j_10ed8 || (!scc); live = !(!scc); // 10d10
    }
    if (live) {
        if (ex) v49 = asuint(fsub(asfloat(v49), asfloat(s16))); // 10d14
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(s17))); // 10d18
        s76 = 0x92u; // 10d24
        s77 = 0xc00000u; // 10d28
        s78 = 0x14500000u; // 10d30
        s79 = 0x0u; // 10d38
        { uint2 w = cbv_at(e_0_8a0, 0u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 10d40
        if (ex) v54 = asuint(mul_legacy(asfloat(s22), 0.5f)); // 10d4c
        if (ex) v55 = asuint(mul_legacy(asfloat(s23), 0.5f)); // 10d54
        if (ex) v56 = asuint(fmad(-0.5f, asfloat(s22), asfloat(v49))); // 10d5c
        if (ex) v57 = asuint(fmad(-0.5f, asfloat(s23), asfloat(v44))); // 10d64
        if (ex) v52 = asuint(rcp_(asfloat(s22))); // 10d6c
        if (ex) v56 = asuint(fsub(asfloat(v56), asfloat(s20))); // 10d70
        if (ex) v57 = asuint(fsub(asfloat(v57), asfloat(s21))); // 10d74
        if (ex) v54 = asuint(rcp_(asfloat(v54))); // 10d78
        if (ex) v55 = asuint(rcp_(asfloat(v55))); // 10d7c
        if (ex) v54 = asuint(saturate(mul_legacy(abs(asfloat(v56)), asfloat(v54)))); // 10d80
        if (ex) v53 = asuint(rcp_(asfloat(s23))); // 10d88
        if (ex) v55 = asuint(saturate(mul_legacy(abs(asfloat(v57)), asfloat(v55)))); // 10d8c
        if (ex) v56 = asuint(rcp_(asfloat(s18))); // 10d94
        if (ex) v60 = asuint(vmax(asfloat(v54), asfloat(v55))); // 10d98
        if (ex) v54 = asuint(fsub(asfloat(v49), asfloat(s20))); // 10d9c
        if (ex) v55 = asuint(fsub(asfloat(v44), asfloat(s21))); // 10da0
        if (ex) v49 = asuint(fsub(asfloat(v49), asfloat(s16))); // 10dac
        if (ex) v57 = asuint(rcp_(asfloat(s19))); // 10db0
        if (ex) v61 = asuint(mul_legacy(asfloat(v54), asfloat(v52))); // 10db4
        if (ex) v62 = asuint(fmad(fneg(asfloat(v55)), asfloat(v53), 1.0f)); // 10db8
        if (ex) v44 = asuint(fsub(asfloat(v44), asfloat(s17))); // 10dc0
        if (ex) v49 = asuint(mul_legacy(asfloat(v49), asfloat(v56))); // 10dc4
        if (ex) v60 = asuint(fadd(-0.8f, asfloat(v60))); // 10dc8
        if (ex) v44 = asuint(fmad(fneg(asfloat(v44)), asfloat(v57), 1.0f)); // 10dd0
        if (ex) v60 = asuint(saturate(mul_legacy(5.0000005f, asfloat(v60)))); // 10dd8
        if (ex) v63 = asuint(fadd(fmul(-2.0f, asfloat(v60)), 3.0f)); // 10de4
        if (ex) v60 = asuint(mul_legacy(asfloat(v60), asfloat(v60))); // 10dec
        if (ex) { float4 t = tex(e_0_4c0).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v52 = asuint(t.x); v53 = asuint(t.y); v54 = asuint(t.z); v55 = asuint(t.w); } // 10df4
        if (ex) v60 = asuint(mul_legacy(asfloat(v60), asfloat(v63))); // 10e0c
        if (ex) { float4 t = tex(e_0_380).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v49), asfloat(v44)), 0.0f); v56 = asuint(t.x); v57 = asuint(t.y); v58 = asuint(t.z); v59 = asuint(t.w); } // 10e14
        if (ex) v56 = asuint(fsub(asfloat(v56), asfloat(v52))); // 10e30
        if (ex) v57 = asuint(fsub(asfloat(v57), asfloat(v53))); // 10e34
        if (ex) v58 = asuint(fsub(asfloat(v58), asfloat(v54))); // 10e38
        if (ex) v59 = asuint(fsub(asfloat(v59), asfloat(v55))); // 10e3c
        if (ex) v63 = asuint(fmad(asfloat(v60), asfloat(v56), asfloat(v52))); // 10e40
        if (ex) v64 = asuint(fmad(asfloat(v60), asfloat(v57), asfloat(v53))); // 10e48
        if (ex) v65 = asuint(fmad(asfloat(v60), asfloat(v58), asfloat(v54))); // 10e50
        if (ex) v66 = asuint(fmad(asfloat(v60), asfloat(v59), asfloat(v55))); // 10e58
        if (ex) { float4 t = tex(e_0_720).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v52 = asuint(t.x); v53 = asuint(t.y); v54 = asuint(t.z); v55 = asuint(t.w); } // 10e64
        if (ex) { float4 t = tex(e_0_340).SampleLevel(SAMPLER_00000092_00c00000_14500000_00000000, float2(asfloat(v49), asfloat(v44)), 0.0f); v56 = asuint(t.x); v57 = asuint(t.y); v58 = asuint(t.z); v59 = asuint(t.w); } // 10e80
        if (ex) v44 = asuint(fsub(asfloat(v56), asfloat(v52))); // 10e90
        if (ex) v49 = asuint(fsub(asfloat(v57), asfloat(v53))); // 10e94
        if (ex) v56 = asuint(fsub(asfloat(v58), asfloat(v54))); // 10e98
        if (ex) v57 = asuint(fsub(asfloat(v59), asfloat(v55))); // 10e9c
        if (ex) v44 = asuint(fmad(asfloat(v60), asfloat(v44), asfloat(v52))); // 10ea0
        if (ex) v49 = asuint(fmad(asfloat(v60), asfloat(v49), asfloat(v53))); // 10ea8
        if (ex) v52 = asuint(fmad(asfloat(v60), asfloat(v56), asfloat(v54))); // 10eb0
        if (ex) v58 = asuint(fmad(asfloat(v60), asfloat(v57), asfloat(v55))); // 10eb8
        if (ex) v57 = asuint(mul_legacy(asfloat(v63), asfloat(v66))); // 10ec0
        if (ex) v56 = asuint(mul_legacy(asfloat(v64), asfloat(v66))); // 10ec4
        if (ex) v53 = asuint(mul_legacy(asfloat(v65), asfloat(v66))); // 10ec8
        if (ex) v55 = asuint(mul_legacy(asfloat(v44), asfloat(v58))); // 10ecc
        if (ex) v54 = asuint(mul_legacy(asfloat(v49), asfloat(v58))); // 10ed0
        if (ex) v52 = asuint(mul_legacy(asfloat(v52), asfloat(v58))); // 10ed4
    }
    live = live || j_10ed8; j_10ed8 = false; // 10ed8
    if (live) {
        s16 = s44 & 0x28u; scc = s16 != 0u; // 10ed8
        scc = s16 == 0x28u; // 10edc
        j_10efc = j_10efc || (!scc); live = !(!scc); // 10ee0
    }
    if (live) {
        if (ex) v57 = asuint(mul_legacy(asfloat(s32), asfloat(v57))); // 10ee4
        if (ex) v56 = asuint(mul_legacy(asfloat(s33), asfloat(v56))); // 10ee8
        if (ex) v53 = asuint(mul_legacy(asfloat(s34), asfloat(v53))); // 10eec
        if (ex) v55 = asuint(mul_legacy(asfloat(s28), asfloat(v55))); // 10ef0
        if (ex) v54 = asuint(mul_legacy(asfloat(s29), asfloat(v54))); // 10ef4
        if (ex) v52 = asuint(mul_legacy(asfloat(s30), asfloat(v52))); // 10ef8
    }
    live = live || j_10efc; j_10efc = false; // 10efc
    if (live) {
        s16 = s44 & 0x10u; scc = s16 != 0u; // 10efc
        scc = s16 != 0x0u; // 10f00
        j_10f50 = j_10f50 || (!scc); live = !(!scc); // 10f04
    }
    if (live) {
        { uint2 w = cbv_at(e_0_860, 1792u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 10f14
        if (ex) v44 = asuint(fsub(asfloat(s16), asfloat(v57))); // 10f20
        if (ex) v49 = asuint(fsub(asfloat(s17), asfloat(v56))); // 10f24
        if (ex) v58 = asuint(fsub(asfloat(s18), asfloat(v53))); // 10f28
        if (ex) v59 = asuint(fsub(asfloat(s20), asfloat(v55))); // 10f2c
        if (ex) v60 = asuint(fsub(asfloat(s21), asfloat(v54))); // 10f30
        if (ex) v61 = asuint(fsub(asfloat(s22), asfloat(v52))); // 10f34
        if (ex) v57 = asuint(fmad(asfloat(s19), asfloat(v44), asfloat(v57))); // 10f38
        if (ex) v56 = asuint(fmad(asfloat(s19), asfloat(v49), asfloat(v56))); // 10f3c
        if (ex) v53 = asuint(fmad(asfloat(s19), asfloat(v58), asfloat(v53))); // 10f40
        if (ex) v55 = asuint(fmad(asfloat(s19), asfloat(v59), asfloat(v55))); // 10f44
        if (ex) v54 = asuint(fmad(asfloat(s19), asfloat(v60), asfloat(v54))); // 10f48
        if (ex) v52 = asuint(fmad(asfloat(s19), asfloat(v61), asfloat(v52))); // 10f4c
    }
    live = live || j_10f50; j_10f50 = false; // 10f50
    if (live) {
        if (ex) v44 = asuint(vmax(0.0001f, fneg(asfloat(s74)))); // 10f58
        if (ex) v49 = asuint(vmax(asfloat(v55), asfloat(v57))); // 10f64
        if (ex) v54 = asuint(vmax(asfloat(v54), asfloat(v56))); // 10f68
        if (ex) v52 = asuint(vmax(asfloat(v52), asfloat(v53))); // 10f6c
        if (ex) v50 = asuint(fsub(asfloat(s31), asfloat(v50))); // 10f70
        if (ex) v44 = asuint(rcp_(asfloat(v44))); // 10f74
        if (ex) v49 = asuint(fadd(asfloat(v54), asfloat(v49))); // 10f78
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 10f7c
        if (ex) v44 = asuint(mul_legacy(asfloat(v50), asfloat(v44))); // 10f80
        if (ex) v49 = asuint(mul_legacy(-1.442695f, asfloat(v49))); // 10f84
        { uint2 w = cbv_at(e_1_e0, 76u); s16 = view_dword(w, 0u); } // 10f90
        if (ex) v44 = asuint(vmax(0.0f, asfloat(v44))); // 10f98
        if (ex) v44 = asuint(mul_legacy(asfloat(v49), asfloat(v44))); // 10f9c
        if (ex) v44 = asuint(mul_legacy(asfloat(s16), asfloat(v44))); // 10fa4
        if (ex) v44 = asuint(exp2_(asfloat(v44))); // 10fa8
        if (ex) v44 = asuint(fsub(1.0f, asfloat(v44))); // 10fac
        if (ex) v51 = asuint(vmax(asfloat(v51), asfloat(v44))); // 10fb0
    }
    live = live || j_10fb4; j_10fb4 = false; // 10fb4
    if (live) {
        ex = m14; // 10fb4
        { uint2 w = cbv_at(e_1_e0, 80u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); s20 = view_dword(w, 4u); s21 = view_dword(w, 5u); s22 = view_dword(w, 6u); s23 = view_dword(w, 7u); } // 10fc0
        if (ex) v44 = asuint(saturate(vmax(asfloat(v51), asfloat(v51)))); // 10fc8
        if (ex) v50 = 0x8u & v27; // 10fd0
        { uint2 w = cbv_at(e_1_e0, 112u); s24 = view_dword(w, 0u); s25 = view_dword(w, 1u); s26 = view_dword(w, 2u); s27 = view_dword(w, 3u); } // 10fd8
        if (ex) v49 = asuint(fmad(asfloat(s17), asfloat(v44), asfloat(s16))); // 10fe0
        if (ex) v44 = vcc ? s21 : v45; // 10fe8
        m20 = ex; // 10ff0
        if (ex) v44 = m12 ? s22 : v44; // 10ff4
        if (ex) v44 = m10 ? s23 : v44; // 10ffc
        if (ex) v45 = s24; // 11008
        if (ex) v45 = vcc ? s25 : v45; // 1100c
        if (ex) v45 = m12 ? s26 : v45; // 11014
        if (ex) v45 = m10 ? s27 : v45; // 1101c
        if (ex) v45 = asuint(mul_legacy(asfloat(v49), asfloat(v45))); // 11024
        if (ex) v49 = 0x3f800000u; // 11028
        ex = ex && (0x0u == v50); // 1102c
        j_11050 = j_11050 || (!ex); live = !(!ex); // 11030
    }
    if (live) {
        if (ex) { float4 t = tex(e_0_760).Load(int3(uint2(v48, v43), 0)); v49 = asuint(t.x); } // 11044
    }
    live = live || j_11050; j_11050 = false; // 11050
    if (live) {
        ex = m20; // 11050
        if (ex) v43 = 0x0u; // 11054
        m20 = ex; // 11058
        ex = ex && (0.0f < asfloat(v49)); // 11060
        j_1108c = j_1108c || (!ex); live = !(!ex); // 11064
    }
    if (live) {
        { uint2 w = cbv_at(e_1_e0, 80u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); s16 = view_dword(w, 4u); s17 = view_dword(w, 5u); s18 = view_dword(w, 6u); s19 = view_dword(w, 7u); } // 11068
        if (ex) v43 = asuint(fadd(asfloat(s14), -1.0f)); // 11074
        if (ex) v43 = asuint(fmad(asfloat(v43), asfloat(v49), 1.0f)); // 1107c
        if (ex) v44 = asuint(mul_legacy(asfloat(v43), asfloat(v44))); // 11084
        if (ex) v43 = v49; // 11088
    }
    live = live || j_1108c; j_1108c = false; // 1108c
    if (live) {
        ex = m20; // 1108c
        vcc = ex && m42; scc = vcc; // 11090
        j_11780 = j_11780 || (!vcc); live = !(!vcc); // 11094
    }
    if (live) {
        vcc = ex && (2.0f > asfloat(v44)); // 11098
        m12 = m10 || vcc; scc = m12; // 1109c
        vcc = ex && m40; scc = vcc; // 110a0
        if (ex) v50 = m12 ? 0x1u : 0x0u; // 110a4
        j_11124 = j_11124 || (!vcc); live = !(!vcc); // 110ac
    }
    if (live) {
        if (ex) v48 = 0xffffffffu; // 110b0
        m12 = m12 != true; scc = m12; // 110b4
        { bool t = m12; m24 = ex; ex = ex && t; scc = ex; } // 110b8
        j_11114 = j_11114 || (!ex); live = !(!ex); // 110bc
    }
    if (live) {
        s20 = 0x92u; // 110c8
        s21 = 0xc00000u; // 110cc
        s22 = 0x14000000u; // 110d4
        s23 = 0x0u; // 110d8
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v38)), 0.0f); v48 = asuint(t.x); v49 = asuint(t.y); } // 110e0
        if (ex) v48 = asuint(fsub(asfloat(v39), asfloat(v48))); // 110f0
        if (ex) v49 = asuint(fmad(0.5f, asfloat(v42), asfloat(v49))); // 110f4
        if (ex) v48 = asuint(mul_legacy(asfloat(v48), asfloat(v45))); // 110f8
        vcc = ex && (asfloat(v39) > asfloat(v49)); // 110fc
        m12 = ex && (!(2.0f < asfloat(v48))); // 11100
        m12 = m12 || vcc; scc = m12; // 11108
        if (ex) v48 = m12 ? 0xffffffffu : 0x0u; // 1110c
    }
    live = live || j_11114; j_11114 = false; // 11114
    if (live) {
        ex = m24; // 11114
        vcc = ex && (0xffffffffu == v48); // 11118
        if (ex) v50 = vcc ? 0x1u : 0x0u; // 1111c
    }
    live = live || j_11124; j_11124 = false; // 11124
    if (live) {
        if (ex) v48 = asuint(mul_legacy(0.25f, asfloat(v47))); // 1112c
        if (ex) v49 = asuint(mul_legacy(0.5f, asfloat(v46))); // 11134
        if (ex) v51 = asuint(fadd(asfloat(v47), asfloat(v47))); // 11138
        if (ex) v53 = asuint(mul_legacy(-0.125f, asfloat(v46))); // 1113c
        if (ex) v54 = asuint(mul_legacy(0.5f, asfloat(v47))); // 11144
        if (ex) v48 = asuint(fmad(asfloat(s51), asfloat(v48), asfloat(v38))); // 11148
        if (ex) v49 = asuint(fmad(asfloat(s51), asfloat(v49), asfloat(v38))); // 11150
        if (ex) v51 = asuint(fmad(asfloat(s50), asfloat(v51), asfloat(v35))); // 11158
        if (ex) v52 = asuint(fmad(asfloat(s50), fneg(asfloat(v46)), asfloat(v35))); // 11160
        s23 = 0x0u; // 11168
        s22 = 0x18500000u; // 1116c
        s21 = 0xc00000u; // 11174
        s20 = 0x3092u; // 1117c
        if (ex) v54 = asuint(fmad(asfloat(s50), asfloat(v54), asfloat(v35))); // 11180
        if (ex) v53 = asuint(fmad(asfloat(s51), asfloat(v53), asfloat(v38))); // 11188
        m28 = ex; // 11190
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v52), asfloat(v48)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v48 = asuint(t.x); } // 11198
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v51), asfloat(v49)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v49 = asuint(t.x); } // 111a4
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v54), asfloat(v53)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v51 = asuint(t.x); } // 111b0
        if (ex) v48 = asuint(fadd(asfloat(v49), asfloat(v48))); // 111c0
        if (ex) v49 = asuint(fadd(asfloat(v48), asfloat(v51))); // 111c8
        if (ex) v48 = asuint(mul_legacy(0.33333334f, asfloat(v49))); // 111cc
        ex = ex && (0x0u == v50); // 111d4
        j_11778 = j_11778 || (!ex); live = !(!ex); // 111d8
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v48)); // 111dc
        if (ex) v50 = 0x0u; // 111e4
        m12 = m8 != true; scc = m12; // 111e8
        m12 = m12 || vcc; scc = m12; // 111ec
        { bool t = m12; m30 = ex; ex = ex && t; scc = ex; } // 111f0
        j_11770 = j_11770 || (!ex); live = !(!ex); // 111f4
    }
    if (live) {
        if (ex) v47 = asuint(mul_legacy(asfloat(v44), asfloat(v47))); // 111f8
        if (ex) v46 = asuint(mul_legacy(asfloat(v44), asfloat(v46))); // 111fc
        if (ex) v50 = v35; // 11208
        if (ex) v53 = v38; // 1120c
        if (ex) v51 = asuint(mul_legacy(asfloat(s50), asfloat(v47))); // 11210
        if (ex) v52 = asuint(mul_legacy(asfloat(v46), asfloat(v34))); // 11214
        if (ex) v46 = asuint(mul_legacy(asfloat(s50), asfloat(v46))); // 11218
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v34))); // 1121c
        if (ex) v57 = v35; // 11220
        if (ex) v54 = asuint(mul_legacy(0.9238795f, asfloat(v51))); // 11224
        if (ex) v55 = asuint(mul_legacy(0.9238795f, asfloat(v52))); // 1122c
        if (ex) v56 = asuint(mul_legacy(0.9238795f, asfloat(v46))); // 11234
        s20 = 0x92u; // 1123c
        s21 = 0xc00000u; // 11240
        if (ex) v54 = asuint(fmad(0.38268343f, asfloat(v46), fneg(asfloat(v54)))); // 11248
        if (ex) v55 = asuint(fmad(0.38268343f, asfloat(v47), asfloat(v55))); // 11254
        s22 = 0x14000000u; // 1125c
        s23 = 0x0u; // 11260
        if (ex) v58 = v38; // 11264
        if (ex) v50 = asuint(fmad(0.081189886f, asfloat(v54), asfloat(v50))); // 11268
        if (ex) v54 = asuint(mul_legacy(0.9238795f, asfloat(v47))); // 11270
        if (ex) v53 = asuint(fmad(0.081189886f, asfloat(v55), asfloat(v53))); // 11278
        if (ex) v55 = asuint(fmad(0.38268343f, asfloat(v51), fneg(asfloat(v56)))); // 11280
        if (ex) v56 = asuint(mul_legacy(0.92387974f, asfloat(v46))); // 1128c
        if (ex) v60 = v35; // 11294
        if (ex) v54 = asuint(fmad(-0.38268343f, asfloat(v52), fneg(asfloat(v54)))); // 11298
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v50), asfloat(v53)), 0.0f); v50 = asuint(t.x); } // 112a8
        if (ex) v53 = v38; // 112b4
        if (ex) v57 = asuint(fmad(0.17469282f, asfloat(v55), asfloat(v57))); // 112b8
        if (ex) v55 = v56; // 112c0
        if (ex) v61 = v38; // 112c4
        if (ex) v62 = v35; // 112c8
        if (ex) v53 = asuint(fmad(0.17469282f, asfloat(v54), asfloat(v53))); // 112cc
        if (ex) v54 = v35; // 112d4
        if (ex) v55 = asuint(fmad(0.38268298f, asfloat(v51), asfloat(v55))); // 112d8
        if (ex) v63 = v38; // 112e0
        if (ex) v64 = v38; // 112e4
        if (ex) v56 = asuint(fmad(-0.38268295f, asfloat(v51), fneg(asfloat(v56)))); // 112e8
        if (ex) v49 = asuint(mul_legacy(0.00032552084f, asfloat(v49))); // 112f4
        if (ex) v54 = asuint(fmad(0.28937906f, asfloat(v55), asfloat(v54))); // 112fc
        if (ex) v55 = asuint(mul_legacy(0.38268298f, asfloat(v52))); // 11304
        if (ex) v49 = m8 ? 0x3a800000u : v49; // 1130c
        if (ex) v55 = asuint(fmad(0.92387974f, asfloat(v47), fneg(asfloat(v55)))); // 11318
        if (ex) v58 = asuint(fmad(0.28937906f, asfloat(v55), asfloat(v58))); // 11324
        if (ex) v55 = asuint(mul_legacy(0.3826839f, asfloat(v46))); // 1132c
        if (ex) v59 = asuint(fmad(-0.9238793f, asfloat(v51), fneg(asfloat(v55)))); // 11334
        if (ex) v55 = asuint(fmad(0.9238793f, asfloat(v51), asfloat(v55))); // 11340
        if (ex) v60 = asuint(fmad(0.421875f, asfloat(v59), asfloat(v60))); // 11348
        if (ex) v59 = asuint(mul_legacy(0.3826839f, asfloat(v47))); // 11350
        if (ex) v59 = asuint(fmad(0.9238793f, asfloat(v52), fneg(asfloat(v59)))); // 11358
        if (ex) v61 = asuint(fmad(0.421875f, asfloat(v59), asfloat(v61))); // 11364
        if (ex) v59 = asuint(mul_legacy(0.38268384f, asfloat(v46))); // 1136c
        if (ex) v59 = asuint(fmad(0.9238794f, asfloat(v51), fneg(asfloat(v59)))); // 11374
        if (ex) v62 = asuint(fmad(0.5700449f, asfloat(v59), asfloat(v62))); // 11380
        if (ex) v59 = asuint(mul_legacy(0.38268384f, asfloat(v47))); // 11388
        if (ex) v59 = asuint(fmad(-0.9238794f, asfloat(v52), fneg(asfloat(v59)))); // 11390
        if (ex) v63 = asuint(fmad(0.5700449f, asfloat(v59), asfloat(v63))); // 1139c
        if (ex) v59 = asuint(mul_legacy(0.3826839f, asfloat(v51))); // 113a4
        if (ex) v51 = asuint(mul_legacy(0.9238793f, asfloat(v52))); // 113ac
        if (ex) v46 = asuint(fmad(0.9238793f, asfloat(v46), fneg(asfloat(v59)))); // 113b4
        if (ex) v59 = v35; // 113c0
        if (ex) v59 = asuint(fmad(0.7323776f, asfloat(v46), asfloat(v59))); // 113c4
        if (ex) v46 = asuint(mul_legacy(0.3826839f, asfloat(v52))); // 113cc
        if (ex) v46 = asuint(fmad(0.9238793f, asfloat(v47), asfloat(v46))); // 113d4
        if (ex) v64 = asuint(fmad(0.7323776f, asfloat(v46), asfloat(v64))); // 113dc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v53)), 0.0f); v46 = asuint(t.x); } // 113e4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v54), asfloat(v58)), 0.0f); v53 = asuint(t.x); } // 113f0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v54 = asuint(t.x); } // 113fc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v62), asfloat(v63)), 0.0f); v57 = asuint(t.x); } // 11408
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v64)), 0.0f); v58 = asuint(t.x); } // 11414
        if (ex) v59 = v35; // 11420
        if (ex) v60 = v38; // 11424
        if (ex) v61 = v39; // 11428
        if (ex) v62 = v39; // 1142c
        if (ex) v63 = v39; // 11430
        if (ex) v59 = asuint(fmad(0.90773046f, asfloat(v56), asfloat(v59))); // 11434
        if (ex) v56 = asuint(mul_legacy(0.92387974f, asfloat(v47))); // 1143c
        if (ex) v47 = asuint(fmad(0.3826839f, asfloat(v47), fneg(asfloat(v51)))); // 11444
        if (ex) v51 = v35; // 11450
        if (ex) v64 = v39; // 11454
        if (ex) v56 = asuint(fmad(0.38268295f, asfloat(v52), fneg(asfloat(v56)))); // 11458
        if (ex) v52 = v38; // 11464
        if (ex) v51 = asuint(fmad(1.0952f, asfloat(v55), asfloat(v51))); // 11468
        if (ex) v55 = v39; // 11470
        if (ex) v60 = asuint(fmad(0.90773046f, asfloat(v56), asfloat(v60))); // 11474
        if (ex) v52 = asuint(fmad(1.0952f, asfloat(v47), asfloat(v52))); // 1147c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v60)), 0.0f); v56 = asuint(t.x); } // 11484
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v52)), 0.0f); v47 = asuint(t.x); } // 11490
        if (ex) v51 = asuint(fmul(fmad(asfloat(v43), 0.5f, 0.5f), 2.0f)); // 1149c
        if (ex) v52 = v39; // 114a4
        if (ex) v59 = v39; // 114a8
        if (ex) v60 = v39; // 114ac
        if (ex) v51 = asuint(mul_legacy(asfloat(v44), asfloat(v51))); // 114b0
        if (ex) v51 = asuint(mul_legacy(asfloat(v51), asfloat(v41))); // 114b4
        if (ex) v52 = asuint(fmad(-0.081189886f, asfloat(v51), asfloat(v52))); // 114b8
        if (ex) v55 = asuint(fmad(-0.17469282f, asfloat(v51), asfloat(v55))); // 114c0
        if (ex) v59 = asuint(fmad(-0.28937906f, asfloat(v51), asfloat(v59))); // 114c8
        if (ex) v60 = asuint(fmad(-0.421875f, asfloat(v51), asfloat(v60))); // 114d0
        if (ex) v61 = asuint(fmad(-0.5700449f, asfloat(v51), asfloat(v61))); // 114d8
        if (ex) v62 = asuint(fmad(-0.7323776f, asfloat(v51), asfloat(v62))); // 114e0
        if (ex) v63 = asuint(fmad(-0.90773046f, asfloat(v51), asfloat(v63))); // 114e8
        if (ex) v64 = asuint(fmad(-1.0952f, asfloat(v51), asfloat(v64))); // 114f0
        m24 = ex && (asfloat(v52) > asfloat(v50)); // 114fc
        if (ex) v51 = m24 ? 0x3f6b3724u : 0x0u; // 11504
        if (ex) v50 = asuint(mul_legacy(asfloat(v51), asfloat(v50))); // 11510
        m20 = ex && (asfloat(v55) > asfloat(v46)); // 11518
        m22 = ex && (asfloat(v59) > asfloat(v53)); // 11524
        m14 = ex && (asfloat(v60) > asfloat(v54)); // 11530
        m12 = ex && (asfloat(v61) > asfloat(v57)); // 1153c
        vcc = ex && (asfloat(v62) > asfloat(v58)); // 11548
        if (ex) v52 = m20 ? 0x3f534755u : 0x0u; // 1154c
        if (ex) v50 = asuint(fmad(asfloat(v52), asfloat(v46), asfloat(v50))); // 11558
        if (ex) v46 = asuint(fadd(asfloat(v52), asfloat(v51))); // 1155c
        if (ex) v51 = m22 ? 0x3f35eb41u : 0x0u; // 11560
        if (ex) v52 = m12 ? 0x3edc2314u : 0x0u; // 1156c
        if (ex) v50 = asuint(fmad(asfloat(v51), asfloat(v53), asfloat(v50))); // 11578
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 1157c
        if (ex) v51 = m14 ? 0x3f140000u : 0x0u; // 11580
        if (ex) v53 = vcc ? 0x3e8905ceu : 0x0u; // 1158c
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 11598
        if (ex) v50 = asuint(fmad(asfloat(v51), asfloat(v54), asfloat(v50))); // 1159c
        m16 = ex && (asfloat(v63) > asfloat(v56)); // 115a4
        m18 = ex && (asfloat(v64) > asfloat(v47)); // 115b0
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v52))); // 115b8
        if (ex) v50 = asuint(fmad(asfloat(v52), asfloat(v57), asfloat(v50))); // 115bc
        if (ex) v51 = m16 ? 0x3dbcf7d0u : 0x0u; // 115c0
        if (ex) v54 = m18 ? 0xbdc2f830u : 0x0u; // 115cc
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v53))); // 115d8
        if (ex) v50 = asuint(fmad(asfloat(v53), asfloat(v58), asfloat(v50))); // 115dc
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v51))); // 115e0
        if (ex) v50 = asuint(fmad(asfloat(v51), asfloat(v56), asfloat(v50))); // 115e4
        if (ex) v46 = asuint(fadd(asfloat(v46), asfloat(v54))); // 115e8
        if (ex) v50 = asuint(fmad(asfloat(v54), asfloat(v47), asfloat(v50))); // 115ec
        if (ex) v52 = asuint(vmax(1e-05f, asfloat(v46))); // 115f0
        m26 = ex && ((0.0f < asfloat(v46)) || (0.0f > asfloat(v46))); // 115f8
        if (ex) v51 = asuint(rcp_(asfloat(v52))); // 11600
        if (ex) v47 = asuint(fmad(asfloat(v51), fneg(asfloat(v50)), asfloat(v39))); // 11604
        if (ex) v50 = asuint(rcp_(asfloat(v44))); // 1160c
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v45))); // 11610
        if (ex) v46 = m26 ? v47 : 0x0u; // 11614
        if (ex) v46 = asuint(saturate(mul_legacy(asfloat(v46), asfloat(v50)))); // 1161c
        if (ex) v46 = asuint(vmax(0.03125f, asfloat(v46))); // 11624
        if (ex) v47 = asuint(mul_legacy(asfloat(v46), asfloat(v46))); // 1162c
        if (ex) v46 = asuint(saturate(mul_legacy(3.0f, asfloat(v46)))); // 11630
        if (ex) v50 = asuint(vmin(0.0065917973f, asfloat(v47))); // 1163c
        if (ex) v51 = asuint(vmin(0.030517584f, asfloat(v47))); // 11644
        if (ex) v52 = asuint(vmin(0.08374024f, asfloat(v47))); // 1164c
        if (ex) v53 = asuint(vmin(0.17797852f, asfloat(v47))); // 11654
        if (ex) v46 = asuint(mul_legacy(asfloat(v46), asfloat(v43))); // 1165c
        if (ex) v50 = asuint(saturate(fadd(-0.0009765625f, asfloat(v50)))); // 11660
        if (ex) v51 = asuint(saturate(fadd(-0.0065917973f, asfloat(v51)))); // 1166c
        if (ex) v52 = asuint(saturate(fadd(-0.030517584f, asfloat(v52)))); // 11678
        if (ex) v53 = asuint(saturate(fadd(-0.08374024f, asfloat(v53)))); // 11684
        if (ex) v50 = m24 ? 0x0u : v50; // 11690
        if (ex) v51 = m20 ? 0x0u : v51; // 11698
        if (ex) v52 = m22 ? 0x0u : v52; // 116a0
        if (ex) v53 = m14 ? 0x0u : v53; // 116a8
        if (ex) v49 = asuint(fadd(asfloat(v50), asfloat(v49))); // 116b0
        if (ex) v50 = asuint(vmin(0.32495117f, asfloat(v47))); // 116b4
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 116bc
        if (ex) v51 = asuint(vmin(0.53637695f, asfloat(v47))); // 116c0
        if (ex) v50 = asuint(saturate(fadd(-0.17797852f, asfloat(v50)))); // 116c8
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 116d4
        if (ex) v52 = asuint(vmin(0.8239746f, asfloat(v47))); // 116d8
        if (ex) v51 = asuint(saturate(fadd(-0.32495117f, asfloat(v51)))); // 116e0
        if (ex) v50 = m12 ? 0x0u : v50; // 116ec
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v53))); // 116f4
        if (ex) v52 = asuint(saturate(fadd(-0.53637695f, asfloat(v52)))); // 116f8
        if (ex) v53 = asuint(vmin(1.1994629f, asfloat(v47))); // 11704
        if (ex) v51 = vcc ? 0x0u : v51; // 1170c
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 11714
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v50))); // 11718
        if (ex) v52 = m16 ? 0x0u : v52; // 1171c
        if (ex) v50 = asuint(saturate(fadd(-0.8239746f, asfloat(v53)))); // 11724
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v51))); // 11730
        if (ex) v50 = m18 ? 0x0u : v50; // 11734
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v52))); // 1173c
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v50))); // 11740
        if (ex) v47 = asuint(mul_legacy(asfloat(v49), asfloat(v47))); // 11744
        if (ex) v48 = asuint(mul_legacy(asfloat(v47), asfloat(v48))); // 11748
        if (ex) v47 = m8 ? v48 : v47; // 1174c
        if (ex) v50 = asuint(mul_legacy(asfloat(v47), asfloat(v47))); // 11754
        if (ex) v47 = asuint(fmad(asfloat(v47), -2.0f, 3.0f)); // 11758
        if (ex) v47 = asuint(fmad(asfloat(v50), asfloat(v47), fneg(asfloat(v50)))); // 11764
        if (ex) v50 = asuint(fmad(asfloat(v46), asfloat(v47), asfloat(v50))); // 1176c
    }
    live = live || j_11770; j_11770 = false; // 11770
    if (live) {
        ex = m30; // 11770
        if (ex) v48 = v50; // 11774
    }
    live = live || j_11778; j_11778 = false; // 11778
    if (live) {
        ex = m28; // 11778
        j_12030 = j_12030 || (true); live = !(true); // 1177c
    }
    live = live || j_11780; j_11780 = false; // 11780
    if (live) {
        if (ex) v48 = asuint(mul_legacy(0.25f, asfloat(v47))); // 11788
        if (ex) v49 = asuint(mul_legacy(0.5f, asfloat(v46))); // 11790
        if (ex) v50 = asuint(fadd(asfloat(v47), asfloat(v47))); // 11794
        if (ex) v52 = asuint(mul_legacy(-0.125f, asfloat(v46))); // 11798
        if (ex) v53 = asuint(mul_legacy(0.5f, asfloat(v47))); // 117a0
        if (ex) v48 = asuint(fmad(asfloat(s51), asfloat(v48), asfloat(v38))); // 117a4
        if (ex) v49 = asuint(fmad(asfloat(s51), asfloat(v49), asfloat(v38))); // 117ac
        if (ex) v50 = asuint(fmad(asfloat(s50), asfloat(v50), asfloat(v35))); // 117b4
        if (ex) v51 = asuint(fmad(asfloat(s50), fneg(asfloat(v46)), asfloat(v35))); // 117bc
        s23 = 0x0u; // 117c4
        s22 = 0x18500000u; // 117c8
        s21 = 0xc00000u; // 117d0
        s20 = 0x3092u; // 117d8
        if (ex) v53 = asuint(fmad(asfloat(s50), asfloat(v53), asfloat(v35))); // 117dc
        if (ex) v52 = asuint(fmad(asfloat(s51), asfloat(v52), asfloat(v38))); // 117e4
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v51), asfloat(v48)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v48 = asuint(t.x); } // 117f0
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v50), asfloat(v49)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v49 = asuint(t.x); } // 117fc
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v53), asfloat(v52)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v50 = asuint(t.x); } // 11808
        m12 = m8 != true; scc = m12; // 11818
        if (ex) v48 = asuint(fadd(asfloat(v49), asfloat(v48))); // 11820
        if (ex) v50 = asuint(fadd(asfloat(v48), asfloat(v50))); // 11828
        if (ex) v48 = 0x0u; // 1182c
        if (ex) v49 = asuint(mul_legacy(0.33333334f, asfloat(v50))); // 11830
        vcc = ex && (0.0001f <= asfloat(v49)); // 11838
        m12 = m12 || vcc; scc = m12; // 11840
        { bool t = m12; m36 = ex; ex = ex && t; scc = ex; } // 11844
        j_12028 = j_12028 || (!ex); live = !(!ex); // 11848
    }
    if (live) {
        if (ex) v47 = asuint(mul_legacy(asfloat(v44), asfloat(v47))); // 1184c
        if (ex) v46 = asuint(mul_legacy(asfloat(v44), asfloat(v46))); // 11850
        if (ex) v48 = v35; // 1185c
        if (ex) v51 = v38; // 11860
        if (ex) v52 = asuint(mul_legacy(asfloat(s50), asfloat(v47))); // 11864
        if (ex) v53 = asuint(mul_legacy(asfloat(v46), asfloat(v34))); // 11868
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v34))); // 1186c
        if (ex) v46 = asuint(mul_legacy(asfloat(s50), asfloat(v46))); // 11870
        s20 = 0x92u; // 11874
        if (ex) v54 = asuint(mul_legacy(0.9659258f, asfloat(v52))); // 11878
        if (ex) v55 = asuint(mul_legacy(0.9659258f, asfloat(v53))); // 11880
        if (ex) v57 = asuint(mul_legacy(0.70710665f, asfloat(v47))); // 11888
        if (ex) v56 = asuint(mul_legacy(0.70710665f, asfloat(v46))); // 11890
        if (ex) v59 = asuint(mul_legacy(0.25881916f, asfloat(v53))); // 11898
        if (ex) v54 = asuint(fmad(0.25881907f, asfloat(v46), fneg(asfloat(v54)))); // 118a0
        if (ex) v55 = asuint(fmad(0.25881907f, asfloat(v47), asfloat(v55))); // 118ac
        if (ex) v58 = asuint(mul_legacy(0.25881916f, asfloat(v52))); // 118b4
        s21 = 0xc00000u; // 118bc
        s22 = 0x14000000u; // 118c4
        if (ex) v48 = asuint(fmad(0.044194173f, asfloat(v54), asfloat(v48))); // 118c8
        if (ex) v51 = asuint(fmad(0.044194173f, asfloat(v55), asfloat(v51))); // 118d0
        if (ex) v54 = asuint(fmad(0.7071069f, asfloat(v52), fneg(asfloat(v56)))); // 118d8
        if (ex) v56 = v35; // 118e4
        if (ex) v55 = asuint(fmad(-0.7071069f, asfloat(v53), fneg(asfloat(v57)))); // 118e8
        if (ex) v57 = v38; // 118f4
        s23 = 0x0u; // 118f8
        if (ex) v59 = asuint(fmad(0.9659258f, asfloat(v47), asfloat(v59))); // 118fc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v48), asfloat(v51)), 0.0f); v48 = asuint(t.x); } // 11908
        if (ex) v56 = asuint(fmad(0.095090725f, asfloat(v54), asfloat(v56))); // 11914
        if (ex) v57 = asuint(fmad(0.095090725f, asfloat(v55), asfloat(v57))); // 1191c
        if (ex) v55 = v38; // 11924
        if (ex) v51 = asuint(fmad(0.9659258f, asfloat(v46), fneg(asfloat(v58)))); // 11928
        if (ex) v54 = v35; // 11934
        if (ex) v58 = asuint(mul_legacy(0.9659257f, asfloat(v46))); // 11938
        if (ex) v60 = asuint(mul_legacy(0.9659257f, asfloat(v47))); // 11940
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v56), asfloat(v57)), 0.0f); v56 = asuint(t.x); } // 11948
        if (ex) v55 = asuint(fmad(0.157518f, asfloat(v59), asfloat(v55))); // 11954
        if (ex) v54 = asuint(fmad(0.157518f, asfloat(v51), asfloat(v54))); // 1195c
        if (ex) v51 = asuint(fmad(-0.25881943f, asfloat(v52), fneg(asfloat(v58)))); // 11964
        if (ex) v58 = v35; // 11970
        if (ex) v57 = asuint(fmad(0.25881943f, asfloat(v53), fneg(asfloat(v60)))); // 11974
        if (ex) v59 = v38; // 11980
        if (ex) v60 = asuint(mul_legacy(0.70710677f, asfloat(v52))); // 11984
        if (ex) v61 = asuint(mul_legacy(0.70710677f, asfloat(v53))); // 1198c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v54), asfloat(v55)), 0.0f); v54 = asuint(t.x); } // 11994
        if (ex) v58 = asuint(fmad(0.22963966f, asfloat(v51), asfloat(v58))); // 119a0
        if (ex) v59 = asuint(fmad(0.22963966f, asfloat(v57), asfloat(v59))); // 119a8
        if (ex) v60 = asuint(fmad(0.7071068f, asfloat(v46), asfloat(v60))); // 119b0
        if (ex) v55 = v35; // 119b8
        if (ex) v51 = asuint(fmad(0.7071068f, asfloat(v47), fneg(asfloat(v61)))); // 119bc
        if (ex) v57 = v38; // 119c8
        if (ex) v61 = asuint(mul_legacy(0.2588195f, asfloat(v46))); // 119cc
        if (ex) v62 = asuint(mul_legacy(0.2588195f, asfloat(v47))); // 119d4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v58), asfloat(v59)), 0.0f); v58 = asuint(t.x); } // 119dc
        if (ex) v55 = asuint(fmad(0.31029314f, asfloat(v60), asfloat(v55))); // 119e8
        if (ex) v57 = asuint(fmad(0.31029314f, asfloat(v51), asfloat(v57))); // 119f0
        if (ex) v51 = asuint(fmad(-0.9659257f, asfloat(v52), fneg(asfloat(v61)))); // 119f8
        if (ex) v60 = v35; // 11a04
        if (ex) v59 = asuint(fmad(0.9659257f, asfloat(v53), fneg(asfloat(v62)))); // 11a08
        if (ex) v61 = v38; // 11a14
        if (ex) v62 = asuint(mul_legacy(0.25881726f, asfloat(v46))); // 11a18
        if (ex) v63 = asuint(mul_legacy(0.25881726f, asfloat(v47))); // 11a20
        if (ex) v64 = asuint(mul_legacy(0.70710707f, asfloat(v53))); // 11a28
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v55), asfloat(v57)), 0.0f); v55 = asuint(t.x); } // 11a30
        if (ex) v60 = asuint(fmad(0.3986559f, asfloat(v51), asfloat(v60))); // 11a3c
        if (ex) v61 = asuint(fmad(0.3986559f, asfloat(v59), asfloat(v61))); // 11a44
        if (ex) v51 = asuint(fmad(0.9659263f, asfloat(v52), fneg(asfloat(v62)))); // 11a4c
        if (ex) v59 = v35; // 11a58
        if (ex) v57 = asuint(fmad(-0.9659263f, asfloat(v53), fneg(asfloat(v63)))); // 11a5c
        if (ex) v62 = v38; // 11a68
        if (ex) v63 = asuint(mul_legacy(0.70710707f, asfloat(v52))); // 11a6c
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v60 = asuint(t.x); } // 11a74
        if (ex) v59 = asuint(fmad(0.49410588f, asfloat(v51), asfloat(v59))); // 11a80
        if (ex) v64 = asuint(fmad(0.70710653f, asfloat(v47), asfloat(v64))); // 11a88
        if (ex) v62 = asuint(fmad(0.49410588f, asfloat(v57), asfloat(v62))); // 11a90
        if (ex) v61 = v38; // 11a98
        if (ex) v51 = asuint(fmad(0.70710653f, asfloat(v46), fneg(asfloat(v63)))); // 11a9c
        if (ex) v57 = v35; // 11aa8
        if (ex) v63 = asuint(mul_legacy(0.96592563f, asfloat(v46))); // 11aac
        if (ex) v65 = asuint(mul_legacy(0.96592563f, asfloat(v47))); // 11ab4
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v59), asfloat(v62)), 0.0f); v59 = asuint(t.x); } // 11abc
        if (ex) v61 = asuint(fmad(0.5961513f, asfloat(v64), asfloat(v61))); // 11ac8
        if (ex) v57 = asuint(fmad(0.5961513f, asfloat(v51), asfloat(v57))); // 11ad0
        if (ex) v51 = asuint(fmad(0.25881982f, asfloat(v52), fneg(asfloat(v63)))); // 11ad8
        if (ex) v63 = v35; // 11ae4
        if (ex) v62 = asuint(fmad(-0.25881982f, asfloat(v53), fneg(asfloat(v65)))); // 11ae8
        if (ex) v64 = v38; // 11af4
        if (ex) v65 = asuint(mul_legacy(0.258816f, asfloat(v52))); // 11af8
        if (ex) v66 = asuint(mul_legacy(0.258816f, asfloat(v53))); // 11b00
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v61)), 0.0f); v57 = asuint(t.x); } // 11b08
        if (ex) v63 = asuint(fmad(0.7043906f, asfloat(v51), asfloat(v63))); // 11b14
        if (ex) v64 = asuint(fmad(0.7043906f, asfloat(v62), asfloat(v64))); // 11b1c
        if (ex) v65 = asuint(fmad(0.96592665f, asfloat(v46), asfloat(v65))); // 11b24
        if (ex) v61 = v35; // 11b2c
        if (ex) v51 = asuint(fmad(0.96592665f, asfloat(v47), fneg(asfloat(v66)))); // 11b30
        if (ex) v62 = v38; // 11b3c
        if (ex) v66 = asuint(mul_legacy(0.70710796f, asfloat(v46))); // 11b40
        if (ex) v67 = asuint(mul_legacy(0.70710796f, asfloat(v47))); // 11b48
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v63), asfloat(v64)), 0.0f); v63 = asuint(t.x); } // 11b50
        if (ex) v61 = asuint(fmad(0.8184876f, asfloat(v65), asfloat(v61))); // 11b5c
        if (ex) v62 = asuint(fmad(0.8184876f, asfloat(v51), asfloat(v62))); // 11b64
        if (ex) v51 = asuint(fmad(-0.70710564f, asfloat(v52), fneg(asfloat(v66)))); // 11b6c
        if (ex) v64 = asuint(fmad(0.70710564f, asfloat(v53), fneg(asfloat(v67)))); // 11b78
        if (ex) v65 = v35; // 11b84
        if (ex) v66 = v38; // 11b88
        if (ex) v52 = asuint(mul_legacy(0.96592575f, asfloat(v52))); // 11b8c
        if (ex) v53 = asuint(mul_legacy(0.96592575f, asfloat(v53))); // 11b94
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v61), asfloat(v62)), 0.0f); v61 = asuint(t.x); } // 11b9c
        if (ex) v65 = asuint(fmad(0.9381556f, asfloat(v51), asfloat(v65))); // 11ba8
        if (ex) v66 = asuint(fmad(0.9381556f, asfloat(v64), asfloat(v66))); // 11bb0
        if (ex) v52 = asuint(fmad(0.25881922f, asfloat(v46), asfloat(v52))); // 11bb8
        if (ex) v46 = asuint(fmad(0.25881922f, asfloat(v47), fneg(asfloat(v53)))); // 11bc0
        if (ex) v47 = v35; // 11bcc
        if (ex) v51 = v38; // 11bd0
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v65), asfloat(v66)), 0.0f); v53 = asuint(t.x); } // 11bd4
        if (ex) v62 = v39; // 11be0
        if (ex) v64 = v39; // 11be4
        if (ex) v47 = asuint(fmad(1.0631465f, asfloat(v52), asfloat(v47))); // 11be8
        if (ex) v51 = asuint(fmad(1.0631465f, asfloat(v46), asfloat(v51))); // 11bf0
        if (ex) v52 = v39; // 11bf8
        if (ex) v65 = v39; // 11bfc
        if (ex) v66 = v39; // 11c00
        if (ex) v67 = v39; // 11c04
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v47), asfloat(v51)), 0.0f); v46 = asuint(t.x); } // 11c08
        if (ex) v47 = asuint(fmul(fmad(asfloat(v43), 0.5f, 0.5f), 2.0f)); // 11c14
        if (ex) v51 = v39; // 11c1c
        if (ex) v68 = v39; // 11c20
        if (ex) v69 = v39; // 11c24
        if (ex) v70 = v39; // 11c28
        if (ex) v47 = asuint(mul_legacy(asfloat(v44), asfloat(v47))); // 11c2c
        if (ex) v72 = v39; // 11c30
        if (ex) v50 = asuint(mul_legacy(0.00032552084f, asfloat(v50))); // 11c34
        if (ex) v47 = asuint(mul_legacy(asfloat(v47), asfloat(v41))); // 11c3c
        if (ex) v50 = m8 ? 0x3a800000u : v50; // 11c40
        if (ex) v51 = asuint(fmad(-0.044194173f, asfloat(v47), asfloat(v51))); // 11c4c
        if (ex) v52 = asuint(fmad(-0.095090725f, asfloat(v47), asfloat(v52))); // 11c54
        if (ex) v62 = asuint(fmad(-0.157518f, asfloat(v47), asfloat(v62))); // 11c5c
        if (ex) v64 = asuint(fmad(-0.22963966f, asfloat(v47), asfloat(v64))); // 11c64
        if (ex) v65 = asuint(fmad(-0.31029314f, asfloat(v47), asfloat(v65))); // 11c6c
        if (ex) v66 = asuint(fmad(-0.3986559f, asfloat(v47), asfloat(v66))); // 11c74
        if (ex) v67 = asuint(fmad(-0.49410588f, asfloat(v47), asfloat(v67))); // 11c7c
        if (ex) v68 = asuint(fmad(-0.5961513f, asfloat(v47), asfloat(v68))); // 11c84
        if (ex) v69 = asuint(fmad(-0.7043906f, asfloat(v47), asfloat(v69))); // 11c8c
        if (ex) v70 = asuint(fmad(-0.9381556f, asfloat(v47), asfloat(v70))); // 11c94
        if (ex) v72 = asuint(fmad(-1.0631465f, asfloat(v47), asfloat(v72))); // 11c9c
        m20 = ex && (asfloat(v51) > asfloat(v48)); // 11ca8
        if (ex) v51 = v39; // 11cb0
        if (ex) v51 = asuint(fmad(-0.8184876f, asfloat(v47), asfloat(v51))); // 11cb4
        m12 = ex && (asfloat(v52) > asfloat(v56)); // 11cc0
        if (ex) v52 = m20 ? 0x3f74afb1u : 0x0u; // 11cc8
        if (ex) v48 = asuint(mul_legacy(asfloat(v52), asfloat(v48))); // 11cd4
        vcc = ex && (asfloat(v62) > asfloat(v54)); // 11cdc
        if (ex) v62 = m12 ? 0x3f67a822u : 0x0u; // 11ce0
        if (ex) v71 = asuint(fadd(asfloat(v62), asfloat(v52))); // 11cec
        if (ex) v48 = asuint(fmad(asfloat(v62), asfloat(v56), asfloat(v48))); // 11cf0
        m14 = ex && (asfloat(v64) > asfloat(v58)); // 11cf8
        if (ex) v64 = vcc ? 0x3f57ace6u : 0x0u; // 11d00
        if (ex) v71 = asuint(fadd(asfloat(v71), asfloat(v64))); // 11d0c
        if (ex) v48 = asuint(fmad(asfloat(v64), asfloat(v54), asfloat(v48))); // 11d10
        m16 = ex && (asfloat(v65) > asfloat(v55)); // 11d18
        if (ex) v65 = m14 ? 0x3f453656u : 0x0u; // 11d20
        if (ex) v52 = asuint(fadd(asfloat(v71), asfloat(v65))); // 11d2c
        if (ex) v48 = asuint(fmad(asfloat(v65), asfloat(v58), asfloat(v48))); // 11d30
        m18 = ex && (asfloat(v66) > asfloat(v60)); // 11d38
        if (ex) v66 = m16 ? 0x3f3090a1u : 0x0u; // 11d40
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v66))); // 11d4c
        if (ex) v48 = asuint(fmad(asfloat(v66), asfloat(v55), asfloat(v48))); // 11d50
        m22 = ex && (asfloat(v67) > asfloat(v59)); // 11d58
        if (ex) v67 = m18 ? 0x3f19f1b0u : 0x0u; // 11d60
        if (ex) v56 = m22 ? 0x3f018247u : 0x0u; // 11d6c
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v67))); // 11d78
        if (ex) v48 = asuint(fmad(asfloat(v67), asfloat(v60), asfloat(v48))); // 11d7c
        m24 = ex && (asfloat(v68) > asfloat(v57)); // 11d84
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v56))); // 11d8c
        if (ex) v48 = asuint(fmad(asfloat(v56), asfloat(v59), asfloat(v48))); // 11d90
        if (ex) v54 = m24 ? 0x3ecec542u : 0x0u; // 11d94
        m26 = ex && (asfloat(v69) > asfloat(v63)); // 11da4
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v54))); // 11dac
        if (ex) v48 = asuint(fmad(asfloat(v54), asfloat(v57), asfloat(v48))); // 11db0
        m28 = ex && (asfloat(v51) > asfloat(v61)); // 11db8
        if (ex) v51 = m26 ? 0x3e975a1eu : 0x0u; // 11dc0
        if (ex) v47 = m28 ? 0x3e39de64u : 0x0u; // 11dcc
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v51))); // 11dd8
        m30 = ex && (asfloat(v70) > asfloat(v53)); // 11de0
        if (ex) v48 = asuint(fmad(asfloat(v51), asfloat(v63), asfloat(v48))); // 11de8
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v47))); // 11dec
        if (ex) v55 = m30 ? 0x3d7d5090u : 0x0u; // 11df0
        if (ex) v48 = asuint(fmad(asfloat(v47), asfloat(v61), asfloat(v48))); // 11dfc
        m32 = ex && (asfloat(v72) > asfloat(v46)); // 11e04
        if (ex) v52 = asuint(fadd(asfloat(v52), asfloat(v55))); // 11e0c
        if (ex) v48 = asuint(fmad(asfloat(v55), asfloat(v53), asfloat(v48))); // 11e10
        if (ex) v56 = m32 ? 0xbd8152f0u : 0x0u; // 11e14
        if (ex) v51 = asuint(fadd(asfloat(v52), asfloat(v56))); // 11e20
        if (ex) v48 = asuint(fmad(asfloat(v56), asfloat(v46), asfloat(v48))); // 11e24
        if (ex) v47 = asuint(vmax(1e-05f, asfloat(v51))); // 11e28
        m34 = ex && ((0.0f < asfloat(v51)) || (0.0f > asfloat(v51))); // 11e30
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 11e38
        if (ex) v46 = asuint(fmad(asfloat(v47), fneg(asfloat(v48)), asfloat(v39))); // 11e3c
        if (ex) v47 = asuint(rcp_(asfloat(v44))); // 11e44
        if (ex) v46 = asuint(mul_legacy(asfloat(v46), asfloat(v45))); // 11e48
        if (ex) v46 = m34 ? v46 : 0x0u; // 11e4c
        if (ex) v46 = asuint(saturate(mul_legacy(asfloat(v46), asfloat(v47)))); // 11e54
        if (ex) v46 = asuint(vmax(0.03125f, asfloat(v46))); // 11e5c
        if (ex) v47 = asuint(mul_legacy(asfloat(v46), asfloat(v46))); // 11e64
        if (ex) v46 = asuint(saturate(mul_legacy(3.0f, asfloat(v46)))); // 11e68
        if (ex) v48 = asuint(vmin(0.0019531249f, asfloat(v47))); // 11e74
        if (ex) v51 = asuint(vmin(0.009042246f, asfloat(v47))); // 11e7c
        if (ex) v52 = asuint(vmin(0.02481192f, asfloat(v47))); // 11e84
        if (ex) v53 = asuint(vmin(0.052734375f, asfloat(v47))); // 11e8c
        if (ex) v46 = asuint(mul_legacy(asfloat(v46), asfloat(v43))); // 11e94
        if (ex) v48 = asuint(saturate(fadd(-0.0009765625f, asfloat(v48)))); // 11e98
        if (ex) v51 = asuint(saturate(fadd(-0.0019531249f, asfloat(v51)))); // 11ea4
        if (ex) v52 = asuint(saturate(fadd(-0.009042246f, asfloat(v52)))); // 11eb0
        if (ex) v53 = asuint(saturate(fadd(-0.02481192f, asfloat(v53)))); // 11ebc
        if (ex) v48 = m20 ? 0x0u : v48; // 11ec8
        if (ex) v51 = m12 ? 0x0u : v51; // 11ed0
        if (ex) v52 = vcc ? 0x0u : v52; // 11ed8
        if (ex) v53 = m14 ? 0x0u : v53; // 11ee0
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v50))); // 11ee8
        if (ex) v50 = asuint(vmin(0.096281834f, asfloat(v47))); // 11eec
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v51))); // 11ef4
        if (ex) v51 = asuint(vmin(0.15892652f, asfloat(v47))); // 11ef8
        if (ex) v50 = asuint(saturate(fadd(-0.052734375f, asfloat(v50)))); // 11f00
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v52))); // 11f0c
        if (ex) v52 = asuint(vmin(0.24414061f, asfloat(v47))); // 11f10
        if (ex) v51 = asuint(saturate(fadd(-0.096281834f, asfloat(v51)))); // 11f18
        if (ex) v50 = m16 ? 0x0u : v50; // 11f24
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v53))); // 11f2c
        if (ex) v53 = asuint(vmin(0.35539636f, asfloat(v47))); // 11f30
        if (ex) v52 = asuint(saturate(fadd(-0.15892652f, asfloat(v52)))); // 11f38
        if (ex) v51 = m18 ? 0x0u : v51; // 11f44
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v50))); // 11f4c
        if (ex) v50 = asuint(vmin(0.4961661f, asfloat(v47))); // 11f50
        if (ex) v53 = asuint(saturate(fadd(-0.24414061f, asfloat(v53)))); // 11f58
        if (ex) v52 = m22 ? 0x0u : v52; // 11f64
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v51))); // 11f6c
        if (ex) v51 = asuint(vmin(0.66992193f, asfloat(v47))); // 11f70
        if (ex) v50 = asuint(saturate(fadd(-0.35539636f, asfloat(v50)))); // 11f78
        if (ex) v53 = m24 ? 0x0u : v53; // 11f84
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v52))); // 11f8c
        if (ex) v52 = asuint(vmin(0.8801359f, asfloat(v47))); // 11f90
        if (ex) v51 = asuint(saturate(fadd(-0.4961661f, asfloat(v51)))); // 11f98
        if (ex) v50 = m26 ? 0x0u : v50; // 11fa4
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v53))); // 11fac
        if (ex) v52 = asuint(saturate(fadd(-0.66992193f, asfloat(v52)))); // 11fb0
        if (ex) v53 = asuint(vmin(1.1302804f, asfloat(v47))); // 11fbc
        if (ex) v51 = m28 ? 0x0u : v51; // 11fc4
        if (ex) v47 = asuint(rcp_(asfloat(v47))); // 11fcc
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v50))); // 11fd0
        if (ex) v52 = m30 ? 0x0u : v52; // 11fd4
        if (ex) v50 = asuint(saturate(fadd(-0.8801359f, asfloat(v53)))); // 11fdc
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v51))); // 11fe8
        if (ex) v50 = m32 ? 0x0u : v50; // 11fec
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v52))); // 11ff4
        if (ex) v48 = asuint(fadd(asfloat(v48), asfloat(v50))); // 11ff8
        if (ex) v47 = asuint(mul_legacy(asfloat(v48), asfloat(v47))); // 11ffc
        if (ex) v48 = asuint(mul_legacy(asfloat(v47), asfloat(v49))); // 12000
        if (ex) v47 = m8 ? v48 : v47; // 12004
        if (ex) v48 = asuint(mul_legacy(asfloat(v47), asfloat(v47))); // 1200c
        if (ex) v47 = asuint(fmad(asfloat(v47), -2.0f, 3.0f)); // 12010
        if (ex) v47 = asuint(fmad(asfloat(v48), asfloat(v47), fneg(asfloat(v48)))); // 1201c
        if (ex) v48 = asuint(fmad(asfloat(v46), asfloat(v47), asfloat(v48))); // 12024
    }
    live = live || j_12028; j_12028 = false; // 12028
    if (live) {
        ex = m36; // 12028
    }
    live = live || j_12030; j_12030 = false; // 12030
    // ---- exchange first 3: v_readfirstlane at 12030 (the test that all lanes' v48 equal the first lane's). The console's first lane in EXEC here: the least lane of the console wave with
    // live and ex; its value, through group memory. ----
    if (live && ex) InterlockedMin(xfirst[3u * 2u + (gi >> 6u)], gi & 63u);
    xval[gi] = v48;
    GroupMemoryBarrierWithGroupSync();
    uint xf_3 = xval[(gi & ~63u) + min(xfirst[3u * 2u + (gi >> 6u)], 63u)];
    if (live) {
        s12 = xf_3; // v_readfirstlane: the console wave's first lane in EXEC (exchange first 3) // 12030
        if (ex) v46 = v48; // 12034
        vcc = ex && (asfloat(s12) == asfloat(v48)); // 12038
        m12 = vcc != ex; scc = m12; // 1203c
    }
    // ---- exchange count 10: s_bcnt1 of s[12:13] at 12040. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && m12) InterlockedAdd(xcount[10u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_10 = xcount[10u * 2u + (gi >> 6u)];
    if (live) {
        s12 = xc_10; scc = s12 != 0u; // s_bcnt1 over the console wave: exchange count 10 // 12040
        j_1276c = j_1276c || (!scc); live = !(!scc); // 12044
    }
    if (live) {
        if (ex) v40 = 0x1u ^ v40; // 12050
        if (ex) v46 = 0x0u; // 12054
        vcc = ex && (2.0f > asfloat(v44)); // 12058
        m10 = m10 || vcc; scc = m10; // 1205c
        vcc = ex && m40; scc = vcc; // 12060
        if (ex) v47 = m10 ? 0x1u : 0x0u; // 12064
        if (ex) { float4 t = tex_array(e_0_5e0).Load(int4(uint3(v40, v36, v46), 0)); v36 = asuint(t.x); } // 12070
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v37))); // 12080
        if (ex) v36 = asuint(fract_(asfloat(v36))); // 12084
        if (ex) v37 = asuint(trunc_(asfloat(v36))); // 12088
        if (ex) v36 = asuint(fsub(asfloat(v36), asfloat(v37))); // 1208c
        if (ex) v37 = asuint(sin_turns(asfloat(v36))); // 12090
        if (ex) v40 = asuint(cos_turns(asfloat(v36))); // 12094
        j_12114 = j_12114 || (!vcc); live = !(!vcc); // 12098
    }
    if (live) {
        if (ex) v36 = 0xffffffffu; // 1209c
        m10 = m10 != true; scc = m10; // 120a0
        { bool t = m10; m24 = ex; ex = ex && t; scc = ex; } // 120a4
        j_12104 = j_12104 || (!ex); live = !(!ex); // 120a8
    }
    if (live) {
        s20 = 0x92u; // 120b4
        s21 = 0xc00000u; // 120b8
        s22 = 0x14000000u; // 120c0
        s23 = 0x0u; // 120c4
        if (ex) { float4 t = tex(e_0_520).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v38)), 0.0f); v46 = asuint(t.x); v47 = asuint(t.y); } // 120cc
        if (ex) v36 = asuint(fsub(asfloat(v39), asfloat(v46))); // 120dc
        if (ex) v42 = asuint(fmad(0.5f, asfloat(v42), asfloat(v47))); // 120e0
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v45))); // 120e8
        vcc = ex && (asfloat(v39) > asfloat(v42)); // 120ec
        m10 = ex && (!(2.0f < asfloat(v36))); // 120f0
        m10 = m10 || vcc; scc = m10; // 120f8
        if (ex) v36 = m10 ? 0xffffffffu : 0x0u; // 120fc
    }
    live = live || j_12104; j_12104 = false; // 12104
    if (live) {
        ex = m24; // 12104
        vcc = ex && (0xffffffffu == v36); // 12108
        if (ex) v47 = vcc ? 0x1u : 0x0u; // 1210c
    }
    live = live || j_12114; j_12114 = false; // 12114
    if (live) {
        if (ex) v36 = asuint(mul_legacy(asfloat(s51), 0.5f)); // 1211c
        if (ex) v42 = asuint(fadd(asfloat(s50), asfloat(s50))); // 12124
        if (ex) v50 = asuint(mul_legacy(-0.125f, asfloat(s51))); // 1212c
        if (ex) v51 = asuint(mul_legacy(asfloat(s50), 0.5f)); // 12138
        if (ex) v46 = asuint(fmad(asfloat(v34), asfloat(v37), asfloat(v38))); // 12140
        if (ex) v36 = asuint(fmad(asfloat(v36), asfloat(v40), asfloat(v38))); // 12148
        if (ex) v42 = asuint(fmad(asfloat(v42), asfloat(v37), asfloat(v35))); // 12150
        if (ex) v49 = asuint(fmad(asfloat(v40), fneg(asfloat(s50)), asfloat(v35))); // 12158
        s23 = 0x0u; // 12160
        s22 = 0x18500000u; // 12164
        s21 = 0xc00000u; // 1216c
        s20 = 0x3092u; // 12174
        if (ex) v51 = asuint(fmad(asfloat(v51), asfloat(v37), asfloat(v35))); // 12178
        if (ex) v50 = asuint(fmad(asfloat(v50), asfloat(v40), asfloat(v38))); // 12180
        m26 = ex; // 12188
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v49), asfloat(v46)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v46 = asuint(t.x); } // 12190
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v42), asfloat(v36)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v36 = asuint(t.x); } // 1219c
        if (ex) { float4 t = float4(tex(e_0_360).SampleCmpLevelZero(SAMPLER_00003092_00c00000_18500000_00000000, float2(asfloat(v51), asfloat(v50)), asfloat(v39)), 0.0f, 0.0f, 0.0f); v42 = asuint(t.x); } // 121a8
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v46))); // 121b8
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v42))); // 121c0
        if (ex) v46 = asuint(mul_legacy(0.33333334f, asfloat(v36))); // 121c4
        ex = ex && (0x0u == v47); // 121cc
        j_12768 = j_12768 || (!ex); live = !(!ex); // 121d0
    }
    if (live) {
        vcc = ex && (0.0001f <= asfloat(v46)); // 121d4
        if (ex) v42 = 0x0u; // 121dc
        m10 = m8 != true; scc = m10; // 121e0
        m10 = m10 || vcc; scc = m10; // 121e4
        { bool t = m10; m28 = ex; ex = ex && t; scc = ex; } // 121e8
        j_12760 = j_12760 || (!ex); live = !(!ex); // 121ec
    }
    if (live) {
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v44))); // 121f0
        if (ex) v40 = asuint(mul_legacy(asfloat(v40), asfloat(v44))); // 121f4
        if (ex) v42 = v35; // 12200
        if (ex) v47 = v38; // 12204
        if (ex) v49 = asuint(mul_legacy(asfloat(s50), asfloat(v37))); // 12208
        if (ex) v37 = asuint(mul_legacy(asfloat(v37), asfloat(v34))); // 1220c
        if (ex) v50 = asuint(mul_legacy(asfloat(s50), asfloat(v40))); // 12210
        if (ex) v34 = asuint(mul_legacy(asfloat(v40), asfloat(v34))); // 12214
        s20 = 0x92u; // 12218
        if (ex) v40 = asuint(mul_legacy(0.9238795f, asfloat(v49))); // 1221c
        if (ex) v51 = asuint(mul_legacy(0.38268343f, asfloat(v37))); // 12224
        if (ex) v52 = asuint(mul_legacy(0.9238795f, asfloat(v50))); // 1222c
        if (ex) v53 = asuint(mul_legacy(0.9238795f, asfloat(v37))); // 12234
        if (ex) v54 = asuint(mul_legacy(0.92387974f, asfloat(v50))); // 1223c
        if (ex) v40 = asuint(fmad(0.38268343f, asfloat(v50), fneg(asfloat(v40)))); // 12244
        if (ex) v51 = asuint(fmad(0.9238795f, asfloat(v34), asfloat(v51))); // 12250
        if (ex) v52 = asuint(fmad(0.38268343f, asfloat(v49), fneg(asfloat(v52)))); // 12258
        if (ex) v53 = asuint(fmad(-0.38268343f, asfloat(v34), fneg(asfloat(v53)))); // 12264
        s21 = 0xc00000u; // 12270
        if (ex) v42 = asuint(fmad(0.081189886f, asfloat(v40), asfloat(v42))); // 12278
        if (ex) v40 = v35; // 12280
        if (ex) v47 = asuint(fmad(0.081189886f, asfloat(v51), asfloat(v47))); // 12284
        if (ex) v51 = v38; // 1228c
        s22 = 0x14000000u; // 12290
        s23 = 0x0u; // 12294
        if (ex) v40 = asuint(fmad(0.17469282f, asfloat(v52), asfloat(v40))); // 12298
        if (ex) v52 = v54; // 122a0
        if (ex) v51 = asuint(fmad(0.17469282f, asfloat(v53), asfloat(v51))); // 122a4
        if (ex) v53 = asuint(mul_legacy(0.38268298f, asfloat(v34))); // 122ac
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v42), asfloat(v47)), 0.0f); v42 = asuint(t.x); } // 122b8
        if (ex) v55 = asuint(mul_legacy(0.3826839f, asfloat(v50))); // 122c4
        if (ex) v52 = asuint(fmad(0.38268298f, asfloat(v49), asfloat(v52))); // 122cc
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v40), asfloat(v51)), 0.0f); v40 = asuint(t.x); } // 122d4
        if (ex) v51 = v35; // 122e0
        if (ex) v47 = asuint(fmad(0.92387974f, asfloat(v37), fneg(asfloat(v53)))); // 122e4
        if (ex) v53 = v38; // 122f0
        if (ex) v57 = asuint(mul_legacy(0.3826839f, asfloat(v37))); // 122f4
        if (ex) v58 = v38; // 122fc
        if (ex) v51 = asuint(fmad(0.28937906f, asfloat(v52), asfloat(v51))); // 12300
        if (ex) v52 = v35; // 12308
        if (ex) v53 = asuint(fmad(0.28937906f, asfloat(v47), asfloat(v53))); // 1230c
        if (ex) v47 = asuint(fmad(-0.9238793f, asfloat(v49), fneg(asfloat(v55)))); // 12314
        if (ex) v57 = asuint(fmad(0.9238793f, asfloat(v34), fneg(asfloat(v57)))); // 12320
        if (ex) v59 = asuint(mul_legacy(0.38268384f, asfloat(v50))); // 1232c
        if (ex) v60 = v35; // 12334
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v51), asfloat(v53)), 0.0f); v51 = asuint(t.x); } // 12338
        if (ex) v52 = asuint(fmad(0.421875f, asfloat(v47), asfloat(v52))); // 12344
        if (ex) v47 = asuint(mul_legacy(0.38268384f, asfloat(v37))); // 1234c
        if (ex) v58 = asuint(fmad(0.421875f, asfloat(v57), asfloat(v58))); // 12354
        if (ex) v53 = asuint(fmad(0.9238794f, asfloat(v49), fneg(asfloat(v59)))); // 1235c
        if (ex) v59 = asuint(mul_legacy(0.9238793f, asfloat(v37))); // 12368
        if (ex) v57 = asuint(mul_legacy(0.3826839f, asfloat(v49))); // 12370
        if (ex) v47 = asuint(fmad(-0.9238794f, asfloat(v34), fneg(asfloat(v47)))); // 12378
        if (ex) v61 = v38; // 12384
        if (ex) v60 = asuint(fmad(0.5700449f, asfloat(v53), asfloat(v60))); // 12388
        if (ex) v56 = asuint(mul_legacy(0.92387974f, asfloat(v37))); // 12390
        if (ex) v50 = asuint(fmad(0.9238793f, asfloat(v50), fneg(asfloat(v57)))); // 12398
        if (ex) v57 = v35; // 123a4
        if (ex) v61 = asuint(fmad(0.5700449f, asfloat(v47), asfloat(v61))); // 123a8
        if (ex) v59 = asuint(fmad(0.3826839f, asfloat(v34), asfloat(v59))); // 123b0
        if (ex) v62 = v38; // 123b8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v52), asfloat(v58)), 0.0f); v52 = asuint(t.x); } // 123bc
        if (ex) v57 = asuint(fmad(0.7323776f, asfloat(v50), asfloat(v57))); // 123c8
        if (ex) v47 = asuint(fmad(-0.38268295f, asfloat(v49), fneg(asfloat(v54)))); // 123d0
        if (ex) v53 = v35; // 123dc
        if (ex) v50 = asuint(fmad(0.38268295f, asfloat(v34), fneg(asfloat(v56)))); // 123e0
        if (ex) v54 = v38; // 123ec
        if (ex) v34 = asuint(mul_legacy(0.9238793f, asfloat(v34))); // 123f0
        if (ex) v62 = asuint(fmad(0.7323776f, asfloat(v59), asfloat(v62))); // 123f8
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v60), asfloat(v61)), 0.0f); v56 = asuint(t.x); } // 12400
        if (ex) v55 = asuint(fmad(0.9238793f, asfloat(v49), asfloat(v55))); // 1240c
        if (ex) v53 = asuint(fmad(0.90773046f, asfloat(v47), asfloat(v53))); // 12414
        if (ex) v54 = asuint(fmad(0.90773046f, asfloat(v50), asfloat(v54))); // 1241c
        if (ex) v34 = asuint(fmad(0.3826839f, asfloat(v37), fneg(asfloat(v34)))); // 12424
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v57), asfloat(v62)), 0.0f); v57 = asuint(t.x); } // 12430
        if (ex) v35 = asuint(fmad(1.0952f, asfloat(v55), asfloat(v35))); // 1243c
        if (ex) v47 = v39; // 12444
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v53), asfloat(v54)), 0.0f); v37 = asuint(t.x); } // 12448
        if (ex) v38 = asuint(fmad(1.0952f, asfloat(v34), asfloat(v38))); // 12454
        if (ex) v49 = v39; // 1245c
        if (ex) v50 = v39; // 12460
        if (ex) v55 = v39; // 12464
        if (ex) v36 = asuint(mul_legacy(0.00032552084f, asfloat(v36))); // 12468
        if (ex) { float4 t = tex(e_0_360).SampleLevel(SAMPLER_00000092_00c00000_14000000_00000000, float2(asfloat(v35), asfloat(v38)), 0.0f); v34 = asuint(t.x); } // 12470
        if (ex) v35 = asuint(fmul(fmad(asfloat(v43), 0.5f, 0.5f), 2.0f)); // 1247c
        if (ex) v38 = v39; // 12484
        if (ex) v36 = m8 ? 0x3a800000u : v36; // 12488
        if (ex) v35 = asuint(mul_legacy(asfloat(v44), asfloat(v35))); // 12494
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v41))); // 12498
        if (ex) v41 = v39; // 1249c
        if (ex) v38 = asuint(fmad(-0.081189886f, asfloat(v35), asfloat(v38))); // 124a0
        if (ex) v41 = asuint(fmad(-0.17469282f, asfloat(v35), asfloat(v41))); // 124a8
        if (ex) v47 = asuint(fmad(-0.28937906f, asfloat(v35), asfloat(v47))); // 124b0
        if (ex) v49 = asuint(fmad(-0.421875f, asfloat(v35), asfloat(v49))); // 124b8
        if (ex) v50 = asuint(fmad(-0.5700449f, asfloat(v35), asfloat(v50))); // 124c0
        if (ex) v55 = asuint(fmad(-1.0952f, asfloat(v35), asfloat(v55))); // 124c8
        m12 = ex && (asfloat(v38) > asfloat(v42)); // 124d4
        if (ex) v38 = v39; // 124dc
        vcc = ex && (asfloat(v41) > asfloat(v40)); // 124e4
        if (ex) v41 = m12 ? 0x3f6b3724u : 0x0u; // 124e8
        if (ex) v38 = asuint(fmad(-0.7323776f, asfloat(v35), asfloat(v38))); // 124f4
        if (ex) v53 = vcc ? 0x3f534755u : 0x0u; // 124fc
        m14 = ex && (asfloat(v47) > asfloat(v51)); // 1250c
        if (ex) v47 = v39; // 12514
        if (ex) v54 = m14 ? 0x3f35eb41u : 0x0u; // 12518
        if (ex) v47 = asuint(fmad(-0.90773046f, asfloat(v35), asfloat(v47))); // 12524
        m10 = ex && (asfloat(v49) > asfloat(v52)); // 12530
        if (ex) v49 = asuint(fadd(asfloat(v53), asfloat(v41))); // 12538
        if (ex) v41 = asuint(mul_legacy(asfloat(v41), asfloat(v42))); // 1253c
        if (ex) v49 = asuint(fadd(asfloat(v49), asfloat(v54))); // 12540
        if (ex) v41 = asuint(fmad(asfloat(v53), asfloat(v40), asfloat(v41))); // 12544
        m16 = ex && (asfloat(v50) > asfloat(v56)); // 1254c
        if (ex) v50 = m10 ? 0x3f140000u : 0x0u; // 12554
        if (ex) v41 = asuint(fmad(asfloat(v54), asfloat(v51), asfloat(v41))); // 12560
        m18 = ex && (asfloat(v38) > asfloat(v57)); // 12568
        if (ex) v38 = m16 ? 0x3edc2314u : 0x0u; // 12570
        if (ex) v42 = asuint(fadd(asfloat(v49), asfloat(v50))); // 1257c
        m20 = ex && (asfloat(v47) > asfloat(v37)); // 12584
        if (ex) v41 = asuint(fmad(asfloat(v50), asfloat(v52), asfloat(v41))); // 1258c
        if (ex) v35 = m18 ? 0x3e8905ceu : 0x0u; // 12590
        if (ex) v40 = asuint(fadd(asfloat(v42), asfloat(v38))); // 1259c
        if (ex) v42 = m20 ? 0x3dbcf7d0u : 0x0u; // 125a0
        m22 = ex && (asfloat(v55) > asfloat(v34)); // 125b0
        if (ex) v41 = asuint(fmad(asfloat(v38), asfloat(v56), asfloat(v41))); // 125b8
        if (ex) v40 = asuint(fadd(asfloat(v40), asfloat(v35))); // 125bc
        if (ex) v47 = m22 ? 0xbdc2f830u : 0x0u; // 125c0
        if (ex) v41 = asuint(fmad(asfloat(v35), asfloat(v57), asfloat(v41))); // 125cc
        if (ex) v40 = asuint(fadd(asfloat(v40), asfloat(v42))); // 125d0
        if (ex) v41 = asuint(fmad(asfloat(v42), asfloat(v37), asfloat(v41))); // 125d4
        if (ex) v38 = asuint(fadd(asfloat(v40), asfloat(v47))); // 125d8
        if (ex) v41 = asuint(fmad(asfloat(v47), asfloat(v34), asfloat(v41))); // 125dc
        if (ex) v34 = asuint(rcp_(asfloat(v44))); // 125e0
        if (ex) v35 = asuint(vmax(1e-05f, asfloat(v38))); // 125e4
        m24 = ex && ((0.0f < asfloat(v38)) || (0.0f > asfloat(v38))); // 125ec
        if (ex) v35 = asuint(rcp_(asfloat(v35))); // 125f4
        if (ex) v39 = asuint(fmad(fneg(asfloat(v41)), asfloat(v35), asfloat(v39))); // 125f8
        if (ex) v35 = asuint(mul_legacy(asfloat(v39), asfloat(v45))); // 12600
        if (ex) v35 = m24 ? v35 : 0x0u; // 12604
        if (ex) v34 = asuint(saturate(mul_legacy(asfloat(v35), asfloat(v34)))); // 1260c
        if (ex) v34 = asuint(vmax(0.03125f, asfloat(v34))); // 12614
        if (ex) v35 = asuint(mul_legacy(asfloat(v34), asfloat(v34))); // 1261c
        if (ex) v34 = asuint(saturate(mul_legacy(3.0f, asfloat(v34)))); // 12620
        if (ex) v37 = asuint(vmin(0.0065917973f, asfloat(v35))); // 1262c
        if (ex) v38 = asuint(vmin(0.030517584f, asfloat(v35))); // 12634
        if (ex) v39 = asuint(vmin(0.08374024f, asfloat(v35))); // 1263c
        if (ex) v40 = asuint(vmin(0.17797852f, asfloat(v35))); // 12644
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v43))); // 1264c
        if (ex) v37 = asuint(saturate(fadd(-0.0009765625f, asfloat(v37)))); // 12650
        if (ex) v38 = asuint(saturate(fadd(-0.0065917973f, asfloat(v38)))); // 1265c
        if (ex) v39 = asuint(saturate(fadd(-0.030517584f, asfloat(v39)))); // 12668
        if (ex) v40 = asuint(saturate(fadd(-0.08374024f, asfloat(v40)))); // 12674
        if (ex) v37 = m12 ? 0x0u : v37; // 12680
        if (ex) v38 = vcc ? 0x0u : v38; // 12688
        if (ex) v39 = m14 ? 0x0u : v39; // 12690
        if (ex) v40 = m10 ? 0x0u : v40; // 12698
        if (ex) v36 = asuint(fadd(asfloat(v37), asfloat(v36))); // 126a0
        if (ex) v37 = asuint(vmin(0.32495117f, asfloat(v35))); // 126a4
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v38))); // 126ac
        if (ex) v38 = asuint(vmin(0.53637695f, asfloat(v35))); // 126b0
        if (ex) v37 = asuint(saturate(fadd(-0.17797852f, asfloat(v37)))); // 126b8
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v39))); // 126c4
        if (ex) v39 = asuint(vmin(0.8239746f, asfloat(v35))); // 126c8
        if (ex) v38 = asuint(saturate(fadd(-0.32495117f, asfloat(v38)))); // 126d0
        if (ex) v37 = m16 ? 0x0u : v37; // 126dc
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v40))); // 126e4
        if (ex) v39 = asuint(saturate(fadd(-0.53637695f, asfloat(v39)))); // 126e8
        if (ex) v40 = asuint(vmin(1.1994629f, asfloat(v35))); // 126f4
        if (ex) v38 = m18 ? 0x0u : v38; // 126fc
        if (ex) v35 = asuint(rcp_(asfloat(v35))); // 12704
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v37))); // 12708
        if (ex) v39 = m20 ? 0x0u : v39; // 1270c
        if (ex) v37 = asuint(saturate(fadd(-0.8239746f, asfloat(v40)))); // 12714
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v38))); // 12720
        if (ex) v37 = m22 ? 0x0u : v37; // 12724
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v39))); // 1272c
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v37))); // 12730
        if (ex) v35 = asuint(mul_legacy(asfloat(v36), asfloat(v35))); // 12734
        if (ex) v36 = asuint(mul_legacy(asfloat(v35), asfloat(v46))); // 12738
        if (ex) v35 = m8 ? v36 : v35; // 1273c
        if (ex) v42 = asuint(mul_legacy(asfloat(v35), asfloat(v35))); // 12744
        if (ex) v35 = asuint(fmad(asfloat(v35), -2.0f, 3.0f)); // 12748
        if (ex) v35 = asuint(fmad(asfloat(v42), asfloat(v35), fneg(asfloat(v42)))); // 12754
        if (ex) v42 = asuint(fmad(asfloat(v34), asfloat(v35), asfloat(v42))); // 1275c
    }
    live = live || j_12760; j_12760 = false; // 12760
    if (live) {
        ex = m28; // 12760
        if (ex) v46 = v42; // 12764
    }
    live = live || j_12768; j_12768 = false; // 12768
    if (live) {
        ex = m26; // 12768
    }
    live = live || j_1276c; j_1276c = false; // 1276c
    if (live) {
        if (ex) v35 = 0x3f800000u; // 1276c
        if (ex) v34 = 0x0u; // 12770
        vcc = ex && m68; scc = vcc; // 12774
        j_127c8 = j_127c8 || (!vcc); live = !(!vcc); // 12778
    }
    if (live) {
        if (ex) v12 = asuint(vmin(vmin(asfloat(v12), asfloat(v13)), asfloat(v14))); // 1277c
        if (ex) v13 = uint(int(asfloat(s59))); // 12784
        if (ex) v12 = asuint(vmin(1.0f, asfloat(v12))); // 12788
        s8 = v13; // v_readfirstlane: this lane (made from scalars) // 1278c
        if (ex) v13 = asuint(vmin(asfloat(v12), asfloat(v33))); // 12790
        scc = s8 == 0x3u; // 12794
        m8 = scc ? ex : false; // 12798
        if (ex) v12 = m8 ? v12 : v13; // 1279c
        s8 = 0x41855556u; // 127a4
        if (ex) v13 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -7.0f))); // 127ac
        if (ex) v35 = asuint(saturate(fmad(asfloat(v12), asfloat(s8), -6.0f))); // 127b8
        if (ex) v34 = asuint(mul_legacy(asfloat(v13), asfloat(v13))); // 127c4
    }
    live = live || j_127c8; j_127c8 = false; // 127c8
    if (live) {
        if (ex) v12 = asuint(saturate(fadd(asfloat(v34), asfloat(v48)))); // 127c8
        if (ex) v13 = asuint(saturate(fadd(asfloat(v34), 1.0f))); // 127d0
        if (ex) v14 = asuint(saturate(fadd(asfloat(v34), asfloat(v46)))); // 127d8
        if (ex) v39 = asuint(mul_legacy(asfloat(v13), asfloat(v12))); // 127e0
        if (ex) v45 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 127e4
    }
    live = live || j_127e8; j_127e8 = false; // 127e8
    if (live) {
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 127e8
        j_1283c = j_1283c || (!ex); live = !(!ex); // 127ec
    }
    if (live) {
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); } // 127fc
        if (ex) v13 = asuint(mul_legacy(asfloat(s9), asfloat(v25))); // 12808
        if (ex) v13 = asuint(fmad(asfloat(s8), asfloat(v26), asfloat(v13))); // 1280c
        if (ex) v13 = asuint(fmad(asfloat(s10), asfloat(v24), asfloat(v13))); // 12810
        if (ex) v12 = asuint(saturate(mul_legacy(5.0f, asfloat(v13)))); // 12814
        if (ex) v13 = asuint(fadd(fmul(-2.0f, asfloat(v12)), 3.0f)); // 12820
        if (ex) v12 = asuint(mul_legacy(asfloat(v12), asfloat(v12))); // 12828
        if (ex) v12 = asuint(saturate(fmad(fneg(asfloat(v12)), asfloat(v13), 1.0f))); // 1282c
        if (ex) v39 = asuint(mul_legacy(asfloat(v12), asfloat(v39))); // 12834
        if (ex) v45 = asuint(mul_legacy(asfloat(v12), asfloat(v45))); // 12838
    }
    live = live || j_1283c; j_1283c = false; // 1283c
    if (live) {
        ex = m2; // 1283c
        vcc = ex && (0.0001f < asfloat(v39)); // 12840
        m2 = ex && (0.0001f < asfloat(v45)); // 12848
        if (ex) v12 = asuint(mul_legacy(asfloat(v39), asfloat(v22))); // 12854
        if (ex) v14 = asuint(mul_legacy(asfloat(v45), asfloat(v22))); // 12858
        vcc = vcc || m2; scc = vcc; // 1285c
        if (ex) v13 = vcc ? v14 : v45; // 12860
        if (ex) v22 = vcc ? v12 : v39; // 12864
        m2 = ex && (0.0001f < asfloat(v13)); // 12868
        vcc = ex && (0.0001f < asfloat(v22)); // 12874
        m2 = vcc || m2; scc = m2; // 1287c
        { bool t = m2; m32 = ex; ex = ex && t; scc = ex; } // 12880
        j_14aa4 = j_14aa4 || (!ex); live = !(!ex); // 12884
    }
    if (live) {
        if (ex) v12 = asuint(fsub(1.0f, asfloat(v35))); // 12888
        vcc = ex && !m56; scc = vcc; // 1288c
        j_12c58 = j_12c58 || (!vcc); live = !(!vcc); // 12890
    }
    if (live) {
        if (ex) v14 = m66 ? 0x0u : v12; // 12894
        scc = s72 == 0x0u; // 1289c
        j_12c20 = j_12c20 || (!scc); live = !(!scc); // 128a0
    }
    if (live) {
        { uint2 w = raw_const(e_0_140, sh_0_140, 1532u); s2 = view_dword(w, 0u); s3 = view_dword(w, 1u); } // 128b0
        if (ex) v33 = s2 + v30; // 128bc
        if (ex) v34 = s3 + v5; // 128c0
        m2 = ex; // 128c4
        if (ex) v33 = asuint(float(v33)); // 128c8
        if (ex) v34 = asuint(float(v34)); // 128cc
        if (ex) v33 = asuint(mul_legacy(0.33333334f, asfloat(v33))); // 128d0
        if (ex) v34 = asuint(mul_legacy(0.33333334f, asfloat(v34))); // 128d8
        if (ex) v35 = asuint(fract_(asfloat(v33))); // 128e0
        vcc = ex && (asfloat(v33) >= fneg(asfloat(v33))); // 128e4
        if (ex) v33 = vcc ? asuint(asfloat(v35)) : asuint(fneg(asfloat(v35))); // 128ec
        if (ex) v35 = asuint(fract_(asfloat(v34))); // 128f4
        vcc = ex && (asfloat(v34) >= fneg(asfloat(v34))); // 128f8
        if (ex) v33 = asuint(mul_legacy(3.0f, asfloat(v33))); // 12900
        if (ex) v34 = vcc ? asuint(asfloat(v35)) : asuint(fneg(asfloat(v35))); // 12908
        if (ex) v33 = asuint(fmad(9.0f, asfloat(v34), asfloat(v33))); // 12910
        if (ex) v33 = uint(int(asfloat(v33))); // 12918
        if (ex) v33 = s88 + v33; // 1291c
        if (ex) v34 = mul_hi_u32(0x38e38e39u, v33); // 12920
        if (ex) v34 = v34 >> (0x1u & 31u); // 1292c
        if (ex) v34 = (v34 << (0x3u & 31u)) + v34; // 12930
        if (ex) v34 = v33 - v34; // 12938
        if (ex) v33 = 0x3f666666u; // 1293c
        ex = ex && (0x0u != v34); // 12944
        if (ex) v33 = (v34 << (0x2u & 31u)) + 0x1cu; // 12948
        if (ex) v33 = 0x1cu & v33; // 12950
        if (ex) v33 = bfe_u32(0x18476352u, v33, 0x4u); // 12954
        if (ex) v33 = asuint(float(v33 & 0xffu)); // 12960
        if (ex) v33 = asuint(mul_legacy(0.1f, asfloat(v33))); // 12964
        ex = m2; // 1296c
        if (ex) v34 = asuint(mul_legacy(0.5f, asfloat(v33))); // 12970
        if (ex) v35 = asuint(float(v30)); // 12974
        if (ex) v30 = v30 >> (0x1u & 31u); // 12988
        if (ex) v34 = asuint(trunc_(asfloat(v34))); // 1298c
        if (ex) v37 = v35; // 12990
        if (ex) v40 = v35; // 12994
        if (ex) v33 = asuint(fmad(asfloat(v33), 0.5f, fneg(asfloat(v34)))); // 12998
        if (ex) v34 = asuint(float(v5)); // 129a0
        if (ex) v5 = v5 >> (0x1u & 31u); // 129a4
        if (ex) v36 = asuint(cos_turns(asfloat(v33))); // 129a8
        if (ex) v39 = v34; // 129ac
        if (ex) v38 = v34; // 129b0
        if (ex) v33 = asuint(sin_turns(asfloat(v33))); // 129b4
        if (ex) v39 = asuint(fmad(1.05f, asfloat(v36), asfloat(v39))); // 129b8
        if (ex) v37 = asuint(fmad(-1.05f, asfloat(v36), asfloat(v37))); // 129c0
        if (ex) v35 = asuint(fmad(1.05f, asfloat(v36), asfloat(v35))); // 129c8
        if (ex) v38 = asuint(fmad(1.05f, asfloat(v33), asfloat(v38))); // 129d0
        if (ex) v40 = asuint(fmad(1.05f, asfloat(v33), asfloat(v40))); // 129d8
        if (ex) v34 = asuint(fmad(-1.05f, asfloat(v33), asfloat(v34))); // 129e0
        if (ex) v33 = uint(asfloat(v37)); // 129e8
        if (ex) v37 = uint(asfloat(v39)); // 129ec
        if (ex) v36 = uint(asfloat(v38)); // 129f0
        if (ex) v38 = uint(asfloat(v40)); // 129f4
        if (ex) v35 = uint(asfloat(v35)); // 129f8
        if (ex) v34 = uint(asfloat(v34)); // 129fc
        if (ex) v37 = v37 >> (0x1u & 31u); // 12a00
        if (ex) v36 = v36 >> (0x1u & 31u); // 12a04
        if (ex) v38 = v38 >> (0x1u & 31u); // 12a08
        if (ex) v33 = v33 >> (0x1u & 31u); // 12a0c
        if (ex) v34 = v34 >> (0x1u & 31u); // 12a10
        if (ex) v35 = v35 >> (0x1u & 31u); // 12a14
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v33, v36), 0)); v39 = asuint(t.x); } // 12a1c
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v38, v37), 0)); v40 = asuint(t.x); } // 12a28
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v35, v34), 0)); v41 = asuint(t.x); } // 12a34
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v38, v37), 0)); v37 = asuint(t.x); } // 12a40
        if (ex) { float4 t = tex(e_0_6a0).Load(int3(uint2(v33, v34), 0)); v38 = asuint(t.x); } // 12a4c
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v33, v36), 0)); v36 = asuint(t.x); } // 12a58
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v35, v34), 0)); v35 = asuint(t.x); } // 12a64
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v33, v34), 0)); v33 = asuint(t.x); } // 12a70
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v5), 0)); v5 = asuint(t.x); } // 12a7c
        if (ex) v34 = asuint(rcp_(abs(asfloat(v39)))); // 12a8c
        if (ex) v30 = asuint(rcp_(abs(asfloat(v40)))); // 12a98
        if (ex) v40 = asuint(float(v37 & 0xffu)); // 12aa4
        if (ex) v37 = bfe_u32(v37, 0xdu, 0x1u); // 12aa8
        if (ex) v42 = bfe_u32(v35, 0xdu, 0x1u); // 12ab4
        if (ex) v35 = asuint(float(v35 & 0xffu)); // 12abc
        if (ex) v39 = asuint(rcp_(abs(asfloat(v41)))); // 12ac0
        if (ex) v34 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v34), 1.0f)); // 12ac8
        if (ex) v41 = bfe_u32(v36, 0xdu, 0x1u); // 12ad0
        if (ex) v37 = asuint(float(v37 & 0xffu)); // 12ad8
        if (ex) v43 = bfe_u32(v33, 0xdu, 0x1u); // 12ae0
        if (ex) v30 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v30), 1.0f)); // 12ae8
        if (ex) v38 = asuint(rcp_(abs(asfloat(v38)))); // 12af0
        m8 = ex && (0.075f > abs(asfloat(v34))); // 12af8
        if (ex) v34 = asuint(mul_legacy(0.003921569f, asfloat(v40))); // 12b04
        if (ex) v41 = asuint(float(v41 & 0xffu)); // 12b0c
        m2 = ex && (0.075f > abs(asfloat(v30))); // 12b10
        if (ex) v30 = asuint(float(v36 & 0xffu)); // 12b1c
        if (ex) v36 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v39), 1.0f)); // 12b20
        if (ex) v39 = m8 ? 0x3f800000u : 0x0u; // 12b28
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v34))); // 12b30
        if (ex) v40 = m2 ? 0x3f800000u : 0x0u; // 12b34
        if (ex) v32 = asuint(fmad(fneg(abs(asfloat(v32))), asfloat(v38), 1.0f)); // 12b3c
        m2 = ex && (0.075f > abs(asfloat(v36))); // 12b44
        if (ex) v30 = asuint(mul_legacy(0.003921569f, asfloat(v30))); // 12b50
        if (ex) v37 = asuint(fadd(asfloat(v41), asfloat(v37))); // 12b58
        if (ex) v36 = asuint(fadd(asfloat(v39), asfloat(v40))); // 12b5c
        if (ex) v41 = asuint(float(v42 & 0xffu)); // 12b60
        if (ex) v38 = m2 ? 0x3f800000u : 0x0u; // 12b64
        m2 = ex && (0.075f > abs(asfloat(v32))); // 12b6c
        if (ex) v32 = asuint(float(v33 & 0xffu)); // 12b78
        if (ex) v33 = asuint(mul_legacy(0.003921569f, asfloat(v35))); // 12b7c
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v40))); // 12b84
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v30))); // 12b88
        if (ex) v35 = m2 ? 0x3f800000u : 0x0u; // 12b8c
        if (ex) v36 = asuint(fadd(asfloat(v36), asfloat(v38))); // 12b94
        if (ex) v40 = v5 >> (0xdu & 31u); // 12b9c
        if (ex) v42 = asuint(float(v43 & 0xffu)); // 12ba0
        if (ex) v37 = asuint(fadd(asfloat(v37), asfloat(v41))); // 12ba4
        if (ex) v5 = asuint(float(v5 & 0xffu)); // 12ba8
        if (ex) v32 = asuint(mul_legacy(0.003921569f, asfloat(v32))); // 12bac
        if (ex) v34 = asuint(fmad(asfloat(v30), asfloat(v39), asfloat(v34))); // 12bb4
        if (ex) v30 = asuint(fadd(asfloat(v36), asfloat(v35))); // 12bb8
        if (ex) v33 = asuint(mul_legacy(asfloat(v33), asfloat(v33))); // 12bbc
        if (ex) v36 = 0x1u & v40; // 12bc0
        if (ex) v37 = asuint(fadd(asfloat(v37), asfloat(v42))); // 12bc4
        if (ex) v5 = asuint(mul_legacy(0.003921569f, asfloat(v5))); // 12bc8
        if (ex) v32 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 12bd0
        if (ex) v34 = asuint(fmad(asfloat(v33), asfloat(v38), asfloat(v34))); // 12bd4
        if (ex) v39 = asuint(rcp_(asfloat(v30))); // 12bd8
        vcc = ex && (0x1u == v36); // 12bdc
        m2 = ex && (0.0f < asfloat(v37)); // 12be0
        if (ex) v5 = asuint(mul_legacy(asfloat(v5), asfloat(v5))); // 12be8
        if (ex) v34 = asuint(fmad(asfloat(v32), asfloat(v35), asfloat(v34))); // 12bec
        vcc = vcc || m2; scc = vcc; // 12bf0
        m2 = ex && (0.0f == asfloat(v30)); // 12bf4
        if (ex) v5 = vcc ? 0x0u : v5; // 12bfc
        if (ex) v32 = asuint(mul_legacy(asfloat(v34), asfloat(v39))); // 12c04
        if (ex) v5 = m2 ? v5 : v32; // 12c08
        if (ex) v14 = asuint(saturate(fadd(asfloat(v5), asfloat(v14)))); // 12c10
        if (ex) v14 = vcc ? v5 : v14; // 12c18
        j_12c50 = j_12c50 || (true); live = !(true); // 12c1c
    }
    live = live || j_12c20; j_12c20 = false; // 12c20
    if (live) {
        if (ex) { float4 t = tex(e_0_6e0).Load(int3(uint2(v30, v5), 0)); v5 = asuint(t.x); } // 12c2c
        if (ex) v5 = asuint(float(v5 & 0xffu)); // 12c3c
        if (ex) v5 = asuint(mul_legacy(0.003921569f, asfloat(v5))); // 12c40
        if (ex) v14 = asuint(saturate(fmad(asfloat(v5), asfloat(v5), asfloat(v14)))); // 12c48
    }
    live = live || j_12c50; j_12c50 = false; // 12c50
    if (live) {
        if (ex) v22 = asuint(mul_legacy(asfloat(v14), asfloat(v22))); // 12c50
        if (ex) v13 = asuint(mul_legacy(asfloat(v14), asfloat(v13))); // 12c54
    }
    live = live || j_12c58; j_12c58 = false; // 12c58
    if (live) {
        vcc = ex && (0.0001f < asfloat(v22)); // 12c58
        m2 = ex && (0.0001f < asfloat(v13)); // 12c60
        m2 = vcc || m2; scc = m2; // 12c6c
        { bool t = m2; m34 = ex; ex = ex && t; scc = ex; } // 12c70
        j_14aa4 = j_14aa4 || (!ex); live = !(!ex); // 12c74
    }
    if (live) {
        if (ex) v5 = v27 >> (0x3u & 31u); // 12c88
        if (ex) v13 = 0x3u & v27; // 12c8c
        if (ex) v12 = asuint(saturate(fadd(fmul(asfloat(v12), -2.0f), 1.0f))); // 12c90
        if (ex) v14 = asuint(mul_legacy(asfloat(v26), asfloat(v16))); // 12c98
        if (ex) v5 = 0x1u & v5; // 12c9c
        vcc = ex && (0x1u == v13); // 12ca0
        m2 = ex && (0.0f == asfloat(v12)); // 12ca4
        if (ex) v13 = asuint(mul_legacy(asfloat(v24), asfloat(v16))); // 12cac
        { uint2 w = cbv_at(e_1_120, 96u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 12cb4
        { uint2 w = cbv_at(e_1_120, 296u); s20 = view_dword(w, 0u); } // 12cbc
        { uint2 w = raw_const(e_1_0, sh_1_0, 272u); s12 = view_dword(w, 0u); s13 = view_dword(w, 1u); s14 = view_dword(w, 2u); s15 = view_dword(w, 3u); } // 12cc4
        m8 = ex && (0x1u == v5); // 12cd0
        if (ex) v5 = asuint(mul_legacy(asfloat(v25), asfloat(v16))); // 12cd8
        m10 = vcc || m8; scc = m10; // 12cdc
        vcc = m10 && m2; scc = vcc; // 12ce0
        if (ex) v17 = asuint(fmad(asfloat(s19), asfloat(v14), asfloat(v17))); // 12ce8
        if (ex) v18 = asuint(fmad(asfloat(s19), asfloat(v5), asfloat(v18))); // 12cec
        if (ex) v19 = asuint(fmad(asfloat(s19), asfloat(v13), asfloat(v19))); // 12cf0
        scc = s20 != 0x0u; // 12cf4
        m28 = scc ? ex : false; // 12cf8
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 12cfc
        j_12d20 = j_12d20 || (!ex); live = !(!ex); // 12d00
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 184u); s15 = view_dword(w, 0u); } // 12d10
        if (ex) v5 = s15; // 12d1c
    }
    live = live || j_12d20; j_12d20 = false; // 12d20
    if (live) {
        ex = m10 && !ex; scc = ex; // 12d20
        j_12d48 = j_12d48 || (!ex); live = !(!ex); // 12d24
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 116u); s15 = view_dword(w, 0u); } // 12d34
        if (ex) v5 = asuint(fmad(asfloat(s15), asfloat(v12), asfloat(s17))); // 12d40
    }
    live = live || j_12d48; j_12d48 = false; // 12d48
    if (live) {
        ex = m10; // 12d48
        if (ex) v14 = s16; // 12d4c
        if (ex) v13 = s18; // 12d50
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 12d54
        j_12d78 = j_12d78 || (!ex); live = !(!ex); // 12d58
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 152u); s15 = view_dword(w, 0u); } // 12d68
        if (ex) v13 = s15; // 12d74
    }
    live = live || j_12d78; j_12d78 = false; // 12d78
    if (live) {
        ex = m10 && !ex; scc = ex; // 12d78
        j_12d9c = j_12d9c || (!ex); live = !(!ex); // 12d7c
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 120u); s15 = view_dword(w, 0u); } // 12d8c
        if (ex) v13 = asuint(fmad(asfloat(s15), asfloat(v12), asfloat(v13))); // 12d98
    }
    live = live || j_12d9c; j_12d9c = false; // 12d9c
    if (live) {
        ex = m10; // 12d9c
        { uint2 w = cbv_at(e_1_120, 240u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 12dac
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 12db4
        j_12dc4 = j_12dc4 || (!ex); live = !(!ex); // 12db8
    }
    if (live) {
        if (ex) v30 = s18; // 12dc0
    }
    live = live || j_12dc4; j_12dc4 = false; // 12dc4
    if (live) {
        ex = m10 && !ex; scc = ex; // 12dc4
        j_12dd8 = j_12dd8 || (!ex); live = !(!ex); // 12dc8
    }
    if (live) {
        if (ex) v30 = asuint(fmad(asfloat(s17), asfloat(v12), asfloat(s16))); // 12dd0
    }
    live = live || j_12dd8; j_12dd8 = false; // 12dd8
    if (live) {
        ex = m10; // 12dd8
        { bool t = vcc; m10 = ex; ex = ex && t; scc = ex; } // 12ddc
        j_12e04 = j_12e04 || (!ex); live = !(!ex); // 12de0
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 180u); s15 = view_dword(w, 0u); } // 12df4
        if (ex) v14 = s15; // 12e00
    }
    live = live || j_12e04; j_12e04 = false; // 12e04
    if (live) {
        ex = m10 && !ex; scc = ex; // 12e04
        j_12e2c = j_12e2c || (!ex); live = !(!ex); // 12e08
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 112u); s15 = view_dword(w, 0u); } // 12e1c
        if (ex) v14 = asuint(fmad(asfloat(s15), asfloat(v12), asfloat(v14))); // 12e28
    }
    live = live || j_12e2c; j_12e2c = false; // 12e2c
    if (live) {
        ex = m10; // 12e2c
        m10 = m2 != true; scc = m10; // 12e30
        { bool t = m10; m10 = ex; ex = ex && t; scc = ex; } // 12e34
        j_12e9c = j_12e9c || (!ex); live = !(!ex); // 12e38
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 256u); s16 = view_dword(w, 0u); s17 = view_dword(w, 1u); s18 = view_dword(w, 2u); s19 = view_dword(w, 3u); } // 12e48
        { uint2 w = cbv_at(e_1_120, 272u); s15 = view_dword(w, 0u); } // 12e50
        if (ex) v32 = asuint(fsub(asfloat(s17), asfloat(s16))); // 12e5c
        if (ex) v33 = asuint(fsub(asfloat(v16), asfloat(s16))); // 12e64
        if (ex) v34 = asuint(fsub(asfloat(s18), asfloat(v30))); // 12e68
        if (ex) v35 = asuint(fsub(asfloat(s19), asfloat(v14))); // 12e6c
        if (ex) v36 = asuint(fsub(asfloat(s15), asfloat(v13))); // 12e70
        if (ex) v32 = asuint(rcp_(asfloat(v32))); // 12e74
        if (ex) v32 = asuint(saturate(mul_legacy(asfloat(v33), asfloat(v32)))); // 12e78
        if (ex) v33 = asuint(fadd(fmul(-2.0f, asfloat(v32)), 3.0f)); // 12e80
        if (ex) v32 = asuint(mul_legacy(asfloat(v32), asfloat(v32))); // 12e88
        if (ex) v32 = asuint(mul_legacy(asfloat(v32), asfloat(v33))); // 12e8c
        if (ex) v30 = asuint(fmad(asfloat(v32), asfloat(v34), asfloat(v30))); // 12e90
        if (ex) v14 = asuint(fmad(asfloat(v35), asfloat(v32), asfloat(v14))); // 12e94
        if (ex) v13 = asuint(fmad(asfloat(v36), asfloat(v32), asfloat(v13))); // 12e98
    }
    live = live || j_12e9c; j_12e9c = false; // 12e9c
    if (live) {
        ex = m10; // 12e9c
        if (ex) v32 = 0x3f666666u; // 12ea0
        m8 = m8 != true; scc = m8; // 12ea8
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 12eb0
        j_12ed4 = j_12ed4 || (!ex); live = !(!ex); // 12eb4
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 276u); s8 = view_dword(w, 0u); } // 12ec4
        if (ex) v32 = s8; // 12ed0
    }
    live = live || j_12ed4; j_12ed4 = false; // 12ed4
    if (live) {
        ex = m16; // 12ed4
        if (ex) v27 = v27 >> (0x6u & 31u); // 12ed8
        if (ex) v27 = 0x1u & v27; // 12edc
        m8 = ex && (0x1u == v27); // 12ee0
        m8 = m8 || vcc; scc = m8; // 12ee8
        { bool t = m8; m16 = ex; ex = ex && t; scc = ex; } // 12eec
        j_12f30 = j_12f30 || (!ex); live = !(!ex); // 12ef0
    }
    if (live) {
        if (ex) v27 = asuint(mul_legacy(asfloat(v21), asfloat(v25))); // 12ef4
        s8 = 0x3ba3d70au; // 12ef8
        if (ex) v28 = asuint(fmad(0.005f, asfloat(v6), asfloat(s8))); // 12f00
        if (ex) v27 = asuint(fmad(asfloat(v15), asfloat(v26), asfloat(v27))); // 12f0c
        if (ex) v27 = asuint(fmad(asfloat(v29), asfloat(v24), asfloat(v27))); // 12f10
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 12f14
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 12f18
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v28))); // 12f20
        if (ex) v17 = asuint(fmad(asfloat(v27), asfloat(v15), asfloat(v17))); // 12f24
        if (ex) v18 = asuint(fmad(asfloat(v27), asfloat(v21), asfloat(v18))); // 12f28
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 12f2c
    }
    live = live || j_12f30; j_12f30 = false; // 12f30
    if (live) {
        ex = m16 && !ex; scc = ex; // 12f30
        j_12f98 = j_12f98 || (!ex); live = !(!ex); // 12f34
    }
    if (live) {
        if (ex) v27 = 0xc20u & v28; // 12f38
        m10 = ex && (0x5u != v31); // 12f40
        m8 = ex && (0x0u == v27); // 12f48
        m0 = m0 && m8; scc = m0; // 12f50
        m0 = m0 && m10; scc = m0; // 12f54
        { bool t = m0; m0 = ex; ex = ex && t; scc = ex; } // 12f58
        if (ex) v27 = asuint(mul_legacy(asfloat(v21), asfloat(v25))); // 12f5c
        s8 = 0x3ba3d70au; // 12f60
        if (ex) v28 = asuint(fmad(0.005f, asfloat(v6), asfloat(s8))); // 12f68
        if (ex) v27 = asuint(fmad(asfloat(v15), asfloat(v26), asfloat(v27))); // 12f74
        if (ex) v27 = asuint(fmad(asfloat(v29), asfloat(v24), asfloat(v27))); // 12f78
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v27))); // 12f7c
        if (ex) v27 = asuint(saturate(fmad(fneg(asfloat(v27)), asfloat(v27), 1.0f))); // 12f80
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v28))); // 12f88
        if (ex) v17 = asuint(fmad(asfloat(v27), asfloat(v15), asfloat(v17))); // 12f8c
        if (ex) v18 = asuint(fmad(asfloat(v27), asfloat(v21), asfloat(v18))); // 12f90
        if (ex) v19 = asuint(fmad(asfloat(v27), asfloat(v29), asfloat(v19))); // 12f94
    }
    live = live || j_12f98; j_12f98 = false; // 12f98
    if (live) {
        ex = m16; // 12f98
        if (ex) v15 = 0x3ecccccdu; // 12fa4
        if (ex) v15 = vcc ? v15 : 0x40200000u; // 12fac
        if (ex) v15 = asuint(vmax(asfloat(v16), asfloat(v15))); // 12fb4
        if (ex) v15 = asuint(mul_legacy(asfloat(v15), asfloat(v14))); // 12fb8
        if (ex) v14 = asuint(sqrt_(asfloat(v13))); // 12fbc
        { uint2 w = cbv_at(e_1_120, 252u); s8 = view_dword(w, 0u); } // 12fc4
        { bool t = m2; m2 = ex; ex = ex && t; scc = ex; } // 12fcc
        j_12ff0 = j_12ff0 || (!ex); live = !(!ex); // 12fd0
    }
    if (live) {
        if (ex) v12 = 0x3e4ccccdu; // 12fd4
        if (ex) v27 = s8; // 12fe0
        if (ex) v12 = vcc ? v12 : 0x41000000u; // 12fe4
        if (ex) v12 = asuint(vmin(asfloat(v12), asfloat(v15))); // 12fec
    }
    live = live || j_12ff0; j_12ff0 = false; // 12ff0
    if (live) {
        ex = m2 && !ex; scc = ex; // 12ff0
        j_13034 = j_13034 || (!ex); live = !(!ex); // 12ff4
    }
    if (live) {
        if (ex) v13 = asuint(fmad(0.65f, asfloat(v12), 1.0f)); // 12ff8
        s0 = s8 & 0xffffffefu; scc = s0 != 0u; // 13008
        if (ex) v21 = s0; // 13010
        m0 = ex && (asfloat(v12) > asfloat(v6)); // 13014
        if (ex) v13 = asuint(fmad(asfloat(v15), asfloat(v13), -8.0f)); // 1301c
        if (ex) v27 = m0 ? v21 : s8; // 13024
        if (ex) v12 = asuint(fmad(asfloat(v13), asfloat(v12), 8.0f)); // 1302c
    }
    live = live || j_13034; j_13034 = false; // 13034
    if (live) {
        ex = m2; // 13034
        if (ex) v13 = asuint(mul_legacy(asfloat(s13), asfloat(v25))); // 13038
        if (ex) v25 = 0xfffffffdu + v31; // 1303c
        if (ex) v15 = asuint(mul_legacy(asfloat(s12), asfloat(v12))); // 13040
        if (ex) v21 = asuint(mul_legacy(asfloat(s13), asfloat(v12))); // 13044
        m8 = vcc != true; scc = m8; // 1304c
        if (ex) v13 = asuint(fmad(asfloat(s12), asfloat(v26), asfloat(v13))); // 13050
        m0 = ex && (0x1u < v25); // 13054
        if (ex) v13 = asuint(fmad(asfloat(s14), asfloat(v24), asfloat(v13))); // 1305c
        if (ex) v24 = asuint(mul_legacy(asfloat(s14), asfloat(v12))); // 13060
        m0 = m0 && m8; scc = m0; // 13064
        m2 = ex && (-0.0f > asfloat(v13)); // 13068
        if (ex) v13 = 0x3c4ccccdu; // 13074
        if (ex) v12 = m2 ? 0x3f800000u : 0x0u; // 1307c
        { bool t = m0; m8 = ex; ex = ex && t; scc = ex; } // 13084
        j_130a8 = j_130a8 || (!ex); live = !(!ex); // 13088
    }
    if (live) {
        { uint2 w = cbv_at(e_1_120, 156u); s0 = view_dword(w, 0u); } // 13098
        if (ex) v13 = s0; // 130a4
    }
    live = live || j_130a8; j_130a8 = false; // 130a8
    if (live) {
        ex = m8; // 130a8
        if (ex) v25 = 0x3f933333u; // 130c4
        if (ex) v28 = asuint(fsub(asfloat(v17), asfloat(v15))); // 130cc
        if (ex) v21 = asuint(fsub(asfloat(v18), asfloat(v21))); // 130d0
        if (ex) v34 = m28 ? 0x40000000u : 0x3f800000u; // 130d4
        if (ex) v24 = asuint(fsub(asfloat(v19), asfloat(v24))); // 130dc
        if (ex) v15 = vcc ? v25 : 0x3fa00000u; // 130e0
        if (ex) v26 = 0x40c00000u; // 130e8
        if (ex) v29 = v27 >> (0x2u & 31u); // 130f0
        if (ex) v35 = v27 >> (0x9u & 31u); // 130f4
        if (ex) v26 = vcc ? v26 : 0x42000000u; // 130f8
        if (ex) v35 = 0x1u & v35; // 13100
        if (ex) v26 = asuint(rcp_(asfloat(v26))); // 13104
        { uint2 w = cbv_at(e_1_120, 496u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 1310c
        { uint2 w = cbv_at(e_1_100, 360u); s36 = view_dword(w, 0u); s37 = view_dword(w, 1u); } // 13114
        { uint2 w = cbv_at(e_1_100, 376u); s28 = view_dword(w, 0u); s29 = view_dword(w, 1u); } // 1311c
        { uint2 w = cbv_at(e_1_100, 392u); s30 = view_dword(w, 0u); s31 = view_dword(w, 1u); } // 13124
        if (ex) v25 = asuint(mul_legacy(asfloat(s11), asfloat(v28))); // 13130
        if (ex) v31 = asuint(mul_legacy(asfloat(s9), asfloat(v28))); // 13134
        if (ex) v33 = asuint(mul_legacy(asfloat(s8), asfloat(v28))); // 13138
        { uint2 w = cbv_at(e_1_100, 408u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); } // 1313c
        if (ex) v37 = asuint(mul_legacy(asfloat(s37), asfloat(v17))); // 13144
        if (ex) v25 = asuint(fmad(asfloat(s15), asfloat(v21), asfloat(v25))); // 13148
        if (ex) v31 = asuint(fmad(asfloat(s13), asfloat(v21), asfloat(v31))); // 1314c
        if (ex) v33 = asuint(fmad(asfloat(s12), asfloat(v21), asfloat(v33))); // 13150
        { uint2 w = raw_const(e_1_80, sh_1_80, 68u); s0 = view_dword(w, 0u); s1 = view_dword(w, 1u); } // 13154
        if (ex) v39 = asuint(mul_legacy(asfloat(s10), asfloat(v28))); // 1315c
        if (ex) v25 = asuint(fmad(asfloat(s19), asfloat(v24), asfloat(v25))); // 13160
        if (ex) v31 = asuint(fmad(asfloat(s17), asfloat(v24), asfloat(v31))); // 13164
        if (ex) v33 = asuint(fmad(asfloat(s16), asfloat(v24), asfloat(v33))); // 13168
        if (ex) v37 = asuint(fmad(asfloat(s29), asfloat(v18), asfloat(v37))); // 1316c
        if (ex) v17 = asuint(mul_legacy(asfloat(s36), asfloat(v17))); // 13170
        if (ex) v25 = asuint(fadd(asfloat(s23), asfloat(v25))); // 13174
        if (ex) v31 = asuint(fsub(fneg(asfloat(s21)), asfloat(v31))); // 13178
        if (ex) v33 = asuint(fadd(asfloat(s20), asfloat(v33))); // 13180
        if (ex) v39 = asuint(fmad(asfloat(s14), asfloat(v21), asfloat(v39))); // 13184
        if (ex) v37 = asuint(fmad(asfloat(s31), asfloat(v19), asfloat(v37))); // 13188
        if (ex) v36 = asuint(rcp_(asfloat(v25))); // 1318c
        if (ex) v38 = asuint(fmul(fadd(asfloat(v31), asfloat(v25)), 0.5f)); // 13190
        if (ex) v25 = asuint(fmul(fadd(asfloat(v33), asfloat(v25)), 0.5f)); // 13198
        if (ex) v17 = asuint(fmad(asfloat(s28), asfloat(v18), asfloat(v17))); // 131a0
        if (ex) v39 = asuint(fmad(asfloat(s18), asfloat(v24), asfloat(v39))); // 131a4
        if (ex) v21 = asuint(fadd(asfloat(s9), asfloat(v37))); // 131ac
        if (ex) v17 = asuint(fmad(asfloat(s30), asfloat(v19), asfloat(v17))); // 131b0
        if (ex) v19 = asuint(fadd(asfloat(s22), asfloat(v39))); // 131b4
        if (ex) v28 = asuint(fmad(asfloat(v38), asfloat(v36), fneg(asfloat(v4)))); // 131b8
        if (ex) v18 = asuint(fmad(asfloat(v25), asfloat(v36), fneg(asfloat(v23)))); // 131c0
        if (ex) v24 = asuint(rcp_(asfloat(v21))); // 131c8
        if (ex) v21 = 0x1u & v29; // 131cc
        if (ex) v33 = asuint(mul_legacy(asfloat(v19), asfloat(v36))); // 131d0
        if (ex) v28 = asuint(mul_legacy(asfloat(v28), asfloat(v26))); // 131d4
        if (ex) v31 = asuint(mul_legacy(asfloat(v18), asfloat(v26))); // 131d8
        if (ex) v17 = asuint(fadd(asfloat(s8), asfloat(v17))); // 131dc
        vcc = ex && (0x1u == v21); // 131e0
        if (ex) v19 = 0xffffffffu; // 131e4
        if (ex) v18 = asuint(mul_legacy(asfloat(s1), asfloat(v28))); // 131e8
        if (ex) v29 = asuint(mul_legacy(asfloat(s0), asfloat(v31))); // 131ec
        if (ex) v21 = asuint(fmad(asfloat(v24), fneg(asfloat(v17)), asfloat(v33))); // 131f0
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v36))); // 131f8
        m0 = ex; // 131fc
        if (ex) v18 = asuint(mul_legacy(asfloat(v18), asfloat(v18))); // 13200
        if (ex) v18 = asuint(fmad(asfloat(v29), asfloat(v29), asfloat(v18))); // 13204
        if (ex) v29 = asuint(mul_legacy(asfloat(v21), asfloat(v26))); // 13208
        if (ex) v21 = vcc ? v32 : v14; // 1320c
        if (ex) v32 = asuint(mul_legacy(asfloat(v28), asfloat(v34))); // 13210
        if (ex) v37 = asuint(rsq_(asfloat(v18))); // 13214
        if (ex) v18 = vcc ? v30 : v5; // 13218
        if (ex) v30 = asuint(mul_legacy(asfloat(v17), asfloat(v24))); // 1321c
        if (ex) v17 = asuint(mul_legacy(asfloat(v31), asfloat(v34))); // 13220
        if (ex) v34 = asuint(mul_legacy(asfloat(v29), asfloat(v34))); // 13224
        if (ex) v24 = asuint(mul_legacy(asfloat(v38), asfloat(v36))); // 13228
        if (ex) v23 = asuint(fmad(asfloat(v17), asfloat(v37), asfloat(v23))); // 1322c
        if (ex) v4 = asuint(fmad(asfloat(v32), asfloat(v37), asfloat(v4))); // 13230
        if (ex) v30 = asuint(fmad(asfloat(v34), asfloat(v37), asfloat(v30))); // 13234
        if (ex) v17 = 0x3f800000u; // 13238
        ex = ex && (0x1u == v35); // 1323c
        if (ex) v17 = asuint(fsub(asfloat(v33), asfloat(v30))); // 13240
        if (ex) v19 = asuint(fsub(asfloat(v30), asfloat(v17))); // 13244
        if (ex) v17 = asuint(vmax(abs(asfloat(v17)), asfloat(v19))); // 13248
        if (ex) v19 = 0x0u; // 13250
        ex = m0; // 13254
        if (ex) v33 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v23))); // 13260
        if (ex) v34 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v4))); // 13268
        if (ex) v35 = 0x20u & v27; // 13270
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v30))); // 13274
        { uint2 w = cbv_at(e_0_880, 536u); s0 = view_dword(w, 0u); } // 13280
        s1 = 0xc00000u; // 13288
        s2 = 0x14000000u; // 13290
        s3 = 0x0u; // 13294
        s0 = s0 << (0x5u & 31u); scc = s0 != 0u; // 1329c
        heap61 = s0; // the heap view at that byte offset // 132a0
        s0 = 0x1b6u; // 132a8
        m6 = ex; // 132ac
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v33), asfloat(v34)), 0.0f); v33 = asuint(t.x); } // 132b4
        vcc = ex && (0.0f > asfloat(v33)); // 132c4
        if (ex) v34 = 0x7fffffffu & v33; // 132c8
        if (ex) v33 = vcc ? v14 : v21; // 132d0
        ex = ex && (0x0u == v35); // 132d4
        j_13f0c = j_13f0c || (!ex); live = !(!ex); // 132d8
    }
    if (live) {
        m36 = ex; // 132dc
        ex = ex && (0xffffffffu == v19); // 132e0
        j_13340 = j_13340 || (!ex); live = !(!ex); // 132e4
    }
    if (live) {
        if (ex) v25 = vcc ? v18 : v5; // 132f0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 132f8
        m2 = ex; // 13300
        if (ex) v24 = asuint(fadd(asfloat(s23), 1.0f)); // 13308
        if (ex) v35 = asuint(fsub(asfloat(v24), asfloat(v34))); // 13310
        if (ex) v36 = asuint(fsub(asfloat(v24), asfloat(v32))); // 13314
        if (ex) v24 = 0x3f800000u; // 13318
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v35))); // 1331c
        ex = ex && (asfloat(v36) < asfloat(v25)); // 13320
        m0 = ex && (asfloat(v34) < asfloat(v32)); // 13324
        if (ex) v24 = m0 ? asuint(0.0f) : asuint(-1.0f); // 1332c
        if (ex) v24 = asuint(fmad(asfloat(v24), asfloat(v33), 1.0f)); // 13334
        ex = m2; // 1333c
    }
    live = live || j_13340; j_13340 = false; // 13340
    if (live) {
        ex = m36 && !ex; scc = ex; // 13340
        if (ex) v32 = asuint(fmad(asfloat(v17), asfloat(v26), asfloat(v32))); // 13344
        if (ex) v24 = asuint(mul_legacy(asfloat(v17), asfloat(v26))); // 13348
        if (ex) v25 = asuint(fsub(asfloat(v32), asfloat(v34))); // 1334c
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v33))); // 13350
        m0 = ex && (abs(asfloat(v25)) < asfloat(v24)); // 13354
        if (ex) v24 = m0 ? v32 : 0x3f800000u; // 1335c
        ex = m36; // 13364
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v31))); // 13368
        if (ex) v25 = asuint(fadd(asfloat(v4), asfloat(v28))); // 1336c
        if (ex) v32 = asuint(mul_legacy(asfloat(v28), asfloat(v15))); // 13370
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v15))); // 13374
        s0 = 0x1b6u; // 13378
        s1 = 0xc00000u; // 1337c
        s2 = 0x14000000u; // 13384
        if (ex) v28 = asuint(fmad(asfloat(v32), asfloat(v6), asfloat(v25))); // 13388
        if (ex) v4 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v23))); // 13390
        s3 = 0x0u; // 13398
        if (ex) v33 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 1339c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v28)), 0.0f); v34 = asuint(t.x); } // 133a0
        if (ex) v28 = asuint(fadd(asfloat(v30), asfloat(v29))); // 133ac
        if (ex) v4 = asuint(mul_legacy(asfloat(v26), asfloat(v15))); // 133b0
        m2 = ex; // 133b4
        if (ex) v30 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v28))); // 133b8
        m0 = ex && (0.0f > asfloat(v34)); // 133c4
        if (ex) v29 = 0x7fffffffu & v34; // 133cc
        if (ex) v26 = m0 ? v14 : v21; // 133d4
        ex = ex && (0xffffffffu == v19); // 133dc
        j_13440 = j_13440 || (!ex); live = !(!ex); // 133e0
    }
    if (live) {
        if (ex) v35 = m0 ? v18 : v5; // 133ec
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 133f8
        m8 = ex; // 13404
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 13408
        if (ex) v36 = asuint(fsub(asfloat(v34), asfloat(v29))); // 13410
        if (ex) v37 = asuint(fsub(asfloat(v34), asfloat(v30))); // 13414
        if (ex) v34 = 0x3f800000u; // 13418
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 1341c
        ex = ex && (asfloat(v37) < asfloat(v35)); // 13420
        m0 = ex && (asfloat(v29) < asfloat(v30)); // 13424
        if (ex) v29 = m0 ? asuint(0.0f) : asuint(-1.0f); // 1342c
        if (ex) v34 = asuint(fmad(asfloat(v29), asfloat(v26), 1.0f)); // 13434
        ex = m8; // 1343c
    }
    live = live || j_13440; j_13440 = false; // 13440
    if (live) {
        ex = m2 && !ex; scc = ex; // 13440
        if (ex) v30 = asuint(fmad(asfloat(v17), asfloat(v4), asfloat(v30))); // 13444
        if (ex) v34 = asuint(mul_legacy(asfloat(v17), asfloat(v4))); // 13448
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 1344c
        if (ex) v29 = asuint(fsub(asfloat(v30), asfloat(v29))); // 13450
        m0 = ex && (abs(asfloat(v29)) < asfloat(v34)); // 13454
        if (ex) v34 = m0 ? v26 : 0x3f800000u; // 1345c
        ex = m2; // 13464
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v31))); // 13468
        if (ex) v26 = asuint(fadd(asfloat(v25), asfloat(v32))); // 1346c
        if (ex) v29 = asuint(mul_legacy(asfloat(v31), asfloat(v15))); // 13470
        if (ex) v30 = asuint(mul_legacy(asfloat(v32), asfloat(v15))); // 13474
        s0 = 0x1b6u; // 13478
        s1 = 0xc00000u; // 1347c
        s2 = 0x14000000u; // 13484
        if (ex) v25 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v23))); // 13488
        if (ex) v31 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v26))); // 13490
        s3 = 0x0u; // 13498
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v33))); // 1349c
        if (ex) v32 = asuint(mul_legacy(asfloat(v4), asfloat(v15))); // 134a0
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v25), asfloat(v31)), 0.0f); v35 = asuint(t.x); } // 134a4
        if (ex) v31 = asuint(mul_legacy(asfloat(v33), asfloat(v15))); // 134b0
        if (ex) v25 = asuint(mul_legacy(asfloat(v34), asfloat(v24))); // 134b4
        m2 = ex; // 134b8
        if (ex) v24 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v28))); // 134bc
        m0 = ex && (0.0f > asfloat(v35)); // 134c8
        if (ex) v33 = 0x7fffffffu & v35; // 134d0
        if (ex) v4 = m0 ? v14 : v21; // 134d8
        ex = ex && (0xffffffffu == v19); // 134e0
        j_13544 = j_13544 || (!ex); live = !(!ex); // 134e4
    }
    if (live) {
        if (ex) v35 = m0 ? v18 : v5; // 134f0
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 134fc
        m8 = ex; // 13508
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 1350c
        if (ex) v36 = asuint(fsub(asfloat(v34), asfloat(v33))); // 13514
        if (ex) v34 = asuint(fsub(asfloat(v34), asfloat(v24))); // 13518
        if (ex) v36 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 1351c
        if (ex) v35 = 0x3f800000u; // 13520
        ex = ex && (asfloat(v34) < asfloat(v36)); // 13524
        m0 = ex && (asfloat(v33) < asfloat(v24)); // 13528
        if (ex) v24 = m0 ? asuint(0.0f) : asuint(-1.0f); // 13530
        if (ex) v35 = asuint(fmad(asfloat(v24), asfloat(v4), 1.0f)); // 13538
        ex = m8; // 13540
    }
    live = live || j_13544; j_13544 = false; // 13544
    if (live) {
        ex = m2 && !ex; scc = ex; // 13544
        if (ex) v24 = asuint(fmad(asfloat(v17), asfloat(v32), asfloat(v24))); // 13548
        if (ex) v34 = asuint(mul_legacy(asfloat(v17), asfloat(v32))); // 1354c
        if (ex) v4 = asuint(fsub(1.0f, asfloat(v4))); // 13550
        if (ex) v24 = asuint(fsub(asfloat(v24), asfloat(v33))); // 13554
        m0 = ex && (abs(asfloat(v24)) < asfloat(v34)); // 13558
        if (ex) v35 = m0 ? v4 : 0x3f800000u; // 13560
        ex = m2; // 13568
        if (ex) v33 = asuint(fadd(asfloat(v23), asfloat(v29))); // 1356c
        if (ex) v34 = asuint(fadd(asfloat(v26), asfloat(v30))); // 13570
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 13574
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v15))); // 13578
        s0 = 0x1b6u; // 1357c
        s1 = 0xc00000u; // 13580
        s2 = 0x14000000u; // 13588
        if (ex) v4 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v33))); // 1358c
        if (ex) v23 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v34))); // 13594
        s3 = 0x0u; // 1359c
        if (ex) v24 = asuint(mul_legacy(asfloat(v31), asfloat(v15))); // 135a0
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v23)), 0.0f); v26 = asuint(t.x); } // 135a4
        if (ex) v23 = asuint(fadd(asfloat(v28), asfloat(v31))); // 135b0
        if (ex) v4 = asuint(mul_legacy(asfloat(v25), asfloat(v35))); // 135b4
        if (ex) v25 = asuint(mul_legacy(asfloat(v32), asfloat(v15))); // 135b8
        m2 = ex; // 135bc
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 135c0
        m0 = ex && (0.0f > asfloat(v26)); // 135cc
        if (ex) v28 = 0x7fffffffu & v26; // 135d4
        if (ex) v26 = m0 ? v14 : v21; // 135dc
        ex = ex && (0xffffffffu == v19); // 135e4
        j_13648 = j_13648 || (!ex); live = !(!ex); // 135e8
    }
    if (live) {
        if (ex) v35 = m0 ? v18 : v5; // 135f4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13600
        m8 = ex; // 1360c
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 13610
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v28))); // 13618
        if (ex) v37 = asuint(fsub(asfloat(v31), asfloat(v32))); // 1361c
        if (ex) v31 = 0x3f800000u; // 13620
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 13624
        ex = ex && (asfloat(v37) < asfloat(v35)); // 13628
        m0 = ex && (asfloat(v28) < asfloat(v32)); // 1362c
        if (ex) v28 = m0 ? asuint(0.0f) : asuint(-1.0f); // 13634
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v26), 1.0f)); // 1363c
        ex = m8; // 13644
    }
    live = live || j_13648; j_13648 = false; // 13648
    if (live) {
        ex = m2 && !ex; scc = ex; // 13648
        if (ex) v32 = asuint(fmad(asfloat(v17), asfloat(v25), asfloat(v32))); // 1364c
        if (ex) v31 = asuint(mul_legacy(asfloat(v17), asfloat(v25))); // 13650
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 13654
        if (ex) v28 = asuint(fsub(asfloat(v32), asfloat(v28))); // 13658
        m0 = ex && (abs(asfloat(v28)) < asfloat(v31)); // 1365c
        if (ex) v31 = m0 ? v26 : 0x3f800000u; // 13664
        ex = m2; // 1366c
        if (ex) v26 = asuint(fadd(asfloat(v33), asfloat(v29))); // 13670
        if (ex) v28 = asuint(fadd(asfloat(v34), asfloat(v30))); // 13674
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 13678
        if (ex) v30 = asuint(mul_legacy(asfloat(v30), asfloat(v15))); // 1367c
        s0 = 0x1b6u; // 13680
        s1 = 0xc00000u; // 13684
        s2 = 0x14000000u; // 1368c
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v26))); // 13690
        if (ex) v33 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v28))); // 13698
        s3 = 0x0u; // 136a0
        if (ex) v27 = 0x10u & v27; // 136a4
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 136a8
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v15))); // 136ac
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v32), asfloat(v33)), 0.0f); v33 = asuint(t.x); } // 136b0
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v31))); // 136bc
        m0 = ex && (0x0u == v27); // 136c0
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v15))); // 136c8
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 136cc
        m36 = ex; // 136d4
        m2 = ex && (0.0f > asfloat(v33)); // 136dc
        if (ex) v33 = 0x7fffffffu & v33; // 136e4
        m8 = m0 || m2; scc = m8; // 136ec
        if (ex) v27 = m8 ? 0x3f800000u : 0x0u; // 136f0
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v21))); // 136f8
        if (ex) v27 = m2 ? v14 : v27; // 136fc
        ex = ex && (0xffffffffu == v19); // 13704
        j_13768 = j_13768 || (!ex); live = !(!ex); // 13708
    }
    if (live) {
        if (ex) v34 = m2 ? v18 : v5; // 13714
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13720
        m8 = ex; // 1372c
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 13730
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 13738
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 1373c
        if (ex) v31 = 0x3f800000u; // 13740
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 13744
        ex = ex && (asfloat(v36) < asfloat(v34)); // 13748
        m2 = ex && (asfloat(v33) < asfloat(v32)); // 1374c
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 13754
        if (ex) v31 = asuint(fmad(asfloat(v27), asfloat(v31), 1.0f)); // 1375c
        ex = m8; // 13764
    }
    live = live || j_13768; j_13768 = false; // 13768
    if (live) {
        ex = m36 && !ex; scc = ex; // 13768
        if (ex) v32 = asuint(fmad(asfloat(v17), asfloat(v25), asfloat(v32))); // 1376c
        if (ex) v31 = asuint(mul_legacy(asfloat(v17), asfloat(v25))); // 13770
        if (ex) v27 = asuint(fsub(1.0f, asfloat(v27))); // 13774
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 13778
        m2 = ex && (abs(asfloat(v32)) < asfloat(v31)); // 1377c
        if (ex) v31 = m2 ? v27 : 0x3f800000u; // 13784
        ex = m36; // 1378c
        if (ex) v27 = asuint(fadd(asfloat(v28), asfloat(v30))); // 13790
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v29))); // 13794
        if (ex) v28 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 13798
        if (ex) v29 = asuint(mul_legacy(asfloat(v30), asfloat(v15))); // 1379c
        s8 = 0x1b6u; // 137a0
        s9 = 0xc00000u; // 137a4
        s10 = 0x14000000u; // 137ac
        if (ex) v30 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 137b0
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 137b8
        s11 = 0x0u; // 137c0
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 137c4
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v15))); // 137c8
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v31))); // 137cc
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v32)), 0.0f); v30 = asuint(t.x); } // 137d0
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v15))); // 137dc
        m36 = ex; // 137e0
        if (ex) v31 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 137e4
        m2 = ex && (0.0f > asfloat(v30)); // 137f0
        if (ex) v33 = 0x7fffffffu & v30; // 137f8
        m8 = m0 || m2; scc = m8; // 13800
        if (ex) v32 = m8 ? 0x3f800000u : 0x0u; // 13804
        if (ex) v32 = asuint(mul_legacy(asfloat(v32), asfloat(v21))); // 1380c
        if (ex) v32 = m2 ? v14 : v32; // 13810
        ex = ex && (0xffffffffu == v19); // 13818
        j_1387c = j_1387c || (!ex); live = !(!ex); // 1381c
    }
    if (live) {
        if (ex) v34 = m2 ? v18 : v5; // 13828
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13834
        m8 = ex; // 13840
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 13844
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v33))); // 1384c
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v31))); // 13850
        if (ex) v30 = 0x3f800000u; // 13854
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 13858
        ex = ex && (asfloat(v36) < asfloat(v34)); // 1385c
        m2 = ex && (asfloat(v33) < asfloat(v31)); // 13860
        if (ex) v30 = m2 ? asuint(0.0f) : asuint(-1.0f); // 13868
        if (ex) v30 = asuint(fmad(asfloat(v32), asfloat(v30), 1.0f)); // 13870
        ex = m8; // 13878
    }
    live = live || j_1387c; j_1387c = false; // 1387c
    if (live) {
        ex = m36 && !ex; scc = ex; // 1387c
        if (ex) v31 = asuint(fmad(asfloat(v17), asfloat(v25), asfloat(v31))); // 13880
        if (ex) v30 = asuint(mul_legacy(asfloat(v17), asfloat(v25))); // 13884
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v32))); // 13888
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v33))); // 1388c
        m2 = ex && (abs(asfloat(v31)) < asfloat(v30)); // 13890
        if (ex) v30 = m2 ? v32 : 0x3f800000u; // 13898
        ex = m36; // 138a0
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 138a4
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 138a8
        if (ex) v28 = asuint(mul_legacy(asfloat(v28), asfloat(v15))); // 138ac
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 138b0
        s8 = 0x1b6u; // 138b4
        s9 = 0xc00000u; // 138b8
        s10 = 0x14000000u; // 138c0
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 138c4
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 138cc
        s11 = 0x0u; // 138d4
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 138d8
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v15))); // 138dc
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v30))); // 138e0
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 138e4
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v15))); // 138f0
        m36 = ex; // 138f4
        m2 = ex && (0.0f > asfloat(v31)); // 138fc
        if (ex) v33 = 0x7fffffffu & v31; // 13904
        m8 = m0 || m2; scc = m8; // 1390c
        if (ex) v32 = m8 ? 0x3f800000u : 0x0u; // 13910
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v21))); // 13918
        if (ex) v32 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 1391c
        if (ex) v31 = m2 ? v14 : v34; // 13924
        ex = ex && (0xffffffffu == v19); // 1392c
        j_13990 = j_13990 || (!ex); live = !(!ex); // 13930
    }
    if (live) {
        if (ex) v34 = m2 ? v18 : v5; // 1393c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13948
        m8 = ex; // 13954
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 13958
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v33))); // 13960
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v32))); // 13964
        if (ex) v30 = 0x3f800000u; // 13968
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 1396c
        ex = ex && (asfloat(v36) < asfloat(v34)); // 13970
        m2 = ex && (asfloat(v33) < asfloat(v32)); // 13974
        if (ex) v30 = m2 ? asuint(0.0f) : asuint(-1.0f); // 1397c
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 13984
        ex = m8; // 1398c
    }
    live = live || j_13990; j_13990 = false; // 13990
    if (live) {
        ex = m36 && !ex; scc = ex; // 13990
        if (ex) v32 = asuint(fmad(asfloat(v17), asfloat(v25), asfloat(v32))); // 13994
        if (ex) v30 = asuint(mul_legacy(asfloat(v17), asfloat(v25))); // 13998
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 1399c
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 139a0
        m2 = ex && (abs(asfloat(v32)) < asfloat(v30)); // 139a4
        if (ex) v30 = m2 ? v31 : 0x3f800000u; // 139ac
        ex = m36; // 139b4
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 139b8
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 139bc
        if (ex) v28 = asuint(mul_legacy(asfloat(v28), asfloat(v15))); // 139c0
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 139c4
        s8 = 0x1b6u; // 139c8
        s9 = 0xc00000u; // 139cc
        s10 = 0x14000000u; // 139d4
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 139d8
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 139e0
        s11 = 0x0u; // 139e8
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 139ec
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v15))); // 139f0
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v30))); // 139f4
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 139f8
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v15))); // 13a04
        m36 = ex; // 13a08
        if (ex) v33 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 13a0c
        m2 = ex && (0.0f > asfloat(v31)); // 13a18
        m8 = m0 || m2; scc = m8; // 13a20
        if (ex) v32 = m8 ? 0x3f800000u : 0x0u; // 13a24
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v21))); // 13a2c
        if (ex) v32 = 0x7fffffffu & v31; // 13a30
        if (ex) v31 = m2 ? v14 : v34; // 13a38
        ex = ex && (0xffffffffu == v19); // 13a40
        j_13aa4 = j_13aa4 || (!ex); live = !(!ex); // 13a44
    }
    if (live) {
        if (ex) v34 = m2 ? v18 : v5; // 13a50
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13a5c
        m8 = ex; // 13a68
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 13a6c
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v32))); // 13a74
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v33))); // 13a78
        if (ex) v30 = 0x3f800000u; // 13a7c
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 13a80
        ex = ex && (asfloat(v36) < asfloat(v34)); // 13a84
        m2 = ex && (asfloat(v32) < asfloat(v33)); // 13a88
        if (ex) v30 = m2 ? asuint(0.0f) : asuint(-1.0f); // 13a90
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 13a98
        ex = m8; // 13aa0
    }
    live = live || j_13aa4; j_13aa4 = false; // 13aa4
    if (live) {
        ex = m36 && !ex; scc = ex; // 13aa4
        if (ex) v33 = asuint(fmad(asfloat(v17), asfloat(v25), asfloat(v33))); // 13aa8
        if (ex) v30 = asuint(mul_legacy(asfloat(v17), asfloat(v25))); // 13aac
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 13ab0
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v32))); // 13ab4
        m2 = ex && (abs(asfloat(v32)) < asfloat(v30)); // 13ab8
        if (ex) v30 = m2 ? v31 : 0x3f800000u; // 13ac0
        ex = m36; // 13ac8
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 13acc
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 13ad0
        if (ex) v28 = asuint(mul_legacy(asfloat(v28), asfloat(v15))); // 13ad4
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 13ad8
        s8 = 0x1b6u; // 13adc
        s9 = 0xc00000u; // 13ae0
        s10 = 0x14000000u; // 13ae8
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v26))); // 13aec
        if (ex) v32 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 13af4
        s11 = 0x0u; // 13afc
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v24))); // 13b00
        if (ex) v24 = asuint(mul_legacy(asfloat(v24), asfloat(v15))); // 13b04
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v30))); // 13b08
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v32 = asuint(t.x); } // 13b0c
        if (ex) v25 = asuint(mul_legacy(asfloat(v25), asfloat(v15))); // 13b18
        m36 = ex; // 13b1c
        m2 = ex && (0.0f > asfloat(v32)); // 13b24
        if (ex) v33 = 0x7fffffffu & v32; // 13b2c
        m8 = m0 || m2; scc = m8; // 13b34
        if (ex) v31 = m8 ? 0x3f800000u : 0x0u; // 13b38
        if (ex) v34 = asuint(mul_legacy(asfloat(v31), asfloat(v21))); // 13b40
        if (ex) v31 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v23))); // 13b44
        if (ex) v30 = m2 ? v14 : v34; // 13b4c
        ex = ex && (0xffffffffu == v19); // 13b54
        j_13bb8 = j_13bb8 || (!ex); live = !(!ex); // 13b58
    }
    if (live) {
        if (ex) v34 = m2 ? v18 : v5; // 13b64
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13b70
        m8 = ex; // 13b7c
        if (ex) v32 = asuint(fadd(asfloat(s23), 1.0f)); // 13b80
        if (ex) v35 = asuint(fsub(asfloat(v32), asfloat(v33))); // 13b88
        if (ex) v36 = asuint(fsub(asfloat(v32), asfloat(v31))); // 13b8c
        if (ex) v32 = 0x3f800000u; // 13b90
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 13b94
        ex = ex && (asfloat(v36) < asfloat(v34)); // 13b98
        m2 = ex && (asfloat(v33) < asfloat(v31)); // 13b9c
        if (ex) v31 = m2 ? asuint(0.0f) : asuint(-1.0f); // 13ba4
        if (ex) v32 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 13bac
        ex = m8; // 13bb4
    }
    live = live || j_13bb8; j_13bb8 = false; // 13bb8
    if (live) {
        ex = m36 && !ex; scc = ex; // 13bb8
        if (ex) v31 = asuint(fmad(asfloat(v17), asfloat(v25), asfloat(v31))); // 13bbc
        if (ex) v32 = asuint(mul_legacy(asfloat(v17), asfloat(v25))); // 13bc0
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 13bc4
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v33))); // 13bc8
        m2 = ex && (abs(asfloat(v31)) < asfloat(v32)); // 13bcc
        if (ex) v32 = m2 ? v30 : 0x3f800000u; // 13bd4
        ex = m36; // 13bdc
        if (ex) v27 = asuint(fadd(asfloat(v27), asfloat(v29))); // 13be0
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 13be4
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v28))); // 13be8
        if (ex) v30 = asuint(mul_legacy(asfloat(v28), asfloat(v15))); // 13bec
        s8 = 0x1b6u; // 13bf0
        s9 = 0xc00000u; // 13bf4
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v27))); // 13bfc
        s10 = 0x14000000u; // 13c04
        if (ex) v28 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v26))); // 13c08
        s11 = 0x0u; // 13c10
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v32))); // 13c14
        if (ex) v32 = asuint(mul_legacy(asfloat(v25), asfloat(v15))); // 13c18
        m36 = ex; // 13c1c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v28), asfloat(v31)), 0.0f); v33 = asuint(t.x); } // 13c20
        if (ex) v28 = asuint(fadd(asfloat(v23), asfloat(v24))); // 13c2c
        if (ex) v31 = asuint(mul_legacy(asfloat(v24), asfloat(v15))); // 13c30
        if (ex) v24 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v28))); // 13c34
        m2 = ex && (0.0f > asfloat(v33)); // 13c40
        if (ex) v25 = 0x7fffffffu & v33; // 13c48
        m8 = m0 || m2; scc = m8; // 13c50
        if (ex) v34 = m8 ? 0x3f800000u : 0x0u; // 13c54
        if (ex) v23 = asuint(mul_legacy(asfloat(v34), asfloat(v21))); // 13c5c
        if (ex) v23 = m2 ? v14 : v23; // 13c60
        ex = ex && (0xffffffffu == v19); // 13c68
        j_13ccc = j_13ccc || (!ex); live = !(!ex); // 13c6c
    }
    if (live) {
        if (ex) v34 = m2 ? v18 : v5; // 13c78
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13c84
        m8 = ex; // 13c90
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 13c94
        if (ex) v35 = asuint(fsub(asfloat(v33), asfloat(v25))); // 13c9c
        if (ex) v36 = asuint(fsub(asfloat(v33), asfloat(v24))); // 13ca0
        if (ex) v33 = 0x3f800000u; // 13ca4
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 13ca8
        ex = ex && (asfloat(v36) < asfloat(v34)); // 13cac
        m2 = ex && (asfloat(v25) < asfloat(v24)); // 13cb0
        if (ex) v24 = m2 ? asuint(0.0f) : asuint(-1.0f); // 13cb8
        if (ex) v33 = asuint(fmad(asfloat(v23), asfloat(v24), 1.0f)); // 13cc0
        ex = m8; // 13cc8
    }
    live = live || j_13ccc; j_13ccc = false; // 13ccc
    if (live) {
        ex = m36 && !ex; scc = ex; // 13ccc
        if (ex) v24 = asuint(fmad(asfloat(v17), asfloat(v32), asfloat(v24))); // 13cd0
        if (ex) v33 = asuint(mul_legacy(asfloat(v17), asfloat(v32))); // 13cd4
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 13cd8
        if (ex) v24 = asuint(fsub(asfloat(v24), asfloat(v25))); // 13cdc
        m2 = ex && (abs(asfloat(v24)) < asfloat(v33)); // 13ce0
        if (ex) v33 = m2 ? v23 : 0x3f800000u; // 13ce8
        ex = m36; // 13cf0
        if (ex) v24 = asuint(fadd(asfloat(v26), asfloat(v30))); // 13cf4
        if (ex) v23 = asuint(fadd(asfloat(v27), asfloat(v29))); // 13cf8
        if (ex) v25 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 13cfc
        if (ex) v26 = asuint(mul_legacy(asfloat(v30), asfloat(v15))); // 13d00
        s8 = 0x1b6u; // 13d04
        s9 = 0xc00000u; // 13d08
        s10 = 0x14000000u; // 13d10
        if (ex) v29 = asuint(fmad(asfloat(v25), asfloat(v6), asfloat(v23))); // 13d14
        if (ex) v27 = asuint(fmad(asfloat(v26), asfloat(v6), asfloat(v24))); // 13d1c
        s11 = 0x0u; // 13d24
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v31))); // 13d28
        m36 = ex; // 13d2c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v27), asfloat(v29)), 0.0f); v34 = asuint(t.x); } // 13d30
        if (ex) v29 = asuint(mul_legacy(asfloat(v31), asfloat(v15))); // 13d3c
        if (ex) v30 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v28))); // 13d40
        m2 = ex && (0.0f > asfloat(v34)); // 13d4c
        m8 = m0 || m2; scc = m8; // 13d54
        if (ex) v27 = m8 ? 0x3f800000u : 0x0u; // 13d58
        if (ex) v31 = asuint(mul_legacy(asfloat(v27), asfloat(v21))); // 13d60
        if (ex) v27 = asuint(mul_legacy(asfloat(v4), asfloat(v33))); // 13d64
        if (ex) v4 = asuint(mul_legacy(asfloat(v32), asfloat(v15))); // 13d68
        if (ex) v32 = 0x7fffffffu & v34; // 13d6c
        if (ex) v31 = m2 ? v14 : v31; // 13d74
        ex = ex && (0xffffffffu == v19); // 13d7c
        j_13de0 = j_13de0 || (!ex); live = !(!ex); // 13d80
    }
    if (live) {
        if (ex) v34 = m2 ? v18 : v5; // 13d8c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13d98
        m8 = ex; // 13da4
        if (ex) v33 = asuint(fadd(asfloat(s23), 1.0f)); // 13da8
        if (ex) v35 = asuint(fsub(asfloat(v33), asfloat(v32))); // 13db0
        if (ex) v36 = asuint(fsub(asfloat(v33), asfloat(v30))); // 13db4
        if (ex) v33 = 0x3f800000u; // 13db8
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 13dbc
        ex = ex && (asfloat(v36) < asfloat(v34)); // 13dc0
        m2 = ex && (asfloat(v32) < asfloat(v30)); // 13dc4
        if (ex) v30 = m2 ? asuint(0.0f) : asuint(-1.0f); // 13dcc
        if (ex) v33 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 13dd4
        ex = m8; // 13ddc
    }
    live = live || j_13de0; j_13de0 = false; // 13de0
    if (live) {
        ex = m36 && !ex; scc = ex; // 13de0
        if (ex) v30 = asuint(fmad(asfloat(v17), asfloat(v4), asfloat(v30))); // 13de4
        if (ex) v33 = asuint(mul_legacy(asfloat(v17), asfloat(v4))); // 13de8
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 13dec
        if (ex) v30 = asuint(fsub(asfloat(v30), asfloat(v32))); // 13df0
        m2 = ex && (abs(asfloat(v30)) < asfloat(v33)); // 13df4
        if (ex) v33 = m2 ? v31 : 0x3f800000u; // 13dfc
        ex = m36; // 13e04
        if (ex) v6 = asuint(mul_legacy(asfloat(v15), asfloat(v6))); // 13e08
        s8 = 0x1b6u; // 13e0c
        s9 = 0xc00000u; // 13e10
        s10 = 0x14000000u; // 13e18
        s11 = 0x0u; // 13e1c
        if (ex) v26 = asuint(fmad(asfloat(v6), asfloat(v26), asfloat(v26))); // 13e20
        if (ex) v25 = asuint(fmad(asfloat(v6), asfloat(v25), asfloat(v25))); // 13e24
        if (ex) v29 = asuint(fmad(asfloat(v6), asfloat(v29), asfloat(v29))); // 13e28
        if (ex) v27 = asuint(mul_legacy(asfloat(v27), asfloat(v33))); // 13e2c
        m36 = ex; // 13e30
        if (ex) v24 = asuint(fadd(asfloat(v26), asfloat(v24))); // 13e34
        if (ex) v23 = asuint(fadd(asfloat(v25), asfloat(v23))); // 13e38
        if (ex) v6 = asuint(fadd(asfloat(v29), asfloat(v28))); // 13e3c
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v24), asfloat(v23)), 0.0f); v23 = asuint(t.x); } // 13e40
        m2 = ex && (0.0f > asfloat(v23)); // 13e50
        if (ex) v23 = 0x7fffffffu & v23; // 13e58
        m0 = m0 || m2; scc = m0; // 13e60
        if (ex) v24 = m0 ? 0x3f800000u : 0x0u; // 13e64
        if (ex) v21 = asuint(mul_legacy(asfloat(v24), asfloat(v21))); // 13e6c
        if (ex) v14 = m2 ? v14 : v21; // 13e70
        ex = ex && (0xffffffffu == v19); // 13e78
        j_13edc = j_13edc || (!ex); live = !(!ex); // 13e7c
    }
    if (live) {
        if (ex) v5 = m2 ? v18 : v5; // 13e88
        m2 = ex; // 13e90
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13e98
        if (ex) v4 = asuint(fadd(asfloat(s23), 1.0f)); // 13ea4
        if (ex) v18 = asuint(fsub(asfloat(v4), asfloat(v23))); // 13eac
        if (ex) v19 = asuint(fsub(asfloat(v4), asfloat(v6))); // 13eb0
        if (ex) v4 = 0x3f800000u; // 13eb4
        if (ex) v5 = asuint(mul_legacy(asfloat(v5), asfloat(v18))); // 13eb8
        ex = ex && (asfloat(v19) < asfloat(v5)); // 13ebc
        m0 = ex && (asfloat(v23) < asfloat(v6)); // 13ec0
        if (ex) v4 = m0 ? asuint(0.0f) : asuint(-1.0f); // 13ec8
        if (ex) v4 = asuint(fmad(asfloat(v14), asfloat(v4), 1.0f)); // 13ed0
        ex = m2; // 13ed8
    }
    live = live || j_13edc; j_13edc = false; // 13edc
    if (live) {
        ex = m36 && !ex; scc = ex; // 13edc
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v15))); // 13ee0
        if (ex) v6 = asuint(fmad(asfloat(v17), asfloat(v4), asfloat(v6))); // 13ee4
        if (ex) v4 = asuint(mul_legacy(asfloat(v17), asfloat(v4))); // 13ee8
        if (ex) v5 = asuint(fsub(asfloat(v6), asfloat(v23))); // 13eec
        if (ex) v6 = asuint(fsub(1.0f, asfloat(v14))); // 13ef0
        m0 = ex && (abs(asfloat(v5)) < asfloat(v4)); // 13ef4
        if (ex) v4 = m0 ? v6 : 0x3f800000u; // 13efc
        ex = m36; // 13f04
        if (ex) v4 = asuint(mul_legacy(asfloat(v27), asfloat(v4))); // 13f08
    }
    live = live || j_13f0c; j_13f0c = false; // 13f0c
    if (live) {
        ex = m6 && !ex; scc = ex; // 13f0c
        j_14a7c = j_14a7c || (!ex); live = !(!ex); // 13f10
    }
    if (live) {
        m36 = ex; // 13f14
        ex = ex && (0xffffffffu == v19); // 13f18
        j_13f74 = j_13f74 || (!ex); live = !(!ex); // 13f1c
    }
    if (live) {
        if (ex) v35 = vcc ? v18 : v5; // 13f28
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 13f30
        m0 = ex; // 13f38
        if (ex) v27 = asuint(fadd(asfloat(s23), 1.0f)); // 13f40
        if (ex) v36 = asuint(fsub(asfloat(v27), asfloat(v34))); // 13f48
        if (ex) v37 = asuint(fsub(asfloat(v27), asfloat(v32))); // 13f4c
        if (ex) v27 = 0x3f800000u; // 13f50
        if (ex) v35 = asuint(mul_legacy(asfloat(v35), asfloat(v36))); // 13f54
        ex = ex && (asfloat(v37) < asfloat(v35)); // 13f58
        vcc = ex && (asfloat(v34) < asfloat(v32)); // 13f5c
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 13f60
        if (ex) v27 = asuint(fmad(asfloat(v27), asfloat(v33), 1.0f)); // 13f68
        ex = m0; // 13f70
    }
    live = live || j_13f74; j_13f74 = false; // 13f74
    if (live) {
        ex = m36 && !ex; scc = ex; // 13f74
        if (ex) v32 = asuint(fmad(asfloat(v17), asfloat(v26), asfloat(v32))); // 13f78
        if (ex) v27 = asuint(mul_legacy(asfloat(v17), asfloat(v26))); // 13f7c
        if (ex) v33 = asuint(fsub(1.0f, asfloat(v33))); // 13f80
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v34))); // 13f84
        vcc = ex && (abs(asfloat(v32)) < asfloat(v27)); // 13f88
        if (ex) v27 = vcc ? v33 : 0x3f800000u; // 13f90
        ex = m36; // 13f94
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v31))); // 13f98
        if (ex) v32 = asuint(fadd(asfloat(v4), asfloat(v28))); // 13f9c
        if (ex) v33 = asuint(mul_legacy(asfloat(v28), asfloat(v15))); // 13fa0
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v15))); // 13fa4
        s0 = 0x1b6u; // 13fa8
        s1 = 0xc00000u; // 13fac
        s2 = 0x14000000u; // 13fb4
        if (ex) v28 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v32))); // 13fb8
        if (ex) v4 = asuint(fmad(asfloat(v31), asfloat(v6), asfloat(v23))); // 13fc0
        s3 = 0x0u; // 13fc8
        m36 = ex; // 13fcc
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v28)), 0.0f); v34 = asuint(t.x); } // 13fd0
        if (ex) v28 = asuint(fadd(asfloat(v30), asfloat(v29))); // 13fdc
        if (ex) v29 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 13fe0
        if (ex) v4 = asuint(mul_legacy(asfloat(v26), asfloat(v15))); // 13fe4
        if (ex) v35 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v28))); // 13fe8
        vcc = ex && (0.0f > asfloat(v34)); // 13ff4
        if (ex) v30 = 0x7fffffffu & v34; // 13ff8
        if (ex) v26 = vcc ? v14 : v21; // 14000
        ex = ex && (0xffffffffu == v19); // 14004
        j_14060 = j_14060 || (!ex); live = !(!ex); // 14008
    }
    if (live) {
        if (ex) v36 = vcc ? v18 : v5; // 14014
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 1401c
        m0 = ex; // 14024
        if (ex) v34 = asuint(fadd(asfloat(s23), 1.0f)); // 1402c
        if (ex) v37 = asuint(fsub(asfloat(v34), asfloat(v30))); // 14034
        if (ex) v38 = asuint(fsub(asfloat(v34), asfloat(v35))); // 14038
        if (ex) v34 = 0x3f800000u; // 1403c
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v37))); // 14040
        ex = ex && (asfloat(v38) < asfloat(v36)); // 14044
        vcc = ex && (asfloat(v30) < asfloat(v35)); // 14048
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 1404c
        if (ex) v34 = asuint(fmad(asfloat(v30), asfloat(v26), 1.0f)); // 14054
        ex = m0; // 1405c
    }
    live = live || j_14060; j_14060 = false; // 14060
    if (live) {
        ex = m36 && !ex; scc = ex; // 14060
        if (ex) v35 = asuint(fmad(asfloat(v17), asfloat(v4), asfloat(v35))); // 14064
        if (ex) v34 = asuint(mul_legacy(asfloat(v17), asfloat(v4))); // 14068
        if (ex) v26 = asuint(fsub(1.0f, asfloat(v26))); // 1406c
        if (ex) v30 = asuint(fsub(asfloat(v35), asfloat(v30))); // 14070
        vcc = ex && (abs(asfloat(v30)) < asfloat(v34)); // 14074
        if (ex) v34 = vcc ? v26 : 0x3f800000u; // 1407c
        ex = m36; // 14080
        if (ex) v26 = asuint(fadd(asfloat(v32), asfloat(v33))); // 14084
        if (ex) v32 = asuint(mul_legacy(asfloat(v33), asfloat(v15))); // 14088
        if (ex) v23 = asuint(fadd(asfloat(v23), asfloat(v31))); // 1408c
        if (ex) v30 = asuint(mul_legacy(asfloat(v31), asfloat(v15))); // 14090
        s0 = 0x1b6u; // 14094
        s1 = 0xc00000u; // 14098
        if (ex) v33 = asuint(fmad(asfloat(v32), asfloat(v6), asfloat(v26))); // 140a0
        s2 = 0x14000000u; // 140a8
        if (ex) v31 = asuint(fmad(asfloat(v30), asfloat(v6), asfloat(v23))); // 140ac
        s3 = 0x0u; // 140b4
        if (ex) v28 = asuint(fadd(asfloat(v28), asfloat(v29))); // 140b8
        m36 = ex; // 140bc
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v33)), 0.0f); v31 = asuint(t.x); } // 140c0
        if (ex) v33 = asuint(mul_legacy(asfloat(v29), asfloat(v15))); // 140cc
        if (ex) v29 = asuint(mul_legacy(asfloat(v34), asfloat(v27))); // 140d0
        if (ex) v34 = asuint(mul_legacy(asfloat(v4), asfloat(v15))); // 140d4
        if (ex) v27 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v28))); // 140d8
        vcc = ex && (0.0f > asfloat(v31)); // 140e4
        if (ex) v31 = 0x7fffffffu & v31; // 140e8
        if (ex) v4 = vcc ? v14 : v21; // 140f0
        ex = ex && (0xffffffffu == v19); // 140f4
        j_14150 = j_14150 || (!ex); live = !(!ex); // 140f8
    }
    if (live) {
        if (ex) v36 = vcc ? v18 : v5; // 14104
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 1410c
        m0 = ex; // 14114
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 1411c
        if (ex) v37 = asuint(fsub(asfloat(v35), asfloat(v31))); // 14124
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v27))); // 14128
        if (ex) v35 = 0x3f800000u; // 1412c
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v37))); // 14130
        ex = ex && (asfloat(v38) < asfloat(v36)); // 14134
        vcc = ex && (asfloat(v31) < asfloat(v27)); // 14138
        if (ex) v27 = vcc ? asuint(0.0f) : asuint(-1.0f); // 1413c
        if (ex) v35 = asuint(fmad(asfloat(v27), asfloat(v4), 1.0f)); // 14144
        ex = m0; // 1414c
    }
    live = live || j_14150; j_14150 = false; // 14150
    if (live) {
        ex = m36 && !ex; scc = ex; // 14150
        if (ex) v27 = asuint(fmad(asfloat(v17), asfloat(v34), asfloat(v27))); // 14154
        if (ex) v35 = asuint(mul_legacy(asfloat(v17), asfloat(v34))); // 14158
        if (ex) v4 = asuint(fsub(1.0f, asfloat(v4))); // 1415c
        if (ex) v27 = asuint(fsub(asfloat(v27), asfloat(v31))); // 14160
        vcc = ex && (abs(asfloat(v27)) < asfloat(v35)); // 14164
        if (ex) v35 = vcc ? v4 : 0x3f800000u; // 1416c
        ex = m36; // 14170
        if (ex) v4 = asuint(fadd(asfloat(v23), asfloat(v30))); // 14174
        if (ex) v31 = asuint(fadd(asfloat(v26), asfloat(v32))); // 14178
        if (ex) v23 = asuint(mul_legacy(asfloat(v30), asfloat(v15))); // 1417c
        if (ex) v26 = asuint(mul_legacy(asfloat(v32), asfloat(v15))); // 14180
        s0 = 0x1b6u; // 14184
        s1 = 0xc00000u; // 14188
        s2 = 0x14000000u; // 14190
        if (ex) v27 = asuint(fmad(asfloat(v23), asfloat(v6), asfloat(v4))); // 14194
        if (ex) v30 = asuint(fmad(asfloat(v26), asfloat(v6), asfloat(v31))); // 1419c
        s3 = 0x0u; // 141a4
        if (ex) v32 = asuint(mul_legacy(asfloat(v29), asfloat(v35))); // 141a8
        if (ex) v29 = asuint(mul_legacy(asfloat(v34), asfloat(v15))); // 141ac
        m36 = ex; // 141b0
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v27), asfloat(v30)), 0.0f); v30 = asuint(t.x); } // 141b4
        if (ex) v27 = asuint(fadd(asfloat(v28), asfloat(v33))); // 141c0
        if (ex) v28 = asuint(mul_legacy(asfloat(v33), asfloat(v15))); // 141c4
        if (ex) v34 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v27))); // 141c8
        vcc = ex && (0.0f > asfloat(v30)); // 141d4
        if (ex) v33 = 0x7fffffffu & v30; // 141d8
        if (ex) v30 = vcc ? v14 : v21; // 141e0
        ex = ex && (0xffffffffu == v19); // 141e4
        j_14240 = j_14240 || (!ex); live = !(!ex); // 141e8
    }
    if (live) {
        if (ex) v36 = vcc ? v18 : v5; // 141f4
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 141fc
        m0 = ex; // 14204
        if (ex) v35 = asuint(fadd(asfloat(s23), 1.0f)); // 1420c
        if (ex) v37 = asuint(fsub(asfloat(v35), asfloat(v33))); // 14214
        if (ex) v38 = asuint(fsub(asfloat(v35), asfloat(v34))); // 14218
        if (ex) v35 = 0x3f800000u; // 1421c
        if (ex) v36 = asuint(mul_legacy(asfloat(v36), asfloat(v37))); // 14220
        ex = ex && (asfloat(v38) < asfloat(v36)); // 14224
        vcc = ex && (asfloat(v33) < asfloat(v34)); // 14228
        if (ex) v33 = vcc ? asuint(0.0f) : asuint(-1.0f); // 1422c
        if (ex) v35 = asuint(fmad(asfloat(v33), asfloat(v30), 1.0f)); // 14234
        ex = m0; // 1423c
    }
    live = live || j_14240; j_14240 = false; // 14240
    if (live) {
        ex = m36 && !ex; scc = ex; // 14240
        if (ex) v34 = asuint(fmad(asfloat(v17), asfloat(v29), asfloat(v34))); // 14244
        if (ex) v35 = asuint(mul_legacy(asfloat(v17), asfloat(v29))); // 14248
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 1424c
        if (ex) v33 = asuint(fsub(asfloat(v34), asfloat(v33))); // 14250
        vcc = ex && (abs(asfloat(v33)) < asfloat(v35)); // 14254
        if (ex) v35 = vcc ? v30 : 0x3f800000u; // 1425c
        ex = m36; // 14260
        if (ex) v30 = asuint(fadd(asfloat(v4), asfloat(v23))); // 1426c
        if (ex) v31 = asuint(fadd(asfloat(v31), asfloat(v26))); // 14270
        s0 = 0x1b6u; // 14274
        s1 = 0xc00000u; // 14278
        s2 = 0x14000000u; // 14280
        if (ex) v4 = asuint(fsub(asfloat(v25), asfloat(v30))); // 14284
        if (ex) v24 = asuint(fsub(asfloat(v24), asfloat(v31))); // 14288
        s3 = 0x0u; // 1428c
        if (ex) v4 = asuint(fmad(asfloat(v4), asfloat(v6), asfloat(v30))); // 14290
        if (ex) v24 = asuint(fmad(asfloat(v24), asfloat(v6), asfloat(v31))); // 14298
        if (ex) { float4 t = tex(e_0_540).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v4), asfloat(v24)), 0.0f); v4 = asuint(t.x); } // 142a4
        vcc = ex && (0.0f > asfloat(v4)); // 142b4
        if (ex) v4 = asuint(mul_legacy(asfloat(v32), asfloat(v35))); // 142b8
    }
    // ---- exchange count 11: s_bcnt1 of vcc at 142bc. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[11u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_11 = xcount[11u * 2u + (gi >> 6u)];
    if (live) {
        s8 = xc_11; scc = s8 != 0u; // s_bcnt1 over the console wave: exchange count 11 // 142bc
        j_14a7c = j_14a7c || (!scc); live = !(!scc); // 142c0
    }
    if (live) {
        if (ex) v33 = asuint(fmul(asfloat(v15), asfloat(v23))); // 142c4
        if (ex) v32 = asuint(fmul(asfloat(v15), asfloat(v26))); // 142c8
        if (ex) v26 = asuint(fadd(asfloat(v27), asfloat(v28))); // 142cc
        if (ex) v27 = asuint(fmul(asfloat(v15), asfloat(v28))); // 142d0
        m36 = ex; // 142d4
        if (ex) v23 = asuint(fmad(asfloat(v33), asfloat(v6), asfloat(v30))); // 142d8
        if (ex) v24 = asuint(fmad(asfloat(v32), asfloat(v6), asfloat(v31))); // 142e0
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v24)), 0.0f); v25 = asuint(t.x); } // 142e8
        if (ex) v24 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 142f4
        vcc = ex && (0.0f > asfloat(v25)); // 14300
        if (ex) v28 = 0x7fffffffu & v25; // 14304
        if (ex) v23 = vcc ? 0x3f800000u : 0x0u; // 1430c
        if (ex) v34 = asuint(mul_legacy(asfloat(v23), asfloat(v21))); // 14314
        if (ex) v23 = asuint(fmul(asfloat(v15), asfloat(v29))); // 14318
        if (ex) v25 = vcc ? v14 : v34; // 1431c
        ex = ex && (0xffffffffu == v19); // 14320
        j_1437c = j_1437c || (!ex); live = !(!ex); // 14324
    }
    if (live) {
        if (ex) v34 = vcc ? v18 : v5; // 14330
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 14338
        m0 = ex; // 14340
        if (ex) v29 = asuint(fadd(asfloat(s23), 1.0f)); // 14348
        if (ex) v35 = asuint(fsub(asfloat(v29), asfloat(v28))); // 14350
        if (ex) v29 = asuint(fsub(asfloat(v29), asfloat(v24))); // 14354
        if (ex) v35 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 14358
        if (ex) v34 = 0x3f800000u; // 1435c
        ex = ex && (asfloat(v29) < asfloat(v35)); // 14360
        vcc = ex && (asfloat(v28) < asfloat(v24)); // 14364
        if (ex) v24 = vcc ? asuint(0.0f) : asuint(-1.0f); // 14368
        if (ex) v34 = asuint(fmad(asfloat(v25), asfloat(v24), 1.0f)); // 14370
        ex = m0; // 14378
    }
    live = live || j_1437c; j_1437c = false; // 1437c
    if (live) {
        ex = m36 && !ex; scc = ex; // 1437c
        if (ex) v24 = asuint(fmad(asfloat(v23), asfloat(v17), asfloat(v24))); // 14380
        if (ex) v29 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 14384
        if (ex) v25 = asuint(fsub(1.0f, asfloat(v25))); // 14388
        if (ex) v24 = asuint(fsub(asfloat(v24), asfloat(v28))); // 1438c
        vcc = ex && (abs(asfloat(v24)) < asfloat(v29)); // 14390
        if (ex) v34 = vcc ? v25 : 0x3f800000u; // 14398
        ex = m36; // 1439c
        if (ex) v24 = asuint(fadd(asfloat(v30), asfloat(v33))); // 143a0
        if (ex) v29 = asuint(fmul(asfloat(v15), asfloat(v33))); // 143a4
        if (ex) v25 = asuint(fadd(asfloat(v31), asfloat(v32))); // 143a8
        if (ex) v28 = asuint(fmul(asfloat(v15), asfloat(v32))); // 143ac
        s0 = 0x1b6u; // 143b0
        s1 = 0xc00000u; // 143b4
        if (ex) v30 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 143bc
        s2 = 0x14000000u; // 143c4
        if (ex) v31 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 143c8
        s3 = 0x0u; // 143d0
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 143d4
        if (ex) v27 = asuint(fmul(asfloat(v15), asfloat(v27))); // 143d8
        if (ex) v4 = asuint(mul_legacy(asfloat(v34), asfloat(v4))); // 143dc
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v31)), 0.0f); v30 = asuint(t.x); } // 143e0
        if (ex) v23 = asuint(fmul(asfloat(v15), asfloat(v23))); // 143ec
        m36 = ex; // 143f0
        if (ex) v32 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 143f4
        vcc = ex && (0.0f > asfloat(v30)); // 14400
        if (ex) v33 = 0x7fffffffu & v30; // 14404
        if (ex) v31 = vcc ? 0x3f800000u : 0x0u; // 1440c
        if (ex) v31 = asuint(mul_legacy(asfloat(v31), asfloat(v21))); // 14414
        if (ex) v30 = vcc ? v14 : v31; // 14418
        ex = ex && (0xffffffffu == v19); // 1441c
        j_14478 = j_14478 || (!ex); live = !(!ex); // 14420
    }
    if (live) {
        if (ex) v34 = vcc ? v18 : v5; // 1442c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 14434
        m0 = ex; // 1443c
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 14444
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 1444c
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 14450
        if (ex) v31 = 0x3f800000u; // 14454
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 14458
        ex = ex && (asfloat(v36) < asfloat(v34)); // 1445c
        vcc = ex && (asfloat(v33) < asfloat(v32)); // 14460
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 14464
        if (ex) v31 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 1446c
        ex = m0; // 14474
    }
    live = live || j_14478; j_14478 = false; // 14478
    if (live) {
        ex = m36 && !ex; scc = ex; // 14478
        if (ex) v32 = asuint(fmad(asfloat(v23), asfloat(v17), asfloat(v32))); // 1447c
        if (ex) v31 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 14480
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 14484
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 14488
        vcc = ex && (abs(asfloat(v32)) < asfloat(v31)); // 1448c
        if (ex) v31 = vcc ? v30 : 0x3f800000u; // 14494
        ex = m36; // 14498
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 1449c
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 144a0
        if (ex) v29 = asuint(fmul(asfloat(v15), asfloat(v29))); // 144a4
        if (ex) v28 = asuint(fmul(asfloat(v15), asfloat(v28))); // 144a8
        s0 = 0x1b6u; // 144ac
        s1 = 0xc00000u; // 144b0
        s2 = 0x14000000u; // 144b8
        if (ex) v30 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 144bc
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 144c4
        s3 = 0x0u; // 144cc
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 144d0
        if (ex) v27 = asuint(fmul(asfloat(v15), asfloat(v27))); // 144d4
        if (ex) v4 = asuint(mul_legacy(asfloat(v31), asfloat(v4))); // 144d8
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v30), asfloat(v32)), 0.0f); v30 = asuint(t.x); } // 144dc
        if (ex) v23 = asuint(fmul(asfloat(v15), asfloat(v23))); // 144e8
        m36 = ex; // 144ec
        if (ex) v31 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 144f0
        vcc = ex && (0.0f > asfloat(v30)); // 144fc
        if (ex) v33 = 0x7fffffffu & v30; // 14500
        if (ex) v32 = vcc ? 0x3f800000u : 0x0u; // 14508
        if (ex) v32 = asuint(mul_legacy(asfloat(v32), asfloat(v21))); // 14510
        if (ex) v32 = vcc ? v14 : v32; // 14514
        ex = ex && (0xffffffffu == v19); // 14518
        j_14574 = j_14574 || (!ex); live = !(!ex); // 1451c
    }
    if (live) {
        if (ex) v34 = vcc ? v18 : v5; // 14528
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 14530
        m0 = ex; // 14538
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 14540
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v33))); // 14548
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v31))); // 1454c
        if (ex) v30 = 0x3f800000u; // 14550
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 14554
        ex = ex && (asfloat(v36) < asfloat(v34)); // 14558
        vcc = ex && (asfloat(v33) < asfloat(v31)); // 1455c
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 14560
        if (ex) v30 = asuint(fmad(asfloat(v32), asfloat(v30), 1.0f)); // 14568
        ex = m0; // 14570
    }
    live = live || j_14574; j_14574 = false; // 14574
    if (live) {
        ex = m36 && !ex; scc = ex; // 14574
        if (ex) v31 = asuint(fmad(asfloat(v23), asfloat(v17), asfloat(v31))); // 14578
        if (ex) v30 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 1457c
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v32))); // 14580
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v33))); // 14584
        vcc = ex && (abs(asfloat(v31)) < asfloat(v30)); // 14588
        if (ex) v30 = vcc ? v32 : 0x3f800000u; // 14590
        ex = m36; // 14594
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 14598
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 1459c
        if (ex) v29 = asuint(fmul(asfloat(v15), asfloat(v29))); // 145a0
        if (ex) v28 = asuint(fmul(asfloat(v15), asfloat(v28))); // 145a4
        s0 = 0x1b6u; // 145a8
        s1 = 0xc00000u; // 145ac
        s2 = 0x14000000u; // 145b4
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 145b8
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 145c0
        s3 = 0x0u; // 145c8
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 145cc
        if (ex) v27 = asuint(fmul(asfloat(v15), asfloat(v27))); // 145d0
        if (ex) v4 = asuint(mul_legacy(asfloat(v30), asfloat(v4))); // 145d4
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v32 = asuint(t.x); } // 145d8
        if (ex) v23 = asuint(fmul(asfloat(v15), asfloat(v23))); // 145e4
        m36 = ex; // 145e8
        vcc = ex && (0.0f > asfloat(v32)); // 145f0
        if (ex) v33 = 0x7fffffffu & v32; // 145f4
        if (ex) v31 = vcc ? 0x3f800000u : 0x0u; // 145fc
        if (ex) v34 = asuint(mul_legacy(asfloat(v31), asfloat(v21))); // 14604
        if (ex) v31 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 14608
        if (ex) v32 = vcc ? v14 : v34; // 14610
        ex = ex && (0xffffffffu == v19); // 14614
        j_14670 = j_14670 || (!ex); live = !(!ex); // 14618
    }
    if (live) {
        if (ex) v34 = vcc ? v18 : v5; // 14624
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 1462c
        m0 = ex; // 14634
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 1463c
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v33))); // 14644
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v31))); // 14648
        if (ex) v30 = 0x3f800000u; // 1464c
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 14650
        ex = ex && (asfloat(v36) < asfloat(v34)); // 14654
        vcc = ex && (asfloat(v33) < asfloat(v31)); // 14658
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 1465c
        if (ex) v30 = asuint(fmad(asfloat(v32), asfloat(v30), 1.0f)); // 14664
        ex = m0; // 1466c
    }
    live = live || j_14670; j_14670 = false; // 14670
    if (live) {
        ex = m36 && !ex; scc = ex; // 14670
        if (ex) v31 = asuint(fmad(asfloat(v23), asfloat(v17), asfloat(v31))); // 14674
        if (ex) v30 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 14678
        if (ex) v32 = asuint(fsub(1.0f, asfloat(v32))); // 1467c
        if (ex) v31 = asuint(fsub(asfloat(v31), asfloat(v33))); // 14680
        vcc = ex && (abs(asfloat(v31)) < asfloat(v30)); // 14684
        if (ex) v30 = vcc ? v32 : 0x3f800000u; // 1468c
        ex = m36; // 14690
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 14694
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 14698
        if (ex) v29 = asuint(fmul(asfloat(v15), asfloat(v29))); // 1469c
        if (ex) v28 = asuint(fmul(asfloat(v15), asfloat(v28))); // 146a0
        s0 = 0x1b6u; // 146a4
        s1 = 0xc00000u; // 146a8
        s2 = 0x14000000u; // 146b0
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 146b4
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 146bc
        s3 = 0x0u; // 146c4
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 146c8
        if (ex) v27 = asuint(fmul(asfloat(v15), asfloat(v27))); // 146cc
        if (ex) v4 = asuint(mul_legacy(asfloat(v30), asfloat(v4))); // 146d0
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 146d4
        if (ex) v23 = asuint(fmul(asfloat(v15), asfloat(v23))); // 146e0
        m36 = ex; // 146e4
        if (ex) v33 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 146e8
        vcc = ex && (0.0f > asfloat(v31)); // 146f4
        if (ex) v32 = vcc ? 0x3f800000u : 0x0u; // 146f8
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v21))); // 14700
        if (ex) v32 = 0x7fffffffu & v31; // 14704
        if (ex) v31 = vcc ? v14 : v34; // 1470c
        ex = ex && (0xffffffffu == v19); // 14710
        j_1476c = j_1476c || (!ex); live = !(!ex); // 14714
    }
    if (live) {
        if (ex) v34 = vcc ? v18 : v5; // 14720
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 14728
        m0 = ex; // 14730
        if (ex) v30 = asuint(fadd(asfloat(s23), 1.0f)); // 14738
        if (ex) v35 = asuint(fsub(asfloat(v30), asfloat(v32))); // 14740
        if (ex) v36 = asuint(fsub(asfloat(v30), asfloat(v33))); // 14744
        if (ex) v30 = 0x3f800000u; // 14748
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 1474c
        ex = ex && (asfloat(v36) < asfloat(v34)); // 14750
        vcc = ex && (asfloat(v32) < asfloat(v33)); // 14754
        if (ex) v30 = vcc ? asuint(0.0f) : asuint(-1.0f); // 14758
        if (ex) v30 = asuint(fmad(asfloat(v31), asfloat(v30), 1.0f)); // 14760
        ex = m0; // 14768
    }
    live = live || j_1476c; j_1476c = false; // 1476c
    if (live) {
        ex = m36 && !ex; scc = ex; // 1476c
        if (ex) v33 = asuint(fmad(asfloat(v23), asfloat(v17), asfloat(v33))); // 14770
        if (ex) v30 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 14774
        if (ex) v31 = asuint(fsub(1.0f, asfloat(v31))); // 14778
        if (ex) v32 = asuint(fsub(asfloat(v33), asfloat(v32))); // 1477c
        vcc = ex && (abs(asfloat(v32)) < asfloat(v30)); // 14780
        if (ex) v30 = vcc ? v31 : 0x3f800000u; // 14788
        ex = m36; // 1478c
        if (ex) v24 = asuint(fadd(asfloat(v24), asfloat(v29))); // 14790
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 14794
        if (ex) v29 = asuint(fmul(asfloat(v15), asfloat(v29))); // 14798
        if (ex) v28 = asuint(fmul(asfloat(v15), asfloat(v28))); // 1479c
        s0 = 0x1b6u; // 147a0
        s1 = 0xc00000u; // 147a4
        s2 = 0x14000000u; // 147ac
        if (ex) v31 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v24))); // 147b0
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 147b8
        s3 = 0x0u; // 147c0
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 147c4
        if (ex) v27 = asuint(fmul(asfloat(v15), asfloat(v27))); // 147c8
        if (ex) v4 = asuint(mul_legacy(asfloat(v30), asfloat(v4))); // 147cc
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v31), asfloat(v32)), 0.0f); v31 = asuint(t.x); } // 147d0
        if (ex) v23 = asuint(fmul(asfloat(v15), asfloat(v23))); // 147dc
        m36 = ex; // 147e0
        vcc = ex && (0.0f > asfloat(v31)); // 147e8
        if (ex) v33 = 0x7fffffffu & v31; // 147ec
        if (ex) v32 = vcc ? 0x3f800000u : 0x0u; // 147f4
        if (ex) v34 = asuint(mul_legacy(asfloat(v32), asfloat(v21))); // 147fc
        if (ex) v32 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 14800
        if (ex) v30 = vcc ? v14 : v34; // 14808
        ex = ex && (0xffffffffu == v19); // 1480c
        j_14868 = j_14868 || (!ex); live = !(!ex); // 14810
    }
    if (live) {
        if (ex) v34 = vcc ? v18 : v5; // 1481c
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 14824
        m0 = ex; // 1482c
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 14834
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 1483c
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 14840
        if (ex) v31 = 0x3f800000u; // 14844
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 14848
        ex = ex && (asfloat(v36) < asfloat(v34)); // 1484c
        vcc = ex && (asfloat(v33) < asfloat(v32)); // 14850
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 14854
        if (ex) v31 = asuint(fmad(asfloat(v30), asfloat(v31), 1.0f)); // 1485c
        ex = m0; // 14864
    }
    live = live || j_14868; j_14868 = false; // 14868
    if (live) {
        ex = m36 && !ex; scc = ex; // 14868
        if (ex) v32 = asuint(fmad(asfloat(v23), asfloat(v17), asfloat(v32))); // 1486c
        if (ex) v31 = asuint(mul_legacy(asfloat(v23), asfloat(v17))); // 14870
        if (ex) v30 = asuint(fsub(1.0f, asfloat(v30))); // 14874
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 14878
        vcc = ex && (abs(asfloat(v32)) < asfloat(v31)); // 1487c
        if (ex) v31 = vcc ? v30 : 0x3f800000u; // 14884
        ex = m36; // 14888
        if (ex) v30 = asuint(fadd(asfloat(v24), asfloat(v29))); // 1488c
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 14890
        if (ex) v29 = asuint(fmul(asfloat(v15), asfloat(v29))); // 14894
        if (ex) v28 = asuint(fmul(asfloat(v15), asfloat(v28))); // 14898
        s0 = 0x1b6u; // 1489c
        s1 = 0xc00000u; // 148a0
        s2 = 0x14000000u; // 148a8
        if (ex) v24 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v30))); // 148ac
        if (ex) v32 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 148b4
        s3 = 0x0u; // 148bc
        if (ex) v26 = asuint(fadd(asfloat(v26), asfloat(v27))); // 148c0
        if (ex) v27 = asuint(fmul(asfloat(v15), asfloat(v27))); // 148c4
        m36 = ex; // 148c8
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v24), asfloat(v32)), 0.0f); v33 = asuint(t.x); } // 148cc
        if (ex) v32 = asuint(fmad(asfloat(v27), asfloat(v6), asfloat(v26))); // 148d8
        vcc = ex && (0.0f > asfloat(v33)); // 148e4
        if (ex) v33 = 0x7fffffffu & v33; // 148e8
        if (ex) v24 = vcc ? 0x3f800000u : 0x0u; // 148f0
        if (ex) v34 = asuint(mul_legacy(asfloat(v24), asfloat(v21))); // 148f8
        if (ex) v24 = asuint(mul_legacy(asfloat(v31), asfloat(v4))); // 148fc
        if (ex) v4 = asuint(fmul(asfloat(v15), asfloat(v23))); // 14900
        if (ex) v23 = vcc ? v14 : v34; // 14904
        ex = ex && (0xffffffffu == v19); // 14908
        j_14964 = j_14964 || (!ex); live = !(!ex); // 1490c
    }
    if (live) {
        if (ex) v34 = vcc ? v18 : v5; // 14918
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 14920
        m0 = ex; // 14928
        if (ex) v31 = asuint(fadd(asfloat(s23), 1.0f)); // 14930
        if (ex) v35 = asuint(fsub(asfloat(v31), asfloat(v33))); // 14938
        if (ex) v36 = asuint(fsub(asfloat(v31), asfloat(v32))); // 1493c
        if (ex) v31 = 0x3f800000u; // 14940
        if (ex) v34 = asuint(mul_legacy(asfloat(v34), asfloat(v35))); // 14944
        ex = ex && (asfloat(v36) < asfloat(v34)); // 14948
        vcc = ex && (asfloat(v33) < asfloat(v32)); // 1494c
        if (ex) v31 = vcc ? asuint(0.0f) : asuint(-1.0f); // 14950
        if (ex) v31 = asuint(fmad(asfloat(v23), asfloat(v31), 1.0f)); // 14958
        ex = m0; // 14960
    }
    live = live || j_14964; j_14964 = false; // 14964
    if (live) {
        ex = m36 && !ex; scc = ex; // 14964
        if (ex) v32 = asuint(fmad(asfloat(v4), asfloat(v17), asfloat(v32))); // 14968
        if (ex) v31 = asuint(mul_legacy(asfloat(v4), asfloat(v17))); // 1496c
        if (ex) v23 = asuint(fsub(1.0f, asfloat(v23))); // 14970
        if (ex) v32 = asuint(fsub(asfloat(v32), asfloat(v33))); // 14974
        vcc = ex && (abs(asfloat(v32)) < asfloat(v31)); // 14978
        if (ex) v31 = vcc ? v23 : 0x3f800000u; // 14980
        ex = m36; // 14984
        if (ex) v23 = asuint(fadd(asfloat(v30), asfloat(v29))); // 14988
        if (ex) v25 = asuint(fadd(asfloat(v25), asfloat(v28))); // 1498c
        if (ex) v29 = asuint(fmul(asfloat(v15), asfloat(v29))); // 14990
        if (ex) v28 = asuint(fmul(asfloat(v15), asfloat(v28))); // 14994
        s0 = 0x1b6u; // 14998
        s1 = 0xc00000u; // 1499c
        s2 = 0x14000000u; // 149a4
        if (ex) v23 = asuint(fmad(asfloat(v29), asfloat(v6), asfloat(v23))); // 149a8
        if (ex) v25 = asuint(fmad(asfloat(v28), asfloat(v6), asfloat(v25))); // 149ac
        s3 = 0x0u; // 149b0
        if (ex) { float4 t = heap_tex(heap61).SampleLevel(SAMPLER_000001b6_00c00000_14000000_00000000, float2(asfloat(v23), asfloat(v25)), 0.0f); v25 = asuint(t.x); } // 149b4
        if (ex) v23 = asuint(fadd(asfloat(v26), asfloat(v27))); // 149c0
        if (ex) v26 = asuint(fmul(asfloat(v15), asfloat(v27))); // 149c4
        m24 = ex; // 149c8
        if (ex) v23 = asuint(fmad(asfloat(v26), asfloat(v6), asfloat(v23))); // 149cc
        vcc = ex && (0.0f > asfloat(v25)); // 149d4
        if (ex) v28 = vcc ? 0x3f800000u : 0x0u; // 149d8
        if (ex) v27 = asuint(mul_legacy(asfloat(v28), asfloat(v21))); // 149e0
        if (ex) v21 = asuint(mul_legacy(asfloat(v31), asfloat(v24))); // 149e4
        if (ex) v24 = 0x7fffffffu & v25; // 149e8
        if (ex) v6 = vcc ? v14 : v27; // 149f0
        ex = ex && (0xffffffffu == v19); // 149f4
        j_14a50 = j_14a50 || (!ex); live = !(!ex); // 149f8
    }
    if (live) {
        if (ex) v5 = vcc ? v18 : v5; // 14a04
        if (ex) v4 = 0x3f800000u; // 14a08
        { uint2 w = cbv_at(e_1_120, 0u); s8 = view_dword(w, 0u); s9 = view_dword(w, 1u); s10 = view_dword(w, 2u); s11 = view_dword(w, 3u); s12 = view_dword(w, 4u); s13 = view_dword(w, 5u); s14 = view_dword(w, 6u); s15 = view_dword(w, 7u); s16 = view_dword(w, 8u); s17 = view_dword(w, 9u); s18 = view_dword(w, 10u); s19 = view_dword(w, 11u); s20 = view_dword(w, 12u); s21 = view_dword(w, 13u); s22 = view_dword(w, 14u); s23 = view_dword(w, 15u); } // 14a10
        m0 = ex; // 14a18
        if (ex) v17 = asuint(fadd(asfloat(s23), 1.0f)); // 14a20
        if (ex) v14 = asuint(fsub(asfloat(v17), asfloat(v24))); // 14a28
        if (ex) v15 = asuint(fsub(asfloat(v17), asfloat(v23))); // 14a2c
        if (ex) v5 = asuint(mul_legacy(asfloat(v5), asfloat(v14))); // 14a30
        ex = ex && (asfloat(v15) < asfloat(v5)); // 14a34
        vcc = ex && (asfloat(v24) < asfloat(v23)); // 14a38
        if (ex) v4 = vcc ? asuint(0.0f) : asuint(-1.0f); // 14a3c
        if (ex) v4 = asuint(fmad(asfloat(v6), asfloat(v4), 1.0f)); // 14a44
        ex = m0; // 14a4c
    }
    live = live || j_14a50; j_14a50 = false; // 14a50
    if (live) {
        ex = m24 && !ex; scc = ex; // 14a50
        if (ex) v4 = asuint(fmul(asfloat(v15), asfloat(v4))); // 14a54
        if (ex) v6 = asuint(fsub(1.0f, asfloat(v6))); // 14a58
        if (ex) v23 = asuint(fmad(asfloat(v4), asfloat(v17), asfloat(v23))); // 14a5c
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v17))); // 14a60
        if (ex) v5 = asuint(fsub(asfloat(v23), asfloat(v24))); // 14a64
        vcc = ex && (abs(asfloat(v5)) < asfloat(v4)); // 14a68
        if (ex) v4 = vcc ? v6 : 0x3f800000u; // 14a70
        ex = m24; // 14a74
        if (ex) v4 = asuint(mul_legacy(asfloat(v4), asfloat(v21))); // 14a78
    }
    live = live || j_14a7c; j_14a7c = false; // 14a7c
    if (live) {
        ex = m6; // 14a7c
        if (ex) v5 = asuint(fadd(-1.0f, asfloat(v4))); // 14a80
        if (ex) v6 = asuint(saturate(mul_legacy(asfloat(v13), asfloat(v16)))); // 14a84
        if (ex) v5 = asuint(fmad(asfloat(v5), asfloat(v12), 1.0f)); // 14a8c
        if (ex) v4 = asuint(fsub(asfloat(v4), asfloat(v5))); // 14a94
        if (ex) v5 = asuint(saturate(fmad(asfloat(v4), asfloat(v6), asfloat(v5)))); // 14a98
        if (ex) v22 = asuint(mul_legacy(asfloat(v5), asfloat(v22))); // 14aa0
    }
    live = live || j_14aa4; j_14aa4 = false; // 14aa4
    if (live) {
        ex = m32; // 14aa4
        if (ex) v4 = asuint(fsub(1.0f, asfloat(v22))); // 14ab0
        { uint2 w = cbv_at(e_1_120, 88u); s0 = view_dword(w, 0u); } // 14ab8
        if (ex) v22 = asuint(fmad(asfloat(s0), asfloat(v4), asfloat(v22))); // 14ac4
    }
    live = live || j_14ac8; j_14ac8 = false; // 14ac8
    if (live) {
        ex = m60; // 14ac8
        if (ex) v4 = asuint(sqrt_(asfloat(v11))); // 14adc
        vcc = ex && (0x0u != v7); // 14ae0
        if (ex) v11 = v8; // 14ae4
    }
    // ---- exchange count 12: s_bcnt1 of vcc at 14ae8. Over the console wave of 64 (threads 64 w .. 64 w + 63): the count of its
    // lanes at this point with the bit set; each such thread adds 1 to its wave's word, a barrier, every
    // thread reads it. ----
    if (live && vcc) InterlockedAdd(xcount[12u * 2u + (gi >> 6u)], 1u);
    GroupMemoryBarrierWithGroupSync();
    uint xc_12 = xcount[12u * 2u + (gi >> 6u)];
    if (live) {
        s0 = xc_12; scc = s0 != 0u; // s_bcnt1 over the console wave: exchange count 12 // 14ae8
        if (ex) v5 = v4; // 14aec
        if (ex) v6 = v4; // 14af0
        if (ex) v7 = v4; // 14af4
        if (ex) rwtex(e_0_7e0)[uint2(v1, v0)] = asfloat(uint4(v4, v5, v6, v7)); // 14afc
        if (ex) rwtex(e_0_7c0)[uint2(v1, v0)] = asfloat(uint4(v8, v9, v10, v11)); // 14b08
        j_14bcc = j_14bcc || (!scc); live = !(!scc); // 14b14
    }
    // ---- 14b18-14bc8: where any lane of the console wave had its bit set (the count just above, under the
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
    live = live || j_14bc8; j_14bc8 = false; // 14bc8
    live = live || j_14bcc; j_14bcc = false; // 14bcc
    if (live) {
        if (ex) v4 = asuint(sqrt_(asfloat(v22))); // 14bcc
        if (ex) v5 = v4; // 14bd0
        if (ex) v6 = v4; // 14bd4
        if (ex) v7 = v4; // 14bd8
        if (ex) rwtex(e_0_7e0)[uint2(v20, v0)] = asfloat(uint4(v4, v5, v6, v7)); // 14bdc
        if (ex) rwtex(e_0_7c0)[uint2(v20, v0)] = asfloat(uint4(v8, v9, v10, v11)); // 14be8
    }
    live = live || j_14bf4; j_14bf4 = false; // 14bf4

}
