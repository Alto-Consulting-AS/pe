use super::{cancelled, files_in, s, utf16_len};
use serde_json::Value;
use std::{
    collections::{BTreeSet, HashMap},
    fs,
    path::{Path, PathBuf},
    sync::{
        Arc, LazyLock, RwLock,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::SystemTime,
};

const DECL_KINDS: [&str; 15] = [
    "enum class",
    "record class",
    "record struct",
    "class",
    "struct",
    "enum",
    "interface",
    "trait",
    "record",
    "object",
    "protocol",
    "actor",
    "typealias",
    "type",
    "union",
];

#[derive(Debug)]
struct Decl {
    name: Box<str>,
    line: u32,
    col: u32,
    utf16_len: u16,
    kind: u8,
}

impl Decl {
    #[inline]
    fn kind_str(&self) -> &'static str {
        DECL_KINDS[self.kind as usize]
    }
}

struct Cached {
    modified: SystemTime,
    size: u64,
    types: Arc<[Decl]>,
}

#[derive(Default)]
struct CacheState {
    entries: HashMap<String, Cached>,
    total_decls: usize,
}

static CACHE: LazyLock<RwLock<CacheState>> = LazyLock::new(Default::default);

#[inline]
fn is_ascii_word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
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
        text[..i]
            .chars()
            .next_back()
            .is_some_and(|c| c.is_alphanumeric() || c == '_')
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
        text[i..]
            .chars()
            .next()
            .is_some_and(|c| c.is_alphanumeric() || c == '_')
    }
}

