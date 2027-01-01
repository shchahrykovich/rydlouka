import Foundation

/// The web pages and terminal apps of a workspace: session rows that stay when what they show is stopped.
extension AppStore {
    // MARK: - Adding and changing

    public func addPage(_ url: URL, named name: String? = nil, rule: ResourceRule, at place: ResourcePlace,
                        now: Date = Date()) -> Result<Session, ResourceRefusal> {
        add(SessionResource(rule: rule, stopped: .waiting, page: Self.page(url)), name: name?.trimmedOrNil ?? url.host, directory: "/", at: place, now: now)
    }

    /// Lists a terminal app; `rule` has its command, folder and shell.
    public func addTerminalApp(named name: String? = nil, rule: ResourceRule, at place: ResourcePlace,
                               now: Date = Date()) -> Result<Session, ResourceRefusal> {
        guard let command = rule.command?.trimmedOrNil, let directory = rule.directory else { return .failure(ResourceRefusal("a terminal app needs a command")) }
        return add(SessionResource(rule: rule, stopped: .waiting), name: name?.trimmedOrNil ?? command, directory: directory, at: place, now: now)
    }

    /// A page with the sign-ins of the pages opened from links.
    private static func page(_ url: URL) -> PageSnapshot {
        PageSnapshot(source: .url(url), javascript: true, navigation: true, persistent: true, browse: true)
    }

    private func add(_ resource: SessionResource, name: String?, directory: String, at place: ResourcePlace, now: Date) -> Result<Session, ResourceRefusal> {
        guard takesFoldersAndChannels else { return .failure(ResourceRefusal("pages and terminal apps work only in a window of this Mac")) }
        guard let session = addSession(toWorkspace: place.workspace, cwd: directory, name: name, select: false, folderID: place.folder,
                                       content: resource.page == nil ? .terminal : .page, resource: resource) else {
            return .failure(ResourceRefusal("no such workspace"))
        }
        if place.opens || resource.rule.start != .click { startResource(session.id, now: now) }
        if place.opens { selectSession(session.id) }
        return .success(session)
    }

    /// Changes how a resource starts and stops, or makes one of a plain session. A running one starts again only for another
    /// command or page.
    public func setResource(_ id: UUID, rule: ResourceRule, url: URL? = nil, now: Date = Date()) -> Result<Void, ResourceRefusal> {
        guard let session = session(withID: id) else { return .failure(ResourceRefusal("no such session")) }
        guard takesFoldersAndChannels, session.remoteHost == nil else {
            return .failure(ResourceRefusal("a session of another host starts and stops there"))
        }
        let page = url.map(Self.page) ?? session.pageSnapshot
        if session.content == .page, page == nil { return .failure(ResourceRefusal("the page cannot be opened again, so it cannot stop")) }
        if session.content == .terminal, rule.command?.trimmedOrNil == nil || rule.directory == nil {
            return .failure(ResourceRefusal("a terminal app needs a command"))
        }
        let before = session.resource
        let restarts = !session.isStopped && (session.content == .page ? url != nil && url != session.pageURL
            : before?.rule.terminalCommand != rule.terminalCommand)
        session.resource = SessionResource(rule: rule, stopped: before?.stopped, page: session.isStopped ? page : nil)
        resourceUse[id] = now
        if restarts {
            stop(session, because: .user, now: now)
            session.resource?.page = page
            startResource(id, now: now)
        } else if session.isStopped, rule.start == .always {
            startResource(id, now: now)
        }
        scheduleTreeChanged()
        save()
        return .success(())
    }

    // MARK: - Starting and stopping

    /// Starts a stopped resource; false for one that runs and for a plain session.
    @discardableResult
    public func startResource(_ id: UUID, now: Date = Date()) -> Bool {
        guard let session = session(withID: id), let resource = session.resource, resource.stopped != nil else { return false }
        session.resource?.stopped = nil
        session.resource?.page = nil
        resourceUse[id] = now
        // viewers of the terminal that stopped were told that the session is over
        PresentationEnds.shared.forget([id])
        if session.content == .page {
            guard let page = resource.page, openHtmlOverlay(id, pane: nil, overlay: page.makeOverlay(), sizePercent: nil,
                                                            backgroundColor: page.backgroundColor) == nil else {
                session.resource = resource
                return false
            }
        } else {
            armTerminal(of: session, resource.rule)
            session.lastRespawnAt = now
        }
        scheduleTreeChanged()
        return true
    }

    /// Ends what the row runs, its split, scratch and overlays included, and keeps the row.
    @discardableResult
    public func stopResource(_ id: UUID, because reason: ResourceStop = .user, now: Date = Date()) -> Bool {
        guard let session = session(withID: id), session.resource != nil, !session.isStopped else { return false }
        stop(session, because: reason, now: now)
        return true
    }

    /// A close of a page or terminal app only stops it: its row leaves with a removal. False for a plain session, which closes.
    @discardableResult
    public func stopInsteadOfClosing(_ id: UUID) -> Bool {
        guard session(withID: id)?.resource != nil else { return false }
        stopResource(id)
        return true
    }

