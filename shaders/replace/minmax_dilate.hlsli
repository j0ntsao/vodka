// The shadow cascades' min/max dilate (cascadeshadows_processing:CS_MinMaxDilate{3x3,5x5}_3e1d0077_Wrapped),
// shared by 3a56bc8c4389a473 (R 3) and 10efcf59eb60cca7 (R 12). Written from the console programs' listings
// (their disassembly; addresses are 3a56bc8c4389a473's, and 10efcf59eb60cca7's where marked).
//
// What the console program does. One group of 8 x 8 threads, one console wave of 64 (v0 = lane x, v1 = lane y,
// lane l = 8 y + x, 0x6c). Its pixel: x = 8 s6 + lx (0x24); y = (c0 >> 3) + 8 s7 + ly (0x8c-0x9c), with c0, c1
// = dwords 0 and 1 of table 1 +0x100's constants (0x34, 0x78) and the shifts arithmetic. It clamps every
// coordinate it reads at: x to [0, (int(f) >> 3) - 1], f the float at byte 0x150 of table 1 +0x120's constants
// (0x3c, 0x80, 0x90 v_cvt_i32_f32, 0xa4-0xb8), and y to [c0 >> 3, c1 >> 3] (0x8c, 0x98; signed max, then min).
// - It reads table 1 +0x0 (a 2-D texture, x and y of each texel: min and max, dmask 0x3) at every (x + dx,
//   y + dy) of a disc: |dx| <= floor(sqrt(R^2 - dy^2)) for |dy| <= R, 29 texels for R 3 and 441 for R 12
//   (the listings' loads, each traced to its offsets: every one has its offset from x and from y, none twice).
//   min of the x's and max of the y's (0x120, 0x128 start them from +-FLT_MAX; then v_min3/v_max3), and
//   (x, y) alone, the centre (0x21c), is kept.
// - It stores (min, max, min, min) at (x, y) of table 1 +0x20 (0x408).
// - Two pyramids of three levels, one of the disc's min/max (from 0x3b4) and one of the centres' (from
//   0x568): each level the min/max over 2 x 2 of the level below; levels 1 and 2 by ds_swizzle (lane ^ 1, ^ 8,
//   ^ 9; then ^ 2, ^ 16, ^ 18: each lane gets its block's value), level 3 by v_readlane of lanes 0, 4, 32, 36.
//   Level n is stored, (min, max, min, min), at (x >> n, y >> n) (arithmetic shifts) by the lanes with
//   lx and ly multiples of 2^n (l & 9 == 0, l & 27 == 0, l == 0):
//     disc: level 1 table 1 +0xe0 (0x434), level 2 +0xc0 (0x4c4), level 3 +0x40 (0x55c);
//     centres: level 1 +0x80 (0x5e4), level 2 +0x60 (0x66c), level 3 +0xa0 (0x704).
//   It writes no other memory.
//
// What this file does instead, with the same values:
// - the texels: each read once into group-shared memory, the group's tile and R around it, (8 + 2R)^2 of
//   them, at the coordinates clamped as the console clamps them; then each thread takes its disc from there.
//   The tap at (x + dx, y + dy) is the texel at the clamped coordinates, the same texel the tile holds at
//   (lx + R + dx, ly + R + dy), so the set of values each min/max runs over is the console's.
// - min and max are fmin/fmax (DXIL min/max take the number of a number and a NaN, as the console's
//   v_min/v_max do, IEEE mode): over the same values, in any order, they give the same result.
// - the pyramids through group-shared memory, not lanes: no step crosses lanes, so nothing rests on how the
//   host's waves of 32 take the group's threads (the console's level 3 read lanes 32 and 36 of its one wave,
//   what made the translation keep waves of 64).
// - barriers that every thread reaches (no thread leaves before the last one).
//
// The interface is the translation's: user data b0 space0, 8 dwords (5: table 1, root parameter 1); t252
// space1; views from the heap typed as the translation's handles (+0x0 Texture2D<float4>, +0x20 to +0xe0
// RWTexture2D<float4>, +0x100 and +0x120 constant views read as raw bytes, README "Descriptors");
// [numthreads(8, 8, 1)] as the translation.
//
// Not established:
// - the console's v_cvt_i32_f32 of f (0x90) saturates and takes NaN to 0; int(f) here is DXIL's fptosi,
//   which leaves those cases to the driver. f is a size, finite and in range in what the title sets.
// - the targets are written as the translation types them, RWTexture2D<float4>: what reaches the texel rests
//   on the format of the host's view, as for the translation.
// - Not run when written: check it against the translation on a captured frame.

#ifndef R
#error define R (the disc's radius) before including this file
#endif

cbuffer UserData : register(b0, space0) { uint4 ud[2]; };   // ud[1].y table 1 (dword 5)

ByteAddressBuffer table_lists : register(t252, space1);

static const uint NULL_SLOT = 999999u;
static const uint HEAP_VIEW_SLOT = 606783u;
static const uint MAX_BYTE = 2147483584u;
static const int TILE = 8 + 2 * R;             // the group's tile and R around it, a side
static const float FMAX = 3.40282347e+38f;      // 0x7f7fffff

groupshared float2 tile_mm[TILE * TILE];        // the texels' (min, max)
groupshared float2 lvl_d[64];                   // the disc's pyramid, per thread / per block
groupshared float2 lvl_c[64];                   // the centres'

// The heap slot of the list entry for byte b of table 1.
uint list_word(uint b) { return table_lists.Load(((ud[1u].y + b) >> 5u) << 2u); }

