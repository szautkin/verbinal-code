/* macros.c — preprocessor-heavy code: object- and function-like macros, the #
 * and ## operators, conditional compilation and a #pragma whose string holds
 * delimiters. The directive scanner must suppress diagnostics inside directives
 * and treat the macro-body apostrophes/brackets/quotes as plain text. */
#include <stdio.h>
#include <sys/types.h>

/* Object-like and function-like macros; the } and ) inside the bodies and the
 * apostrophe below are not code the scanner should balance or mis-read. */
#define ARRAY_LEN(a) (sizeof(a) / sizeof((a)[0]))
#define STRINGIZE(x) #x
#define CONCAT(a, b) a##b
#define LABEL(n) "item don't } touch " STRINGIZE(n)

/* A macro continued with a backslash-newline splice. */
#define CLAMP(x, lo, hi) \
    ((x) < (lo) ? (lo) : \
     (x) > (hi) ? (hi) : (x))

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define HAVE_C11 1
#else
#define HAVE_C11 0
#endif

static const char *const kNames[] = { "alpha", "beta", "gamma" };

int CONCAT(compute, Sum)(const int *xs, size_t n) {
    int total = 0;
    for (size_t i = 0; i < n; i++) {
        total += CLAMP(xs[i], 0, 100);
    }
    return total;
}

void run(void) {
    for (size_t i = 0; i < ARRAY_LEN(kNames); i++) {
        printf("%s: %s\n", kNames[i], LABEL(value));
    }
    printf("c11=%d\n", HAVE_C11);
}

#pragma message("don't rely on the {experimental} (legacy) ABI")
