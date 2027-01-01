import Foundation

/// Which waiting sessions to show, kept apart from the files and apps it hears about so it
/// can be tested.
///
/// The hooks say when a session starts waiting and when it carries on. They can't say that
/// a prompt was just answered: an approved command that runs for ten minutes reports back
/// only when it ends. So a wait is also over once the user has been to the app it's in,
/// which shows its own prompts, and an app that's already in front gets a short reminder
/// rather than a lasting one.
///
/// A long task that's done shows for a minute of the user being at the Mac, so someone who
/// went for a coffee finds it when they're back. With its app in front it's a few seconds: the
/// user may be reading another of the sessions in there, and which one can't be told. Only
/// time it's on show counts, and if nothing was touched in all of it, it starts again once
/// something is: they had just left as it came up.
struct AgentBoard: Equatable {
    /// How long a wait shows when its app is already in front.
    static let reminder: TimeInterval = 30
    /// A wait older than this is left over from a session that ended without saying so.
    static let stale: TimeInterval = 12 * 60 * 60
    /// How long after finishing an agent is said to be done: it may be sent straight on, by a
    /// message in its queue or a hook.
    static let doneSettling: TimeInterval = 3
    /// How long that shows once the user is there to see it.
    static let doneShows: TimeInterval = 60
    /// And when its app is already in front.
    static let doneReminder: TimeInterval = 8
    /// The user is there if they've touched something in the last seconds, looked at this often.
    static let present = SystemIdle.present

    /// By file name, one per session.
    private(set) var waits: [String: AgentWait] = [:]
    /// Codex's waits whose alert is over because the user has been to the app. Whether they
    /// were answered isn't known, so the list of sessions still has them, until the hooks or
    /// the session's own file say the agent carried on.
    private(set) var seen: [String: AgentWait] = [:]
    /// Long tasks that are done, by file name.
    private(set) var done: [String: AgentWait] = [:]
    private var doneTimes: [String: DoneTime] = [:]
    /// Something that goes before an agent's alert is in the notch.
    private(set) var isCovered = false
    /// The app in front.
    private(set) var front: String?
    /// When a wait was first up while its app was in front.
    private var remindedFrom: [String: TimeInterval] = [:]
    /// Several can wait in one app, and going there answers one of them at most. So the
    /// first visit only counts as having looked, except for the one that was chosen: the
    /// rest are still up afterwards, until they carry on or the app is visited again.
    private var visited: Set<String> = []
    /// The clicks whose apps haven't come forward yet, oldest first.
    private var arriving: [Click] = []
    private var clicks = 0

    /// How long a long task has been said to be done.
    private struct DoneTime: Equatable {
        /// When it last came on show; nil while it's covered.
        var up: TimeInterval?
        /// Since when its time runs, earlier by what had run before it was covered; nil while
        /// that's stopped, or nobody has been there.
        var from: TimeInterval?
        /// What had run by then.
        var before: TimeInterval = 0
        var hasBegun: Bool { from != nil || before > 0 }
        /// Something was touched while it was on show, before it was last covered.
        var isSeen = false
    }

    /// One click, with everything as it was then: the same session can ask for something else,
    /// and be clicked again, before the app is there. Whoever opens the app keeps it, and
    /// hands it back when that's done.
    struct Click: Equatable, Sendable {
        fileprivate let number: Int
        /// What was clicked.
        let chosen: [String: AgentWait]
        /// The long tasks that were done.
        fileprivate let done: [String: AgentWait]
        /// What was waiting in each app that's on its way. It coming forward says nothing
        /// about what was asked since.
        fileprivate var waiting: [String: [String: AgentWait]]
    }

    init(front: String? = nil) { self.front = front }

    /// The folder's contents now. Returns the files that are over: to be renamed if they're
    /// in `seen`, or else deleted.
    mutating func update(_ found: [String: AgentWait], seen: [String: AgentWait] = [:],
                         done: [String: AgentWait] = [:], now: TimeInterval, idle: TimeInterval = 0) -> [String] {
        let before = waits
        waits = found
        // Another finish of the same session starts afresh.
        doneTimes = doneTimes.filter { done[$0.key] != nil && done[$0.key] == self.done[$0.key] }
        self.done = done
        // Asked again since: only the new one counts.
        self.seen = seen.filter { found[$0.key] == nil }
        func isSame(_ name: String) -> Bool { found[name] != nil && found[name] == before[name] }
        remindedFrom = remindedFrom.filter { isSame($0.key) }
        visited = visited.filter(isSame)
        return tick(now: now, idle: idle)
    }

