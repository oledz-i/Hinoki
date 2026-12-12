"""Run native Metal cadence math on non-Apple hosts without Objective-C runtime."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2] / "vita3k/renderer/src/metal"
source = (root / "frame_generation.mm").read_text()
constants = source[source.index("constexpr double min_interval_ms"):source.index("uint32_t blocks(")]
cadence = source[source.index("unsigned MetalFrameGenerator::new_frame"):source.index("void MetalFrameGenerator::dispatch")]
header = (root / "metal_impl.h").read_text()
fields = header[header.index("    std::chrono::steady_clock::time_point last_frame{};"):header.index("    id<MTLComputePipelineState> make_kernel")]
test = """
#include <algorithm>
#include <cassert>
#include <cmath>
#include <chrono>
#include <iostream>
namespace vulkan {
bool continuous = true;
bool continuous_frame_generation_enabled() { return continuous; }
}
struct MetalFrameGenerator {
    static constexpr unsigned max_generated = 3;
    bool history_valid = false;
    int static_pairs = 0;
    bool diff_pending = false;
    unsigned new_frame(std::chrono::steady_clock::time_point, unsigned, unsigned);
""" + fields + "};\n" + constants + cadence + """
void run(int input, int hz, int target, int expected, bool jitter = false) {
    MetalFrameGenerator g;
    auto now = std::chrono::steady_clock::now();
    int total = 0;
    for (int i = 0; i < 480; ++i) {
        now += std::chrono::nanoseconds(1000000000/input + (jitter ? (i%2 ? 2000000 : -2000000) : 0));
        auto n = g.new_frame(now, hz, target);
        assert(n <= 3);
        if (i >= 240) total += 1 + n;
    }
    assert(std::abs(total - 240 * expected / input) <= 1);
    g.history_valid = true;
    g.static_pairs = 3;
    g.diff_pending = true;
    now += std::chrono::seconds(1);
    g.new_frame(now, hz, target);
    assert(!g.history_valid && !g.static_pairs && !g.diff_pending);
}
void check_pairs(unsigned refresh, unsigned target, bool continuous) {
    vulkan::continuous = continuous;
    MetalFrameGenerator g;
    auto now = std::chrono::steady_clock::now();
    auto step = [&](int us) {
        now += std::chrono::microseconds(us);
        return g.new_frame(now, refresh, target);
    };
    for (int i = 0; i < 60; ++i) step(33333);
    for (int i = 0; i < 900; ++i)
        assert(step(i % 2 ? 29333 : 37333) == 1);
    for (int gap : {66667, 9000, 110000}) {
        g.history_valid = true;
        assert(step(gap) == 0 && !g.history_valid);
        for (int i = 0; i < 30; ++i) assert(step(33333) == 1);
    }
    for (int i = 0; i < 120; ++i) {
        unsigned slots = step(16667);
        if (i > 60) assert(slots == 0);
    }
}
int main() {
    for (bool jitter : {false, true}) {
        run(30,60,60,60,jitter);
        run(30,60,120,60,jitter);
        run(60,60,0,60,jitter);
        run(30,120,90,90,jitter);
        run(30,120,120,120,jitter);
        run(60,120,90,90,jitter);
        run(60,120,120,120,jitter);
        run(60,120,60,60,jitter);
    }
    vulkan::continuous = false;
    run(30,60,60,60);
    run(60,120,120,120);
    for (bool jitter : {false, true}) {
        run(60,120,90,90,jitter);
        run(60,120,60,60,jitter);
        run(30,120,90,90,jitter);
        run(30,120,120,120,jitter);
        run(24,60,60,60,jitter);
    }
    for (bool continuous : {false, true}) {
        check_pairs(60,0,continuous);
        check_pairs(60,60,continuous);
        check_pairs(120,60,continuous);
    }
    std::cout << "28 cadence and 6 Vita midpoint sequences passed\\n";
}
"""
with tempfile.TemporaryDirectory() as temp:
    binary = Path(temp) / "cadence"
    subprocess.run(["c++", "-std=c++20", "-x", "c++", "-", "-o", binary],
                   input=test, text=True, check=True)
    subprocess.run([binary], check=True)
