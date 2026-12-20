use super::*;
use similar::{ChangeTag, TextDiff, algorithms::DiffHook};
use std::process::Command;
fn command(p: &str) -> Command {
    let mut cmd = Command::new("/usr/bin/git");
    cmd.current_dir(p).args([
        "--no-optional-locks",
        "--literal-pathspecs",
        "-c",
        "color.ui=false",
        "-c",
        "core.fsmonitor=false",
    ]);
    cmd
}
fn git(p: &str, args: &[&str]) -> Result<String, String> {
    let r = command(p).args(args).output().map_err(err)?;
    if !r.status.success() {
        return Err(String::from_utf8_lossy(&r.stderr).trim().into());
    }
    Ok(utf8_lossy(r.stdout))
}
fn read_local_snapshot(p: &str, file: &str) -> Result<String, String> {
    let local = std::path::Path::new(p).join(file);
    let size = match fs::metadata(&local) {
        Ok(m) => m.len(),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(String::new()),
        Err(e) => return Err(err(e)),
    };
    if size > 8_388_608 {
        return Err("Diff limit is 8 MiB per version".into());
    }
    let bytes = fs::read(&local).map_err(err)?;
    if memchr::memchr(0, &bytes).is_some() {
        return Err("Binary file".into());
    }
    String::from_utf8(bytes).map_err(err)
}
fn cat_file_single(p: &str, spec: &str) -> Result<String, String> {
    let size: u64 = match git(p, &["cat-file", "-s", spec]) {
        Ok(v) => v.trim().parse().map_err(err)?,
        Err(_) => return Ok(String::new()),
    };
    if size > 8_388_608 {
        return Err("Diff limit is 8 MiB per version".into());
    }
    let t = git(p, &["cat-file", "blob", spec])?;
    if memchr::memchr(0, t.as_bytes()).is_some() {
        return Err("Binary file".into());
    }
    Ok(t)
}
fn cat_file_batch(p: &str, specs: &[String]) -> Result<Vec<String>, String> {
    use std::io::{BufRead, BufReader, Read, Write};
    use std::process::Stdio;
    if specs.is_empty() {
        return Ok(Vec::new());
    }
    if specs.iter().any(|s| s.contains('\n')) {
        return specs.iter().map(|s| cat_file_single(p, s)).collect();
    }
    let mut child = command(p)
        .args(["cat-file", "--batch"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(err)?;
    if let Some(mut stdin) = child.stdin.take() {
        let mut req = String::new();
        for spec in specs {
            req.push_str(spec);
            req.push('\n');
        }
        let _ = stdin.write_all(req.as_bytes());
    }
    let stdout = child.stdout.take().ok_or("Missing git cat-file stdout")?;
    let mut reader = BufReader::new(stdout);
    let mut out = Vec::with_capacity(specs.len());
    let mut header = String::new();
    let mut early_err: Option<String> = None;
    for _ in specs {
        header.clear();
        let n = match reader.read_line(&mut header) {
            Ok(n) => n,
            Err(e) => {
                early_err = Some(err(e));
                break;
            }
        };
        if n == 0 {
            early_err = Some("Unexpected EOF from git cat-file".into());
            break;
        }
        let line = header.trim_end_matches(['\r', '\n']);
        if line.ends_with(" missing") || line.ends_with(" ambiguous") {
            out.push(String::new());
            continue;
        }
        let mut parts = line.split_whitespace();
        let _oid = parts.next();
        let kind = parts.next().unwrap_or("");
        let size: u64 = match parts.next().and_then(|s| s.parse().ok()) {
            Some(v) => v,
            None => {
                early_err = Some(format!("Invalid git cat-file header: {line}"));
                break;
            }
        };
        if size > 8_388_608 {
            early_err = Some("Diff limit is 8 MiB per version".into());
            break;
        }
        if kind != "blob" {
            early_err = Some(format!("Not a blob: {kind}"));
            break;
        }
        let mut buf = vec![0u8; size as usize];
        if let Err(e) = reader.read_exact(&mut buf) {
            early_err = Some(err(e));
            break;
        }
        let mut nl = [0u8; 1];
        let _ = reader.read_exact(&mut nl);
        if memchr::memchr(0, &buf).is_some() {
            early_err = Some("Binary file".into());
            break;
        }
        out.push(utf8_lossy(buf));
    }
    if let Some(e) = early_err {
        let _ = child.kill();
        let _ = child.wait();
        return Err(e);
    }
    drop(reader);
    let output = child.wait_with_output().map_err(err)?;
    if !output.status.success() {
        return Err(String::from_utf8_lossy(&output.stderr).trim().into());
    }
    Ok(out)
}
fn diff_snapshots(p: &str, left: &str, rev: &str, file: &str) -> Result<(String, Option<String>), String> {
    let same = left == rev;
    let mut specs = Vec::with_capacity(2);
    let left_idx = if !left.is_empty() && left != "local" {
        specs.push(format!("{left}:{file}"));
        Some(0)
    } else {
        None
    };
    let right_idx = if !same && !rev.is_empty() && rev != "local" {
        let idx = specs.len();
        specs.push(format!("{rev}:{file}"));
        Some(idx)
    } else {
        None
    };
    let mut fetched = cat_file_batch(p, &specs)?;
    let old = if left.is_empty() {
        String::new()
    } else if left == "local" {
        read_local_snapshot(p, file)?
    } else {
        std::mem::take(&mut fetched[left_idx.unwrap()])
    };
    let new = if same {
        None
    } else if rev.is_empty() {
        Some(String::new())
    } else if rev == "local" {
        Some(read_local_snapshot(p, file)?)
    } else {
        Some(std::mem::take(&mut fetched[right_idx.unwrap()]))
    };
    Ok((old, new))
}
fn find_git_root(p: &str) -> Result<String, String> {
    if let Ok(canon) = fs::canonicalize(p) {
        let inside_dot_git = canon.components().any(|c| c.as_os_str() == ".git");
        if !inside_dot_git {
            let mut cur = if canon.is_file() {
                canon.parent()
            } else {
                Some(canon.as_path())
            };
            while let Some(dir) = cur {
                let dot_git = dir.join(".git");
                if let Ok(meta) = fs::symlink_metadata(&dot_git) {
                    if meta.is_dir() && dot_git.join("HEAD").is_file() {
                        if let Some(s) = dir.to_str() {
                            return Ok(s.to_owned());
                        }
                    } else if meta.is_file()
                        && meta.len() < 4096
                        && fs::read_to_string(&dot_git).is_ok_and(|c| c.starts_with("gitdir:"))
                        && let Some(s) = dir.to_str()
                    {
                        return Ok(s.to_owned());
                    }
                }
                cur = dir.parent();
            }
        }
    }
    Ok(git(p, &["rev-parse", "--show-toplevel"])?
        .trim_end()
        .to_owned())
}
// `--all` covers every ref under `refs/`. We only need to append `HEAD` when
// HEAD is detached (a raw object ID). Avoid spawning `git rev-parse` in the
// common attached-branch case by inspecting `.git/HEAD` directly.
fn needs_head_arg(root: &str) -> bool {
    let dot_git = std::path::Path::new(root).join(".git");
    let head_path = if let Ok(meta) = fs::symlink_metadata(&dot_git) {
        if meta.is_dir() {
            Some(dot_git.join("HEAD"))
        } else if meta.is_file() && meta.len() < 4096 {
            fs::read_to_string(&dot_git)
                .ok()
                .and_then(|c| c.strip_prefix("gitdir:").map(|rest| rest.trim().to_owned()))
                .map(|g| {
                    let gp = std::path::PathBuf::from(g);
                    let resolved = if gp.is_absolute() {
                        gp
                    } else {
                        std::path::Path::new(root).join(gp)
                    };
                    resolved.join("HEAD")
                })
        } else {
            None
        }
    } else {
        None
    };
    if let Some(hp) = head_path
        && let Ok(content) = fs::read_to_string(hp)
    {
        let trimmed = content.trim();
        if trimmed.starts_with("ref: refs/") {
            return false;
        }
        if matches!(trimmed.len(), 40 | 64) && trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
            return true;
        }
    }
    git(root, &["rev-parse", "--verify", "HEAD"]).is_ok()
}
#[inline]
fn is_ascii_ws(b: u8) -> bool {
    b == b' ' || (9..=13).contains(&b)
}
#[derive(Debug)]
struct IgnoreWs<'a>(&'a str);
impl PartialEq for IgnoreWs<'_> {
    fn eq(&self, other: &Self) -> bool {
        if self.0.is_ascii() && other.0.is_ascii() {
            self.0
                .bytes()
                .filter(|&b| !is_ascii_ws(b))
                .eq(other.0.bytes().filter(|&b| !is_ascii_ws(b)))
        } else {
            self.0
                .chars()
                .filter(|c| !c.is_whitespace())
                .eq(other.0.chars().filter(|c| !c.is_whitespace()))
        }
    }
}
impl Eq for IgnoreWs<'_> {}
impl std::hash::Hash for IgnoreWs<'_> {
    fn hash<H: std::hash::Hasher>(&self, state: &mut H) {
        if self.0.is_ascii() {
            for b in self.0.bytes().filter(|&b| !is_ascii_ws(b)) {
                state.write_u8(b);
            }
        } else {
            for c in self.0.chars().filter(|c| !c.is_whitespace()) {
                state.write_u32(c as u32);
            }
        }
        state.write_u8(0xff);
    }
}
fn words(a: &str, b: &str) -> [Vec<[usize; 2]>; 2] {
    let mut offsets = [0, 0];
    let mut out = [vec![], vec![]];
    if a.len() + b.len() > 4096 {
        return out;
    }
    for c in TextDiff::from_words(a, b).iter_all_changes() {
        let n = utf16_len(c.value());
        for i in 0..2 {
            if c.tag() == [ChangeTag::Insert, ChangeTag::Delete][i] {
                continue;
            }
            if c.tag() != ChangeTag::Equal {
                out[i].push([offsets[i], n])
            }
            offsets[i] += n
        }
    }
    out
}
// Send contiguous text per side, a run per change type, and sparse word marks.
// This avoids constructing thousands of nested arrays on both sides of the bridge.
#[derive(Default)]
struct Side {
    text: String,
    marks: Vec<[usize; 3]>,
    line: usize,
}
impl Side {
    fn append(&mut self, text: &str, marks: &[[usize; 2]], reuse: bool) {
        if !reuse {
            self.text.push_str(text);
            self.text.push('\n');
        }
        self.marks
            .extend(marks.iter().map(|[col, len]| [self.line, *col, *len]));
        self.line += 1;
    }
    fn finish(self) -> Value {
        Value::Array(vec![Value::String(self.text), json!(self.marks)])
    }
}
fn display_line<'a>(lines: &[&'a str], number: usize) -> std::borrow::Cow<'a, str> {
    if number == 0 {
        return "".into();
    }
    let t = lines[number - 1];
    if t.ends_with('\n') {
        t.trim_end_matches(['\r', '\n']).into()
    } else {
        format!("{t} ⏎̸").into()
    }
}
fn diff(old: String, new: Option<String>, ignore: bool, fold: bool, share_equal: bool) -> Result<Value, String> {
    let a = old.as_str();
    let b = new.as_deref().unwrap_or(a);
    let left_count = memchr::memchr_iter(b'\n', a.as_bytes()).count();
    let right_count = if new.is_some() {
        memchr::memchr_iter(b'\n', b.as_bytes()).count()
    } else {
        left_count
    };
    if left_count + right_count > 100000 {
        return Err("Diff exceeds 100,000 combined lines".into());
    }
    // The panes already use LF text. Hand them the original snapshots when
    // there are no folded ranges, carriage returns or missing newline markers.
    let plain = |t: &str| {
        (t.is_empty() || t.ends_with('\n')) && memchr::memchr(b'\r', t.as_bytes()).is_none()
    };
    let reuse = !fold && plain(a) && (new.is_none() || plain(b));
    let same = new.is_none() || a == b;
    if reuse && same {
        let runs = if left_count == 0 {
            json!([])
        } else {
            json!([[0, left_count, 1, 1]])
        };
        // The native bridge can reuse the left Swift string for both panes.
        // Other callers still receive two complete snapshots.
        let right = if share_equal {
            Value::Null
        } else {
            Value::String(new.unwrap_or_else(|| old.clone()))
        };
        return Ok(Value::Array(vec![
            runs,
            json!([]),
            Value::Array(vec![old.into(), json!([])]),
            Value::Array(vec![right, json!([])]),
        ]));
    }
    fn lines(text: &str, breaks: usize) -> Vec<&str> {
        let mut lines =
            Vec::with_capacity(breaks + usize::from(!text.is_empty() && !text.ends_with('\n')));
        lines.extend(text.split_inclusive('\n'));
        lines
    }
    let left = lines(a, left_count);
    let other;
    let right = if same {
        &left
    } else {
        other = lines(b, right_count);
        &other
    };
    // Call Myers directly to avoid monomorphizing Patience/LCS algorithms.
    fn compare<T: PartialEq>(first: &[T], second: &[T]) -> Vec<similar::DiffOp> {
        let mut hook = similar::algorithms::Replace::new(similar::algorithms::Capture::new());
        let deadline = Some(std::time::Instant::now() + std::time::Duration::from_millis(800));
        let _ = similar::algorithms::myers::diff_deadline(
            &mut hook,
            first,
            0..first.len(),
            second,
            0..second.len(),
            deadline,
        );
        let _ = hook.finish();
        hook.into_inner().into_ops()
    }
    let ops = if same {
        vec![similar::DiffOp::Equal {
            old_index: 0,
            new_index: 0,
            len: left.len(),
        }]
    } else if ignore {
        let l: Vec<IgnoreWs> = left.iter().map(|&s| IgnoreWs(s)).collect();
        let r: Vec<IgnoreWs> = right.iter().map(|&s| IgnoreWs(s)).collect();
        compare(&l, &r)
    } else {
        compare(&left, right)
    };
    let mut runs = Vec::<[usize; 4]>::new();
    let mut changes = vec![];
    let mut count = 0;
    let mut lhs = Side::default();
    let mut rhs = Side::default();
    if !fold && !reuse {
        lhs.text.reserve(a.len());
        rhs.text.reserve(b.len());
    }
    for op in ops {
        let l = op.old_range();
        let r = op.new_range();
        let equal = op.tag() == similar::DiffTag::Equal;
        if !equal {
            changes.push(count)
        }
        let n = l.len().max(r.len());
        if reuse && equal {
            runs.push([0, n, l.start + 1, r.start + 1]);
            lhs.line += n;
            rhs.line += n;
            count += n;
            continue;
        }
        for i in 0..n {
            if fold && equal && n > 16 && i >= 5 && i < n - 5 {
                if i == 5 {
                    let t = format!("⋯  {} unchanged lines", n - 10);
                    runs.push([4, 1, 0, 0]);
                    lhs.append(&t, &[], false);
                    rhs.append(&t, &[], false);
                    count += 1;
                }
                continue;
            }
            let li = if i < l.len() { l.start + i + 1 } else { 0 };
            let ri = if i < r.len() { r.start + i + 1 } else { 0 };
            let u = display_line(&left, li);
            let v = display_line(right, ri);
            let k = if equal {
                0
            } else if li == 0 {
                1
            } else if ri == 0 {
                2
            } else {
                3
            };
            let marks = if k == 3 {
                words(&u, &v)
            } else {
                [vec![], vec![]]
            };
            if li != 0 {
                lhs.append(&u, &marks[0], reuse);
            }
            if ri != 0 {
                rhs.append(&v, &marks[1], reuse);
            }
            if let Some(run) = runs.last_mut()
                && run[0] == k
            {
                run[1] += 1;
            } else {
                runs.push([k, 1, li, ri]);
            }
            count += 1;
        }
    }
    if reuse {
        lhs.text = old;
        rhs.text = new.unwrap_or_default();
    }
    Ok(Value::Array(vec![
        json!(runs),
        json!(changes),
        lhs.finish(),
        rhs.finish(),
    ]))
}
fn log_lines(a: &Value) -> Result<Vec<String>, String> {
    use std::io::{BufRead, BufReader};
    use std::process::Stdio;
    let root = s(a, "p");
    let mut cmd = command(root);
    let sort = match s(a, "order") {
        "topo" => "--topo-order",
        "author" => "--author-date-order",
        _ => "--date-order",
    };
    cmd.args([
        "log",
        sort,
        "--date=format:%d.%m.%Y",
        "--format=%H%x1f%P%x1f%s%x1f%an%x1f%ad%x1f%D%x1f%ae",
    ]);
    let strings = |k: &str| {
        a[k].as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
    };
    let query = s(a, "q").trim().to_lowercase();
    let limit = a["limit"].as_u64().unwrap_or(250) as usize;
    if query.is_empty() {
        cmd.arg(format!("-n{limit}"));
    }
    if let Some(t) = a["since"].as_i64() {
        cmd.arg(format!("--since-as-filter=@{t}"));
    }
    if let Some(t) = a["until"].as_i64() {
        cmd.arg(format!("--until=@{t}"));
    }
    cmd.arg("--fixed-strings");
    for email in strings("authors") {
        cmd.arg(format!("--author=<{email}>"));
    }
    let file = s(a, "file");
    if strings("branches").next().is_some() {
        for name in strings("branches") {
            if name != "HEAD"
                && !name.starts_with("refs/heads/")
                && !name.starts_with("refs/remotes/")
            {
                return Err("Invalid branch".into());
            }
            cmd.arg(name);
        }
    } else if file.is_empty()
        && matches!(query.len(), 40 | 64)
        && query.bytes().all(|b| b.is_ascii_hexdigit())
    {
        // A full object ID from the blame link needs no history scan.
        cmd.args(["--no-walk", &query]);
    } else if file.is_empty() {
        cmd.arg("--all");
        if needs_head_arg(root) {
            cmd.arg("HEAD");
        }
    }
    cmd.arg("--");
    if file.is_empty() {
        cmd.args(strings("paths"));
    } else {
        cmd.arg(file);
    }
    if query.is_empty() {
        if cancelled(a) {
            return Err("Cancelled".into());
        }
        let out = cmd.output().map_err(err)?;
        if cancelled(a) {
            return Err("Cancelled".into());
        }
        if !out.status.success() {
            return Err(String::from_utf8_lossy(&out.stderr).trim().to_string());
        }
        let text = utf8_lossy(out.stdout);
        return Ok(text
            .split('\n')
            .filter(|l| !l.is_empty())
            .take(limit)
            .map(str::to_owned)
            .collect());
    }
    // A text match can be in the subject, author, ref or hash. Keep only
    // the requested page in memory even when scanning the full history.
    let mut child = cmd
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(err)?;
    let stdout = child.stdout.take().ok_or("Missing git log stdout")?;
    let stderr = child.stderr.take().ok_or("Missing git log stderr")?;
    let errors = std::thread::spawn(move || {
        use std::io::Read;
        let mut bytes = Vec::new();
        let _ = BufReader::new(stderr).read_to_end(&mut bytes);
        bytes
    });
    let query_ascii = query.is_ascii();
    let query_bytes = query.as_bytes();
    let mut lines = Vec::new();
    let mut stopped = false;
    let mut failure = None;
    for record in BufReader::new(stdout).split(b'\n') {
        let bytes = match record {
            Ok(b) => b,
            Err(e) => {
                failure = Some(err(e));
                break;
            }
        };
        if cancelled(a) {
            failure = Some("Cancelled".to_owned());
            break;
        }
        let matched = if query_ascii {
            bytes
                .split(|&b| b == 0x1f)
                .enumerate()
                .any(|(i, field)| i != 1 && find_ascii_ci(field, query_bytes).is_some())
        } else {
            let line = String::from_utf8_lossy(&bytes);
            line.split('\x1f')
                .enumerate()
                .any(|(i, v)| i != 1 && v.to_lowercase().contains(&query))
        };
        if matched {
            lines.push(utf8_lossy(bytes));
            if lines.len() >= limit {
                stopped = true;
                break;
            }
        }
    }
    if stopped || failure.is_some() {
        let _ = child.kill();
    }
    let status = child.wait().map_err(err)?;
    let errors = errors.join().unwrap_or_default();
    if let Some(e) = failure {
        return Err(e);
    }
    if !stopped && !status.success() {
        return Err(String::from_utf8_lossy(&errors).trim().to_string());
    }
    Ok(lines)
}
// Branch popup commands are explicit argv calls. Never force a checkout,
// synthesize a merge, or push additional branches from push.default.
fn branch_action(a: &Value) -> Result<Value, String> {
    let p = s(a, "p");
    let target = s(a, "target");
    let branch = git(p, &["branch", "--show-current"])?;
    let current = branch.trim();
    let head = git(p, &["rev-parse", "--verify", "HEAD"]).unwrap_or_default();
    if current != s(a, "branch") || head.trim() != s(a, "head").trim() {
        return Err("The current branch or commit changed. Reopen the branch menu.".into());
    }
    let run = |args: &[&str]| {
        let out = command(p)
            .env("GIT_TERMINAL_PROMPT", "0")
            .args(args)
            .output()
            .map_err(err)?;
        let message = format!(
            "{}{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
        if out.status.success() {
            Ok(Value::String(message.trim().into()))
        } else {
            Err(message.trim().to_owned())
        }
    };
    match s(a, "action") {
        "new" => {
            git(p, &["check-ref-format", "--branch", target])?;
            if target.starts_with('-') || target.starts_with("@{") {
                return Err("Invalid branch name".into());
            }
            run(&["switch", "-c", target])
        }
        "checkout" => {
            if let Some(local) = target.strip_prefix("refs/heads/") {
                run(&["switch", "--no-guess", "--", local])
            } else if target.starts_with("refs/remotes/") {
                run(&["switch", "--track", "--", target])
            } else {
                Err("Choose a local or remote branch.".into())
            }
        }
        "detach" => {
            let id = git(
                p,
                &[
                    "rev-parse",
                    "--verify",
                    "--end-of-options",
                    &format!("{target}^{{commit}}"),
                ],
            )?;
            run(&["switch", "--detach", id.trim()])
        }
        "update" | "push" if !current.is_empty() => {
            let name = format!("refs/heads/{current}");
            let tracking = git(
                p,
                &[
                    "for-each-ref",
                    "--format=%(upstream:remotename)%09%(upstream:remoteref)",
                    &name,
                ],
            )?;
            let (remote, dest) = tracking
                .trim_end_matches('\n')
                .split_once('\t')
                .filter(|(r, d)| !r.is_empty() && *r != "." && d.starts_with("refs/heads/"))
                .ok_or("This branch has no remote upstream configured.")?;
            if s(a, "action") == "push" {
                run(&[
                    "push",
                    "--porcelain",
                    "--no-follow-tags",
                    "--",
                    remote,
                    &format!("{}:{dest}", head.trim()),
                ])
            } else {
                run(&[
                    "pull",
                    "--ff-only",
                    "--no-rebase",
                    "--no-autostash",
                    "--",
                    remote,
                    dest,
                ])
            }
        }
        _ => Err("Select a branch first.".into()),
    }
}
// Porcelain v2 supplies the branch, HEAD and file states in one snapshot.
// Keep paths NUL-delimited and split only the fixed fields before the path.
fn status(a: &Value) -> Result<Value, String> {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let output = git(
        s(a, "p"),
        &[
            "status",
            "--porcelain=v2",
            "--branch",
            "--no-ahead-behind",
            "--no-renames",
            "-z",
            "--untracked-files=all",
            "--ignored=matching",
        ],
    )?;
    let mut branch = "";
    let mut head = "";
    let mut files = output.as_str();
    while let Some(header) = files.strip_prefix("# ") {
        let (line, rest) = header.split_once('\0').ok_or("Invalid Git status header")?;
        if let Some(name) = line.strip_prefix("branch.head ") {
            if name != "(detached)" {
                branch = name;
            }
        }
        if let Some(oid) = line.strip_prefix("branch.oid ") {
            if oid != "(initial)" {
                head = oid;
            }
        }
        files = rest;
    }
    let mut digest = DefaultHasher::new();
    files.hash(&mut digest);
    let stamp = digest.finish().to_string();
    let mut rows = Value::Null;
    if s(a, "previousStatus") != stamp {
        let mut changes = Vec::new();
        for entry in files.split_terminator('\0') {
            let (path, state) = if let Some(path) = entry.strip_prefix("? ") {
                (path, "??")
            } else if let Some(path) = entry.strip_prefix("! ") {
                (path, "!!")
            } else {
                let fields = match entry.as_bytes().first() {
                    Some(b'1') => 9,
                    Some(b'u') => 11,
                    _ => return Err("Unknown Git status record".into()),
                };
                let mut parts = entry.splitn(fields, ' ');
                let state = parts.nth(1).ok_or("Missing Git status")?.trim_matches('.');
                let path = parts.nth(fields - 3).ok_or("Missing Git path")?;
                (path, state)
            };
            changes.push(json!([path, state]));
        }
        rows = Value::Array(changes);
    }
    Ok(Value::Array(vec![
        branch.into(),
        rows,
        head.into(),
        stamp.into(),
    ]))
}

pub fn run(a: &Value) -> Result<Value, String> {
    let p = s(a, "p");
    let f = s(a, "file");
    let rev = s(a, "rev");
    let g = |args: &[&str]| git(p, args);
    match s(a, "op") {
        "branchAction" => branch_action(a),
        "root" => Ok(json!(find_git_root(p)?)),
        "branches" => {
            let refs = g(&[
                "for-each-ref",
                "--sort=refname",
                "--format=%(refname)%09%(symref)",
                "refs/heads",
                "refs/remotes",
            ])?;
            let rows: Vec<_> = refs
                .lines()
                .filter_map(|line| {
                    let (name, sym) = line.split_once('\t')?;
                    if !sym.is_empty() {
                        return None;
                    }
                    let label = name
                        .strip_prefix("refs/heads/")
                        .or_else(|| name.strip_prefix("refs/remotes/"))?;
                    Some(json!([name, label]))
                })
                .collect();
            Ok(Value::Array(rows))
        }
        "authors" => {
            let mut args = vec!["shortlog", "-sne", "--all"];
            if needs_head_arg(p) {
                args.push("HEAD")
            }
            let mut seen = std::collections::HashSet::new();
            let rows: Vec<_> = g(&args)?
                .lines()
                .filter_map(|line| {
                    let (_, name) = line.split_once('\t')?;
                    let (_, email) = name.rsplit_once('<')?;
                    let email = email.strip_suffix('>')?;
                    seen.insert(email.to_owned()).then(|| json!([email, name]))
                })
                .collect();
            Ok(Value::Array(rows))
        }
        "log" => {
            let lines = log_lines(a)?;
            let mut lanes: Vec<String> = vec![];
            let mut rows = vec![];
            for line in &lines {
                let parts: Vec<_> = line.split('\x1f').collect();
                if parts.len() < 6 {
                    continue;
                }
                let hash = parts[0];
                if lanes.len() > 12 {
                    lanes.truncate(12);
                }
                let parents: Vec<_> = parts[1].split_whitespace().collect();
                let lane = lanes.iter().position(|h| h == hash).unwrap_or_else(|| {
                    lanes.push(hash.into());
                    lanes.len() - 1
                });
                let before = lanes.clone();
                lanes.remove(lane);
                for parent in parents.iter().rev() {
                    if !lanes.iter().any(|h| h == parent) {
                        lanes.insert(lane, parent.to_string())
                    }
                }
                let mut edges = vec![];
                for (i, h) in before.iter().enumerate() {
                    for (j, t) in lanes.iter().enumerate() {
                        if (i == lane && parents.contains(&t.as_str())) || h == t {
                            edges.push([i, j])
                        }
                    }
                }
                rows.push(json!([
                    hash,
                    parents.first(),
                    parts[2],
                    parts[3],
                    parts[4],
                    parts[5],
                    lane,
                    edges
                ]))
            }
            Ok(Value::Array(rows))
        }
        "status" => status(a),
        "files" => {
            let parent = s(a, "parent");
            let t = if parent.is_empty() {
                g(&[
                    "diff-tree",
                    "--root",
                    "--no-commit-id",
                    "--no-renames",
                    "--name-status",
                    "-r",
                    "-z",
                    rev,
                ])?
            } else {
                g(&[
                    "diff",
                    "--no-renames",
                    "--name-status",
                    "-z",
                    parent,
                    rev,
                    "--",
                ])?
            };
            let parts: Vec<_> = t.split_terminator('\0').collect();
            Ok(json!(
                parts
                    .chunks_exact(2)
                    .map(|x| [x[1], x[0]])
                    .collect::<Vec<_>>()
            ))
        }
        "diff" => {
            let left = s(a, "left");
            let (old, new) = diff_snapshots(p, left, rev, f)?;
            diff(old, new, a["ignore"] == true, a["fold"] == true, a["shareEqual"] == true)
        }
        "markers" => {
            let t = g(&[
                "diff",
                "--no-ext-diff",
                "--no-textconv",
                "-U0",
                "HEAD",
                "--",
                f,
            ])?;
            Ok(json!(
                t.lines()
                    .filter(|l| l.starts_with("@@ "))
                    .filter_map(|l| l
                        .split(" +")
                        .nth(1)?
                        .split([',', ' '])
                        .next()?
                        .parse::<usize>()
                        .ok())
                    .collect::<Vec<_>>()
            ))
        }
        _ => Err("Unknown operation".into()),
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    fn diff(a: &str, b: &str, ignore: bool, fold: bool) -> Result<Value, String> {
        super::diff(a.into(), Some(b.into()), ignore, fold, false)
    }
    #[test]
    fn changes() {
        let d = diff("old name\nkeep\n", "new name\nkeep\nadded\n", false, false).unwrap();
        assert_eq!(d[1], json!([0, 2]));
        assert_eq!(d[2][1], json!([[0, 0, 3]]));
        assert_eq!(d[3][0], "new name\nkeep\nadded\n");
        assert_eq!(d[0][0][0], 3);
        assert_eq!(d[0][2][0], 1);
        assert_eq!(diff("  a\n", "a\n", true, false).unwrap()[1], json!([]));
    }

    #[test]
    fn share_only_exact_matches() {
        let text = "test 🦀\n";
        for other in [None, Some(text.to_owned())] {
            let d = super::diff(text.into(), other, false, false, true).unwrap();
            assert_eq!(d[2][0], text);
            assert!(d[3][0].is_null());
        }
        let d = super::diff(text.into(), Some("  test 🦀\n".into()), true, false, true).unwrap();
        assert_eq!(d[3][0], "  test 🦀\n");
    }

    #[test]
    fn snapshot_reuse_matches_rendered_lines() {
        let old = "first\n🦀 old\nkeep\n";
        let new = "first\n🦀 new\nextra\nkeep\n";
        let result = diff(old, new, false, false).unwrap();
        assert_eq!(result, diff(old, new, false, true).unwrap());
        assert_eq!(result[2][1], json!([[1, 3, 3]]));
        assert_eq!(result[3][0], new);
        for t in ["", "a\n", "a\r\n", "a", "x\r\ny"] {
            let same = super::diff(t.into(), None, false, false, false).unwrap();
            assert_eq!(same, diff(t, t, true, true).unwrap());
        }
        assert_eq!(diff("a\r\n", "a\n", false, false).unwrap()[2][0], "a\n");
        let ignored = diff("  a\n", "a\n", true, false).unwrap();
        assert_eq!(ignored[2][0], "  a\n");
        assert_eq!(ignored[3][0], "a\n");
        assert!(super::diff("x\n".repeat(50_001), None, false, false, false).is_err());
    }

    #[test]
    fn folded_lines_and_utf16_offsets() {
        let text = "line\n".repeat(30);
        let d = diff(&text, &text, false, true).unwrap();
        assert_eq!(d[0], json!([[0, 5, 1, 1], [4, 1, 0, 0], [0, 5, 26, 26]]));
        let d = diff("🦀 old", "🦀 new", false, false).unwrap();
        assert_eq!(d[2][1], json!([[0, 3, 3]]));
        assert!(d[3][0].as_str().unwrap().contains("⏎̸"));
    }

    #[test]
    fn ignore_ws_matches_unicode_and_ascii() {
        assert_eq!(IgnoreWs("  a\tb\x0bc \r\n"), IgnoreWs("abc"));
        assert_eq!(IgnoreWs("\u{00A0}café\u{2003}x"), IgnoreWs("caféx"));
        assert_ne!(IgnoreWs("a b"), IgnoreWs("a c"));
    }

    #[test]
    fn root_and_batch_diff_snapshots() {
        let dir = std::env::temp_dir().join(format!("pe-{}-gitbatch", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("sub/deep")).unwrap();
        let run_git = |args: &[&str]| {
            let out = Command::new("/usr/bin/git")
                .current_dir(&dir)
                .args([
                    "-c",
                    "user.name=Tester",
                    "-c",
                    "user.email=test@example.invalid",
                    "-c",
                    "commit.gpgsign=false",
                    "-c",
                    "core.hooksPath=/dev/null",
                ])
                .args(args)
                .output()
                .unwrap();
            assert!(out.status.success(), "{args:?}");
            String::from_utf8(out.stdout).unwrap().trim().to_owned()
        };
        run_git(&["init", "-q", "-b", "main"]);
        fs::write(dir.join("a.txt"), "one\ntwo\n").unwrap();
        fs::write(dir.join("bin.dat"), b"abc\0def").unwrap();
        run_git(&["add", "."]);
        run_git(&["commit", "-q", "-m", "first"]);
        let c1 = run_git(&["rev-parse", "HEAD"]);
        fs::write(dir.join("a.txt"), "one\nTWO\nthree\n").unwrap();
        run_git(&["commit", "-q", "-am", "second"]);
        let c2 = run_git(&["rev-parse", "HEAD"]);
        fs::write(dir.join("a.txt"), "one\nTWO\nthree\nlocal\n").unwrap();

        let expected_root = fs::canonicalize(&dir).unwrap().to_str().unwrap().to_owned();
        assert_eq!(find_git_root(dir.to_str().unwrap()).unwrap(), expected_root);
        assert_eq!(
            find_git_root(dir.join("sub/deep").to_str().unwrap()).unwrap(),
            expected_root
        );
        // Inside `.git` should still match git's behavior (error for --show-toplevel inside .git)
        assert!(find_git_root(dir.join(".git").to_str().unwrap()).is_err());

        // Attached branch does not need explicit HEAD with --all
        assert!(!needs_head_arg(dir.to_str().unwrap()));

        // Two git revisions fetched in one batch
        let d = run(&json!({"op":"diff","p":dir,"left":c1,"rev":c2,"file":"a.txt"})).unwrap();
        assert_eq!(d[2][0], "one\ntwo\n");
        assert_eq!(d[3][0], "one\nTWO\nthree\n");

        // Git revision vs local file
        let d = run(&json!({"op":"diff","p":dir,"left":c2,"rev":"local","file":"a.txt"})).unwrap();
        assert_eq!(d[3][0], "one\nTWO\nthree\nlocal\n");

        // Missing file in git rev returns empty string
        let d = run(&json!({"op":"diff","p":dir,"left":c1,"rev":c2,"file":"missing.txt"})).unwrap();
        assert_eq!(d[2][0], "");
        assert_eq!(d[3][0], "");

        // Binary blob returns Binary file error
        assert!(run(&json!({"op":"diff","p":dir,"left":c1,"rev":c2,"file":"bin.dat"})).is_err());

        // Detached HEAD needs HEAD arg
        run_git(&["switch", "--detach", "-q"]);
        assert!(needs_head_arg(dir.to_str().unwrap()));

        fs::remove_dir_all(dir).unwrap();
    }
}
