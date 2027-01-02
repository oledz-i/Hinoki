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

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <Windows.h>
#include <io.h>
#else
#define _FILE_OFFSET_BITS 64
#include <cstdio>
#include <sys/types.h>
#include <unistd.h>
#endif

#include <io/state.h>

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <vector>

static const uint32_t page_size = []() -> uint32_t {
#ifdef _WIN32
    SYSTEM_INFO system_info = {};
    GetSystemInfo(&system_info);
    return system_info.dwPageSize;
#else
    return static_cast<uint32_t>(sysconf(_SC_PAGESIZE));
#endif
}();

// we are filling this buffer this data, why would we have to touch some parts before ?
// that's because host io does not work well with memory trapping and read-only buffer
// so rewrite 1 byte of every page with its own value to trigger all possible pagefaults in this range
// todo: call a mem function to check this instead
static void make_writable(volatile uint8_t *data, const size_t size) {
    for (size_t i = 0; i < size; i += page_size)
        data[i] = data[i];
    data[size - 1] = data[size - 1];
}

SceOff FileStats::read(void *input_data, const int element_size, const SceSize element_count) const {
    if (!wrapped_file)
        return -1;

    if (element_size == 0 || element_count == 0)
        return 0;

    FILE *const file = wrapped_file.get();
    auto *const out = static_cast<uint8_t *>(input_data);
    const size_t total = static_cast<size_t>(element_size) * element_count;
    size_t done = 0;
    // The renderer can protect a page again between the touch and the read (it has just uploaded a texture from
    // it): the host then refuses the address, and the game got half a file. Touch the rest and go on.
    for (int attempt = 0; attempt < 16; attempt++) {
        make_writable(out + done, total - done);
        errno = 0;
        done += fread(out + done, 1, total - done, file);
        if (done == total || !ferror(file) || errno != EFAULT)
            break;
        clearerr(file);
    }

    return static_cast<SceOff>(done / element_size);
}

SceOff FileStats::write(const void *data, const SceSize size, const int count) const {
    if (!can_write_file())
        return -1;

    if (size == 0 || count <= 0)
        return 0;

    // Through a buffer of ours: the data can sit in a page the renderer protects (a screenshot in a save), which the
    // host refuses to read from, while a copy made here faults and is let through (seen by Vita3K-Plus in a save)
    thread_local std::vector<uint8_t> copy;
    constexpr size_t COPY_SIZE = 256 * 1024;
    const auto *const in = static_cast<const uint8_t *>(data);
    const size_t total = static_cast<size_t>(size) * count;
    copy.resize(std::min(total, COPY_SIZE));
    size_t done = 0;
    while (done < total) {
        const size_t part = std::min(total - done, copy.size());
        std::memcpy(copy.data(), in + done, part);
        const size_t written = fwrite(copy.data(), 1, part, get_file_pointer());
        done += written;
        if (written != part)
            break;
    }

    return static_cast<SceOff>(done / size);
}

int FileStats::truncate(const SceSize size) const {
#ifdef _WIN32
    return _chsize_s(_fileno(get_file_pointer()), size);
#else
    return ftruncate(fileno(get_file_pointer()), size);
#endif
}

bool FileStats::seek(const SceOff offset, const SceIoSeekMode seek_mode) const {
    if (!wrapped_file)
        return false;

    auto base = SEEK_SET;
    switch (seek_mode) {
    case SCE_SEEK_SET:
        base = SEEK_SET;
        break;
    case SCE_SEEK_CUR:
        base = SEEK_CUR;
        break;
    case SCE_SEEK_END:
        base = SEEK_END;
        break;
    default:
        return false;
    }

#ifdef _WIN32
    return _fseeki64(wrapped_file.get(), offset, base) == 0;
#else
    return fseeko(wrapped_file.get(), offset, base) == 0;
#endif
}

SceOff FileStats::tell() const {
    if (!wrapped_file)
        return -1;

#ifdef _WIN32
    return _ftelli64(wrapped_file.get());
#else
    return ftello(wrapped_file.get());
#endif
}
