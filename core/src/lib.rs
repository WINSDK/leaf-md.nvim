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

mod syntax;

/// render.rs `MARKDOWN`.
const MARKDOWN: Options = Options::ENABLE_TABLES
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
