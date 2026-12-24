/* stb single-file library implementations for Hwaro image processing
 *
 * Vendored versions (update these when upgrading headers):
 *   stb_image.h        v2.30 (+ palette-init backports, see stb_image.h "hwaro:")
 *   stb_image_write.h  v1.16
 *   stb_image_resize2.h v2.18
 *   stb_truetype.h     v1.26
 *
 * Source: https://github.com/nothings/stb
 */

/* Windows: Crystal passes UTF-8 paths; without these stb opens them with
 * fopen in the ANSI code page, so a Korean slug or a non-ASCII user profile
 * can't be read or written. No effect elsewhere. */
#define STBI_WINDOWS_UTF8
#define STBIW_WINDOWS_UTF8

/* A failed stb assertion used to abort the whole build (assert -> SIGABRT):
 * one hostile or corrupt image took every other page down with it. The
 * decode/resize entry points at the bottom of this file run under a
 * per-thread guard instead: an assertion inside one of them longjmps back to
 * its wrapper, which reports the image as undecodable/unresizable (NULL) like
 * any other failure, and the build skips it. Outside a guard a failed
 * assertion still aborts, as before.
 *
 * The jump never crosses a Crystal frame: wrapper -> stb -> assert -> wrapper.
 * What stb had allocated for the failing call is leaked (bounded by one image
 * per failure); the FILE is closed by the wrapper, which owns it. */
#include <limits.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#if defined(_MSC_VER)
#define HWARO_TLS __declspec(thread)
#else
#define HWARO_TLS _Thread_local
#endif
static HWARO_TLS jmp_buf *hwaro_stb_guard;
static void hwaro_stb_assert_fail(const char *expr, const char *file, int line) {
    if (hwaro_stb_guard) longjmp(*hwaro_stb_guard, 1);
    fprintf(stderr, "%s:%d: stb assertion failed: %s\n", file, line, expr);
    abort();
}
#define STBI_ASSERT(x) ((x) ? (void)0 : hwaro_stb_assert_fail(#x, __FILE__, __LINE__))
#define STBIR_ASSERT(x) ((x) ? (void)0 : hwaro_stb_assert_fail(#x, __FILE__, __LINE__))

/* Zeroed: a JPEG that ends before its scan data "decodes" to a buffer nothing
 * was written to, which published whatever the process had there before. */
#define STBI_MALLOC(sz) calloc(1, sz)
#define STBI_REALLOC(p, newsz) realloc(p, newsz)
#define STBI_FREE(p) free(p)

/* Decoders hwaro never needs. Sources are JPEG/PNG/BMP (IMAGE_EXTENSIONS), and
 * the OG renderer decodes a configured logo/background, which may also be a
 * GIF. stb picks a decoder by sniffing the CONTENT, not the extension, so a
 * contributed `photo.png` holding PSD/PIC/PNM/HDR bytes — or, for TGA (which
 * has no magic number and is tried last), arbitrary bytes — would otherwise
 * reach that decoder. Compiled out, such a file fails to decode and is
 * skipped like any other corrupt image. */
#define STBI_NO_PSD
#define STBI_NO_PIC
#define STBI_NO_PNM
#define STBI_NO_HDR
#define STBI_NO_TGA

#define STB_IMAGE_IMPLEMENTATION
#include "stb_image.h"

/* PNG deflate through zlib instead of stb's built-in compressor.
 *
 * stb_image_write ships a small hash-chain deflate that is both slower and
 * markedly weaker than zlib's. Measured on a 1200x630 RGBA OG image
 * (-O2, Apple M-series), encoding the whole PNG:
 *
 *   stb's compressor (level 8)   15.3 ms   203,152 bytes
 *   zlib level 3                  6.6 ms   174,733 bytes
 *   zlib level 4                  9.4 ms   144,187 bytes
 *   zlib level 6                 14.6 ms   128,976 bytes
 *
 * Level 4 is faster AND smaller than what stb produced, which is why it is
 * the default here: OG image generation dominates a real site's build (567 ms
 * of a 943 ms docs build), and the images it emits also ship to every social
 * crawler that fetches them.
 *
 * libz is already a hard dependency of every hwaro build — Crystal's
 * `compress/deflate`, required by src/core/build/remote_data.cr, links it —
 * so this adds no new library. The encoded pixels are unchanged: PNG is
 * lossless and only the IDAT deflate stream differs, so cached OG images
 * stay valid and RENDER_REVISION deliberately does NOT move.
 */
