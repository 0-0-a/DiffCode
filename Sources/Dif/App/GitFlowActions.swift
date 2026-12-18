import AppKit

/// Git ▸ Git Flow (#116): setting a repository up for git-flow, and starting and finishing features, releases and
/// hotfixes, with plain git. Nothing is pushed; after a finish the toast offers the push.
extension AppStore {
    // MARK: What applies

    /// The project's git-flow settings as last read; read again in the background when not read yet.
    func cachedGitFlow(_ project: Project) -> GitFlowState? {
        if project.gitFlow == nil { reloadGitFlow(project) }
        return project.gitFlow
    }

    func reloadGitFlow(_ project: Project) {
        Task { @MainActor [weak project] in
            guard let root = project?.url else { return }
            let state = await Git.gitFlowState(in: root)
            project?.gitFlow = state
        }
    }

    /// Finish is offered on a branch of that kind, or when a finish of that kind stopped at a conflict.
    func canFinishFlow(_ kind: GitFlow.Kind) -> Bool {
        guard let project = currentProject else { return false }
        let state = cachedGitFlow(project)
        let flow = state?.flow ?? GitFlow(production: "main", development: "develop")
        if let branch = project.status.branch, flow.classify(branch)?.kind == kind { return true }
        if let pending = state?.pending, flow.classify(pending.branch)?.kind == kind { return true }
        return false
    }

    /// The settings, read now; nil after offering to set Git Flow up when it is not.
    private func gitFlowOrOffer(_ project: Project, _ then: @escaping @MainActor (GitFlowState, GitFlow) -> Void) {
        Task { @MainActor [weak self] in
            let state = await Git.gitFlowState(in: project.url)
            project.gitFlow = state
            guard let self else { return }
            guard let flow = state.flow else {
                var request = DialogRequest(style: .info, symbol: "arrow.triangle.branch",
                                            title: L("Git Flow is not set up in \(project.name)", "\(project.name) 还没有初始化 Git Flow"),
                                            message: L("Name the production and development branches and the prefixes first.",
                                                       "先指定正式发布分支、开发分支和分支前缀。"),
                                            confirmTitle: L("Initialize…", "初始化…"))
                request.onConfirm = { [weak self] in self?.initGitFlow(in: project) }
                self.ask(request)
                return
            }
            then(state, flow)
        }
    }

    // MARK: Initialize

