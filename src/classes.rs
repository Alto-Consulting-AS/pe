use super::{cancelled, files_in, s};
use regex::Regex;
use serde_json::Value;
use std::{
    collections::{BTreeSet, HashMap},
    fs,
    path::Path,
    sync::{Arc, LazyLock, Mutex},
    time::SystemTime,
};

// Skip comments and quoted literals before looking for declarations. Keep
// identifiers separate from file names, including nested and secondary types.
static DECL: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r####"(?x)
    //[^\n]* | /\*(?s:.*?)\*/ | \#\[[^\]\n]*\] | \#[^\n]* |
    """(?s:.*?)""" | '''(?s:.*?)''' |
    "(?:\\.|[^"\\\n])*" | '(?:\\.|[^'\\\n])*' | `[^`]*` |
    \b(enum[ \x20\t]+class|record[\x20\t]+(?:class|struct)|class|struct|enum|interface|trait|record|object|protocol|actor|typealias|type|union)
    [\t\r\n\x20]+ ([\p{L}_$][\w$]*)
"####).unwrap()
});

#[derive(Debug)]
struct Decl {
    name: String,
    kind: String,
    line: usize,
    col: usize,
}
struct Cached {
    modified: SystemTime,
    size: u64,
    types: Arc<Vec<Decl>>,
}
static CACHE: LazyLock<Mutex<HashMap<String, Cached>>> = LazyLock::new(Default::default);

fn declarations(path: &Path, name: &str) -> Option<Arc<Vec<Decl>>> {
    let meta = path.metadata().ok()?;
    let size = meta.len();
    if size > 8_388_608 {
        return None;
    }
    let modified = meta.modified().ok()?;
    if let Some(c) = CACHE.lock().unwrap().get(name)
        && c.modified == modified
        && c.size == size
    {
        return Some(c.types.clone());
    }
    let text = fs::read_to_string(path).ok()?;
    let mut found = vec![];
    let mut start = 0;
    let mut line = 1;
    let mut previous_col = 0;
    for caps in DECL.captures_iter(&text) {
        let Some(id) = caps.get(2) else { continue };
        let kind = &caps[1];
        let ident = id.as_str();
        if ident.len() > 256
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
        {
            continue;
        }
        if kind == "type"
            && !matches!(
                path.extension()?.to_str()?,
                "ts" | "tsx" | "go" | "rs" | "js" | "jsx" | "py" | "scala"
            )
        {
            continue;
        }
        let before = &text[start..id.start()];
        line += memchr::memchr_iter(b'\n', before.as_bytes()).count();
        let col = if let Some((_, tail)) = before.rsplit_once('\n') {
            tail.encode_utf16().count()
        } else {
            previous_col + before.encode_utf16().count()
        };
        previous_col = col + ident.encode_utf16().count();
        start = id.end();
        found.push(Decl {
            name: ident.into(),
            kind: kind.into(),
            line,
            col,
        });
    }
    let types = Arc::new(found);
    let mut cache = CACHE.lock().unwrap();
    if cache.len() < 8192 && types.len() <= 32 {
        cache.insert(
            name.into(),
            Cached {
                modified,
                size,
                types: types.clone(),
            },
        );
    }
    Some(types)
}

pub(super) fn search(a: &Value) -> Result<Value, String> {
    let root = s(a, "p");
    let query = s(a, "q").trim().to_lowercase();
    let mut best = BTreeSet::new();
    let mut skipped = 0;
    let mut limited = false;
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
        if !matches!(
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
        ) {
            continue;
        }
        let Some(name) = path.to_str() else { continue };
        let Some(types) = declarations(&path, name) else {
            skipped += 1;
            continue;
        };
        for ty in types.iter() {
            let lower = ty.name.to_lowercase();
            let rank = if lower == query {
                0
            } else if lower.starts_with(&query) {
                1
            } else if lower.contains(&query) {
                2
            } else {
                let mut chars = lower.chars();
                if !query.chars().all(|c| chars.any(|x| x == c)) {
                    continue;
                }
                3
            };
            best.insert((
                rank,
                lower,
                name.to_owned(),
                ty.line,
                ty.col,
                ty.name.clone(),
                ty.kind.clone(),
            ));
            if best.len() > 400 {
                best.pop_last();
                limited = true;
            }
        }
    }
    let rows: Vec<_> = best
        .into_iter()
        .map(|(_, _, path, line, col, id, kind)| {
            let length = id.encode_utf16().count();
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