#include <stdlib.h>
/* Windows: Crystal's toolchain ships zlib's library but not its header.
 * (Nested: a preprocessor without __has_include can't parse it in an
 * `&&` with the defined() test.) */
#if defined(_WIN32) && defined(__has_include)
#if !__has_include(<zlib.h>)
#define HWARO_NO_ZLIB_H 1
#endif
#endif
#ifdef HWARO_NO_ZLIB_H
/* The two zlib 1.x entry points used below, verbatim. */
typedef unsigned long uLong;
typedef uLong uLongf;
typedef unsigned char Bytef;
#define Z_OK 0
extern uLong compressBound(uLong sourceLen);
extern int compress2(Bytef *dest, uLongf *destLen, const Bytef *source,
                     uLong sourceLen, int level);
#else
#include <zlib.h>
#endif

#define HWARO_PNG_ZLIB_LEVEL 4

/* stb passes `stbi_write_png_compression_level` (its own default, 8) as
 * `quality`. That number indexes stb's compressor, not zlib's — the two
 * scales are unrelated, and zlib's 8 costs 40 ms for 5 KB less than level 4 —
 * so it is deliberately ignored. hwaro never sets that global.
 *
 * Returns a buffer stb frees with STBIW_FREE (plain free), or NULL, which
 * stb propagates as a failed write. */
static unsigned char *hwaro_png_zlib_compress(unsigned char *data, int data_len,
                                              int *out_len, int quality) {
    (void)quality;
    if (data_len < 0) return NULL;
    uLongf bound = compressBound((uLong)data_len);
    unsigned char *out = (unsigned char *)malloc(bound ? bound : 1);
    if (!out) return NULL;
    if (compress2(out, &bound, data, (uLong)data_len, HWARO_PNG_ZLIB_LEVEL) != Z_OK) {
        free(out);
        return NULL;
    }
    *out_len = (int)bound;
    return out;
}

#define STBIW_ZLIB_COMPRESS hwaro_png_zlib_compress
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#define STB_IMAGE_RESIZE_IMPLEMENTATION
#include "stb_image_resize2.h"

/* stb_truetype believes every offset, count and size in the font file, so a
 * malformed font (og.auto_image.font_path) read or wrote outside its buffers,
 * recursed without end, or aborted the build. stb_truetype.h carries hooks
 * ("hwaro:") for the three checks below; a failed one drops the glyph. */
#define STBTT_assert(x) ((x) ? (void)0 : hwaro_stb_assert_fail(#x, __FILE__, __LINE__))

/* The font file being read (see hwaro_tt_run). */
static HWARO_TLS const unsigned char *hwaro_tt_lo;
static HWARO_TLS size_t hwaro_tt_len;
#define HWARO_TT_LEFT(p) ((size_t)((const unsigned char *)(p) - hwaro_tt_lo) <= hwaro_tt_len ? hwaro_tt_len - (size_t)((const unsigned char *)(p) - hwaro_tt_lo) : 0)
#define HWARO_TT_CHECK(p, n) STBTT_assert(HWARO_TT_LEFT(p) >= (size_t)(n))

/* Steps one glyph may take. A complex glyph at the largest size takes under a
 * million. */
#define HWARO_TT_MAX_WORK 20000000
static HWARO_TLS long long hwaro_tt_work;
#define HWARO_TT_WORK(n) STBTT_assert((hwaro_tt_work -= (n)) > 0)

/* Glyphs built from other glyphs. */
#define HWARO_TT_MAX_DEPTH 32
static HWARO_TLS int hwaro_tt_depth;

/* Allocations of the current run, so that an abandoned one leaks nothing. */
typedef struct hwaro_tt_block {
    struct hwaro_tt_block *prev, *next;
} hwaro_tt_block;
static HWARO_TLS hwaro_tt_block *hwaro_tt_blocks;

