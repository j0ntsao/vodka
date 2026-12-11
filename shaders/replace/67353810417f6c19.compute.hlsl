// 67353810417f6c19, compute: CS_CalcRTClassificationListCounts_71bbdf9d_Wrapped. Counts, for each group of
// 1024 of the screen's 16 x 16 tiles, how many fall in each of 25 ray-tracing classes: one thread a tile,
// 1024 a group (16 console waves of 64).
//
// Its console code is eae3498e6553afa8's (CS_CalcRasterClassificationListCounts) but for the classes of a word
// (0x13c-0x248 here, 0x13c-0x284 there) and the registers it keeps them in; from the mask on (0x250 here) it
// is that program's code 0x10 bytes earlier (the two listings, diffed). The classes are those of
// 4e9b58cc637d9272 (CS_WriteRTClassificationResults, its sibling that writes the lists these counts size),
// whose header gives them; the same code at 0x13c-0x248 with the word in v1 and the flags in s8.
//
// The program, as its listing reads:
// - the tile: gid = (s6 << 10) + v0 (0x24; s6 the group, plus Other(260)); x = gid % s10, y = gid / s10
//   (0x4c-0xbc, the console's division by the reciprocal; s8, s9, s10 = dwords 0-2 of table 1 +0x60's
//   constants, 0x34, 0x40). A thread with 16 x < f0 and 16 y < f1 (the floats at bytes 68, 72 of table 1 +0x0,
//   0x2c, 0xc4, 0xd8, 0xdc) and gid < s9 (0x104) reads its word, element 2 s9 + gid of table 0 +0x780's typed
//   buffer (0x118, 0x128), and is live: the others leave EXEC for good (0x130-0x138).
// - its mask of classes (0x13c-0x274), none unless bit 0 of the word is set.
// - thread 0 (v0 == 0), if live, clears group-shared dwords 0-799 (0x27c-0xf20); a barrier; per class c the
//   console wave's count of its live lanes in c goes to dword c * 32 + w (w = v0 >> 6, the first live lane
//   writes it, 0xf38-0xf94); a barrier (0xf9c); thread 0, if live, adds the counts of each class over the 16
//   waves (0xfac-0x1018: the dwords become exclusive sums, the total goes to dword 800 + c), and stores the 25
//   totals at element s6 of table 1 +0x40, bytes 0 to 96 (stride 100; 0x102c-0x1228). It writes no other
//   memory.
//
// What this file does instead, with the same result:
// - The counts per console wave and their sums over the 16 waves only make the group's 25 totals, which is
//   all the program stores; the dwords 0-799 are read by no one after the program. So each host wave of 32
//   counts its lanes per class (WaveActiveCountBits) and adds the count into group-shared total c, the totals
//   cleared by threads 0-24 and stored by threads 0-24 (one each) when thread 0 is live. A total is the same
//   sum in another order (integer additions). This leaves out the console's numbering of the threads and the
//   exchange of the two host waves of a console wave, which only place the per-wave counts.
// - Thread 0 is the console's thread 0 of the group, gid = s6 << 10: whether it is live, every thread tests for
//   itself (the same division, compares and count), as b8f3f7979d6bbc50 does; no thread of the host needs to
//   be the console's thread 0.
// - A class 25 (c1 = 25: bit 7 of s8 clear, bits 22-23 of s8 = 3, and not bit 6 of the word with bit 18 of
//   s8) sets bit 25 of the mask, which the console's loop over 25 classes (0xf90 s_cmp_eq_u32 s5, 25) never
//   reads: the mask is cut to bits 0-24 before it is counted.
// - The first-lane read of the reciprocal (0x64): the lane's own value, made from s10 alone (0x4c-0x60).
// - The barriers' order of all memory (AllMemoryBarrierWithGroupSync): each orders group-shared memory alone;
//   the one buffer read whose value crosses a barrier (the word) is in the mask before it, and every buffer
//   write follows the last barrier.
//
// The interface is the translation's: user data b0 space0, 8 dwords (4: table 0, root parameter 0; 5: table 1,
// root parameter 1; 6: Other(260)); t252, t253 space1; views from the heap typed as the translation's handles
// (table 0 +0x780 RWBuffer<float4>, read .x; table 1 +0x0 a raw SRV; +0x40 a raw UAV, stride 100 the
// translation's; +0x60 a constant view read as raw bytes, README "Descriptors"). [numthreads(1024, 1, 1)] and
// [WaveSize(32)] as eae3498e6553afa8's (the same console layout and resource entries: the two listings'
// layout and used-resource lines are the same).
//
// Bounds kept: a slot from a list, min 999999; the constant view's offset, min 2147483584; table 1 +0x40's
// offset, 100 s6 + 4 c (s6 not bounded in the listing), the wrap test and min 2147483584; the typed buffer's
// element 2 s9 + gid, min 134217727.
//
// Not established:
// - The console's v_rcp_iflag_f32 (0x54) is an approximation; here a division. The corrections (0x88-0xbc)
//   make the quotient exact for s10 != 0; for s10 == 0 the result is the host's conversion of +inf.
// - The typed buffer is read as the translation types it, RWBuffer<float4>, the word as the bits of x.
// - Not compiled or run when written: check it with the build (dxc, validated) and against the translation on
//   a captured frame before shipping.

