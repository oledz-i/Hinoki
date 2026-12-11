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

#include <motion/event_handler.h>
#include <motion/functions.h>
#include <motion/state.h>

#include <ctrl/state.h>

#include <util/log.h>
#include <util/state_stream.h>

#include <SDL3/SDL_gamepad.h>
#include <SDL3/SDL_timer.h>

#include <algorithm>
#include <cmath>
#include <limits>
#include <numbers>

void set_display_rotation(MotionState &state, int rotation) {
    const std::lock_guard lock(state.mutex);
    state.device_native_rotation = static_cast<DeviceRotation>(rotation);
}

static void detect_device_motion_support(MotionState &state) {
    state.device_accel_id = 0;
    state.device_gyro_id = 0;

    int num_sensors;
    auto sensors_id = SDL_GetSensors(&num_sensors);
    if (!sensors_id || (num_sensors <= 0)) {
        state.has_device_motion_support = false;
        return;
    }

    for (int idx = 0; idx < num_sensors; idx++) {
        switch (SDL_GetSensorTypeForID(sensors_id[idx])) {
        case SDL_SENSOR_ACCEL:
            state.device_accel_id = sensors_id[idx];
            break;
        case SDL_SENSOR_GYRO:
            state.device_gyro_id = sensors_id[idx];
            break;
        default:
            break;
        }

        if ((state.device_accel_id != 0) && (state.device_gyro_id != 0))
            break;
    }

    SDL_free(sensors_id);

    state.has_device_motion_support = ((state.device_accel_id != 0) && (state.device_gyro_id != 0));
}

static std::string device_rotation_to_string(DeviceRotation rotation) {
    switch (rotation) {
    case ROTATION_0:
        return "ROTATION_0";
    case ROTATION_90:
        return "ROTATION_90";
    case ROTATION_180:
        return "ROTATION_180";
    case ROTATION_270:
        return "ROTATION_270";
    default:
        return "UNKNOWN_ROTATION";
    }
}

void MotionState::init() {
    reset_runtime();
    has_device_motion_support = false;
    device_accel_id = 0;
    device_gyro_id = 0;
}

void MotionState::clear_device_motion_support() {
    const std::lock_guard lock(mutex);
    stop_sensor_sampling();
    has_device_motion_support = false;
    device_accel_id = 0;
    device_gyro_id = 0;
}

void MotionState::refresh_device_motion_support() {
    const std::lock_guard lock(mutex);
    stop_sensor_sampling();
    detect_device_motion_support(*this);

    if (has_device_motion_support)
        LOG_INFO("Device has a built-in accelerometer and gyroscope (native display rotation: {}).", device_rotation_to_string(device_native_rotation));
}

void MotionState::stop_sensor_sampling() {
    is_sampling = false;
    resume_legacy_sampling = false;
    device_accel.reset();
    device_gyro.reset();
}

void MotionState::start_sensor_sampling() {
    is_sampling = true;
    resume_legacy_sampling = false;
    last_gyro_timestamp = 0;
    last_accel_timestamp = 0;
    last_updated_gyro_timestamp = 0;
    last_updated_accel_timestamp = 0;
    if (!has_device_motion_support)
        return;

    const auto open_sensor = [](SDL_SensorPtr &sensor, uint32_t sensor_id, const char *name) {
        if (sensor_id == 0) {
            LOG_ERROR("No {} sensor ID available to open.", name);
            return false;
        }

        SDL_Sensor *raw_sensor = SDL_OpenSensor(sensor_id);
        if (!raw_sensor) {
            LOG_ERROR("Failed to open {} sensor with ID {}: {}", name, sensor_id, SDL_GetError());
            return false;
        }

        sensor.reset(raw_sensor);
        return true;
    };

    if (!open_sensor(device_accel, device_accel_id, "accelerometer") || !open_sensor(device_gyro, device_gyro_id, "gyroscope")) {
        device_accel.reset();
        device_gyro.reset();
        has_device_motion_support = false;
    }
}

bool MotionState::ensure_sensor_sampling() {
    if (resume_legacy_sampling) {
        start_sensor_sampling();
        LOG_INFO("Save state: resumed motion sampling on the first sensor read from an older save");
    }
    return is_sampling;
}