    /// Time passed, `idle` seconds of it since the user last touched anything. Returns the
    /// files that are over.
    mutating func tick(now: TimeInterval, idle: TimeInterval = 0) -> [String] {
        for (name, wait) in waits where wait.host == front && isUp(wait, now: now) && remindedFrom[name] == nil {
            remindedFrom[name] = now
        }
        timeDone(now: now, idle: idle)
        for (name, time) in doneTimes {
            guard let done = done[name], let from = time.from, let up = time.up, now - from >= doneLasts(done),
                  !time.isSeen, now - idle <= up else { continue }
            doneTimes[name] = DoneTime(up: up)
        }
        let reminded = remindedFrom
        let over = Set(done.filter { name, done in
            doneTimes[name]?.from.map { now - $0 >= doneLasts(done) } ?? false
        }.keys)
        return end { _, wait in now - wait.at > Self.stale }
            + endDone { name, done in
                now - done.at > Self.stale || over.contains(name)
            }
            // One of several goes quiet instead, while its app is in front.
            + end(seen: true) { [shared] name, wait in
                !shared.contains(wait.host) && reminded[name].map { now - $0 >= Self.reminder } ?? false
            }
    }

    private func doneLasts(_ done: AgentWait) -> TimeInterval {
        done.host == front ? Self.doneReminder : Self.doneShows
    }

    /// Starts and stops the time of what's done, as it comes on show, the user comes back, or
    /// something covers it. To be called whenever any of that may have changed.
    mutating func timeDone(now: TimeInterval, idle: TimeInterval) {
        guard !done.isEmpty else { return }
        let showing = isCovered ? [:] : doneShowing(now: now)
        for name in done.keys {
            var time = doneTimes[name] ?? DoneTime()
            if showing[name] != nil {
                if time.up == nil { time.up = now }
                if time.from == nil, idle < Self.present { time.from = now - time.before }
            } else if let up = time.up {
                if now - idle > up { time.isSeen = true }
                // With nobody there so far, none of it counts.
                if let from = time.from, time.isSeen { time.before = now - from }
                (time.up, time.from) = (nil, nil)
            }
            doneTimes[name] = time
        }
    }

    /// Whether something else is in the notch, as the view model says.
    mutating func cover(_ covered: Bool, now: TimeInterval, idle: TimeInterval) {
        isCovered = covered
        timeDone(now: now, idle: idle)
    }

    /// The apps more than one is waiting in.
    private var shared: Set<String> {
        Set(Dictionary(grouping: waits.values, by: \.host).filter { $0.value.count > 1 }.keys)
    }

    /// Its app has been in front long enough to have been noticed there.
    private func isQuiet(_ name: String, _ wait: AgentWait, now: TimeInterval) -> Bool {
        wait.host == front && remindedFrom[name].map { now - $0 >= Self.reminder } ?? false
    }

    /// These are what a click was on. A session has one of its own and one for each subagent.
    @discardableResult
    mutating func choose(_ names: Set<String>) -> Click {
        let chosen = names.reduce(into: [String: AgentWait]()) { $0[$1] = waits[$1] ?? done[$1] }
        clicks += 1
        var click = Click(number: clicks, chosen: chosen, done: done, waiting: [:])
        // In front already, it won't come forward.
        for host in Set(chosen.values.map(\.host)) where host != front {
            click.waiting[host] = waits.filter { $0.value.host == host }
        }
        if !click.waiting.isEmpty { arriving.append(click) }
        return click
    }

    /// `app` isn't on its way any more.
    private mutating func arrived(_ app: String) {
        for index in arriving.indices { arriving[index].waiting[app] = nil }
        arriving.removeAll { $0.waiting.isEmpty }
    }

    /// The waits of one session.
    func names(of session: String, _ agent: CodingAgent) -> Set<String> {
        Set(waits.filter { $0.value.agent == agent && Self.parts(of: $0.key, agent)?.session == session }.keys)
    }