cbuffer UserData : register(b0, space0) { uint4 ud[2]; };   // ud[1].x table 0 (dword 4), .y table 1 (dword 5), .z Other(260)

ByteAddressBuffer table_lists : register(t252, space1);
ByteAddressBuffer view_shifts : register(t253, space1);

static const uint NULL_SLOT = 999999u;
static const uint HEAP_VIEW_SLOT = 606783u;
static const uint MAX_BYTE = 2147483584u;
static const uint MAX_ELEMENT = 134217727u;
static const uint CLASSES = 25u;

groupshared uint totals[CLASSES];

// The heap slot of the list entry for byte b of a table (its user-data dword's value).
uint list_word(uint table, uint b) { return table_lists.Load(((table + b) >> 5u) << 2u); }
// The bytes the raw view at slot e begins before the title's view.
uint view_shift(uint e) { return view_shifts.Load(min(e, 2097151u) << 2u); }

// n / d and n % d as the console divides (0x4c-0xbc): the reciprocal of d scaled, one step, the quotient and
// two corrections (as b8f3f7979d6bbc50's).
void divide(uint n, uint d, out uint q, out uint r)
{
    float rd = 1.0f / float(d);
    float rds = 4294966784.0f * rd;
    uint e = uint(rds);
    q = uint((uint64_t(n) * uint64_t(e + uint((uint64_t(e) * uint64_t((0u - d) * e)) >> 32ull))) >> 32ull);
    r = n - q * d;
    if (d <= r) { r -= d; q += 1u; }
    if (d <= r) { r -= d; q += 1u; }
}

// The first class of a word whose bit 0 is set (0x158-0x1dc).
uint rt_class0(uint word)
{
    uint b10 = (word >> 10u) & 1u;
    bool b11 = ((word >> 11u) & 1u) != 0u;
    if ((word & 2u) == 0u)
    {
        if ((word & 0x8000u) == 0u)
            return b11 ? (b10 != 0u ? 15u : 10u) : (b10 != 0u ? 6u : 1u);
        return b11 ? (16u | b10) : (7u + b10);
    }
    return b11 ? ((b10 << 2u) | 9u) : (b10 << 2u);
}

// The second class (0x1e4-0x248): flags = dword 0 of table 1 +0x60's constants (s8).
uint rt_class1(uint word, uint flags)
{
    int level = int((flags >> 22u) & 3u);
    bool less = ((word >> 6u) & 1u) != 0u && ((flags >> 18u) & 1u) != 0u;
    int c = less ? max(level - 1, 0) : level;
    if (((flags >> 7u) & 1u) != 0u)
        c = min(int((word >> 4u) & 1u) + int((word >> 5u) & 1u) + c, 2);
    return uint(c + 22);
}

