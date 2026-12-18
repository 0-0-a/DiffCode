//! git-flow's branching model (#116), done with plain git: no git-flow tool is needed. Its settings live where the
//! git-flow tool keeps them (`gitflow.branch.*` and `gitflow.prefix.*` in the repository's config), so a repository
//! set up by either is understood by the other.

use std::collections::{HashMap, HashSet};
use std::path::Path;

use crate::git;
use crate::history_edits::{current_branch, is_ancestor};
use crate::lang::l;
use crate::remote::branch_name_problem;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Kind {
    Feature,
    Release,
    Hotfix,
}

impl Kind {
    pub const ALL: [Kind; 3] = [Kind::Feature, Kind::Release, Kind::Hotfix];

    pub fn id(self) -> &'static str {
        match self {
            Kind::Feature => "feature",
            Kind::Release => "release",
            Kind::Hotfix => "hotfix",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GitFlow {
    /// The branch releases are made from ("main"), `gitflow.branch.master`.
    pub production: String,
    /// The branch work comes together on ("develop"), `gitflow.branch.develop`.
    pub development: String,
    pub feature_prefix: String,
    /// Kept for the git-flow tool, which has bugfix and support branches; DiffCode offers neither.
    pub bugfix_prefix: String,
    pub release_prefix: String,
    pub hotfix_prefix: String,
    pub support_prefix: String,
    /// Put before a version to name its tag ("v" makes 1.2.0 into v1.2.0); usually nothing.
    pub tag_prefix: String,
}

impl GitFlow {
    pub fn new(production: &str, development: &str) -> Self {
        GitFlow {
            production: production.to_string(),
            development: development.to_string(),
            feature_prefix: "feature/".into(),
            bugfix_prefix: "bugfix/".into(),
            release_prefix: "release/".into(),
            hotfix_prefix: "hotfix/".into(),
            support_prefix: "support/".into(),
            tag_prefix: String::new(),
        }
    }

    /// The settings in `entries` (keys in lower case, as git gives them); None until both branches are named.
    pub fn from_entries(entries: &HashMap<String, String>) -> Option<Self> {
        let production = entries.get("gitflow.branch.master").filter(|v| !v.is_empty())?;
        let development = entries.get("gitflow.branch.develop").filter(|v| !v.is_empty())?;
        let mut flow = GitFlow::new(production, development);
        flow.apply(entries);
        Some(flow)
    }

    /// Takes the prefixes `entries` has, and leaves the others as they are.
    pub fn apply(&mut self, entries: &HashMap<String, String>) {
        for (key, slot) in [
            ("gitflow.prefix.feature", &mut self.feature_prefix),
            ("gitflow.prefix.bugfix", &mut self.bugfix_prefix),
            ("gitflow.prefix.release", &mut self.release_prefix),
            ("gitflow.prefix.hotfix", &mut self.hotfix_prefix),
            ("gitflow.prefix.support", &mut self.support_prefix),
            ("gitflow.prefix.versiontag", &mut self.tag_prefix),
        ] {
            if let Some(v) = entries.get(key) {
                *slot = v.clone();
            }
        }
    }

    pub fn prefix(&self, kind: Kind) -> &str {
        match kind {
            Kind::Feature => &self.feature_prefix,
            Kind::Release => &self.release_prefix,
            Kind::Hotfix => &self.hotfix_prefix,
        }
    }

    /// Where a kind of branch starts: hotfixes from the production branch, the others from development.
    pub fn base(&self, kind: Kind) -> &str {
        if kind == Kind::Hotfix { &self.production } else { &self.development }
    }

    pub fn branch(&self, kind: Kind, name: &str) -> String {
        format!("{}{name}", self.prefix(kind))
    }

    /// "feature/login" as (Feature, "login"); None for a branch outside the flow.
    pub fn classify(&self, branch: &str) -> Option<(Kind, String)> {
        Kind::ALL.into_iter().find_map(|kind| {
            let prefix = self.prefix(kind);
            (!prefix.is_empty() && branch.len() > prefix.len() && branch.starts_with(prefix)).then(|| (kind, branch[prefix.len()..].to_string()))
        })
    }

    /// The keys the git-flow tool writes, with their values.
    pub fn config_entries(&self) -> Vec<(&'static str, &str)> {
        vec![
            ("gitflow.branch.master", &self.production),
            ("gitflow.branch.develop", &self.development),
            ("gitflow.prefix.feature", &self.feature_prefix),
            ("gitflow.prefix.bugfix", &self.bugfix_prefix),
            ("gitflow.prefix.release", &self.release_prefix),
            ("gitflow.prefix.hotfix", &self.hotfix_prefix),
            ("gitflow.prefix.support", &self.support_prefix),
            ("gitflow.prefix.versiontag", &self.tag_prefix),
        ]
    }
}

/// Why `prefix` cannot start branch names; None when it can.
pub fn prefix_problem(prefix: &str) -> Option<String> {
    let trimmed = prefix.trim_matches(' ');
    if trimmed.is_empty() {
        return Some(l("Type a prefix", "请输入前缀"));
    }
    // "feature/" itself is not a branch name, but "feature/x" must be one.
    branch_name_problem(&format!("{trimmed}x"), &HashSet::new()).map(|_| l("Not a valid prefix", "不是有效的前缀"))
}

/// Why `prefix` cannot start tag names; None when it can (nothing is fine).
pub fn tag_prefix_problem(prefix: &str) -> Option<String> {
    let trimmed = prefix.trim_matches(' ');
    if trimmed.is_empty() {
        return None;
    }
    branch_name_problem(&format!("{trimmed}1"), &HashSet::new()).map(|_| l("Not a valid prefix", "不是有效的前缀"))
}

/// A finish that stopped at a conflict, kept in the repository's config (`diffcode.gitflow.*`) so that finishing
/// again goes on from where it stopped.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Pending {
    pub branch: String,
    pub keep: bool,
    pub tag_message: Option<String>,
}

/// What the repository's config says about git-flow.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct State {
    pub flow: Option<GitFlow>,
    pub pending: Option<Pending>,
    /// Every `gitflow.*` key, for the setup dialog to start from.
    pub entries: HashMap<String, String>,
}

