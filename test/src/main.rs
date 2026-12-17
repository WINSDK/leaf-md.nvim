//! Compares leaf and `:Leaf` on the same screen, for every case.

use snap::{ColorScheme, Screen, snap};
use std::io::{BufRead, BufReader, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};

// Keys use snap's escapes: \e, \r, \xNN, and \, to wait for the screen to settle.
fn steps(keys: &[&str]) -> String {
    keys.join(r"\,")
}

// SGR mouse events at a cell.
fn mouse(button: u8, x: u16, y: u16, end: char) -> String {
    format!(r"\e[<{button};{x};{y}{end}")
}

fn press(x: u16, y: u16) -> String {
    mouse(0, x, y, 'M')
}

fn drag(x: u16, y: u16) -> String {
    mouse(32, x, y, 'M')
}

fn release(x: u16, y: u16) -> String {
    mouse(0, x, y, 'm')
}

fn click(x: u16, y: u16) -> String {
    steps(&[&press(x, y), &release(x, y)])
}

const WHEEL_DOWN: &str = r"\e[<65;40;10M";
const WHEEL_UP: &str = r"\e[<64;40;10M";

// The image server address in the cases.
const CASE_SERVER: &str = "127.0.0.1:8765";

const SIZES: [(u16, u16); 4] = [(80, 24), (120, 40), (40, 30), (200, 50)];

struct Case {
    file: PathBuf,
    cols: u16,
    rows: u16,
    leaf_keys: String,
    nvim_keys: String,
    tag: &'static str,
    background: u32,
    scheme: Option<ColorScheme>,
    rex: &'static str,
}

impl Case {
    fn new(file: PathBuf, cols: u16, rows: u16, leaf_keys: &str, nvim_keys: &str) -> Case {
        Case {
            file,
            cols,
            rows,
            leaf_keys: leaf_keys.into(),
            nvim_keys: nvim_keys.into(),
            tag: "",
            background: 0x282c34,
            scheme: Some(ColorScheme::Dark),
            rex: "",
        }
    }
}

// file, cols, rows, leaf keys, and the Neovim keys when they are not the same.
fn keys() -> Vec<(&'static str, u16, u16, String, Option<String>)> {
    let k = |file, cols, rows, keys: &str| (file, cols, rows, keys.to_string(), None);
    let kn = |file, cols, rows, leaf: &str, nvim: &str| {
        (file, cols, rows, leaf.to_string(), Some(nvim.to_string()))
    };
    vec![
        k("long.md", 80, 24, "jjjjj"),
        kn("long.md", 80, 24, "jjjjj", "5j"),
        kn("long.md", 80, 24, "jjjjjkk", "5jkk"),
        k("long.md", 80, 24, r"\x04"),
        k("long.md", 80, 24, r"\x04\x04\x15"),
        k("long.md", 80, 24, r"\x20"),
        kn("long.md", 80, 24, r"\x20", r"\x06"),
        kn("long.md", 80, 24, r"\x20\x20b", r"\x06\x06\x02"),
        k("long.md", 80, 24, "G"),
        k("long.md", 80, 24, "Gkkk"),
        kn("long.md", 80, 24, "Gg", "Ggg"),
        k("long.md", 40, 30, "G"),
        k("long.md", 120, 40, r"\x04"),
        k("code.md", 80, 24, "G"),
        k("tables.md", 40, 30, "jjj"),
        k("headings.md", 80, 24, "<<<"),
        k("headings.md", 120, 40, ">>"),
        k("inline.md", 200, 50, "="),
        k("inline.md", 200, 50, "=="),
        k("lists.md", 40, 30, ">"),
        k(
            "basic.md",
            80,
            24,
            &steps(&[&press(8, 6), &drag(12, 6), &drag(20, 6), &release(20, 6)]),
        ),
        k(
            "basic.md",
            80,
            24,
            &steps(&[&press(5, 6), &drag(30, 8), &drag(6, 9), &release(6, 9)]),
        ),
        kn(
            "basic.md",
            80,
            24,
            &steps(&[&press(8, 6), &drag(20, 6), &release(20, 6)]),
            &steps(&[r":call cursor(6,8)\r", "v11ly"]),
        ),
        kn(
            "basic.md",
            80,
            24,
            &steps(&[&press(3, 6), &drag(4, 8), &release(4, 8)]),
            &steps(&[r":call cursor(6,3)\r", "vjjy"]),
        ),
        kn(
            "basic.md",
            80,
            24,
            &steps(&[&press(3, 6), &drag(80, 6), &release(80, 6)]),
            &steps(&[r":call cursor(6,3)\r", "Vy"]),
        ),
        k(
            "inline.md",
            80,
            24,
            &steps(&[&press(10, 2), &drag(40, 5), &release(40, 5), "j"]),
        ),
        k(
            "tables.md",
            80,
            24,
            &steps(&[&press(4, 3), &drag(20, 6), &release(20, 6)]),
        ),
        k("links.md", 80, 24, &click(9, 6)),
        k("links.md", 80, 24, &click(45, 6)),
        k("links.md", 80, 24, &click(62, 6)),
        k("links.md", 80, 24, &click(3, 7)),
        k("links.md", 80, 24, &click(39, 7)),
        k("links.md", 80, 24, &steps(&[&click(9, 6), "H"])),
        k("links.md", 80, 24, &steps(&[&click(9, 6), "H", "L"])),
        k("images.md", 80, 24, "jjj"),
        k("images.md", 80, 24, &"j".repeat(10)),
        k("images.md", 80, 24, r"\x04\x04"),
        k("images.md", 80, 24, "G"),
        k("images.md", 80, 24, "Gkkkkk"),
        k("images.md", 40, 30, "G"),
        k("math.md", 40, 30, "jjjjj"),
        k("math2.md", 80, 24, &"j".repeat(8)),
        k("math2.md", 80, 24, "G"),
        k("diagrams.md", 80, 24, &"j".repeat(12)),
        k("remote.md", 80, 24, &"j".repeat(8)),
        k("images.md", 80, 24, &WHEEL_DOWN.repeat(3)),
        k("images.md", 80, 24, &WHEEL_DOWN.repeat(30)),
        k(
            "images.md",
            80,
            24,
            &(WHEEL_DOWN.repeat(30) + &WHEEL_UP.repeat(2)),
        ),
        k("long.md", 80, 24, &WHEEL_DOWN.repeat(2)),
    ]
}

