use std::{
    fs,
    path::{Path, PathBuf},
};

struct Rule {
    pattern: String,
    negated: bool,
    dir_only: bool,
    anchored: bool,
}

pub struct Gitignore {
    base: PathBuf,
    rules: Vec<Rule>,
}

impl Gitignore {
    pub fn from_dir(dir: &Path) -> Option<Self> {
        let file = dir.join(".gitignore");
        let meta = file.symlink_metadata().ok()?;
        if !meta.is_file() || meta.len() >= 8_388_608 {
            return None;
        }
        let content = fs::read_to_string(&file).ok()?;
        Some(Self::parse(dir.to_path_buf(), &content))
    }

    pub fn parse(base: PathBuf, content: &str) -> Self {
        let mut rules = Vec::new();
        for raw in content.lines() {
            let line = raw.strip_suffix('\r').unwrap_or(raw);
            let bytes = line.as_bytes();
            let mut end = bytes.len();
            while end > 0 && bytes[end - 1] == b' ' {
                let mut bs = 0;
                while end - 1 > bs && bytes[end - 2 - bs] == b'\\' {
                    bs += 1;
                }
                if bs % 2 == 1 {
                    break;
                }
                end -= 1;
            }
            let pat = &line[..end];
            if pat.is_empty() || pat.starts_with('#') {
                continue;
            }
            let (negated, pat) = match pat.strip_prefix('!') {
                Some(rest) => (true, rest),
                None => (false, pat),
            };
            if pat.is_empty() {
                continue;
            }
            let (dir_only, pat) = match pat.strip_suffix('/') {
                Some(rest) => (true, rest),
                None => (false, pat),
            };
            if pat.is_empty() {
                continue;
            }
            let (anchored, pat) = if let Some(rest) = pat.strip_prefix('/') {
                (true, rest)
            } else if pat.contains('/') {
                (true, pat)
            } else {
                (false, pat)
            };
            if pat.is_empty() {
                continue;
            }
            rules.push(Rule {
                pattern: pat.to_owned(),
                negated,
                dir_only,
                anchored,
            });
        }
        Self { base, rules }
    }

    /// Returns `Some(true)` if ignored, `Some(false)` if explicitly unignored,
    /// or `None` if no rule in this `.gitignore` matched.
    pub fn matched(&self, path: &Path, is_dir: bool) -> Option<bool> {
        let rel = path.strip_prefix(&self.base).ok()?;
        let rel_s = rel.to_string_lossy();
        if rel_s.is_empty() {
            return None;
        }
        let name = rel_s.rsplit('/').next().unwrap_or(&rel_s);
        for rule in self.rules.iter().rev() {
            if rule.dir_only && !is_dir {
                continue;
            }
            let hit = if rule.anchored {
                match_path(&rule.pattern, &rel_s)
            } else {
                match_segment(&rule.pattern, name)
            };
            if hit {
                return Some(!rule.negated);
            }
        }
        None
    }
}

#[inline]
fn next_seg(s: &str, pos: usize) -> Option<(&str, usize)> {
    if pos >= s.len() {
        return None;
    }
    match memchr::memchr(b'/', &s.as_bytes()[pos..]) {
        Some(rel) => Some((&s[pos..pos + rel], pos + rel + 1)),
        None => Some((&s[pos..], s.len())),
    }
}

fn match_path(pat: &str, text: &str) -> bool {
    let mut pi = 0;
    let mut ti = 0;
    let mut star: Option<(usize, usize)> = None;
    loop {
        if let Some((pseg, pnext)) = next_seg(pat, pi) {
            if pseg == "**" {
                if pnext >= pat.len() {
                    if pi == 0 {
                        return !text.is_empty();
                    }
                    if ti < text.len() {
                        return true;
                    }
                    // Trailing `/**` requires at least one segment; backtrack if possible.
                } else {
                    pi = pnext;
                    star = Some((pi, ti));
                    continue;
                }
            } else if let Some((tseg, tnext)) = next_seg(text, ti) {
                if match_segment(pseg, tseg) {
                    pi = pnext;
                    ti = tnext;
                    continue;
                }
            }
        } else if ti >= text.len() {
            return true;
        }

        if let Some((spi, sti)) = star
            && let Some((_, tnext)) = next_seg(text, sti)
        {
            star = Some((spi, tnext));
            pi = spi;
            ti = tnext;
            continue;
        }
        return false;
    }
}

#[inline]
fn next_char(s: &str, i: usize) -> Option<(char, usize)> {
    let ch = s.get(i..)?.chars().next()?;
    Some((ch, i + ch.len_utf8()))
}

fn match_class(pat: &str, start: usize, ch: char) -> Option<(bool, usize)> {
    // `start` points right after '['
    let bytes = pat.as_bytes();
    let mut i = start;
    if i >= bytes.len() {
        return None;
    }
    let negated = if bytes[i] == b'!' || bytes[i] == b'^' {
        i += 1;
        true
    } else {
        false
    };
    let class_start = i;
    let mut matched = false;
    while i < bytes.len() {
        if bytes[i] == b']' && i > class_start {
            return Some((if negated { !matched } else { matched }, i + 1));
        }
        let (c1, after_c1) = if bytes[i] == b'\\' {
            next_char(pat, i + 1)?
        } else {
            next_char(pat, i)?
        };
        if after_c1 + 1 < bytes.len() && bytes[after_c1] == b'-' && bytes[after_c1 + 1] != b']' {
            let r_start = after_c1 + 1;
            let (c2, after_c2) = if bytes[r_start] == b'\\' {
                next_char(pat, r_start + 1)?
            } else {
                next_char(pat, r_start)?
            };
            if c1 <= ch && ch <= c2 {
                matched = true;
            }
            i = after_c2;
        } else {
            if ch == c1 {
                matched = true;
            }
            i = after_c1;
        }
    }
    None
}