#[inline]
fn skip_quoted(bytes: &[u8], start: usize, quote: u8) -> Option<usize> {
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
            // Skip full UTF-8 char if non-ASCII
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
fn match_decl_keyword(text: &str, i: usize) -> Option<(u8, usize)> {
    let bytes = text.as_bytes();
    let mut end = i;
    while end < bytes.len() && bytes[end].is_ascii_lowercase() {
        end += 1;
    }
    if end == i || next_is_word(text, end) {
        return None;
    }
    let kw = &bytes[i..end];
    match kw {
        b"enum" => {
            let mut p = end;
            while p < bytes.len() && (bytes[p] == b' ' || bytes[p] == b'\t') {
                p += 1;
            }
            if p > end && bytes[p..].starts_with(b"class") && !next_is_word(text, p + 5) {
                Some((0, p + 5))
            } else {
                Some((5, end))
            }
        }
        b"record" => {
            let mut p = end;
            while p < bytes.len() && (bytes[p] == b' ' || bytes[p] == b'\t') {
                p += 1;
            }
            if p > end && bytes[p..].starts_with(b"class") && !next_is_word(text, p + 5) {
                Some((1, p + 5))
            } else if p > end && bytes[p..].starts_with(b"struct") && !next_is_word(text, p + 6) {
                Some((2, p + 6))
            } else {
                Some((8, end))
            }
        }
        b"class" => Some((3, end)),
        b"struct" => Some((4, end)),
        b"interface" => Some((6, end)),
        b"trait" => Some((7, end)),
        b"object" => Some((9, end)),
        b"protocol" => Some((10, end)),
        b"actor" => Some((11, end)),
        b"typealias" => Some((12, end)),
        b"type" => Some((13, end)),
        b"union" => Some((14, end)),
        _ => None,
    }
}

fn scan_declarations(text: &str, ext: &str) -> Vec<Decl> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut found = Vec::new();
    let mut i = 0;
    let mut last_pos = 0;
    let mut line = 1usize;
    let mut prev_col = 0usize;

    while i < len {
        let b = bytes[i];
        match b {
            b'/' => {
                if i + 1 < len && bytes[i + 1] == b'/' {
                    i = match memchr::memchr(b'\n', &bytes[i + 2..]) {
                        Some(rel) => i + 2 + rel,
                        None => len,
                    };
                    continue;
                }
                if i + 1 < len && bytes[i + 1] == b'*' {
                    if let Some(rel) = memchr::memmem::find(&bytes[i + 2..], b"*/") {
                        i = i + 2 + rel + 2;
                        continue;
                    }
                }
                i += 1;
            }
            b'#' => {
                if i + 1 < len && bytes[i + 1] == b'[' {
                    let rest = &bytes[i + 2..];
                    let nl = memchr::memchr(b'\n', rest).unwrap_or(rest.len());
                    if let Some(rb) = memchr::memchr(b']', &rest[..nl]) {
                        i = i + 2 + rb + 1;
                        continue;
                    }
                }
                i = match memchr::memchr(b'\n', &bytes[i + 1..]) {
                    Some(rel) => i + 1 + rel,
                    None => len,
                };
            }
            b'"' => {
                if bytes[i..].starts_with(b"\"\"\"") {
                    if let Some(rel) = memchr::memmem::find(&bytes[i + 3..], b"\"\"\"") {
                        i = i + 3 + rel + 3;
                        continue;
                    }
                }
                if let Some(next) = skip_quoted(bytes, i, b'"') {
                    i = next;
                } else {
                    i += 1;
                }
            }
            b'\'' => {
                if bytes[i..].starts_with(b"'''") {
                    if let Some(rel) = memchr::memmem::find(&bytes[i + 3..], b"'''") {
                        i = i + 3 + rel + 3;
                        continue;
                    }
                }
                if let Some(next) = skip_quoted(bytes, i, b'\'') {
                    i = next;
                } else {
                    i += 1;
                }
            }
            b'`' => {
                if let Some(rel) = memchr::memchr(b'`', &bytes[i + 1..]) {
                    i = i + 1 + rel + 1;
                } else {
                    i += 1;
                }
            }
            b'a' | b'c' | b'e' | b'i' | b'o' | b'p' | b'r' | b's' | b't' | b'u' => {
                if !prev_is_word(text, i)
                    && let Some((kind, kw_end)) = match_decl_keyword(text, i)
                {
                    let mut ws = kw_end;
                    while ws < len && matches!(bytes[ws], b' ' | b'\t' | b'\r' | b'\n') {
                        ws += 1;
                    }
                    if ws > kw_end && ws < len {
                        let first = text[ws..].chars().next();
                        if let Some(c0) = first
                            && (c0.is_alphabetic() || c0 == '_' || c0 == '$')
                        {
                            let id_start = ws;
                            let mut id_end = ws + c0.len_utf8();
                            while id_end < len {
                                let nb = bytes[id_end];
                                if nb.is_ascii() {
                                    if nb.is_ascii_alphanumeric() || nb == b'_' || nb == b'$' {
                                        id_end += 1;
                                    } else {
                                        break;
                                    }
                                } else if let Some(ch) = text[id_end..].chars().next()
                                    && (ch.is_alphanumeric() || ch == '_' || ch == '$')
                                {
                                    id_end += ch.len_utf8();
                                } else {
                                    break;
                                }
                            }
                            let ident = &text[id_start..id_end];
                            let excluded = ident.len() > 256
                                || matches!(
                                    ident,
                                    "class"
                                        | "struct"
                                        | "interface"
                                        | "func"
                                        | "fun"
                                        | "var"
                                        | "let"
                                        | "def"
                                        | "extends"
                                        | "implements"
                                        | "where"
                                        | "in"
                                        | "is"
                                        | "of"
                                        | "from"
                                        | "as"
                                        | "to"
                                        | "for"
                                        | "return"
                                        | "const"
                                )
                                || (kind == 13
                                    && !matches!(
                                        ext,
                                        "ts" | "tsx" | "go" | "rs" | "js" | "jsx" | "py" | "scala"
                                    ));
                            if !excluded {
                                let before = &text[last_pos..id_start];
                                line += memchr::memchr_iter(b'\n', before.as_bytes()).count();
                                let col = if let Some((_, tail)) = before.rsplit_once('\n') {
                                    utf16_len(tail)
                                } else {
                                    prev_col + utf16_len(before)
                                };
                                let id_utf16 = utf16_len(ident);
                                prev_col = col + id_utf16;
                                last_pos = id_end;
                                found.push(Decl {
                                    name: ident.into(),
                                    line: line as u32,
                                    col: col as u32,
                                    utf16_len: id_utf16 as u16,
                                    kind,
                                });
                                i = id_end;
                                continue;
                            }
                        }
                    }
                    i = kw_end;
                    continue;
                }
                // Skip rest of this ASCII word
                i += 1;
                while i < len && is_ascii_word(bytes[i]) {
                    i += 1;
                }
            }
            _ => {
                if b < 0x80 {
                    i += 1;
                } else {
                    i += text[i..].chars().next().map_or(1, char::len_utf8);
                }
            }
        }
    }
    found
}

