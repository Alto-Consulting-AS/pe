use serde_json::{Value, json};
use std::{
    fs::File,
    io::Write,
    thread::sleep,
    time::{Duration, Instant},
};
fn main() {
    let dir = std::env::temp_dir().join(format!("editor-check-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let path = dir.join("large.log");
    let mut f = File::create(&path).unwrap();
    let block = format!("{:099}\n", 1).repeat(10000);
    for _ in 0..10000 {
        f.write_all(block.as_bytes()).unwrap()
    }
    f.write_all(b"final-needle\n").unwrap();
    drop(f);
    let request = |op: &str, n: u64| -> Value {
        editor::dispatch(&json!({"op":op,"id":"test","p":path,"line":n,"q":"final-needle"}))
            .unwrap()
    };
    let start = Instant::now();
    request("index", 0);
    let page = request("page", 0);
    assert_eq!(page[2].as_str().unwrap().len(), 35000);
    println!("First page {:?}", start.elapsed());
    loop {
        let v = request("progress", 0);
        if v[2] == false {
            assert_eq!(v[0], 100000002);
            break;
        };
        sleep(Duration::from_millis(10))
    }
    println!("Index {:?}", start.elapsed());
    let t = Instant::now();
    assert!(
        request("page", 100000000)[2]
            .as_str()
            .unwrap()
            .contains("final-needle")
    );
    println!("Jump {:?}", t.elapsed());
    let t = Instant::now();
    assert_eq!(request("seek", 0)[0], 100000000);
    println!("Find {:?}", t.elapsed());
    std::fs::remove_file(path).unwrap();
    std::fs::remove_dir(dir).unwrap();
}
