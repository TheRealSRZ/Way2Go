//! The pages a browser sees: asking for the code, the list of files, and what went wrong.
//!
//! Plain HTML with one stylesheet and no scripts. Everything that is not a fixed text goes through
//! [`escape`].

use std::fmt::Write as _;

use super::files::SharedFile;

pub(super) const STYLE: &str = include_str!("page.css");
/// `docs/brand/icon.svg`.
pub(super) const ICON: &str = concat!(
    r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 384 384">"##,
    r##"<rect width="384" height="384" rx="84" fill="#0B4F4A"/>"##,
    r##"<path d="M75 112.5 133.5 273 192 160.5 250.5 273 309 112.5" fill="none" stroke="#7CF2C9" "##,
    r##"stroke-width="43.5" stroke-linecap="round" stroke-linejoin="round"/>"##,
    r##"<circle cx="75" cy="112.5" r="27" fill="#FFFFFF"/>"##,
    r##"<circle cx="309" cy="112.5" r="27" fill="#FFFFFF"/></svg>"##
);
/// The same in the page's own colours, with the name next to it.
const HEADER: &str = concat!(
    r#"<header><svg viewBox="0 0 384 384" aria-hidden="true">"#,
    r#"<rect class="tile" width="384" height="384" rx="84"/>"#,
    r#"<path class="mark" d="M75 112.5 133.5 273 192 160.5 250.5 273 309 112.5"/>"#,
    r#"<circle class="dots" cx="75" cy="112.5" r="27"/><circle class="dots" cx="309" cy="112.5" r="27"/>"#,
    r#"</svg><span>Way<span class="two">2</span>Go</span></header>"#
);

/// A language the pages speak, the same three as the app.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Language {
    English,
    Malay,
    Chinese,
}

impl Language {
    /// The best match for an `Accept-Language` header. Anything else gets English.
    pub(super) fn choose(header: &str) -> Self {
        let mut best = (Self::English, 0u16);
        for item in header.split(',').take(16) {
            let mut parts = item.split(';');
            let tag = parts.next().unwrap_or_default().trim();
            let language = match tag.split(['-', '_']).next() {
                Some(l) if l.eq_ignore_ascii_case("en") => Self::English,
                Some(l) if l.eq_ignore_ascii_case("ms") => Self::Malay,
                Some(l) if l.eq_ignore_ascii_case("zh") => Self::Chinese,
                _ => continue,
            };
            let quality = parts
                .find_map(|p| p.trim().strip_prefix("q="))
                .map_or(1000, quality);
            if quality > best.1 {
                best = (language, quality);
            }
        }
        best.0
    }

    fn texts(self) -> &'static Texts {
        match self {
            Self::English => &ENGLISH,
            Self::Malay => &MALAY,
            Self::Chinese => &CHINESE,
        }
    }
}

/// `0.8` as 800. Anything that is not a number counts as 0.
fn quality(q: &str) -> u16 {
    let (whole, part) = q.trim().split_once('.').unwrap_or((q.trim(), ""));
    if whole == "1" {
        return 1000;
    }
    if whole != "0" || part.len() > 3 || !part.bytes().all(|b| b.is_ascii_digit()) {
        return 0;
    }
    format!("{part:0<3}").parse().unwrap_or(0)
}

struct Texts {
    lang: &'static str,
    enter_code: &'static str,
    enter_code_help: &'static str,
    code: &'static str,
    show_files: &'static str,
    wrong_code: &'static str,
    too_many: &'static str,
    /// `{}` is the device's name.
    files_from: &'static str,
    one_file: &'static str,
    /// `{}` is a number.
    files: &'static str,
    download_all: &'static str,
    keep_open: &'static str,
    changed: &'static str,
    changed_help: &'static str,
    not_found: &'static str,
    not_found_help: &'static str,
    back: &'static str,
}

const ENGLISH: Texts = Texts {
    lang: "en",
    enter_code: "Enter the access code",
    enter_code_help: "You can see it in Way2Go on the device that shares the files.",
    code: "Access code",
    show_files: "Show files",
    wrong_code: "That code is not right. Check it and try again.",
    too_many: "Too many wrong codes. Try again in a minute.",
    files_from: "Files from {}",
    one_file: "1 file",
    files: "{} files",
    download_all: "Download all as a ZIP file",
    keep_open: "The files come straight from the other device, over an encrypted connection. \
                Way2Go has to stay open there until your downloads are finished.",
    changed: "This file is no longer there",
    changed_help: "It was changed, moved or deleted after it was shared. Ask for a new share.",
    not_found: "There is nothing here",
    not_found_help: "Check the address.",
    back: "Show files",
};

