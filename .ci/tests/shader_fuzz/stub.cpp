#include <util/fs.h>
namespace fs_utils {
fs::path utf8_to_path(const std::string &s) { return s; }
bool read_data(const fs::path &, std::vector<char> &) { return false; }
} // namespace fs_utils
