// snap: run a program in a PTY, feed its output to libghostty-vt, and print
// the screen when the output stops. Terminal queries get real answers.
//
// snap [-c cols] [-r rows] [-s settle_ms] [-t timeout_ms] [-k keys]...
//      [-S dark|light|none] [-b background] -- cmd args
//
// Each -k sends its keys after the screen settles, then waits for it to
// settle again. Keys use \e, \r, \n, \t and \xNN escapes; \, waits too.
//
// Output: per row, the text, then the style runs. A cell's style is what
// shows: resolved colors, and only attributes that are visible on it.

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <ghostty/vt.h>
#include <poll.h>
#include <pty.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

static int master = -1;

static long long now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void write_pty(GhosttyTerminal t, void *ud, const uint8_t *data, size_t len) {
  (void)t;
  (void)ud;
  while (len > 0) {
    ssize_t n = write(master, data, len);
    if (n <= 0) {
      if (errno == EINTR || errno == EAGAIN) continue;
      return;
    }
    data += n;
    len -= (size_t)n;
  }
}

static bool size_cb(GhosttyTerminal t, void *ud, GhosttySizeReportSize *out);

static uint16_t COLS = 100, ROWS = 30;
static const uint32_t CELL_W = 8, CELL_H = 16;

static bool size_cb(GhosttyTerminal t, void *ud, GhosttySizeReportSize *out) {
  (void)t;
  (void)ud;
  out->rows = ROWS;
  out->columns = COLS;
  out->cell_width = CELL_W;
  out->cell_height = CELL_H;
  return true;
}


// libghostty-vt leaves OSC color queries unanswered; Ghostty answers them,
// so this does, with the terminal's own colors.
static GhosttyTerminal TERM_FOR_OSC;
static char osc[512];
static int osc_len = -1; // -1: not in an OSC
static bool osc_esc = false;

static void reply_color(const char *code, GhosttyColorRgb c, const char *end) {
  char out[64];
  int n = snprintf(out, sizeof out, "\x1b]%s;rgb:%02x%02x/%02x%02x/%02x%02x%s", code, c.r, c.r, c.g, c.g, c.b, c.b, end);
  write_pty(TERM_FOR_OSC, NULL, (const uint8_t *)out, (size_t)n);
}

static void answer_osc(const char *body, const char *end) {
  GhosttyColorRgb c;
  if (strcmp(body, "10;?") == 0 &&
      ghostty_terminal_get(TERM_FOR_OSC, GHOSTTY_TERMINAL_DATA_COLOR_FOREGROUND, &c) == GHOSTTY_SUCCESS)
    reply_color("10", c, end);
  else if (strcmp(body, "11;?") == 0 &&
           ghostty_terminal_get(TERM_FOR_OSC, GHOSTTY_TERMINAL_DATA_COLOR_BACKGROUND, &c) == GHOSTTY_SUCCESS)
    reply_color("11", c, end);
  else if (strcmp(body, "12;?") == 0) {
    if (ghostty_terminal_get(TERM_FOR_OSC, GHOSTTY_TERMINAL_DATA_COLOR_CURSOR, &c) != GHOSTTY_SUCCESS)
      ghostty_terminal_get(TERM_FOR_OSC, GHOSTTY_TERMINAL_DATA_COLOR_FOREGROUND, &c);
    reply_color("12", c, end);
  } else if (strncmp(body, "4;", 2) == 0) {
    GhosttyColorRgb palette[256];
    if (ghostty_terminal_get(TERM_FOR_OSC, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, palette) != GHOSTTY_SUCCESS) return;
    // Pairs of index and "?".
    char copy[512];
    snprintf(copy, sizeof copy, "%s", body + 2);
    char *save = NULL;
    for (char *idx = strtok_r(copy, ";", &save); idx; idx = strtok_r(NULL, ";", &save)) {
      char *spec = strtok_r(NULL, ";", &save);
      if (!spec || strcmp(spec, "?") != 0) continue;
      int i = atoi(idx);
      if (i < 0 || i > 255) continue;
      char code[16];
      snprintf(code, sizeof code, "4;%d", i);
      reply_color(code, palette[i], end);
    }
  }
}