/// What a finish did.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Finish {
    pub branch: String,
    /// The branches it was merged into, in order (the production branch, then development).
    pub merged_into: Vec<String>,
    pub tag: Option<String>,
    pub deleted: bool,
    /// The branch checked out at the end.
    pub ends_on: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum FlowError {
    /// A merge ran into conflicts and waits to be resolved and committed.
    Conflict { branch: String, target: String },
    /// Tracked files with local changes (staged or not) stand in the way.
    LocalChanges(Vec<String>),
    Git(git::Error),
}

impl From<git::Error> for FlowError {
    fn from(e: git::Error) -> Self {
        FlowError::Git(e)
    }
}

impl FlowError {
    pub fn message(&self) -> String {
        match self {
            FlowError::Conflict { branch, target } => {
                crate::lf!("Merging {branch} into {target} stopped at conflicts", "把 {branch} 合并到 {target} 时遇到冲突")
            }
            FlowError::LocalChanges(_) => l("Commit or stash your local changes first", "请先提交或 Stash 本地改动"),
            FlowError::Git(e) => e.message(),
        }
    }
}

fn failure(message: String) -> FlowError {
    FlowError::Git(git::Error::Failed { status: 1, message })
}

/// `git config -z` output: "key\nvalue\0" per entry ("key\0" for a key with no value). Keys come in lower case.
pub fn parse_config_z(data: &[u8]) -> HashMap<String, String> {
    let mut entries = HashMap::new();
    for record in data.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        let text = String::from_utf8_lossy(record);
        match text.split_once('\n') {
            Some((key, value)) => entries.insert(key.to_string(), value.to_string()),
            None => entries.insert(text.into_owned(), String::new()),
        };
    }
    entries
}

/// The git-flow settings, and a finish that stopped half-way, read in one go.
pub fn state(dir: &Path) -> State {
    let data = git::cmd(dir, ["config", "-z", "--get-regexp", r"^(gitflow|diffcode\.gitflow)\."]).ok(&[0, 1]).run().unwrap_or_default();
    let entries = parse_config_z(&data);
    let pending = entries.get("diffcode.gitflow.finishing").filter(|b| !b.is_empty()).map(|branch| Pending {
        branch: branch.clone(),
        keep: entries.get("diffcode.gitflow.keep").is_some_and(|v| v == "true"),
        tag_message: entries.get("diffcode.gitflow.tagmessage").cloned(),
    });
    State {
        flow: GitFlow::from_entries(&entries),
        pending,
        entries: entries.into_iter().filter(|(k, _)| k.starts_with("gitflow.")).collect(),
    }
}

