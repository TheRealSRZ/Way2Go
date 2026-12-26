//! Answering requests from browsers. Everything in a request is hostile until its session cookie
//! has been checked, and stays suspect after that.

use std::io;
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::Bytes;
use http_body_util::{BodyExt, Limited};
use hyper::body::Incoming;
use hyper::header::{
    ACCEPT_LANGUAGE, ACCEPT_RANGES, ALLOW, CACHE_CONTROL, CONNECTION, CONTENT_DISPOSITION,
    CONTENT_LENGTH, CONTENT_RANGE, CONTENT_SECURITY_POLICY, CONTENT_TYPE, COOKIE, ETAG, HOST,
    HeaderMap, HeaderName, HeaderValue, IF_RANGE, LOCATION, ORIGIN, RANGE, REFERRER_POLICY,
    RETRY_AFTER, SET_COOKIE, TRANSFER_ENCODING, USER_AGENT, X_CONTENT_TYPE_OPTIONS,
    X_FRAME_OPTIONS,
};
use hyper::{Method, Request, Response, StatusCode};
use unicode_normalization::UnicodeNormalization;

use super::page::{self, CodeProblem, Language};
use super::send::{Body, Report, stream, stream_file};
use super::{Attempt, CODE_CHARS, Client, ShareEvent, State, visitor};

/// The session cookie. `__Host-` makes browsers accept it only over HTTPS and only for exactly
/// this address, so nothing else on the network can plant one.
const COOKIE_NAME: &str = "__Host-way2go";
/// Bytes in a session token.
pub(super) const TOKEN_BYTES: usize = 32;
/// Largest form with a code.
const MAX_FORM: usize = 256;
/// How long the form may take to arrive.
const FORM_TIMEOUT: Duration = Duration::from_secs(10);
/// At most this often does the app hear how a download is doing.
const PROGRESS_INTERVAL: Duration = Duration::from_millis(200);

/// Nothing may run, load or be sent anywhere, except the stylesheet, the icon and the form with
/// the code, all from this address.
const PAGE_POLICY: &str = "default-src 'none'; style-src 'self'; img-src 'self'; \
                           form-action 'self'; base-uri 'none'; frame-ancestors 'none'";
/// For downloads, should a browser ever show one instead of saving it.
const DOWNLOAD_POLICY: &str = "default-src 'none'; base-uri 'none'; form-action 'none'; \
                               frame-ancestors 'none'; sandbox";

type Reply = Response<Body>;

/// Answers one request and adds the headers every answer has.
pub(super) async fn answer(state: &Arc<State>, client: &Client, req: Request<Incoming>) -> Reply {
    let mut reply = route(state, client, req).await;
    let headers = reply.headers_mut();
    headers
        .entry(CONTENT_SECURITY_POLICY)
        .or_insert(HeaderValue::from_static(PAGE_POLICY));
    for (name, value) in [
        (X_CONTENT_TYPE_OPTIONS, "nosniff"),
        (REFERRER_POLICY, "no-referrer"),
        (X_FRAME_OPTIONS, "DENY"),
        (CACHE_CONTROL, "no-store"),
        (
            HeaderName::from_static("cross-origin-resource-policy"),
            "same-origin",
        ),
        (
            HeaderName::from_static("cross-origin-opener-policy"),
            "same-origin",
        ),
        (
            HeaderName::from_static("permissions-policy"),
            "camera=(), geolocation=(), microphone=(), payment=(), usb=()",
        ),
    ] {
        headers.insert(name, HeaderValue::from_static(value));
    }
    reply
}

