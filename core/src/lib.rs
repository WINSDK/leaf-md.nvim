//! The engines leaf takes from other crates or generated code, for Lua to
//! call through LuaJIT FFI. leaf's own layout logic lives in Lua.
//!
//! Strings go in as pointer and length, and come back NUL-terminated; free
//! each with `leaf_free`.

use std::ffi::{CString, c_char};

use pulldown_cmark::{
    BlockQuoteKind, CodeBlockKind, Event, HeadingLevel, LinkType, Options, Parser, Tag, TagEnd,
};
use serde_json::{Value, json};

mod figures;
mod mermaid;
mod scale;
mod syntax;

/// render.rs `MARKDOWN`.
pub(crate) const MARKDOWN: Options = Options::ENABLE_TABLES
    .union(Options::ENABLE_STRIKETHROUGH)
    .union(Options::ENABLE_TASKLISTS)
    .union(Options::ENABLE_FOOTNOTES)
    .union(Options::ENABLE_GFM)
    .union(Options::ENABLE_DEFINITION_LIST)
    .union(Options::ENABLE_MATH);

unsafe fn text<'a>(ptr: *const u8, len: usize) -> &'a str {
    if ptr.is_null() || len == 0 {
        return "";
    }
    let bytes = unsafe { std::slice::from_raw_parts(ptr, len) };
    std::str::from_utf8(bytes).unwrap_or("")
}

fn give(s: String) -> *mut c_char {
    CString::new(s.replace('\0', "\u{FFFD}"))
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

/// The file's bytes as leaf reads them: `String::from_utf8_lossy`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_lossy(ptr: *const u8, len: usize) -> *mut c_char {
    let bytes = if ptr.is_null() {
        &[][..]
    } else {
        unsafe { std::slice::from_raw_parts(ptr, len) }
    };
    give(String::from_utf8_lossy(bytes).into_owned())
}

fn quote_kind(kind: Option<BlockQuoteKind>) -> Value {
    match kind {
        None => Value::Null,
        Some(BlockQuoteKind::Note) => "Note".into(),
        Some(BlockQuoteKind::Tip) => "Tip".into(),
        Some(BlockQuoteKind::Important) => "Important".into(),
        Some(BlockQuoteKind::Warning) => "Warning".into(),
        Some(BlockQuoteKind::Caution) => "Caution".into(),
    }
}

fn level(level: HeadingLevel) -> u8 {
    level as u8
}

fn start(tag: Tag) -> Value {
    match tag {
        Tag::Paragraph => json!(["Paragraph"]),
        Tag::Heading { level: l, .. } => json!(["Heading", level(l)]),
        Tag::BlockQuote(kind) => json!(["BlockQuote", quote_kind(kind)]),
        Tag::CodeBlock(CodeBlockKind::Fenced(info)) => json!(["CodeBlock", info.as_ref()]),
        Tag::CodeBlock(CodeBlockKind::Indented) => json!(["CodeBlock", null]),
        Tag::HtmlBlock => json!(["HtmlBlock"]),
        Tag::List(first) => json!(["List", first]),
        Tag::Item => json!(["Item"]),
        Tag::FootnoteDefinition(label) => json!(["FootnoteDefinition", label.as_ref()]),
        Tag::DefinitionList => json!(["DefinitionList"]),
        Tag::DefinitionListTitle => json!(["DefinitionListTitle"]),
        Tag::DefinitionListDefinition => json!(["DefinitionListDefinition"]),
        Tag::Table(_) => json!(["Table"]),
        Tag::TableHead => json!(["TableHead"]),
        Tag::TableRow => json!(["TableRow"]),
        Tag::TableCell => json!(["TableCell"]),
        Tag::Emphasis => json!(["Emphasis"]),
        Tag::Strong => json!(["Strong"]),
        Tag::Strikethrough => json!(["Strikethrough"]),
        Tag::Superscript => json!(["Superscript"]),
        Tag::Subscript => json!(["Subscript"]),
        Tag::Link {
            link_type,
            dest_url,
            ..
        } => json!([
            "Link",
            dest_url.as_ref(),
            matches!(link_type, LinkType::WikiLink { .. })
        ]),
        Tag::Image {
            link_type,
            dest_url,
            ..
        } => json!([
            "Image",
            dest_url.as_ref(),
            matches!(link_type, LinkType::WikiLink { .. })
        ]),
        Tag::MetadataBlock(_) => json!(["MetadataBlock"]),
    }
}

