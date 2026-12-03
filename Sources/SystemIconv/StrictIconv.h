#include <iconv.h>
#include <stddef.h>

// All offered encodings are stateless. Reject incomplete input and substitutions.
static inline ptrdiff_t war_convert(const char *from, const char *to, const void *source,
                                    size_t length, void *target, size_t capacity) {
    iconv_t converter = iconv_open(to, from);
    if (converter == (iconv_t)-1) return -1;
    char *input = (char *)source;
    char *output = (char *)target;
    size_t remaining = capacity;
    size_t result = iconv(converter, &input, &length, &output, &remaining);
    iconv_close(converter);
    return result == 0 && length == 0 ? (ptrdiff_t)(capacity - remaining) : -1;
}