// Whether the tile gid is live (0xc4-0x130), and its word.
bool tile(uint gid, uint width, uint count, float edge_x, float edge_y)
{
    uint x, y;
    divide(gid, width, y, x);
    return edge_x > float(x << 4u) && edge_y > float(y << 4u) && gid < count;
}

[numthreads(1024, 1, 1)]
[WaveSize(32)]
void main(uint3 group_id : SV_GroupID, uint t : SV_GroupIndex)
{
    uint4 u = ud[1u];
    uint table0 = u.x;
    uint table1 = u.y;
    uint group = group_id.x + u.z;              // s6
    uint gid = (group << 10u) + t;              // 0x24

    // 0x34-0x40: table 1 +0x60, constants: s8 = .x (the flags), s9 = .y (the count), s10 = .z (tiles in a row).
    uint ce = list_word(table1, 96u);
    bool ce_heap = (ce >> 31u) != 0u;
    ByteAddressBuffer cv = ResourceDescriptorHeap[min(ce_heap ? HEAP_VIEW_SLOT : ce, NULL_SLOT)];
    uint4 k = cv.Load4(min(ce_heap ? (ce << 4u) : 0u, MAX_BYTE));
    uint flags = k.x;
    uint count = k.y;
    uint width = k.z;

    // 0x2c, 0xc4: table 1 +0x0, the floats at bytes 68 and 72.
    uint se = list_word(table1, 0u);
    uint ss = view_shift(se);
    ByteAddressBuffer sv = ResourceDescriptorHeap[min(se, NULL_SLOT)];
    float edge_x = asfloat(sv.Load(68u + ss));
    float edge_y = asfloat(sv.Load(72u + ss));

    bool live = tile(gid, width, count, edge_x, edge_y);
    bool live0 = tile(group << 10u, width, count, edge_x, edge_y);   // the console's thread 0

    // 0x118, 0x128: the word, element 2 s9 + gid of table 0 +0x780's typed buffer.
    uint mask = 0u;
    if (live)
    {
        RWBuffer<float4> words = ResourceDescriptorHeap[min(list_word(table0, 1920u), NULL_SLOT)];
        uint word = asuint(words[min((count << 1u) + gid, MAX_ELEMENT)].x);
        if ((word & 1u) != 0u)                  // 0x150
            mask = ((1u << rt_class0(word)) | (1u << rt_class1(word, flags))) & ((1u << CLASSES) - 1u);
    }

    // 0x27c-0xf20: the totals cleared when thread 0 is live (one thread a class).
    if (live0 && t < CLASSES)
        totals[t] = 0u;
    GroupMemoryBarrierWithGroupSync();

    // 0xf38-0xf94 and 0xfac-0x1018: the wave's count of its lanes in each class it has, into the class's total.
    uint any = WaveActiveBitOr(mask);
    while (any != 0u)
    {
        uint c = firstbitlow(any);
        any &= any - 1u;
        uint n = WaveActiveCountBits((mask >> c) & 1u);
        if (WaveIsFirstLane())
            InterlockedAdd(totals[c], n);
    }
    GroupMemoryBarrierWithGroupSync();

    // 0x102c-0x1228: thread 0, if live, stores the 25 totals at element s6 of table 1 +0x40 (stride 100).
    if (live0 && t < CLASSES)
    {
        uint be = list_word(table1, 64u);
        uint bs = view_shift(be);
        RWByteAddressBuffer bv = ResourceDescriptorHeap[min(be, NULL_SLOT)];
        uint off = group * 100u + (t << 2u);
        uint off_s = off + bs;
        bv.Store(min(off_s < bs ? off : off_s, MAX_BYTE), totals[t]);
    }
}
