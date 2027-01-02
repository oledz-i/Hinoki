#include <SPIRV/SpvTools.h>
#include <cstdio>
#include <features/state.h>
#include <fstream>
#include <gxm/types.h>
#include <iterator>
#include <random>
#include <shader/spirv_recompiler.h>
#include <spdlog/spdlog.h>
#include <spirv_msl.hpp>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>
// Feeds random USSE instructions to the shader translator: no program may end the app or give an invalid shader.
//   cmake -S .ci/tests/shader_fuzz -B /tmp/fuzz -DCMAKE_CXX_COMPILER=clang++ && cmake --build /tmp/fuzz -j8
//   /tmp/fuzz/fuzz <file.gxp> <output folder> <first seed> <count> <top 5 bits of the instruction, or -1 for a mix>
// then run spirv-val --target-env vulkan1.2 --scalar-block-layout on the output. DIS=1 prints the disassembly,
// MSL=1 also translates each shader to Metal. The .gxp files are from tools/native-tool of upstream Vita3K.
int main(int c, char **v) {
    spdlog::set_level(getenv("DIS") ? spdlog::level::trace : spdlog::level::off);
    std::ifstream in(v[1], std::ios::binary);
    std::vector<char> base{ std::istreambuf_iterator<char>(in), {} };
    const int first = atoi(v[3]), count = atoi(v[4]), only = atoi(v[5]);
    int crashed = 0;
    for (int seed = first; seed < first + count; seed++) {
        fflush(stdout);
        const pid_t pid = fork();
        if (pid) {
            int st;
            waitpid(pid, &st, 0);
            if (st) {
                crashed++;
                printf("CRASH seed %d status %x\n", seed, st);
            }
            continue;
        }
        alarm(20);
        std::mt19937_64 rng(seed);
        std::vector<char> d = base;
        d.resize((d.size() + 15) & ~7ull);
        auto *p = reinterpret_cast<SceGxmProgram *>(d.data());
        const uint32_t n = p->primary_program_instr_count;
        std::vector<uint64_t> code(p->primary_program_start(), p->primary_program_start() + n);
        const int extra = 1 + rng() % 3;
        for (int k = 0; k < extra; k++) {
            uint64_t op = only >= 0 ? only : rng() % 29; // not the special ones (branches, phases)
            uint64_t w = (rng() & 0x07FFFFFFFFFFFFFFull) | (op << 59);
            code.insert(code.begin() + rng() % code.size(), w);
        }
        const size_t at = d.size();
        d.resize(at + code.size() * 8 + 64);
        p = reinterpret_cast<SceGxmProgram *>(d.data());
        memcpy(d.data() + at, code.data(), code.size() * 8);
        p->primary_program_offset = static_cast<uint32_t>(at - (reinterpret_cast<char *>(&p->primary_program_offset) - d.data()));
        p->primary_program_instr_count = static_cast<uint32_t>(code.size());
        FeatureState f{};
        f.spirv_shader = true;
        f.support_unknown_format = true;
        f.enable_memory_mapping = true;
        f.direct_fragcolor = true;
        shader::Hints h{};
        std::vector<SceGxmVertexAttribute> attr;
        h.attributes = &attr;
        h.color_format = SCE_GXM_COLOR_FORMAT_U8U8U8U8_ABGR;
        static const SceGxmTextureFormat T[] = { SCE_GXM_TEXTURE_FORMAT_U8U8U8U8_ABGR, SCE_GXM_TEXTURE_FORMAT_X8U24_SD, SCE_GXM_TEXTURE_FORMAT_F16F16F16F16_ABGR, SCE_GXM_TEXTURE_FORMAT_U16_R };
        const auto tex = T[rng() % 4];
        for (auto &t : h.fragment_textures)
            t = tex;
        for (auto &t : h.vertex_textures)
            t = tex;
        auto s = shader::convert_gxp(*p, "x", f, shader::Target::SpirVVulkan, h);
        std::ofstream o(std::string(v[2]) + "/" + std::to_string(seed) + ".spv", std::ios::binary);
        o.write(reinterpret_cast<char *>(s.spirv.data()), s.spirv.size() * 4);
        o.close();
        if (getenv("MSL")) {
            try {
                spirv_cross::CompilerMSL m(s.spirv);
                auto op = m.get_msl_options();
                op.set_msl_version(2, 4);
                op.platform = spirv_cross::CompilerMSL::Options::iOS;
                op.use_framebuffer_fetch_subpasses = true;
                m.set_msl_options(op);
                m.compile();
            } catch (const std::exception &e) {
                printf("MSL %d %s\n", seed, e.what());
            }
            fflush(stdout);
        }
        _exit(0);
    }
    printf("%d crashed\n", crashed);
}