fn cache_insert(entries: Vec<(String, Cached)>) {
    if entries.is_empty() {
        return;
    }
    let mut cache = CACHE.write().unwrap_or_else(|e| e.into_inner());
    for (name, entry) in entries {
        let n = entry.types.len();
        if n > 100_000 {
            continue;
        }
        if let Some(old) = cache.entries.remove(&name) {
            cache.total_decls = cache.total_decls.saturating_sub(old.types.len());
        }
        if cache.entries.len() >= 4096 || cache.total_decls + n > 65_536 {
            cache.entries.clear();
            cache.total_decls = 0;
        }
        cache.total_decls += n;
        cache.entries.insert(name, entry);
    }
}

fn load_declarations(
    path: &Path,
    name: &str,
    ext: &str,
    pending_cache: &mut Vec<(String, Cached)>,
) -> Option<Arc<[Decl]>> {
    let meta = path.metadata().ok()?;
    let size = meta.len();
    if size > 8_388_608 {
        return None;
    }
    let modified = meta.modified().ok()?;
    {
        let cache = CACHE.read().unwrap_or_else(|e| e.into_inner());
        if let Some(c) = cache.entries.get(name)
            && c.modified == modified
            && c.size == size
        {
            return Some(c.types.clone());
        }
    }
    let bytes = fs::read(path).ok()?;
    if memchr::memchr(0, &bytes).is_some() {
        return None;
    }
    let text = String::from_utf8(bytes).ok()?;
    let types: Arc<[Decl]> = scan_declarations(&text, ext).into();
    pending_cache.push((
        name.to_owned(),
        Cached {
            modified,
            size,
            types: types.clone(),
        },
    ));
    Some(types)
}

