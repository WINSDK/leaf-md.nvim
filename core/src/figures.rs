//! A document's images and the pixels leaf draws for them, copied from leaf:
//! `localize`, `diagrams` and `MarkdownSource` (src/markdown.rs), `Formula`
//! (src/math.rs), `svg` and `draw_svg` (src/prmedia.rs), the pixel steps of
//! `draw_figures` (src/viewer.rs) and `Encoded::rgba` (src/kitty.rs).

use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::HashMap;
use std::io::Write;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use base64::Engine;
use image::{GenericImageView, RgbaImage};
use pulldown_cmark::{Event, Parser, Tag};
use ratex_layout::{LayoutOptions, layout, to_display_list, validate_layout};
use ratex_svg::{SvgColorSyntax, SvgOptions, render_to_svg_with_color_syntax};
use ratex_types::math_style::MathStyle;
use regex::Regex;
use resvg::{tiny_skia, usvg};

use crate::MARKDOWN;
use crate::mermaid::{self, Diagram};
use crate::scale;

type Rgb = [u8; 3];

const IMAGE_SCHEME: &str = "leaf-image:";
const DIAGRAM: &str = "mermaid-";
const MAX_SVG_SIDE: f32 = 4096.0;

static IMG_SRC: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)(<img\b[^>]*?\bsrc\s*=\s*)(["'])([^"']*)(["'])"#).expect("pattern is valid")
});

fn image_href(id: &str) -> String {
    format!("{IMAGE_SCHEME}{id}")
}

fn is_relative(href: &str) -> bool {
    !href.is_empty()
        && !href.contains("://")
        && !href.starts_with("data:")
        && !href.starts_with("mailto:")
        && !href.starts_with('#')
}

enum Image {
    File(PathBuf),
    Inline(Vec<u8>),
}

fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && let Some(byte) = text
                .get(i + 1..i + 3)
                .and_then(|h| u8::from_str_radix(h, 16).ok())
        {
            out.push(byte);
            i += 3;
            continue;
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn data_uri(href: &str) -> Option<Vec<u8>> {
    let rest = href.strip_prefix("data:")?;
    let (meta, data) = rest.split_once(',')?;
    let meta = meta.to_ascii_lowercase();
    if !meta.starts_with("image/") {
        return None;
    }
    if meta.ends_with(";base64") {
        let compact: String = data.chars().filter(|c| !c.is_whitespace()).collect();
        base64::engine::general_purpose::STANDARD.decode(compact).ok()
    } else {
        Some(percent_decode(data).into_bytes())
    }
}

/// The Markdown each figure came from, by the href the layout sees.
type Sources = HashMap<String, String>;

fn localize<'a>(markdown: &'a str, dir: &Path, sources: &mut Sources) -> (Cow<'a, str>, Vec<Image>) {
    if !markdown.contains("![") && !markdown.contains('<') {
        return (Cow::Borrowed(markdown), Vec::new());
    }
    let mut images: Vec<Image> = Vec::new();
    let mut id = |href: &str| {
        let image = match data_uri(href) {
            Some(bytes) => Image::Inline(bytes),
            None if !is_relative(href) => return None,
            None => {
                let path = href
                    .split(['?', '#'])
                    .next()
                    .unwrap_or(href)
                    .replace("%20", " ");
                Image::File(dir.join(path))
            }
        };
        images.push(image);
        Some(image_href(&(images.len() - 1).to_string()))
    };
    let mut edits: Vec<(Range<usize>, String)> = Vec::new();
    for (event, range) in Parser::new_ext(markdown, MARKDOWN).into_offset_iter() {
        match event {
            Event::Start(Tag::Image { dest_url, .. }) => {
                let source = markdown[range.clone()].to_owned();
                if let Some(src) = id(&dest_url) {
                    sources.insert(src.clone(), source);
                    edits.push((range, format!("![]({src})")));
                } else {
                    sources.insert(dest_url.into_string(), source);
                }
            }
            Event::Html(html) | Event::InlineHtml(html) if IMG_SRC.is_match(&html) => {
                let replaced = IMG_SRC.replace_all(&html, |c: &regex::Captures| {
                    let src = id(&c[3]).unwrap_or_else(|| c[3].to_owned());
                    format!("{}{}{src}{}", &c[1], &c[2], &c[4])
                });
                edits.push((range, replaced.into_owned()));
            }
            _ => {}
        }
    }
    (splice(markdown, edits), images)
}

