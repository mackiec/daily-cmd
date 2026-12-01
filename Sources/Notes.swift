import Foundation

// To-dos and references live in plain Markdown (see technical-constraints.md):
//   - [ ] text · 2026-11-26
//   - [x] text · 2026-11-20 → 2026-11-24
//   - [Title](https://url) · 2026-11-26
//     optional note
// Dates are optional. Lines cmd doesn't recognise are kept as they are.
// With Tern boards picked, a project's to-dos are its TODO.md instead: `## ` lanes of undated cards.

// Where an item lives: the global Inbox (~/.cmd) or one project (<project>/.cmd, or its TODO.md board for to-dos).
struct Scope: Hashable, Identifiable {
    let project: URL?
    static let inbox = Scope(project: nil)

    var id: String { dir.path }
    var dir: URL { Notes.dir(for: project) }
    var name: String { project?.lastPathComponent ?? "Inbox" }
    // to-dos are the project's Tern board rather than cmd's own list (Settings › Project to-dos in)
    var board: Bool { project != nil && Prefs.shared.todoStore == .tern }
    var todoFile: URL {
        if board, let project { return project.appendingPathComponent("TODO.md") }
        return dir.appendingPathComponent("todo.md")
    }
    var refFile: URL { dir.appendingPathComponent("refs.md") }
}

struct Todo: Identifiable, Hashable {
    let line: Int
    var text: String
    var done: Bool
    var added: String?
    var finished: String?
    var id: Int { line }
    var finishedDate: Date? { finished.flatMap(Notes.day.date(from:)) }
}

struct Ref: Identifiable, Hashable {
    let line: Int
    var title: String
    var url: URL
    var added: String?
    var note: String?
    var id: Int { line }
}

enum Notes {
    static let inbox = Projects.home.appendingPathComponent(".cmd", isDirectory: true)
    static let cmdPointer = "Open to-dos and saved references for this project live in `.cmd/todo.md` and `.cmd/refs.md` "
        + "(local only, not in git). Read them at the start of a session; add to them when asked."
    static let ternPointer = "Open to-dos for this project live in `TODO.md`, a Tern board: `## ` headings are lanes and cards are "
        + "`- [ ]` items, ticked off into the Done lane. Saved references live in `.cmd/refs.md` (local only, not in git). "
        + "Read them at the start of a session; add to them when asked."
    static var pointer: String { Prefs.shared.todoStore == .tern ? ternPointer : cmdPointer }

    static func dir(for project: URL?) -> URL {
        project?.appendingPathComponent(".cmd", isDirectory: true) ?? inbox
    }

    static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static func today() -> String { day.string(from: .now) }