/// What the setup dialog proposes: the settings the repository already has, else the production branch it seems to
/// use (main, master, or the one checked out) and develop.
pub fn suggestion(state: &State, dir: &Path) -> GitFlow {
    if let Some(flow) = &state.flow {
        return flow.clone();
    }
    let out = git::run_string(dir, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]).unwrap_or_default();
    let locals: HashSet<&str> = out.lines().collect();
    let named = |key: &str| state.entries.get(key).filter(|v| !v.is_empty()).cloned();
    let production = named("gitflow.branch.master")
        .or_else(|| ["main", "master"].into_iter().find(|b| locals.contains(b)).map(str::to_string))
        .or_else(|| current_branch(dir))
        .unwrap_or_else(|| "main".into());
    let development = named("gitflow.branch.develop").unwrap_or_else(|| "develop".into());
    let mut flow = GitFlow::new(&production, &development);
    flow.apply(&state.entries);
    flow
}

fn verifies(dir: &Path, name: &str) -> bool {
    git::run(dir, ["rev-parse", "--verify", "--quiet", name]).is_ok()
}

fn branch_exists(dir: &Path, name: &str) -> bool {
    verifies(dir, &format!("refs/heads/{name}"))
}

pub fn tag_exists(dir: &Path, name: &str) -> bool {
    verifies(dir, &format!("refs/tags/{name}"))
}

/// Makes sure a local branch `name` is there: from origin's when there is one (following it), else from `start`.
/// Returns whether it had to be made.
fn ensure_branch(dir: &Path, name: &str, start: Option<&str>) -> Result<bool, FlowError> {
    if branch_exists(dir, name) {
        return Ok(false);
    }
    if verifies(dir, &format!("refs/remotes/origin/{name}")) {
        git::run(dir, ["branch", "--quiet", "--track", name, &format!("origin/{name}")])?;
        return Ok(true);
    }
    let Some(start) = start else {
        return Err(failure(crate::lf!("There is no branch named {name}", "没有名为 {name} 的分支")));
    };
    git::run(dir, ["branch", "--quiet", "--no-track", name, start])?;
    Ok(true)
}

/// Sets the repository up for git-flow as `git flow init` does: writes the settings, and makes the development branch
/// from the production branch when it is not there yet (only here: nothing is pushed). Checks the new development
/// branch out when the production branch was checked out, as git-flow does.
pub fn init(flow: &GitFlow, dir: &Path) -> Result<(), FlowError> {
    if !verifies(dir, "HEAD") {
        return Err(failure(l(
            "The repository has no commits yet: make the first commit, then set up Git Flow.",
            "这个仓库还没有任何提交：先做第一次提交，再初始化 Git Flow。",
        )));
    }
    ensure_branch(dir, &flow.production, None)?;
    let created = ensure_branch(dir, &flow.development, Some(&flow.production))?;
    for (key, value) in flow.config_entries() {
        git::run(dir, ["config", "--local", key, value])?;
    }
    if created && current_branch(dir).as_deref() == Some(flow.production.as_str()) {
        git::run(dir, ["switch", "--quiet", &flow.development])?;
    }
    Ok(())
}

/// Starts a feature, release or hotfix: a branch `<prefix><name>` from where that kind starts, checked out (local
/// changes come along, as with a new branch). Notes where it started, as git-flow does, so that either can finish it.
pub fn start(kind: Kind, name: &str, flow: &GitFlow, dir: &Path) -> Result<String, FlowError> {
    let base = flow.base(kind).to_string();
    if !branch_exists(dir, &base) {
        return Err(failure(crate::lf!("There is no branch named {base}: set up Git Flow again.", "没有名为 {base} 的分支：请重新初始化 Git Flow。")));
    }
    let branch = flow.branch(kind, name);
    git::run(dir, ["switch", "--quiet", "--no-track", "-c", &branch, &base])?;
    let _ = git::run(dir, ["config", "--local", &format!("gitflow.branch.{branch}.base"), &base]);
    Ok(branch)
}

/// The tracked files with local changes, staged or not.
pub fn tracked_changes(dir: &Path) -> Result<Vec<String>, FlowError> {
    let out = git::run_string(dir, ["status", "--porcelain", "--untracked-files=no"])?;
    Ok(out.lines().filter(|l| l.len() > 3).map(|l| l[3..].to_string()).collect())
}

