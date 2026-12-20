use regex::Regex;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    fs,
    hash::{DefaultHasher, Hash, Hasher},
    path::PathBuf,
    sync::{
        LazyLock, Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
};
mod classes;
mod commit;
mod git;
mod gitignore;
mod large;

fn err(e: impl ToString) -> String {
    e.to_string()
}
fn utf8_lossy(bytes: Vec<u8>) -> String {
    String::from_utf8(bytes).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned())
}
#[inline]
pub(crate) fn utf16_len(s: &str) -> usize {
    if s.is_ascii() {
        s.len()
    } else {
        s.encode_utf16().count()
    }
}
#[inline]
pub(crate) fn find_ascii_ci(haystack: &[u8], needle_lower: &[u8]) -> Option<usize> {
    let nlen = needle_lower.len();
    if nlen == 0 {
        return Some(0);
    }
    if haystack.len() < nlen {
        return None;
    }
    let b0 = needle_lower[0];
    let search = &haystack[..haystack.len() - nlen + 1];
    let mut pos = 0;
    if b0.is_ascii_alphabetic() {
        let b0_up = b0.to_ascii_uppercase();
        while let Some(rel) = memchr::memchr2(b0, b0_up, &search[pos..]) {
            let idx = pos + rel;
            if haystack[idx..idx + nlen].eq_ignore_ascii_case(needle_lower) {
                return Some(idx);
            }
            pos = idx + 1;
        }
    } else {
        while let Some(rel) = memchr::memchr(b0, &search[pos..]) {
            let idx = pos + rel;
            if haystack[idx..idx + nlen].eq_ignore_ascii_case(needle_lower) {
                return Some(idx);
            }
            pos = idx + 1;
        }
    }
    None
}
fn s<'a>(v: &'a Value, k: &str) -> &'a str {
    v[k].as_str().unwrap_or_default()
}
static TICKETS: LazyLock<Mutex<HashMap<String, u64>>> = LazyLock::new(Default::default);
fn cancelled(a: &Value) -> bool {
    let key = s(a, "ticket");
    !key.is_empty()
        && TICKETS
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(key)
            .copied()
            != a["gen"].as_u64()
}
// Load only rules inside the selected scope. In particular, avoid probing
// parent directories outside the folder granted by Finder.
fn files_in(root: &str) -> impl Iterator<Item = std::io::Result<PathBuf>> {
    use gitignore::Gitignore;
    use std::path::Path;
    let mut stack = vec![(fs::read_dir(root), Gitignore::from_dir(Path::new(root)))];
    std::iter::from_fn(move || {
        loop {
            let (dir, _) = stack.last_mut()?;
            let iter = match dir {
                Ok(d) => d,
                Err(_) => return Some(Err(stack.pop().unwrap().0.unwrap_err())),
            };
            let item = match iter.next() {
                Some(Ok(d)) => d,
                Some(Err(e)) => return Some(Err(e)),
                None => {
                    stack.pop();
                    continue;
                }
            };
            if item.file_name() == ".git" {
                continue;
            }
            let Ok(kind) = item.file_type() else { continue };
            let path = item.path();
            let ignored = stack
                .iter()
                .rev()
                .filter_map(|(_, g)| g.as_ref())
                .find_map(|g| g.matched(&path, kind.is_dir()))
                .unwrap_or(false);
            if ignored {
                continue;
            }
            if kind.is_dir() {
                stack.push((fs::read_dir(&path), Gitignore::from_dir(&path)))
            } else if kind.is_file() {
                return Some(Ok(path));
            }
        }
    })
}

