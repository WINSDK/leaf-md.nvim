//! snap: run a program in a PTY, feed its output to libghostty-vt, and print
//! the screen when the output stops. Terminal queries get real answers.
//!
//! snap [-c cols] [-r rows] [-s settle_ms] [-t timeout_ms] [-k keys]...
//!      [-S dark|light|none] [-b background] -- cmd args
//!
//! Each -k sends its keys after the screen settles, then waits for it to
//! settle again. Keys use \e, \r, \n, \t and \xNN escapes; \, waits too.
//!
//! Output: per row, the text, then the style runs. A cell's style is what
//! shows: resolved colors, and only attributes that are visible on it.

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
use libghostty_vt::report::{ColorScheme, SizeReportSize};
use libghostty_vt::screen::CellWide;
use libghostty_vt::style::Underline;

const CELL_W: u32 = 8;
const CELL_H: u32 = 16;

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
fn pump(
    term: &mut Terminal,
    output: &Receiver<Vec<u8>>,
    settle: Duration,
    timeout: Duration,
) -> bool {
    let start = Instant::now();
    let mut last = Instant::now();
    while start.elapsed() < timeout {
        match output.recv_timeout(settle.saturating_sub(last.elapsed())) {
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

fn dump(term: &Terminal, cols: usize) -> libghostty_vt::error::Result<()> {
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
        println!("{y:02}|{text}|");
        let mut run = 0;
        for i in 1..=styles.len() {
            if i == styles.len() || styles[i] != styles[run] {
                if !styles[run].is_empty() {
                    println!("  {}-{} {}", run, i - 1, styles[run]);
                }
                run = i;
            }
        }
        y += 1;
    }
    let shown = snapshot.cursor_visible()? && snapshot.cursor_viewport()?.is_some();
    println!("cursor {}", if shown { "shown" } else { "hidden" });
    Ok(())
}

// Every image placement on screen: where it sits, its size, the part of the
// image it shows, and a hash of the image's pixels.
fn dump_images(term: &Terminal) -> libghostty_vt::error::Result<()> {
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
        println!("{line}");
    }
    Ok(())
}

fn main() {
    let (mut cols, mut rows) = (100u16, 30u16);
    let (mut settle, mut timeout) = (500u64, 20000u64);
    let mut keys = Vec::new();
    let mut scheme = String::from("dark");
    let mut background = String::from("282c34");
    let mut args = std::env::args().skip(1);
    let mut cmd = Vec::new();
    while let Some(arg) = args.next() {
        if arg == "--" {
            cmd.extend(args.by_ref());
            break;
        }
        let value = args.next().unwrap_or_default();
        match arg.as_str() {
            "-c" => cols = value.parse().unwrap_or(cols),
            "-r" => rows = value.parse().unwrap_or(rows),
            "-s" => settle = value.parse().unwrap_or(settle),
            "-t" => timeout = value.parse().unwrap_or(timeout),
            "-k" => keys.push(value),
            "-S" => scheme = value,
            "-b" => background = value,
            _ => {
                eprintln!("usage: snap [-c cols] [-r rows] [-s ms] [-t ms] [-k keys] -- cmd");
                std::process::exit(2);
            }
        }
    }
    if cmd.is_empty() {
        std::process::exit(2);
    }
    let (settle, timeout) = (
        Duration::from_millis(settle),
        Duration::from_millis(timeout),
    );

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
    let mut command = Command::new(&cmd[0]);
    command
        .args(&cmd[1..])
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
    term.on_color_scheme(move |_| match scheme.as_str() {
        "none" => None,
        "light" => Some(ColorScheme::Light),
        _ => Some(ColorScheme::Dark),
    })
    .unwrap();
    term.set_kitty_image_storage_limit(Some(320 << 20)).unwrap();
    // Ghostty's default foreground; color queries get these colors.
    let bgv = u32::from_str_radix(&background, 16).unwrap_or(0);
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

    let mut alive = pump(&mut term, &output, settle, timeout);
    // `\,` inside keys waits for the screen to settle before going on.
    for key in &keys {
        for part in key.split("\\,") {
            if !alive {
                break;
            }
            let _ = master.write_all(&unescape(part));
            alive = pump(&mut term, &output, settle, timeout);
        }
    }
    dump(&term, cols as usize).unwrap();
    dump_images(&term).unwrap();
    let _ = child.kill();
    let _ = child.wait();
}