    private func stop(_ session: Session, because reason: ResourceStop, now: Date, alreadyFinalized: UUID? = nil) {
        if session.content == .page {
            session.resource?.page = session.pageSnapshot
            session.resource?.stopped = reason
            releaseOverlay(of: session)
        } else {
            if session.hasSplit { closeSplit(session.id) }
            replaceScratch(session.id)
            if session.overlayActive { releaseOverlay(of: session) }
            finalizePaneIdentities([session], alreadyFinalized: alreadyFinalized)
            respawnPrimaryPane(session, now: now)
            // the old daemon ends in its own time, and a new terminal must not attach to it
            session.replacePrimaryTerminal(id: UUID())
            session.resource?.stopped = reason
            session.resource.map { armTerminal(of: session, $0.rule) }
        }
        if session.agentIndicator.status != .idle { clearStatus(session.id) }
        resourceUse[session.id] = nil
        scheduleTreeChanged()
        save()
    }

    /// What the next terminal of the row runs. It runs in every restart mode, so it is not a command of a restored session.
    private func armTerminal(of session: Session, _ rule: ResourceRule) {
        session.initialCommand = rule.terminalCommand
        session.commandWait = false
        session.wasRestored = false
        session.initialCwd = rule.directory ?? session.initialCwd
        session.currentCwd = nil
    }

    /// The program of a resource ended by itself: its row stays. One that always runs starts again, unless it ends at once.
    func resourceEnded(_ session: Session, alreadyFinalized: UUID?, now: Date) -> PrimaryPaneExit? {
        guard let rule = session.resource?.rule else { return nil }
        let ranLong = session.lastRespawnAt.map { now.timeIntervalSince($0) >= Self.respawnMinimumUptime } ?? true
        stop(session, because: .ended, now: now, alreadyFinalized: alreadyFinalized)
        guard rule.start == .always, ranLong else { return .stopped }
        startResource(session.id, now: now)
        return .respawned
    }

    /// Stops the resources that nobody used for the time their rule gives and answers their ids. `inUse` are the sessions on screen.
    @discardableResult
    public func stopIdleResources(inUse: Set<UUID>, now: Date = Date()) -> [UUID] {
        workspaces.flatMap(\.sessions).filter { session in
            guard let limit = session.resource?.rule.idleLimit, !session.isStopped else { return false }
            let isBusy = session.agentIndicator.status == .active || session.agentIndicator.status == .blocked
            // another Mac or an iPhone shows it
            let isUsed = inUse.contains(session.id) || isBusy || presentersNode(of: session) != nil
            guard let since = resourceUse[session.id], !isUsed else {
                resourceUse[session.id] = now
                return false
            }
            guard now.timeIntervalSince(since) >= limit else { return false }
            return stopResource(session.id, because: .idle, now: now)
        }.map(\.id)
    }

    /// Input that comes another way than through a shown terminal, such as `session.type`.
    public func noteResourceUse(_ id: UUID, now: Date = Date()) {
        if resourceUse[id] != nil { resourceUse[id] = now }
    }

    /// A restored resource runs if its Live terminal still does, or if it starts with the app.
    func restoreResource(_ session: Session, from snapshot: SessionSnapshot) {
        guard let rule = snapshot.resource else { return }
        let runs = session.content == .terminal && daemonProbe.map { if case .running = $0(session.paneIdentity) { true } else { false } } == true
        let starts = runs || rule.start != .click
        session.resource = SessionResource(rule: rule, stopped: starts ? nil : .waiting, page: starts ? nil : snapshot.page)
        guard session.content == .terminal else { return }
        armTerminal(of: session, rule)
        if starts { session.lastRespawnAt = Date() }
        session.pendingForegroundCommand = nil
        session.pendingRestoreCommand = nil
    }

    // MARK: - Automations

    /// Lists a job in the workspace; one that is there already stays in its place.
    @discardableResult
    public func addAutomation(_ job: String, toWorkspace workspaceID: UUID) -> Result<WorkspaceAutomation, ResourceRefusal> {
        guard takesFoldersAndChannels, let index = workspaces.firstIndex(where: { $0.id == workspaceID }), !workspaces[index].isRoot else {
            return .failure(ResourceRefusal("an automation goes to a workspace in a window of this Mac"))
        }
        if let present = workspaces[index].automations.first(where: { $0.job == job }) { return .success(present) }
        let link = WorkspaceAutomation(job: job)
        workspaces[index].automations.append(link)
        scheduleTreeChanged()
        save()
        return .success(link)
    }

    public func automation(withID id: UUID) -> (link: WorkspaceAutomation, workspace: Workspace)? {
        for workspace in workspaces {
            if let link = workspace.automations.first(where: { $0.id == id }) { return (link, workspace) }
        }
        return nil
    }

    /// Takes the row of a job out of its workspace; the job stays.
    @discardableResult
    public func removeAutomation(_ id: UUID) -> Bool {
        guard let index = workspaces.firstIndex(where: { $0.automations.contains { $0.id == id } }) else { return false }
        workspaces[index].automations.removeAll { $0.id == id }
        if shownAutomationID == id { setWindowView(.terminal) }
        scheduleTreeChanged()
        save()
        return true
    }

    /// Moves the row of a job to another workspace, which shows a job once.
    @discardableResult
    public func moveAutomation(_ id: UUID, toWorkspace workspaceID: UUID) -> Bool {
        guard let (link, from) = automation(withID: id), from.id != workspaceID,
              case .success(let moved) = addAutomation(link.job, toWorkspace: workspaceID) else { return false }
        if shownAutomationID == id { showAutomation(moved.id) }
        return removeAutomation(id)
    }
}