fn diagrams<'a>(markdown: &'a str, sources: &mut Sources) -> (Cow<'a, str>, Vec<Diagram>) {
    if !markdown.contains("```") && !markdown.contains("~~~") {
        return (Cow::Borrowed(markdown), Vec::new());
    }
    let blocks = mermaid::blocks(markdown);
    if blocks.is_empty() {
        return (Cow::Borrowed(markdown), Vec::new());
    }
    let drawn = cached(
        &blocks.iter().map(|(_, source)| source.clone()).collect::<Vec<_>>(),
    );
    let mut found = Vec::new();
    let mut edits = Vec::new();
    for ((range, _), diagram) in blocks.into_iter().zip(drawn) {
        let Some(diagram) = diagram else { continue };
        let href = image_href(&format!("{DIAGRAM}{}", found.len()));
        sources.insert(href.clone(), markdown[range.clone()].trim_end().to_owned());
        edits.push((range, format!("\n![]({href})\n")));
        found.push(diagram);
    }
    (splice(markdown, edits), found)
}

thread_local! {
    static DRAWN: RefCell<HashMap<String, Option<Diagram>>> = RefCell::default();
}

fn cached(sources: &[String]) -> Vec<Option<Diagram>> {
    DRAWN.with_borrow_mut(|drawn| {
        let mut missing: Vec<String> = Vec::new();
        for source in sources {
            if !drawn.contains_key(source) && !missing.contains(source) {
                missing.push(source.clone());
            }
        }
        if !missing.is_empty() {
            let fresh = mermaid::render(&missing);
            drawn.extend(missing.into_iter().zip(fresh));
        }
        sources
            .iter()
            .map(|source| drawn.get(source).cloned().flatten())
            .collect()
    })
}

fn splice(markdown: &str, edits: Vec<(Range<usize>, String)>) -> Cow<'_, str> {
    if edits.is_empty() {
        return Cow::Borrowed(markdown);
    }
    let mut out = String::with_capacity(markdown.len());
    let mut at = 0;
    for (range, text) in edits {
        if range.start < at {
            continue;
        }
        out.push_str(&markdown[at..range.start]);
        out.push_str(&text);
        at = range.end;
    }
    out.push_str(&markdown[at..]);
    Cow::Owned(out)
}

fn svg(bytes: &[u8]) -> Option<usvg::Tree> {
    usvg::Tree::from_data(bytes, &mermaid::svg_options()).ok()
}

fn draw_svg(tree: &usvg::Tree, width: u32) -> Option<RgbaImage> {
    let size = tree.size();
    let scale =
        (width.max(1) as f32 / size.width()).min(MAX_SVG_SIDE / size.width().max(size.height()));
    let width = (size.width() * scale).ceil() as u32;
    let height = (size.height() * scale).ceil() as u32;
    let mut pixmap = tiny_skia::Pixmap::new(width.max(1), height.max(1))?;
    resvg::render(
        tree,
        tiny_skia::Transform::from_scale(scale, scale),
        &mut pixmap.as_mut(),
    );
    RgbaImage::from_raw(pixmap.width(), pixmap.height(), pixmap.take_demultiplied())
}

fn svg_size(bytes: &[u8]) -> Option<(u32, u32)> {
    let size = svg(bytes)?.size();
    Some((size.width().ceil() as u32, size.height().ceil() as u32))
}

/// prmedia.rs `oriented`: a raster image turned upright by its EXIF orientation.
fn oriented(bytes: &[u8]) -> Option<image::DynamicImage> {
    use image::ImageDecoder;
    let mut decoder = image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .ok()?
        .into_decoder()
        .ok()?;
    let orientation = decoder.orientation().ok();
    let mut image = image::DynamicImage::from_decoder(decoder).ok()?;
    if let Some(orientation) = orientation {
        image.apply_orientation(orientation);
    }
    Some(image)
}

/// prmedia.rs `decode`: a downloaded image's pixels.
fn decode_remote(bytes: &[u8]) -> Option<RgbaImage> {
    if let Some(image) = oriented(bytes) {
        return Some(image.into_rgba8());
    }
    let tree = svg(bytes)?;
    let size = tree.size();
    draw_svg(&tree, size.width().min(MAX_SVG_SIDE).ceil() as u32)
}

thread_local! {
    /// Downloaded images by URL; `None` for one that failed.
    static REMOTE: RefCell<HashMap<String, Option<RgbaImage>>> = RefCell::default();
}

/// Keeps a downloaded image, as viewer.rs `receive_images` does.
pub fn received(url: &str, bytes: Option<&[u8]>) {
    let image = bytes.and_then(decode_remote);
    REMOTE.with_borrow_mut(|remote| remote.insert(url.to_owned(), image));
}