enum SearchMode {
    LiteralCs(memchr::memmem::Finder<'static>),
    LiteralAsciiCi(Vec<u8>),
    Regex(Regex),
}

fn search_file_content(
    name: &str,
    path: &std::path::Path,
    mode: &SearchMode,
    max_hits: usize,
) -> Result<Vec<Value>, bool> {
    // Err(true) = skipped (unreadable/too big/non-UTF8), Err(false) = binary (not counted as skipped)
    if path.metadata().map_or(true, |m| m.len() > 8_388_608) {
        return Err(true);
    }
    let Ok(bytes) = fs::read(path) else {
        return Err(true);
    };
    if memchr::memchr(0, &bytes).is_some() {
        return Err(false);
    }
    let Ok(text) = String::from_utf8(bytes) else {
        return Err(true);
    };
    let bytes = text.as_bytes();
    let mut hits = Vec::new();
    let mut stamp: Option<String> = None;
    let mut last_nl_pos = 0usize;
    let mut line_num = 1usize;

    let mut emit = |line_start: usize, body_end: usize, m_start: usize, m_len: usize| -> bool {
        line_num += memchr::memchr_iter(b'\n', &bytes[last_nl_pos..line_start]).count();
        last_nl_pos = line_start;
        let body = &text[line_start..body_end];
        let mut begin = m_start.saturating_sub(60);
        while !body.is_char_boundary(begin) {
            begin -= 1;
        }
        let snippet: String = body[begin..].chars().take(240).collect();
        let col_u16 = utf16_len(&body[..m_start]);
        let len_u16 = utf16_len(&body[m_start..m_start + m_len]);
        let stamp_str = stamp.get_or_insert_with(|| {
            let mut h = DefaultHasher::new();
            text.hash(&mut h);
            h.finish().to_string()
        });
        hits.push(json!([
            name,
            line_num,
            snippet,
            stamp_str.as_str(),
            col_u16,
            len_u16
        ]));
        hits.len() < max_hits
    };

    if max_hits == 0 {
        return Ok(hits);
    }
    let mut pos = 0usize;
    match mode {
        SearchMode::LiteralCs(finder) => {
            let q_len = finder.needle().len();
            while pos < bytes.len() {
                let Some(rel) = finder.find(&bytes[pos..]) else {
                    break;
                };
                let abs = pos + rel;
                let line_start = memchr::memrchr(b'\n', &bytes[..abs]).map_or(0, |i| i + 1);
                let line_end = memchr::memchr(b'\n', &bytes[abs + q_len..])
                    .map_or(bytes.len(), |i| abs + q_len + i);
                let mut body_end = line_end;
                while body_end > line_start && matches!(bytes[body_end - 1], b'\r' | b'\n') {
                    body_end -= 1;
                }
                if abs + q_len <= body_end && !emit(line_start, body_end, abs - line_start, q_len) {
                    break;
                }
                pos = if line_end < bytes.len() {
                    line_end + 1
                } else {
                    bytes.len()
                };
            }
        }
        SearchMode::LiteralAsciiCi(q_lower) => {
            let q_len = q_lower.len();
            while pos < bytes.len() {
                let Some(rel) = find_ascii_ci(&bytes[pos..], q_lower) else {
                    break;
                };
                let abs = pos + rel;
                let line_start = memchr::memrchr(b'\n', &bytes[..abs]).map_or(0, |i| i + 1);
                let line_end = memchr::memchr(b'\n', &bytes[abs + q_len..])
                    .map_or(bytes.len(), |i| abs + q_len + i);
                let mut body_end = line_end;
                while body_end > line_start && matches!(bytes[body_end - 1], b'\r' | b'\n') {
                    body_end -= 1;
                }
                if abs + q_len <= body_end && !emit(line_start, body_end, abs - line_start, q_len) {
                    break;
                }
                pos = if line_end < bytes.len() {
                    line_end + 1
                } else {
                    bytes.len()
                };
            }
        }
        SearchMode::Regex(re) => {
            while pos < bytes.len() {
                let Some(m) = re.find_at(&text, pos) else {
                    break;
                };
                let line_start = memchr::memrchr(b'\n', &bytes[..m.start()]).map_or(0, |i| i + 1);
                let line_end = memchr::memchr(b'\n', &bytes[m.start()..])
                    .map_or(bytes.len(), |i| m.start() + i);
                let mut body_end = line_end;
                while body_end > line_start && matches!(bytes[body_end - 1], b'\r' | b'\n') {
                    body_end -= 1;
                }
                if m.end() <= body_end {
                    if !emit(line_start, body_end, m.start() - line_start, m.len()) {
                        break;
                    }
                } else if let Some(lm) = re.find(&text[line_start..body_end])
                    && !emit(line_start, body_end, lm.start(), lm.len())
                {
                    break;
                }
                pos = if line_end < bytes.len() {
                    line_end + 1
                } else {
                    bytes.len()
                };
            }
        }
    }
    Ok(hits)
}

fn search(a: &Value) -> Result<Value, String> {
    let p = s(a, "p");
    let q = s(a, "q");
    let names = a["names"] == true;
    let filter = s(a, "filter");
    let replacing = a["files"].is_object();

    if names {
        let name_query = q.to_lowercase();
        let query_ascii = name_query.is_ascii();
        let mut result = Vec::new();
        let mut skipped = 0usize;
        for item in files_in(p) {
            if cancelled(a) {
                return Err("Cancelled".into());
            }
            let Ok(item) = item else {
                skipped += 1;
                continue;
            };
            let path = item.as_path();
            let Some(name) = path.to_str() else { continue };
            let rel = path.strip_prefix(p).unwrap_or(path).to_string_lossy();
            let matched = if query_ascii && rel.is_ascii() {
                let mut rb = rel.bytes().map(|b| b.to_ascii_lowercase());
                name_query.bytes().all(|c| rb.any(|x| x == c))
            } else {
                let mut chars = rel.chars().flat_map(char::to_lowercase);
                name_query.chars().all(|c| chars.any(|x| x == c))
            };
            if matched {
                result.push(json!([name, 1, rel, 0]));
                if result.len() >= 400 {
                    break;
                }
            }
        }
        return Ok(Value::Array(vec![
            Value::Array(result),
            skipped.into(),
            false.into(),
            0.into(),
        ]));
    }

    let is_regex = a["regex"] == true;
    let is_word = a["word"] == true;
    let sensitive = a["sensitive"] == true;

    let filter_matches = |name: &str| -> bool {
        filter.is_empty()
            || filter
                .split(',')
                .any(|f| name.ends_with(f.trim().trim_start_matches('*')))
    };

    if replacing {
        let mut pat = if is_regex {
            q.to_owned()
        } else {
            regex::escape(q)
        };
        if is_word {
            pat = format!(r"\b(?:{pat})\b");
        }
        let re = regex::RegexBuilder::new(&pat)
            .case_insensitive(!sensitive)
            .build()
            .map_err(err)?;
        let mut count = 0usize;
        let mut skipped = 0usize;
        let replacement = s(a, "replacement");
        for item in files_in(p) {
            if cancelled(a) {
                return Err("Cancelled".into());
            }
            let Ok(item) = item else {
                skipped += 1;
                continue;
            };
            let path = item.as_path();
            let Some(name) = path.to_str() else { continue };
            if !filter_matches(name) || a["files"].get(name).is_none() {
                continue;
            }
            if path.metadata().map_or(true, |m| m.len() > 8_388_608) {
                skipped += 1;
                continue;
            }
            let Ok(bytes) = fs::read(path) else {
                skipped += 1;
                continue;
            };
            if memchr::memchr(0, &bytes).is_some() {
                continue;
            }
            let Ok(text) = String::from_utf8(bytes) else {
                skipped += 1;
                continue;
            };
            let stamp = {
                let mut h = DefaultHasher::new();
                text.hash(&mut h);
                h.finish().to_string()
            };
            if a["files"][name] != stamp {
                skipped += 1;
                continue;
            }
            let mut changed = String::with_capacity(text.len());
            for line in text.split_inclusive('\n') {
                let body = line.trim_end_matches(['\n', '\r']);
                if re.find(body).is_some() {
                    let new = if is_regex {
                        re.replace_all(body, replacement)
                    } else {
                        re.replace_all(body, regex::NoExpand(replacement))
                    };
                    changed.push_str(&new);
                    changed.push_str(&line[body.len()..]);
                    count += 1;
                } else {
                    changed.push_str(line);
                }
            }
            if changed != text {
                if fs::read_to_string(path).ok().as_ref() != Some(&text) {
                    return Err(format!("File changed: {name}"));
                }
                let temp = path.with_file_name(format!(".editor-{}", std::process::id()));
                use std::io::Write;
                let mut f = fs::File::create_new(&temp).map_err(err)?;
                f.write_all(changed.as_bytes()).map_err(err)?;
                f.set_permissions(path.metadata().map_err(err)?.permissions())
                    .map_err(err)?;
                fs::rename(temp, path).map_err(err)?;
            }
        }
        return Ok(Value::Array(vec![
            Value::Array(Vec::new()),
            skipped.into(),
            false.into(),
            count.into(),
        ]));
    }

    let mode = if !is_regex && !is_word && !q.is_empty() && !q.contains(['\n', '\r']) {
        if sensitive {
            SearchMode::LiteralCs(memchr::memmem::Finder::new(q.as_bytes()).into_owned())
        } else if q.is_ascii() {
            SearchMode::LiteralAsciiCi(q.to_ascii_lowercase().into_bytes())
        } else {
            SearchMode::Regex(
                regex::RegexBuilder::new(&regex::escape(q))
                    .case_insensitive(true)
                    .multi_line(true)
                    .crlf(true)
                    .build()
                    .map_err(err)?,
            )
        }
    } else {
        let mut pat = if is_regex {
            q.to_owned()
        } else {
            regex::escape(q)
        };
        if is_word {
            pat = format!(r"\b(?:{pat})\b");
        }
        SearchMode::Regex(
            regex::RegexBuilder::new(&pat)
                .case_insensitive(!sensitive)
                .multi_line(true)
                .crlf(true)
                .build()
                .map_err(err)?,
        )
    };

    let mut skipped = 0usize;
    let mut candidates: Vec<(PathBuf, String)> = Vec::new();
    for item in files_in(p) {
        if cancelled(a) {
            return Err("Cancelled".into());
        }
        let Ok(path) = item else {
            skipped += 1;
            continue;
        };
        let Some(name) = path.to_str() else { continue };
        if !filter_matches(name) {
            continue;
        }
        let name = name.to_owned();
        candidates.push((path, name));
    }

    let mut result = Vec::new();
    let mut limited = false;

    if candidates.len() <= 16 {
        for (path, name) in &candidates {
            if cancelled(a) {
                return Err("Cancelled".into());
            }
            let remaining = 1000 - result.len();
            match search_file_content(name, path, &mode, remaining) {
                Ok(hits) => {
                    result.extend(hits);
                    if result.len() >= 1000 {
                        limited = true;
                        break;
                    }
                }
                Err(true) => skipped += 1,
                Err(false) => {}
            }
        }
    } else {
        let threads = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4)
            .min(8)
            .min(candidates.len());
        let next_idx = AtomicUsize::new(0);
        let total_hits = AtomicUsize::new(0);
        let stop = AtomicBool::new(false);
        let was_cancelled = AtomicBool::new(false);
        let worker_results = std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(threads);
            for _ in 0..threads {
                handles.push(scope.spawn(|| {
                    let mut local_hits: Vec<(usize, Vec<Value>)> = Vec::new();
                    let mut local_skipped = 0usize;
                    loop {
                        if stop.load(Ordering::Relaxed) {
                            break;
                        }
                        let idx = next_idx.fetch_add(1, Ordering::Relaxed);
                        if idx >= candidates.len() {
                            break;
                        }
                        if idx & 15 == 0 && cancelled(a) {
                            was_cancelled.store(true, Ordering::Relaxed);
                            stop.store(true, Ordering::Relaxed);
                            break;
                        }
                        let (path, name) = &candidates[idx];
                        match search_file_content(name, path, &mode, 1000) {
                            Ok(hits) => {
                                if !hits.is_empty() {
                                    let prev = total_hits.fetch_add(hits.len(), Ordering::Relaxed);
                                    let count_now = prev + hits.len();
                                    local_hits.push((idx, hits));
                                    if count_now >= 1000 {
                                        stop.store(true, Ordering::Relaxed);
                                    }
                                }
                            }
                            Err(true) => local_skipped += 1,
                            Err(false) => {}
                        }
                    }
                    (local_hits, local_skipped)
                }));
            }
            handles
                .into_iter()
                .map(|h| h.join().unwrap_or_default())
                .collect::<Vec<_>>()
        });
        if was_cancelled.load(Ordering::Relaxed) {
            return Err("Cancelled".into());
        }
        let mut all_groups = Vec::new();
        for (groups, local_skipped) in worker_results {
            skipped += local_skipped;
            all_groups.extend(groups);
        }
        all_groups.sort_unstable_by_key(|(idx, _)| *idx);
        for (_, hits) in all_groups {
            for hit in hits {
                result.push(hit);
                if result.len() >= 1000 {
                    limited = true;
                    break;
                }
            }
            if limited {
                break;
            }
        }
    }

    if limited {
        Ok(Value::Array(vec![
            Value::Array(result),
            skipped.into(),
            true.into(),
        ]))
    } else {
        Ok(Value::Array(vec![
            Value::Array(result),
            skipped.into(),
            false.into(),
            0.into(),
        ]))
    }
}