fn merge_in_progress(dir: &Path) -> bool {
    verifies(dir, "MERGE_HEAD")
}

/// Checks `branch` out unless it already is.
fn check_out(dir: &Path, branch: &str) -> Result<(), FlowError> {
    if current_branch(dir).as_deref() != Some(branch) {
        git::run(dir, ["switch", "--quiet", branch])?;
    }
    Ok(())
}

fn remember(dir: &Path, pending: &Pending) {
    let _ = git::run(dir, ["config", "--local", "diffcode.gitflow.finishing", &pending.branch]);
    let _ = git::run(dir, ["config", "--local", "diffcode.gitflow.keep", if pending.keep { "true" } else { "false" }]);
    if let Some(message) = &pending.tag_message {
        let _ = git::run(dir, ["config", "--local", "diffcode.gitflow.tagmessage", message]);
    }
}

/// Drops the note of a finish under way, and the note of where the branch started once it is gone.
fn forget(dir: &Path, branch: &str, gone: bool) {
    let _ = git::run(dir, ["config", "--local", "--remove-section", "diffcode.gitflow"]);
    if gone {
        let _ = git::run(dir, ["config", "--local", "--remove-section", &format!("gitflow.branch.{branch}")]);
    }
}

/// Merges `source` into `target` with a merge commit (`--no-ff`), unless `target` has it already. A conflict stops
/// there, remembered so that finishing again goes on. Returns whether it merged.
fn merge_step(dir: &Path, source: &str, target: &str, pending: &Pending) -> Result<bool, FlowError> {
    if is_ancestor(source, target, dir) {
        return Ok(false);
    }
    check_out(dir, target)?;
    let merged = git::cmd(dir, ["merge", "--no-ff", "--no-edit", source]).env("GIT_EDITOR", "true").env("GIT_MERGE_AUTOEDIT", "no").run();
    if let Err(e) = merged {
        if merge_in_progress(dir) {
            remember(dir, pending);
            return Err(FlowError::Conflict { branch: source.to_string(), target: target.to_string() });
        }
        return Err(e.into());
    }
    Ok(true)
}