async fn route(state: &Arc<State>, client: &Client, req: Request<Incoming>) -> Reply {
    if !names_us(&req, &client.host) {
        // A website whose name was pointed at this address (DNS rebinding), or a proxy.
        return closing(text(StatusCode::MISDIRECTED_REQUEST, "wrong address"));
    }
    let language = Language::choose(header_text(req.headers(), &ACCEPT_LANGUAGE).unwrap_or(""));
    let get = req.method() == Method::GET;
    if req.method() == Method::POST {
        return if req.uri().path() == "/" {
            submit_code(state, client, language, req).await
        } else {
            not_allowed("GET, HEAD")
        };
    }
    if !get && req.method() != Method::HEAD {
        return not_allowed("GET, HEAD, POST");
    }
    if has_body(req.headers()) {
        return closing(text(StatusCode::BAD_REQUEST, "no body expected"));
    }
    let path = req.uri().path();
    let reply = match path {
        "/style.css" => asset("text/css; charset=utf-8", page::STYLE),
        "/icon.svg" => asset("image/svg+xml", page::ICON),
        _ => {
            let session = session_of(state, req.headers());
            if let Some(code) = path.strip_prefix("/s/") {
                if !get {
                    return not_allowed("GET");
                }
                open_link(state, client, language, session, code, &req)
            } else if path == "/" {
                match session {
                    Some(_) => html(StatusCode::OK, state.list_page(language)),
                    None => html(StatusCode::OK, page::enter_code(language, None)),
                }
            } else if path == page::ALL || path.starts_with("/f/") {
                let Some(visitor) = session else {
                    // The same answer whether or not there is such a file.
                    let form = page::enter_code(language, None);
                    return without_body_if(!get, html(StatusCode::FORBIDDEN, form));
                };
                match wanted(state, path) {
                    // Has a body of its own for GET only.
                    Some(file) => {
                        return download(state, visitor, file, language, get, req.headers()).await;
                    }
                    None => html(StatusCode::NOT_FOUND, page::not_found(language)),
                }
            } else {
                html(StatusCode::NOT_FOUND, page::not_found(language))
            }
        }
    };
    without_body_if(!get, reply)
}

/// Whether the request is for this address, in the way a browser asks for it.
fn names_us(req: &Request<Incoming>, host: &str) -> bool {
    let mut hosts = req.headers().get_all(HOST).iter();
    // An address in the request line (`GET https://... HTTP/1.1`) is for proxies.
    req.uri().authority().is_none()
        && hosts
            .next()
            .is_some_and(|h| h.as_bytes() == host.as_bytes())
        && hosts.next().is_none()
}

fn has_body(headers: &HeaderMap) -> bool {
    headers.contains_key(TRANSFER_ENCODING)
        || headers
            .get(CONTENT_LENGTH)
            .is_some_and(|v| v.as_bytes() != b"0")
}

/// A header's only value, if it is plain text.
fn header_text<'a>(headers: &'a HeaderMap, name: &HeaderName) -> Option<&'a str> {
    let mut values = headers.get_all(name).iter();
    let value = values.next()?;
    if values.next().is_some() {
        return None;
    }
    value.to_str().ok()
}

// ---- The code -------------------------------------------------------------------------------

/// `GET /s/<code>`: the link behind the QR code. Swaps the code for a cookie and goes on to an
/// address without it.
fn open_link(
    state: &State,
    client: &Client,
    language: Language,
    session: Option<u32>,
    code: &str,
    req: &Request<Incoming>,
) -> Reply {
    let fetch = |name: &'static str| header_text(req.headers(), &HeaderName::from_static(name));
    // Only for opening a page of its own. Otherwise any website could quietly use up someone's
    // tries by asking for pictures or frames at this address.
    if fetch("sec-fetch-mode").is_some_and(|mode| mode != "navigate")
        || fetch("sec-fetch-dest").is_some_and(|dest| dest != "document")
    {
        return text(StatusCode::FORBIDDEN, "open this address as a page");
    }
    let cookie = if session.is_some() {
        None
    } else {
        match state.try_code(client.ip, normalize_code(code).as_deref()) {
            Attempt::Right => Some(start_session(state, client, req.headers())),
            Attempt::Wrong => return code_refused(language, CodeProblem::Wrong),
            Attempt::Locked => return code_refused(language, CodeProblem::TooMany),
        }
    };
    let mut reply = if fetch("sec-fetch-site") == Some("cross-site") {
        html(StatusCode::OK, page::continue_to_list(language))
    } else {
        to_list()
    };
    if let Some(cookie) = cookie {
        reply.headers_mut().insert(SET_COOKIE, cookie);
    }
    reply
}

