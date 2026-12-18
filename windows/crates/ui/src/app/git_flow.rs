//! Git Flow (#116): setting a repository up for git-flow, and starting and finishing features, releases and hotfixes,
//! with plain git. Nothing is pushed; after a finish the toast offers the push. Find Action lists them as "Git Flow: …".

use std::collections::HashSet;

use super::dialog::{DialogOption, DialogRequest, DialogStyle};
use super::project::ProjectId;
use super::App;
use crate::core::git::{ChangeKind, FileChange};
use crate::core::git_flow::{self, FlowError, GitFlow, Kind, State};
use crate::core::history::{self, RefKind};
use crate::core::lang::l;
use crate::core::lf;
use crate::core::remote::{self, RepoOperation};
use crate::icons::Icon;

pub fn start_title(kind: Kind) -> String {
    match kind {
        Kind::Feature => l("Start Feature…", "开始功能…"),
        Kind::Release => l("Start Release…", "开始发布…"),
        Kind::Hotfix => l("Start Hotfix…", "开始热修复…"),
    }
}

pub fn finish_title(kind: Kind) -> String {
    match kind {
        Kind::Feature => l("Finish Feature…", "完成功能…"),
        Kind::Release => l("Finish Release…", "完成发布…"),
        Kind::Hotfix => l("Finish Hotfix…", "完成热修复…"),
    }
}

fn noun(kind: Kind) -> String {
    match kind {
        Kind::Feature => l("feature", "功能"),
        Kind::Release => l("release", "发布"),
        Kind::Hotfix => l("hotfix", "热修复"),
    }
}

/// "Merged feature/login into develop · deleted feature/login · on develop".
pub fn finish_summary(finish: &git_flow::Finish) -> String {
    let branch = &finish.branch;
    let mut parts = Vec::new();
    if finish.merged_into.is_empty() {
        parts.push(lf!("Finished {branch}", "已完成 {branch}"));
    } else {
        let targets = finish.merged_into.join(&l(" and ", " 和 "));
        parts.push(lf!("Merged {branch} into {targets}", "已将 {branch} 合并到 {targets}"));
    }
    if let Some(tag) = &finish.tag {
        parts.push(lf!("tagged {tag}", "打上标签 {tag}"));
    }
    if finish.deleted {
        parts.push(lf!("deleted {branch}", "已删除 {branch}"));
    }
    let ends_on = &finish.ends_on;
    parts.push(lf!("on {ends_on}", "当前在 {ends_on}"));
    parts.join(" · ")
}

impl App {
    /// Reads the settings, then goes on with them; offers to set Git Flow up when it is not.
    fn with_git_flow(&mut self, id: ProjectId, then: impl FnOnce(&mut App, State, GitFlow) + 'static) {
        let Some(p) = self.project(id) else { return };
        let (url, name) = (p.url.clone(), p.name.clone());
        self.jobs.spawn(
            move || git_flow::state(&url),
            move |app: &mut App, state: State| match state.flow.clone() {
                Some(flow) => then(app, state, flow),
                None => {
                    let request = DialogRequest::new(
                        DialogStyle::Info,
                        Icon::BranchFork,
                        lf!("Git Flow is not set up in {name}", "{name} 还没有初始化 Git Flow"),
                        l("Initialize…", "初始化…"),
                    )
                    .message(l("Name the production and development branches and the prefixes first.", "先指定正式发布分支、开发分支和分支前缀。"))
                    .confirm(move |app| app.init_git_flow_in(id));
                    app.ask(request);
                }
            },
        );
    }

    // MARK: Initialize

    pub fn init_git_flow(&mut self) {
        if let Some(id) = self.selected {
            self.init_git_flow_in(id);
        }
    }

