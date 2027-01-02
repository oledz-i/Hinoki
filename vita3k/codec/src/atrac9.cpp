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

#include <codec/state.h>

extern "C" {
#include <libatrac9.h>
#include <libavcodec/avcodec.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <structures.h>
}

#include <error_codes.h>

#include <util/log.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>

struct FFMPEGAtrac9Info {
    uint32_t version;
    uint32_t config_data;
    uint32_t padding;
};

uint32_t Atrac9DecoderState::get(DecoderQuery query) {
    Atrac9CodecInfo *info = static_cast<Atrac9CodecInfo *>(atrac9_info);

    switch (query) {
    case DecoderQuery::CHANNELS: return info->channels;
    // The bit rate is the size of a superframe times the number of superframes per second (times 8)
    case DecoderQuery::BIT_RATE:
        if (!info->frameSamples || !info->framesInSuperframe)
            return 0;
        return static_cast<uint32_t>((info->superframeSize * 8ULL * info->samplingRate) / (info->frameSamples * info->framesInSuperframe));
    case DecoderQuery::SAMPLE_RATE: return info->samplingRate;
    case DecoderQuery::AT9_SAMPLE_PER_FRAME: return info->frameSamples;
    case DecoderQuery::AT9_SAMPLE_PER_SUPERFRAME: return info->frameSamples * info->framesInSuperframe;
    case DecoderQuery::AT9_FRAMES_IN_SUPERFRAME: return info->framesInSuperframe;
    case DecoderQuery::AT9_SUPERFRAME_SIZE: return info->superframeSize;
    default: return 0;
    }
}

uint32_t Atrac9DecoderState::get_es_size() {
    return es_size_used;
}

void Atrac9DecoderState::flush() {
    Atrac9CodecInfo *info = static_cast<Atrac9CodecInfo *>(atrac9_info);
    superframe_frame_idx = 0;
    superframe_data_left = info->superframeSize;
    if (!initialized)
        return;

    if (context)
        avcodec_flush_buffers(context);

    Frame &frame = static_cast<Atrac9Handle *>(decoder_handle)->Frame;
    frame.IndexInSuperframe = 0;
    if (frame.Channels[0])
        std::fill_n(frame.Channels[0]->Mdct.ImdctPrevious, 256, 0.0);
    if (frame.Channels[1])
        std::fill_n(frame.Channels[1]->Mdct.ImdctPrevious, 256, 0.0);
}

void Atrac9DecoderState::export_state(Atrac9DecoderSavedState *dest) {
    Frame &frame = static_cast<Atrac9Handle *>(decoder_handle)->Frame;
    if (frame.Channels[0])
        std::copy_n(frame.Channels[0]->Mdct.ImdctPrevious, 256, dest->prev_values[0]);
    if (frame.Channels[1])
        std::copy_n(frame.Channels[1]->Mdct.ImdctPrevious, 256, dest->prev_values[1]);
}

void Atrac9DecoderState::load_state(const Atrac9DecoderSavedState *src) {
    Frame &frame = static_cast<Atrac9Handle *>(decoder_handle)->Frame;
    if (frame.Channels[0])
        std::copy_n(src->prev_values[0], 256, frame.Channels[0]->Mdct.ImdctPrevious);
    if (frame.Channels[1])
        std::copy_n(src->prev_values[1], 256, frame.Channels[1]->Mdct.ImdctPrevious);
}

bool Atrac9DecoderState::send(const uint8_t *data, uint32_t size) {
    Atrac9CodecInfo *info = static_cast<Atrac9CodecInfo *>(atrac9_info);
    if (!initialized || !data || !info->superframeSize || !info->framesInSuperframe)
        return false;

    int decode_used = 0;

    int res = Atrac9Decode(decoder_handle, data, reinterpret_cast<short *>(result.data()), &decode_used);
    if (res != At9Status::ERR_SUCCESS) {
        // LibAtrac9 only advances its position inside the superframe on success, so after one bad frame
        // (seek, skipped data, a movie starting mid-superframe) every later frame fails as well.
        // Go back to the start of a superframe and try this data once more so the stream can recover.
        flush();
        decode_used = 0;
        res = Atrac9Decode(decoder_handle, data, reinterpret_cast<short *>(result.data()), &decode_used);
        if (res != At9Status::ERR_SUCCESS) {
            flush();
            LOG_WARN_ONCE("ATRAC9 decode failure with code {}: resyncing to the next superframe", log_hex(res));
            return false;
        }
    }

    es_size_used = static_cast<uint32_t>(decode_used);
    superframe_data_left -= decode_used;
    superframe_frame_idx++;
    if (superframe_frame_idx == info->framesInSuperframe) {
        // add the padding between two superframes as size used if there is
        es_size_used += superframe_data_left;
        superframe_frame_idx = 0;
        superframe_data_left = info->superframeSize;
    }

    return true;
}

