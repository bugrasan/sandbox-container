//! The base snapshot sbx-base/ and its MANIFEST (MF, SY of
//! docs/spec-layout-v2.md), and its fetch with Git

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::app::{App, agent_folder, prog};
use crate::config::DEFAULT_BASE_REPO;
use crate::error::{Error, IoContext, Result, fail, fail_hint};
use crate::proxy::agent_can_write;
use crate::sys::{self, VERSION, overlaps, re, real};
use crate::ui::Message;

/// Names that are never base files and never shadows (LY-04)
const RESERVED: [&str; 5] = ["MANIFEST", "SHADOWS", "IMAGES.lock", ".ancestor", "images"];

/// True when `n` may name a base file: one plain name, not reserved
pub fn plain_name(n: &str) -> bool {
    !["", ".", ".."].contains(&n) && !n.contains(['/', '\t', '\n']) && !RESERVED.contains(&n)
}

/// True for a file path below images/ (MF-01, LY-02): in MANIFEST, but never a
/// base file, so never shadowed or resolved
pub fn image_path(p: &str) -> bool {
    p.strip_prefix("images/").is_some_and(|rest| {
        !p.contains(['\t', '\n']) && rest.split('/').all(|c| !["", ".", ".."].contains(&c))
    })
}

pub fn is_sha256(s: &str) -> bool {
    re!("^[0-9a-f]{64}$").is_match(s)
}

/// MF-01
#[derive(Default, Clone, PartialEq, Eq, Debug)]
pub struct Manifest {
    pub version: String,
    pub source: String,
    pub reference: String,
    pub commit: String,
    /// Path to SHA-256
    pub files: BTreeMap<String, String>,
}

impl Manifest {
    /// Reads the text of a MANIFEST that messages call `label` (MF-01, MF-02).
    /// The format is checked first, as a newer one may change everything else
    pub fn parse(text: &str, label: &str) -> Result<Self, Message> {
        let mut records: HashMap<&str, &str> = HashMap::new();
        let mut m = Manifest::default();
        let mut err = None;
        for line in text
            .lines()
            .filter(|l| !l.is_empty() && !l.starts_with('#'))
        {
            let mut f = line.splitn(3, '\t');
            let (rec, a, b) = (
                f.next().unwrap_or(""),
                f.next().unwrap_or(""),
                f.next().unwrap_or(""),
            );
            match rec {
                "file" if !is_sha256(a) || !(plain_name(b) || image_path(b)) => {
                    err.get_or_insert(format!("{label} has an invalid file record: {line}"));
                }
                "file" => {
                    if m.files.insert(b.into(), a.into()).is_some() {
                        err.get_or_insert(format!("{label} lists the file {b} twice"));
                    }
                }
                "format" | "version" | "source" | "ref" | "commit" => {
                    if records.insert(rec, a).is_some() {
                        err.get_or_insert(format!("{label} lists {rec} twice"));
                    }
                }
                _ => {}
            }
        }
        let fix = format!("run '{} update --base'", prog());
        let format = records.get("format").copied().unwrap_or_default();
        if format.is_empty() {
            return Err((format!("{label} has no format record"), fix));
        }
        if !re!("^[0-9]+$").is_match(format) {
            return Err((format!("{label} has an invalid format '{format}'"), fix));
        }
        if format.trim_start_matches('0') != "1" {
            return Err((
                format!("{label} has format {format}; this sbxctr.sh supports 1"),
                "install a newer sbxctr.sh".into(),
            ));
        }
        if let Some(e) = err {
            return Err((e, fix));
        }
        for r in ["version", "commit", "source"] {
            if !records.contains_key(r) {
                return Err((format!("{label} has no {r} record"), fix));
            }
        }
        let get = |r: &str| records.get(r).copied().unwrap_or_default().to_string();
        m.version = get("version");
        m.source = get("source");
        m.reference = get("ref");
        m.commit = get("commit");
        Ok(m)
    }

