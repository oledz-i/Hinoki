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

#include <mem/block.h>
#include <mem/util.h>

#include <functional>

struct MemState;

using AccessViolationHandler = std::function<bool(uint8_t *addr, bool write)>;

constexpr Address user_main_memory_start = 0x80000000U;

// Permission when protecting a memory range
// Note: WriteOnly is actually not supported (ReadWrite used instead)
enum struct MemPerm {
    None = 0,
    ReadOnly = 1 << 0,
    WriteOnly = 1 << 1,
    ReadWrite = ReadOnly | WriteOnly
};

constexpr MemPerm most_restrictive_perm(MemPerm a, MemPerm b) {
    if (a == MemPerm::None || b == MemPerm::None)
        return MemPerm::None;
    if (a == MemPerm::ReadOnly || b == MemPerm::ReadOnly)
        return MemPerm::ReadOnly;
    if (a == MemPerm::WriteOnly || b == MemPerm::WriteOnly)
        return MemPerm::WriteOnly;
    return MemPerm::ReadWrite;
}

// Reserves the guest address space early, before other large mappings (such as the iOS JIT region
// pool) can fragment it; the next init() adopts it. From Tsubomi by 125hz.
bool prereserve_guest_memory();
// iOS RAM helpers: backs part of a reserved, inaccessible host range with memory from elsewhere and
// returns how many bytes (from the start of the range) it backed. init() offers it the guest's main
// RAM, CDRAM and uncached ranges; `last` marks the final range of a boot.
using GuestBackingProvider = uint64_t (*)(void *host, uint64_t size, bool last);
void set_guest_backing_provider(GuestBackingProvider provider);
// Runs `fn(host, size)` with the guest allocator held, if no page of [address, address + size) is allocated
// (iOS RAM helpers lending more memory under pressure: nothing of the game's can be in the way). Returns
// what fn returned, false when the range is in use.
bool with_unallocated_range(MemState &state, Address address, uint64_t size, const std::function<bool(uint8_t *, uint64_t)> &fn);
bool init(MemState &state, const bool use_page_table);
void deinit_mem(MemState &state);
Address alloc(MemState &state, uint32_t size, const char *name, Address start_addr = user_main_memory_start);
Address alloc_aligned(MemState &state, uint32_t size, const char *name, unsigned int alignment, Address start_addr = user_main_memory_start);
void protect_inner(MemState &state, Address addr, uint32_t size, const MemPerm perm);
void unprotect_inner(MemState &state, Address addr, uint32_t size);
bool add_protect(MemState &state, Address addr, const uint32_t size, const MemPerm perm, const ProtectCallback &callback);
void open_access_parent_protect_segment(MemState &state, Address addr);
void close_access_parent_protect_segment(MemState &state, Address addr);
void add_external_mapping(MemState &mem, Address addr, uint32_t size, uint8_t *addr_ptr);
void remove_external_mapping(MemState &mem, uint8_t *addr_ptr, uint32_t size);
bool is_protecting(MemState &state, Address addr, MemPerm *perm = nullptr);
bool is_valid_addr(const MemState &state, Address addr);
bool is_valid_addr_range(const MemState &state, Address start, Address end);
// Whether size bytes from start are all allocated (from Vita3K-nx)
bool is_valid_addr_range_size(const MemState &state, Address start, uint64_t size);
bool handle_access_violation(MemState &state, uint8_t *addr, bool write) noexcept;
#if defined(VITA3K_PLATFORM_IOS)
// A bad access by JIT code with fastmem (Dynarmic's fault handler asks first): what to do with it
enum : int {
    JIT_FAULT_USE_CALLBACKS = 0, // memory the game never allocated: the memory callbacks answer
    JIT_FAULT_RETRY = 1, // a protected page, now unprotected: run the access again
    JIT_FAULT_PASS_ON = 2, // nothing to do here: the app's fault handler reports it
};
int classify_jit_fault(void *host_address, bool write) noexcept;
#endif
// The fault that raised a crash-report trap on this thread. The host address may be zero.
bool last_unhandled_access(uintptr_t &host_address, uint32_t &guest_address, bool &write) noexcept;
// The code that made that access (its PC and return address; 0 where unknown) and the signal's si_code
void last_unhandled_code(uintptr_t &pc, uintptr_t &lr, int &si_code) noexcept;
Block alloc_block(MemState &mem, uint32_t size, const char *name, Address start_addr = user_main_memory_start);
Address alloc_at(MemState &state, Address address, uint32_t size, const char *name);
Address try_alloc_at(MemState &state, Address address, uint32_t size, const char *name);
void free(MemState &state, Address address);
uint32_t mem_available(MemState &state);
const char *mem_name(Address address, MemState &state);