static void *hwaro_tt_malloc(size_t size) {
    /* Also what a negative size turns into. */
    if (size > INT_MAX) return NULL;
    hwaro_tt_block *b = (hwaro_tt_block *)calloc(1, sizeof(*b) + size);
    if (!b) return NULL;
    b->next = hwaro_tt_blocks;
    if (b->next) b->next->prev = b;
    hwaro_tt_blocks = b;
    return b + 1;
}

static void hwaro_tt_free(void *p) {
    if (!p) return;
    hwaro_tt_block *b = (hwaro_tt_block *)p - 1;
    if (b->next) b->next->prev = b->prev;
    if (b->prev) b->prev->next = b->next;
    else hwaro_tt_blocks = b->next;
    free(b);
}
#define STBTT_malloc(x, u) ((void)(u), hwaro_tt_malloc(x))
#define STBTT_free(x, u) ((void)(u), hwaro_tt_free(x))

#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

#include <limits.h>
#include <stdlib.h>
#include <string.h>

/* ---- Thin C wrappers for stb_truetype (opaque pointer for Crystal) ---- */

typedef struct {
    stbtt_fontinfo info;
    const unsigned char *data;
    size_t len;
} hwaro_font;

/* Runs `fn` with the font's bytes as the only readable range and a fresh work
 * budget. Returns 0 when it had to be abandoned (a read outside the file, a
 * failed assertion, the budget used up); what it had allocated is freed. */
static int hwaro_tt_run(const hwaro_font *font, void (*fn)(const hwaro_font *, void *), void *arg) {
    jmp_buf jb;
    jmp_buf *prev = hwaro_stb_guard;
    volatile int ok = 0;
    hwaro_tt_lo = font->data;
    hwaro_tt_len = font->len;
    hwaro_tt_work = HWARO_TT_MAX_WORK;
    hwaro_tt_depth = 0;
    hwaro_stb_guard = &jb;
    if (setjmp(jb) == 0) {
        fn(font, arg);
        ok = 1;
    }
    hwaro_stb_guard = prev;
    while (hwaro_tt_blocks) hwaro_tt_free(hwaro_tt_blocks + 1);
    return ok;
}

hwaro_font *hwaro_font_alloc(void) {
    return (hwaro_font *)calloc(1, sizeof(hwaro_font));
}

void hwaro_font_free(hwaro_font *font) {
    free(font);
}

typedef struct { hwaro_font *font; int index, ok; } hwaro_tt_init_args;

static void hwaro_tt_init(const hwaro_font *f, void *arg) {
    hwaro_tt_init_args *a = (hwaro_tt_init_args *)arg;
    int ascent, descent;
    /* For TTC (TrueType Collection) files, we need to resolve the actual
       byte offset from the font index. stbtt_GetFontOffsetForIndex handles
       both TTC and plain TTF files correctly (returns 0 for plain TTF). */
    int offset = stbtt_GetFontOffsetForIndex(f->data, a->index);
    if (offset < 0 || !stbtt_InitFont(&a->font->info, f->data, offset)) return;
    /* The pixel height is divided by this. */
    stbtt_GetFontVMetrics(&f->info, &ascent, &descent, NULL);
    a->ok = ascent > descent;
}

int hwaro_font_init(hwaro_font *font, const unsigned char *data, int len, int font_index) {
    hwaro_tt_init_args a = {font, font_index, 0};
    if (len <= 0) return 0;
    font->data = data;
    font->len = (size_t)len;
    return hwaro_tt_run(font, hwaro_tt_init, &a) && a.ok;
}

typedef struct { int codepoint, glyph; } hwaro_tt_glyph_args;

static void hwaro_tt_find_glyph(const hwaro_font *f, void *arg) {
    hwaro_tt_glyph_args *a = (hwaro_tt_glyph_args *)arg;
    a->glyph = stbtt_FindGlyphIndex(&f->info, a->codepoint);
}

/* Returns 1 if the font defines a glyph for the given Unicode codepoint,
   0 otherwise. Used to detect CJK coverage (a Latin-only font returns 0 for
   e.g. Hangul, so the renderer can pick a CJK-capable font instead of
   emitting "tofu" boxes). */
