import Foundation

/// git-flow's branching model (#116), done with plain git: no git-flow tool is needed. Its settings live where the
/// git-flow tool keeps them (`gitflow.branch.*` and `gitflow.prefix.*` in the repository's config), so a repository
/// set up by either is understood by the other.
struct GitFlow: Equatable {
    enum Kind: String, CaseIterable {
        case feature, release, hotfix
    }

    /// The branch releases are made from ("main"), `gitflow.branch.master`.
    var production: String
    /// The branch work comes together on ("develop"), `gitflow.branch.develop`.
    var development: String
    var featurePrefix = "feature/"
    /// Kept for the git-flow tool, which has bugfix and support branches; DiffCode offers neither.
    var bugfixPrefix = "bugfix/"
    var releasePrefix = "release/"
    var hotfixPrefix = "hotfix/"
    var supportPrefix = "support/"
    /// Put before a version to name its tag ("v" makes 1.2.0 into v1.2.0); usually nothing.
    var tagPrefix = ""

    func prefix(_ kind: Kind) -> String {
        switch kind {
        case .feature: return featurePrefix
        case .release: return releasePrefix
        case .hotfix: return hotfixPrefix
        }
    }

    /// Where a kind of branch starts: hotfixes from the production branch, the others from development.
    func base(_ kind: Kind) -> String {
        kind == .hotfix ? production : development
    }

    func branch(_ kind: Kind, _ name: String) -> String {
        prefix(kind) + name
    }

    /// "feature/login" as (.feature, "login"); nil for a branch outside the flow.
    func classify(_ branch: String) -> (kind: Kind, name: String)? {
        for kind in Kind.allCases {
            let prefix = prefix(kind)
            if !prefix.isEmpty, branch.hasPrefix(prefix), branch.count > prefix.count {
                return (kind, String(branch.dropFirst(prefix.count)))
            }
        }
        return nil
    }

    /// The keys the git-flow tool writes, with their values.
    var configEntries: [(key: String, value: String)] {
        [("gitflow.branch.master", production), ("gitflow.branch.develop", development),
         ("gitflow.prefix.feature", featurePrefix), ("gitflow.prefix.bugfix", bugfixPrefix),
         ("gitflow.prefix.release", releasePrefix), ("gitflow.prefix.hotfix", hotfixPrefix),
         ("gitflow.prefix.support", supportPrefix), ("gitflow.prefix.versiontag", tagPrefix)]
    }

    /// The settings in `entries` (keys in lower case, as git gives them); nil until both branches are named.
    init?(entries: [String: String]) {
        guard let production = entries["gitflow.branch.master"], !production.isEmpty,
              let development = entries["gitflow.branch.develop"], !development.isEmpty else { return nil }
        self.init(production: production, development: development)
        apply(entries)
    }

    init(production: String, development: String) {
        self.production = production
        self.development = development
    }

    /// Takes the prefixes `entries` has, and leaves the others as they are.
    mutating func apply(_ entries: [String: String]) {
        if let v = entries["gitflow.prefix.feature"] { featurePrefix = v }
        if let v = entries["gitflow.prefix.bugfix"] { bugfixPrefix = v }
        if let v = entries["gitflow.prefix.release"] { releasePrefix = v }
        if let v = entries["gitflow.prefix.hotfix"] { hotfixPrefix = v }
        if let v = entries["gitflow.prefix.support"] { supportPrefix = v }
        if let v = entries["gitflow.prefix.versiontag"] { tagPrefix = v }
    }

    /// Why `prefix` cannot start branch names; nil when it can.
    static func prefixProblem(_ prefix: String) -> String? {
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return L("Type a prefix", "请输入前缀") }
        // "feature/" itself is not a branch name, but "feature/x" must be one.
        return Git.branchNameProblem(trimmed + "x", existing: []) == nil ? nil : L("Not a valid prefix", "不是有效的前缀")
    }

    /// Why `prefix` cannot start tag names; nil when it can (nothing is fine).
    static func tagPrefixProblem(_ prefix: String) -> String? {
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        return Git.branchNameProblem(trimmed + "1", existing: []) == nil ? nil : L("Not a valid prefix", "不是有效的前缀")
    }
}