type Hit = (u8, String, String, usize, usize, String, &'static str, usize);

#[inline]
fn ascii_rank(haystack: &[u8], needle: &[u8]) -> Option<u8> {
    if haystack.len() == needle.len() && haystack.eq_ignore_ascii_case(needle) {
        return Some(0);
    }
    if haystack.len() >= needle.len() && haystack[..needle.len()].eq_ignore_ascii_case(needle) {
        return Some(1);
    }
    if needle.is_empty() {
        return Some(1);
    }
    if haystack.len() >= needle.len() {
        let first = needle[0];
        let limit = haystack.len() - needle.len();
        for start in 0..=limit {
            if haystack[start].to_ascii_lowercase() == first
                && haystack[start..start + needle.len()].eq_ignore_ascii_case(needle)
            {
                return Some(2);
            }
        }
    }
    let mut hi = 0;
    for &nb in needle {
        let mut matched = false;
        while hi < haystack.len() {
            let hb = haystack[hi].to_ascii_lowercase();
            hi += 1;
            if hb == nb {
                matched = true;
                break;
            }
        }
        if !matched {
            return None;
        }
    }
    Some(3)
}

fn match_decls(
    types: &[Decl],
    name: &str,
    query: &str,
    best: &mut BTreeSet<Hit>,
    limited: &mut bool,
) {
    let query_ascii = query.is_ascii();
    let qbytes = query.as_bytes();
    for ty in types {
        let rank: u8;
        let lower: String;
        if query_ascii && ty.name.is_ascii() {
            let Some(r) = ascii_rank(ty.name.as_bytes(), qbytes) else {
                continue;
            };
            rank = r;
            if best.len() >= 400
                && let Some(worst) = best.last()
                && rank > worst.0
            {
                *limited = true;
                continue;
            }
            lower = ty.name.to_ascii_lowercase();
        } else {
            lower = ty.name.to_lowercase();
            rank = if lower == query {
                0
            } else if lower.starts_with(query) {
                1
            } else if lower.contains(query) {
                2
            } else {
                let mut chars = lower.chars();
                if !query.chars().all(|c| chars.any(|x| x == c)) {
                    continue;
                }
                3
            };
        }
        let line = ty.line as usize;
        let col = ty.col as usize;
        if best.len() >= 400
            && let Some(worst) = best.last()
            && (rank, lower.as_str(), name, line, col)
                >= (worst.0, worst.1.as_str(), worst.2.as_str(), worst.3, worst.4)
        {
            *limited = true;
            continue;
        }
        best.insert((
            rank,
            lower,
            name.to_owned(),
            line,
            col,
            ty.name.to_string(),
            ty.kind_str(),
            ty.utf16_len as usize,
        ));
        if best.len() > 400 {
            best.pop_last();
            *limited = true;
        }
    }
}

#[inline]
fn is_supported_ext(ext: &str) -> bool {
    matches!(
        ext,
        "rs" | "java"
            | "kt"
            | "kts"
            | "groovy"
            | "scala"
            | "swift"
            | "py"
            | "pyi"
            | "rb"
            | "ts"
            | "tsx"
            | "js"
            | "jsx"
            | "mjs"
            | "cjs"
            | "vue"
            | "svelte"
            | "go"
            | "cs"
            | "cpp"
            | "cc"
            | "hpp"
            | "h"
            | "c"
            | "m"
            | "mm"
            | "php"
            | "dart"
    )
}

pub(super) fn search(a: &Value) -> Result<Value, String> {
    let root = s(a, "p");
    let query = s(a, "q").trim().to_lowercase();
    let mut skipped = 0usize;
    let mut candidates: Vec<(PathBuf, String, &'static str)> = Vec::new();
    for entry in files_in(root) {
        if cancelled(a) {
            return Err("Cancelled".into());
        }
        let Ok(path) = entry else {
            skipped += 1;
            continue;
        };
        let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
            continue;
        };
        if !is_supported_ext(ext) {
            continue;
        }
        let Some(name) = path.to_str().map(str::to_owned) else {
            continue;
        };
        let static_ext: &'static str = match ext {
            "ts" => "ts",
            "tsx" => "tsx",
            "go" => "go",
            "rs" => "rs",
            "js" => "js",
            "jsx" => "jsx",
            "py" => "py",
            "scala" => "scala",
            _ => "",
        };
        candidates.push((path, name, static_ext));
    }

    let mut best = BTreeSet::new();
    let mut limited = false;

    if candidates.len() <= 16 {
        let mut pending = Vec::new();
        for (path, name, ext) in &candidates {
            if cancelled(a) {
                return Err("Cancelled".into());
            }
            let Some(types) = load_declarations(path, name, ext, &mut pending) else {
                skipped += 1;
                continue;
            };
            match_decls(&types, name, &query, &mut best, &mut limited);
        }
        cache_insert(pending);
    } else {
        let threads = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4)
            .min(8)
            .min(candidates.len());
        let next_idx = AtomicUsize::new(0);
        let was_cancelled = AtomicBool::new(false);
        let worker_results = std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(threads);
            for _ in 0..threads {
                handles.push(scope.spawn(|| {
                    let mut local_best = BTreeSet::new();
                    let mut local_skipped = 0usize;
                    let mut local_limited = false;
                    let mut pending = Vec::new();
                    loop {
                        if was_cancelled.load(Ordering::Relaxed) {
                            break;
                        }
                        let idx = next_idx.fetch_add(1, Ordering::Relaxed);
                        if idx >= candidates.len() {
                            break;
                        }
                        if idx & 15 == 0 && cancelled(a) {
                            was_cancelled.store(true, Ordering::Relaxed);
                            break;
                        }
                        let (path, name, ext) = &candidates[idx];
                        let Some(types) = load_declarations(path, name, ext, &mut pending) else {
                            local_skipped += 1;
                            continue;
                        };
                        match_decls(&types, name, &query, &mut local_best, &mut local_limited);
                    }
                    (local_best, local_skipped, local_limited, pending)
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
        for (local_best, local_skipped, local_limited, pending) in worker_results {
            skipped += local_skipped;
            limited |= local_limited;
            cache_insert(pending);
            for item in local_best {
                best.insert(item);
                if best.len() > 400 {
                    best.pop_last();
                    limited = true;
                }
            }
        }
    }

    let rows: Vec<_> = best
        .into_iter()
        .map(|(_, _, path, line, col, id, kind, length)| {
            Value::Array(vec![
                path.into(),
                line.into(),
                id.into(),
                kind.into(),
                col.into(),
                length.into(),
            ])
        })
        .collect();
    Ok(Value::Array(vec![
        Value::Array(rows),
        skipped.into(),
        limited.into(),
    ]))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn scanner_skips_comments_strings_and_parses_compound_kinds() {
        let src = r#"
// struct Commented
/* enum BlockCommented */
#[derive(Debug)] pub struct Settings;
# class HashCommented
let s1 = "class DoubleQuoted";
let s2 = 'class SingleQuoted';
let s3 = """
class TripleDouble
""";
let s4 = '''
class TripleSingle
''';
let s5 = `
class BacktickMulti
`;
enum class Color {}
record class UserRec {}
record struct PointRec {}
type AliasOk = i32;
"#;
        let decls = scan_declarations(src, "rs");
        let pairs: Vec<(&str, &str)> = decls.iter().map(|d| (d.kind_str(), &*d.name)).collect();
        assert_eq!(
            pairs,
            vec![
                ("struct", "Settings"),
                ("enum class", "Color"),
                ("record class", "UserRec"),
                ("record struct", "PointRec"),
                ("type", "AliasOk"),
            ]
        );
        // `type` should be excluded for non-type extensions like `.java`
        let java_decls = scan_declarations("type NotJava = int;\nclass RealJava {}", "java");
        assert_eq!(java_decls.len(), 1);
        assert_eq!(&*java_decls[0].name, "RealJava");
    }

    #[test]
    fn parallel_scan_and_large_file_caching() {
        let dir = std::env::temp_dir().join(format!("pe-{}-parclasses", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        for i in 0..20 {
            fs::write(dir.join(format!("m{i:02}.rs")), format!("struct Item{i:02};\n")).unwrap();
        }
        // Large file with >32 decls (must still be cached!)
        let mut big = String::new();
        for i in 0..45 {
            big.push_str(&format!("struct BigDecl{i:02};\n"));
        }
        let big_path = dir.join("big.rs");
        fs::write(&big_path, &big).unwrap();

        let res = search(&json!({"op":"classes","p":dir,"q":""})).unwrap();
        assert_eq!(res[0].as_array().unwrap().len(), 65);
        // Verify big.rs is present in CACHE
        {
            let cache = CACHE.read().unwrap_or_else(|e| e.into_inner());
            let entry = cache.entries.get(big_path.to_str().unwrap());
            assert!(entry.is_some(), "file with >32 decls should be cached");
            assert_eq!(entry.unwrap().types.len(), 45);
        }

        let hit = search(&json!({"op":"classes","p":dir,"q":"bigdecl44"})).unwrap();
        assert_eq!(hit[0][0][2], "BigDecl44");
        fs::remove_dir_all(dir).unwrap();
    }
}
