// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License along
// with this program; if not, write to the Free Software Foundation, Inc.,
// 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.

#pragma once

// A render target read back as a texture with another texel size (RGBA16F drawn, RGBA8 sampled: the
// game packs several values in one pixel and takes them apart again). The bytes stay, the pixels
// around them change. Also compiled by .ci/tests/surface_cast.mm.

#include <cstdint>

namespace renderer::metal {

struct SurfaceCast {
    // bytes per pixel of the render target and of the texture: 1, 2, 4, 8 or 16, never the same
    uint32_t source_bytes;
    uint32_t target_bytes;
    // where the texture starts in the render target, in the game's own pixels
    uint32_t start_byte;
    uint32_t start_row;
    // resolution multiplier: one of the game's pixels is scale x scale of ours
    float scale;
    uint32_t source_width;
    uint32_t source_height;
    uint32_t unused = 0;
};

// Above the game's resolution the pixels are not simply neighbours any more: each one is looked up as
// the game addresses it, then at the same place inside that pixel.
inline constexpr const char *surface_cast_source = R"(
#include <metal_stdlib>
using namespace metal;

struct SurfaceCast {
    uint source_bytes;
    uint target_bytes;
    uint start_byte;
    uint start_row;
    float scale;
    uint source_width;
    uint source_height;
    uint unused;
};

kernel void cast_surface(texture2d<uint, access::read> source [[texture(0)]],
    texture2d<uint, access::write> target [[texture(1)]],
    constant SurfaceCast &cast [[buffer(0)]],
    uint2 position [[thread_position_in_grid]]) {
    const float2 centre = float2(position) + 0.5;
    const uint2 pixel = uint2(centre / cast.scale);
    const float2 inside = centre - float2(pixel) * cast.scale;
    const uint first_byte = cast.start_byte + pixel.x * cast.target_bytes;
    const uint row = min(uint(float(cast.start_row + pixel.y) * cast.scale + inside.y), cast.source_height - 1);

    uint4 result = uint4(0);
    const uint pieces = max(cast.target_bytes / cast.source_bytes, 1u);
    for (uint piece = 0; piece < pieces; piece++) {
        const uint byte = first_byte + piece * cast.source_bytes;
        const uint column = uint(float(byte / cast.source_bytes) * cast.scale + inside.x);
        if (column >= cast.source_width)
            continue;
        const uint4 texel = source.read(uint2(column, row));
        const uint bytes = min(cast.source_bytes, cast.target_bytes);
        const uint from = byte % cast.source_bytes;
        const uint to = piece * cast.source_bytes;
        if (bytes >= 4) {
            for (uint word = 0; word < bytes / 4; word++)
                result[to / 4 + word] = texel[from / 4 + word];
        } else {
            const uint value = (texel[from / 4] >> ((from % 4) * 8)) & ((1u << (bytes * 8)) - 1);
            result[to / 4] |= value << ((to % 4) * 8);
        }
    }
    target.write(result, position);
}
)";

} // namespace renderer::metal