const DARK: Option<ColorScheme> = Some(ColorScheme::Dark);
const LIGHT: Option<ColorScheme> = Some(ColorScheme::Light);
const THEMES: [(&str, u32, Option<ColorScheme>, &str); 8] = [
    ("dark-none", 0x282c34, None, ""),
    ("light", 0xf5f5f0, LIGHT, ""),
    ("light-none", 0xf5f5f0, None, ""),
    ("rex-dark", 0x282c34, DARK, "pane"),
    ("rex-dark-light", 0x282c34, LIGHT, "pane"),
    ("rex-light", 0xf5f5f0, LIGHT, "pane"),
    ("rex-light-dark", 0xf5f5f0, DARK, "pane"),
    ("rex-none", 0xf5f5f0, None, "pane"),
];

fn all_cases(cases: &Path) -> Vec<Case> {
    let mut files: Vec<PathBuf> = std::fs::read_dir(cases)
        .expect("cases")
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "md"))
        .collect();
    files.sort();
    let mut all = Vec::new();
    for file in &files {
        for (cols, rows) in SIZES {
            all.push(Case::new(file.clone(), cols, rows, "", ""));
        }
    }
    for (file, cols, rows, leaf, nvim) in keys() {
        let nvim = nvim.unwrap_or_else(|| leaf.clone());
        all.push(Case::new(cases.join(file), cols, rows, &leaf, &nvim));
    }
    for (tag, background, scheme, rex) in THEMES {
        for file in ["headings.md", "code.md", "quotes.md", "math.md"] {
            all.push(Case {
                tag,
                background,
                scheme,
                rex,
                ..Case::new(cases.join(file), 80, 24, "", "")
            });
        }
    }
    all
}