const KEYWORDS: &[&[u8]] = &[
    b"abstract",
    b"and",
    b"as",
    b"async",
    b"await",
    b"break",
    b"by",
    b"case",
    b"catch",
    b"class",
    b"const",
    b"continue",
    b"def",
    b"default",
    b"delete",
    b"do",
    b"done",
    b"echo",
    b"elif",
    b"else",
    b"end",
    b"enum",
    b"except",
    b"export",
    b"extends",
    b"extern",
    b"false",
    b"fi",
    b"final",
    b"finally",
    b"fn",
    b"for",
    b"from",
    b"fun",
    b"function",
    b"group",
    b"if",
    b"impl",
    b"import",
    b"in",
    b"insert",
    b"interface",
    b"into",
    b"is",
    b"join",
    b"let",
    b"loop",
    b"match",
    b"mod",
    b"move",
    b"mut",
    b"new",
    b"none",
    b"not",
    b"null",
    b"or",
    b"order",
    b"package",
    b"pass",
    b"private",
    b"protected",
    b"pub",
    b"public",
    b"ref",
    b"return",
    b"select",
    b"self",
    b"set",
    b"static",
    b"str",
    b"struct",
    b"super",
    b"switch",
    b"then",
    b"throw",
    b"throws",
    b"trait",
    b"true",
    b"try",
    b"type",
    b"unsafe",
    b"update",
    b"use",
    b"val",
    b"var",
    b"void",
    b"where",
    b"while",
    b"with",
    b"yield",
];