    /// Asks for the branches and prefixes (filled in from what the repository already has), then sets it up.
    func initGitFlow(in project: Project? = nil) {
        guard let project = project ?? currentProject else { return }
        Task { @MainActor [weak self] in
            let state = await Git.gitFlowState(in: project.url)
            let flow = await Git.gitFlowSuggestion(state, in: project.url)
            guard let self else { return }
            let branchProblem: (String) -> String? = { Git.branchNameProblem($0, existing: []) }
            var request = DialogRequest(style: .info, symbol: "arrow.triangle.branch",
                                        title: state.flow == nil ? L("Initialize Git Flow", "初始化 Git Flow") : L("Git Flow settings", "Git Flow 设置"),
                                        message: L("Saved in the repository's config, as the git-flow tool saves them. A missing development branch is made from the production branch, locally only.",
                                                   "保存在仓库配置里，和 git-flow 工具用的是同一套设置。开发分支不存在时从正式发布分支创建，只在本地，不会推送。"),
                                        confirmTitle: state.flow == nil ? L("Initialize", "初始化") : L("Save", "保存"))
            request.input = .init(placeholder: "main", text: flow.production, label: L("Production branch", "正式发布分支"),
                                  problem: branchProblem)
            request.secondInput = .init(placeholder: "develop", text: flow.development, label: L("Development branch", "开发分支"),
                                        problem: { [production = flow.production] name in
                                            if let problem = branchProblem(name) { return problem }
                                            return name == production ? L("Use another branch than the production one", "不能和正式发布分支相同") : nil
                                        })
            request.moreInputs = [
                .init(placeholder: "feature/", text: flow.featurePrefix, label: L("Feature branch prefix", "功能分支前缀"), problem: GitFlow.prefixProblem),
                .init(placeholder: "release/", text: flow.releasePrefix, label: L("Release branch prefix", "发布分支前缀"), problem: GitFlow.prefixProblem),
                .init(placeholder: "hotfix/", text: flow.hotfixPrefix, label: L("Hotfix branch prefix", "热修复分支前缀"), problem: GitFlow.prefixProblem),
                .init(placeholder: L("none", "无"), text: flow.tagPrefix, label: L("Version tag prefix", "版本标签前缀"), problem: GitFlow.tagPrefixProblem),
            ]
            request.onAnswer = { [weak self] answer in
                var chosen = flow
                chosen.production = answer.text
                chosen.development = answer.secondText
                if answer.moreTexts.count == 4 {
                    chosen.featurePrefix = answer.moreTexts[0]
                    chosen.releasePrefix = answer.moreTexts[1]
                    chosen.hotfixPrefix = answer.moreTexts[2]
                    chosen.tagPrefix = answer.moreTexts[3]
                }
                guard chosen.production != chosen.development else { return }
                self?.runActivity(L("Setting up Git Flow…", "正在初始化 Git Flow…"), in: project) { [weak self] in
                    do {
                        try await Git.initGitFlow(chosen, in: project.url)
                        project.gitFlow = await Git.gitFlowState(in: project.url)
                        guard let self else { return }
                        self.afterBranchesChanged(project)
                        self.showToast(L("Git Flow is set up · features start from \(chosen.development)",
                                         "已初始化 Git Flow · 功能从 \(chosen.development) 开始"))
                    } catch {
                        self?.afterBranchesChanged(project)
                        self?.showFailure(L("Could not set up Git Flow", "无法初始化 Git Flow"), error)
                    }
                }
            }
            self.ask(request)
        }
    }

    // MARK: Start

    /// The menu's names for starting and finishing each kind.
    static func flowStartTitle(_ kind: GitFlow.Kind) -> String {
        switch kind {
        case .feature: return L("Start Feature…", "开始功能…")
        case .release: return L("Start Release…", "开始发布…")
        case .hotfix: return L("Start Hotfix…", "开始热修复…")
        }
    }

    static func flowFinishTitle(_ kind: GitFlow.Kind) -> String {
        switch kind {
        case .feature: return L("Finish Feature…", "完成功能…")
        case .release: return L("Finish Release…", "完成发布…")
        case .hotfix: return L("Finish Hotfix…", "完成热修复…")
        }
    }

    static func flowNoun(_ kind: GitFlow.Kind) -> String {
        switch kind {
        case .feature: return L("feature", "功能")
        case .release: return L("release", "发布")
        case .hotfix: return L("hotfix", "热修复")
        }
    }

