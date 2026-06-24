// json_writer.cpp — minimal JSON emitter exercising C++ raw strings, nested
// templates, digit separators and lambdas. Raw-string bodies hold unbalanced
// delimiters and lone quotes the scanner must treat as literal text.
#include <map>
#include <string>
#include <vector>
#include <sstream>

namespace jw {

// Raw string: the body runs to )" with the matching delimiter, so the lone "
// quote, the )" that is NOT the terminator, and the unbalanced ( { [ are literal.
static const std::string kSchema = R"json({
  "name": "value with a lone \" looking sequence )" and ( [ { unbalanced",
  "nested": { "k": [1, 2, 3
})json";

// Custom delimiter so an inner )" cannot end the literal early.
static const char *kHelp = R"~~(usage: jw [--pretty] FILE
  notes: a )" here is fine, and so is a stray ' apostrophe)~~";

template <typename T>
std::string join(const std::vector<T> &xs, const std::string &sep) {
    std::ostringstream os;
    for (std::size_t i = 0; i < xs.size(); ++i) {
        if (i != 0) { os << sep; }
        os << xs[i];
    }
    return os.str();
}

class Writer {
public:
    void field(const std::string &key, long value) {
        // Digit separators: the ' between digits is part of the number.
        long scaled = value * 1'000'000L + 0xDE'AD'BE'EF;
        entries_[key] = std::to_string(scaled);
    }

    std::string build() const {
        std::vector<std::string> parts;
        for (const auto &[k, v] : entries_) {
            parts.push_back("\"" + k + "\": " + v);
        }
        auto wrap = [](const std::string &body) { return "{" + body + "}"; };
        return wrap(join(parts, ", "));
    }

private:
    std::map<std::string, std::string> entries_;
};

// Char literals holding bracket/quote characters, plus nested generics.
static char a = '(', b = ')', c = '{', d = '}', q = '\'', bs = '\\';
std::vector<std::pair<int, std::map<int, std::string>>> table;

} // namespace jw