bool Atrac9DecoderState::receive(uint8_t *data, DecoderSize *size) {
    Atrac9CodecInfo *info = static_cast<Atrac9CodecInfo *>(atrac9_info);

    if (data) {
        memcpy(data, result.data(), info->frameSamples * info->channels * sizeof(uint16_t));
    }

    if (size) {
        size->samples = static_cast<uint32_t>(info->frameSamples);
    }

    return true;
}

// Decode one bounded, padded packet per NGS superframe. Never retry damaged
// packets through LibAtrac9: its band extension reader can fault before
// returning an error. Each voice owns its own FFmpeg decoder.
bool Atrac9DecoderState::decode_packet(const uint8_t *data, uint32_t bytes, std::vector<uint8_t> &stereo) {
    const auto *info = static_cast<const Atrac9CodecInfo *>(atrac9_info);
    const int samples = info->frameSamples * info->framesInSuperframe;
    if (!data || !bytes || bytes != static_cast<uint32_t>(info->superframeSize)
        || samples <= 0 || stereo.size() != static_cast<size_t>(samples) * 2 * sizeof(float))
        return false;

    if (!context) {
        const AVCodec *codec = avcodec_find_decoder(AV_CODEC_ID_ATRAC9);
        if (!codec || !(context = avcodec_alloc_context3(codec)))
            return false;
        context->block_align = info->superframeSize;
        context->extradata_size = sizeof(FFMPEGAtrac9Info);
        context->extradata = static_cast<uint8_t *>(av_mallocz(context->extradata_size + AV_INPUT_BUFFER_PADDING_SIZE));
        if (!context->extradata) {
            avcodec_free_context(&context);
            return false;
        }
        const FFMPEGAtrac9Info header{ 1, config_data, 0 };
        std::memcpy(context->extradata, &header, sizeof(header));
        if (avcodec_open2(context, codec, nullptr) < 0) {
            avcodec_free_context(&context);
            return false;
        }
    }

    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    bool ok = false;
    if (packet && frame && av_new_packet(packet, bytes) == 0) {
        std::memcpy(packet->data, data, bytes);
        if (avcodec_send_packet(context, packet) == 0 && avcodec_receive_frame(context, frame) == 0
            && frame->format == AV_SAMPLE_FMT_FLTP && frame->nb_samples == samples
            && (frame->ch_layout.nb_channels == 1 || frame->ch_layout.nb_channels == 2)) {
            const auto *left = reinterpret_cast<const float *>(frame->data[0]);
            const auto *right = reinterpret_cast<const float *>(frame->data[frame->ch_layout.nb_channels - 1]);
            const auto clean = [](float sample) {
                return std::isfinite(sample) ? std::clamp(sample, -1.0f, 1.0f) : 0.0f;
            };
            if (left && right) {
                for (int i = 0; i < samples; ++i) {
                    const float pair[] = { clean(left[i]), clean(right[i]) };
                    std::memcpy(stereo.data() + i * sizeof(pair), pair, sizeof(pair));
                }
                ok = true;
            }
        }
    }
    av_frame_free(&frame);
    av_packet_free(&packet);
    return ok;
}

bool Atrac9DecoderState::is_valid_config(uint32_t config_data) {
    // the sync byte, a zero bit, and one of the six channel layouts
    return (config_data & 0x1FF) == 0xFE && ((config_data >> 9) & 7) < 6;
}

Atrac9DecoderState::Atrac9DecoderState(uint32_t config_data)
    : config_data(config_data) {
    const char *mode = std::getenv("V3K_NGS_AT9_PACKETS");
    packet_mode = mode && mode[0] == '1';
    decoder_handle = Atrac9GetHandle();
    const int err = Atrac9InitDecoder(decoder_handle, reinterpret_cast<uint8_t *>(&config_data));

    Atrac9CodecInfo *info = new Atrac9CodecInfo{};
    atrac9_info = info;
    if (err != At9Status::ERR_SUCCESS) {
        // Nothing of the decoder is set up: decoding with it read through a null configuration (the
        // crash in UnpackFrame). It decodes nothing and reports no superframe size, so NGS ends the voice.
        LOG_ERROR("Error initializing decoder (config 0x{:08X}). Error code: {}", config_data, log_hex(err));
        initialized = false;
    } else {
        initialized = true;
        Atrac9GetCodecInfo(decoder_handle, info);
    }

    result.resize(info->frameSamples * info->channels * sizeof(uint16_t));

    superframe_frame_idx = 0;
    superframe_data_left = info->superframeSize;
}

Atrac9DecoderState::~Atrac9DecoderState() {
    Atrac9ReleaseHandle(decoder_handle);
    delete static_cast<Atrac9CodecInfo *>(atrac9_info);
    // DecoderState releases the optional FFmpeg context.
}