struct Formula(usvg::Tree);

impl Formula {
    fn new(tex: &str, display: bool) -> Option<Self> {
        if tex.is_empty() || tex.len() > 16_384 {
            return None;
        }
        let ast = ratex_parser::parse(tex).ok()?;
        let style = if display {
            MathStyle::Display
        } else {
            MathStyle::Text
        };
        let layout = layout(&ast, &LayoutOptions::default().with_style(style));
        validate_layout(&layout).ok()?;
        let list = to_display_list(&layout);
        if list.items.is_empty() {
            return None;
        }
        let opts = SvgOptions {
            font_size: if display { 22.0 } else { 12.5 },
            padding: if display { 4.0 } else { 1.0 },
            embed_glyphs: true,
            ..SvgOptions::default()
        };
        let svg_text = render_to_svg_with_color_syntax(&list, &opts, SvgColorSyntax::Rgb);
        Some(Self(svg(svg_text.as_bytes())?))
    }

    fn size(&self) -> (u32, u32) {
        let size = self.0.size();
        (size.width().ceil() as u32, size.height().ceil() as u32)
    }

    fn rasterize(&self, width: u32, ink: Rgb) -> Option<RgbaImage> {
        let mut image = draw_svg(&self.0, width)?;
        for pixel in image.pixels_mut() {
            if pixel.0[3] != 0 && pixel.0[..3] == [0, 0, 0] {
                pixel.0[..3].copy_from_slice(&ink);
            }
        }
        Some(image)
    }
}

fn math_source(id: &str) -> Option<(&str, bool)> {
    match id.strip_prefix("math:")?.split_once(':')? {
        ("inline", tex) => Some((tex, false)),
        ("display", tex) => Some((tex, true)),
        _ => None,
    }
}

/// A document's images, by the ids its Markdown refers to them by.
pub struct Document {
    pub markdown: String,
    images: Vec<Image>,
    diagrams: Vec<Diagram>,
    sources: Sources,
    formulas: RefCell<HashMap<String, Option<Formula>>>,
    sizes: RefCell<HashMap<usize, Option<(u32, u32)>>>,
}

impl Document {
    /// markdown.rs `document`, from after `math::normalize`.
    pub fn new(normalized: &str, dir: &Path, draw_diagrams: bool) -> Self {
        let mut sources = Sources::new();
        let (markdown, images) = localize(normalized, dir, &mut sources);
        let (markdown, diagrams) = if draw_diagrams {
            let (m, d) = diagrams(&markdown, &mut sources);
            (m.into_owned(), d)
        } else {
            (markdown.into_owned(), Vec::new())
        };
        Document {
            markdown,
            images,
            diagrams,
            sources,
            formulas: RefCell::default(),
            sizes: RefCell::default(),
        }
    }

    /// The Markdown an image or diagram href came from.
    pub fn source(&self, href: &str) -> Option<&str> {
        self.sources.get(href).map(String::as_str)
    }

    fn image(&self, id: &str) -> Option<(usize, &Image)> {
        let index: usize = id.parse().ok()?;
        Some((index, self.images.get(index)?))
    }

    fn diagram(&self, id: &str) -> Option<&Diagram> {
        self.diagrams
            .get(id.strip_prefix(DIAGRAM)?.parse::<usize>().ok()?)
    }

    fn with_formula<T>(&self, id: &str, f: impl FnOnce(&Formula) -> T) -> Option<T> {
        let (tex, display) = math_source(id)?;
        let mut formulas = self.formulas.borrow_mut();
        if !formulas.contains_key(id) {
            formulas.insert(id.to_owned(), Formula::new(tex, display));
        }
        formulas.get(id)?.as_ref().map(f)
    }

    /// The pixel size of the image `href` names, when it can be drawn.
    pub fn image_size(&self, href: &str) -> Option<(u32, u32)> {
        let Some(id) = href.strip_prefix(IMAGE_SCHEME) else {
            return REMOTE.with_borrow(|remote| remote.get(href)?.as_ref().map(|i| i.dimensions()));
        };
        if let Some(diagram) = self.diagram(id) {
            return Some(diagram.size);
        }
        if math_source(id).is_some() {
            return self.with_formula(id, Formula::size);
        }
        let (index, image) = self.image(id)?;
        *self
            .sizes
            .borrow_mut()
            .entry(index)
            .or_insert_with(|| match image {
                Image::File(path) => image::image_dimensions(path)
                    .ok()
                    .or_else(|| svg_size(&std::fs::read(path).ok()?)),
                Image::Inline(bytes) => image::ImageReader::new(std::io::Cursor::new(bytes))
                    .with_guessed_format()
                    .ok()
                    .and_then(|reader| reader.into_dimensions().ok())
                    .or_else(|| svg_size(bytes)),
            })
    }