uint64_t MotionState::fallback_timestamp() {
    sample_timestamp = std::max(sample_timestamp + 1, SDL_GetTicksNS() / 1000);
    return sample_timestamp;
}

void MotionState::reset_runtime() {
    const std::lock_guard lock(mutex);
    stop_sensor_sampling();
    motion_data = MotionInput{};
    sample_timestamp = 0;
    last_counter = 0;
    last_gyro_timestamp = 0;
    last_accel_timestamp = 0;
    last_updated_gyro_timestamp = 0;
    last_updated_accel_timestamp = 0;
}

void MotionState::save_snapshot(state::Writer &out) {
    const std::lock_guard lock(mutex);
    const uint8_t sampling = resume_legacy_sampling ? 2 : is_sampling ? 1
                                                                      : 0;
    out.u8(sampling);
    out.u32(last_counter);
    out.u64(sample_timestamp);
    motion_data.save_snapshot(out);
}

bool MotionState::load_snapshot(state::Reader &in) {
    const uint8_t sampling = in.u8();
    const auto counter = in.u32();
    const auto timestamp = in.u64();
    MotionInput input;
    if (sampling > 2 || timestamp > std::numeric_limits<uint64_t>::max() / 2)
        in.fail("the state has invalid motion sampling data");
    if (!input.load_snapshot(in))
        return false;

    const std::lock_guard lock(mutex);
    stop_sensor_sampling();
    motion_data = input;
    last_counter = counter;
    sample_timestamp = timestamp;
    if (sampling == 1)
        start_sensor_sampling();
    resume_legacy_sampling = sampling == 2;
    return true;
}

void MotionState::load_legacy_snapshot(uint64_t vblank_count, uint64_t process_time_us) {
    const std::lock_guard lock(mutex);
    // Older saves omit the sensor clock. Seed it from the restored process and vblank
    // clocks, since SDL's sensor timestamps can restart at zero on a state relaunch.
    last_counter = static_cast<uint32_t>(vblank_count);
    sample_timestamp = std::min(process_time_us, std::numeric_limits<uint64_t>::max() / 2 - 1);
    resume_legacy_sampling = true;
}

SceFVector3 get_acceleration(const MotionState &state) {
    Util::Vec3f accelerometer = state.motion_data.GetAcceleration();
    return {
        accelerometer.x,
        accelerometer.y,
        accelerometer.z,
    };
}

SceFVector3 get_gyroscope(const MotionState &state) {
    Util::Vec3f gyroscope = state.motion_data.GetGyroscope() * 2.f * std::numbers::pi_v<float>;
    return {
        gyroscope.x,
        gyroscope.y,
        gyroscope.z,
    };
}

Util::Quaternion<SceFloat> get_orientation(const MotionState &state) {
    auto quat = state.motion_data.GetOrientation();
    return {
        { -quat.xyz[1], -quat.w, quat.xyz[0] },
        -quat.xyz[2],
    };
}

SceBool get_gyro_bias_correction(const MotionState &state) {
    return state.motion_data.IsGyroBiasEnabled();
}

void set_gyro_bias_correction(MotionState &state, SceBool setValue) {
    state.motion_data.EnableGyroBias(setValue);
}

SceBool get_tilt_correction(MotionState &state) {
    return state.motion_data.IsTiltCorrectionEnabled();
}

void set_tilt_correction(MotionState &state, SceBool setValue) {
    state.motion_data.EnableTiltCorrection(setValue);
}

SceBool get_deadband(MotionState &state) {
    return state.motion_data.IsDeadbandEnabled();
}

void set_deadband(MotionState &state, SceBool setValue) {
    state.motion_data.EnableDeadband(setValue);
}

SceFloat get_angle_threshold(const MotionState &state) {
    return state.motion_data.GetAngleThreshold();
}

void set_angle_threshold(MotionState &state, SceFloat setValue) {
    state.motion_data.SetAngleThreshold(setValue);
}

SceFVector3 get_basic_orientation(const MotionState &state) {
    return state.motion_data.GetBasicOrientation();
}

