// geometry.hpp — header-only vector math. Exercises wide/utf8 raw strings,
// lambdas, nested angle brackets, line-comment splices and char literals.
#pragma once
#include <array>
#include <cmath>
#include <cstdint>

namespace geom {

// Wide and utf8 raw strings with custom delimiters; the )~ and )" inside are not
// terminators, and the { [ ( are literal.
inline constexpr const wchar_t *kWideNote = LR"~(wide raw with )~ near the end and ( [ { inside)~";
inline const char *kUtf8Note = u8R"(utf8 raw with an unmatched { brace and a " quote)";

// A line comment continued by a backslash splice, so the next physical line is \
   still part of this comment and its ) ] } are ignored.
template <typename T, std::size_t N>
struct Vec {
    std::array<T, N> data{};

    constexpr T &operator[](std::size_t i) { return data[i]; }
    constexpr const T &operator[](std::size_t i) const { return data[i]; }

    constexpr T dot(const Vec &o) const {
        T acc{};
        for (std::size_t i = 0; i < N; ++i) { acc += data[i] * o.data[i]; }
        return acc;
    }
};

template <typename T>
constexpr T length(const Vec<T, 3> &v) {
    return std::sqrt(v.dot(v));
}

// Digit separators in floating and hex literals.
inline constexpr double kTau = 6.283'185'307'179'586;
inline constexpr std::uint64_t kMask = 0xFFFF'FFFF'0000'0000ull;

// Char constants holding delimiter characters; std::map-style nested generics.
inline char kOpen = '{', kClose = '}', kTick = '\'';

template <typename K, typename V>
using Pairs = std::array<std::pair<K, V>, 4>;

inline auto make_scaler(double k) {
    return [k](const Vec<double, 3> &v) {
        Vec<double, 3> out{};
        for (std::size_t i = 0; i < 3; ++i) { out[i] = v.data[i] * k; }
        return out;
    };
}

} // namespace geom
