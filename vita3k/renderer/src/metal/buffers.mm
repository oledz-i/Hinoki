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

#include "metal_impl.h"

#include <util/align.h>
#include <util/log.h>
#include <util/gpu_memory.h>

#include <cstring>

namespace renderer::metal {

static constexpr MTLResourceOptions shared_options = MTLResourceStorageModeShared | MTLResourceCPUCacheModeWriteCombined;

void TransientBuffers::init(id<MTLDevice> new_device) {
    device = new_device;
    ring = [device newBufferWithLength:RING_SIZE options:shared_options];
    if (!ring)
        LOG_ERROR("Metal: could not allocate the draw data ring ({} MiB)", RING_SIZE >> 20);
    head = 0;
    committed = 0;
    done = std::make_shared<std::atomic<uint64_t>>(0);
    spares = std::make_shared<SpareChunks>();
}

Allocation TransientBuffers::allocate(uint32_t size, uint32_t alignment) {
    Allocation result;
    if (size == 0)
        size = 4;

    // Out of ring space: sub-allocated from a chunk of its own, given back with the command buffer
    // that uses it (one buffer per allocation cost a Metal allocation per draw)
    const auto make_own = [&]() {
        uint64_t offset = align(static_cast<uint64_t>(chunk_used), static_cast<uint64_t>(alignment));
        if (!chunk || offset + size > chunk.length) {
            chunk = nil;
            if (size <= CHUNK_SIZE) {
                std::lock_guard lock(spares->mutex);
                if (spares->count) {
                    chunk = spares->buffers[--spares->count];
                    spares->buffers[spares->count] = nil;
                }
            }
            if (!chunk)
                chunk = [device newBufferWithLength:std::max<NSUInteger>(CHUNK_SIZE, size) options:shared_options];
            if (!chunk) {
                LOG_ERROR("Metal: could not allocate {} bytes for draw data", size);
                return;
            }
            overflow.push_back(chunk);
            offset = 0;
        }
        chunk_used = offset + size;
        result.buffer = chunk;
        result.offset = static_cast<uint32_t>(offset);
        result.data = static_cast<uint8_t *>(chunk.contents) + offset;
    };

    if (!ring || size > RING_SIZE / 4) {
        make_own();
        return result;
    }

    uint64_t position = head % RING_SIZE;
    uint64_t start = align(position, static_cast<uint64_t>(alignment));
    uint64_t skipped = start - position;
    if (start + size > RING_SIZE) {
        // wrap: the end of the ring is skipped
        skipped = RING_SIZE - position;
        start = 0;
    }
    const uint64_t new_head = head + skipped + size;

    if (new_head - done->load(std::memory_order_acquire) > RING_SIZE) {
        // the GPU still reads the part of the ring this would overwrite: no waiting for it (that
        // stalled the render thread), the data goes to a chunk of its own
        LOG_INFO_ONCE("Metal: the draw data ring is in use by the GPU, using extra chunks");
        make_own();
        return result;
    }

    head = new_head;
    result.buffer = ring;
    result.offset = static_cast<uint32_t>(start);
    result.data = static_cast<uint8_t *>(ring.contents) + start;
    return result;
}

Allocation TransientBuffers::upload(const void *data, uint32_t size, uint32_t alignment) {
    Allocation result = allocate(size, alignment);
    if (result.data && data && size)
        memcpy(result.data, data, size);
    return result;
}

void TransientBuffers::attach(id<MTLCommandBuffer> command_buffer) {
    committed = head;
    const uint64_t position = head;
    auto finished = done;
    // Only a command buffer which spilled or saw pressure needs the pool.
    auto pool = (!overflow.empty() || gpu_memory::low_headroom().load(std::memory_order_relaxed)) ? spares : nullptr;
    __block std::vector<id<MTLBuffer>> own = std::move(overflow);
    overflow.clear();
    // the chunk belongs to this command buffer now
    chunk = nil;
    chunk_used = 0;
    [command_buffer addCompletedHandler:^(id<MTLCommandBuffer>) {
        uint64_t previous = finished->load(std::memory_order_relaxed);
        while (previous < position && !finished->compare_exchange_weak(previous, position, std::memory_order_release))
            ;
        if (pool) {
            std::lock_guard lock(pool->mutex);
            if (gpu_memory::low_headroom().load(std::memory_order_relaxed)) {
                pool->buffers = {};
                pool->count = 0;
            } else {
                for (id<MTLBuffer> buffer : own) {
                    if (pool->count == pool->buffers.size())
                        break;
                    if (buffer.length == CHUNK_SIZE)
                        pool->buffers[pool->count++] = buffer;
                }
            }
        }
        own.clear();
    }];
}

void TransientBuffers::cleanup() {
    spares.reset();
    ring = nil;
    chunk = nil;
    chunk_used = 0;
    overflow.clear();
}

} // namespace renderer::metal
