use regex::Regex;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    fs,
    sync::{LazyLock, Mutex},
};
mod classes;
mod commit;
mod git;
mod large;
fn err(e: impl ToString) -> String {
    e.to_string()
}
fn utf8_lossy(bytes: Vec<u8>) -> String {
    String::from_utf8(bytes).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned())
}
fn s<'a>(v: &'a Value, k: &str) -> &'a str {
    v[k].as_str().unwrap_or_default()
}
static TICKETS: LazyLock<Mutex<HashMap<String, u64>>> = LazyLock::new(Default::default);
fn cancelled(a: &Value) -> bool {
    let key = s(a, "ticket");
    !key.is_empty() && TICKETS.lock().unwrap().get(key).copied() != a["gen"].as_u64()
}
// Load only rules inside the selected scope. In particular, avoid probing
// parent directories outside the folder granted by Finder.
fn files_in(root: &str) -> impl Iterator<Item = std::io::Result<std::path::PathBuf>> {
    use ignore::gitignore::Gitignore;
    use std::path::Path;
    fn rules(p: &Path) -> Option<Gitignore> {
        let f = p.join(".gitignore");
        if f.symlink_metadata()
            .is_ok_and(|m| m.is_file() && m.len() < 8388608)
        {
            Some(Gitignore::new(f).0)
        } else {
            None
        }
    }
    let mut stack = vec![(fs::read_dir(root), rules(Path::new(root)))];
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
                .find_map(|g| {
                    let m = g.matched(&path, kind.is_dir());
                    if m.is_none() {
                        None
                    } else {
                        Some(m.is_ignore())
                    }
                })
                .unwrap_or(false);
            if ignored {
                continue;
            }
            if kind.is_dir() {
                stack.push((fs::read_dir(&path), rules(&path)))
            } else if kind.is_file() {
                return Some(Ok(path));
            }
        }
    })
}
fn search(a: &Value) -> Result<Value, String> {
    let p = s(a, "p");
    let q = s(a, "q");
    let names = a["names"] == true;
    let name_query = if names {
        q.to_lowercase()
    } else {
        String::new()
    };
    let re = if names {
        None
    } else {
        let mut pat = if a["regex"] == true {
            q.into()
        } else {
            regex::escape(q)
        };
        if a["word"] == true {
            pat = format!(r"\b(?:{pat})\b")
        }
        Some(
            regex::RegexBuilder::new(&pat)
                .case_insensitive(a["sensitive"] != true)
                .build()
                .map_err(err)?,
        )
    };
    let filter = s(a, "filter");
    let mut result = vec![];
    let mut count = 0;
    let mut skipped = 0;
    let replacing = a["files"].is_object();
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

        let Some(re) = &re else {
            let rel = path.strip_prefix(p).unwrap_or(path).to_string_lossy();
            let mut chars = rel.chars().flat_map(char::to_lowercase);
            if name_query.chars().all(|c| chars.any(|x| x == c)) {
                result.push(json!([name, 1, rel, 0]))
            }
            if result.len() >= 400 {
                break;
            }
            continue;
        };
        if !filter.is_empty()
            && !filter
                .split(',')
                .any(|f| name.ends_with(f.trim().trim_start_matches('*')))
        {
            continue;
        }
        if replacing && a["files"].get(name).is_none() {
            continue;
        }
        if path.metadata().map_or(true, |m| m.len() > 8388608) {
            skipped += 1;
            continue;
        }
        let Ok(text) = fs::read_to_string(path) else {
            skipped += 1;
            continue;
        };
        if text.contains('\0') {
            continue;
        }
        use std::hash::{DefaultHasher, Hash, Hasher};
        let stamp = std::cell::LazyCell::new(|| {
            let mut h = DefaultHasher::new();
            text.hash(&mut h);
            h.finish().to_string()
        });
        if replacing && a["files"][name] != *stamp {
            skipped += 1;
            continue;
        }
        let mut changed = String::new();
        for (i, line) in text.split_inclusive('\n').enumerate() {
            let body = line.trim_end_matches(['\n', '\r']);
            if let Some(m) = re.find(body) {
                if replacing {
                    let r = s(a, "replacement");
                    let new = if a["regex"] == true {
                        re.replace_all(body, r)
                    } else {
                        re.replace_all(body, regex::NoExpand(r))
                    };
                    changed.push_str(&new);
                    changed.push_str(&line[body.len()..]);
                    count += 1;
                } else {
                    let mut begin = m.start().saturating_sub(60);
                    while !body.is_char_boundary(begin) {
                        begin -= 1
                    }
                    result.push(json!([
                        name,
                        i + 1,
                        body[begin..].chars().take(240).collect::<String>(),
                        *stamp,
                        body[..m.start()].encode_utf16().count(),
                        m.as_str().encode_utf16().count()
                    ]));
                    if result.len() >= 1000 {
                        return Ok(Value::Array(vec![
                            Value::Array(result),
                            skipped.into(),
                            true.into(),
                        ]));
                    }
                }
            } else if replacing {
                changed.push_str(line)
            }
        }
        if replacing && changed != text {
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
    Ok(Value::Array(vec![
        Value::Array(result),
        skipped.into(),
        false.into(),
        count.into(),
    ]))
}
static TOKENS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r###"(?m)(//[^\n]*|/\*(?s:.*?)\*/|\#[^\n]*|-- [^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`\n]*`)|\b(\d[\d._a-fA-Fx]*)\b|\b((?i:as|async|await|abstract|break|case|catch|class|const|continue|def|default|delete|do|else|elif|enum|except|export|extends|extern|false|final|finally|fn|for|from|fun|function|if|impl|import|in|interface|is|let|loop|match|mod|move|mut|new|none|null|package|pass|private|protected|pub|public|ref|return|self|static|str|struct|super|switch|throw|throws|trait|true|try|type|use|unsafe|val|var|void|where|while|with|yield|select|insert|into|update|set|join|order|by|group|and|or|not|then|fi|done|echo|end))\b|([A-Za-z_$][\w$]*!?\s*\()|([[:alpha:]_][\w.-]*\s*[:=])"###).unwrap()
});
fn token_spans(text: &str, mut emit: impl FnMut([usize; 3])) {
    let mut last = 0;
    let mut off = 0;
    for c in TOKENS.captures_iter(text).take(16000) {
        let m = c.get(0).unwrap();
        off += text[last..m.start()].encode_utf16().count();
        let len = m.as_str().encode_utf16().count();
        let kind = (1..=6).find(|i| c.get(*i).is_some()).unwrap();
        emit([off, len - usize::from(kind >= 5), kind]);
        off += len;
        last = m.end();
    }
}
fn tokens(text: &str) -> Value {
    let mut spans = vec![];
    token_spans(text, |span| spans.push(span));
    json!(spans)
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
    std::panic::catch_unwind(|| {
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
    })
    .unwrap_or(0)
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
            let mut tickets = TICKETS.lock().unwrap();
            if let Some(gen_id) = a["gen"].as_u64() {
                tickets.insert(s(a, "ticket").into(), gen_id);
            } else {
                tickets.remove(s(a, "ticket"));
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
#[unsafe(no_mangle)]
pub unsafe extern "C" fn editor_call(ptr: *const c_char, sides: *mut *mut c_char) -> *mut c_char {
    let v = std::panic::catch_unwind(|| {
        let a: Value = serde_json::from_slice(unsafe { CStr::from_ptr(ptr) }.to_bytes()).unwrap();
        match dispatch(&a) {
            Ok(mut v) => {
                // The Swift caller provides two slots for diff text. Keep multi-MiB
                // snapshots out of the JSON encoder and Foundation parser.
                if !sides.is_null() && s(&a, "op") == "diff" {
                    for i in 0..2 {
                        if let Value::String(text) = &mut v[i + 2][0] {
                            let raw = CString::new(std::mem::take(text)).unwrap().into_raw();
                            unsafe { sides.add(i).write(raw) };
                        }
                    }
                }
                Value::Object(serde_json::Map::from_iter([("data".to_owned(), v)]))
            }
            Err(e) => json!({"error":e}),
        }
    })
    .unwrap_or_else(|_| json!({"error":"Operation failed"}));
    CString::new(v.to_string()).unwrap().into_raw()
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn editor_free(ptr: *mut c_char) {
    drop(unsafe { CString::from_raw(ptr) })
}