#[inline]
fn is_ascii_word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

#[inline]
fn is_unicode_word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

#[inline]
fn prev_is_word(text: &str, i: usize) -> bool {
    if i == 0 {
        return false;
    }
    let b = text.as_bytes()[i - 1];
    if b.is_ascii() {
        is_ascii_word(b)
    } else {
        text[..i].chars().next_back().is_some_and(is_unicode_word)
    }
}

#[inline]
fn next_is_word(text: &str, i: usize) -> bool {
    let bytes = text.as_bytes();
    if i >= bytes.len() {
        return false;
    }
    let b = bytes[i];
    if b.is_ascii() {
        is_ascii_word(b)
    } else {
        text[i..].chars().next().is_some_and(is_unicode_word)
    }
}

#[inline]
fn is_num_tail(b: u8) -> bool {
    matches!(b, b'0'..=b'9' | b'.' | b'_' | b'a'..=b'f' | b'A'..=b'F' | b'x')
}

#[inline]
fn scan_quoted_string(bytes: &[u8], start: usize, quote: u8) -> Option<usize> {
    let mut j = start + 1;
    while j < bytes.len() {
        let c = bytes[j];
        if c == quote {
            return Some(j + 1);
        }
        if c == b'\n' {
            return None;
        }
        if c == b'\\' {
            j += 1;
            if j >= bytes.len() || bytes[j] == b'\n' {
                return None;
            }
            let b0 = bytes[j];
            j += if b0 < 0x80 {
                1
            } else if b0 < 0xE0 {
                2
            } else if b0 < 0xF0 {
                3
            } else {
                4
            };
            continue;
        }
        j += 1;
    }
    None
}

#[inline]
fn skip_ws(text: &str, mut p: usize) -> usize {
    let bytes = text.as_bytes();
    while p < bytes.len() {
        let b = bytes[p];
        if b < 0x80 {
            if b == b' ' || (9..=13).contains(&b) {
                p += 1;
            } else {
                break;
            }
        } else if let Some(ch) = text[p..].chars().next()
            && ch.is_whitespace()
        {
            p += ch.len_utf8();
        } else {
            break;
        }
    }
    p
}

