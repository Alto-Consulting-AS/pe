use super::{err, s};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::Write,
    process::{Command, Stdio},
};

fn run(root: &str, args: &[&str], input: Option<&str>) -> Result<String, String> {
    let mut child = Command::new("/usr/bin/git")
        .current_dir(root)
        .args(["--literal-pathspecs", "-c", "color.ui=false"])
        .args(args)
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(err)?;
    let write = input.map(|msg| {
        child
            .stdin
            .take()
            .ok_or_else(|| std::io::Error::other("missing stdin"))
            .and_then(|mut s| s.write_all(msg.as_bytes()))
    });
    let result = child.wait_with_output().map_err(err)?;
    if !result.status.success() {
        return Err(format!(
            "{}{}",
            String::from_utf8_lossy(&result.stderr),
            String::from_utf8_lossy(&result.stdout)
        )
        .trim()
        .to_owned());
    }
    if let Some(Err(e)) = write {
        return Err(err(e));
    }
    if args[0] == "commit" {
        return Ok(String::from_utf8_lossy(&result.stdout).into_owned());
    }
    String::from_utf8(result.stdout).map_err(err)
}

pub fn selected(a: &Value) -> Result<Value, String> {
    let root = s(a, "p");
    let msg = s(a, "message").trim();
    let chosen = a["selected"]
        .as_array()
        .filter(|v| !v.is_empty())
        .ok_or("Select files to commit.")?;
    if msg.is_empty() {
        return Err("Enter a commit message.".into());
    }
    let head = run(root, &["rev-parse", "--verify", "HEAD"], None).unwrap_or_default();
    if head.trim() != s(a, "revision").trim() {
        return Err("HEAD changed. Review the refreshed file list.".into());
    }
    let status = run(
        root,
        &[
            "status",
            "--short",
            "-z",
            "--no-renames",
            "--untracked-files=all",
        ],
        None,
    )?;
    let mut files = HashMap::new();
    for (path, state) in status
        .split_terminator('\0')
        .filter_map(|l| Some((l.get(3..)?, l.get(..2)?.trim())))
    {
        if files.insert(path, state).is_some()
            && chosen.iter().any(|row| row[0].as_str() == Some(path))
        {
            return Err(format!(
                "Resolve the staged deletion and replacement of {path} before committing."
            ));
        }
    }
    let mut commit = vec!["commit", "--only", "-F", "-", "--"];
    let mut add = vec!["add", "--intent-to-add", "--"];
    for row in chosen {
        let path = row[0].as_str().ok_or("Invalid file")?;
        let state = row[1].as_str().ok_or("Invalid status")?;
        if files.get(path) != Some(&state) || path.ends_with('/') || path.is_empty() {
            return Err(format!(
                "Review {path} again. Its status changed or it is a directory."
            ));
        }
        if state == "??" {
            add.push(path);
        }
        commit.push(path);
    }
    // Git --only takes the selected worktree files and preserves every other index entry.
    // New paths must be known to Git first. Undo only our intent entries on failure.
    if add.len() > 3 {
        run(root, &add, None)?;
    }
    match run(root, &commit, Some(msg)) {
        Ok(summary) => Ok(json!(summary)),
        Err(e) => {
            if add.len() > 3 {
                let mut undo = vec!["reset", "-q", "--"];
                undo.extend_from_slice(&add[3..]);
                if let Err(reason) = run(root, &undo, None) {
                    return Err(format!("{e}\nCould not clear intent-to-add: {reason}"));
                }
            }
            Err(e)
        }
    }
}