// Kitty images sent zlib-compressed (o=z) crash libghostty-vt's inflate, so
// they're inflated here and passed on raw. Ghostty stores the same pixels.
static bool held_esc;
static uint8_t *apc;
static size_t apc_len, apc_cap;
static int apc_state; // 0 none, 1 in APC, 2 ESC seen in APC
static char z_control[512];
static uint8_t *z_data;
static size_t z_len, z_cap;
static bool z_open;

static void append(uint8_t **buf, size_t *len, size_t *cap, const uint8_t *data, size_t n) {
  if (*len + n > *cap) {
    *cap = (*len + n) * 2 + 4096;
    *buf = realloc(*buf, *cap);
  }
  memcpy(*buf + *len, data, n);
  *len += n;
}

static const char B64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static size_t b64_decode(const uint8_t *in, size_t n, uint8_t *out) {
  int val = 0, bits = -8;
  size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    const char *p = memchr(B64, in[i], 64);
    if (!p) continue;
    val = (val << 6) + (int)(p - B64);
    bits += 6;
    if (bits >= 0) {
      out[o++] = (uint8_t)((val >> bits) & 0xFF);
      bits -= 8;
    }
  }
  return o;
}

static char *b64_encode(const uint8_t *in, size_t n, size_t *out_len) {
  char *out = malloc(((n + 2) / 3) * 4 + 1);
  size_t o = 0;
  for (size_t i = 0; i < n; i += 3) {
    uint32_t v = (uint32_t)in[i] << 16 | (i + 1 < n ? (uint32_t)in[i + 1] << 8 : 0) | (i + 2 < n ? in[i + 2] : 0);
    out[o++] = B64[(v >> 18) & 63];
    out[o++] = B64[(v >> 12) & 63];
    out[o++] = i + 1 < n ? B64[(v >> 6) & 63] : '=';
    out[o++] = i + 2 < n ? B64[v & 63] : '=';
  }
  *out_len = o;
  return out;
}

// The value of key `k` in a Kitty control string, or -1.
static long control_value(const char *control, char k) {
  for (const char *p = control; *p; p++) {
    if ((p == control || p[-1] == ',') && p[0] == k && p[1] == '=') return strtol(p + 2, NULL, 10);
  }
  return -1;
}

static bool control_has(const char *control, const char *pair) {
  size_t n = strlen(pair);
  for (const char *p = control; *p; p++)
    if ((p == control || p[-1] == ',') && strncmp(p, pair, n) == 0 && (p[n] == ',' || p[n] == 0)) return true;
  return false;
}

static void emit_inflated(GhosttyTerminal term) {
  size_t raw_cap = z_len;
  uint8_t *compressed = malloc(z_len + 1);
  size_t clen = b64_decode(z_data, z_len, compressed);
  long w = control_value(z_control, 's'), h = control_value(z_control, 'v');
  long f = control_value(z_control, 'f');
  raw_cap = (size_t)(w > 0 ? w : 1) * (size_t)(h > 0 ? h : 1) * (f == 24 ? 3 : 4) + 64;
  uint8_t *raw = malloc(raw_cap);
  uLongf raw_len = raw_cap;
  if (uncompress(raw, &raw_len, compressed, clen) == Z_OK) {
    // The same command without o=z, in one piece.
    char control[512];
    size_t c = 0;
    char copy[512];
    snprintf(copy, sizeof copy, "%s", z_control);
    char *save = NULL;
    for (char *kv = strtok_r(copy, ",", &save); kv; kv = strtok_r(NULL, ",", &save)) {
      if (strcmp(kv, "o=z") == 0 || strncmp(kv, "m=", 2) == 0) continue;
      c += (size_t)snprintf(control + c, sizeof control - c, "%s%s", c ? "," : "", kv);
    }
    size_t elen;
    char *encoded = b64_encode(raw, raw_len, &elen);
    uint8_t head[600];
    int hn = snprintf((char *)head, sizeof head, "\x1b_G%s;", control);
    ghostty_terminal_vt_write(term, head, (size_t)hn);
    ghostty_terminal_vt_write(term, (const uint8_t *)encoded, elen);
    ghostty_terminal_vt_write(term, (const uint8_t *)"\x1b\\", 2);
    free(encoded);
  }
  free(raw);
  free(compressed);
  z_len = 0;
  z_open = false;
}