fn token_spans(text: &str, mut emit: impl FnMut([usize; 3])) {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut i = 0usize;
    let mut last = 0usize;
    let mut off = 0usize;
    let mut count = 0usize;
    let mut no_key_until = 0usize;

    let mut push = |start: usize, end: usize, kind: usize| -> bool {
        off += utf16_len(&text[last..start]);
        let tok_len = utf16_len(&text[start..end]);
        emit([off, tok_len - usize::from(kind >= 5), kind]);
        off += tok_len;
        last = end;
        count += 1;
        count < 16_000
    };

    while i < len {
        let b = bytes[i];
        match b {
            // 1. Comments: //..., /*...*/, #..., -- ...
            b'/' => {
                if i + 1 < len && bytes[i + 1] == b'/' {
                    let end = memchr::memchr(b'\n', &bytes[i + 2..])
                        .map_or(len, |rel| i + 2 + rel);
                    if !push(i, end, 1) {
                        break;
                    }
                    i = end;
                    continue;
                }
                if i + 1 < len && bytes[i + 1] == b'*' {
                    if let Some(rel) = memchr::memmem::find(&bytes[i + 2..], b"*/") {
                        let end = i + 2 + rel + 2;
                        if !push(i, end, 1) {
                            break;
                        }
                        i = end;
                        continue;
                    }
                }
                i += 1;
            }
            b'#' => {
                let end =
                    memchr::memchr(b'\n', &bytes[i + 1..]).map_or(len, |rel| i + 1 + rel);
                if !push(i, end, 1) {
                    break;
                }
                i = end;
            }
            b'-' => {
                if bytes[i..].starts_with(b"-- ") {
                    let end = memchr::memchr(b'\n', &bytes[i + 3..])
                        .map_or(len, |rel| i + 3 + rel);
                    if !push(i, end, 1) {
                        break;
                    }
                    i = end;
                } else {
                    i += 1;
                }
            }
            // 2. Strings: "...", '...', `...`
            b'"' | b'\'' => {
                if let Some(end) = scan_quoted_string(bytes, i, b) {
                    if !push(i, end, 2) {
                        break;
                    }
                    i = end;
                } else {
                    i += 1;
                }
            }
            b'`' => {
                let rest = &bytes[i + 1..];
                let nl = memchr::memchr(b'\n', rest).unwrap_or(rest.len());
                if let Some(rel) = memchr::memchr(b'`', &rest[..nl]) {
                    let end = i + 1 + rel + 1;
                    if !push(i, end, 2) {
                        break;
                    }
                    i = end;
                } else {
                    i += 1;
                }
            }
            // 3. Numbers: \b\d[\d._a-fA-Fx]*\b
            b'0'..=b'9' => {
                if !prev_is_word(text, i) {
                    let mut end = i + 1;
                    while end < len && is_num_tail(bytes[end]) {
                        end += 1;
                    }
                    while end > i {
                        let prev_w = bytes[end - 1] != b'.';
                        let next_w = next_is_word(text, end);
                        if prev_w != next_w {
                            break;
                        }
                        end -= 1;
                    }
                    if end > i {
                        if !push(i, end, 3) {
                            break;
                        }
                        i = end;
                        continue;
                    }
                }
                i += 1;
            }
            // 4. Keywords, 5. Calls, 6. Keys/Assignments
            b'A'..=b'Z' | b'a'..=b'z' | b'_' | b'$' => {
                // Branch 4: case-insensitive keywords with \b...\b
                if b.is_ascii_alphabetic() && !prev_is_word(text, i) {
                    let mut kw_end = i + 1;
                    while kw_end < len && kw_end - i <= 9 && bytes[kw_end].is_ascii_alphabetic() {
                        kw_end += 1;
                    }
                    let kw_len = kw_end - i;
                    if (2..=9).contains(&kw_len) && !next_is_word(text, kw_end) {
                        let mut lower = [0u8; 9];
                        for (dst, &src) in lower[..kw_len].iter_mut().zip(&bytes[i..kw_end]) {
                            *dst = src.to_ascii_lowercase();
                        }
                        if KEYWORDS.binary_search(&&lower[..kw_len]).is_ok() {
                            if !push(i, kw_end, 4) {
                                break;
                            }
                            i = kw_end;
                            continue;
                        }
                    }
                }
                // Branch 5: [A-Za-z_$][\w$]*!?\s*\(
                {
                    let mut p = i + 1;
                    while p < len {
                        let c = bytes[p];
                        if c < 0x80 {
                            if is_ascii_word(c) || c == b'$' {
                                p += 1;
                            } else {
                                break;
                            }
                        } else if let Some(ch) = text[p..].chars().next()
                            && is_unicode_word(ch)
                        {
                            p += ch.len_utf8();
                        } else {
                            break;
                        }
                    }
                    if p < len && bytes[p] == b'!' {
                        p += 1;
                    }
                    let ws_end = skip_ws(text, p);
                    if ws_end < len && bytes[ws_end] == b'(' {
                        let end = ws_end + 1;
                        if !push(i, end, 5) {
                            break;
                        }
                        i = end;
                        continue;
                    }
                }
                // Branch 6: [[:alpha:]_][\w.-]*\s*[:=]
                if b != b'$' && i >= no_key_until {
                    let mut p = i + 1;
                    while p < len {
                        let c = bytes[p];
                        if c < 0x80 {
                            if is_ascii_word(c) || c == b'.' || c == b'-' {
                                p += 1;
                            } else {
                                break;
                            }
                        } else if let Some(ch) = text[p..].chars().next()
                            && is_unicode_word(ch)
                        {
                            p += ch.len_utf8();
                        } else {
                            break;
                        }
                    }
                    let ws_end = skip_ws(text, p);
                    if ws_end < len && (bytes[ws_end] == b':' || bytes[ws_end] == b'=') {
                        let end = ws_end + 1;
                        if !push(i, end, 6) {
                            break;
                        }
                        i = end;
                        continue;
                    }
                    no_key_until = ws_end;
                }
                if b == b'$' {
                    i += 1;
                } else {
                    // Skip the rest of the contiguous \w run (proven unable to match branches 1..=6).
                    i += 1;
                    while i < len {
                        let c = bytes[i];
                        if c < 0x80 {
                            if is_ascii_word(c) {
                                i += 1;
                            } else {
                                break;
                            }
                        } else if let Some(ch) = text[i..].chars().next()
                            && is_unicode_word(ch)
                        {
                            i += ch.len_utf8();
                        } else {
                            break;
                        }
                    }
                }
            }
            _ if b >= 0x80 => {
                if let Some(ch) = text[i..].chars().next() {
                    if ch.is_alphabetic() {
                        if i >= no_key_until {
                            let mut p = i + ch.len_utf8();
                            while p < len {
                                let c = bytes[p];
                                if c < 0x80 {
                                    if is_ascii_word(c) || c == b'.' || c == b'-' {
                                        p += 1;
                                    } else {
                                        break;
                                    }
                                } else if let Some(nc) = text[p..].chars().next()
                                    && is_unicode_word(nc)
                                {
                                    p += nc.len_utf8();
                                } else {
                                    break;
                                }
                            }
                            let ws_end = skip_ws(text, p);
                            if ws_end < len && (bytes[ws_end] == b':' || bytes[ws_end] == b'=') {
                                let end = ws_end + 1;
                                if !push(i, end, 6) {
                                    break;
                                }
                                i = end;
                                continue;
                            }
                            no_key_until = ws_end;
                        }
                        // Skip contiguous \w run
                        i += ch.len_utf8();
                        while i < len {
                            let c = bytes[i];
                            if c < 0x80 {
                                if is_ascii_word(c) {
                                    i += 1;
                                } else {
                                    break;
                                }
                            } else if let Some(nc) = text[i..].chars().next()
                                && is_unicode_word(nc)
                            {
                                i += nc.len_utf8();
                            } else {
                                break;
                            }
                        }
                    } else {
                        i += ch.len_utf8();
                    }
                } else {
                    i += 1;
                }
            }
            _ => {
                i += 1;
            }
        }
    }
}
fn tokens(text: &str) -> Value {
    let mut spans = vec![];
    token_spans(text, |span| spans.push(span));
    json!(spans)
}