    private static let todoLine = try! NSRegularExpression(
        pattern: #"^- \[([ xX])\] (.*?)(?: · (\d{4}-\d{2}-\d{2}))?(?: → (\d{4}-\d{2}-\d{2}))?\s*$"#)
    private static let refLine = try! NSRegularExpression(
        pattern: #"^- \[(.+)\]\((\S+)\)(?: · (\d{4}-\d{2}-\d{2}))?\s*$"#)

    // MARK: reading

    private static func lines(_ file: URL) -> [String] {
        guard let s = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return s.components(separatedBy: "\n")
    }

    private static func groups(_ re: NSRegularExpression, _ line: String) -> [String?]? {
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }

    private static func todo(_ line: String, at i: Int) -> Todo? {
        guard let g = groups(todoLine, line), let mark = g[0], let text = g[1] else { return nil }
        return Todo(line: i, text: text, done: mark != " ", added: g[2], finished: g[3])
    }

    private static func ref(_ ls: [String], at i: Int) -> Ref? {
        guard let g = groups(refLine, ls[i]), let title = g[0], let raw = g[1], let url = URL(string: raw) else { return nil }
        return Ref(line: i, title: title, url: url, added: g[2], note: noteLine(ls, after: i))
    }

    private static func noteLine(_ ls: [String], after i: Int) -> String? {
        guard i + 1 < ls.count, ls[i + 1].hasPrefix("  ") else { return nil }
        let t = ls[i + 1].trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasPrefix("- ") ? nil : t
    }

    static func todos(in s: Scope) -> [Todo] {
        lines(s.todoFile).enumerated().compactMap { todo($1, at: $0) }
    }

    static func refs(in dir: URL) -> [Ref] {
        let ls = lines(dir.appendingPathComponent("refs.md"))
        return ls.indices.compactMap { ref(ls, at: $0) }
    }

    // MARK: writing

    static func format(_ t: Todo) -> String {
        "- [\(t.done ? "x" : " ")] \(t.text)" + (t.added.map { " · \($0)" } ?? "") + (t.finished.map { " → \($0)" } ?? "")
    }

    static func format(_ r: Ref) -> [String] {
        let title = r.title.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "[", with: "(")
        return ["- [\(title)](\(r.url.absoluteString))" + (r.added.map { " · \($0)" } ?? "")] + (r.note.map { ["  \($0)"] } ?? [])
    }

    private static func save(_ ls: [String], _ file: URL) throws {
        var ls = ls
        while ls.last?.isEmpty == true { ls.removeLast() }
        try (ls.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private static func append(_ new: [String], to file: URL, header: String) throws {
        var ls = lines(file)
        while ls.last?.isEmpty == true { ls.removeLast() }
        if ls.isEmpty { ls = [header] }
        try save(ls + new, file)
    }

    // The line may have moved since it was read (an agent edited the file): find it again by content.
    private static func locate(_ t: Todo, in ls: [String]) -> Int? {
        if t.line < ls.count, let cur = todo(ls[t.line], at: t.line), cur.text == t.text { return t.line }
        return ls.indices.first { todo(ls[$0], at: $0)?.text == t.text }
    }

    private static func locate(_ r: Ref, in ls: [String]) -> Int? {
        if r.line < ls.count, ref(ls, at: r.line)?.url == r.url { return r.line }
        return ls.indices.first { ref(ls, at: $0)?.url == r.url }
    }

    // MARK: Tern boards
    // `## ` headings are lanes. A card is its `- [ ]` line plus the indented lines under it (notes, subtasks).

    private static let newBoard = ["## Todo", "", "## Doing", "", "## Done"]

    private static func lanes(_ ls: [String]) -> [Int] { ls.indices.filter { ls[$0].hasPrefix("## ") } }
    private static func doneLane(_ ls: [String]) -> Int? {
        lanes(ls).first { ls[$0].dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() == "done" }
    }
    private static func openLane(_ ls: [String]) -> Int? { let d = doneLane(ls); return lanes(ls).first { $0 != d } }
    private static func lane(of i: Int, in ls: [String]) -> Int? { lanes(ls).last { $0 < i } }

    private static func card(_ ls: [String], at i: Int) -> Range<Int> {
        var end = i + 1
        while end < ls.count, ls[end].hasPrefix("  ") || ls[end].hasPrefix("\t") { end += 1 }
        return i..<end
    }

    // Takes a card out, along with the doubled blank line it leaves when it was its lane's only card.
    // Returns how many lines went, so lane positions below it can be shifted.
    private static func removeCard(_ span: Range<Int>, from ls: inout [String]) -> Int {
        ls.removeSubrange(span)
        let i = span.lowerBound
        guard i > 0, i < ls.count, ls[i - 1].isEmpty, ls[i].isEmpty else { return span.count }
        ls.remove(at: i)
        return span.count + 1
    }

    // At the top of the lane (after its blank line) or after its last card, keeping a blank line under the heading.
    private static func insert(_ card: [String], in ls: inout [String], lane h: Int, top: Bool) {
        let end = ls[(h + 1)...].firstIndex { $0.hasPrefix("## ") } ?? ls.count
        var at = h + 1
        while at < end, ls[at].isEmpty { at += 1 }
        if !top || at == end {
            at = end
            while at > h + 1, ls[at - 1].isEmpty { at -= 1 }
        }
        var lines = at == h + 1 ? [""] + card : card
        if at < ls.count, ls[at].hasPrefix("## ") { lines.append("") }
        ls.insert(contentsOf: lines, at: at)
    }

    // Open cards go to the bottom of the first lane that isn't Done; done cards to the top of Done, as Tern files them.
    private static func addCard(_ card: [String], done: Bool, to file: URL) throws {
        var ls = lines(file)
        while ls.last?.isEmpty == true { ls.removeLast() }
        if ls.isEmpty { ls = newBoard }
        if let h = done ? doneLane(ls) ?? openLane(ls) : openLane(ls) {
            insert(card, in: &ls, lane: h, top: done)
        } else {
            ls += card
        }
        try save(ls, file)
    }

    // MARK: to-dos

    static func addTodo(_ text: String, to s: Scope) throws {
        try prepare(s, board: s.board)
        let line = format(Todo(line: 0, text: text, done: false, added: s.board ? nil : today()))
        if s.board { try addCard([line], done: false, to: s.todoFile) } else { try append([line], to: s.todoFile, header: "# To-do") }
    }

    static func setDone(_ t: Todo, _ done: Bool, in s: Scope) throws {
        var ls = lines(s.todoFile)
        guard let i = locate(t, in: ls), var u = todo(ls[i], at: i) else { return }
        u.done = done
        u.finished = done && !s.board ? today() : nil
        guard s.board else {
            ls[i] = format(u)
            return try save(ls, s.todoFile)
        }
        let span = card(ls, at: i)
        var moved = Array(ls[span])
        moved[0] = format(u)
        let from = lane(of: i, in: ls)
        guard let to = done ? doneLane(ls) : openLane(ls), to != from else {
            ls.replaceSubrange(span, with: moved)
            return try save(ls, s.todoFile)
        }
        let gone = removeCard(span, from: &ls)
        insert(moved, in: &ls, lane: to > i ? to - gone : to, top: true)
        try save(ls, s.todoFile)
    }

    static func deleteTodo(_ t: Todo, in s: Scope) throws {
        var ls = lines(s.todoFile)
        guard let i = locate(t, in: ls) else { return }
        if s.board { _ = removeCard(card(ls, at: i), from: &ls) } else { ls.remove(at: i) }
        try save(ls, s.todoFile)
    }

    // A card's notes and subtasks travel with it. Dates don't go onto a board, where Tern would show them in the title.
    static func moveTodo(_ t: Todo, from a: Scope, to b: Scope) throws {
        guard a != b else { return }
        let ls = lines(a.todoFile)
        guard let i = locate(t, in: ls), var cur = todo(ls[i], at: i) else { return }
        var moved = a.board ? Array(ls[card(ls, at: i)]) : [ls[i]]
        if b.board { cur.added = nil; cur.finished = nil }
        moved[0] = format(cur)
        try prepare(b, board: b.board)
        if b.board { try addCard(moved, done: cur.done, to: b.todoFile) } else { try append(moved, to: b.todoFile, header: "# To-do") }
        try deleteTodo(cur, in: a)
    }

    static func addRef(_ r: Ref, to s: Scope) throws {
        try prepare(s)
        try append(format(r), to: s.refFile, header: "# References")
    }

    // Rewrites one reference in place (title arrived, note edited), keeping its position.
    static func updateRef(_ r: Ref, in s: Scope, _ change: (inout Ref) -> Void) throws {
        var ls = lines(s.refFile)
        guard let i = locate(r, in: ls), var cur = ref(ls, at: i) else { return }
        let span = cur.note == nil ? 1 : 2
        change(&cur)
        ls.replaceSubrange(i..<(i + span), with: format(cur))
        try save(ls, s.refFile)
    }

    static func deleteRef(_ r: Ref, in s: Scope) throws {
        var ls = lines(s.refFile)
        guard let i = locate(r, in: ls), let cur = ref(ls, at: i) else { return }
        ls.removeSubrange(i..<(i + (cur.note == nil ? 1 : 2)))
        try save(ls, s.refFile)
    }

    static func moveRef(_ r: Ref, from a: Scope, to b: Scope) throws {
        guard a != b else { return }
        let ls = lines(a.refFile)
        guard let i = locate(r, in: ls), let cur = ref(ls, at: i) else { return }
        try addRef(cur, to: b)
        try deleteRef(cur, in: a)
    }

    // MARK: project setup

    // Before a scope's first item: create .cmd/ (not needed for a board: TODO.md sits in the project itself), keep
    // cmd's files out of git (local-only exclude list), and point agents at them from AGENTS.md (creating the file
    // if there isn't one). A TODO.md that already exists is the project's own, so git is only told about one cmd creates.
    // Safe to run every time: each step checks first.
    static func prepare(_ s: Scope, board: Bool = false) throws {
        let fm = FileManager.default
        let creatingBoard = board && !fm.fileExists(atPath: s.todoFile.path)
        if !board { try fm.createDirectory(at: s.dir, withIntermediateDirectories: true) }
        guard let p = s.project else { return }

        var isDir: ObjCBool = false
        let git = p.appendingPathComponent(".git")
        if fm.fileExists(atPath: git.path, isDirectory: &isDir), isDir.boolValue {
            if !board { try exclude(".cmd/", known: [".cmd", ".cmd/", "/.cmd", "/.cmd/"], in: git) }
            if creatingBoard { try exclude("/TODO.md", known: ["TODO.md", "/TODO.md"], in: git) }
        }

        guard Prefs.shared.agentsPointer else { return }
        let agents = p.appendingPathComponent("AGENTS.md")
        // not atomic: an atomic write would replace a symlinked AGENTS.md with a plain file
        if let cur = try? String(contentsOf: agents, encoding: .utf8) {
            guard !cur.contains(pointer) else { return }
            if let old = [cmdPointer, ternPointer].first(where: cur.contains) {
                try cur.replacingOccurrences(of: old, with: pointer).write(to: agents, atomically: false, encoding: .utf8)
            } else if !cur.contains(Prefs.shared.todoStore.file) {
                let sep = cur.isEmpty ? "" : cur.hasSuffix("\n\n") ? "" : cur.hasSuffix("\n") ? "\n" : "\n\n"
                try (cur + sep + pointer + "\n").write(to: agents, atomically: false, encoding: .utf8)
            }
        } else {
            try (pointer + "\n").write(to: agents, atomically: true, encoding: .utf8)
        }
    }

    private static func exclude(_ entry: String, known: [String], in git: URL) throws {
        let info = git.appendingPathComponent("info", isDirectory: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        let file = info.appendingPathComponent("exclude")
        let cur = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        guard !cur.split(separator: "\n").contains(where: { known.contains($0.trimmingCharacters(in: .whitespaces)) }) else { return }
        try (cur + (cur.isEmpty || cur.hasSuffix("\n") ? "" : "\n") + entry + "\n").write(to: file, atomically: false, encoding: .utf8)
    }
}