fn compare(options: &Options, case: &Case, id: usize, server: &str) -> bool {
    let Options {
        root, out, leaf, ..
    } = options;
    let stem = case.file.file_stem().unwrap().to_string_lossy();
    let tag = if case.tag.is_empty() {
        String::new()
    } else {
        format!("-{}", case.tag)
    };
    let mut name = format!("{stem}{tag}-{}x{}", case.cols, case.rows);
    if !case.leaf_keys.is_empty() || !case.nvim_keys.is_empty() {
        let keys = format!("{}|{}", case.leaf_keys, case.nvim_keys);
        name += &format!("-{:08x}", crc32fast::hash(keys.as_bytes()));
    }

    // Remote images come from this run's server, on the port the OS gave it.
    let dir = std::env::temp_dir().join(format!("leaf-md-test-{}-{id}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let source = std::fs::read_to_string(&case.file).unwrap();
    let file = if source.contains(CASE_SERVER) {
        let copy = dir.join(case.file.file_name().unwrap());
        std::fs::write(&copy, source.replace(CASE_SERVER, server)).unwrap();
        copy
    } else {
        case.file.clone()
    };

    // A fresh home and environment for each side, so neither reads settings,
    // history or saved places, and the two can run at the same time.
    let command = |side: &str, program: &str, args: &[&str]| {
        let home = dir.join(side);
        let mut command = Command::new(program);
        command.args(args).arg(&file).env_clear();
        command.env("PATH", std::env::var_os("PATH").unwrap_or_default());
        command.env("HOME", &home);
        for kind in ["CONFIG", "DATA", "CACHE", "STATE"] {
            command.env(format!("XDG_{kind}_HOME"), home.join(kind.to_lowercase()));
        }
        if let Some(lib) = std::env::var_os("LEAF_CORE_LIB") {
            command.env("LEAF_CORE_LIB", lib);
        }
        if !case.rex.is_empty() {
            command.env("REX_SESSION", case.rex);
        }
        command
    };
    let screen = Screen {
        cols: case.cols,
        rows: case.rows,
        scheme: case.scheme,
        background: case.background,
    };

    let rtp = format!("set rtp^={}", root.display());
    let nvim_args = [
        "--clean",
        "--cmd",
        &rtp,
        "-c",
        "set cmdheight=0 laststatus=0 noruler noshowmode shortmess+=FIW",
        "-c",
        "hi Normal guifg=NONE guibg=NONE ctermfg=NONE ctermbg=NONE",
        "-c",
        "runtime plugin/leaf.lua",
        // leaf has no reading cursor.
        "-c",
        "lua require('leaf').setup({ cursor = false })",
        "-c",
        "Leaf",
    ];
    let (leaf, nvim) = std::thread::scope(|scope| {
        let leaf = scope.spawn(|| snap(&screen, &case.leaf_keys, command("leaf", leaf, &["open"])));
        let nvim = snap(
            &screen,
            &case.nvim_keys,
            command("nvim", "nvim", &nvim_args),
        );
        (leaf.join().unwrap(), nvim)
    });
    let _ = std::fs::remove_dir_all(&dir);

    std::fs::write(out.join(format!("{name}.leaf")), &leaf).unwrap();
    std::fs::write(out.join(format!("{name}.nvim")), &nvim).unwrap();
    let diff = similar::TextDiff::from_lines(&leaf, &nvim)
        .unified_diff()
        .header(&format!("{name}.leaf"), &format!("{name}.nvim"))
        .to_string();
    std::fs::write(out.join(format!("{name}.diff")), diff).unwrap();
    println!("{}  {name}", if leaf == nvim { "same" } else { "DIFF" });
    leaf == nvim
}

// Serves the files in `dir` for remote images. A path that is not a file gets 404.
fn serve(dir: &Path, listener: TcpListener) {
    for stream in listener.incoming().flatten() {
        let dir = dir.to_path_buf();
        std::thread::spawn(move || answer(&dir, stream));
    }
}

fn answer(dir: &Path, mut stream: TcpStream) {
    let mut request = String::new();
    let _ = BufReader::new(&stream).read_line(&mut request);
    let path = request.split(' ').nth(1).unwrap_or("/");
    let path = path.split('?').next().unwrap().trim_start_matches('/');
    let body = (!path.contains(".."))
        .then(|| std::fs::read(dir.join(path)).ok())
        .flatten();
    let _ = match body {
        Some(body) => {
            let head = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            stream
                .write_all(head.as_bytes())
                .and_then(|_| stream.write_all(&body))
        }
        None => stream
            .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"),
    };
}

fn usage() -> ! {
    eprintln!("usage: snap [--root CHECKOUT] [--out DIR] [--leaf BIN] [--jobs N]");
    std::process::exit(2);
}

struct Options {
    root: PathBuf,
    out: PathBuf,
    leaf: String,
    jobs: usize,
}

fn parse(mut args: impl Iterator<Item = String>) -> Options {
    let mut root = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let (mut out, mut leaf, mut jobs) = (None, "leaf".to_string(), None);
    while let Some(flag) = args.next() {
        let Some(value) = args.next() else { usage() };
        match flag.as_str() {
            "--root" => root = value.into(),
            "--out" => out = Some(value.into()),
            "--leaf" => leaf = value,
            "--jobs" => jobs = Some(value.parse().unwrap_or_else(|_| usage())),
            _ => usage(),
        }
    }
    let root = root.canonicalize().expect("--root");
    Options {
        out: out.unwrap_or_else(|| root.join("test/out")),
        root,
        leaf,
        jobs: jobs.unwrap_or_else(|| std::thread::available_parallelism().map_or(1, usize::from)),
    }
}

fn main() {
    let options = parse(std::env::args().skip(1));
    let cases_dir = options.root.join("test/cases");
    std::fs::create_dir_all(&options.out).unwrap();

    let mut cases = all_cases(&cases_dir);

    cases.sort_by_key(|case| std::cmp::Reverse(case.leaf_keys.matches(r"\,").count()));

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let server = listener.local_addr().unwrap().to_string();
    let images = cases_dir.join("images");
    std::thread::spawn(move || serve(&images, listener));

    let next = AtomicUsize::new(0);
    let same = std::thread::scope(|scope| {
        let workers: Vec<_> = (0..options.jobs)
            .map(|_| {
                scope.spawn(|| {
                    let mut same = true;
                    loop {
                        let i = next.fetch_add(1, Ordering::Relaxed);
                        let Some(case) = cases.get(i) else {
                            return same;
                        };
                        same &= compare(&options, case, i, &server);
                    }
                })
            })
            .collect();
        workers.into_iter().all(|worker| worker.join().unwrap())
    });
    std::process::exit(if same { 0 } else { 1 });
}
