//! Compares leaf and `:Leaf` on the same screen, for every case. What the
//! reader does that leaf doesn't is checked against screens saved in
//! `test/expected/`.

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

fn hover(x: u16, y: u16) -> String {
    mouse(35, x, y, 'M')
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

// What the reader does that leaf doesn't, checked against saved screens.
struct Own {
    name: &'static str,
    file: &'static str,
    cols: u16,
    rows: u16,
    // Neovim commands once the plugin is loaded.
    commands: &'static [&'static str],
    keys: String,
}

const READER: &[&str] = &["Leaf"];
// The reader without search marks, so only the selection is marked.
const PLAIN: &[&str] = &["set nohlsearch", "Leaf"];
// The source on the left, its reader on the right, typing in the source.
const SPLIT: &[&str] = &["Vleaf"];

fn own() -> Vec<Own> {
    let o = |name, file, cols, rows, commands, keys: &str| Own {
        name,
        file,
        cols,
        rows,
        commands,
        keys: keys.into(),
    };
    vec![
        // The reading cursor: j and k move it, the page follows at the edges.
        o("cursor-start", "long.md", 80, 24, READER, ""),
        o("cursor-j", "long.md", 80, 24, READER, "5j"),
        o("cursor-jk", "long.md", 80, 24, READER, "5jkk"),
        o("cursor-past-view", "long.md", 80, 24, READER, "30j"),
        o("cursor-G", "long.md", 80, 24, READER, "G"),
        o("cursor-Ggg", "long.md", 80, 24, READER, "Ggg"),
        o("cursor-image", "images.md", 80, 24, READER, "jjj"),
        o("cursor-visual", "basic.md", 80, 24, READER, "jjjVj"),
        // The cursor shows only while the reader has focus.
        o("cursor-focus", "long.md", 120, 30, SPLIT, r"\x17l5j"),
        o("cursor-focus-leave", "long.md", 120, 30, SPLIT, r"\x17l5j\x17h"),
        // Visual mode: Neovim's Visual color on the text, the terminal cursor at
        // the end that moves, and the block cursor gone until it ends.
        o("select-v", "basic.md", 80, 24, PLAIN, r"/italic\rv"),
        o("select-ve", "basic.md", 80, 24, PLAIN, r"/italic\rve"),
        o("select-v-dollar", "basic.md", 80, 24, PLAIN, r"/italic\rv$"),
        o("select-vj", "basic.md", 80, 24, PLAIN, r"/italic\rvj"),
        o("select-backwards", "basic.md", 80, 24, PLAIN, r"/two\rvk"),
        o("select-V", "basic.md", 80, 24, PLAIN, r"/italic\rV"),
        // Through a blank row and on, the column stays.
        o("select-vjj", "basic.md", 80, 24, PLAIN, r"/italic\rvjj"),
        o("select-Vj", "basic.md", 80, 24, PLAIN, r"/one\rVj"),
        o("select-from-cursor", "basic.md", 80, 24, PLAIN, "jjjve"),
        o("select-escape", "basic.md", 80, 24, PLAIN, r"/italic\rve\e"),
        o("select-table", "tables.md", 80, 24, PLAIN, r"/reader\rve"),
        o("select-wrapped", "words.md", 40, 30, PLAIN, r"/and then\rvj"),
        // What y copies, pasted into a new window above the reader.
        o("copy-ve", "basic.md", 80, 24, PLAIN, r"/italic\rvey:new\rp"),
        o("copy-vj", "basic.md", 80, 24, PLAIN, r"/italic\rvjy:new\rp"),
        o("copy-backwards", "basic.md", 80, 24, PLAIN, r"/two\rvky:new\rp"),
        o("copy-V", "basic.md", 80, 24, PLAIN, r"/italic\rVy:new\rp"),
        o("copy-Vj", "basic.md", 80, 24, PLAIN, r"/one\rVjy:new\rp"),
        o("copy-table", "tables.md", 80, 24, PLAIN, r"/leaf\rVy:new\rp"),
        o("copy-wrapped", "words.md", 40, 30, PLAIN, r"/and then\rv$y:new\rp"),
        // Normal mode motions don't move the hidden cursor along the row, so
        // v starts where the reading cursor shows; so does v after <Esc>.
        // Scrolling in Visual mode stops at the end of the page, as it does in
        // Normal mode, and keeps the selection's column.
        o("select-wheel-end", "long.md", 80, 24, PLAIN, &("5jvee".to_string() + &WHEEL_DOWN.repeat(60))),
        o("select-ctrl-d-end", "long.md", 80, 24, PLAIN, &("5jvee".to_string() + &r"\x04".repeat(12))),
        o("select-ctrl-e", "long.md", 80, 24, PLAIN, r"5jvee\x05\x05\x05\x05\x05\x05"),
        // A link under the mouse is marked, with focus in the reader or beside it.
        o("hover-link", "links.md", 80, 24, PLAIN, &hover(9, 6)),
        o("hover-link-beside", "links.md", 120, 30, SPLIT, &hover(70, 6)),
        // A table, or a block with math, an image or a diagram, shows its
        // Markdown while the Visual cursor is in it, and y copies that Markdown.
        o("reveal-title", "basic.md", 80, 24, PLAIN, "ggjv"),
        o("reveal-title-copy", "basic.md", 80, 24, PLAIN, r"ggjVy:new\rp"),
        // At the end of the page, a revealed image that is shorter than the
        // image brings rows up from below; the rows above it stay.
        o("reveal-keeps-top-before", "images.md", 80, 24, PLAIN, "G16k"),
        o("reveal-keeps-top", "images.md", 80, 24, PLAIN, "G16kV"),
        // A jump over blocks reveals every one the selection covers.
        o("reveal-ctrl-d", "math2.md", 80, 24, PLAIN, r"V\x04"),
        o("reveal-ctrl-d-copy", "math2.md", 80, 24, PLAIN, r"V\x04y:new\rp"),
        o("reveal-ctrl-u", "math2.md", 80, 24, PLAIN, r"GV\x15"),
        // Back up again, the blocks the selection leaves are drawn again.
        o("reveal-ctrl-d-u", "math2.md", 80, 24, PLAIN, r"V\x04\x15"),
        // Dragging up into an image reveals it under the mouse and keeps it so
        // while the mouse stays there, and on up past it.
        o("reveal-drag-up", "images.md", 80, 24, PLAIN, &steps(&[&press(10, 22), &drag(10, 19), &drag(10, 19), &drag(10, 19), &drag(10, 19)])),
        o("reveal-drag-up-past", "images.md", 80, 24, PLAIN, &steps(&[&press(10, 22), &drag(10, 19), &drag(10, 16), &drag(10, 12), &drag(10, 6), &release(10, 6)])),
        o("reveal-drag-up-down", "images.md", 80, 24, PLAIN, &steps(&[&press(10, 22), &drag(10, 19), &drag(10, 22), &drag(10, 23), &release(10, 23)])),
        // Revealed by one drag, a new drag inside the Markdown selects in it.
        o("reveal-drag-again", "images.md", 80, 24, PLAIN, &steps(&[&press(10, 12), &drag(10, 14), &release(10, 14), &press(8, 9), &drag(14, 9), &release(14, 9), r"y:new\rp"])),
        // A click with no drag ends the selection and draws every block again.
        o("reveal-click-off", "images.md", 80, 24, PLAIN, &steps(&[&press(10, 12), &drag(10, 14), &release(10, 14), &press(30, 6), &release(30, 6)])),
        o("reveal-table", "math2.md", 80, 24, PLAIN, r"/Formula\rV"),
        o("reveal-table-leave", "math2.md", 80, 24, PLAIN, r"/Formula\rV\e"),
        o("reveal-table-copy", "math2.md", 80, 24, PLAIN, r"/Formula\rVjjjy:new\rp"),
        o("reveal-list-math", "math2.md", 80, 24, PLAIN, r"/A list\rV"),
        o("reveal-mermaid", "mermaid.md", 80, 24, PLAIN, r"/Before\rvjjj"),
        o("reveal-mermaid-copy", "mermaid.md", 80, 24, PLAIN, r"/Before\rVjjjjjjy:new\rp"),
        o("reveal-image-copy", "images.md", 80, 24, PLAIN, r"/A wide\rVjjjy:new\rp"),
        o("reveal-display-math", "math.md", 80, 24, PLAIN, r"/Inline\rVjj"),
        o("select-after-w", "basic.md", 80, 24, PLAIN, "jjjwwwv"),
        o("select-after-escape", "basic.md", 80, 24, PLAIN, r"/italic\rve\ev"),
        // A drag is Neovim's: Visual mode from the press, still on after release.
        o("drag", "basic.md", 80, 24, PLAIN, &steps(&[&press(8, 6), &drag(20, 6)])),
        o("drag-release", "basic.md", 80, 24, PLAIN, &steps(&[&press(8, 6), &drag(20, 6), &release(20, 6)])),
        o("drag-lines", "basic.md", 80, 24, PLAIN, &steps(&[&press(5, 6), &drag(30, 8), &drag(6, 9), &release(6, 9)])),
        o("drag-margin", "basic.md", 80, 24, PLAIN, &steps(&[&press(8, 6), &drag(1, 8), &release(1, 8)])),
        o("drag-table", "tables.md", 80, 24, PLAIN, &steps(&[&press(4, 3), &drag(20, 6), &release(20, 6)])),
        o("drag-copy", "basic.md", 80, 24, PLAIN, &(steps(&[&press(8, 6), &drag(20, 6), &release(20, 6)]) + r"\,y:new\rp")),
        o("click-after-select", "basic.md", 80, 24, PLAIN, &steps(&[r"/italic\rve", &press(8, 8), &release(8, 8)])),
        // <C-e> keeps the cursor on its row until the row leaves the view.
        o("cursor-ctrl-e", "long.md", 80, 24, READER, r"5j\x05\x05"),
        o("cursor-ctrl-e-push", "long.md", 80, 24, READER, r"\x05\x05\x05"),
        // <C-d> and <C-u> as Neovim has them.
        o("cursor-ctrl-d", "long.md", 80, 24, READER, r"5j\x04"),
        o("cursor-ctrl-d-end", "long.md", 80, 24, READER, &r"\x04".repeat(12)),
        o("cursor-ctrl-u-top", "long.md", 80, 24, READER, r"5j\x15"),
        o("cursor-ctrl-d-count", "long.md", 80, 24, READER, r"3\x04\x04"),
        // The reader redraws while the source is typed into, Insert mode included.
        o("typing", "basic.md", 120, 30, SPLIT, r"Go\rtyped live"),
        o("typing-done", "basic.md", 120, 30, SPLIT, r"Go\rtyped live\e"),
        o("typing-hleaf", "basic.md", 120, 30, &["Hleaf"], r"Go\rtyped live"),
        // An edit out of view brings its rows into the view; one in view doesn't move it.
        o("follow-below", "long.md", 120, 30, SPLIT, r"Go\rlast words\e"),
        o("follow-above", "long.md", 120, 30, SPLIT, r"\x17lG\x17h\,ggOfirst words\e"),
        o("follow-above-middle", "long.md", 120, 30, SPLIT, r"\x17lG\x17h\,/Paragraph 20\rAmiddle words\e"),
        o("follow-in-view", "long.md", 120, 30, SPLIT, r"ggOfirst words\e"),
        // A diagram that grows past the view comes in whole, its new rows included.
        o(
            "follow-diagram-grows",
            "long.md",
            120,
            30,
            SPLIT,
            r"Go\r```mermaid\rgraph TD\r  A-->B\r```\e\,ko  B-->C\r  C-->D\e",
        ),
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

// A fresh home and environment for each run, so it reads no settings,
// history or saved places, and runs can happen at the same time.
fn isolated(dir: &Path, side: &str, program: &str, args: &[&str], file: &Path, rex: &str) -> Command {
    let home = dir.join(side);
    let mut command = Command::new(program);
    command.args(args).arg(file).env_clear();
    command.env("PATH", std::env::var_os("PATH").unwrap_or_default());
    command.env("HOME", &home);
    for kind in ["CONFIG", "DATA", "CACHE", "STATE"] {
        command.env(format!("XDG_{kind}_HOME"), home.join(kind.to_lowercase()));
    }
    if let Some(lib) = std::env::var_os("LEAF_CORE_LIB") {
        command.env("LEAF_CORE_LIB", lib);
    }
    if !rex.is_empty() {
        command.env("REX_SESSION", rex);
    }
    command
}

// Neovim with the checkout's plugin, drawing in the terminal's colors;
// `commands` run once the plugin is loaded.
fn nvim_args(root: &Path, commands: &[&str]) -> Vec<String> {
    let mut args = vec!["--clean".into(), "--cmd".into(), format!("set rtp^={}", root.display())];
    let setup = [
        "set cmdheight=0 laststatus=0 noruler noshowmode shortmess+=FIW",
        "hi Normal guifg=NONE guibg=NONE ctermfg=NONE ctermbg=NONE",
        "runtime plugin/leaf.lua",
    ];
    for command in setup.iter().chain(commands) {
        args.push("-c".into());
        args.push(command.to_string());
    }
    args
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

    let command = |side: &str, program: &str, args: &[&str]| {
        isolated(&dir, side, program, args, &file, case.rex)
    };
    let screen = Screen {
        cols: case.cols,
        rows: case.rows,
        scheme: case.scheme,
        background: case.background,
    };

    // leaf has no reading cursor.
    let nvim_args = nvim_args(root, &["lua require('leaf').setup({ cursor = false, max_width = 76 })", "Leaf"]);
    let nvim_args: Vec<&str> = nvim_args.iter().map(String::as_str).collect();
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

// Runs an `Own` case and compares its screen with the saved one, or saves it
// with --update.
fn check(options: &Options, own: &Own, id: usize) -> bool {
    let name = format!("{}-{}x{}", own.name, own.cols, own.rows);
    let dir = std::env::temp_dir().join(format!("leaf-md-own-{}-{id}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let file = options.root.join("test/cases").join(own.file);
    let screen = Screen {
        cols: own.cols,
        rows: own.rows,
        scheme: DARK,
        background: 0x282c34,
    };
    let args = nvim_args(&options.root, own.commands);
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let nvim = snap(&screen, &own.keys, isolated(&dir, "nvim", "nvim", &args, &file, ""));
    let _ = std::fs::remove_dir_all(&dir);

    let expected = options.root.join("test/expected").join(format!("{name}.nvim"));
    if options.update {
        std::fs::create_dir_all(expected.parent().unwrap()).unwrap();
        std::fs::write(&expected, &nvim).unwrap();
        println!("saved {name}");
        return true;
    }
    std::fs::write(options.out.join(format!("{name}.nvim")), &nvim).unwrap();
    let Ok(saved) = std::fs::read_to_string(&expected) else {
        println!("NEW   {name}");
        return false;
    };
    let diff = similar::TextDiff::from_lines(&saved, &nvim)
        .unified_diff()
        .header(&format!("{name}.expected"), &format!("{name}.nvim"))
        .to_string();
    std::fs::write(options.out.join(format!("{name}.diff")), diff).unwrap();
    println!("{}  {name}", if saved == nvim { "same" } else { "DIFF" });
    saved == nvim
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
    eprintln!("usage: snap [--root CHECKOUT] [--out DIR] [--leaf BIN] [--jobs N] [--update]");
    std::process::exit(2);
}

struct Options {
    root: PathBuf,
    out: PathBuf,
    leaf: String,
    jobs: usize,
    update: bool,
}

fn parse(mut args: impl Iterator<Item = String>) -> Options {
    let mut root = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let (mut out, mut leaf, mut jobs, mut update) = (None, "leaf".to_string(), None, false);
    while let Some(flag) = args.next() {
        if flag == "--update" {
            update = true;
            continue;
        }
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
        update,
    }
}

fn main() {
    let options = parse(std::env::args().skip(1));
    let cases_dir = options.root.join("test/cases");
    std::fs::create_dir_all(&options.out).unwrap();

    let mut cases = if options.update {
        Vec::new()
    } else {
        all_cases(&cases_dir)
    };
    let owns = own();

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
                        if let Some(case) = cases.get(i) {
                            same &= compare(&options, case, i, &server);
                        } else if let Some(own) = owns.get(i - cases.len()) {
                            same &= check(&options, own, i);
                        } else {
                            return same;
                        }
                    }
                })
            })
            .collect();
        workers.into_iter().all(|worker| worker.join().unwrap())
    });
    std::process::exit(if same { 0 } else { 1 });
}
