//! Files of a Git repository (SY of docs/spec-layout-v2.md), for `cred install`

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};

use crate::app::agent_folder;
use crate::error::{Error, IoContext, Result, fail, fail_hint};
use crate::proxy::agent_can_write;
use crate::sys::{self, overlaps, re, real};
use crate::ui::Message;

/// A checked repository and its ref (SY-01, SY-02)
#[derive(Clone)]
pub struct Source {
    pub url: String,
    pub reference: String,
}

/// The SY-02 problem of repository `v`, if any; messages call it `name`
pub fn repo_problem(v: &str, name: &str) -> Option<Message> {
    let ok = !v.chars().any(char::is_control)
        && (re!("^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$").is_match(v)
            && !v.ends_with("/.")
            && !v.ends_with("/..")
            || re!(r"^(https|ssh)://\S+$").is_match(v)
            || re!(r"^git@[A-Za-z0-9.-]+:\S+$").is_match(v)
            || v.starts_with('/')
            || v.starts_with("~/"));
    (!ok).then(|| {
        (
            format!("{name} '{v}' is invalid"),
            "use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path"
                .into(),
        )
    })
}

/// The SY-01 problem of ref `v`, if any. Only a partial hash is
/// refused here; any other unknown ref fails the fetch
pub fn ref_problem(v: &str, name: &str) -> Option<Message> {
    re!("^[0-9a-f]{7,39}$").is_match(v).then(|| {
        (
            format!("{name} '{v}' looks like a partial commit hash"),
            "use the full 40-character hash".into(),
        )
    })
}

/// The Git URL of a valid repository (SY-02): a shorthand is on GitHub
pub fn git_url(v: &str) -> String {
    if !v.contains(':') && !v.starts_with('/') && !v.starts_with("~/") {
        return format!("https://github.com/{v}.git");
    }
    sys::expand_home(v)
}

/// The first line of file `p` as an absolute path against folder `dir`; with
/// `gitdir` it must start with "gitdir: "
fn git_link(p: &str, gitdir: bool, dir: &str) -> Option<String> {
    let text = sys::read(p).ok()?;
    let line = text.lines().next()?;
    let line = if gitdir {
        line.strip_prefix("gitdir: ")?
    } else {
        line
    };
    let line = line.trim_end();
    if line.is_empty() {
        return None;
    }
    Some(real(&if line.starts_with('/') {
        line.into()
    } else {
        format!("{dir}/{line}")
    }))
}

/// SY-02, AD-75: the folders Git reads for local repo `repo`, found without
/// running Git in it (SY-03): the repo (also a bare one), the target of a .git
/// symlink, the gitdir of a .git file, and the commondir of either
fn repo_git_dirs(repo: &str) -> Vec<String> {
    let r = real(repo);
    let mut dirs = vec![r.clone()];
    let mut g = format!("{r}/.git");
    if sys::is_link(&g) {
        g = real(&g);
        dirs.push(g.clone());
    } else if sys::is_dir(&g) {
        dirs.push(g.clone());
    }
    if sys::is_file(&g) {
        dirs.extend(git_link(&g, true, &r));
    }
    let common: Vec<String> = dirs
        .iter()
        .filter_map(|d| git_link(&format!("{d}/commondir"), false, d))
        .collect();
    dirs.extend(common);
    dirs
}

/// The AD-75 problem of Git URL `url`, if any: a local repo that the agent of
/// project `root` or of another project can write, by its path or by a folder that
/// Git reads for it
pub fn writable_problem(url: &str, root: &str, name: &str) -> Option<Message> {
    if !url.starts_with('/') {
        return None;
    }
    let mounts = [
        real(&format!("{root}/mnt-workspaces")),
        real(&format!("{root}/mnt-home")),
    ];
    // also a link on the way, which the agent can point to another repo
    let writable = agent_can_write(root, url)
        || repo_git_dirs(url)
            .iter()
            .any(|d| mounts.iter().any(|m| overlaps(d, m)) || agent_folder(d).is_some());
    writable.then(|| {
        (
            format!("{name} {url} is writable by the agent"),
            "use a checkout outside mnt-workspaces/ and mnt-home/".into(),
        )
    })
}

/// Checks a repo and its ref, which come from the keys `keys`, for project `root`
pub fn check_source(root: &str, repo: &str, reference: &str, keys: [&str; 2]) -> Result<Source> {
    let problem = repo_problem(repo, keys[0]).or_else(|| ref_problem(reference, keys[1]));
    if let Some(p) = problem {
        return Err(p.into());
    }
    let url = git_url(repo);
    match writable_problem(&url, root, keys[0]) {
        Some(p) => Err(p.into()),
        None => Ok(Source {
            url,
            reference: reference.into(),
        }),
    }
}