/// A finish that stopped at a conflict, kept in the repository's config (`diffcode.gitflow.*`) so that finishing
/// again goes on from where it stopped.
struct GitFlowPending: Equatable {
    var branch: String
    var keep: Bool
    var tagMessage: String?
}

/// What the repository's config says about git-flow.
struct GitFlowState: Equatable {
    var flow: GitFlow?
    var pending: GitFlowPending?
    /// Every `gitflow.*` key, for the setup dialog to start from.
    var entries: [String: String] = [:]
}

/// What a finish did.
struct GitFlowFinish: Equatable {
    var branch: String
    /// The branches it was merged into, in order (the production branch, then development).
    var mergedInto: [String]
    var tag: String?
    var deleted: Bool
    /// The branch checked out at the end.
    var endsOn: String
}

extension Git {
    /// A finish stopped: a merge ran into conflicts and waits to be resolved and committed.
    struct FlowConflict: Error, LocalizedError {
        var branch: String
        var target: String
        var errorDescription: String? {
            L("Merging \(branch) into \(target) stopped at conflicts", "把 \(branch) 合并到 \(target) 时遇到冲突")
        }
    }

    /// The tracked files with local changes (staged or not) stand in the way of a finish.
    struct FlowLocalChanges: Error, LocalizedError {
        var files: [String]
        var errorDescription: String? {
            L("Commit or stash your local changes first", "请先提交或 Stash 本地改动")
        }
    }