#[inline]
fn to_cstring_raw(text: String) -> (*mut c_char, usize) {
    let cstr = match CString::new(text) {
        Ok(c) => c,
        Err(e) => {
            let mut bytes = e.into_vec();
            bytes.retain(|&b| b != 0);
            CString::new(bytes).unwrap_or_default()
        }
    };
    let len = cstr.as_bytes().len();
    (cstr.into_raw(), len)
}

/// Write UTF-16 start, length and palette index triples into caller-owned scratch space.
/// # Safety
/// Input and output must be valid disjoint buffers for their stated lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn editor_tokens(
    input: *const u8,
    len: usize,
    output: *mut u32,
    capacity: usize,
) -> usize {
    if input.is_null() || output.is_null() || len == 0 || capacity < 3 {
        return 0;
    }
    let bytes = unsafe { std::slice::from_raw_parts(input, len) };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return 0;
    };
    let out = unsafe { std::slice::from_raw_parts_mut(output, capacity) };
    let mut used = 0;
    token_spans(text, |span| {
        if used + 3 <= capacity {
            out[used..used + 3].copy_from_slice(&span.map(|n| n as u32));
            used += 3;
        }
    });
    used
}

/// Update or remove a cancellation ticket without JSON round-trip overhead.
/// # Safety
/// `key` must be valid for `len` bytes when `len > 0`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn editor_ticket(key: *const u8, len: usize, gen_id: i64) {
    if key.is_null() || len == 0 {
        return;
    }
    let bytes = unsafe { std::slice::from_raw_parts(key, len) };
    let Ok(k) = std::str::from_utf8(bytes) else {
        return;
    };
    let mut tickets = TICKETS.lock().unwrap_or_else(|e| e.into_inner());
    if gen_id < 0 {
        tickets.remove(k);
    } else if let Some(slot) = tickets.get_mut(k) {
        *slot = gen_id as u64;
    } else {
        tickets.insert(k.to_owned(), gen_id as u64);
    }
}

// Read at most one buffer ahead of the requested preview and retain only the excerpt.
fn preview(a: &Value) -> Result<Value, String> {
    use std::io::Read;
    let mut file = fs::File::open(s(a, "p")).map_err(err)?;
    if file.metadata().map_err(err)?.len() > 8_388_608 {
        return Ok(Value::Null);
    }
    let target = a["line"].as_u64().unwrap_or(0) as usize;
    let start = target.saturating_sub(7);
    let mut buf = [0u8; 32768];
    let mut out = Vec::new();
    let mut line = 0;
    loop {
        let n = file.read(&mut buf).map_err(err)?;
        if n == 0 {
            break;
        }
        if memchr::memchr(0, &buf[..n]).is_some() {
            return Ok(Value::Null);
        }
        let mut from = 0;
        for end in memchr::memchr_iter(b'\n', &buf[..n]) {
            if line >= start {
                out.extend_from_slice(&buf[from..=end]);
            }
            line += 1;
            from = end + 1;
            if line >= target + 15 || out.len() >= 48000 {
                break;
            }
        }
        if line >= target + 15 || out.len() >= 48000 {
            break;
        }
        if line >= start {
            out.extend_from_slice(&buf[from..n]);
        }
        if out.len() >= 48000 {
            break;
        }
    }
    out.truncate(48000);
    Ok(Value::Array(vec![start.into(), utf8_lossy(out).into()]))
}
pub fn dispatch(a: &Value) -> Result<Value, String> {
    let p = s(a, "p");
    let op = s(a, "op");
    match op {
        "ticket" => {
            let mut tickets = TICKETS.lock().unwrap_or_else(|e| e.into_inner());
            let key = s(a, "ticket");
            if let Some(gen_id) = a["gen"].as_u64() {
                if let Some(slot) = tickets.get_mut(key) {
                    *slot = gen_id;
                } else {
                    tickets.insert(key.into(), gen_id);
                }
            } else {
                tickets.remove(key);
            }
            Ok(json!(true))
        }
        "tokens" => Ok(tokens(s(a, "text"))),
        "preview" => preview(a),
        "classes" => classes::search(a),
        "commit" => commit::selected(a),
        "search" => search(a),
        "index" | "progress" | "page" | "drop" | "seek" => large::run(op, p, s(a, "id"), a),
        _ => git::run(a),
    }
}