static void handle_apc(GhosttyTerminal term) {
  // apc holds what came between ESC _ and ESC \.
  if (apc_len == 0 || apc[0] != 'G') goto pass;
  uint8_t *semi = memchr(apc, ';', apc_len);
  size_t clen = semi ? (size_t)(semi - apc - 1) : apc_len - 1;
  char control[512];
  if (clen >= sizeof control) goto pass;
  memcpy(control, apc + 1, clen);
  control[clen] = 0;
  const uint8_t *payload = semi ? semi + 1 : apc + apc_len;
  size_t plen = (size_t)(apc + apc_len - payload);
  if (z_open) {
    append(&z_data, &z_len, &z_cap, payload, plen);
    if (control_value(control, 'm') != 1) emit_inflated(term);
    return;
  }
  if (control_has(control, "o=z")) {
    snprintf(z_control, sizeof z_control, "%s", control);
    z_len = 0;
    z_open = true;
    append(&z_data, &z_len, &z_cap, payload, plen);
    if (control_value(control, 'm') != 1) emit_inflated(term);
    return;
  }
pass:
  ghostty_terminal_vt_write(term, (const uint8_t *)"\x1b_", 2);
  ghostty_terminal_vt_write(term, apc, apc_len);
  ghostty_terminal_vt_write(term, (const uint8_t *)"\x1b\\", 2);
}

// Feeds output to the terminal, answering each color query in order.
static void feed(GhosttyTerminal term, const uint8_t *buf, size_t n) {
  size_t from = 0;
  if (held_esc) {
    held_esc = false;
    if (n == 0 || buf[0] != '_') ghostty_terminal_vt_write(term, (const uint8_t *)"\x1b", 1);
  }
  for (size_t i = 0; i < n; i++) {
    uint8_t b = buf[i];
    if (apc_state) {
      if (apc_state == 2 && b == '\\') {
        apc_len--; // the ESC
        handle_apc(term);
        apc_state = 0;
        apc_len = 0;
        from = i + 1;
        continue;
      }
      apc_state = b == 0x1b ? 2 : 1;
      append(&apc, &apc_len, &apc_cap, &b, 1);
      continue;
    }
    if (osc_len < 0) {
      if (osc_esc && b == '_') {
        // An APC starts: everything before its ESC goes on now.
        if (i >= 1 + from) ghostty_terminal_vt_write(term, buf + from, i - 1 - from);
        apc_state = 1;
        apc_len = 0;
        osc_esc = false;
        continue;
      }
      if (osc_esc && b == ']') osc_len = 0;
      osc_esc = b == 0x1b;
      continue;
    }
    const char *end = NULL;
    if (b == 0x07) end = "\x07";
    else if (osc_esc && b == '\\') end = "\x1b\\";
    if (end) {
      if (b == '\\') osc_len--; // drop the ESC before it
      osc[osc_len < 0 ? 0 : osc_len] = 0;
      ghostty_terminal_vt_write(term, buf + from, i + 1 - from);
      from = i + 1;
      answer_osc(osc, end);
      osc_len = -1;
      osc_esc = false;
      continue;
    }
    osc_esc = b == 0x1b;
    if (osc_len < (int)sizeof osc - 1) osc[osc_len++] = (char)b;
    else osc_len = -1;
  }
  if (!apc_state && from < n) {
    // A trailing ESC may start an APC in the next read; hold it back.
    if (osc_esc && osc_len < 0) {
      if (n - 1 > from) ghostty_terminal_vt_write(term, buf + from, n - 1 - from);
      held_esc = true;
    } else {
      ghostty_terminal_vt_write(term, buf + from, n - from);
    }
  }
}

// The color scheme report (CSI ?996n): "dark", "light" or "none" (no answer).
static const char *SCHEME = "dark";

static bool scheme_cb(GhosttyTerminal t, void *ud, GhosttyColorScheme *out) {
  (void)t;
  (void)ud;
  if (strcmp(SCHEME, "none") == 0) return false;
  *out = strcmp(SCHEME, "light") == 0 ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK;
  return true;
}