/// Git for a fetch (SY-03): never an fsmonitor hook of a source repo; the -c
/// value also reaches the upload-pack that reads a local source
fn git() -> Command {
    let mut c = Command::new("git");
    c.args(["-c", "core.fsmonitor=false"]).stdin(Stdio::null());
    c
}

fn git_in(repo: &Path) -> Command {
    let mut c = git();
    c.arg("-C").arg(repo);
    c
}

/// O54: the last 5 non-blank lines of Git's output, indented by 4 spaces
pub fn git_tail(text: &str) -> String {
    let lines: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
    let last = &lines[lines.len().saturating_sub(5)..];
    last.iter()
        .map(|l| format!("    {l}"))
        .collect::<Vec<_>>()
        .join("\n")
}

struct Fetch<'a> {
    src: &'a Source,
    /// What to do when the source is wrong
    hint: String,
}

impl Fetch<'_> {
    /// SY-05: the error of a failed Git command with its output `git_err`
    fn failed(&self, git_err: &str) -> Error {
        let line = git_err
            .lines()
            .next()
            .filter(|l| !l.is_empty())
            .unwrap_or("git failed");
        Error::Fail {
            msg: format!(
                "cannot fetch {} from {}: {line}",
                self.src.reference, self.src.url
            ),
            hint: Some(self.hint.clone()),
            detail: git_tail(git_err),
        }
    }

    fn run(&self, cmd: Command) -> Result<String> {
        let o = sys::capture(cmd)?;
        if o.code == 0 {
            Ok(o.out)
        } else {
            Err(self.failed(&o.err))
        }
    }

    /// SY-03 step 1: the commit of the ref: a branch, then a tag (peeled), then a
    /// full ref; a 40-hex ref is the commit itself. Also the listed ref name,
    /// empty for a hash
    fn resolve(&self) -> Result<(String, String)> {
        let name = &self.src.reference;
        let mut cmd = git();
        cmd.arg("ls-remote").arg(&self.src.url);
        let out = self.run(cmd)?;
        let refs: HashMap<&str, &str> = out
            .lines()
            .filter_map(|l| l.split_once('\t'))
            .map(|(sha, r)| (r, sha))
            .collect();
        if re!("^[0-9a-f]{40}$").is_match(name) {
            return Ok((name.clone(), String::new()));
        }
        let full = [
            format!("refs/heads/{name}"),
            format!("refs/tags/{name}"),
            name.clone(),
        ]
        .into_iter()
        .find(|r| !name.is_empty() && refs.contains_key(r.as_str()))
        .ok_or_else(|| {
            fail_hint(
                format!("ref '{name}' not found in {}", self.src.url),
                self.hint.clone(),
            )
        })?;
        // an annotated tag is listed twice; <tag>^{} names its commit
        let commit = refs
            .get(format!("{full}^{{}}").as_str())
            .or_else(|| refs.get(full.as_str()));
        let commit = commit.copied().unwrap_or_default().to_string();
        Ok((commit, full))
    }

    /// SY-03 step 2: fetches the commit into the new repo; a server that refuses
    /// a commit no ref names gets a full fetch of the refs
    fn commit(&self, repo: &Path, commit: &str, full_ref: &str) -> Result<()> {
        let mut init = git();
        init.args(["init", "-q", "--bare"]).arg(repo);
        self.run(init)?;
        let mut one = git_in(repo);
        one.args([
            "fetch",
            "-q",
            "--no-tags",
            "--depth",
            "1",
            &self.src.url,
            commit,
        ]);
        let Err(first) = self.run(one) else {
            return Ok(());
        };
        sys::interrupted()?;
        let mut all = git_in(repo);
        all.args(["fetch", "-q", "--no-tags", &self.src.url]);
        all.args([
            "+refs/heads/*:refs/sbx/heads/*",
            "+refs/tags/*:refs/sbx/tags/*",
        ]);
        // such as refs/pull/<n>/head
        let listed = ["", "refs/heads/", "refs/tags/"];
        if !(full_ref.is_empty() || listed[1..].iter().any(|p| full_ref.starts_with(p))) {
            all.arg(format!("+{full_ref}:refs/sbx/target"));
        }
        let mut check = git_in(repo);
        check
            .args(["cat-file", "-e"])
            .arg(format!("{commit}^{{commit}}"));
        // the error of the first try names the commit; report that one
        if self.run(all).is_err() || sys::capture(check)?.code != 0 {
            sys::interrupted()?;
            return Err(first);
        }
        Ok(())
    }

    /// The path and the object of each regular file that ls-tree lists; symlinks and
    /// submodules are left out
    fn blobs(&self, repo: &Path, args: &[&str]) -> Result<Vec<(String, String)>> {
        let mut ls = git_in(repo);
        ls.arg("ls-tree").args(args);
        let out = self.run(ls)?;
        let blob = |entry: &str| {
            let (meta, path) = entry.split_once('\t')?;
            let meta: Vec<&str> = meta.split(' ').collect();
            match meta[..] {
                [mode, "blob", oid] if mode.starts_with("100") => Some((path.into(), oid.into())),
                _ => None,
            }
        };
        Ok(out.split_terminator('\0').filter_map(blob).collect())
    }

    /// Writes an object to the file `target`
    fn save(&self, repo: &Path, path: &str, oid: &str, target: &Path) -> Result<()> {
        let failed = || fail(format!("cannot copy {path} from {}", self.src.url));
        let file = fs::File::create(target).map_err(|_| failed())?;
        let mut cat = git_in(repo);
        cat.args(["cat-file", "blob", oid])
            .stdout(file)
            .stderr(Stdio::null());
        match sys::run(cat)? {
            0 => Ok(()),
            _ => Err(failed()),
        }
    }
}