    /// An app came to the front: what waits in it has been seen, unless there are several,
    /// or it was asked after the click that brought the app there.
    mutating func activated(_ app: String?) -> [String] {
        // Several that went quiet there are up again once the user is elsewhere.
        if front != app, let front, shared.contains(front) {
            remindedFrom = remindedFrom.filter { waits[$0.key]?.host != front }
        }
        front = app
        let here = app.map { app in arriving.filter { $0.waiting[app] != nil } } ?? []
        if let app { arrived(app) }
        func isHere(_ name: String, _ wait: AgentWait) -> Bool {
            wait.host == app && (here.isEmpty || here.contains { $0.waiting[wait.host]?[name] == wait })
        }
        guard let app, shared.contains(app) else {
            return end(seen: true, isHere) + endDone { $1.host == app }
        }
        let looked = visited
        visited.formUnion(waits.filter { isHere($0.key, $0.value) }.keys)
        return end(seen: true) { name, wait in
            isHere(name, wait) && (looked.contains(name) || here.contains { $0.chosen[name] == wait })
        } + endDone { $1.host == app }
    }

    /// The app quit.
    mutating func finished(with app: String) -> [String] {
        arrived(app)
        return end { _, wait in wait.host == app } + endDone { $1.host == app }
    }

    /// What was clicked is over once its app is in front, not before. Only that: others may be
    /// waiting in the same app, and the same session may have asked, and been clicked, again.
    mutating func opened(_ app: String, _ click: Click, succeeded: Bool) -> [String] {
        if let index = arriving.firstIndex(where: { $0.number == click.number }) {
            // Only the app that opened may still be about to come forward.
            arriving[index].waiting = arriving[index].waiting.filter { succeeded && $0.key == app }
            if arriving[index].waiting.isEmpty { arriving.remove(at: index) }
        }
        guard succeeded else { return [] }
        return end(seen: true) { name, wait in wait.host == app && click.chosen[name] == wait }
            + endDone { name, done in done.host == app && click.done[name] == done }
    }

    /// The user has looked at the open panel, which said these are done, and closed it.
    mutating func looked(at requests: [AgentRequest]) -> [String] {
        endDone { name, done in requests.contains { $0.isDone && $0.id == name && $0.wait == done } }
    }

    /// These are all done, and the user has been there while each showed.
    func areNoticed(_ requests: [AgentRequest]) -> Bool {
        requests.allSatisfy { $0.isDone && doneTimes[$0.id]?.hasBegun == true }
    }

    /// What to show, newest first.
    func showing(now: TimeInterval) -> [AgentWait] { requests(now: now).filter { !$0.isDone }.map(\.wait) }

    /// The finished ones to show, newest first. Those waiting come first: they can't go on.
    func showingDone(now: TimeInterval) -> [AgentWait] { requests(now: now).filter(\.isDone).map(\.wait) }

    /// Either of them, each with the name to choose it by.
    func requests(now: TimeInterval) -> [AgentRequest] {
        let up = waitsShowing(now: now)
        let shown = up.isEmpty ? doneShowing(now: now) : up
        return shown.map { AgentRequest(id: $0.key, wait: $0.value, isDone: up.isEmpty) }
            .sorted { $0.wait.at != $1.wait.at ? $0.wait.at > $1.wait.at : $0.id < $1.id }
    }

    private func waitsShowing(now: TimeInterval) -> [String: AgentWait] {
        waits.filter { isUp($0.value, now: now) && !isQuiet($0.key, $0.value, now: now) }
    }

    private func doneShowing(now: TimeInterval) -> [String: AgentWait] {
        !waitsShowing(now: now).isEmpty ? [:] : done.filter { now >= $0.value.at + Self.doneSettling }
    }

    /// What an agent's sessions have asked for and not been seen to carry on from.
    func asks(of agent: CodingAgent, now: TimeInterval) -> [String: [AgentAsk]] {
        var asks: [String: [AgentAsk]] = [:]
        func add(_ name: String, _ wait: AgentWait, isSeen: Bool) {
            guard wait.agent == agent, let (session, isMain) = Self.parts(of: name, agent) else { return }
            asks[session, default: []].append(.init(at: Date(timeIntervalSince1970: wait.at), isMain: isMain, isSeen: isSeen))
        }
        for (name, wait) in waits where isUp(wait, now: now) { add(name, wait, isSeen: false) }
        for (name, wait) in seen { add(name, wait, isSeen: true) }
        return asks
    }

