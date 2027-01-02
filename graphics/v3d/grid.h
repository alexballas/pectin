#pragma once

#include <stdint.h>

// V3D 7.1 render-list coordinates are byte-sized. Try both orientations
// before increasing the area. A 30x17 frame fits 255 groups of 2x1 tiles
// but needs 270 groups of 1x2 tiles.
typedef struct {
    uint32_t width, height;   // tiles in one supertile
    uint32_t columns, rows;   // supertiles in the frame
} PectinGrid;

static inline PectinGrid pectin_grid(uint32_t x, uint32_t y, uint32_t budget) {
    for (uint32_t side = 1; ; ++side) {
        const uint32_t columns = (x + side - 1) / side;
        const uint32_t rows = (y + side - 1) / side;
        if (columns <= 255 && rows <= 255 && columns * rows <= budget)
            return (PectinGrid){ side, side, columns, rows };
        const uint32_t shorter = (y + side) / (side + 1);
        if (columns <= 255 && shorter <= 255 && columns * shorter <= budget)
            return (PectinGrid){ side, side + 1, columns, shorter };
        const uint32_t narrower = (x + side) / (side + 1);
        if (narrower <= 255 && rows <= 255 && narrower * rows <= budget)
            return (PectinGrid){ side + 1, side, narrower, rows };
    }
}