    /// The git-flow settings, and a finish that stopped half-way, read in one go.
    static func gitFlowState(in dir: URL) async -> GitFlowState {
        let data = (try? await run(["config", "-z", "--get-regexp", #"^(gitflow|diffcode\.gitflow)\."#], in: dir, okStatuses: [0, 1])) ?? Data()
        let entries = parseConfigZ(data)
        var state = GitFlowState(flow: GitFlow(entries: entries))
        state.entries = entries.filter { $0.key.hasPrefix("gitflow.") }
        if let branch = entries["diffcode.gitflow.finishing"], !branch.isEmpty {
            state.pending = GitFlowPending(branch: branch, keep: entries["diffcode.gitflow.keep"] == "true",
                                           tagMessage: entries["diffcode.gitflow.tagmessage"])
        }
        return state
    }

    /// `git config -z` output: "key\nvalue\0" per entry ("key\0" for a key with no value). Keys come in lower case.
    static func parseConfigZ(_ data: Data) -> [String: String] {
        var entries: [String: String] = [:]
        for record in data.split(separator: 0, omittingEmptySubsequences: true) {
            let text = String(decoding: record, as: UTF8.self)
            if let newline = text.firstIndex(of: "\n") {
                entries[String(text[..<newline])] = String(text[text.index(after: newline)...])
            } else {
                entries[text] = ""
            }
        }
        return entries
    }

    /// What the setup dialog proposes: the settings the repository already has, else the production branch it seems to
    /// use (main, master, or the one checked out) and develop.
    static func gitFlowSuggestion(_ state: GitFlowState, in dir: URL) async -> GitFlow {
        if var flow = state.flow {
            flow.apply(state.entries)
            return flow
        }
        let locals = Set(((try? await runString(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: dir)) ?? "")
            .split(separator: "\n").map(String.init))
        let current = await currentBranch(in: dir)
        let production = state.entries["gitflow.branch.master"].flatMap { $0.isEmpty ? nil : $0 }
            ?? ["main", "master"].first(where: locals.contains) ?? current ?? "main"
        var flow = GitFlow(production: production, development: state.entries["gitflow.branch.develop"].flatMap { $0.isEmpty ? nil : $0 } ?? "develop")
        flow.apply(state.entries)
        return flow
    }

    private static func branchExists(_ name: String, in dir: URL) async -> Bool {
        (try? await run(["rev-parse", "--verify", "--quiet", "refs/heads/" + name], in: dir)) != nil
    }

    private static func remoteBranchExists(_ name: String, in dir: URL) async -> Bool {
        (try? await run(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/" + name], in: dir)) != nil
    }

    static func tagExists(_ name: String, in dir: URL) async -> Bool {
        (try? await run(["rev-parse", "--verify", "--quiet", "refs/tags/" + name], in: dir)) != nil
    }

    /// Makes sure a local branch `name` is there: from origin's when there is one (following it), else from `start`.
    /// - Returns: whether it had to be made.
    private static func ensureBranch(_ name: String, from start: String?, in dir: URL) async throws -> Bool {
        if await branchExists(name, in: dir) { return false }
        if await remoteBranchExists(name, in: dir) {
            _ = try await run(["branch", "--quiet", "--track", name, "origin/" + name], in: dir)
            return true
        }
        guard let start else {
            throw Failure(status: 1, message: L("There is no branch named \(name)", "没有名为 \(name) 的分支"))
        }
        _ = try await run(["branch", "--quiet", "--no-track", name, start], in: dir)
        return true
    }

    /// Sets the repository up for git-flow as `git flow init` does: writes the settings, and makes the development
    /// branch from the production branch when it is not there yet (only here: nothing is pushed). Checks the new
    /// development branch out when the production branch was checked out, as git-flow does.
    static func initGitFlow(_ flow: GitFlow, in dir: URL) async throws {
        if (try? await run(["rev-parse", "--verify", "--quiet", "HEAD"], in: dir)) == nil {
            throw Failure(status: 1, message: L("The repository has no commits yet: make the first commit, then set up Git Flow.",
                                                "这个仓库还没有任何提交：先做第一次提交，再初始化 Git Flow。"))
        }
        _ = try await ensureBranch(flow.production, from: nil, in: dir)
        let created = try await ensureBranch(flow.development, from: flow.production, in: dir)
        for (key, value) in flow.configEntries {
            _ = try await run(["config", "--local", key, value], in: dir)
        }
        if created, await currentBranch(in: dir) == flow.production {
            _ = try await run(["switch", "--quiet", flow.development], in: dir)
        }
    }

    /// Starts a feature, release or hotfix: a branch `<prefix><name>` from where that kind starts, checked out (local
    /// changes come along, as with a new branch). Notes where it started, as git-flow does, so that either can finish it.
    @discardableResult
    static func startFlow(_ kind: GitFlow.Kind, name: String, flow: GitFlow, in dir: URL) async throws -> String {
        let base = flow.base(kind)
        guard await branchExists(base, in: dir) else {
            throw Failure(status: 1, message: L("There is no branch named \(base): set up Git Flow again.", "没有名为 \(base) 的分支：请重新初始化 Git Flow。"))
        }
        let branch = flow.branch(kind, name)
        _ = try await run(["switch", "--quiet", "--no-track", "-c", branch, base], in: dir)
        _ = try? await run(["config", "--local", "gitflow.branch.\(branch).base", base], in: dir)
        return branch
    }

    /// The tracked files with local changes, staged or not.
    static func trackedChanges(in dir: URL) async throws -> [String] {
        let out = try await runString(["status", "--porcelain", "--untracked-files=no"], in: dir)
        return out.split(separator: "\n").map { String($0.dropFirst(3)) }
    }

    private static func mergeInProgress(in dir: URL) async -> Bool {
        (try? await run(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"], in: dir)) != nil
    }

    /// Checks `branch` out unless it already is.
    private static func checkOut(_ branch: String, in dir: URL) async throws {
        if await currentBranch(in: dir) != branch {
            _ = try await run(["switch", "--quiet", branch], in: dir)
        }
    }

    /// Merges `source` into `target` with a merge commit (`--no-ff`), unless `target` has it already. A conflict
    /// stops there, remembered so that finishing again goes on.
    private static func mergeStep(_ source: String, into target: String, finishing pending: GitFlowPending, in dir: URL) async throws -> Bool {
        if await isAncestor(source, of: target, in: dir) { return false }
        try await checkOut(target, in: dir)
        do {
            _ = try await run(["merge", "--no-ff", "--no-edit", source], in: dir,
                              environment: ["GIT_EDITOR": "true", "GIT_MERGE_AUTOEDIT": "no"])
        } catch {
            if await mergeInProgress(in: dir) {
                try? await remember(pending, in: dir)
                throw FlowConflict(branch: source, target: target)
            }
            throw error
        }
        return true
    }

    private static func remember(_ pending: GitFlowPending, in dir: URL) async throws {
        _ = try await run(["config", "--local", "diffcode.gitflow.finishing", pending.branch], in: dir)
        _ = try await run(["config", "--local", "diffcode.gitflow.keep", pending.keep ? "true" : "false"], in: dir)
        if let message = pending.tagMessage {
            _ = try await run(["config", "--local", "diffcode.gitflow.tagmessage", message], in: dir)
        }
    }

    /// Drops the note of a finish under way, and the note of where the branch started once it is gone.
    private static func forget(_ branch: String, gone: Bool, in dir: URL) async {
        _ = try? await run(["config", "--local", "--remove-section", "diffcode.gitflow"], in: dir)
        if gone { _ = try? await run(["config", "--local", "--remove-section", "gitflow.branch.\(branch)"], in: dir) }
    }

    /// Finishes a feature, release or hotfix as `git flow … finish` does. A feature is merged into the branch it
    /// started from (development); a release or hotfix into the production branch, tagged there with
    /// `<tag prefix><name>`, and the tag merged back into development. Then the branch is deleted (unless `keep`) and
    /// development is checked out. Every merge makes a merge commit. Steps already done are skipped, so finishing again
    /// after a conflict was resolved and committed goes on from there.
    static func finishFlow(_ kind: GitFlow.Kind, name: String, flow: GitFlow, keep: Bool, tagMessage: String?,
                           in dir: URL) async throws -> GitFlowFinish {
        let branch = flow.branch(kind, name)
        if await mergeInProgress(in: dir) {
            throw Failure(status: 1, message: L("A merge is in progress: resolve its conflicts and commit it first.",
                                                "有一个合并还没完成：请先解决冲突并提交。"))
        }
        let changed = try await trackedChanges(in: dir)
        if !changed.isEmpty { throw FlowLocalChanges(files: changed) }
        guard await branchExists(branch, in: dir) else {
            await forget(branch, gone: true, in: dir)
            throw Failure(status: 1, message: L("There is no branch named \(branch)", "没有名为 \(branch) 的分支"))
        }
        let pending = GitFlowPending(branch: branch, keep: keep, tagMessage: kind == .feature ? nil : tagMessage)
        var finish = GitFlowFinish(branch: branch, mergedInto: [], tag: nil, deleted: false, endsOn: flow.development)
        switch kind {
        case .feature:
            let recorded = (try? await runString(["config", "--get", "gitflow.branch.\(branch).base"], in: dir))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let target = recorded.flatMap { $0.isEmpty ? nil : $0 } ?? flow.development
            finish.endsOn = target
            if try await mergeStep(branch, into: target, finishing: pending, in: dir) { finish.mergedInto.append(target) }
        case .release, .hotfix:
            if try await mergeStep(branch, into: flow.production, finishing: pending, in: dir) { finish.mergedInto.append(flow.production) }
            let tag = flow.tagPrefix + name
            if !(await tagExists(tag, in: dir)) {
                let message = (tagMessage?.isEmpty == false ? tagMessage : nil)
                    ?? (kind == .release ? "Release \(name)" : "Hotfix \(name)")
                _ = try await run(["tag", "-a", tag, "-m", message, flow.production], in: dir)
                finish.tag = tag
            }
            if try await mergeStep(tag, into: flow.development, finishing: pending, in: dir) { finish.mergedInto.append(flow.development) }
        }
        try await checkOut(finish.endsOn, in: dir)
        if !keep {
            _ = try await run(["branch", "-d", branch], in: dir)
            finish.deleted = true
        }
        await forget(branch, gone: !keep, in: dir)
        return finish
    }
}
