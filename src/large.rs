use super::*;
use memchr::memchr_iter;
use std::{
    collections::HashMap,
    io::{Read, Seek, SeekFrom},
    sync::{Arc, Mutex, Weak},
};
#[derive(Default)]
struct Index {
    checkpoints: Vec<u64>,
    lines: u64,
    bytes: u64,
    busy: bool,
    error: String,
}
type Shared = Arc<Mutex<Index>>;
static MAP: LazyLock<Mutex<HashMap<String, Shared>>> = LazyLock::new(Default::default);
fn scan(p: &str, w: Weak<Mutex<Index>>) -> Result<(), String> {
    let mut file = fs::File::open(p).map_err(err)?;
    let mut buf = vec![0; 1024 * 1024];
    let (mut start, mut line) = {
        let Some(a) = w.upgrade() else { return Ok(()) };
        let g = a.lock().unwrap_or_else(|e| e.into_inner());
        (g.bytes, g.lines)
    };
    file.seek(SeekFrom::Start(start)).map_err(err)?;
    let mut points = Vec::new();
    while let Some(a) = w.upgrade() {
        let n = file.read(&mut buf).map_err(err)?;
        if n == 0 {
            break;
        }
        points.clear();
        for i in memchr_iter(b'\n', &buf[..n]) {
            line += 1;
            if line % 512 == 0 {
                points.push(start + i as u64 + 1)
            }
        }
        let mut g = a.lock().unwrap_or_else(|e| e.into_inner());
        g.checkpoints.extend_from_slice(&points);
        g.lines = line;
        start += n as u64;
        g.bytes = start;
    }
    Ok(())
}
pub fn run(op: &str, p: &str, id: &str, arg: &Value) -> Result<Value, String> {
    let mut map = MAP.lock().unwrap_or_else(|e| e.into_inner());
    if op == "drop" {
        map.remove(id);
        return Ok(json!(true));
    }
    let a = map.entry(id.into()).or_default().clone();
    drop(map);
    let mut g = a.lock().unwrap();
    if op == "index" && !g.busy {
        g.busy = true;
        let w = Arc::downgrade(&a);
        let path = p.to_owned();
        std::thread::spawn(move || {
            let r = scan(&path, w.clone());
            if let Some(a) = w.upgrade() {
                let mut i = a.lock().unwrap_or_else(|e| e.into_inner());
                i.busy = false;
                i.error = r.err().unwrap_or_default()
            }
        });
    }
    if !g.error.is_empty() {
        return Err(g.error.clone());
    }
    let target = arg["line"].as_u64().unwrap_or(0).min(g.lines);
    let mut line = target / 512 * 512;
    let mut offset = g
        .checkpoints
        .get((target / 512).wrapping_sub(1) as usize)
        .copied()
        .unwrap_or_default();
    let byte = arg["byte"].as_u64().unwrap_or(0);
    if op == "page" && byte > 0 {
        offset = byte;
        line = target;
    }
    let size = g.bytes;
    let total = g.lines + 1;
    if op != "page" && op != "seek" {
        return Ok(json!([total, size, g.busy]));
    }
    drop(g);
    let mut f = fs::File::open(p).map_err(err)?;
    f.seek(SeekFrom::Start(offset)).map_err(err)?;
    if op == "seek" {
        return seek(f, arg, offset, line, target);
    }
    let mut buf = vec![0; 256 * 1024];
    let mut out = Vec::new();
    let mut pos = offset;
    let mut resume = 0;
    let mut line_start = offset;
    loop {
        let n = f.read(&mut buf).map_err(err)?;
        if n == 0 {
            break;
        }
        let mut start = 0;
        for i in memchr_iter(b'\n', &buf[..n]) {
            if line >= target {
                out.extend_from_slice(&buf[start..=i])
            }
            start = i + 1;
            line_start = pos + start as u64;
            line += 1;
            if line >= target + 350 || out.len() >= 524288 {
                break;
            }
        }
        if line >= target + 350 || out.len() >= 524288 {
            break;
        }
        if line >= target {
            out.extend_from_slice(&buf[start..n]);
            if out.len() >= 262144 {
                if pos + n as u64 > line_start {
                    resume = pos + n as u64;
                }
                break;
            }
        }
        pos += n as u64;
    }
    Ok(Value::Array(vec![
        target.into(),
        total.into(),
        utf8_lossy(out).into(),
        size.into(),
        resume.into(),
    ]))
}

// Read directly after the previous block's unmatched suffix. Keep at most
// needle.len() - 1 bytes, so no complete match can be counted twice.
fn seek(
    mut f: fs::File,
    arg: &Value,
    mut offset: u64,
    mut line: u64,
    target: u64,
) -> Result<Value, String> {
    let needle = s(arg, "q");
    let finder = memchr::memmem::Finder::new(needle);
    let from = arg["from"].as_u64().unwrap_or(0);
    let mut line_start = offset;
    let overlap = needle.len().saturating_sub(1);
    const BLOCK: usize = 256 * 1024;
    let mut buf = vec![0; BLOCK + overlap.min(BLOCK)];
    let mut kept = 0;
    loop {
        if cancelled(arg) {
            return Err("Cancelled".into());
        }
        if kept + BLOCK > buf.len() {
            buf.resize(kept + BLOCK, 0);
        }
        let n = f.read(&mut buf[kept..kept + BLOCK]).map_err(err)?;
        if n == 0 {
            return Err("No further matches".into());
        }
        let data = &buf[..kept + n];
        let mut last = 0;
        for at in finder.find_iter(data) {
            line += memchr_iter(b'\n', &data[last..at]).count() as u64;
            last = at;
            let hit = offset + at as u64;
            if line >= target && hit >= from {
                let start = memchr::memrchr(b'\n', &data[..at])
                    .map_or(line_start, |i| offset + i as u64 + 1);
                return Ok(json!([line, hit, start]));
            }
        }
        let cut = data.len().saturating_sub(overlap);
        line += memchr_iter(b'\n', &data[last..cut]).count() as u64;
        if let Some(i) = memchr::memrchr(b'\n', &data[..cut]) {
            line_start = offset + i as u64 + 1;
        }
        kept = data.len() - cut;
        buf.copy_within(cut..cut + kept, 0);
        offset += cut as u64;
    }
}