    /// Asks for the branches and prefixes (filled in from what the repository already has), then sets it up.
    pub fn init_git_flow_in(&mut self, id: ProjectId) {
        let Some(url) = self.project(id).map(|p| p.url.clone()) else { return };
        self.jobs.spawn(
            move || {
                let state = git_flow::state(&url);
                let flow = git_flow::suggestion(&state, &url);
                (state.flow.is_some(), flow)
            },
            move |app: &mut App, (set_up, flow): (bool, GitFlow)| {
                let branch_problem = |name: &str| remote::branch_name_problem(name, &HashSet::new());
                let production = flow.production.clone();
                let (title, confirm) = if set_up {
                    (l("Git Flow settings", "Git Flow 设置"), l("Save", "保存"))
                } else {
                    (l("Initialize Git Flow", "初始化 Git Flow"), l("Initialize", "初始化"))
                };
                let none = l("none", "无");
                let request = DialogRequest::new(DialogStyle::Info, Icon::BranchFork, title, confirm)
                    .message(l(
                        "Saved in the repository's config, as the git-flow tool saves them. A missing development branch is made from the production branch, locally only.",
                        "保存在仓库配置里，和 git-flow 工具用的是同一套设置。开发分支不存在时从正式发布分支创建，只在本地，不会推送。",
                    ))
                    .with_two_inputs(
                        (&l("Production branch", "正式发布分支"), "main", &flow.production),
                        (&l("Development branch", "开发分支"), "develop", &flow.development),
                        branch_problem,
                        move |name| {
                            branch_problem(name).or_else(|| (name == production).then(|| l("Use another branch than the production one", "不能和正式发布分支相同")))
                        },
                    )
                    .with_more_input((&l("Feature branch prefix", "功能分支前缀"), "feature/", &flow.feature_prefix), git_flow::prefix_problem)
                    .with_more_input((&l("Release branch prefix", "发布分支前缀"), "release/", &flow.release_prefix), git_flow::prefix_problem)
                    .with_more_input((&l("Hotfix branch prefix", "热修复分支前缀"), "hotfix/", &flow.hotfix_prefix), git_flow::prefix_problem)
                    .with_more_input((&l("Version tag prefix", "版本标签前缀"), &none, &flow.tag_prefix), git_flow::tag_prefix_problem)
                    .answer(move |app, answer| {
                        let mut chosen = flow;
                        chosen.production = answer.text;
                        chosen.development = answer.second_text;
                        if let [feature, release, hotfix, tag] = answer.more_texts.as_slice() {
                            chosen.feature_prefix = feature.clone();
                            chosen.release_prefix = release.clone();
                            chosen.hotfix_prefix = hotfix.clone();
                            chosen.tag_prefix = tag.clone();
                        }
                        if chosen.production == chosen.development {
                            return;
                        }
                        let development = chosen.development.clone();
                        app.run_activity(
                            l("Setting up Git Flow…", "正在初始化 Git Flow…"),
                            false,
                            id,
                            move |dir, _| git_flow::init(&chosen, dir),
                            move |app, result| {
                                app.after_branches_changed(id);
                                match result {
                                    Ok(()) => app.show_toast(lf!("Git Flow is set up · features start from {development}", "已初始化 Git Flow · 功能从 {development} 开始")),
                                    Err(e) => app.show_failure(l("Could not set up Git Flow", "无法初始化 Git Flow"), &e.message(), None),
                                }
                            },
                        );
                    });
                app.ask(request);
            },
        );
    }

    // MARK: Start

    pub fn start_flow(&mut self, kind: Kind) {
        let Some(id) = self.selected else { return };
        let Some(p) = self.project(id) else { return };
        if let Some(operation) = p.status.operation {
            let command = operation.command();
            self.show_toast(lf!("Finish or abort the {command} first", "请先完成或中止当前的 {command}"));
            return;
        }
        self.with_git_flow(id, move |app, _, flow| {
            let Some(url) = app.project(id).map(|p| p.url.clone()) else { return };
            app.jobs.spawn(
                move || {
                    let refs = history::refs(&url).unwrap_or_default();
                    let branches: HashSet<String> = refs.iter().filter(|r| r.kind == RefKind::Local).map(|r| r.short_name.clone()).collect();
                    let tags: HashSet<String> = refs.iter().filter(|r| r.kind == RefKind::Tag).map(|r| r.short_name.clone()).collect();
                    (branches, tags)
                },
                move |app: &mut App, (branches, tags): (HashSet<String>, HashSet<String>)| app.ask_flow_name(kind, flow, branches, tags, id),
            );
        });
    }