/// `POST /`: the code, typed by hand.
async fn submit_code(
    state: &State,
    client: &Client,
    language: Language,
    req: Request<Incoming>,
) -> Reply {
    if !from_our_page(req.headers(), &client.host) {
        return closing(text(
            StatusCode::FORBIDDEN,
            "send the form from its own page",
        ));
    }
    let form = header_text(req.headers(), &CONTENT_TYPE).is_some_and(|t| {
        t.split(';').next().is_some_and(|t| {
            t.trim()
                .eq_ignore_ascii_case("application/x-www-form-urlencoded")
        })
    });
    if !form {
        return closing(text(StatusCode::UNSUPPORTED_MEDIA_TYPE, "send the form"));
    }
    let (head, body) = req.into_parts();
    let read = Limited::new(body, MAX_FORM).collect();
    let bytes = match tokio::time::timeout(FORM_TIMEOUT, read).await {
        Err(_) => return closing(text(StatusCode::REQUEST_TIMEOUT, "too slow")),
        Ok(Err(_)) => return closing(text(StatusCode::PAYLOAD_TOO_LARGE, "too long")),
        Ok(Ok(body)) => body.to_bytes(),
    };
    let code = form_code(&bytes);
    match state.try_code(client.ip, code.as_deref()) {
        Attempt::Wrong => code_refused(language, CodeProblem::Wrong),
        Attempt::Locked => code_refused(language, CodeProblem::TooMany),
        Attempt::Right => {
            let cookie = start_session(state, client, &head.headers);
            let mut reply = to_list();
            reply.headers_mut().insert(SET_COOKIE, cookie);
            reply
        }
    }
}

/// Whether a form came from the page this server gave out, as far as the browser tells.
///
/// Older browsers send no `Sec-Fetch-Site`, and because of the page's `no-referrer` their `Origin`
/// is `null`. That is let through: a form from elsewhere still has to hold the right code.
fn from_our_page(headers: &HeaderMap, host: &str) -> bool {
    let site = HeaderName::from_static("sec-fetch-site");
    if headers.contains_key(&site) {
        return header_text(headers, &site) == Some("same-origin");
    }
    !headers.contains_key(ORIGIN)
        || header_text(headers, &ORIGIN)
            .is_some_and(|o| o == "null" || o.strip_prefix("https://") == Some(host))
}

fn code_refused(language: Language, problem: CodeProblem) -> Reply {
    let status = match problem {
        CodeProblem::Wrong => StatusCode::FORBIDDEN,
        CodeProblem::TooMany => StatusCode::TOO_MANY_REQUESTS,
    };
    let mut reply = html(status, page::enter_code(language, Some(problem)));
    if problem == CodeProblem::TooMany {
        reply
            .headers_mut()
            .insert(RETRY_AFTER, HeaderValue::from_static("60"));
    }
    reply
}

/// Reads the `code` field of a submitted form.
fn form_code(body: &[u8]) -> Option<String> {
    let value = body
        .split(|&b| b == b'&')
        .find_map(|field| field.strip_prefix(b"code="))?;
    let mut decoded = Vec::with_capacity(value.len());
    let mut bytes = value.iter();
    while let Some(&b) = bytes.next() {
        decoded.push(match b {
            b'+' => b' ',
            b'%' => {
                let mut digit = || char::from(*bytes.next()?).to_digit(16);
                let (high, low) = (digit()?, digit()?);
                u8::try_from(high * 16 + low).ok()?
            }
            b => b,
        });
    }
    normalize_code(std::str::from_utf8(&decoded).ok()?)
}

/// Brings a code into the form it is kept in, the way people may type it: any case, with spaces
/// or dashes, full-width letters from a Chinese keyboard, and the letters O, I and L for the
/// digits they look like. `None` if it cannot be a code.
fn normalize_code(typed: &str) -> Option<String> {
    let mut code = String::with_capacity(CODE_CHARS);
    for c in typed.nfkc().take(MAX_FORM) {
        if c.is_whitespace() || matches!(c, '-' | '_' | '\u{2010}'..='\u{2015}' | '\u{2212}') {
            continue;
        }
        code.push(match c.to_ascii_uppercase() {
            'O' => '0',
            'I' | 'L' => '1',
            c if c.is_ascii_alphanumeric() => c,
            _ => return None,
        });
    }
    (code.len() == CODE_CHARS).then_some(code)
}

