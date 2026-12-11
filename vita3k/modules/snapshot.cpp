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

// Save states: the HLE modules' host state other than GXM (see modules/snapshot.h)

#include <modules/snapshot.h>

#include <audio/state.h>
#include <config/state.h>
#include <ctrl/state.h>
#include <dialog/state.h>
#include <display/state.h>
#include <emuenv/state.h>
#include <ime/state.h>
#include <io/functions.h>
#include <io/state.h>
#include <kernel/state.h>
#include <motion/state.h>
#include <net/state.h>
#include <ngs/snapshot.h>
#include <ngs/state.h>
#include <rtc/rtc.h>
#include <touch/state.h>
#include <util/log.h>
#include <util/state_stream.h>

#include <cstring>

namespace modules_snapshot {

namespace {

constexpr uint32_t MODULES_SNAPSHOT_VERSION = 5;

void save_audio(EmuEnvState &emuenv, state::Writer &out) {
    AudioState &audio = emuenv.audio;
    const std::lock_guard<std::mutex> lock(audio.mutex);
    out.i32(audio.next_port_id);
    out.count(audio.out_ports.size());
    for (const auto &[id, port] : audio.out_ports) {
        out.i32(id);
        out.i32(port->type);
        out.i32(port->len);
        out.i32(port->freq);
        out.i32(port->mode);
        out.i32(port->left_channel_volume);
        out.i32(port->right_channel_volume);
        out.f32(port->volume);
    }
}

bool load_audio(EmuEnvState &emuenv, state::Reader &in) {
    AudioState &audio = emuenv.audio;
    const int next_port_id = in.i32();
    const uint32_t count = static_cast<uint32_t>(in.count(32));
    std::map<int, AudioOutPortPtr> ports;
    for (uint32_t i = 0; i < count && in.ok(); i++) {
        const int id = in.i32();
        const int type = in.i32();
        const int len = in.i32();
        const int freq = in.i32();
        const int mode = in.i32();
        const int left = in.i32();
        const int right = in.i32();
        const float volume = in.f32();
        if (!in.ok())
            break;
        // The port opens again (its queued sound is gone: a short silence at most)
        AudioOutPortPtr port = audio.open_port(mode == 0 ? 1 : 2, freq, len);
        if (!port) {
            LOG_WARN("Save state: audio port {} could not be opened again", id);
            continue;
        }
        port->type = type;
        port->len = len;
        port->freq = freq;
        port->mode = mode;
        port->left_channel_volume = left;
        port->right_channel_volume = right;
        audio.set_volume(*port, volume);
        ports[id] = port;
    }
    const std::lock_guard<std::mutex> lock(audio.mutex);
    audio.next_port_id = next_port_id;
    audio.out_ports = std::move(ports);
    return in.ok();
}

void save_display(EmuEnvState &emuenv, state::Writer &out) {
    DisplayState &display = emuenv.display;
    out.u64(display.vblank_count.load());
    out.u64(display.last_setframe_vblank_count.load());
    {
        const std::lock_guard<std::mutex> lock(display.display_info_mutex);
        out.pod(display.sce_frame);
        out.pod(display.next_rendered_frame);
    }
    out.u32(display.current_sync_object.load());
    out.count(display.vblank_callbacks.size());
    for (const auto &[uid, cb] : display.vblank_callbacks)
        out.i32(uid);
}

bool load_display(EmuEnvState &emuenv, state::Reader &in) {
    DisplayState &display = emuenv.display;
    display.vblank_count = in.u64();
    display.last_setframe_vblank_count = in.u64();
    {
        const std::lock_guard<std::mutex> lock(display.display_info_mutex);
        in.pod(display.sce_frame);
        in.pod(display.next_rendered_frame);
    }
    display.current_sync_object = in.u32();
    const uint32_t count = static_cast<uint32_t>(in.count(4));
    const std::lock_guard<std::mutex> lock(display.mutex);
    display.vblank_callbacks.clear();
    for (uint32_t i = 0; i < count && in.ok(); i++) {
        const SceUID uid = in.i32();
        if (const CallbackPtr cb = emuenv.kernel.objects.find<Callback>(uid))
            display.vblank_callbacks[uid] = cb;
    }
    return in.ok();
}

void save_input(EmuEnvState &emuenv, state::Writer &out) {
    CtrlState &ctrl = emuenv.ctrl;
    {
        const std::lock_guard<std::mutex> lock(ctrl.mutex);
        out.u32(static_cast<uint32_t>(ctrl.input_mode));
        out.u32(static_cast<uint32_t>(ctrl.input_mode_ext));
        for (const uint64_t vcount : ctrl.last_vcount)
            out.u64(vcount);
    }
    TouchState &touch = emuenv.touch;
    for (const auto mode : touch.touch_mode)
        out.u32(static_cast<uint32_t>(mode));
    for (const uint64_t vcount : touch.last_vcount)
        out.u64(vcount);
    for (const bool enabled : touch.force_touch_enabled)
        out.b(enabled);
    emuenv.motion.save_snapshot(out);
}

bool load_input(EmuEnvState &emuenv, state::Reader &in, bool has_motion_and_pressure) {
    CtrlState &ctrl = emuenv.ctrl;
    {
        const std::lock_guard<std::mutex> lock(ctrl.mutex);
        ctrl.input_mode = static_cast<SceCtrlPadInputMode>(in.u32());
        ctrl.input_mode_ext = static_cast<SceCtrlPadInputMode>(in.u32());
        for (uint64_t &vcount : ctrl.last_vcount)
            vcount = in.u64();
    }
    TouchState &touch = emuenv.touch;
    for (auto &mode : touch.touch_mode)
        mode = static_cast<SceTouchSamplingState>(in.u32());
    for (uint64_t &vcount : touch.last_vcount)
        vcount = in.u64();
    if (!in.ok())
        return false;
    if (!has_motion_and_pressure) {
        const auto process_time = emuenv.kernel.process_time_at(rtc_get_ticks(0));
        emuenv.motion.load_legacy_snapshot(emuenv.display.vblank_count.load(), process_time);
        return true;
    }
    for (bool &enabled : touch.force_touch_enabled)
        enabled = in.b();
    return emuenv.motion.load_snapshot(in);
}

// An offline title can leave UDP sockets and epoll handles open for its entire session.
bool idle_socket(const SocketPtr &socket, SceNetSockaddrIn &local) {
    const auto posix = std::dynamic_pointer_cast<PosixSocket>(socket);
    if (!posix || socket->sce_domain != SCE_NET_AF_INET || socket->snapshot_unsupported_option || posix->is_aborted
        || (socket->sce_type != SCE_NET_SOCK_DGRAM && socket->sce_type != SCE_NET_SOCK_STREAM
            && socket->sce_type != SCE_NET_SOCK_DGRAM_P2P && socket->sce_type != SCE_NET_SOCK_STREAM_P2P))
        return false;
    const auto p2p = std::dynamic_pointer_cast<P2PSocket>(socket);
    if (p2p && (p2p->relay || p2p->relay_pending || p2p->relay_bound || p2p->relay_has_peer || p2p->listening))
        return false;

    SceNetSockaddrIn peer{};
    unsigned int size = sizeof(peer);
    if (posix->get_peer_address(reinterpret_cast<SceNetSockaddr *>(&peer), &size) != SCE_NET_ERROR_ENOTCONN)
        return false;
    size = sizeof(local);
    if (posix->get_socket_address(reinterpret_cast<SceNetSockaddr *>(&local), &size) != 0)
        return false;
    if (!local.sin_port)
        return true;
    if ((socket->sce_type != SCE_NET_SOCK_DGRAM && socket->sce_type != SCE_NET_SOCK_DGRAM_P2P)
        || static_cast<uint64_t>(posix->sock) >= FD_SETSIZE)
        return false;

    // Read readiness includes zero-byte datagrams. No host packets are consumed while checking.
    fd_set incoming;
    FD_ZERO(&incoming);
    FD_SET(posix->sock, &incoming);
    timeval now{};
    return select(static_cast<int>(posix->sock) + 1, &incoming, nullptr, nullptr, &now) == 0;
}

void save_net(EmuEnvState &emuenv, state::Writer &out) {
    out.b(emuenv.net.inited);
    out.i32(emuenv.net.state);
    out.b(emuenv.netctl.inited);
    for (const auto &callback : emuenv.netctl.callbacks)
        out.pod(callback);
    for (const auto &callback : emuenv.netctl.adhocCallbacks)
        out.pod(callback);

    const NetState &net = emuenv.net;
    out.i32(net.next_id);
    out.i32(net.next_epoll_id);
    out.i32(net.resolver_id);
    out.count(net.socks.size());
    for (const auto &[id, socket] : net.socks) {
        SceNetSockaddrIn local{};
        idle_socket(socket, local);
        out.i32(id);
        out.i32(socket->sce_type);
        out.i32(socket->sce_protocol);
        out.pod(local);
        out.count(socket->snapshot_options.size());
        for (const auto &[key, value] : socket->snapshot_options) {
            out.i32(key.first);
            out.i32(key.second);
            out.bytes(value);
        }
    }
    out.count(net.epolls.size());
    for (const auto &[id, epoll] : net.epolls) {
        out.i32(id);
        out.count(epoll->eventEntries.size());
        for (const auto &[socket, event] : epoll->eventEntries) {
            out.i32(socket);
            out.u32(event.events);
            out.pod(event.data);
        }
    }
}

bool load_net_sockets(NetState &net, state::Reader &in) {
    net.next_id = in.i32();
    net.next_epoll_id = in.i32();
    net.resolver_id = in.i32();
    const auto socket_count = in.count(12 + sizeof(SceNetSockaddrIn) + 8);
    for (uint64_t i = 0; i < socket_count && in.ok(); ++i) {
        const int id = in.i32();
        const int type = in.i32();
        const int protocol = in.i32();
        auto local = in.pod<SceNetSockaddrIn>();
        const auto options = in.count(16);
        const bool p2p = type == SCE_NET_SOCK_DGRAM_P2P || type == SCE_NET_SOCK_STREAM_P2P;
        if (!in.ok() || (protocol != 0 && protocol != SCE_NET_IPPROTO_UDP && protocol != SCE_NET_IPPROTO_TCP)
            || (!p2p && type != SCE_NET_SOCK_DGRAM && type != SCE_NET_SOCK_STREAM) || id <= 0 || net.socks.contains(id)) {
            in.fail("the state has an invalid network socket");
            return false;
        }
        SocketPtr socket;
        if (p2p) {
            auto peer_socket = std::make_shared<P2PSocket>(SCE_NET_AF_INET, type, protocol);
            if (peer_socket->relay || peer_socket->relay_pending) {
                peer_socket->close_now();
                in.fail("the state was saved with the ad hoc relay disabled");
                return false;
            }
            socket = std::move(peer_socket);
        } else {
            socket = std::make_shared<PosixSocket>(SCE_NET_AF_INET, type, protocol);
        }
        net.socks.emplace(id, socket);
        for (uint64_t j = 0; j < options && in.ok(); ++j) {
            const int level = in.i32();
            const int option = in.i32();
            const auto size = in.count(1);
            if (size == 0 || size > 64 || (level == SCE_NET_IPPROTO_IP && (option == SCE_NET_IP_ADD_MEMBERSHIP || option == SCE_NET_IP_DROP_MEMBERSHIP))) {
                in.fail("the state has an invalid network socket option");
                return false;
            }
            const auto *value = in.view(size);
            std::array<uint64_t, 8> aligned{};
            if (value)
                std::memcpy(aligned.data(), value, size);
            if (!value || socket->set_socket_options(level, option, aligned.data(), size) != 0) {
                in.fail("a network socket option could not be restored");
                return false;
            }
            socket->snapshot_options[{ level, option }] = { value, value + size };
        }
        const auto posix = std::static_pointer_cast<PosixSocket>(socket);
        if (local.sin_port && ((type != SCE_NET_SOCK_DGRAM && type != SCE_NET_SOCK_DGRAM_P2P) || posix->PosixSocket::bind(reinterpret_cast<const SceNetSockaddr *>(&local), sizeof(local)) != 0)) {
            in.fail("an offline networking port could not be reopened");
            return false;
        }
    }
    const auto epoll_count = in.count(12);
    for (uint64_t i = 0; i < epoll_count && in.ok(); ++i) {
        const int id = in.i32();
        const auto entries = in.count(8 + sizeof(SceNetEpollData));
        auto epoll = std::make_shared<Epoll>();
        for (uint64_t j = 0; j < entries && in.ok(); ++j) {
            const int socket = in.i32();
            EpollSocket entry{};
            entry.events = in.u32();
            entry.data = in.pod<SceNetEpollData>();
            if (const auto found = net.socks.find(socket); found != net.socks.end())
                entry.sock = found->second;
            epoll->eventEntries.emplace(socket, entry);
        }
        net.epolls.emplace(id, std::move(epoll));
    }
    return in.ok();
}

bool load_net(EmuEnvState &emuenv, state::Reader &in, bool restore_sockets) {
    emuenv.net.inited = in.b();
    emuenv.net.state = in.i32();
    emuenv.netctl.inited = in.b();
    for (auto &callback : emuenv.netctl.callbacks)
        in.pod(callback);
    if (restore_sockets) {
        for (auto &callback : emuenv.netctl.adhocCallbacks)
            in.pod(callback);
        if (!load_net_sockets(emuenv.net, in))
            return false;
    }
    if (in.ok() && emuenv.netctl.inited)
        parts::netctl_restart(emuenv, emuenv.main_thread_id);
    return in.ok();
}

} // namespace

bool modules_ready(EmuEnvState &emuenv, std::string &why) {
    if (parts::avplayer_in_use(emuenv)) {
        why = "a video is playing";
        return false;
    }
    if (!parts::videodec_ready(emuenv)) {
        why = "the video decoder history is too large to save";
        return false;
    }
    if (emuenv.net.socks.size() > 256 || emuenv.net.epolls.size() > 256) {
        why = "the game has too many network handles open";
        return false;
    }
    for (const auto &[id, socket] : emuenv.net.socks) {
        SceNetSockaddrIn local{};
        if (!idle_socket(socket, local)) {
            LOG_INFO("Save state: socket {} (type {}) has active or unsupported networking state", id, socket->sce_type);
            why = "the game has active networking";
            return false;
        }
    }
    // sceNetCtlInit starts the ad hoc thread in every game that uses netctl; it only matters once a
    // session was started (it then waits on nothing and has peers)
    if (emuenv.netctl.adhocCondVarReady || emuenv.netctl.adhocState != SCE_NET_CTL_STATE_DISCONNECTED) {
        why = "the game is in an ad hoc session";
        return false;
    }
    {
        const std::lock_guard<std::recursive_mutex> lock(emuenv.common_dialog.mutex);
        if (emuenv.common_dialog.status != SCE_COMMON_DIALOG_STATUS_NONE) {
            why = "a system dialog is open";
            return false;
        }
    }
    if (emuenv.ime.state) {
        why = "the on-screen keyboard is open";
        return false;
    }
    return ngs::snapshot_ready(emuenv.ngs, why);
}

void modules_save(EmuEnvState &emuenv, state::Writer &out) {
    const size_t section = out.begin_section(state::tag("MODS"), MODULES_SNAPSHOT_VERSION);
    parts::sysmem_save(emuenv, out);
    parts::fiber_save(emuenv, out);
    parts::audiodec_save(emuenv, out);
    parts::videodec_save(emuenv, out);
    parts::sharedfb_save(emuenv, out);
    parts::mjpeg_save(emuenv, out);
    io_snapshot_save(emuenv.io, out);
    save_audio(emuenv, out);
    save_display(emuenv, out);
    save_input(emuenv, out);
    save_net(emuenv, out);
    ngs::save_snapshot(emuenv.ngs, emuenv.mem, out);
    out.end_section(section);
}

bool modules_load(EmuEnvState &emuenv, state::Reader &in) {
    const auto section = in.next_section();
    if (!section || section->tag != state::tag("MODS") || (section->version < 2 || section->version > MODULES_SNAPSHOT_VERSION)) {
        in.fail("the state has no module part this version can read");
        return false;
    }
    const bool ok = parts::sysmem_load(emuenv, in)
        && parts::fiber_load(emuenv, in)
        && parts::audiodec_load(emuenv, in)
        && parts::videodec_load(emuenv, in, section->version >= 3)
        && parts::sharedfb_load(emuenv, in)
        && parts::mjpeg_load(emuenv, in)
        && io_snapshot_load(emuenv.io, in, section->version >= 3)
        && load_audio(emuenv, in)
        && load_display(emuenv, in)
        && load_input(emuenv, in, section->version >= 5)
        && load_net(emuenv, in, section->version >= 4)
        && ngs::load_snapshot(emuenv.ngs, emuenv.mem, in, emuenv.cfg.current_config.ngs_enable);
    return ok && in.finish_section(*section);
}

} // namespace modules_snapshot