static size_t unescape(const char *in, char *out) {
  size_t n = 0;
  for (const char *p = in; *p; p++) {
    if (*p != '\\' || !p[1]) {
      out[n++] = *p;
      continue;
    }
    p++;
    switch (*p) {
    case 'e': out[n++] = 27; break;
    case 'r': out[n++] = '\r'; break;
    case 'n': out[n++] = '\n'; break;
    case 't': out[n++] = '\t'; break;
    case 'x': {
      char hex[3] = {p[1], p[2], 0};
      out[n++] = (char)strtol(hex, NULL, 16);
      p += 2;
      break;
    }
    default: out[n++] = *p;
    }
  }
  return n;
}

// Reads output until none comes for settle_ms, or timeout_ms passes.
// Returns false when the child closed the PTY.
static bool pump(GhosttyTerminal term, int settle_ms, int timeout_ms) {
  long long start = now_ms(), last = now_ms();
  uint8_t buf[65536];
  for (;;) {
    long long t = now_ms();
    if (t - last >= settle_ms || t - start >= timeout_ms) return true;
    struct pollfd p = {.fd = master, .events = POLLIN};
    int wait = (int)(settle_ms - (t - last));
    if (poll(&p, 1, wait) <= 0) continue;
    ssize_t n = read(master, buf, sizeof buf);
    if (n <= 0) {
      if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
      return false;
    }
    feed(term, buf, (size_t)n);
    last = now_ms();
  }
}

static void hex(char *out, GhosttyColorRgb c) { sprintf(out, "%02x%02x%02x", c.r, c.g, c.b); }

static void dump(GhosttyTerminal term) {
  GhosttyRenderState state;
  GhosttyRenderStateRowIterator rows;
  GhosttyRenderStateRowCells cells;
  ghostty_render_state_new(NULL, &state);
  ghostty_render_state_update(state, term);
  ghostty_render_state_row_iterator_new(NULL, &rows);
  ghostty_render_state_row_cells_new(NULL, &cells);
  ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rows);

  GhosttyColorRgb dfg, dbg;
  ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_FOREGROUND, &dfg);
  ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_BACKGROUND, &dbg);

  int y = 0;
  while (ghostty_render_state_row_iterator_next(rows)) {
    ghostty_render_state_row_get(rows, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells);
    char text[COLS * 16 + 1];
    size_t tn = 0;
    char styles[COLS][64];
    int x = 0;
    while (ghostty_render_state_row_cells_next(cells) && x < COLS) {
      GhosttyCell raw;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw);
      GhosttyCellWide wide;
      ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);
      uint32_t len = 0;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &len);
      uint32_t cps[16] = {0};
      if (len > 0 && len <= 16) {
        GhosttyCodepointBuffer buf = {.ptr = cps, .cap = 16};
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &buf);
      }
      bool blank = len == 0 || (len == 1 && cps[0] == ' ');
      if (wide == GHOSTTY_CELL_WIDE_SPACER_TAIL) {
        // The wide character before it already took this column.
      } else if (len == 0) {
        text[tn++] = ' ';
      } else {
        for (uint32_t i = 0; i < len && i < 16; i++) {
          uint32_t c = cps[i];
          if (c < 0x80) text[tn++] = (char)c;
          else if (c < 0x800) {
            text[tn++] = (char)(0xC0 | (c >> 6));
            text[tn++] = (char)(0x80 | (c & 0x3F));
          } else if (c < 0x10000) {
            text[tn++] = (char)(0xE0 | (c >> 12));
            text[tn++] = (char)(0x80 | ((c >> 6) & 0x3F));
            text[tn++] = (char)(0x80 | (c & 0x3F));
          } else {
            text[tn++] = (char)(0xF0 | (c >> 18));
            text[tn++] = (char)(0x80 | ((c >> 12) & 0x3F));
            text[tn++] = (char)(0x80 | ((c >> 6) & 0x3F));
            text[tn++] = (char)(0x80 | (c & 0x3F));
          }
        }
      }

      GhosttyStyle st;
      ghostty_style_default(&st);
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &st);
      GhosttyColorRgb fg = dfg, bg = dbg;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg);
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg);
      if (st.flags & GHOSTTY_STYLE_FLAG_INVERSE) {
        GhosttyColorRgb t = fg;
        fg = bg;
        bg = t;
      }
      char f[8], b[8];
      hex(f, fg);
      hex(b, bg);
      bool invisible = (st.flags & GHOSTTY_STYLE_FLAG_INVISIBLE) != 0;
      bool underline = GHOSTTY_STYLE_UNDERLINE(st) != GHOSTTY_SGR_UNDERLINE_NONE;
      bool strikethrough = (st.flags & GHOSTTY_STYLE_FLAG_STRIKETHROUGH) != 0;
      bool bold = (st.flags & GHOSTTY_STYLE_FLAG_BOLD) != 0;
      bool italic = (st.flags & GHOSTTY_STYLE_FLAG_ITALIC) != 0;
      bool faint = (st.flags & GHOSTTY_STYLE_FLAG_FAINT) != 0;
      // Only what can be seen: a blank cell shows its background, and lines
      // drawn through it, but not its text color, weight or slant.
      if ((blank || invisible) && memcmp(&bg, &dbg, sizeof bg) == 0 && !underline && !strikethrough)
        styles[x][0] = 0;
      else if (blank || invisible)
        snprintf(styles[x], 64, "bg=%s%s%s", b, underline ? " u" : "", strikethrough ? " s" : "");
      else
        snprintf(styles[x], 64, "fg=%s bg=%s%s%s%s%s%s", f, b, bold ? " b" : "", italic ? " i" : "",
                 faint ? " f" : "", underline ? " u" : "", strikethrough ? " s" : "");
      x++;
    }
    text[tn] = 0;
    printf("%02d|%s|\n", y, text);
    int run = 0;
    for (int i = 1; i <= x; i++) {
      if (i == x || strcmp(styles[i], styles[run]) != 0) {
        if (styles[run][0]) printf("  %d-%d %s\n", run, i - 1, styles[run]);
        run = i;
      }
    }
    y++;
  }
  bool visible = false, in_view = false;
  ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VISIBLE, &visible);
  ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_HAS_VALUE, &in_view);
  printf("cursor %s\n", visible && in_view ? "shown" : "hidden");
  ghostty_render_state_row_cells_free(cells);
  ghostty_render_state_row_iterator_free(rows);
  ghostty_render_state_free(state);
}