    /// Asks for a feature's name or a release's or hotfix's version, then makes its branch and checks it out.
    func startFlow(_ kind: GitFlow.Kind, in project: Project? = nil) {
        guard let project = project ?? currentProject else { return }
        if let operation = project.status.operation {
            showToast(L("Finish or abort the \(operation.command) first", "请先完成或中止当前的 \(operation.command)"))
            return
        }
        gitFlowOrOffer(project) { [weak self] _, flow in
            Task { @MainActor [weak self] in
                let refs = (try? await Git.refs(in: project.url)) ?? []
                let branches = Set(refs.filter { $0.kind == .local }.map(\.shortName))
                let tags = Set(refs.filter { $0.kind == .tag }.map(\.shortName))
                guard let self else { return }
                let base = flow.base(kind)
                let title: String
                let placeholder: String
                switch kind {
                case .feature:
                    title = L("Start a feature from \(base)", "从 \(base) 开始功能")
                    placeholder = L("Feature name", "功能名")
                case .release:
                    title = L("Start a release from \(base)", "从 \(base) 开始发布")
                    placeholder = L("Version, such as 1.2.0", "版本号，例如 1.2.0")
                case .hotfix:
                    title = L("Start a hotfix from \(base)", "从 \(base) 开始热修复")
                    placeholder = L("Version, such as 1.2.1", "版本号，例如 1.2.1")
                }
                var request = DialogRequest(style: .info, symbol: "arrow.triangle.branch", title: title,
                                            message: L("Its branch is named \(flow.prefix(kind))…, and is checked out right away; your local changes come along.",
                                                       "分支名是 \(flow.prefix(kind))…，创建后立即检出，本地改动会一起带过去。"),
                                            confirmTitle: L("Start", "开始"))
                request.input = .init(placeholder: placeholder, problem: { name in
                    if name.isEmpty { return L("Type a name", "请输入名称") }
                    if let problem = Git.branchNameProblem(flow.branch(kind, name), existing: branches) { return problem }
                    if kind != .feature, tags.contains(flow.tagPrefix + name) {
                        return L("A tag named “\(flow.tagPrefix + name)” already exists", "已有名为“\(flow.tagPrefix + name)”的标签")
                    }
                    return nil
                })
                request.onSubmit = { [weak self] name in
                    guard self?.viewer.saveEdits() != false else { return }
                    self?.runActivity(L("Starting \(flow.branch(kind, name))…", "正在创建 \(flow.branch(kind, name))…"), in: project) { [weak self] in
                        do {
                            let branch = try await Git.startFlow(kind, name: name, flow: flow, in: project.url)
                            guard let self else { return }
                            self.afterBranchesChanged(project)
                            self.showToast(L("Started \(branch) from \(base)", "已从 \(base) 开始 \(branch)"))
                        } catch {
                            self?.afterBranchesChanged(project)
                            self?.showFailure(L("Could not start the \(Self.flowNoun(kind))", "无法开始\(Self.flowNoun(kind))"), error)
                        }
                    }
                }
                self.ask(request)
            }
        }
    }

    // MARK: Finish

    /// Says what finishing the branch checked out (or the finish that stopped at a conflict) will do, then does it.
    func finishFlow(_ kind: GitFlow.Kind, in project: Project? = nil) {
        guard let project = project ?? currentProject else { return }
        if let operation = project.status.operation {
            showToast(operation == .merge
                      ? L("Resolve the conflicts and commit the merge first, then finish again", "请先解决冲突并提交这次合并，再完成一次")
                      : L("Finish or abort the \(operation.command) first", "请先完成或中止当前的 \(operation.command)"))
            return
        }
        gitFlowOrOffer(project) { [weak self] state, flow in
            guard let self else { return }
            let pending = state.pending.flatMap { flow.classify($0.branch)?.kind == kind ? $0 : nil }
            let current = project.status.branch.flatMap { flow.classify($0) }.flatMap { $0.kind == kind ? $0.name : nil }
            // On the branch, or back on the one a merge went into after the conflict was resolved.
            guard let name = current ?? pending.flatMap({ flow.classify($0.branch)?.name }) else {
                self.showToast(L("Check out a \(Self.flowNoun(kind)) branch (\(flow.prefix(kind))…) to finish it",
                                 "请先检出要完成的\(Self.flowNoun(kind))分支（\(flow.prefix(kind))…）"))
                return
            }
            let branch = flow.branch(kind, name)
            let tag = flow.tagPrefix + name
            var steps: String
            switch kind {
            case .feature:
                steps = L("\(branch) is merged into \(flow.development) with a merge commit, and \(flow.development) is checked out.",
                          "把 \(branch) 合并到 \(flow.development)（生成合并提交），然后停在 \(flow.development) 上。")
            case .release, .hotfix:
                steps = L("\(branch) is merged into \(flow.production) and tagged \(tag) there, the tag is merged back into \(flow.development), and \(flow.development) is checked out.",
                          "把 \(branch) 合并到 \(flow.production) 并打上标签 \(tag)，再把标签合并回 \(flow.development)，然后停在 \(flow.development) 上。")
            }
            if pending?.branch == branch {
                steps += "\n\n" + L("It stopped at a conflict before; the steps already done are skipped.", "上次在冲突处停下了，已经做完的步骤会跳过。")
            }
            steps += "\n\n" + L("Nothing is pushed.", "不会推送。")
            var request = DialogRequest(style: .info, symbol: "arrow.triangle.merge",
                                        title: L("Finish \(Self.flowNoun(kind)) \(name)?", "完成\(Self.flowNoun(kind)) \(name)？"),
                                        message: steps, confirmTitle: L("Finish", "完成"))
            request.option = .init(title: L("Keep the branch \(branch)", "保留分支 \(branch)"), isOn: pending?.keep ?? false)
            if kind != .feature {
                let fallback = kind == .release ? "Release \(name)" : "Hotfix \(name)"
                request.input = .init(placeholder: fallback, text: pending?.tagMessage ?? fallback, label: L("Tag message", "标签说明"))
            }
            request.onAnswer = { [weak self] answer in
                self?.runFinish(kind, name: name, flow: flow, keep: answer.option,
                                tagMessage: kind == .feature ? nil : answer.text, in: project)
            }
            self.ask(request)
        }
    }