/// Finishes a feature, release or hotfix as `git flow … finish` does. A feature is merged into the branch it started
/// from (development); a release or hotfix into the production branch, tagged there with `<tag prefix><name>`, and
/// the tag merged back into development. Then the branch is deleted (unless `keep`) and development is checked out.
/// Every merge makes a merge commit. Steps already done are skipped, so finishing again after a conflict was resolved
/// and committed goes on from there.
pub fn finish(kind: Kind, name: &str, flow: &GitFlow, keep: bool, tag_message: Option<&str>, dir: &Path) -> Result<Finish, FlowError> {
    let branch = flow.branch(kind, name);
    if merge_in_progress(dir) {
        return Err(failure(l("A merge is in progress: resolve its conflicts and commit it first.", "有一个合并还没完成：请先解决冲突并提交。")));
    }
    let changed = tracked_changes(dir)?;
    if !changed.is_empty() {
        return Err(FlowError::LocalChanges(changed));
    }
    if !branch_exists(dir, &branch) {
        forget(dir, &branch, true);
        return Err(failure(crate::lf!("There is no branch named {branch}", "没有名为 {branch} 的分支")));
    }
    let pending = Pending {
        branch: branch.clone(),
        keep,
        tag_message: if kind == Kind::Feature { None } else { tag_message.map(str::to_string) },
    };
    let mut done = Finish { branch: branch.clone(), merged_into: Vec::new(), tag: None, deleted: false, ends_on: flow.development.clone() };
    match kind {
        Kind::Feature => {
            let recorded = git::run_string(dir, ["config", "--get", &format!("gitflow.branch.{branch}.base")]).unwrap_or_default();
            let target = if recorded.trim().is_empty() { flow.development.clone() } else { recorded.trim().to_string() };
            done.ends_on = target.clone();
            if merge_step(dir, &branch, &target, &pending)? {
                done.merged_into.push(target);
            }
        }
        Kind::Release | Kind::Hotfix => {
            if merge_step(dir, &branch, &flow.production, &pending)? {
                done.merged_into.push(flow.production.clone());
            }
            let tag = format!("{}{name}", flow.tag_prefix);
            if !tag_exists(dir, &tag) {
                let fallback = if kind == Kind::Release { format!("Release {name}") } else { format!("Hotfix {name}") };
                let message = tag_message.filter(|m| !m.is_empty()).map(str::to_string).unwrap_or(fallback);
                git::run(dir, ["tag", "-a", &tag, "-m", &message, &flow.production])?;
                done.tag = Some(tag.clone());
            }
            if merge_step(dir, &tag, &flow.development, &pending)? {
                done.merged_into.push(flow.development.clone());
            }
        }
    }
    check_out(dir, &done.ends_on)?;
    if !keep {
        git::run(dir, ["branch", "-d", &branch])?;
        done.deleted = true;
    }
    forget(dir, &branch, !keep);
    Ok(done)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    fn git_in(dir: &Path, args: &[&str]) -> String {
        let out = Command::new("git").args(args).current_dir(dir).output().unwrap();
        assert!(out.status.success(), "git {args:?}: {}", String::from_utf8_lossy(&out.stderr));
        String::from_utf8_lossy(&out.stdout).trim().to_string()
    }

    fn repo() -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        for args in [
            &["init", "-q", "-b", "main"][..],
            &["config", "user.name", "Test Author"],
            &["config", "user.email", "test@example.com"],
            &["config", "commit.gpgsign", "false"],
            &["config", "tag.gpgsign", "false"],
        ] {
            git_in(root, args);
        }
        commit(root, "app.txt", "one\ntwo\nthree\n", "first");
        dir
    }

    fn commit(root: &Path, path: &str, text: &str, message: &str) {
        std::fs::write(root.join(path), text).unwrap();
        git_in(root, &["add", "-A"]);
        git_in(root, &["commit", "-q", "-m", message]);
    }

    fn head_branch(root: &Path) -> String {
        git_in(root, &["symbolic-ref", "--short", "HEAD"])
    }

    fn branches(root: &Path) -> Vec<String> {
        git_in(root, &["for-each-ref", "--format=%(refname:short)", "refs/heads"]).lines().map(str::to_string).collect()
    }

    fn parents(root: &Path, revision: &str) -> usize {
        git_in(root, &["rev-list", "--parents", "-n", "1", revision]).split_whitespace().count() - 1
    }

    #[test]
    fn setting_up_writes_what_git_flow_writes_and_makes_the_development_branch() {
        let dir = repo();
        let root = dir.path();
        let before = state(root);
        assert!(before.flow.is_none());
        let mut flow = suggestion(&before, root);
        assert_eq!((flow.production.as_str(), flow.development.as_str()), ("main", "develop"));
        flow.tag_prefix = "v".into();
        init(&flow, root).unwrap();
        for (key, value) in [
            ("gitflow.branch.master", "main"),
            ("gitflow.branch.develop", "develop"),
            ("gitflow.prefix.feature", "feature/"),
            ("gitflow.prefix.bugfix", "bugfix/"),
            ("gitflow.prefix.release", "release/"),
            ("gitflow.prefix.hotfix", "hotfix/"),
            ("gitflow.prefix.support", "support/"),
            ("gitflow.prefix.versiontag", "v"),
        ] {
            assert_eq!(git_in(root, &["config", key]), value, "{key}");
        }
        assert_eq!(branches(root), ["develop", "main"]);
        assert_eq!(git_in(root, &["rev-parse", "develop"]), git_in(root, &["rev-parse", "main"]));
        assert_eq!(head_branch(root), "develop", "checked out, as git-flow does");
        assert_eq!(state(root).flow, Some(flow));
    }

    #[test]
    fn settings_the_git_flow_tool_wrote_are_read() {
        let dir = repo();
        let root = dir.path();
        for (key, value) in [
            ("gitflow.branch.master", "main"),
            ("gitflow.branch.develop", "dev"),
            ("gitflow.prefix.feature", "feat/"),
            ("gitflow.prefix.bugfix", "bugfix/"),
            ("gitflow.prefix.release", "rel/"),
            ("gitflow.prefix.hotfix", "fix/"),
            ("gitflow.prefix.support", "support/"),
            ("gitflow.prefix.versiontag", ""),
        ] {
            git_in(root, &["config", key, value]);
        }
        let read = state(root);
        let flow = read.flow.clone().unwrap();
        assert_eq!(flow.development, "dev");
        assert_eq!((flow.feature_prefix.as_str(), flow.release_prefix.as_str(), flow.hotfix_prefix.as_str()), ("feat/", "rel/", "fix/"));
        assert_eq!(flow.tag_prefix, "");
        assert_eq!(suggestion(&read, root), flow, "the dialog starts from them");
        assert_eq!(flow.classify("feat/login"), Some((Kind::Feature, "login".into())));
        assert_eq!(flow.classify("rel/1.2"), Some((Kind::Release, "1.2".into())));
        assert_eq!(flow.classify("main"), None);
        assert_eq!(flow.classify("feat/"), None);
    }

    #[test]
    fn a_feature_is_merged_into_development_and_its_branch_deleted() {
        let dir = repo();
        let root = dir.path();
        let flow = GitFlow::new("main", "develop");
        init(&flow, root).unwrap();
        assert_eq!(start(Kind::Feature, "login", &flow, root).unwrap(), "feature/login");
        assert_eq!(head_branch(root), "feature/login");
        assert_eq!(git_in(root, &["config", "gitflow.branch.feature/login.base"]), "develop");
        commit(root, "login.txt", "form\n", "Add the login form");

        let done = finish(Kind::Feature, "login", &flow, false, None, root).unwrap();
        assert_eq!(done.merged_into, ["develop"]);
        assert!(done.deleted);
        assert_eq!(done.tag, None);
        assert_eq!(head_branch(root), "develop");
        assert_eq!(parents(root, "develop"), 2, "a merge commit, even where a fast-forward would do");
        assert_eq!(git_in(root, &["log", "-1", "--format=%s", "develop"]), "Merge branch 'feature/login' into develop");
        assert_eq!(branches(root), ["develop", "main"]);
        assert!(!state(root).entries.contains_key("gitflow.branch.feature/login.base"));
    }

    #[test]
    fn a_kept_feature_branch_stays() {
        let dir = repo();
        let root = dir.path();
        let flow = GitFlow::new("main", "develop");
        init(&flow, root).unwrap();
        start(Kind::Feature, "cart", &flow, root).unwrap();
        commit(root, "cart.txt", "items\n", "Add the cart");
        let done = finish(Kind::Feature, "cart", &flow, true, None, root).unwrap();
        assert!(!done.deleted);
        assert_eq!(branches(root), ["develop", "feature/cart", "main"]);
        assert_eq!(head_branch(root), "develop");
    }

    #[test]
    fn a_release_is_merged_tagged_and_merged_back() {
        let dir = repo();
        let root = dir.path();
        let mut flow = GitFlow::new("main", "develop");
        flow.tag_prefix = "v".into();
        init(&flow, root).unwrap();
        commit(root, "feature.txt", "new\n", "Work on develop");
        start(Kind::Release, "1.0.0", &flow, root).unwrap();
        commit(root, "version.txt", "1.0.0\n", "Bump the version");

        let done = finish(Kind::Release, "1.0.0", &flow, false, Some("First release"), root).unwrap();
        assert_eq!(done.merged_into, ["main", "develop"]);
        assert_eq!(done.tag.as_deref(), Some("v1.0.0"));
        assert!(done.deleted);
        assert_eq!(head_branch(root), "develop");
        assert_eq!(git_in(root, &["cat-file", "-t", "v1.0.0"]), "tag", "annotated");
        assert_eq!(git_in(root, &["tag", "-l", "--format=%(contents:subject)", "v1.0.0"]), "First release");
        assert_eq!(git_in(root, &["rev-parse", "v1.0.0^{commit}"]), git_in(root, &["rev-parse", "main"]));
        assert_eq!(parents(root, "main"), 2);
        assert_eq!(git_in(root, &["log", "-1", "--format=%s", "develop"]), "Merge tag 'v1.0.0' into develop");
        assert_eq!(git_in(root, &["show", "develop:version.txt"]), "1.0.0");
        assert_eq!(branches(root), ["develop", "main"]);
    }

    #[test]
    fn a_hotfix_starts_from_production_and_comes_back_to_development() {
        let dir = repo();
        let root = dir.path();
        let flow = GitFlow::new("main", "develop");
        init(&flow, root).unwrap();
        commit(root, "next.txt", "later\n", "Work for the next release");
        start(Kind::Hotfix, "1.0.1", &flow, root).unwrap();
        assert_eq!(git_in(root, &["rev-parse", "HEAD"]), git_in(root, &["rev-parse", "main"]), "from main, not develop");
        commit(root, "app.txt", "one\nTWO\nthree\n", "Fix two");

        let done = finish(Kind::Hotfix, "1.0.1", &flow, false, None, root).unwrap();
        assert_eq!(done.merged_into, ["main", "develop"]);
        assert_eq!(done.tag.as_deref(), Some("1.0.1"));
        assert_eq!(git_in(root, &["tag", "-l", "--format=%(contents:subject)", "1.0.1"]), "Hotfix 1.0.1", "the default message");
        assert_eq!(git_in(root, &["show", "develop:app.txt"]), "one\nTWO\nthree");
        assert_eq!(git_in(root, &["show", "develop:next.txt"]), "later", "develop keeps its own work");
        assert!(!git_in(root, &["ls-tree", "--name-only", "main"]).lines().any(|l| l == "next.txt"), "main does not get it");
    }

    #[test]
    fn a_conflict_stops_the_finish_and_finishing_again_goes_on() {
        let dir = repo();
        let root = dir.path();
        let flow = GitFlow::new("main", "develop");
        init(&flow, root).unwrap();
        start(Kind::Feature, "two", &flow, root).unwrap();
        commit(root, "app.txt", "one\nfeature two\nthree\n", "Change two on the feature");
        git_in(root, &["switch", "-q", "develop"]);
        commit(root, "app.txt", "one\ndevelop two\nthree\n", "Change two on develop");
        git_in(root, &["switch", "-q", "feature/two"]);

        let stopped = finish(Kind::Feature, "two", &flow, false, None, root).unwrap_err();
        assert_eq!(stopped, FlowError::Conflict { branch: "feature/two".into(), target: "develop".into() });
        assert_eq!(head_branch(root), "develop", "the merge waits on develop");
        assert!(merge_in_progress(root));
        assert_eq!(state(root).pending, Some(Pending { branch: "feature/two".into(), keep: false, tag_message: None }));
        // Finishing while the merge waits says so, and leaves it as it is.
        assert!(matches!(finish(Kind::Feature, "two", &flow, false, None, root), Err(FlowError::Git(_))));
        assert!(merge_in_progress(root));

        std::fs::write(root.join("app.txt"), "one\nboth twos\nthree\n").unwrap();
        git_in(root, &["add", "app.txt"]);
        git_in(root, &["-c", "core.editor=true", "commit", "-q", "--no-edit"]);
        let done = finish(Kind::Feature, "two", &flow, false, None, root).unwrap();
        assert!(done.merged_into.is_empty(), "merged already, by the commit");
        assert!(done.deleted);
        assert_eq!(branches(root), ["develop", "main"]);
        assert_eq!(state(root).pending, None);
    }

    #[test]
    fn local_changes_to_tracked_files_stop_a_finish() {
        let dir = repo();
        let root = dir.path();
        let flow = GitFlow::new("main", "develop");
        init(&flow, root).unwrap();
        start(Kind::Feature, "notes", &flow, root).unwrap();
        commit(root, "notes.txt", "a\n", "Add notes");
        std::fs::write(root.join("app.txt"), "changed\n").unwrap();
        std::fs::write(root.join("scratch.txt"), "untracked\n").unwrap();
        let refused = finish(Kind::Feature, "notes", &flow, false, None, root).unwrap_err();
        assert_eq!(refused, FlowError::LocalChanges(vec!["app.txt".into()]), "new files that are not tracked do not count");
        assert_eq!(head_branch(root), "feature/notes", "nothing was done");
        git_in(root, &["checkout", "--", "app.txt"]);
        assert_eq!(finish(Kind::Feature, "notes", &flow, false, None, root).unwrap().merged_into, ["develop"]);
    }

    #[test]
    fn config_output_is_read_with_empty_values() {
        let read = parse_config_z(b"gitflow.branch.master\nmain\0gitflow.prefix.versiontag\n\0diffcode.gitflow.keep\ntrue\0flag\0");
        let expected: HashMap<String, String> =
            [("gitflow.branch.master", "main"), ("gitflow.prefix.versiontag", ""), ("diffcode.gitflow.keep", "true"), ("flag", "")]
                .into_iter()
                .map(|(k, v)| (k.to_string(), v.to_string()))
                .collect();
        assert_eq!(read, expected);
        assert_eq!(prefix_problem("feature/"), None);
        assert!(prefix_problem("").is_some());
        assert!(prefix_problem("a b/").is_some());
        assert_eq!(tag_prefix_problem(""), None);
        assert_eq!(tag_prefix_problem("v"), None);
    }
}