// Every image placement on screen: where it sits, its size, the part of the
// image it shows, and a hash of the image's pixels.
static void dump_images(GhosttyTerminal term) {
  GhosttyKittyGraphics graphics = NULL;
  if (ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics) != GHOSTTY_SUCCESS || !graphics)
    return;
  GhosttyKittyGraphicsPlacementIterator it;
  ghostty_kitty_graphics_placement_iterator_new(NULL, &it);
  ghostty_kitty_graphics_get(graphics, GHOSTTY_KITTY_GRAPHICS_DATA_PLACEMENT_ITERATOR, &it);
  char lines[64][256];
  int n = 0;
  while (ghostty_kitty_graphics_placement_next(it) && n < 64) {
    uint32_t id = 0;
    bool virt = false;
    int32_t z = 0;
    ghostty_kitty_graphics_placement_get(it, GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IMAGE_ID, &id);
    ghostty_kitty_graphics_placement_get(it, GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_IS_VIRTUAL, &virt);
    ghostty_kitty_graphics_placement_get(it, GHOSTTY_KITTY_GRAPHICS_PLACEMENT_DATA_Z, &z);
    GhosttyKittyGraphicsImage image = ghostty_kitty_graphics_image(graphics, id);
    if (!image) continue;
    int32_t col = 0, row = 0;
    uint32_t cols = 0, rows = 0, pw = 0, ph = 0, sx = 0, sy = 0, sw = 0, sh = 0, w = 0, h = 0;
    ghostty_kitty_graphics_placement_viewport_pos(it, image, term, &col, &row);
    ghostty_kitty_graphics_placement_grid_size(it, image, term, &cols, &rows);
    ghostty_kitty_graphics_placement_pixel_size(it, image, term, &pw, &ph);
    ghostty_kitty_graphics_placement_source_rect(it, image, &sx, &sy, &sw, &sh);
    ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_WIDTH, &w);
    ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_HEIGHT, &h);
    GhosttyString pixels = {.ptr = NULL, .len = 0};
    ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &pixels);
    uint64_t hash = 1469598103934665603ULL;
    for (size_t i = 0; pixels.ptr && i < pixels.len; i++) hash = (hash ^ pixels.ptr[i]) * 1099511628211ULL;
    snprintf(lines[n++], 256, "image at %d,%d cells %ux%u px %ux%u source %u,%u %ux%u of %ux%u z=%d%s pixels=%016llx",
             col, row, cols, rows, pw, ph, sx, sy, sw, sh, w, h, z, virt ? " virtual" : "",
             (unsigned long long)hash);
  }
  ghostty_kitty_graphics_placement_iterator_free(it);
  // Sorted, so the order images were placed in doesn't matter.
  qsort(lines, (size_t)n, sizeof lines[0], (int (*)(const void *, const void *))strcmp);
  for (int i = 0; i < n; i++) printf("%s\n", lines[i]);
}