    fn ask_flow_name(&mut self, kind: Kind, flow: GitFlow, branches: HashSet<String>, tags: HashSet<String>, id: ProjectId) {
        let base = flow.base(kind).to_string();
        let (title, placeholder) = match kind {
            Kind::Feature => (lf!("Start a feature from {base}", "从 {base} 开始功能"), l("Feature name", "功能名")),
            Kind::Release => (lf!("Start a release from {base}", "从 {base} 开始发布"), l("Version, such as 1.2.0", "版本号，例如 1.2.0")),
            Kind::Hotfix => (lf!("Start a hotfix from {base}", "从 {base} 开始热修复"), l("Version, such as 1.2.1", "版本号，例如 1.2.1")),
        };
        let prefix = flow.prefix(kind).to_string();
        let checked = flow.clone();
        let request = DialogRequest::new(DialogStyle::Info, Icon::BranchFork, title, l("Start", "开始"))
            .message(lf!(
                "Its branch is named {prefix}…, and is checked out right away; your local changes come along.",
                "分支名是 {prefix}…，创建后立即检出，本地改动会一起带过去。"
            ))
            .with_input(placeholder, "", move |name| {
                if name.trim().is_empty() {
                    return Some(l("Type a name", "请输入名称"));
                }
                if let Some(problem) = remote::branch_name_problem(&checked.branch(kind, name.trim()), &branches) {
                    return Some(problem);
                }
                let tag = format!("{}{}", checked.tag_prefix, name.trim());
                (kind != Kind::Feature && tags.contains(&tag)).then(|| lf!("A tag named “{tag}” already exists", "已有名为“{tag}”的标签"))
            })
            .answer(move |app, answer| {
                if !app.viewer.save_edits() {
                    return;
                }
                let name = answer.text;
                let branch = flow.branch(kind, &name);
                app.run_activity(
                    lf!("Starting {branch}…", "正在创建 {branch}…"),
                    false,
                    id,
                    move |dir, _| git_flow::start(kind, &name, &flow, dir),
                    move |app, result| {
                        app.after_branches_changed(id);
                        match result {
                            Ok(branch) => app.show_toast(lf!("Started {branch} from {base}", "已从 {base} 开始 {branch}")),
                            Err(e) => {
                                let what = noun(kind);
                                app.show_failure(lf!("Could not start the {what}", "无法开始{what}"), &e.message(), None)
                            }
                        }
                    },
                );
            });
        self.ask(request);
    }

    // MARK: Finish