fn match_segment(pat: &str, text: &str) -> bool {
    let pb = pat.as_bytes();
    let mut pi = 0;
    let mut ti = 0;
    let mut star: Option<(usize, usize)> = None;
    loop {
        if pi < pb.len() {
            match pb[pi] {
                b'*' => {
                    pi += 1;
                    star = Some((pi, ti));
                    continue;
                }
                b'?' => {
                    if let Some((_, tnext)) = next_char(text, ti) {
                        pi += 1;
                        ti = tnext;
                        continue;
                    }
                }
                b'[' => {
                    if let Some((tc, tnext)) = next_char(text, ti) {
                        if let Some((ok, pnext)) = match_class(pat, pi + 1, tc) {
                            if ok {
                                pi = pnext;
                                ti = tnext;
                                continue;
                            }
                        } else if tc == '[' {
                            // Unclosed '[' treated as literal '['
                            pi += 1;
                            ti = tnext;
                            continue;
                        }
                    }
                }
                b'\\' => {
                    if let Some((pc, pnext)) = next_char(pat, pi + 1)
                        && let Some((tc, tnext)) = next_char(text, ti)
                        && pc == tc
                    {
                        pi = pnext;
                        ti = tnext;
                        continue;
                    }
                }
                _ => {
                    if let Some((pc, pnext)) = next_char(pat, pi)
                        && let Some((tc, tnext)) = next_char(text, ti)
                        && pc == tc
                    {
                        pi = pnext;
                        ti = tnext;
                        continue;
                    }
                }
            }
        } else if ti == text.len() {
            return true;
        }

        if let Some((spi, sti)) = star
            && let Some((_, tnext)) = next_char(text, sti)
        {
            star = Some((spi, tnext));
            pi = spi;
            ti = tnext;
            continue;
        }
        return false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gi(rules: &str) -> Gitignore {
        Gitignore::parse(PathBuf::from("/repo"), rules)
    }

    #[test]
    fn comments_blanks_escapes_and_trailing_spaces() {
        let g = gi("
# a comment
\\#literal-hash
\\!literal-bang
trailing   
escaped\\ 
");
        assert_eq!(g.matched(Path::new("/repo/# a comment"), false), None);
        assert_eq!(g.matched(Path::new("/repo/#literal-hash"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/!literal-bang"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/trailing"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/trailing   "), false), None);
        assert_eq!(g.matched(Path::new("/repo/escaped "), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/escaped"), false), None);
    }

    #[test]
    fn negation_and_precedence() {
        let g = gi("*.log\n!important.log\n");
        assert_eq!(g.matched(Path::new("/repo/debug.log"), false), Some(true));
        assert_eq!(
            g.matched(Path::new("/repo/sub/debug.log"), false),
            Some(true)
        );
        assert_eq!(
            g.matched(Path::new("/repo/important.log"), false),
            Some(false)
        );
        assert_eq!(g.matched(Path::new("/repo/main.rs"), false), None);
    }

    #[test]
    fn directory_only_and_anchoring() {
        let g = gi("build/\n/rootonly\ndoc/frotz\n");
        assert_eq!(g.matched(Path::new("/repo/build"), true), Some(true));
        assert_eq!(g.matched(Path::new("/repo/build"), false), None);
        assert_eq!(g.matched(Path::new("/repo/a/build"), true), Some(true));
        assert_eq!(g.matched(Path::new("/repo/rootonly"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/sub/rootonly"), false), None);
        assert_eq!(g.matched(Path::new("/repo/doc/frotz"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/a/doc/frotz"), false), None);
    }

    #[test]
    fn globstar_and_wildcards() {
        let g = gi("**/foo\nbar/**\na/**/b\nfile?.txt\n[a-c]*.rs\n[!0-9].txt\n");
        assert_eq!(g.matched(Path::new("/repo/foo"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/x/y/foo"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/bar"), true), None);
        assert_eq!(g.matched(Path::new("/repo/bar/x"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/bar/x/y"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/a/b"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/a/x/b"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/a/x/y/b"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/a/x/c"), false), None);
        assert_eq!(g.matched(Path::new("/repo/file1.txt"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/file12.txt"), false), None);
        assert_eq!(g.matched(Path::new("/repo/beta.rs"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/delta.rs"), false), None);
        assert_eq!(g.matched(Path::new("/repo/a.txt"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/5.txt"), false), None);
    }

    #[test]
    fn unicode_wildcards_and_classes() {
        let g = gi("caf?.py\n[a-z]🦀.rs\n");
        assert_eq!(g.matched(Path::new("/repo/café.py"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/x🦀.rs"), false), Some(true));
        assert_eq!(g.matched(Path::new("/repo/X🦀.rs"), false), None);
    }
}