int hwaro_font_has_glyph(const hwaro_font *font, int codepoint) {
    hwaro_tt_glyph_args a = {codepoint, 0};
    return hwaro_tt_run(font, hwaro_tt_find_glyph, &a) && a.glyph != 0;
}

typedef struct { float pixels, scale; } hwaro_tt_scale_args;

static void hwaro_tt_scale(const hwaro_font *f, void *arg) {
    hwaro_tt_scale_args *a = (hwaro_tt_scale_args *)arg;
    a->scale = stbtt_ScaleForPixelHeight(&f->info, a->pixels);
}

float hwaro_font_scale_for_pixel_height(const hwaro_font *font, float pixels) {
    hwaro_tt_scale_args a = {pixels, 0};
    hwaro_tt_run(font, hwaro_tt_scale, &a);
    return a.scale;
}

static void hwaro_tt_vmetrics(const hwaro_font *f, void *arg) {
    int *m = (int *)arg;
    stbtt_GetFontVMetrics(&f->info, &m[0], &m[1], &m[2]);
}

void hwaro_font_get_vmetrics(const hwaro_font *font, int *ascent, int *descent, int *line_gap) {
    int m[3] = {0, 0, 0};
    hwaro_tt_run(font, hwaro_tt_vmetrics, m);
    *ascent = m[0];
    *descent = m[1];
    *line_gap = m[2];
}

/* Decode one UTF-8 sequence at `p` (NUL-terminated), storing the codepoint in
 * `*out` and returning how many bytes were actually consumed — never more than
 * the string holds.
 *
 * Advancing by the sequence's nominal length is wrong for truncated input: a
 * string ending in a lone lead byte (0xF0) or a stray continuation byte would
 * step the cursor PAST the NUL terminator, and the loop would then read heap
 * memory past the end of the string until it happened to hit a zero byte.
 * Crystal strings carry whatever bytes were on disk (front matter is not
 * UTF-8 validated), so titles really can arrive truncated. Invalid bytes
 * decode as U+FFFD and consume exactly one byte, which is what every other
 * decoder in the codebase does. */
static int hwaro_utf8_next(const char *p, int *out) {
    unsigned char c = (unsigned char)p[0];
    int need, codepoint;

    if (c < 0x80) { *out = c; return 1; }
    if (c < 0xC0) { *out = 0xFFFD; return 1; } /* stray continuation byte */
    if (c < 0xE0) { need = 1; codepoint = c & 0x1F; }
    else if (c < 0xF0) { need = 2; codepoint = c & 0x0F; }
    else if (c < 0xF8) { need = 3; codepoint = c & 0x07; }
    else { *out = 0xFFFD; return 1; }

    for (int i = 1; i <= need; i++) {
        unsigned char cc = (unsigned char)p[i];
        if ((cc & 0xC0) != 0x80) { *out = 0xFFFD; return 1; } /* truncated */
        codepoint = (codepoint << 6) | (cc & 0x3F);
    }
    *out = codepoint;
    return need + 1;
}

/* One character of a text: its place, and where to draw it (`pixels` NULL to
 * only measure). */
typedef struct {
    int prev_codepoint, codepoint;
    float x, scale, baseline;
    unsigned char *pixels;
    int buf_w, buf_h;
    unsigned int color;
    float opacity;
} hwaro_tt_text;

static void hwaro_tt_kern(const hwaro_font *f, void *arg) {
    hwaro_tt_text *t = (hwaro_tt_text *)arg;
    t->x += t->scale * stbtt_GetCodepointKernAdvance(&f->info, t->prev_codepoint, t->codepoint);
}

static void hwaro_tt_advance(const hwaro_font *f, void *arg) {
    hwaro_tt_text *t = (hwaro_tt_text *)arg;
    int advance, lsb;
    stbtt_GetCodepointHMetrics(&f->info, t->codepoint, &advance, &lsb);
    t->x += t->scale * advance;
}

/* A glyph's bitmap is as large as the font says the glyph is. */
#define HWARO_TT_MAX_BITMAP (64 * 1024 * 1024)