// Dword `d` of a constant view of table 1 at byte b (README "Descriptors").
uint table_cbv(uint b, uint d)
{
    uint e = list_word(b);
    bool heap = (e >> 31u) != 0u;
    ByteAddressBuffer v = ResourceDescriptorHeap[min(heap ? HEAP_VIEW_SLOT : e, NULL_SLOT)];
    return v.Load(min((heap ? (e << 4u) : 0u) + (d << 2u), MAX_BYTE));
}

// The disc's half-width in row dy: floor(sqrt(R^2 - dy^2)), in integers.
int half_width(int dy)
{
    int w = 0;
    [unroll] for (int k = 1; k <= R; k++)
        w += (k * k + dy * dy <= R * R) ? 1 : 0;
    return w;
}

float2 mm(float2 a, float2 b) { return float2(min(a.x, b.x), max(a.y, b.y)); }

void store(uint b, int2 at, float2 v)
{
    RWTexture2D<float4> t = ResourceDescriptorHeap[min(list_word(b), NULL_SLOT)];
    t[uint2(at)] = float4(v.x, v.y, v.x, v.x);  // a negative coordinate is past the end, as on the console
}

[numthreads(8, 8, 1)]
void main(uint3 group_id : SV_GroupID, uint3 lane : SV_GroupThreadID, uint li : SV_GroupIndex)
{
    int lx = int(lane.x), ly = int(lane.y);
    int c0 = int(table_cbv(0x100u, 0u));
    int c1 = int(table_cbv(0x100u, 1u));
    float f = asfloat(table_cbv(0x120u, 0x150u >> 2u));
    int y_lo = c0 >> 3;                          // 0x8c
    int y_hi = c1 >> 3;                          // 0x98
    int x_hi = (int(f) >> 3) - 1;                // 0x90-0xb8
    int x0 = int(group_id.x) * 8;                // 0x24
    int y0 = y_lo + int(group_id.y) * 8;         // 0x94
    int x = x0 + lx, y = y0 + ly;

    // The tile: texel (x0 - R + i, y0 - R + j), clamped, at i + TILE j.
    Texture2D<float4> src = ResourceDescriptorHeap[min(list_word(0x0u), NULL_SLOT)];
    for (uint k = li; k < uint(TILE * TILE); k += 64u)
    {
        int i = int(k % uint(TILE)), j = int(k / uint(TILE));
        int tx = min(max(x0 - R + i, 0), x_hi);
        int ty = min(max(y0 - R + j, y_lo), y_hi);
        tile_mm[k] = src.Load(int3(tx, ty, 0)).xy;
    }
    GroupMemoryBarrierWithGroupSync();

    // The disc, from +-FLT_MAX (0x120, 0x128); the centre alone (0x21c).
    float2 d = float2(FMAX, -FMAX);
    [unroll] for (int dy = -R; dy <= R; dy++)
    {
        int w = half_width(dy);
        int row = (ly + R + dy) * TILE + lx + R;
        [unroll] for (int dx = -w; dx <= w; dx++)
            d = mm(d, tile_mm[row + dx]);
    }
    float2 c = tile_mm[(ly + R) * TILE + lx + R];

    store(0x20u, int2(x, y), d);                 // 0x408

    // Level 1: 2 x 2 (the swizzles ^1, ^8, ^9), stored by the even lanes (l & 9 == 0).
    lvl_d[li] = d;
    lvl_c[li] = c;
    GroupMemoryBarrierWithGroupSync();
    float2 d1 = d, c1v = c;
    bool even1 = ((lx | ly) & 1) == 0;
    if (even1)
    {
        d1 = mm(mm(lvl_d[li], lvl_d[li + 1u]), mm(lvl_d[li + 8u], lvl_d[li + 9u]));
        c1v = mm(mm(lvl_c[li], lvl_c[li + 1u]), mm(lvl_c[li + 8u], lvl_c[li + 9u]));
        store(0xe0u, int2(x >> 1, y >> 1), d1);  // 0x434
        store(0x80u, int2(x >> 1, y >> 1), c1v); // 0x5e4
    }
    GroupMemoryBarrierWithGroupSync();           // level 0 read by all before level 1 is written over it
    if (even1)
    {
        lvl_d[li] = d1;
        lvl_c[li] = c1v;
    }
    GroupMemoryBarrierWithGroupSync();

    // Level 2: 2 x 2 of level 1 (^2, ^16, ^18), stored by l & 27 == 0.
    bool even2 = ((lx | ly) & 3) == 0;
    float2 d2 = d1, c2 = c1v;
    if (even2)
    {
        d2 = mm(mm(lvl_d[li], lvl_d[li + 2u]), mm(lvl_d[li + 16u], lvl_d[li + 18u]));
        c2 = mm(mm(lvl_c[li], lvl_c[li + 2u]), mm(lvl_c[li + 16u], lvl_c[li + 18u]));
        store(0xc0u, int2(x >> 2, y >> 2), d2);  // 0x4c4
        store(0x60u, int2(x >> 2, y >> 2), c2);  // 0x66c
    }
    GroupMemoryBarrierWithGroupSync();
    if (even2)
    {
        lvl_d[li] = d2;
        lvl_c[li] = c2;
    }
    GroupMemoryBarrierWithGroupSync();

    // Level 3: the four 4 x 4 blocks (lanes 0, 4, 32, 36), stored by lane 0.
    if (li == 0u)
    {
        float2 d3 = mm(mm(lvl_d[0], lvl_d[4]), mm(lvl_d[32], lvl_d[36]));
        float2 c3 = mm(mm(lvl_c[0], lvl_c[4]), mm(lvl_c[32], lvl_c[36]));
        store(0x40u, int2(x >> 3, y >> 3), d3);  // 0x55c
        store(0xa0u, int2(x >> 3, y >> 3), c3);  // 0x704
    }
}
