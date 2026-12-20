use editor::dispatch;
use serde_json::json;
use std::fs;
#[test]
fn large_file_checks() {
    let path = std::env::temp_dir().join(format!("editor-{}-lines", std::process::id()));
    let mut bytes = "a\n".repeat(5000);
    bytes.push_str(&"b".repeat(262142 - bytes.len()));
    bytes.push_str("needle needle\n");
    bytes.push_str(&"c".repeat(2_000_000));
    fs::write(&path, bytes).unwrap();
    let run = |op: &str, line: u64, from: u64| {
        dispatch(&json!({"op":op,"p":path,"line":line,"from":from,"q":"needle","id":"lines"}))
            .unwrap()
    };
    run("index", 0, 0);
    while run("progress", 0, 0)[2] == true {
        std::thread::yield_now()
    }
    assert_eq!(
        run("page", 4097, 0)[2].as_str().unwrap().lines().count(),
        350
    );
    assert_eq!(run("seek", 0, 0), json!([5000, 262142, 10000]));
    assert_eq!(run("seek", 0, 262148)[1], 262149);
    let page = run("page", 5001, 0);
    assert!(page[2].as_str().unwrap().len() <= 524288);
    assert!(page[4].as_u64().unwrap() > 0);
    run("drop", 0, 0);
    fs::remove_file(path).unwrap();
}
#[test]
fn seek_preserves_line_offsets_across_buffers() {
    const BLOCK: usize = 256 * 1024;
    let path = std::env::temp_dir().join(format!("pe-{}-boundary", std::process::id()));
    let mut bytes = "early match\n".to_owned();
    bytes.push_str(&"a".repeat(BLOCK - 3 - bytes.len()));
    bytes.push_str("x\ny🦀 match\n");
    bytes.push_str(&"b".repeat(BLOCK + 4));
    bytes.push_str("match");
    fs::write(&path, &bytes).unwrap();
    let run = |q: &str, from: usize| {
        dispatch(&json!({"op":"seek","p":path,"q":q,"id":"boundary","from":from})).unwrap()
    };
    assert_eq!(run("x\ny🦀", 0), json!([1, BLOCK - 3, 12]));
    assert_eq!(run("match", 12), json!([2, BLOCK + 5, BLOCK - 1]));
    assert_eq!(
        run("match", BLOCK + 6),
        json!([3, bytes.len() - 5, BLOCK + 11])
    );
    assert_eq!(
        run(&"b".repeat(BLOCK + 3), 0),
        json!([3, BLOCK + 11, BLOCK + 11])
    );
    dispatch(&json!({"op":"drop","id":"boundary"})).unwrap();
    fs::remove_file(path).unwrap();
}

#[test]
fn safe_search_and_replace() {
    let dir = std::env::temp_dir().join(format!("editor-{}-search", std::process::id()));
    fs::create_dir(&dir).unwrap();
    let p = dir.join("test.txt");
    fs::write(&p, "🦀 match match\r\n").unwrap();
    let mut a = json!({"op":"search","q":"match","p":dir});
    let hit = dispatch(&a).unwrap();
    assert_eq!(hit[0][0][4], 3);
    a["files"] = json!({p.to_str().unwrap():hit[0][0][3]});
    a["replacement"] = json!("done");
    dispatch(&a).unwrap();
    assert_eq!(fs::read_to_string(&p).unwrap(), "🦀 done done\r\n");
    fs::write(&p, "new match").unwrap();
    dispatch(&a).unwrap();
    assert_eq!(fs::read_to_string(&p).unwrap(), "new match");
    fs::remove_file(p).unwrap();
    fs::remove_dir(dir).unwrap();
}
#[test]
fn colors() {
    assert_eq!(
        dispatch(&json!({"op":"tokens","text":"fn hello() {}"})).unwrap()[0],
        json!([0, 2, 4])
    )
}