static void hwaro_tt_draw(const hwaro_font *f, void *arg) {
    hwaro_tt_text *t = (hwaro_tt_text *)arg;
    int gw, gh, xoff, yoff, x0, y0, x1, y1;
    stbtt_GetCodepointBitmapBox(&f->info, t->codepoint, t->scale, t->scale, &x0, &y0, &x1, &y1);
    if (x1 <= x0 || y1 <= y0 || ((double)x1 - x0) * ((double)y1 - y0) > HWARO_TT_MAX_BITMAP) return;
    unsigned char *glyph_bmp = stbtt_GetCodepointBitmap(&f->info, t->scale, t->scale, t->codepoint, &gw, &gh, &xoff, &yoff);
    if (!glyph_bmp) return;

    unsigned char r = (t->color >> 16) & 0xFF;
    unsigned char g = (t->color >> 8) & 0xFF;
    unsigned char b = t->color & 0xFF;
    int bx = (int)(t->x + xoff);
    int by = (int)(t->baseline + yoff);
    for (int gy = 0; gy < gh; gy++) {
        int py = by + gy;
        if (py < 0 || py >= t->buf_h) continue;
        for (int gx = 0; gx < gw; gx++) {
            int px = bx + gx;
            if (px < 0 || px >= t->buf_w) continue;
            float alpha = (glyph_bmp[gy * gw + gx] / 255.0f) * t->opacity;
            if (alpha <= 0) continue;
            unsigned char *p = t->pixels + (py * t->buf_w + px) * 4;
            unsigned char dr = p[0];
            unsigned char dg = p[1];
            unsigned char db = p[2];
            unsigned char da = p[3];
            p[0] = (unsigned char)(dr + (r - dr) * alpha);
            p[1] = (unsigned char)(dg + (g - dg) * alpha);
            p[2] = (unsigned char)(db + (b - db) * alpha);
            float new_a = da / 255.0f + alpha * (1.0f - da / 255.0f);
            p[3] = (unsigned char)(new_a * 255);
        }
    }
    stbtt_FreeBitmap(glyph_bmp, NULL);
}

/* Each step is its own run: a glyph the font has no usable data for is left
 * out, and the rest of the text is still set. */
static float hwaro_tt_set_text(const hwaro_font *font, hwaro_tt_text *t, const char *text) {
    const char *p = text;
    while (*p) {
        p += hwaro_utf8_next(p, &t->codepoint);
        if (t->prev_codepoint) hwaro_tt_run(font, hwaro_tt_kern, t);
        if (t->pixels) hwaro_tt_run(font, hwaro_tt_draw, t);
        hwaro_tt_run(font, hwaro_tt_advance, t);
        t->prev_codepoint = t->codepoint;
    }
    return t->x;
}

/* Measure text width in pixels for a given string (UTF-8) at a given scale */
float hwaro_font_measure_text(const hwaro_font *font, const char *text, float scale) {
    hwaro_tt_text t = {0};
    t.scale = scale;
    return hwaro_tt_set_text(font, &t, text);
}

/* Render text onto an RGBA buffer. Color is 0xRRGGBB. Returns final x position. */
float hwaro_font_render_text(const hwaro_font *font, unsigned char *pixels, int buf_w, int buf_h,
                             float x, float y, float scale, const char *text,
                             unsigned int color, float opacity) {
    int ascent, descent, line_gap;
    hwaro_font_get_vmetrics(font, &ascent, &descent, &line_gap);
    hwaro_tt_text t = {0};
    t.x = x;
    t.scale = scale;
    t.baseline = y + scale * ascent;
    t.pixels = pixels;
    t.buf_w = buf_w;
    t.buf_h = buf_h;
    t.color = color;
    t.opacity = opacity;
    return hwaro_tt_set_text(font, &t, text);
}

/* ---- In-memory JPEG writer for LQIP ---- */

typedef struct {
    unsigned char *buf;
    int            len;
    int            cap;
    int            failed;
} hwaro_membuf;