const MALAY: Texts = Texts {
    lang: "ms",
    enter_code: "Masukkan kod akses",
    enter_code_help: "Anda boleh melihatnya dalam Way2Go pada peranti yang berkongsi fail.",
    code: "Kod akses",
    show_files: "Tunjukkan fail",
    wrong_code: "Kod itu tidak betul. Semak dan cuba lagi.",
    too_many: "Terlalu banyak kod yang salah. Cuba lagi dalam satu minit.",
    files_from: "Fail daripada {}",
    one_file: "1 fail",
    files: "{} fail",
    download_all: "Muat turun semua sebagai fail ZIP",
    keep_open: "Fail datang terus daripada peranti yang satu lagi, melalui sambungan yang \
                disulitkan. Way2Go perlu kekal terbuka di sana sehingga muat turun anda selesai.",
    changed: "Fail ini tiada lagi",
    changed_help: "Fail ini telah diubah, dialihkan atau dipadamkan selepas dikongsi. Minta \
                   perkongsian baharu.",
    not_found: "Tiada apa-apa di sini",
    not_found_help: "Semak alamat itu.",
    back: "Tunjukkan fail",
};

const CHINESE: Texts = Texts {
    lang: "zh-Hans",
    enter_code: "输入访问码",
    enter_code_help: "访问码显示在分享文件的设备上的 Way2Go 中。",
    code: "访问码",
    show_files: "显示文件",
    wrong_code: "访问码不正确。请检查后重试。",
    too_many: "访问码输错次数过多。请一分钟后重试。",
    files_from: "来自 {} 的文件",
    one_file: "1 个文件",
    files: "{} 个文件",
    download_all: "全部下载为 ZIP 文件",
    keep_open: "文件通过加密连接直接来自对方设备。下载完成之前，对方需要保持 Way2Go 打开。",
    changed: "这个文件已不存在",
    changed_help: "文件在分享之后被修改、移动或删除了。请让对方重新分享。",
    not_found: "这里没有内容",
    not_found_help: "请检查地址。",
    back: "显示文件",
};

/// What is wrong with the code someone entered.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum CodeProblem {
    Wrong,
    TooMany,
}

/// Asks for the code. Says nothing about what is shared or by whom.
pub(super) fn enter_code(language: Language, problem: Option<CodeProblem>) -> String {
    let t = language.texts();
    let (state, message) = match problem {
        None => ("", String::new()),
        Some(problem) => (
            r#" aria-invalid="true" aria-describedby="wrong""#,
            format!(
                r#"<p class="wrong" id="wrong" role="alert">{}</p>"#,
                match problem {
                    CodeProblem::Wrong => t.wrong_code,
                    CodeProblem::TooMany => t.too_many,
                }
            ),
        ),
    };
    let main = format!(
        concat!(
            r#"<h1>{}</h1><p>{}</p><form method="post" action="/"><label for="code">{}</label>"#,
            r#"<input id="code" name="code" type="text" required maxlength="40" autocomplete="off" "#,
            r#"autocapitalize="characters" autocorrect="off" spellcheck="false" autofocus{}>{}"#,
            r#"<button class="button">{}</button></form>"#
        ),
        t.enter_code, t.enter_code_help, t.code, state, message, t.show_files
    );
    page(t, t.enter_code, &main)
}