    private func runFinish(_ kind: GitFlow.Kind, name: String, flow: GitFlow, keep: Bool, tagMessage: String?, in project: Project) {
        guard viewer.saveEdits() else { return }
        let branch = flow.branch(kind, name)
        runActivity(L("Finishing \(branch)…", "正在完成 \(branch)…"), in: project) { [weak self] in
            do {
                let finish = try await Git.finishFlow(kind, name: name, flow: flow, keep: keep, tagMessage: tagMessage, in: project.url)
                project.gitFlow = await Git.gitFlowState(in: project.url)
                guard let self else { return }
                self.afterBranchesChanged(project)
                self.showToast(Self.finishSummary(finish), action: ToastAction(title: L("Push…", "推送…")) { [weak self] in
                    self?.push(in: project)
                })
            } catch let conflict as Git.FlowConflict {
                project.gitFlow = await Git.gitFlowState(in: project.url)
                guard let self else { return }
                self.afterBranchesChanged(project)
                self.showConflictsNotice(conflict.localizedDescription,
                                         note: L("Then commit the merge, and choose Git ▸ Git Flow ▸ \(Self.flowFinishTitle(kind)) again: it goes on from there.",
                                                 "解决后提交这次合并，再选一次 Git ▸ Git Flow ▸ \(Self.flowFinishTitle(kind))，会从这里接着做。"))
            } catch let changes as Git.FlowLocalChanges {
                guard let self else { return }
                var request = DialogRequest(style: .caution, symbol: "tray.and.arrow.down", title: changes.localizedDescription,
                                            message: L("Finishing checks out other branches and merges into them, so the working tree has to be clean.",
                                                       "完成时要切换分支并合并，所以工作区不能有未提交的改动。"),
                                            confirmTitle: L("OK", "好"), cancelTitle: nil)
                (request.items, request.hiddenCount) = DialogRequest.files(changes.files.map { FileChange(path: $0, oldPath: nil, kind: .modified) })
                self.ask(request)
            } catch {
                guard let self else { return }
                self.afterBranchesChanged(project)
                self.showFailure(L("Could not finish \(branch)", "无法完成 \(branch)"), error)
            }
        }
    }

    /// "Merged feature/login into develop · deleted feature/login".
    static func finishSummary(_ finish: GitFlowFinish) -> String {
        var parts: [String] = []
        if finish.mergedInto.isEmpty {
            parts.append(L("Finished \(finish.branch)", "已完成 \(finish.branch)"))
        } else {
            let targets = finish.mergedInto.joined(separator: L(" and ", " 和 "))
            parts.append(L("Merged \(finish.branch) into \(targets)", "已将 \(finish.branch) 合并到 \(targets)"))
        }
        if let tag = finish.tag { parts.append(L("tagged \(tag)", "打上标签 \(tag)")) }
        if finish.deleted { parts.append(L("deleted \(finish.branch)", "已删除 \(finish.branch)")) }
        parts.append(L("on \(finish.endsOn)", "当前在 \(finish.endsOn)"))
        return parts.joined(separator: " · ")
    }
}
