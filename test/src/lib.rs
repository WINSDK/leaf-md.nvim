//! snap: run a program in a PTY, feed its output to libghostty-vt, and return
//! the screen when the output stops. Terminal queries get real answers.
//!
//! The screen: per row, the text, then the style runs. A cell's style is what
//! shows: resolved colors, and only attributes that are visible on it.

use std::fmt::Write as _;
use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::{FromRawFd, OwnedFd};
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use libghostty_vt::Terminal;
use libghostty_vt::color::Rgb;
use libghostty_vt::kitty::graphics::PlacementIterator;
use libghostty_vt::render::{CellIterator, RenderState, RowIterator};
use libghostty_vt::report::SizeReportSize;

pub use libghostty_vt::report::ColorScheme;
use libghostty_vt::screen::CellWide;
use libghostty_vt::style::Underline;

const CELL_W: u32 = 8;
const CELL_H: u32 = 16;
const SETTLE: Duration = Duration::from_millis(350);
const TIMEOUT: Duration = Duration::from_secs(20);

fn unescape(input: &str) -> Vec<u8> {
    let b = input.as_bytes();
    let (mut out, mut i) = (Vec::new(), 0);
    while i < b.len() {
        if b[i] != b'\\' || i + 1 >= b.len() {
            out.push(b[i]);
            i += 1;
            continue;
        }
        i += 1;
        match b[i] {
            b'e' => out.push(0x1b),
            b'r' => out.push(b'\r'),
            b'n' => out.push(b'\n'),
            b't' => out.push(b'\t'),
            b'x' => {
                let hex = input.get(i + 1..i + 3).unwrap_or("0");
                out.push(u8::from_str_radix(hex, 16).unwrap_or(0));
                i += 2;
            }
            c => out.push(c),
        }
        i += 1;
    }
    out
}

/// Reads output until none comes for `settle`, or `timeout` passes.
/// Returns false when the child closed the PTY.
fn pump(term: &mut Terminal, output: &Receiver<Vec<u8>>) -> bool {
    let start = Instant::now();
    let mut last = Instant::now();
    while start.elapsed() < TIMEOUT {
        match output.recv_timeout(SETTLE.saturating_sub(last.elapsed())) {
            Ok(chunk) => {
                term.vt_write(&chunk);
                last = Instant::now();
            }
            Err(RecvTimeoutError::Timeout) => return true,
            Err(RecvTimeoutError::Disconnected) => return false,
        }
    }
    true
}

fn hex(c: Rgb) -> String {
    format!("{:02x}{:02x}{:02x}", c.r, c.g, c.b)
}

fn dump(out: &mut String, term: &Terminal, cols: usize) -> libghostty_vt::error::Result<()> {
    let mut state = RenderState::new()?;
    let snapshot = state.update(term)?;
    let colors = snapshot.colors()?;
    let (dfg, dbg) = (colors.foreground, colors.background);
    let mut rows = RowIterator::new()?;
    let mut cells = CellIterator::new()?;
    let mut row_iter = rows.update(&snapshot)?;
    let mut y = 0;
    while let Some(row) = row_iter.next() {
        let mut text = String::new();
        let mut styles: Vec<String> = Vec::new();
        let mut cell_iter = cells.update(row)?;
        while let Some(cell) = cell_iter.next() {
            if styles.len() >= cols {
                break;
            }
            let graphemes = cell.graphemes()?;
            let blank = graphemes.is_empty() || graphemes == [' '];
            if cell.raw_cell()?.wide()? == CellWide::SpacerTail {
                // The wide character before it already took this column.
            } else if graphemes.is_empty() {
                text.push(' ');
            } else {
                text.extend(&graphemes);
            }

            let st = cell.style()?;
            let mut fg = cell.fg_color()?.unwrap_or(dfg);
            let mut bg = cell.bg_color()?.unwrap_or(dbg);
            if st.inverse {
                std::mem::swap(&mut fg, &mut bg);
            }
            let underline = st.underline != Underline::None;
            let flag = |on: bool, s: &'static str| if on { s } else { "" };
            let (u, s) = (flag(underline, " u"), flag(st.strikethrough, " s"));
            // Only what can be seen: a blank cell shows its background, and lines
            // drawn through it, but not its text color, weight or slant.
            styles.push(
                if (blank || st.invisible) && bg == dbg && !underline && !st.strikethrough {
                    String::new()
                } else if blank || st.invisible {
                    format!("bg={}{u}{s}", hex(bg))
                } else {
                    format!(
                        "fg={} bg={}{}{}{}{u}{s}",
                        hex(fg),
                        hex(bg),
                        flag(st.bold, " b"),
                        flag(st.italic, " i"),
                        flag(st.faint, " f")
                    )
                },
            );
        }
        let _ = writeln!(out, "{y:02}|{text}|");
        let mut run = 0;
        for i in 1..=styles.len() {
            if i == styles.len() || styles[i] != styles[run] {
                if !styles[run].is_empty() {
                    let _ = writeln!(out, "  {}-{} {}", run, i - 1, styles[run]);
                }
                run = i;
            }
        }
        y += 1;
    }
    match snapshot.cursor_viewport()? {
        Some(at) if snapshot.cursor_visible()? => {
            let _ = writeln!(out, "cursor shown at {},{}", at.x, at.y);
        }
        _ => {
            let _ = writeln!(out, "cursor hidden");
        }
    }
    Ok(())
}