#[test]
fn scoped_ignore() {
    let dir = std::env::temp_dir().join(format!("editor-{}-ignore", std::process::id()));
    fs::create_dir_all(dir.join("nested")).unwrap();
    fs::write(dir.join(".gitignore"), "*.skip\n").unwrap();
    fs::write(dir.join("nested/.gitignore"), "!include.skip\n").unwrap();
    for f in ["a.skip", "nested/b.skip", "nested/include.skip", "c.rs"] {
        fs::write(dir.join(f), "println!();").unwrap();
    }
    let result = dispatch(&json!({"op":"search","q":"println","p":dir})).unwrap();
    assert_eq!(result[0].as_array().unwrap().len(), 2);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn class_navigation() {
    let dir = std::env::temp_dir().join(format!("de-{}-classes", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    fs::write(dir.join(".gitignore"), "Ignore.java\n").unwrap();
    fs::write(dir.join("Ignore.java"), "class Ignore {}").unwrap();
    fs::write(dir.join("Other.kt"),"// class FalseHit\n/* class AlsoFalse */\nprivate data class ProjectSettings(val a:Int)\nenum class Color {}").unwrap();
    fs::write(
        dir.join("file.rs"),
        "#[derive(Debug)] pub struct Settings;\ntrait Config {}",
    )
    .unwrap();
    fs::write(
        dir.join("file.py"),
        "s = \"class Ghost\"\nclass Café:\n    pass",
    )
    .unwrap();
    let find = |q: &str| dispatch(&json!({"op":"classes","p":dir,"q":q})).unwrap();
    let all = find("");
    assert_eq!(all[0].as_array().unwrap().len(), 5, "{all}");
    let hit = find("pset");
    assert_eq!(hit[0][0][1], 3);
    assert_eq!(hit[0][0][4], 19);
    assert_eq!(hit[0][0][5], 15);
    assert_eq!(find("settings")[0][0][0], json!(dir.join("file.rs")));
    assert_eq!(find("café")[0][0][5], 4);
    fs::write(dir.join("file.rs"), "enum Replacement {}").unwrap();
    assert_eq!(find("replacement")[0][0][1], 1);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn selected_commit() {
    let dir = std::env::temp_dir().join(format!("de-{}-commit", std::process::id()));
    fs::create_dir(&dir).unwrap();
    let git = |args: &[&str]| {
        let out = std::process::Command::new("/usr/bin/git")
            .current_dir(&dir)
            .args(args)
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{:?}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap()
    };
    git(&["init", "-q"]);
    git(&["config", "user.email", "test@example.invalid"]);
    git(&["config", "user.name", "DE Test"]);
    git(&["config", "commit.gpgsign", "false"]);
    git(&["config", "core.hooksPath", ".git/hooks"]);
    let commit = |sel: serde_json::Value, rev: &str| {
        dispatch(
            &json!({"op":"commit","p":dir,"selected":sel,"revision":rev,"message":"Test 'message'\n\nBody"}),
        )
    };
    let unborn = dispatch(&json!({"op":"status","p":dir})).unwrap();
    assert_eq!(unborn[0], git(&["branch", "--show-current"]).trim());
    assert_eq!(unborn[2], "");
    for path in ["keep", "edit", "gone"] {
        fs::write(dir.join(path), "old").unwrap();
    }
    commit(json!([["keep", "??"], ["edit", "??"], ["gone", "??"]]), "").unwrap();
    let rev = git(&["rev-parse", "HEAD"]);
    fs::write(dir.join("keep"), "staged").unwrap();
    git(&["add", "keep"]);
    fs::write(dir.join("keep"), "unstaged").unwrap();
    fs::write(dir.join("edit"), "selected").unwrap();
    fs::remove_file(dir.join("gone")).unwrap();
    fs::write(dir.join("-[new] item"), "new").unwrap();
    assert!(commit(json!([]), &rev).is_err());
    assert!(commit(json!([["edit", "M"]]), "stale").is_err());
    let hook = dir.join(".git/hooks/pre-commit");
    fs::write(&hook, "#!/bin/sh\nexit 1\n").unwrap();
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(&hook, fs::Permissions::from_mode(0o755)).unwrap();
    let before = git(&["status", "--short"]);
    let status = dispatch(&json!({"op":"status", "p":dir})).unwrap();
    assert_eq!(status[2], rev.trim());
    let rows = status[1].as_array().unwrap();
    for (name, state) in [
        ("keep", "MM"),
        ("edit", "M"),
        ("gone", "D"),
        ("-[new] item", "??"),
    ] {
        assert!(rows.contains(&json!([name, state])), "{rows:?}");
    }
    fs::write(dir.join(".git/info/exclude"), "ignored*\n").unwrap();
    fs::write(dir.join("ignored file"), "").unwrap();
    let ignored = dispatch(&json!({"op":"status","p":dir})).unwrap();
    assert!(
        ignored[1]
            .as_array()
            .unwrap()
            .contains(&json!(["ignored file", "!!"]))
    );
    fs::remove_file(dir.join("ignored file")).unwrap();
    let poll = json!({"op":"status", "p":dir, "previousStatus":status[3]});
    assert!(dispatch(&poll).unwrap()[1].is_null());
    fs::write(dir.join("status-change"), "test").unwrap();
    assert_ne!(dispatch(&poll).unwrap()[3], status[3]);
    fs::remove_file(dir.join("status-change")).unwrap();
    let selected = json!([["edit", "M"], ["gone", "D"], ["-[new] item", "??"]]);
    assert!(commit(selected.clone(), &rev).is_err());
    assert_eq!(git(&["status", "--short"]), before);
    fs::remove_file(hook).unwrap();
    commit(selected, &rev).unwrap();
    assert_eq!(git(&["status", "--short"]), "MM keep\n");
    assert_eq!(git(&["show", "HEAD:keep"]), "old");
    assert_eq!(git(&["show", ":keep"]), "staged");
    assert_eq!(git(&["show", "HEAD:edit"]), "selected");
    git(&["switch", "--detach", "-q"]);
    let detached = dispatch(&json!({"op":"status","p":dir})).unwrap();
    assert_eq!(detached[0], "");
    assert_eq!(detached[2], git(&["rev-parse", "HEAD"]).trim());
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn combined_history_filters() {
    use std::io::Write;
    use std::process::{Command, Stdio};
    let dir = std::env::temp_dir().join(format!("de-{}-filters", std::process::id()));
    fs::create_dir(&dir).unwrap();
    assert!(
        Command::new("/usr/bin/git")
            .current_dir(&dir)
            .args(["init", "-q", "-b", "main"])
            .status()
            .unwrap()
            .success()
    );
    let mut git = Command::new("/usr/bin/git")
        .current_dir(&dir)
        .args(["fast-import", "--quiet"])
        .stdin(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = git.stdin.take().unwrap();
    for i in 0..260 {
        let (branch, user, msg, file) = match i {
            0 => (
                "main",
                "Ana <a+test@example.org>",
                "Old feature",
                "src/[old].rs",
            ),
            259 => (
                "topic",
                "Ana <a+test@example.org>",
                "New feature",
                "src/[old].rs",
            ),
            _ => ("main", "Sam <s@example.org>", "Other work", "other"),
        };
        writeln!(input,"commit refs/heads/{branch}\ncommitter {user} {} +0000\ndata {}\n{msg}\nM 100644 inline {file}\ndata 1\nx\n",1700000000+i,msg.len()).unwrap();
    }
    drop(input);
    assert!(git.wait().unwrap().success());
    let query = |mut a: serde_json::Value| {
        a["p"] = json!(dir);
        if a["op"].is_null() {
            a["op"] = json!("log");
        }
        dispatch(&a).unwrap()
    };
    let log = query(json!({}));
    assert_eq!(log.as_array().unwrap().len(), 250);
    assert_eq!(log[0][4], "14.11.2023");
    assert_eq!(query(json!({"op":"branches"})).as_array().unwrap().len(), 2);
    assert_eq!(query(json!({"op":"authors"})).as_array().unwrap().len(), 2);
    assert_eq!(query(json!({"q":"OLD fea"}))[0][2], "Old feature");
    let history = query(json!({"file":"src/[old].rs"}));
    assert_eq!(history[0][4], "14.11.2023");
    let mut args = json!({"paths":["src/[old].rs"],"authors":["a+test@example.org"],"branches":["refs/heads/main"],"since":1700000000,"until":1700000001,"q":"feature"});
    assert_eq!(query(args.clone())[0][2], "Old feature");
    args["since"] = json!(1700000001);
    assert_eq!(query(args), json!([]));
    assert_eq!(
        query(json!({"authors":["a+test@example.org"],"until":1700000002}))
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        query(json!({"branches":["HEAD"],"authors":["a+test@example.org"]}))
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        query(json!({"paths":["src"],"authors":["s@example.org"]})),
        json!([])
    );
    assert_eq!(
        query(json!({"paths":["src"],"branches":["refs/heads/main","refs/heads/topic"]}))
            .as_array()
            .unwrap()
            .len(),
        2
    );
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn million_line_index_and_preview() {
    let path = std::env::temp_dir().join(format!("editor-{}-millions", std::process::id()));
    let mut text = "a\n".repeat(2_000_000);
    text.push_str("🦀 last\n");
    fs::write(&path, text).unwrap();
    let run =
        |op: &str| dispatch(&json!({"op":op,"p":path,"line":2_000_000,"id":"millions"})).unwrap();
    run("index");
    while run("progress")[2] == true {
        std::thread::sleep(std::time::Duration::from_millis(1));
    }
    assert_eq!(run("page")[2], "🦀 last\n");
    assert_eq!(
        run("preview"),
        json!([1_999_993, "a\n".repeat(7) + "🦀 last\n"])
    );
    run("drop");
    fs::remove_file(path).unwrap();
}

#[test]
fn branch_popup_actions() {
    let root = std::env::temp_dir().join(format!("de-{}-branches", std::process::id()));
    let remote = root.join("remote.git");
    let dir = root.join("local");
    fs::create_dir_all(&dir).unwrap();
    let git = |path: &std::path::Path, args: &[&str]| {
        let out = std::process::Command::new("/usr/bin/git")
            .current_dir(path)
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
        assert!(
            out.status.success(),
            "{args:?} {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    };
    git(&root, &["init", "--bare", "-b", "main", "remote.git"]);
    git(&dir, &["init", "-b", "main"]);
    git(&dir, &["config", "core.hooksPath", "/dev/null"]);
    git(&dir, &["commit", "--allow-empty", "-m", "base"]);
    git(&dir, &["remote", "add", "origin", remote.to_str().unwrap()]);
    git(&dir, &["push", "-u", "origin", "main"]);
    let action = |op: &str, target: &str| {
        dispatch(
            &json!({"op":"branchAction","p":dir,"branch":git(&dir,&["branch","--show-current"]),"head":git(&dir,&["rev-parse","HEAD"]),"action":op,"target":target}),
        )
    };
    action("new", "topic/foo").unwrap();
    assert_eq!(git(&dir, &["branch", "--show-current"]), "topic/foo");
    assert!(action("push", "").is_err());
    action("detach", "HEAD").unwrap();
    assert!(git(&dir, &["branch", "--show-current"]).is_empty());
    action("checkout", "refs/heads/main").unwrap();
    git(&dir, &["commit", "--allow-empty", "-m", "second"]);
    action("push", "").unwrap();
    assert_eq!(
        git(&remote, &["rev-parse", "HEAD"]),
        git(&dir, &["rev-parse", "HEAD"])
    );
    git(&root, &["clone", "remote.git", "peer"]);
    git(
        &root.join("peer"),
        &["commit", "--allow-empty", "-m", "third"],
    );
    git(
        &root.join("peer"),
        &["push", "origin", "main", "HEAD:refs/heads/other"],
    );
    action("update", "").unwrap();
    assert_eq!(git(&dir, &["log", "-1", "--format=%s"]), "third");
    git(&dir, &["fetch", "origin"]);
    action("checkout", "refs/remotes/origin/other").unwrap();
    assert_eq!(git(&dir, &["branch", "--show-current"]), "other");
    fs::remove_dir_all(root).unwrap();
}