fn end(tag: TagEnd) -> Value {
    match tag {
        TagEnd::Paragraph => json!(["Paragraph"]),
        TagEnd::Heading(l) => json!(["Heading", level(l)]),
        TagEnd::BlockQuote(kind) => json!(["BlockQuote", quote_kind(kind)]),
        TagEnd::CodeBlock => json!(["CodeBlock"]),
        TagEnd::HtmlBlock => json!(["HtmlBlock"]),
        TagEnd::List(ordered) => json!(["List", ordered]),
        TagEnd::Item => json!(["Item"]),
        TagEnd::FootnoteDefinition => json!(["FootnoteDefinition"]),
        TagEnd::DefinitionList => json!(["DefinitionList"]),
        TagEnd::DefinitionListTitle => json!(["DefinitionListTitle"]),
        TagEnd::DefinitionListDefinition => json!(["DefinitionListDefinition"]),
        TagEnd::Table => json!(["Table"]),
        TagEnd::TableHead => json!(["TableHead"]),
        TagEnd::TableRow => json!(["TableRow"]),
        TagEnd::TableCell => json!(["TableCell"]),
        TagEnd::Emphasis => json!(["Emphasis"]),
        TagEnd::Strong => json!(["Strong"]),
        TagEnd::Strikethrough => json!(["Strikethrough"]),
        TagEnd::Superscript => json!(["Superscript"]),
        TagEnd::Subscript => json!(["Subscript"]),
        TagEnd::Link => json!(["Link"]),
        TagEnd::Image => json!(["Image"]),
        TagEnd::MetadataBlock(_) => json!(["MetadataBlock"]),
    }
}

/// pulldown-cmark's events with their byte ranges, as a JSON array of
/// `[kind, start, end, ...]`: `S`/`E` carry the tag as an array, the others
/// their text or flag. `wikilinks` adds `ENABLE_WIKILINKS` to `MARKDOWN`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_events(ptr: *const u8, len: usize, wikilinks: bool) -> *mut c_char {
    let markdown = unsafe { text(ptr, len) };
    let options = if wikilinks {
        MARKDOWN.union(Options::ENABLE_WIKILINKS)
    } else {
        MARKDOWN
    };
    let mut out = Vec::new();
    for (event, span) in Parser::new_ext(markdown, options).into_offset_iter() {
        let (s, e) = (span.start, span.end);
        out.push(match event {
            Event::Start(tag) => json!(["S", s, e, start(tag)]),
            Event::End(tag) => json!(["E", s, e, end(tag)]),
            Event::Text(t) => json!(["Text", s, e, t.as_ref()]),
            Event::Code(t) => json!(["Code", s, e, t.as_ref()]),
            Event::Html(t) => json!(["Html", s, e, t.as_ref()]),
            Event::InlineHtml(t) => json!(["InlineHtml", s, e, t.as_ref()]),
            Event::FootnoteReference(t) => json!(["FootnoteReference", s, e, t.as_ref()]),
            Event::InlineMath(t) => json!(["InlineMath", s, e, t.as_ref()]),
            Event::DisplayMath(t) => json!(["DisplayMath", s, e, t.as_ref()]),
            Event::SoftBreak => json!(["SoftBreak", s, e]),
            Event::HardBreak => json!(["HardBreak", s, e]),
            Event::Rule => json!(["Rule", s, e]),
            Event::TaskListMarker(done) => json!(["TaskListMarker", s, e, done]),
        });
    }
    give(Value::Array(out).to_string())
}

/// `htmd::convert`, or NULL when it fails.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_htmd(ptr: *const u8, len: usize) -> *mut c_char {
    match htmd::convert(unsafe { text(ptr, len) }) {
        Ok(markdown) => give(markdown),
        Err(_) => std::ptr::null_mut(),
    }
}

/// `syntax::kinds` as one letter per character: `a` is Plain, then in the
/// order of `syntax::Kind`. Empty when the block stays plain.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_syntax(
    code: *const u8,
    code_len: usize,
    hint: *const u8,
    hint_len: usize,
) -> *mut c_char {
    let code = unsafe { text(code, code_len) };
    let hint = (!hint.is_null()).then(|| unsafe { text(hint, hint_len) });
    let kinds = syntax::kinds(code, hint);
    give(kinds.into_iter().map(|k| (b'a' + k as u8) as char).collect())
}

/// `UnicodeWidthChar::width`, or -1 when it has none.
#[unsafe(no_mangle)]
pub extern "C" fn leaf_width(c: u32) -> i32 {
    char::from_u32(c)
        .and_then(unicode_width::UnicodeWidthChar::width)
        .map_or(-1, |w| w as i32)
}