int main(int argc, char **argv) {
  int settle = 500, timeout = 20000;
  const char *keys[64];
  int nkeys = 0;
  int opt;
  const char *background = "282c34";
  while ((opt = getopt(argc, argv, "c:r:s:t:k:S:b:")) != -1) {
    switch (opt) {
    case 'c': COLS = (uint16_t)atoi(optarg); break;
    case 'r': ROWS = (uint16_t)atoi(optarg); break;
    case 's': settle = atoi(optarg); break;
    case 't': timeout = atoi(optarg); break;
    case 'k': if (nkeys < 64) keys[nkeys++] = optarg; break;
    case 'S': SCHEME = optarg; break;
    case 'b': background = optarg; break;
    default: fprintf(stderr, "usage: snap [-c cols] [-r rows] [-s ms] [-t ms] [-k keys] -- cmd\n"); return 2;
    }
  }
  if (optind >= argc) return 2;

  GhosttyTerminal term;
  if (ghostty_terminal_new(NULL, &term, COLS, ROWS) != GHOSTTY_SUCCESS) return 1;
  size_t no_scrollback = 0;
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &no_scrollback);
  ghostty_terminal_resize(term, COLS, ROWS, CELL_W, CELL_H);
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_WRITE_PTY, (const void *)write_pty);
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_SIZE, (const void *)size_cb);
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, (const void *)scheme_cb);
  TERM_FOR_OSC = term;
  uint64_t limit = 320ull << 20;
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &limit);
  // Ghostty's default dark colors, so color queries get an answer.
  unsigned long bgv = strtoul(background, NULL, 16);
  GhosttyColorRgb fg = {0xff, 0xff, 0xff}, bg = {(uint8_t)(bgv >> 16), (uint8_t)(bgv >> 8), (uint8_t)bgv};
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &fg);
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &bg);

  struct winsize ws = {.ws_row = ROWS, .ws_col = COLS, .ws_xpixel = COLS * CELL_W, .ws_ypixel = ROWS * CELL_H};
  pid_t pid = forkpty(&master, NULL, NULL, &ws);
  if (pid < 0) return 1;
  if (pid == 0) {
    setenv("TERM", "xterm-ghostty", 1);
    setenv("COLORTERM", "truecolor", 1);
    setenv("TERM_PROGRAM", "ghostty", 1);
    execvp(argv[optind], argv + optind);
    _exit(127);
  }
  fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK);

  bool alive = pump(term, settle, timeout);
  char buf[4096];
  // `\,` inside keys waits for the screen to settle before going on.
  for (int i = 0; i < nkeys && alive; i++) {
    char part[4096];
    const char *p = keys[i];
    while (alive) {
      const char *stop = strstr(p, "\\,");
      size_t len = stop ? (size_t)(stop - p) : strlen(p);
      if (len >= sizeof part) len = sizeof part - 1;
      memcpy(part, p, len);
      part[len] = 0;
      size_t n = unescape(part, buf);
      write_pty(term, NULL, (const uint8_t *)buf, n);
      alive = pump(term, settle, timeout);
      if (!stop) break;
      p = stop + 2;
    }
  }
  dump(term);
  dump_images(term);
  kill(pid, SIGKILL);
  waitpid(pid, NULL, 0);
  ghostty_terminal_free(term);
  return 0;
}