    fn text(&self) -> String {
        let mut t = format!(
            "# sbxctr base manifest\nformat\t1\nversion\t{}\nsource\t{}\nref\t{}\ncommit\t{}\n",
            self.version, self.source, self.reference, self.commit
        );
        for (path, hash) in &self.files {
            t += &format!("file\t{hash}\t{path}\n");
        }
        t
    }
}

/// A checked base_repo and base_ref (SY-01, SY-02)
#[derive(Clone)]
pub struct Source {
    pub url: String,
    pub reference: String,
}

/// The SY-02 problem of base_repo value `v`, if any; messages call it `name`
pub fn repo_problem(v: &str, name: &str) -> Option<Message> {
    // a tab or newline would break the source record of MANIFEST (MF-01)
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

/// The SY-01 problem of base_ref value `v`, if any. Only a partial hash is
/// refused here; any other unknown ref fails the fetch
pub fn ref_problem(v: &str, name: &str) -> Option<Message> {
    re!("^[0-9a-f]{7,39}$").is_match(v).then(|| {
        (
            format!("{name} '{v}' looks like a partial commit hash"),
            "use the full 40-character hash".into(),
        )
    })
}

/// The Git URL of a valid base_repo value (SY-02): a shorthand is on GitHub
pub fn base_url(v: &str) -> String {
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

/// The AD-75 problem of base URL `url`, if any: a local repo that the agent of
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
    let url = base_url(repo);
    match writable_problem(&url, root, keys[0]) {
        Some(p) => Err(p.into()),
        None => Ok(Source {
            url,
            reference: reference.into(),
        }),
    }
}

impl App {
    /// The MANIFEST of sbx-base/ (CM-02, MF-02)
    pub fn manifest(&self) -> Result<Manifest> {
        Ok(self.read_manifest()?)
    }

    pub fn read_manifest(&self) -> Result<Manifest, Message> {
        let text = sys::read(&format!("{}/MANIFEST", self.base_dir()))
            .map_err(|e| (e.to_string(), self.update_base()))?;
        Manifest::parse(&text, "sbx-base/MANIFEST")
    }

    /// The base files in sbx-base/: the regular files directly in it, without
    /// MANIFEST, sorted
    pub fn base_files(&self) -> Vec<String> {
        let d = self.base_dir();
        sys::names(&d)
            .into_iter()
            .filter(|n| n != "MANIFEST")
            .filter(|n| fs::symlink_metadata(format!("{d}/{n}")).is_ok_and(|m| m.is_file()))
            .collect()
    }

    pub fn base_source(&self) -> Result<Source> {
        check_source(
            &self.root,
            &self.setting("project", "base_repo"),
            &self.setting("project", "base_ref"),
            ["base_repo", "base_ref"],
        )
    }

    /// MF-06: how the base version differs from that of sbxctr, with the step to
    /// take; nothing when they match or have no order, as only a release tag of
    /// the default repo has the numbers of sbxctr
    pub fn base_version_problem(&self, m: &Manifest) -> Option<Message> {
        let have = sys::release_number(&VERSION)?;
        let number = m.version.strip_prefix('v').unwrap_or(&m.version);
        if m.source != base_url(DEFAULT_BASE_REPO) || sys::release_tag(number) != m.version {
            return None;
        }
        let base = sys::release_number(number)?;
        let mut fix = self.update_base();
        if base > have {
            let msg = format!("{} is newer than sbxctr {}", m.version, *VERSION);
            return Some((msg, "install a newer sbxctr".into()));
        }
        if base == have {
            return None;
        }
        // update fetches base_ref, so another ref would keep the old version
        let tag = sys::release_tag(&VERSION);
        if self.setting("project", "base_ref") != tag {
            fix = format!("set base_ref = \"{tag}\" or remove it, then {fix}");
        }
        let msg = format!("{} is older than sbxctr {}", m.version, *VERSION);
        Some((msg, fix))
    }
}

// --- fetch ---

/// A fetched snapshot in a temp folder of the project, removed when dropped
pub struct Snapshot {
    pub manifest: Manifest,
    /// The new files, until `install` moves them
    files: TempFolder,
}

/// A temp folder that may hold read-only folders, which TempDir cannot remove
struct TempFolder(PathBuf);

impl TempFolder {
    fn new(root: &str, prefix: &str) -> Result<Self> {
        sys::temp_dir(prefix)
            .tempdir_in(root)
            .map(|d| TempFolder(d.keep()))
            .map_err(|_| fail(format!("cannot create a temp folder in {root}")))
    }
}

impl Drop for TempFolder {
    fn drop(&mut self) {
        sys::remove_tree(&self.0);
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

/// HN-05
fn base_hint(root: &str) -> String {
    format!(
        "check base_repo and base_ref in {root}/sbxctr.toml (or --base-repo and --base-ref of init), then run '{} update'\n  \
         # a local checkout works as well:\n  \
         # base_repo = \"/path/to/sandbox-container\"\n  \
         # base_ref = \"<branch>\"",
        prog()
    )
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

    /// SY-03 step 1, MF-03: the commit and the version of the ref: a branch,
    /// then a tag (peeled), then a full ref; a 40-hex ref is the commit itself.
    /// Also the listed ref name, empty for a hash
    fn resolve(&self) -> Result<(String, String, String)> {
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
            return Ok((name.clone(), name[..7].into(), String::new()));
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
        let short = commit.get(..7).unwrap_or_default();
        // a full ref gets the version of the branch or tag it names
        let version = if let Some(tag) = full.strip_prefix("refs/tags/") {
            tag.to_string()
        } else {
            format!(
                "{}+{short}",
                full.strip_prefix("refs/heads/").unwrap_or(&full)
            )
        };
        Ok((commit, version, full))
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

    /// SY-03 step 3, LY-02: copies the regular files directly in sbx-base/ and
    /// those of the tree images/; symlinks, submodules, and names that MANIFEST
    /// cannot hold are skipped
    fn copy(&self, repo: &Path, commit: &str, dir: &Path) -> Result<BTreeMap<String, String>> {
        let mut files = BTreeMap::new();
        let trees: [&[&str]; 2] = [
            &["-z", commit, "--", "sbx-base/"],
            &["-r", "-z", commit, "--", "images/"],
        ];
        for args in trees {
            for (path, oid) in self.blobs(repo, args)? {
                let dest = path.strip_prefix("sbx-base/").unwrap_or(&path);
                let wanted = match dest == path {
                    true => image_path(dest),
                    false => plain_name(dest),
                };
                if !wanted {
                    continue;
                }
                let target = dir.join(dest);
                target
                    .parent()
                    .map(fs::create_dir_all)
                    .transpose()
                    .map_err(|_| fail(format!("cannot copy {path} from {}", self.src.url)))?;
                self.save(repo, &path, &oid, &target)?;
                files.insert(dest.to_string(), sys::sha256(&target.to_string_lossy())?);
            }
        }
        Ok(files)
    }
}

/// Builds the new snapshot of `src` in a temp folder of project `root` (SY-03 to
/// SY-06): files, MANIFEST, and the modes of LY-06; sbx-base/ is not touched
pub fn fetch(root: &str, src: &Source) -> Result<Snapshot> {
    if !sys::has("git") {
        return Err(fail("git not found"));
    }
    let f = Fetch {
        src,
        hint: base_hint(root),
    };
    let work = TempFolder::new(root, ".sbx-fetch.")?;
    let new = TempFolder::new(root, ".sbx-base.new.")?;
    let repo = work.0.join("repo");
    let (commit, version, full_ref) = f.resolve()?;
    f.commit(&repo, &commit, &full_ref)?;
    let files = f.copy(&repo, &commit, &new.0)?;
    // MF-05: a snapshot without base files would leave up nothing to run
    if files.keys().all(|p| p.starts_with("images/")) {
        return Err(fail_hint(
            format!(
                "base snapshot check failed: no base files in {} at {}",
                src.url, src.reference
            ),
            f.hint,
        ));
    }
    let manifest = Manifest {
        version,
        source: src.url.clone(),
        reference: src.reference.clone(),
        commit,
        files,
    };
    fs::write(new.0.join("MANIFEST"), manifest.text())
        .map_err(|_| fail("cannot write the new MANIFEST"))?;
    lock_modes(&new.0).or_fail("cannot set the modes of the new snapshot")?;
    Ok(Snapshot {
        manifest,
        files: new,
    })
}

/// The files directly in the folder `folder` of `src`, by name; none without the folder
pub type Files = BTreeMap<String, Vec<u8>>;

/// Reads the files of some folders; `hint` is for a source that is wrong
pub fn read_folders(src: &Source, hint: String, folders: &[&str]) -> Result<Vec<Files>> {
    if !sys::has("git") {
        return Err(fail("git not found"));
    }
    let f = Fetch { src, hint };
    let work = TempFolder::new(&std::env::temp_dir().to_string_lossy(), ".sbx-fetch.")?;
    let (repo, one) = (work.0.join("repo"), work.0.join("file"));
    let (commit, _, full_ref) = f.resolve()?;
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

/// LY-06: files 0444, folders 0555
fn lock_modes(dir: &Path) -> std::io::Result<()> {
    for e in fs::read_dir(dir)? {
        let p = e?.path();
        if p.is_dir() {
            lock_modes(&p)?
        } else {
            sys::chmod(&p, 0o444)?
        }
    }
    sys::chmod(dir, 0o555)
}

impl Snapshot {
    /// The folder of the new files
    pub fn dir(&self) -> String {
        self.files.0.to_string_lossy().into_owned()
    }

    /// Replaces sbx-base/ by two renames in the root, then removes the old
    /// snapshot (SY-06)
    pub fn install(self, root: &str) -> Result<Manifest> {
        let base = format!("{root}/sbx-base");
        let old = format!("{root}/.sbx-base.old.{}", std::process::id());
        let had = sys::exists(&base);
        if had {
            fs::rename(&base, &old).map_err(|_| fail(format!("cannot move {base} away")))?;
        }
        if fs::rename(&self.files.0, &base).is_err() {
            if had {
                let _ = fs::rename(&old, &base);
            }
            return Err(fail(format!("cannot move the new snapshot to {base}")));
        }
        if had {
            sys::remove_tree(&old);
        }
        Ok(self.manifest)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HASH: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

    #[test]
    fn a_manifest_reads_back() {
        let m = Manifest {
            version: "v8".into(),
            source: "/base.git".into(),
            reference: "v8".into(),
            commit: "c".repeat(40),
            files: BTreeMap::from([
                ("images/a/VERSION".into(), HASH.into()),
                ("squid.conf".into(), HASH.into()),
            ]),
        };
        assert_eq!(Manifest::parse(&m.text(), "M").unwrap(), m);
        let twice = format!("{}file\t{HASH}\tsquid.conf\n", m.text());
        assert_eq!(
            Manifest::parse(&twice, "M").unwrap_err().0,
            "M lists the file squid.conf twice"
        );
        assert!(Manifest::parse(&m.text().replace("format\t1", "format\t2"), "M").is_err());
        assert!(Manifest::parse(&format!("format\t1\nfile\t{HASH}\t../x\n"), "M").is_err());
    }

    #[test]
    fn repos_and_refs_are_checked() {
        for ok in ["a/b", "https://h/x", "ssh://h/x", "git@h:x/y", "/x", "~/x"] {
            assert!(repo_problem(ok, "base_repo").is_none(), "{ok}");
        }
        for bad in ["", "x", "a/..", "http://h/x", "../x", "/x\ty"] {
            assert!(repo_problem(bad, "base_repo").is_some(), "{bad}");
        }
        assert!(ref_problem("abcdef0", "base_ref").is_some());
        assert!(ref_problem(&"a".repeat(40), "base_ref").is_none());
        assert_eq!(base_url("a/b"), "https://github.com/a/b.git");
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
        assert!(writable_problem(&ws, &p, "base_repo").is_some());
        assert!(writable_problem(&format!("{root}/w"), &p, "base_repo").is_some());
        assert!(writable_problem(&root, &p, "base_repo").is_some());
        assert!(writable_problem(&format!("{root}/free"), &p, "base_repo").is_none());
    }
}