// ---- Sessions -------------------------------------------------------------------------------

/// Lets the browser in and returns its cookie.
fn start_session(state: &State, client: &Client, headers: &HeaderMap) -> HeaderValue {
    let agent = header_text(headers, &USER_AGENT).unwrap_or_default();
    let (browser, system) = visitor::recognize(agent);
    let token = state.add_session(client, browser, system);
    let cookie = format!(
        "{COOKIE_NAME}={}; Path=/; Secure; HttpOnly; SameSite=Strict",
        crate::identity::hex_encode(&token)
    );
    HeaderValue::from_str(&cookie).unwrap_or(HeaderValue::from_static(""))
}

/// The visitor whose cookie the request has.
fn session_of(state: &State, headers: &HeaderMap) -> Option<u32> {
    headers
        .get_all(COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .filter_map(|pair| pair.trim().split_once('='))
        .find(|(name, _)| *name == COOKIE_NAME)
        .and_then(|(_, value)| read_token(value))
        .and_then(|token| state.find_session(&token))
}

fn read_token(hex: &str) -> Option<[u8; TOKEN_BYTES]> {
    let mut digits = hex.bytes().map(|b| char::from(b).to_digit(16));
    let mut token = [0u8; TOKEN_BYTES];
    for byte in &mut token {
        let (high, low) = (digits.next()??, digits.next()??);
        *byte = u8::try_from(high * 16 + low).ok()?;
    }
    digits.next().is_none().then_some(token)
}

// ---- Downloads ------------------------------------------------------------------------------

/// Something to download: one file, or `None` for all of them as a ZIP.
type Item = Option<usize>;

fn wanted(state: &State, path: &str) -> Option<Item> {
    if path == page::ALL {
        return state.archive.is_some().then_some(None);
    }
    let number = path.strip_prefix("/f/")?;
    // One spelling for each file.
    let plain = !number.is_empty()
        && number.len() <= 5
        && number.bytes().all(|b| b.is_ascii_digit())
        && (number == "0" || !number.starts_with('0'));
    let index: usize = plain.then(|| number.parse().ok())??;
    (index < state.files.len()).then_some(Some(index))
}

async fn download(
    state: &Arc<State>,
    visitor: u32,
    item: Item,
    language: Language,
    get: bool,
    headers: &HeaderMap,
) -> Reply {
    let (size, name, tag) = match (item, &state.archive) {
        (Some(index), _) => {
            let file = &state.files[index];
            (
                file.size,
                file.name.as_str(),
                format!("\"{}-{index}\"", state.tag),
            )
        }
        (None, Some(archive)) => (
            archive.size,
            state.archive_name.as_str(),
            format!("\"{}-all\"", state.tag),
        ),
        (None, None) => return html(StatusCode::NOT_FOUND, page::not_found(language)),
    };
    let range = if get {
        choose_range(headers, size, &tag)
    } else {
        Range::All
    };
    let (status, start, len) = match range {
        Range::All => (StatusCode::OK, 0, size),
        Range::Part(start, len) => (StatusCode::PARTIAL_CONTENT, start, len),
        Range::Impossible => {
            let mut reply = text(StatusCode::RANGE_NOT_SATISFIABLE, "no such part");
            insert(&mut reply, CONTENT_RANGE, &format!("bytes */{size}"));
            return reply;
        }
    };
    let body = if get {
        let Ok(body) = open(state, visitor, item, (start, len), size).await else {
            return html(StatusCode::GONE, page::changed(language));
        };
        body
    } else {
        Body::Whole(Bytes::new())
    };
    let mut reply = Response::new(body);
    *reply.status_mut() = status;
    let headers = reply.headers_mut();
    headers.insert(CONTENT_LENGTH, HeaderValue::from(len));
    headers.insert(ACCEPT_RANGES, HeaderValue::from_static("bytes"));
    headers.insert(
        CONTENT_TYPE,
        HeaderValue::from_static("application/octet-stream"),
    );
    headers.insert(
        CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(DOWNLOAD_POLICY),
    );
    insert(&mut reply, ETAG, &tag);
    insert(&mut reply, CONTENT_DISPOSITION, &content_disposition(name));
    if status == StatusCode::PARTIAL_CONTENT {
        let last = start + len - 1;
        insert(
            &mut reply,
            CONTENT_RANGE,
            &format!("bytes {start}-{last}/{size}"),
        );
    }
    reply
}

/// Opens what is wanted and starts reading it. Fails if a file is not what it was.
async fn open(
    state: &Arc<State>,
    visitor: u32,
    item: Item,
    (start, len): (u64, u64),
    size: u64,
) -> io::Result<Body> {
    let checked = {
        let state = state.clone();
        tokio::task::spawn_blocking(move || match item {
            Some(index) => state.files[index].open().map(Some),
            // Better a page that says so now than a ZIP that breaks off halfway.
            None => state
                .files
                .iter()
                .try_for_each(|f| f.check().map(drop))
                .map(|()| None),
        })
    };
    let file = checked.await.map_err(io::Error::other)??;
    let report = Box::new(Progress::start(
        state.clone(),
        visitor,
        item,
        start,
        len,
        size,
    ));
    if let (Some(index), Some(file)) = (item, file) {
        let files = state.files.clone();
        return Ok(stream_file(files, index, file, (start, len), report));
    }
    let state = state.clone();
    Ok(stream(start, len, report, move |out| {
        match &state.archive {
            Some(archive) => archive.write(&state.files, out),
            None => Err(io::ErrorKind::NotFound.into()),
        }
    }))
}

/// Tells the app about one download.
struct Progress {
    state: Arc<State>,
    visitor: u32,
    file: Option<u32>,
    start: u64,
    len: u64,
    size: u64,
    last: Instant,
}

impl Progress {
    fn start(state: Arc<State>, visitor: u32, item: Item, start: u64, len: u64, size: u64) -> Self {
        let file = item.and_then(|i| u32::try_from(i).ok());
        state.touch();
        state.emit(ShareEvent::DownloadStarted {
            visitor,
            file,
            sent: start,
            size,
        });
        Self {
            state,
            visitor,
            file,
            start,
            len,
            size,
            last: Instant::now(),
        }
    }
}

impl Report for Progress {
    fn progress(&mut self, sent: u64) {
        if self.last.elapsed() < PROGRESS_INTERVAL {
            return;
        }
        self.last = Instant::now();
        self.state.touch();
        self.state.emit(ShareEvent::DownloadProgress {
            visitor: self.visitor,
            file: self.file,
            sent: self.start + sent,
        });
    }

    fn ended(&mut self, complete: bool) {
        self.state.touch();
        let (visitor, file) = (self.visitor, self.file);
        // A browser that asked for a part in the middle still has more to fetch.
        self.state
            .emit(if complete && self.start + self.len == self.size {
                ShareEvent::DownloadFinished { visitor, file }
            } else {
                ShareEvent::DownloadStopped { visitor, file }
            });
    }
}

#[derive(Debug, PartialEq, Eq)]
enum Range {
    All,
    /// Start and length.
    Part(u64, u64),
    Impossible,
}

/// Which part of `size` bytes to send (RFC 9110, section 14). A range that is not understood, or
/// that belongs to something else than `tag`, gets everything, as the standard says.
fn choose_range(headers: &HeaderMap, size: u64, tag: &str) -> Range {
    if headers.contains_key(IF_RANGE) && header_text(headers, &IF_RANGE) != Some(tag) {
        return Range::All;
    }
    let Some((first, last)) = header_text(headers, &RANGE)
        .and_then(|r| r.strip_prefix("bytes="))
        .and_then(|r| r.trim().split_once('-'))
    else {
        return Range::All;
    };
    // Several ranges at once have a comma here, which is not a number.
    match (byte_count(first), byte_count(last)) {
        (None, Some(n)) if first.is_empty() => {
            let len = n.min(size);
            if len == 0 {
                Range::Impossible
            } else {
                Range::Part(size - len, len)
            }
        }
        (Some(start), last_byte) if last_byte.is_some() || last.is_empty() => {
            let last_byte = last_byte.unwrap_or(u64::MAX);
            if last_byte < start {
                Range::All
            } else if start >= size {
                Range::Impossible
            } else {
                Range::Part(start, last_byte.min(size - 1) - start + 1)
            }
        }
        _ => Range::All,
    }
}

/// A plain decimal number. One that is too large to hold is as good as endless.
fn byte_count(digits: &str) -> Option<u64> {
    if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(digits.parse().unwrap_or(u64::MAX))
}

/// `attachment` with the file's name (RFC 6266). A name beyond plain ASCII is given twice: spelled
/// out for browsers, which all understand `filename*` (RFC 8187), and simplified for the rest.
fn content_disposition(name: &str) -> String {
    use std::fmt::Write as _;
    let plain = |c: char| c == ' ' || (c.is_ascii_graphic() && !matches!(c, '"' | '\\' | '%'));
    let simple: String = name
        .chars()
        .map(|c| if plain(c) { c } else { '_' })
        .collect();
    let mut value = format!("attachment; filename=\"{simple}\"");
    if simple != name {
        value.push_str("; filename*=UTF-8''");
        for b in name.bytes() {
            if b.is_ascii_alphanumeric() || b"!#$&+-.^_`|~".contains(&b) {
                value.push(char::from(b));
            } else {
                let _ = write!(value, "%{b:02X}");
            }
        }
    }
    value
}

// ---- Answers --------------------------------------------------------------------------------

fn respond(status: StatusCode, content_type: &'static str, body: Bytes) -> Reply {
    let mut reply = Response::new(Body::Whole(body));
    *reply.status_mut() = status;
    reply
        .headers_mut()
        .insert(CONTENT_TYPE, HeaderValue::from_static(content_type));
    reply
}

fn html(status: StatusCode, page: impl Into<Bytes>) -> Reply {
    respond(status, "text/html; charset=utf-8", page.into())
}

/// For requests that no person makes with a browser.
fn text(status: StatusCode, message: &'static str) -> Reply {
    respond(
        status,
        "text/plain; charset=utf-8",
        Bytes::from_static(message.as_bytes()),
    )
}

fn asset(content_type: &'static str, content: &'static str) -> Reply {
    respond(
        StatusCode::OK,
        content_type,
        Bytes::from_static(content.as_bytes()),
    )
}

fn to_list() -> Reply {
    let mut reply = text(StatusCode::SEE_OTHER, "");
    reply
        .headers_mut()
        .insert(LOCATION, HeaderValue::from_static("/"));
    reply
}

fn not_allowed(allow: &'static str) -> Reply {
    let mut reply = closing(text(StatusCode::METHOD_NOT_ALLOWED, "not allowed"));
    reply
        .headers_mut()
        .insert(ALLOW, HeaderValue::from_static(allow));
    reply
}

/// Closes the connection after this answer, along with whatever body the request still has.
fn closing(mut reply: Reply) -> Reply {
    reply
        .headers_mut()
        .insert(CONNECTION, HeaderValue::from_static("close"));
    reply
}

/// The answer to `HEAD`: the same headers, and the length of what is left out.
fn without_body_if(head: bool, mut reply: Reply) -> Reply {
    if head && let Body::Whole(bytes) = reply.body_mut() {
        let len = std::mem::take(bytes).len();
        reply
            .headers_mut()
            .insert(CONTENT_LENGTH, HeaderValue::from(len));
    }
    reply
}

/// Adds a header made at run time. All of them are plain ASCII by the way they are made; one that
/// is not after all is left out rather than sent broken.
fn insert(reply: &mut Reply, name: HeaderName, value: &str) {
    if let Ok(value) = HeaderValue::from_str(value) {
        reply.headers_mut().insert(name, value);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codes_are_read_the_way_people_type_them() {
        let want = Some("7KQ2M9XAT4B0".to_owned());
        for typed in [
            "7KQ2-M9XA-T4B0",
            " 7kq2 m9xa t4bo ",
            "7kq2–m9xa—t4b0",
            "７ＫＱ２Ｍ９ＸＡＴ４Ｂ０",
            "7KQ2M9XAT4BO",
        ] {
            assert_eq!(normalize_code(typed), want, "{typed}");
        }
        assert_eq!(
            normalize_code("il00-0000-0000").as_deref(),
            Some("110000000000")
        );
        for bad in ["", "7KQ2", "7KQ2M9XAT4B0A", "7KQ2M9XAT4B/", "é00000000000"] {
            assert_eq!(normalize_code(bad), None, "{bad}");
        }
        assert_eq!(form_code(b"x=1&code=7kq2+m9xa%2Dt4b0"), want);
        assert_eq!(form_code(b"code=%"), None);
        assert_eq!(form_code(b"code=%zz"), None);
        assert_eq!(form_code(b"code=%ff"), None);
        assert_eq!(form_code(b"nothing"), None);
    }

    #[test]
    fn ranges_follow_the_standard() {
        let choose = |range: &str, if_range: Option<&str>| {
            let mut headers = HeaderMap::new();
            headers.insert(RANGE, HeaderValue::from_str(range).unwrap());
            if let Some(tag) = if_range {
                headers.insert(IF_RANGE, HeaderValue::from_str(tag).unwrap());
            }
            choose_range(&headers, 1000, "\"t-1\"")
        };
        assert_eq!(choose("bytes=0-", None), Range::Part(0, 1000));
        assert_eq!(choose("bytes=0-0", None), Range::Part(0, 1));
        assert_eq!(choose("bytes=990-5000", None), Range::Part(990, 10));
        assert_eq!(choose("bytes=-1", None), Range::Part(999, 1));
        assert_eq!(choose("bytes=-5000", None), Range::Part(0, 1000));
        assert_eq!(
            choose("bytes=5-99999999999999999999999999", None),
            Range::Part(5, 995)
        );
        for impossible in ["bytes=1000-", "bytes=-0", "bytes=99999999999999999999999-"] {
            assert_eq!(choose(impossible, None), Range::Impossible, "{impossible}");
        }
        for ignored in [
            "bytes=5-2",
            "bytes=0-1,5-6",
            "bytes=-",
            "bytes=a-b",
            "bytes=+1-2",
            "items=0-1",
            "bytes 0-1",
        ] {
            assert_eq!(choose(ignored, None), Range::All, "{ignored}");
        }
        assert_eq!(choose("bytes=5-", Some("\"t-1\"")), Range::Part(5, 995));
        for other in ["\"t-2\"", "W/\"t-1\"", "Wed, 21 Oct 2026 07:28:00 GMT"] {
            assert_eq!(choose("bytes=5-", Some(other)), Range::All, "{other}");
        }
    }

    #[test]
    fn names_cannot_break_out_of_the_header() {
        assert_eq!(
            content_disposition("report 1.pdf"),
            "attachment; filename=\"report 1.pdf\""
        );
        assert_eq!(
            content_disposition("a\"b\\c%41.txt"),
            "attachment; filename=\"a_b_c_41.txt\"; filename*=UTF-8''a%22b%5Cc%2541.txt"
        );
        assert_eq!(
            content_disposition("照片.jpg"),
            "attachment; filename=\"__.jpg\"; filename*=UTF-8''%E7%85%A7%E7%89%87.jpg"
        );
        let value = content_disposition("x\r\nSet-Cookie: a=b;'*");
        assert!(!value.contains(['\r', '\n']));
        assert!(value.ends_with("x%0D%0ASet-Cookie%3A%20a%3Db%3B%27%2A"));
    }

    #[test]
    fn a_form_from_another_site_is_refused() {
        let host = "192.168.1.5:52021";
        let check = |list: &[(&'static str, &'static str)]| {
            let mut headers = HeaderMap::new();
            for (name, value) in list {
                headers.append(*name, HeaderValue::from_static(value));
            }
            from_our_page(&headers, host)
        };
        assert!(check(&[]));
        assert!(check(&[("origin", "null")]));
        assert!(check(&[("origin", "https://192.168.1.5:52021")]));
        assert!(check(&[
            ("sec-fetch-site", "same-origin"),
            ("origin", "null")
        ]));
        assert!(!check(&[
            ("sec-fetch-site", "cross-site"),
            ("origin", "null")
        ]));
        assert!(!check(&[("sec-fetch-site", "none")]));
        assert!(!check(&[("origin", "http://192.168.1.5:52021")]));
        assert!(!check(&[("origin", "https://evil.example")]));
        assert!(!check(&[("origin", "null"), ("origin", "null")]));
    }
}
