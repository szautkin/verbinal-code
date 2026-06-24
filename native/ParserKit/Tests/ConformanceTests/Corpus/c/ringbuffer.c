/* ringbuffer.c — a small lock-light SPSC ring buffer.
 * This comment holds FP-bait the scanner must ignore: a stray ' apostrophe,
 * a lone " quote, and unbalanced ) ] } delimiters that aren't real code.
 */
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#define RB_CAP 1024u
#define MIN(a, b) ((a) < (b) ? (a) : (b))
#define STRINGIZE(x) #x

struct ring {
    uint8_t  *buf;
    size_t    head;
    size_t    tail;
    size_t    cap;
};

/* C23 digit separators: the ' between digits must not open a char literal. */
static const uint32_t kMagic = 0xCAFE'BABE;
static const long     kBig   = 1'000'000'000L;
static const int      kBits  = 0b1010'0101;
static const double   kPi    = 3.141'592'653e0;

static char open_brace  = '{';
static char close_brace = '}';
static char quote       = '\'';
static char backslash   = '\\';
static char newline     = '\n';

struct ring *ring_new(size_t cap) {
    struct ring *r = calloc(1, sizeof(*r));
    if (r == NULL) { return NULL; }
    r->buf = malloc(cap);
    r->cap = cap;
    return r;
}

size_t ring_write(struct ring *r, const uint8_t *src, size_t n) {
    size_t avail = r->cap - (r->head - r->tail);
    size_t take  = MIN(n, avail);
    for (size_t i = 0; i < take; i++) {
        r->buf[(r->head + i) % r->cap] = src[i];
    }
    r->head += take;
    return take;
}

/* A line comment whose backslash-newline splice continues the comment, \
   so this line is still a comment with ( unbalanced [ delimiters. */
int describe(char c) {
    const char *label = "value can't be { negative } or ( odd )";
    /* continued string with a line-continuation and a } brace inside: */
    const char *path = "C:\\logs\\out with a } brace and a ( paren \
still the same string literal";
    (void)label; (void)path;
    return c == ')' ? 1 : 0;
}

#error don't ship this build without ECC enabled
#warning the (legacy) path is deprecated; migrate to ring_write