constexpr uint64_t to_microseconds(uint64_t ns) {
    return ns / 1000;
}

template <typename SensorEvent>
static void handle_motion_event(EmuEnvState &emuenv, int32_t sensor_type, const SensorEvent &sensor) {
    const std::lock_guard lock(emuenv.motion.mutex);
    if (!emuenv.motion.is_sampling)
        return;

    if (!emuenv.ctrl.has_motion_support && !emuenv.motion.has_device_motion_support)
        return;

    const auto get_processed_sensor_data = [&]() {
        Util::Vec3f data = { sensor.data[0], sensor.data[1], sensor.data[2] };
        const auto from_gamepad = sensor.type == SDL_EVENT_GAMEPAD_SENSOR_UPDATE;
        if (!from_gamepad) {
            switch (emuenv.motion.device_native_rotation) {
            case ROTATION_90: // portrait -> landscape left
                std::tie(data.x, data.y, data.z) = std::make_tuple(-data.y, data.x, data.z);
                break;
            case ROTATION_180: // upside-down
                data.x *= -1.f;
                data.y *= -1.f;
                break;
            case ROTATION_270: // portrait -> landscape right
                std::tie(data.x, data.y, data.z) = std::make_tuple(data.y, -data.x, data.z);
                break;
            default: // ROTATION_0 or unknown: no transform
                break;
            }
        } else
            std::tie(data.x, data.y, data.z) = std::make_tuple(data.x, -data.z, data.y);

        return data;
    };

    const uint64_t sensor_timestamp = to_microseconds(sensor.sensor_timestamp ? sensor.sensor_timestamp : sensor.timestamp);

    auto sensor_data = get_processed_sensor_data();
    if (!std::isfinite(sensor_data.x) || !std::isfinite(sensor_data.y) || !std::isfinite(sensor_data.z))
        return;

    if (sensor_type == SDL_SENSOR_ACCEL) {
        sensor_data /= -SDL_STANDARD_GRAVITY;
        emuenv.motion.motion_data.SetAcceleration(sensor_data);
        emuenv.motion.last_updated_accel_timestamp = sensor_timestamp;
    } else if (sensor_type == SDL_SENSOR_GYRO) {
        sensor_data /= 2.f * std::numbers::pi_v<float>;
        emuenv.motion.motion_data.SetGyroscope(sensor_data);
        emuenv.motion.last_updated_gyro_timestamp = sensor_timestamp;
    }
}

void handle_motion_event(EmuEnvState &emuenv, int32_t sensor_type, const SDL_SensorEvent &sensor) {
    handle_motion_event<SDL_SensorEvent>(emuenv, sensor_type, sensor);
}

void handle_motion_event(EmuEnvState &emuenv, int32_t sensor_type, const SDL_GamepadSensorEvent &sensor) {
    handle_motion_event<SDL_GamepadSensorEvent>(emuenv, sensor_type, sensor);
}

void refresh_motion(MotionState &state, CtrlState &ctrl_state) {
    const std::lock_guard lock(state.mutex);
    if (!state.is_sampling)
        return;

    if (!ctrl_state.has_motion_support && !state.has_device_motion_support)
        return;

    const auto advance = [](uint64_t next, uint64_t &previous) {
        const uint64_t delta = previous && next > previous ? next - previous : 0;
        previous = next;
        return delta;
    };
    if (state.last_updated_accel_timestamp != state.last_accel_timestamp) {
        const uint64_t elapsed = advance(state.last_updated_accel_timestamp, state.last_accel_timestamp);
        state.sample_timestamp = state.sample_timestamp
            ? state.sample_timestamp + std::clamp<uint64_t>(elapsed, 1, 100000)
            : state.last_accel_timestamp;
        if (elapsed > 0)
            state.motion_data.UpdateOrientation(elapsed);
        state.motion_data.UpdateBasicOrientation();
    }
    if (state.last_updated_gyro_timestamp != state.last_gyro_timestamp) {
        const uint64_t elapsed = advance(state.last_updated_gyro_timestamp, state.last_gyro_timestamp);
        if (elapsed > 0)
            state.motion_data.UpdateRotation(elapsed);
    }

    state.last_counter++;
}