    /// Says what finishing the branch checked out (or the finish that stopped at a conflict) will do, then does it.
    pub fn finish_flow(&mut self, kind: Kind) {
        let Some(id) = self.selected else { return };
        let Some(p) = self.project(id) else { return };
        if let Some(operation) = p.status.operation {
            let command = operation.command();
            self.show_toast(if operation == RepoOperation::Merge {
                l("Resolve the conflicts and commit the merge first, then finish again", "请先解决冲突并提交这次合并，再完成一次")
            } else {
                lf!("Finish or abort the {command} first", "请先完成或中止当前的 {command}")
            });
            return;
        }
        self.with_git_flow(id, move |app, state, flow| {
            let current = app.project(id).and_then(|p| p.status.branch.clone());
            let pending = state.pending.filter(|p| flow.classify(&p.branch).is_some_and(|(k, _)| k == kind));
            // On the branch, or back on the one a merge went into after the conflict was resolved.
            let name = current
                .and_then(|b| flow.classify(&b))
                .filter(|(k, _)| *k == kind)
                .map(|(_, n)| n)
                .or_else(|| pending.as_ref().and_then(|p| flow.classify(&p.branch)).map(|(_, n)| n));
            let Some(name) = name else {
                let (what, prefix) = (noun(kind), flow.prefix(kind));
                app.show_toast(lf!("Check out a {what} branch ({prefix}…) to finish it", "请先检出要完成的{what}分支（{prefix}…）"));
                return;
            };
            let branch = flow.branch(kind, &name);
            let tag = format!("{}{name}", flow.tag_prefix);
            let (production, development) = (&flow.production, &flow.development);
            let mut steps = match kind {
                Kind::Feature => lf!(
                    "{branch} is merged into {development} with a merge commit, and {development} is checked out.",
                    "把 {branch} 合并到 {development}（生成合并提交），然后停在 {development} 上。"
                ),
                Kind::Release | Kind::Hotfix => lf!(
                    "{branch} is merged into {production} and tagged {tag} there, the tag is merged back into {development}, and {development} is checked out.",
                    "把 {branch} 合并到 {production} 并打上标签 {tag}，再把标签合并回 {development}，然后停在 {development} 上。"
                ),
            };
            let resuming = pending.as_ref().is_some_and(|p| p.branch == branch);
            if resuming {
                steps.push_str("\n\n");
                steps.push_str(&l("It stopped at a conflict before; the steps already done are skipped.", "上次在冲突处停下了，已经做完的步骤会跳过。"));
            }
            steps.push_str("\n\n");
            steps.push_str(&l("Nothing is pushed.", "不会推送。"));
            let what = noun(kind);
            let mut request = DialogRequest::new(DialogStyle::Info, Icon::Merge, lf!("Finish {what} {name}?", "完成{what} {name}？"), l("Finish", "完成")).message(steps);
            request.option = Some(DialogOption { title: lf!("Keep the branch {branch}", "保留分支 {branch}"), is_on: pending.as_ref().is_some_and(|p| p.keep) });
            if kind != Kind::Feature {
                let fallback = if kind == Kind::Release { format!("Release {name}") } else { format!("Hotfix {name}") };
                let text = pending.as_ref().and_then(|p| p.tag_message.clone()).unwrap_or_else(|| fallback.clone());
                request = request.with_input(fallback, &text, |_| None);
                if let Some(input) = request.input.as_mut() {
                    input.label = Some(l("Tag message", "标签说明"));
                }
            }
            let request = request.answer(move |app, answer| {
                let message = (kind != Kind::Feature).then_some(answer.text);
                app.run_flow_finish(kind, name, flow, answer.option, message, id);
            });
            app.ask(request);
        });
    }

    fn run_flow_finish(&mut self, kind: Kind, name: String, flow: GitFlow, keep: bool, tag_message: Option<String>, id: ProjectId) {
        if !self.viewer.save_edits() {
            return;
        }
        let branch = flow.branch(kind, &name);
        self.run_activity(
            lf!("Finishing {branch}…", "正在完成 {branch}…"),
            false,
            id,
            move |dir, _| git_flow::finish(kind, &name, &flow, keep, tag_message.as_deref(), dir),
            move |app, result| match result {
                Ok(finish) => {
                    app.after_branches_changed(id);
                    app.show_toast_action(finish_summary(&finish), l("Push…", "推送…"), move |app| app.push_project(id));
                }
                Err(e @ FlowError::Conflict { .. }) => {
                    app.after_branches_changed(id);
                    let title = finish_title(kind);
                    let note = lf!(
                        "Then commit the merge, and choose Git Flow: {title} again: it goes on from there.",
                        "解决后提交这次合并，再选一次 Git Flow：{title}，会从这里接着做。"
                    );
                    app.show_conflicts_notice(e.message(), Some(note));
                }
                Err(FlowError::LocalChanges(files)) => {
                    let changes: Vec<FileChange> = files.iter().map(|f| FileChange::new(f.clone(), None, ChangeKind::Modified)).collect();
                    let request = DialogRequest::new(DialogStyle::Caution, Icon::Warning, l("Commit or stash your local changes first", "请先提交或 Stash 本地改动"), l("OK", "好"))
                        .notice()
                        .message(l(
                            "Finishing checks out other branches and merges into them, so the working tree has to be clean.",
                            "完成时要切换分支并合并，所以工作区不能有未提交的改动。",
                        ))
                        .with_files(&changes, 8);
                    app.ask(request);
                }
                Err(e) => {
                    app.after_branches_changed(id);
                    app.show_failure(lf!("Could not finish {branch}", "无法完成 {branch}"), &e.message(), None);
                }
            },
        );
    }
}