/// The list of files.
pub(super) fn file_list(language: Language, share: &FileList) -> String {
    let t = language.texts();
    let title = t.files_from.replacen("{}", &escape(&share.device), 1);
    let count = if share.count == 1 {
        t.one_file.to_owned()
    } else {
        t.files.replacen("{}", &share.count.to_string(), 1)
    };
    let all = if share.count > 1 {
        format!(r#"<a class="button" href="{ALL}">{}</a>"#, t.download_all)
    } else {
        String::new()
    };
    let main = format!(
        r#"<h1>{title}</h1><p>{count} · {}</p>{all}<ul>{}</ul><p class="note">{}</p>"#,
        share.total, share.rows, t.keep_open
    );
    page(t, &title, &main)
}

/// Says that a file changed since it was shared.
pub(super) fn changed(language: Language) -> String {
    let t = language.texts();
    message(t, t.changed, t.changed_help)
}

/// Says that there is nothing at an address.
pub(super) fn not_found(language: Language) -> String {
    let t = language.texts();
    message(t, t.not_found, t.not_found_help)
}

/// Goes on to the list by itself. Used where a plain redirect would lose the cookie: a link
/// opened from another website counts as that website's request all the way through.
pub(super) fn continue_to_list(language: Language) -> String {
    let t = language.texts();
    layout(
        t,
        t.show_files,
        r#"<meta http-equiv="refresh" content="0;url=/">"#,
        &format!(r#"<a class="button" href="/">{}</a>"#, t.show_files),
    )
}

fn message(t: &Texts, title: &str, help: &str) -> String {
    let main = format!(
        r#"<h1>{title}</h1><p>{help}</p><a class="button" href="/">{}</a>"#,
        t.back
    );
    page(t, title, &main)
}

/// `title` and `main` are HTML.
fn page(t: &Texts, title: &str, main: &str) -> String {
    layout(t, title, "", main)
}

fn layout(t: &Texts, title: &str, head: &str, main: &str) -> String {
    format!(
        concat!(
            r#"<!doctype html><html lang="{}"><head><meta charset="utf-8">"#,
            r#"<meta name="viewport" content="width=device-width, initial-scale=1">"#,
            r#"<title>{} · Way2Go</title>{}<link rel="icon" type="image/svg+xml" href="/icon.svg">"#,
            r#"<link rel="stylesheet" href="/style.css"></head>"#,
            r#"<body>{}<main>{}</main></body></html>"#
        ),
        t.lang, title, head, HEADER, main
    )
}

/// Address of the ZIP with every file.
pub(super) const ALL: &str = "/all.zip";

/// What the list shows, prepared once: it can hold thousands of files, and names and sizes read
/// the same in every language.
#[derive(Debug)]
pub(super) struct FileList {
    device: String,
    count: usize,
    total: String,
    rows: String,
}

impl FileList {
    pub(super) fn new(device: &str, files: &[SharedFile]) -> Self {
        let mut rows = String::with_capacity(files.len() * 160);
        for (i, file) in files.iter().enumerate() {
            let _ = write!(rows, r#"<li><a href="/f/{i}"><span class="name">"#);
            if !file.folder.is_empty() {
                let folder = escape(&file.folder);
                let _ = write!(rows, r#"<span class="folder" dir="auto">{folder}</span>"#);
            }
            let _ = write!(
                rows,
                r#"<bdi>{}</bdi></span><span class="size">{}</span></a></li>"#,
                escape(&file.name),
                size(file.size)
            );
        }
        Self {
            device: device.to_owned(),
            count: files.len(),
            total: size(files.iter().map(|f| f.size).sum()),
            rows,
        }
    }
}

/// Makes text safe inside HTML, also in an attribute.
fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c => out.push(c),
        }
    }
    out
}

/// Bytes as the app shows them: powers of 1024, one decimal from MB on.
#[allow(clippy::cast_precision_loss)] // Three digits are shown.
fn size(bytes: u64) -> String {
    if bytes < 1024 {
        return format!("{bytes} B");
    }
    let mut value = bytes as f64 / 1024.0;
    let mut unit = "KB";
    for next in ["MB", "GB", "TB"] {
        if value < 1024.0 {
            break;
        }
        value /= 1024.0;
        unit = next;
    }
    let decimals = usize::from(unit != "KB" && value < 100.0);
    format!("{value:.decimals$} {unit}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn language_follows_the_browser() {
        for (header, want) in [
            ("", Language::English),
            ("ms-MY,ms;q=0.9,en;q=0.8", Language::Malay),
            ("zh-TW", Language::Chinese),
            ("ZH_cn", Language::Chinese),
            ("fr-FR,fr;q=0.9,zh;q=0.5,en;q=0.4", Language::Chinese),
            ("en;q=0.1, ms;q=0.25", Language::Malay),
            ("id-ID,id;q=0.9", Language::English),
            ("zh;q=0", Language::English),
            ("zh;q=abc,ms;q=2", Language::English),
        ] {
            assert_eq!(Language::choose(header), want, "{header:?}");
        }
    }

    #[test]
    fn sizes_read_like_in_the_app() {
        for (bytes, want) in [
            (0, "0 B"),
            (1023, "1023 B"),
            (1536, "2 KB"),
            (5 << 20, "5.0 MB"),
            (734_003_200, "700 MB"),
            (5 << 30, "5.0 GB"),
        ] {
            assert_eq!(size(bytes), want);
        }
    }

    #[test]
    fn pages_have_no_scripts_or_inline_styles_and_escape_names() {
        let hostile = "<script>alert(1)</script>\"'&";
        assert_eq!(
            escape(hostile),
            "&lt;script&gt;alert(1)&lt;/script&gt;&quot;&#39;&amp;"
        );
        let list = FileList::new(hostile, &[]);
        for language in [Language::English, Language::Malay, Language::Chinese] {
            for html in [
                enter_code(language, None),
                enter_code(language, Some(CodeProblem::Wrong)),
                file_list(language, &list),
                changed(language),
                not_found(language),
                continue_to_list(language),
            ] {
                for bad in ["<script", "style=", "javascript:", " on"] {
                    // " on" also starts words.
                    let found = html.contains(bad) && (bad != " on" || html.contains(" onclick"));
                    assert!(!found, "{bad} in {html}");
                }
                assert!(!html.contains("{}"), "{html}");
                // Nothing from outside the device.
                assert!(!html.contains("http://") && !html.contains("https://"));
            }
        }
    }
}