    /// Files are named by agent, session and subagent: "codex-<session>-main.json". Codex
    /// has UUIDs for both, with the same dashes in them.
    fileprivate static func parts(of file: String, _ agent: CodingAgent) -> (session: String, isMain: Bool)? {
        let name = (file as NSString).deletingPathExtension.dropFirst(agent.rawValue.count + 1)
        if UUID(uuidString: String(name.prefix(36))) != nil {
            return (String(name.prefix(36)), name.dropFirst(37) == "main")
        }
        return name.lastIndex(of: "-").map { (String(name[..<$0]), name[$0...] == "-main") }
    }

    /// When `tick` next has something to do; nil while there's nothing waiting, seen or done.
    /// `now` if that's overdue: what was to call it can have been put off by something else.
    func nextChange(after now: TimeInterval) -> TimeInterval? {
        // Spelled out: as one chained expression it's too much for Xcode 26's compiler.
        var times: [TimeInterval] = []
        for (name, wait) in waits {
            times.append(wait.at + wait.agent.settling)
            times.append(wait.at + Self.stale + 1)
            if let from = remindedFrom[name] { times.append(from + Self.reminder) }
        }
        for wait in seen.values { times.append(wait.at + Self.stale + 1) }
        let shown = doneShowing(now: now)
        for (name, done) in done {
            times.append(done.at + Self.doneSettling)
            times.append(done.at + Self.stale + 1)
            if let from = doneTimes[name]?.from {
                let due = from + doneLasts(done)
                if due <= now { return now }
                times.append(due)
            } else if shown[name] != nil, !isCovered {
                times.append(now + Self.present)
            }
        }
        return times.filter { $0 > now }.min()
    }

    private func isUp(_ wait: AgentWait, now: TimeInterval) -> Bool { now >= wait.at + wait.agent.settling }

    private mutating func endDone(_ over: (String, AgentWait) -> Bool) -> [String] {
        let names = done.filter { over($0.key, $0.value) }.keys.sorted()
        for name in names { (done[name], doneTimes[name]) = (nil, nil) }
        return names
    }

    private mutating func end(seen isSeen: Bool = false, _ over: (String, AgentWait) -> Bool) -> [String] {
        var names = Set<String>()
        // Seen ones go too when it's for good.
        if !isSeen {
            names.formUnion(seen.filter { over($0.key, $0.value) }.map(\.key))
            names.forEach { seen[$0] = nil }
        }
        for (name, wait) in waits where over(name, wait) {
            names.insert(name)
            waits[name] = nil
            remindedFrom[name] = nil
            visited.remove(name)
            seen[name] = isSeen && wait.agent == .codex ? wait : nil
        }
        return names.sorted()
    }
}

/// One session that's waiting, or done, as the hooks tell it.
struct AgentRequest: Equatable, Identifiable {
    let id: String
    let wait: AgentWait
    var isDone = false

    /// The session it's from; nil when its file's name doesn't say.
    var session: String? { AgentBoard.parts(of: id, wait.agent)?.session }

    /// Every one of these is a row in the list of sessions, in the state it's about, which
    /// `leads` to its app. Goes by the session, as the list can have as many others.
    static func areAll(_ requests: [AgentRequest], in sessions: [AgentSession],
                       leads: (AgentSession) -> Bool) -> Bool {
        requests.allSatisfy { request in
            sessions.contains { row in
                row.agent == request.wait.agent && row.session == request.session && row.shows(request) && leads(row)
            }
        }
    }
}

private extension AgentSession {
    func shows(_ request: AgentRequest) -> Bool {
        guard !request.isDone else { return state == .finished }
        guard isWaiting else { return false }
        // A Codex row can be about something it asked for earlier. Claude Code's own note of
        // when it began to wait isn't the hook's, but there's only one wait it can be.
        return agent != .codex || since.timeIntervalSince1970 > request.wait.at - 1
    }
}

/// An approval one of a session's agents asked for.
struct AgentAsk: Equatable {
    let at: Date
    /// By the session itself rather than a subagent.
    var isMain = true
    /// The user has been to the app since, so it may have been answered.
    var isSeen = false
}
