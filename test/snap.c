// snap: run a program in a PTY, feed its output to libghostty-vt, and print
// the screen when the output stops. Terminal queries get real answers.
//
// snap [-c cols] [-r rows] [-s settle_ms] [-t timeout_ms] [-k keys]... -- cmd args
//
// Each -k sends its keys after the screen settles, then waits for it to
// settle again. Keys use \e, \r, \n, \t and \xNN escapes.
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

// Feeds output to the terminal, answering each color query in order.
static void feed(GhosttyTerminal term, const uint8_t *buf, size_t n) {
  size_t from = 0;
  for (size_t i = 0; i < n; i++) {
    uint8_t b = buf[i];
    if (osc_len < 0) {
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
  if (from < n) ghostty_terminal_vt_write(term, buf + from, n - from);
}

static bool scheme_cb(GhosttyTerminal t, void *ud, GhosttyColorScheme *out) {
  (void)t;
  (void)ud;
  *out = GHOSTTY_COLOR_SCHEME_DARK;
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
      if (len > 0 && len <= 16)
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, cps);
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
      st.size = sizeof st;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &st);
      GhosttyColorRgb fg = dfg, bg = dbg;
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg);
      ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg);
      if (st.inverse) {
        GhosttyColorRgb t = fg;
        fg = bg;
        bg = t;
      }
      char f[8], b[8];
      hex(f, fg);
      hex(b, bg);
      // Only what can be seen: a blank cell shows its background, and lines
      // drawn through it, but not its text color, weight or slant.
      if ((blank || st.invisible) && memcmp(&bg, &dbg, sizeof bg) == 0 && !st.underline && !st.strikethrough)
        styles[x][0] = 0;
      else if (blank || st.invisible)
        snprintf(styles[x], 64, "bg=%s%s%s", b, st.underline ? " u" : "", st.strikethrough ? " s" : "");
      else
        snprintf(styles[x], 64, "fg=%s bg=%s%s%s%s%s%s", f, b, st.bold ? " b" : "", st.italic ? " i" : "",
                 st.faint ? " f" : "", st.underline ? " u" : "", st.strikethrough ? " s" : "");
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
  ghostty_render_state_row_cells_free(cells);
  ghostty_render_state_row_iterator_free(rows);
  ghostty_render_state_free(state);
}

int main(int argc, char **argv) {
  int settle = 500, timeout = 20000;
  const char *keys[64];
  int nkeys = 0;
  int opt;
  while ((opt = getopt(argc, argv, "c:r:s:t:k:")) != -1) {
    switch (opt) {
    case 'c': COLS = (uint16_t)atoi(optarg); break;
    case 'r': ROWS = (uint16_t)atoi(optarg); break;
    case 's': settle = atoi(optarg); break;
    case 't': timeout = atoi(optarg); break;
    case 'k': if (nkeys < 64) keys[nkeys++] = optarg; break;
    default: fprintf(stderr, "usage: snap [-c cols] [-r rows] [-s ms] [-t ms] [-k keys] -- cmd\n"); return 2;
    }
  }
  if (optind >= argc) return 2;

  GhosttyTerminal term;
  GhosttyTerminalOptions o = {.cols = COLS, .rows = ROWS, .max_scrollback = 0};
  if (ghostty_terminal_new(NULL, &term, o) != GHOSTTY_SUCCESS) return 1;
  ghostty_terminal_resize(term, COLS, ROWS, CELL_W, CELL_H);
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_WRITE_PTY, (const void *)write_pty);
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_SIZE, (const void *)size_cb);
  ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, (const void *)scheme_cb);
  TERM_FOR_OSC = term;
  // Ghostty's default dark colors, so color queries get an answer.
  GhosttyColorRgb fg = {0xff, 0xff, 0xff}, bg = {0x28, 0x2c, 0x34};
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
  for (int i = 0; i < nkeys && alive; i++) {
    size_t n = unescape(keys[i], buf);
    write_pty(term, NULL, (const uint8_t *)buf, n);
    alive = pump(term, settle, timeout);
  }
  dump(term);
  kill(pid, SIGKILL);
  waitpid(pid, NULL, 0);
  ghostty_terminal_free(term);
  return 0;
}