/// `char::to_uppercase`: the first character, and in `count` how many there are.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_upper(c: u32, count: *mut u32) -> u32 {
    let Some(ch) = char::from_u32(c) else {
        return c;
    };
    let upper: Vec<char> = ch.to_uppercase().collect();
    if !count.is_null() {
        unsafe { *count = upper.len() as u32 };
    }
    upper.first().map_or(c, |&u| u as u32)
}

#[unsafe(no_mangle)]
pub extern "C" fn leaf_is_whitespace(c: u32) -> bool {
    char::from_u32(c).is_some_and(char::is_whitespace)
}

// Documents with images, by handle.
thread_local! {
    static DOCS: std::cell::RefCell<std::collections::HashMap<u32, figures::Document>> =
        std::cell::RefCell::default();
    static NEXT: std::cell::Cell<u32> = const { std::cell::Cell::new(1) };
}

/// Opens a document's images: Markdown after `math::normalize`, the folder
/// its relative images start from, and whether to draw Mermaid diagrams.
/// Returns a handle; `leaf_doc_markdown` gives the Markdown to lay out.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_doc_open(
    ptr: *const u8,
    len: usize,
    dir: *const u8,
    dir_len: usize,
    diagrams: bool,
) -> u32 {
    let markdown = unsafe { text(ptr, len) };
    let dir = std::path::Path::new(unsafe { text(dir, dir_len) });
    let doc = figures::Document::new(markdown, dir, diagrams);
    let id = NEXT.get();
    NEXT.set(id + 1);
    DOCS.with_borrow_mut(|docs| docs.insert(id, doc));
    id
}

#[unsafe(no_mangle)]
pub extern "C" fn leaf_doc_close(id: u32) {
    DOCS.with_borrow_mut(|docs| docs.remove(&id));
}

#[unsafe(no_mangle)]
pub extern "C" fn leaf_doc_markdown(id: u32) -> *mut c_char {
    DOCS.with_borrow(|docs| give(docs.get(&id).map(|d| d.markdown.clone()).unwrap_or_default()))
}

/// The Markdown an image or Mermaid diagram `href` came from, or "".
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_doc_source(id: u32, href: *const u8, len: usize) -> *mut c_char {
    let href = unsafe { text(href, len) };
    DOCS.with_borrow(|docs| {
        give(docs.get(&id).and_then(|doc| doc.source(href)).unwrap_or_default().to_owned())
    })
}

/// `[width, height]` in pixels of the image `href` names, or `null`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_image_size(id: u32, href: *const u8, len: usize) -> *mut c_char {
    let href = unsafe { text(href, len) };
    DOCS.with_borrow(|docs| {
        let size = docs.get(&id).and_then(|doc| doc.image_size(href));
        give(serde_json::to_string(&size).unwrap_or_default())
    })
}

/// The upload for part of a figure, as viewer.rs `draw_figures` makes it:
/// `{"width", "height", "cols", "rows", "data"}` with `data` the zlib RGBA
/// in base64, or `null`. `args` is JSON: `[href, figure_cols, figure_rows,
/// from, to, left, cols, cell_width, cell_height, ink, paper]`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_figure(id: u32, args: *const u8, len: usize) -> *mut c_char {
    type Args = (String, u16, u16, u16, u16, u16, u16, u16, u16, [u8; 3], [u8; 3]);
    let Ok((href, fc, fr, from, to, left, cols, cw, ch, ink, paper)) =
        serde_json::from_str::<Args>(unsafe { text(args, len) })
    else {
        return give("null".into());
    };
    DOCS.with_borrow(|docs| {
        let out = docs
            .get(&id)
            .and_then(|doc| doc.figure(&href, fc, fr, from, to, left, cols, (cw, ch), ink, paper))
            .and_then(|(pixels, cols, rows)| {
                Some(json!({
                    "width": pixels.width(),
                    "height": pixels.height(),
                    "cols": cols,
                    "rows": rows,
                    "data": figures::encode(&pixels)?,
                }))
            });
        give(out.map_or_else(|| "null".into(), |v| v.to_string()))
    })
}

/// A downloaded image's bytes, or NULL when the download failed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn leaf_remote(url: *const u8, url_len: usize, bytes: *const u8, len: usize) {
    let url = unsafe { text(url, url_len) };
    let bytes = (!bytes.is_null()).then(|| unsafe { std::slice::from_raw_parts(bytes, len) });
    figures::received(url, bytes);
}