// Every image placement on screen: where it sits, its size, the part of the
// image it shows, and a hash of the image's pixels.
fn dump_images(out: &mut String, term: &Terminal) -> libghostty_vt::error::Result<()> {
    let graphics = term.kitty_graphics()?;
    let mut placements = PlacementIterator::new()?;
    let mut it = placements.update(&graphics)?;
    let mut lines = Vec::new();
    while let Some(p) = it.next() {
        let Some(image) = graphics.image(p.image_id()?) else {
            continue;
        };
        let pos = p
            .viewport_pos(&image, term)
            .ok()
            .flatten()
            .unwrap_or_default();
        let grid = p.grid_size(&image, term).unwrap_or_default();
        let px = p.pixel_size(&image, term).unwrap_or_default();
        let src = p.source_rect(&image).unwrap_or_default();
        let pixels = image.data()?.unwrap_or_default();
        let hash = pixels.iter().fold(1469598103934665603u64, |h, &b| {
            (h ^ b as u64).wrapping_mul(1099511628211)
        });
        lines.push(format!(
            "image at {},{} cells {}x{} px {}x{} source {},{} {}x{} of {}x{} z={}{} pixels={hash:016x}",
            pos.col,
            pos.row,
            grid.cols,
            grid.rows,
            px.width,
            px.height,
            src.x,
            src.y,
            src.width,
            src.height,
            image.width()?,
            image.height()?,
            p.z()?,
            if p.is_virtual()? { " virtual" } else { "" },
        ));
    }
    // Sorted, so the order images were placed in doesn't matter.
    lines.sort();
    for line in lines {
        let _ = writeln!(out, "{line}");
    }
    Ok(())
}

/// The terminal a program runs in. `scheme` is the answer to the color
/// scheme query (None: no answer), `background` the default background as 0xRRGGBB.
pub struct Screen {
    pub cols: u16,
    pub rows: u16,
    pub scheme: Option<ColorScheme>,
    pub background: u32,
}

/// Runs `command` in a PTY of `screen`'s size, sends `keys`, and returns the
/// screen when the output stops.
///
/// Keys use \e, \r, \n, \t and \xNN escapes; \, waits for the screen to
/// settle before it sends the rest.
pub fn snap(screen: &Screen, keys: &str, mut command: Command) -> String {
    let (cols, rows) = (screen.cols, screen.rows);
    let ws = libc::winsize {
        ws_row: rows,
        ws_col: cols,
        ws_xpixel: cols * CELL_W as u16,
        ws_ypixel: rows * CELL_H as u16,
    };
    // openpty's descriptors stay open in the child; std's clones close on exec.
    let (master, slave) = unsafe {
        let (mut master, mut slave) = (-1, -1);
        let ok = libc::openpty(
            &mut master,
            &mut slave,
            std::ptr::null_mut(),
            std::ptr::null(),
            &ws,
        );
        assert_eq!(ok, 0, "openpty: {}", std::io::Error::last_os_error());
        (
            File::from(OwnedFd::from_raw_fd(master)),
            File::from(OwnedFd::from_raw_fd(slave)),
        )
    };
    let (mut master, slave) = (master.try_clone().unwrap(), slave.try_clone().unwrap());
    command
        .env("TERM", "xterm-ghostty")
        .env("COLORTERM", "truecolor")
        .env("TERM_PROGRAM", "ghostty")
        .stdin(Stdio::from(slave.try_clone().unwrap()))
        .stdout(Stdio::from(slave.try_clone().unwrap()))
        .stderr(Stdio::from(slave));
    // The PTY becomes the child's controlling terminal, as in a real terminal.
    unsafe {
        command.pre_exec(|| {
            if libc::setsid() < 0 || libc::ioctl(0, libc::TIOCSCTTY, 0) < 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let mut child = command.spawn().expect("spawn");
    // The parent's copies of the slave must close, or reads never see the child exit.
    drop(command);

    let (tx, output) = mpsc::channel();
    let mut reader = master.try_clone().unwrap();
    std::thread::spawn(move || {
        let mut buf = vec![0u8; 65536];
        while let Ok(n @ 1..) = reader.read(&mut buf) {
            if tx.send(buf[..n].to_vec()).is_err() {
                break;
            }
        }
    });

    let mut term = Terminal::new(cols, rows).expect("terminal");
    term.set_scrollback_max_bytes(Some(0)).unwrap();
    term.resize(cols, rows, CELL_W, CELL_H).unwrap();
    let mut replies = master.try_clone().unwrap();
    term.on_pty_write(move |_, data| {
        let _ = replies.write_all(data);
    })
    .unwrap();
    term.on_size(move |_| {
        Some(SizeReportSize {
            rows,
            columns: cols,
            cell_width: CELL_W,
            cell_height: CELL_H,
        })
    })
    .unwrap();
    let scheme = screen.scheme;
    term.on_color_scheme(move |_| scheme).unwrap();
    term.set_kitty_image_storage_limit(Some(320 << 20)).unwrap();
    // Ghostty's default foreground; color queries get these colors.
    let bgv = screen.background;
    term.set_default_fg_color(Some(Rgb {
        r: 0xff,
        g: 0xff,
        b: 0xff,
    }))
    .unwrap();
    term.set_default_bg_color(Some(Rgb {
        r: (bgv >> 16) as u8,
        g: (bgv >> 8) as u8,
        b: bgv as u8,
    }))
    .unwrap();

    let mut alive = pump(&mut term, &output);
    for part in keys.split("\\,").filter(|part| !part.is_empty()) {
        if !alive {
            break;
        }
        let _ = master.write_all(&unescape(part));
        alive = pump(&mut term, &output);
    }
    let mut out = String::new();
    dump(&mut out, &term, cols as usize).unwrap();
    dump_images(&mut out, &term).unwrap();
    let _ = child.kill();
    let _ = child.wait();
    out
}