/// The files directly in the folder `folder` of `src`, by name; none without the folder
pub type Files = BTreeMap<String, Vec<u8>>;

/// Reads the files of some folders; `hint` is for a source that is wrong
pub fn read_folders(src: &Source, hint: String, folders: &[&str]) -> Result<Vec<Files>> {
    if !sys::has("git") {
        return Err(fail("git not found"));
    }
    let f = Fetch { src, hint };
    let work = sys::temp_dir(".sbx-fetch.")
        .tempdir()
        .or_fail("cannot create a temp folder")?;
    let (repo, one) = (work.path().join("repo"), work.path().join("file"));
    let (commit, full_ref) = f.resolve()?;
    f.commit(&repo, &commit, &full_ref)?;
    let read = |folder: &&str| {
        let folder = format!("{folder}/");
        let mut files = Files::new();
        for (path, oid) in f.blobs(&repo, &["-z", &commit, "--", &folder])? {
            f.save(&repo, &path, &oid, &one)?;
            let data = fs::read(&one).or_fail(format!("cannot read {path}"))?;
            files.insert(path[folder.len()..].into(), data);
        }
        Ok(files)
    };
    folders.iter().map(read).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repos_and_refs_are_checked() {
        for ok in ["a/b", "https://h/x", "ssh://h/x", "git@h:x/y", "/x", "~/x"] {
            assert!(repo_problem(ok, "repo").is_none(), "{ok}");
        }
        for bad in ["", "x", "a/..", "http://h/x", "../x", "/x\ty"] {
            assert!(repo_problem(bad, "repo").is_some(), "{bad}");
        }
        assert!(ref_problem("abcdef0", "branch").is_some());
        assert!(ref_problem(&"a".repeat(40), "branch").is_none());
        assert_eq!(git_url("a/b"), "https://github.com/a/b.git");
    }

    #[test]
    fn a_repo_that_the_agent_can_write_is_refused() {
        let d = tempfile::tempdir().unwrap();
        let root = real(d.path().to_str().unwrap());
        let ws = format!("{root}/p/mnt-workspaces/r");
        fs::create_dir_all(format!("{ws}/.git/worktrees/w")).unwrap();
        fs::write(format!("{ws}/.git/worktrees/w/commondir"), "../..\n").unwrap();
        fs::create_dir_all(format!("{root}/w")).unwrap();
        fs::write(
            format!("{root}/w/.git"),
            format!("gitdir: {ws}/.git/worktrees/w\n"),
        )
        .unwrap();
        fs::create_dir_all(format!("{root}/free")).unwrap();
        let p = format!("{root}/p");
        assert!(writable_problem(&ws, &p, "repo").is_some());
        assert!(writable_problem(&format!("{root}/w"), &p, "repo").is_some());
        assert!(writable_problem(&root, &p, "repo").is_some());
        assert!(writable_problem(&format!("{root}/free"), &p, "repo").is_none());
    }
}