fn call_bytes_inner(bytes: &[u8], sides: *mut *mut c_char) -> String {
    let resp = match serde_json::from_slice::<Value>(bytes) {
        Ok(a) => match dispatch(&a) {
            Ok(mut v) => {
                // Keep multi-MiB snapshots and page/preview text out of the JSON
                // encoder and Foundation parser when caller provides side slots.
                if !sides.is_null() {
                    match s(&a, "op") {
                        "diff" => {
                            for i in 0..2 {
                                if let Value::String(text) = &mut v[i + 2][0] {
                                    let (raw, _) = to_cstring_raw(std::mem::take(text));
                                    unsafe { sides.add(i).write(raw) };
                                }
                            }
                        }
                        "preview" => {
                            if let Value::Array(arr) = &mut v
                                && let Some(Value::String(text)) = arr.get_mut(1)
                            {
                                let (raw, _) = to_cstring_raw(std::mem::take(text));
                                unsafe { sides.write(raw) };
                            }
                        }
                        "page" => {
                            if let Value::Array(arr) = &mut v
                                && let Some(Value::String(text)) = arr.get_mut(2)
                            {
                                let (raw, _) = to_cstring_raw(std::mem::take(text));
                                unsafe { sides.write(raw) };
                            }
                        }
                        _ => {}
                    }
                }
                Value::Object(serde_json::Map::from_iter([("data".to_owned(), v)]))
            }
            Err(e) => json!({"error": e}),
        },
        Err(e) => json!({"error": e.to_string()}),
    };
    serde_json::to_string(&resp).unwrap_or_else(|_| r#"{"error":"Serialization failed"}"#.into())
}

/// Dispatch a JSON request given directly as `(ptr, len)` bytes, returning a
/// NUL-terminated JSON response and optionally writing its byte length to `out_len`.
/// # Safety
/// `ptr` must be valid for `len` bytes; `sides` (if non-null) must point to sufficient
/// caller-owned slots; `out_len` (if non-null) must be valid for writes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn editor_call_bytes(
    ptr: *const u8,
    len: usize,
    sides: *mut *mut c_char,
    out_len: *mut usize,
) -> *mut c_char {
    let json_str = if ptr.is_null() {
        r#"{"error":"Invalid request"}"#.to_owned()
    } else {
        let bytes = unsafe { std::slice::from_raw_parts(ptr, len) };
        call_bytes_inner(bytes, sides)
    };
    let (raw, raw_len) = to_cstring_raw(json_str);
    if !out_len.is_null() {
        unsafe { *out_len = raw_len };
    }
    raw
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn editor_call(ptr: *const c_char, sides: *mut *mut c_char) -> *mut c_char {
    if ptr.is_null() {
        return unsafe { editor_call_bytes(std::ptr::null(), 0, sides, std::ptr::null_mut()) };
    }
    let bytes = unsafe { CStr::from_ptr(ptr) }.to_bytes();
    unsafe { editor_call_bytes(bytes.as_ptr(), bytes.len(), sides, std::ptr::null_mut()) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn editor_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(unsafe { CString::from_raw(ptr) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lex(text: &str) -> Vec<[usize; 3]> {
        let mut out = Vec::new();
        token_spans(text, |s| out.push(s));
        out
    }

    #[test]
    fn keywords_table_is_sorted() {
        for pair in KEYWORDS.windows(2) {
            assert!(pair[0] < pair[1], "unsorted: {:?} >= {:?}", pair[0], pair[1]);
        }
        assert_eq!(KEYWORDS.len(), 90);
    }

    #[test]
    fn lexer_categories_and_utf16_offsets() {
        // Comments (kind 1)
        assert_eq!(lex("// hello\n/* a\nb */ # py\n-- sql"), vec![
            [0, 8, 1],
            [9, 9, 1],
            [19, 4, 1],
            [24, 6, 1],
        ]);
        // Strings (kind 2)
        assert_eq!(lex(r#""a\"b" 'c\'d' `e\f`"#), vec![
            [0, 6, 2],
            [7, 6, 2],
            [14, 5, 2],
        ]);
        // Numbers (kind 3)
        assert_eq!(lex("0 42 3.14 0xff 1_000 1.2. 123z"), vec![
            [0, 1, 3],
            [2, 2, 3],
            [5, 4, 3],
            [10, 4, 3],
            [15, 5, 3],
            [21, 3, 3],
        ]);
        // Keywords case-insensitive (kind 4)
        assert_eq!(lex("fn SELECT Async return"), vec![
            [0, 2, 4],
            [3, 6, 4],
            [10, 5, 4],
            [16, 6, 4],
        ]);
        // Calls (kind 5, excludes trailing '(')
        assert_eq!(lex("println!(\"hi\") foo_bar (1) $fn()"), vec![
            [0, 8, 5],
            [9, 4, 2],
            [15, 8, 5],
            [24, 1, 3],
            [27, 3, 5],
        ]);
        // Keys/assignments (kind 6, excludes trailing ':' or '=')
        assert_eq!(lex("foo-bar: 123 baz = true"), vec![
            [0, 7, 6],
            [9, 3, 3],
            [13, 4, 6],
            [19, 4, 4],
        ]);
        // Non-ASCII UTF-16 offsets (🦀 is 2 UTF-16 code units)
        assert_eq!(lex("🦀 fn café: \"🦀\" bar()"), vec![
            [3, 2, 4],
            [6, 4, 6],
            [12, 4, 2],
            [17, 3, 5],
        ]);
        // Precedence & tricky edge cases
        assert_eq!(lex("if (x) default: class_name() foo.bar() $x = 1"), vec![
            [0, 2, 4],   // if (keyword beats call)
            [7, 7, 4],   // default (keyword beats key)
            [16, 10, 5], // class_name(
            [33, 3, 5],  // bar( inside foo.bar()
            [40, 2, 6],  // x = after $
            [44, 1, 3],  // 1
        ]);
        // 16,000 token cap
        let many = "fn ".repeat(17_000);
        assert_eq!(lex(&many).len(), 16_000);
    }

    #[test]
    fn parallel_search_modes_and_limits() {
        let dir = std::env::temp_dir().join(format!("pe-{}-parsearch", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        // Create 25 files (>16 triggers parallel path) plus a binary file
        for i in 0..25 {
            let content = format!("alpha Needle {i:02}\r\nBETA café {i:02}\nfoo_needle bar\n");
            fs::write(dir.join(format!("f{i:02}.txt")), content).unwrap();
        }
        fs::write(dir.join("bin.dat"), b"Needle\0binary").unwrap();

        // Case-insensitive ASCII literal
        let res = dispatch(&json!({"op":"search","p":dir,"q":"needle"})).unwrap();
        assert_eq!(res[0].as_array().unwrap().len(), 50); // 2 lines per file * 25 files, binary skipped
        assert_eq!(res[2], false);

        // Case-sensitive literal
        let res = dispatch(&json!({"op":"search","p":dir,"q":"Needle","sensitive":true})).unwrap();
        assert_eq!(res[0].as_array().unwrap().len(), 25);

        // Word boundary search
        let res = dispatch(&json!({"op":"search","p":dir,"q":"needle","word":true})).unwrap();
        assert_eq!(res[0].as_array().unwrap().len(), 25);

        // Regex with CRLF line end anchor
        let res = dispatch(&json!({"op":"search","p":dir,"q":"^alpha.*00$","regex":true})).unwrap();
        assert_eq!(res[0].as_array().unwrap().len(), 1);
        assert_eq!(res[0][0][1], 1);

        // Non-ASCII case-insensitive search
        let res = dispatch(&json!({"op":"search","p":dir,"q":"CAFÉ"})).unwrap();
        assert_eq!(res[0].as_array().unwrap().len(), 25);

        // 1,000 result limit
        for i in 0..20 {
            fs::write(dir.join(format!("big{i:02}.txt")), "hit\n".repeat(80)).unwrap();
        }
        let capped = dispatch(&json!({"op":"search","p":dir,"q":"hit"})).unwrap();
        assert_eq!(capped[0].as_array().unwrap().len(), 1000);
        assert_eq!(capped[2], true);

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn ffi_fast_paths_and_side_slots() {
        unsafe {
            let key = b"test-ticket";
            editor_ticket(key.as_ptr(), key.len(), 7);
            assert!(!cancelled(&json!({"ticket": "test-ticket", "gen": 7})));
            assert!(cancelled(&json!({"ticket": "test-ticket", "gen": 6})));
            editor_ticket(key.as_ptr(), key.len(), -1);
            assert!(cancelled(&json!({"ticket": "test-ticket", "gen": 7})));

            // Preview and page side slots via editor_call_bytes
            let path = std::env::temp_dir().join(format!("pe-{}-ffi-preview", std::process::id()));
            fs::write(&path, "hello\nworld\n").unwrap();
            let req = serde_json::to_vec(&json!({"op": "preview", "p": path, "line": 0})).unwrap();
            let mut sides = [std::ptr::null_mut::<c_char>(); 2];
            let mut out_len = 0usize;
            let raw = editor_call_bytes(req.as_ptr(), req.len(), sides.as_mut_ptr(), &mut out_len);
            let resp_bytes = CStr::from_ptr(raw).to_bytes();
            assert_eq!(resp_bytes.len(), out_len);
            let parsed: Value = serde_json::from_slice(resp_bytes).unwrap();
            assert_eq!(parsed["data"], json!([0, ""]));
            assert!(!sides[0].is_null());
            assert_eq!(CStr::from_ptr(sides[0]).to_str().unwrap(), "hello\nworld\n");
            editor_free(sides[0]);
            editor_free(raw);

            // Page side slot
            dispatch(&json!({"op":"index","p":path,"id":"ffi-page"})).unwrap();
            while dispatch(&json!({"op":"progress","p":path,"id":"ffi-page"})).unwrap()[2] == true {
                std::thread::yield_now();
            }
            let req = serde_json::to_vec(&json!({"op":"page","p":path,"id":"ffi-page","line":0})).unwrap();
            let mut sides = [std::ptr::null_mut::<c_char>(); 2];
            let mut out_len = 0usize;
            let raw = editor_call_bytes(req.as_ptr(), req.len(), sides.as_mut_ptr(), &mut out_len);
            let resp_bytes = CStr::from_ptr(raw).to_bytes();
            assert_eq!(resp_bytes.len(), out_len);
            let parsed: Value = serde_json::from_slice(resp_bytes).unwrap();
            assert_eq!(parsed["data"][2], "");
            assert!(!sides[0].is_null());
            assert_eq!(CStr::from_ptr(sides[0]).to_str().unwrap(), "hello\nworld\n");
            editor_free(sides[0]);
            editor_free(raw);
            dispatch(&json!({"op":"drop","id":"ffi-page"})).unwrap();
            fs::remove_file(path).unwrap();

            // Invalid JSON does not panic
            let bad = b"{not json";
            let raw = editor_call_bytes(bad.as_ptr(), bad.len(), std::ptr::null_mut(), std::ptr::null_mut());
            let parsed: Value = serde_json::from_slice(CStr::from_ptr(raw).to_bytes()).unwrap();
            assert!(parsed["error"].is_string());
            editor_free(raw);
        }
    }
}