static void hwaro_membuf_write(void *context, void *data, int size) {
    hwaro_membuf *mb = (hwaro_membuf *)context;
    if (mb->failed) return;
    if (size < 0 || mb->len > INT_MAX - size) {
        /* len + size would overflow int */
        free(mb->buf);
        mb->buf = NULL;
        mb->len = 0;
        mb->cap = 0;
        mb->failed = 1;
        return;
    }
    if (mb->len + size > mb->cap) {
        int needed = mb->len + size;
        /* Double capacity, guarding against overflow */
        int new_cap = (mb->cap <= INT_MAX / 2) ? mb->cap * 2 : INT_MAX;
        if (new_cap < needed) new_cap = needed;
        unsigned char *new_buf = (unsigned char *)realloc(mb->buf, new_cap);
        if (!new_buf) {
            free(mb->buf);
            mb->buf = NULL;
            mb->len = 0;
            mb->cap = 0;
            mb->failed = 1;
            return;
        }
        mb->buf = new_buf;
        mb->cap = new_cap;
    }
    memcpy(mb->buf + mb->len, data, size);
    mb->len += size;
}

/*
 * Encode pixel data as JPEG into a malloc'd buffer.
 * Caller must free(*out_buf) when done.
 * Returns 1 on success, 0 on failure.
 */
int hwaro_write_jpg_to_mem(const unsigned char *pixels, int w, int h, int comp,
                           int quality, unsigned char **out_buf, int *out_len) {
    if (w <= 0 || h <= 0 || comp <= 0 || !pixels) {
        *out_buf = NULL;
        *out_len = 0;
        return 0;
    }
    /* Guard against integer overflow: check w * h * comp without overflowing.
     * INT_MAX / h / comp gives the maximum safe w value. */
    if (w > INT_MAX / h || w * h > INT_MAX / comp) {
        *out_buf = NULL;
        *out_len = 0;
        return 0;
    }
    hwaro_membuf mb;
    mb.cap = w * h * comp;
    if (mb.cap < 1024) mb.cap = 1024;
    mb.buf = (unsigned char *)malloc(mb.cap);
    mb.len = 0;
    mb.failed = 0;
    if (!mb.buf) {
        *out_buf = NULL;
        *out_len = 0;
        return 0;
    }
    int ok = stbi_write_jpg_to_func(hwaro_membuf_write, &mb, w, h, comp, pixels, quality);
    if (!ok || mb.failed || !mb.buf) {
        free(mb.buf);
        *out_buf = NULL;
        *out_len = 0;
        return 0;
    }
    *out_buf = mb.buf;
    *out_len = mb.len;
    return 1;
}

/* ---- Guarded entry points (see the assertion note at the top) ---- */

unsigned char *hwaro_stbi_load(const char *filename, int *x, int *y, int *comp, int req_comp) {
    FILE *f = stbi__fopen(filename, "rb");
    if (!f) return NULL;
    jmp_buf jb;
    jmp_buf *prev = hwaro_stb_guard;
    unsigned char *volatile result = NULL;
    hwaro_stb_guard = &jb;
    if (setjmp(jb) == 0) result = stbi_load_from_file(f, x, y, comp, req_comp);
    hwaro_stb_guard = prev;
    fclose(f);
    return result;
}

int hwaro_stbi_info(const char *filename, int *x, int *y, int *comp) {
    FILE *f = stbi__fopen(filename, "rb");
    if (!f) return 0;
    jmp_buf jb;
    jmp_buf *prev = hwaro_stb_guard;
    volatile int result = 0;
    hwaro_stb_guard = &jb;
    if (setjmp(jb) == 0) result = stbi_info_from_file(f, x, y, comp);
    hwaro_stb_guard = prev;
    fclose(f);
    return result;
}

unsigned char *hwaro_stbir_resize_uint8_srgb(const unsigned char *input_pixels, int input_w, int input_h,
                                             int input_stride_in_bytes, unsigned char *output_pixels,
                                             int output_w, int output_h, int output_stride_in_bytes,
                                             int pixel_layout) {
    jmp_buf jb;
    jmp_buf *prev = hwaro_stb_guard;
    unsigned char *volatile result = NULL;
    hwaro_stb_guard = &jb;
    if (setjmp(jb) == 0)
        result = stbir_resize_uint8_srgb(input_pixels, input_w, input_h, input_stride_in_bytes, output_pixels,
                                         output_w, output_h, output_stride_in_bytes, (stbir_pixel_layout)pixel_layout);
    hwaro_stb_guard = prev;
    return result;
}
