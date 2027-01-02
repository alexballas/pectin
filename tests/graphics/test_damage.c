#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <pthread.h>
#define os_unfair_lock pthread_mutex_t
#define OS_UNFAIR_LOCK_INIT PTHREAD_MUTEX_INITIALIZER
#define os_unfair_lock_lock pthread_mutex_lock
#define os_unfair_lock_unlock pthread_mutex_unlock
#include "../../graphics/compositor/stage_damage.inc"

static void scaled_bounds(int w, int h) {
    int clip[4], boxes[2][4] = {{0, 0, 1, 1}, {w - 1, h - 1, w, h}};
    assert(!rv_sd_scaled_bounds(boxes, -1, w, h, 800, 480, clip));
    assert(!rv_sd_scaled_bounds(boxes, 2, w, h, 800, 480, clip));
    assert(rv_sd_scaled_bounds(boxes, 1, w, h, 800, 480, clip));
    assert(!clip[0] && !clip[1]);
    assert(rv_sd_scaled_bounds(boxes + 1, 1, w, h, 800, 480, clip));
    assert(clip[2] == 800 && clip[3] == 480);
    // Changing either bilinear tap of any pixel must include that pixel.
    for (int axis = 0; axis < 2; ++axis) {
        const int src = axis ? h : w, dst = axis ? 480 : 800;
        for (int i = 0; i < dst; ++i) {
            int tap = ((2 * i + 1) * src - dst) / (2 * dst);
            for (int j = tap; j <= tap + 1 && j < src; ++j) {
                boxes[0][axis] = j;
                boxes[0][axis + 2] = j + 1;
                assert(rv_sd_scaled_bounds(boxes, 1, w, h, 800, 480, clip));
                assert(clip[axis] <= i && i < clip[axis + 2]);
            }
        }
    }
}

int main(void) {
    // At 1920x1080 the last row of the supertile grid is clipped. Include
    // a horizontal run across two mask words, preserving the holes.
    int rects[RV_SD_MAX_RECTS][4];
    const uint32_t bits[8] = {1u | (1u << 31), 1u, [7] = 1u << 30};
    assert(rv_sd_take(2, 1920, 1080, 7, 0, rects) == -1);
    for (int pass = 0; pass < 2; ++pass) {
        rv_sd_tiles(2, 1920, 1080, 128, 64, bits);
        assert(rv_sd_take(2, 1920, 1080, 7, 0, rects) == 3);
        assert(rects[0][0] == 0 && rects[0][1] == 0 && rects[0][2] == 128 && rects[0][3] == 64);
        assert(rects[1][0] == 128 && rects[1][1] == 128 && rects[1][2] == 384 && rects[1][3] == 192);
        assert(rects[2][0] == 1792 && rects[2][1] == 1024 && rects[2][2] == 1920 && rects[2][3] == 1080);
    }
    rv_sd_tiles(2, 1920, 1080, 64, 64, bits);   // too many tiles
    assert(rv_sd_take(2, 1920, 1080, 7, 0, rects) == -1);
    rv_sd_tiles(2, 1920, 1080, 128, 64, bits);
    rv_sd_region(2, 1920, 1080, 0, 0, 0, 0);   // failed after submission
    assert(rv_sd_take(2, 1920, 1080, 7, 0, rects) == -1);
    // The source grid need not line up with the 128x64 staging cells.
    // Combine its damage with a previous draw, rounding out on all sides.
    rv_sd_region(2, 1920, 1080, 0, 64, 128, 192);
    rv_sd_tiles(2, 1920, 1080, 192, 96, (uint32_t[8]){1u << 11});
    assert(rv_sd_take(2, 1920, 1080, 7, 0, rects) == 1);
    assert(rects[0][0] == 0 && rects[0][1] == 64 && rects[0][2] == 384 && rects[0][3] == 192);
    // A checkerboard exceeds the rectangle limit and must force a full copy.
    uint32_t alternating[8];
    for (unsigned i = 0; i < 8; ++i) alternating[i] = 0x55555555;
    rv_sd_tiles(2, 1920, 1080, 128, 64, alternating);
    assert(rv_sd_take(2, 1920, 1080, 7, 0, rects) == -1);
    assert(rv_sd_take(2, 1920, 1080, 7, 0, rects) == 0);
    scaled_bounds(1000, 600);
    scaled_bounds(1024, 614);
    scaled_bounds(1120, 672);
    scaled_bounds(1200, 720);
    scaled_bounds(1280, 768);
    int boxes[RV_SD_MAX_RECTS][4];
    const unsigned w = 4096, h = 2160;
    assert(rv_sd_take(1, w, h, 5, 0, boxes) == -1);
    assert(rv_sd_take(1, w, h, 5, 0, boxes) == 0);
    rv_sd_region(1, w, h, 4095, 2159, w, h);
    rv_sd_region(1, w, h, 0, 0, w, 64);
    assert(rv_sd_take(1, w, h, 5, 0, boxes) == 2);
    assert(boxes[0][0] == 0 && boxes[0][2] == w && boxes[0][3] == 64);
    assert(boxes[1][0] == 3968 && boxes[1][1] == 2112 && boxes[1][2] == w && boxes[1][3] == h);

    const float tri[] = {4,4, 28,4, 4,28};
    rv_sd_draw(1, w, h, tri, 2, NULL, 3, 0, 0, 0, w, h);
    for (int pass = 0; pass < 2; ++pass) {
        // A conversion may consume damage between submission and completion.
        rv_sd_region(1, w, h, 128, 0, 256, 64);
        assert(rv_sd_take(1, w, h, 5, 0, boxes) == 1);
        assert(boxes[0][0] == pass * 128 && boxes[0][2] == 256);
    }
    rv_sd_region(1, w, h, 0, 0, w+1, 1);
    assert(rv_sd_take(1, w, h, 5, 0, boxes) == -1);
    rv_sd_region(1, w, h, 0, 0, 0, 0);
    assert(rv_sd_take(1, w, h, 5, 0, boxes) == -1);
    rv_sd_region(1, w-1, h, 0, 0, 1, 1);
    assert(rv_sd_take(1, w, h, 5, 0, boxes) == -1);
    rv_sd_break(1);
    assert(rv_sd_take(1, w, h, 5, 0, boxes) == -1);
    assert(rv_sd_take(1, w, h, 6, 0, boxes) == -1);
    assert(rv_sd_take(1, w, h, 6, 1, boxes) == -1);
    assert(rv_sd_take(1, w/2, h, 6, 0, boxes) == -1);
    puts("PASS scanout damage");
}