    fn decode(&self, id: &str, width: u32) -> Option<RgbaImage> {
        let width = width.max(1);
        let bytes: Cow<'_, [u8]> = match self.image(id)?.1 {
            Image::File(path) => Cow::Owned(std::fs::read(path).ok()?),
            Image::Inline(bytes) => Cow::Borrowed(bytes),
        };
        if let Ok(image) = image::load_from_memory(&bytes) {
            let image = if image.width() > width {
                image.resize(width, u32::MAX, image::imageops::FilterType::Triangle)
            } else {
                image
            };
            return Some(image.into_rgba8());
        }
        let tree = svg(&bytes)?;
        draw_svg(&tree, width.min(tree.size().width().ceil() as u32))
    }

    /// viewer.rs `render_figure` in leaf's default color mode.
    fn render_figure(&self, href: &str, width: u32, ink: Rgb, paper: Rgb) -> Option<RgbaImage> {
        let Some(id) = href.strip_prefix(IMAGE_SCHEME) else {
            return REMOTE.with_borrow(|remote| remote.get(href)?.clone());
        };
        if let Some(diagram) = self.diagram(id) {
            return diagram.rasterize(width, ink, paper);
        }
        if math_source(id).is_some() {
            return self.with_formula(id, |formula| formula.rasterize(width, ink))?;
        }
        self.decode(id, width)
    }

    /// The pixels leaf uploads for rows `from..to` and columns
    /// `left..left + cols` of a figure `figure_cols` × `figure_rows` cells,
    /// and the cells the upload covers.
    #[allow(clippy::too_many_arguments)]
    pub fn figure(
        &self,
        href: &str,
        figure_cols: u16,
        figure_rows: u16,
        from: u16,
        to: u16,
        left: u16,
        cols: u16,
        (cell_width, cell_height): (u16, u16),
        ink: Rgb,
        paper: Rgb,
    ) -> Option<(RgbaImage, u16, u16)> {
        let pixels =
            self.render_figure(href, u32::from(figure_cols) * u32::from(cell_width), ink, paper)?;
        let (w, h) = pixels.dimensions();
        let pixel_at = |pixels: u32, at: u16, cells: u16| {
            (u64::from(pixels) * u64::from(at) / u64::from(cells)) as u32
        };
        let x0 = pixel_at(w, left, figure_cols);
        let x1 = pixel_at(w, left + cols, figure_cols).max(x0 + 1);
        let y0 = pixel_at(h, from, figure_rows);
        let y1 = pixel_at(h, to, figure_rows).max(y0 + 1);
        let slice = pixels.view(x0, y0, x1 - x0, y1 - y0);
        let (box_w, box_h) = (
            f32::from(cols) * f32::from(cell_width),
            f32::from(to - from) * f32::from(cell_height),
        );
        let scale = (box_w / slice.width() as f32).min(box_h / slice.height() as f32);
        let fitted = (
            ((slice.width() as f32 * scale) as u32).max(1),
            ((slice.height() as f32 * scale) as u32).max(1),
        );
        let slice = scale::resize(&slice, fitted);
        let is_math = href
            .strip_prefix(IMAGE_SCHEME)
            .is_some_and(|id| math_source(id).is_some());
        if is_math {
            // Kitty stretches an image to its full cell rectangle.
            // Pad the equation so glyphs keep their proportions.
            let mut padded = RgbaImage::new(box_w as u32, box_h as u32);
            let x = padded.width().saturating_sub(slice.width()) / 2;
            let y = padded.height().saturating_sub(slice.height()) / 2;
            image::imageops::replace(&mut padded, &slice, x.into(), y.into());
            Some((padded, cols, to - from))
        } else {
            let cells = |px: u32, cell: u16, max: u16| {
                (px.div_ceil(cell.max(1) as u32) as u16).clamp(1, max)
            };
            let (c, r) = (
                cells(slice.width(), cell_width, cols),
                cells(slice.height(), cell_height, to - from),
            );
            Some((slice, c, r))
        }
    }
}

/// kitty.rs `Encoded::rgba`: zlib-compressed RGBA in base64.
pub fn encode(pixels: &RgbaImage) -> Option<String> {
    let mut zlib = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
    zlib.write_all(pixels.as_raw()).ok()?;
    Some(base64::engine::general_purpose::STANDARD.encode(zlib.finish().ok()?))
}
