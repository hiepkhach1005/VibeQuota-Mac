// Port of windows/usage_stats.py: local token usage stats for Claude Code and Codex logs (read-only).
// Same functions, same order, same result keys. Prices: usage_stats_prices.swift (generated from the Python).
// Change one side -> change the other (see docs/SPEC.md).
import Foundation

enum usage_stats {

    /// (source, path) -> parser state
    final class Entry {
        var mtime: Double = 0, size: Int = 0, offset: Int = 0
        var head = Data()
        var parser: Parser
        var recs: [Rec] = []
        init(_ p: Parser) { parser = p }
    }
    nonisolated(unsafe) static var _CACHE: [String: Entry] = [:]
    static let lock = NSLock()

    // Long-context tier: only a request whose prompt exceeds the model's threshold is billed at it.
    static let LONG_CONTEXT_TOKENS = 272_000

    // Mac: lookups memoised per model name (the tables are fixed): same answers, no sorting per request.
    nonisolated(unsafe) static var _threshold_memo: [String: Int] = [:]
    nonisolated(unsafe) static var _price_memo: [String: (Double, Double, Double, Double)?] = [:]

    static func _long_threshold(_ model: String) -> Int {
        if let v = _threshold_memo[model] { return v }
        let v = _long_threshold_uncached(model)
        _threshold_memo[model] = v
        return v
    }

    static func _long_threshold_uncached(_ model: String) -> Int {
        let m = model.lowercased()
        let k = LONG_CONTEXT_THRESHOLDS.keys.sorted { $0.count > $1.count }.first { m.hasPrefix($0) }
        return k.map { LONG_CONTEXT_THRESHOLDS[$0]! } ?? LONG_CONTEXT_TOKENS
    }

    static func _price(_ model: String, _ long_context: Bool = false) -> (Double, Double, Double, Double)? {
        let key = (long_context ? "L|" : "S|") + model
        if let v = _price_memo[key] { return v }
        let v = _price_uncached(model, long_context)
        _price_memo[key] = v
        return v
    }

    static func _price_uncached(_ model: String, _ long_context: Bool) -> (Double, Double, Double, Double)? {
        let m = model.lowercased()
        if long_context, let base = LONG_PRICES.keys.sorted(by: { $0.count > $1.count })
            .first(where: { m == $0 || m.hasPrefix($0 + "-") }) {
            return LONG_PRICES[base]
        }
        if let p = PRICES[m] { return p }
        var best: String?
        for k in PRICES.keys where m.hasPrefix(k) && (best == nil || k.count > best!.count) { best = k }
        if best == nil {
            let n = m.replacingOccurrences(of: "-", with: ".")
            for k in PRICES.keys where n.hasPrefix(k.replacingOccurrences(of: "-", with: "."))
                && (best == nil || k.count > best!.count) { best = k }
        }
        return best.flatMap { PRICES[$0] }
    }

    static func _ts(_ s: Any?) -> Double? {
        guard let s = s as? String, !s.isEmpty else { return nil }
        return parse_iso(s)?.timeIntervalSince1970
    }

    /// A record: a request with tokens, or an "E" event (typed prompt / edited lines).
    struct Rec {
        var isEvent = false
        var ts: Double = 0
        // event fields
        var n = 0, add = 0, rem = 0
        // request fields
        var sid = "", model = ""
        var i = 0.0, o = 0.0, cr = 0.0, cw = 0.0
        var tools: [String] = []
        var key: String?
        var ctx = 0.0, cw1h = 0.0
        static func E(_ ts: Double, _ n: Int, _ add: Int, _ rem: Int) -> Rec {
            Rec(isEvent: true, ts: ts, n: n, add: add, rem: rem)
        }
    }

    /// ('E', ts, prompts, lines_added, lines_removed) for a typed prompt or an edit result; else nil.
    static func _claude_user_event(_ d: J, _ m: J) -> Rec? {
        guard let ts = _ts(d["timestamp"]), !d.truthy("isMeta"), !d.truthy("isSidechain") else { return nil }
        if let r = d["toolUseResult"] as? J, r["structuredPatch"] != nil || r.s("type") == "create" {
            let hunks = r.a("structuredPatch")
            let lines = hunks.compactMap { $0 as? J }.flatMap { $0.a("lines").compactMap { $0 as? String } }
            var add = lines.filter { $0.hasPrefix("+") }.count
            let rem = lines.filter { $0.hasPrefix("-") }.count
            if hunks.isEmpty && r.s("type") == "create" { add = _text_lines(r["content"]) }
            return .E(ts, 0, add, rem)
        }
        var c: String?
        if let list = m["content"] as? [Any] {  // a prompt with images etc.; tool results are lists of tool_result blocks
            if list.contains(where: { ($0 as? J)?.s("type") == "tool_result" }) { return nil }
            c = list.compactMap { $0 as? J }.filter { $0.s("type") == "text" }.map { $0.s("text") ?? "" }.joined(separator: " ")
        } else { c = m["content"] as? String }
        if let c, !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !c.drop(while: { $0.isWhitespace }).hasPrefix("<") {  // "<command-..." etc. are not prompts
            return .E(ts, 1, 0, 0)
        }
        return nil
    }

    /// Codex's folder: $CODEX_HOME when set (as the Codex CLI does), else ~/.codex.
    static func codex_home() -> URL { expand(ENV["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? "~/.codex") }

    /// Claude Code's folder: $CLAUDE_CONFIG_DIR when set (as Claude Code does), else ~/.claude.
    static func claude_dir() -> URL { expand(ENV["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "~/.claude") }

    class Parser {
        func feed(_ line: String) {}
        func records() -> [Rec] { [] }
    }

    final class _ClaudeParser: Parser {
        var sid: String
        var recs: [Rec] = []
        init(_ path: String) { sid = (path as NSString).lastPathComponent }

        override func feed(_ line: String) {
            if !line.contains("\"usage\"") && !line.contains("\"type\":\"user\"") { return }
            guard let data = line.data(using: .utf8),
                  let d = (try? JSONSerialization.jsonObject(with: data)) as? J else { return }
            let m = d["message"] as? J
            if d.s("type") == "user", let m {
                if let ev = _claude_user_event(d, m) { recs.append(ev) }
                return
            }
            guard d.s("type") == "assistant", let m, let u = m["usage"] as? J, let ts = _ts(d["timestamp"]) else { return }
            let model = m.s("model") ?? ""
            if model.hasPrefix("<") { return }
            let tools = m.a("content").compactMap { $0 as? J }.filter { $0.s("type") == "tool_use" }
                .map { ($0.s("name")).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown" }
            var key: String?
            if let id = m.s("id"), !id.isEmpty, let rid = d.s("requestId"), !rid.isEmpty { key = id + "|" + rid }
            let cw = u.n("cache_creation_input_tokens") ?? 0
            let cw1h = min(u.d("cache_creation").n("ephemeral_1h_input_tokens") ?? 0, cw)
            let inp = u.n("input_tokens") ?? 0, cr = u.n("cache_read_input_tokens") ?? 0
            var r = Rec(ts: ts, sid: d.s("sessionId").flatMap { $0.isEmpty ? nil : $0 } ?? sid, model: model)
            r.i = inp; r.o = u.n("output_tokens") ?? 0; r.cr = cr; r.cw = cw; r.tools = tools; r.key = key
            r.ctx = inp + cr + cw  // prompt size
            r.cw1h = cw1h
            recs.append(r)
        }

        override func records() -> [Rec] { recs }
    }

    static func _text_lines(_ s: Any?) -> Int {
        guard let s = s as? String, !s.isEmpty else { return 0 }
        // str.splitlines(): a trailing newline does not start another line
        return s.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            - (s.last?.isNewline == true ? 1 : 0)
    }

    /// (added, removed) of a unified diff or an apply_patch body; file headers are not lines.
    static func _diff_lines(_ diff: String) -> (Int, Int) {
        var add = 0, rem = 0
        for l in diff.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("***") { continue }
            if l.hasPrefix("+") { add += 1 } else if l.hasPrefix("-") { rem += 1 }
        }
        return (add, rem)
    }

    /// (added, removed) of a FileChange item: {path: {type: add|delete|update, content | unified_diff}}.
    static func _codex_file_change(_ changes: Any?) -> (Int, Int) {
        var add = 0, rem = 0
        for c in ((changes as? J) ?? [:]).values {
            guard let c = c as? J else { continue }
            switch c.s("type") {
            case "add": add += _text_lines(c["content"])
            case "delete": rem += _text_lines(c["content"])
            default:
                let (a, r) = _diff_lines(c.s("unified_diff").flatMap { $0.isEmpty ? nil : $0 } ?? c.s("diff") ?? "")
                add += a; rem += r
            }
        }
        return (add, rem)
    }

    /// Token records as Token Watch reads them (cumulative total_token_usage turned into per-request deltas,
    /// last_token_usage when there is no total), plus "E" events for typed prompts and edited lines. Also keeps
    /// the last rate_limits snapshot, used when the usage API cannot be reached.
    final class _CodexParser: Parser {
        var sid: String
        var model = "unknown"
        var prev: (Double, Double, Double, Double) = (0, 0, 0, 0)  // input, cached, output, cache_write (cumulative)
        var pending: [String] = []
        var recs: [Rec] = []
        var rate: (Double, J)?  // (ts, rate_limits) of the newest token_count that carried one
        // Newer Codex writes item_completed; older Codex writes user_message events and apply_patch calls.
        var new_msgs: [Rec] = [], old_msgs: [Rec] = [], new_edits: [Rec] = [], old_edits: [Rec] = []

        init(_ path: String) { sid = (path as NSString).lastPathComponent }

        override func feed(_ line: String) {
            guard line.contains("\"token_count\"") || line.contains("\"turn_context\"") || line.contains("tool_call")
                    || line.contains("\"function_call\"") || line.contains("\"session_meta\"")
                    || line.contains("\"thread_settings_applied\"") || line.contains("\"item_completed\"")
                    || line.contains("\"user_message\"") else { return }
            guard let data = line.data(using: .utf8),
                  let d = (try? JSONSerialization.jsonObject(with: data)) as? J,
                  let p = d["payload"] as? J else { return }
            let t = d.s("type"), pt = p.s("type")
            if t == "session_meta" {
                sid = p.s("id").flatMap { $0.isEmpty ? nil : $0 } ?? sid
            } else if t == "turn_context" {
                model = p.s("model").flatMap { $0.isEmpty ? nil : $0 } ?? model
            } else if t == "event_msg" && pt == "thread_settings_applied" {
                model = p.d("thread_settings").s("model").flatMap { $0.isEmpty ? nil : $0 } ?? model
            } else if t == "event_msg" && pt == "item_completed" {
                let item = p.d("item")
                guard let ts = _ts(d["timestamp"]) else { return }
                if item.s("type") == "UserMessage" {
                    new_msgs.append(.E(ts, 1, 0, 0))
                } else if item.s("type") == "FileChange" {
                    let (add, rem) = _codex_file_change(item["changes"])
                    new_edits.append(.E(ts, 0, add, rem))
                }
            } else if t == "event_msg" && pt == "user_message" {
                if let ts = _ts(d["timestamp"]),
                   !(p.s("message") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    old_msgs.append(.E(ts, 1, 0, 0))
                }
            } else if t == "response_item" && (pt == "function_call" || pt == "custom_tool_call") {
                let name = p.s("name").flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
                pending.append(name)
                if name == "apply_patch" {
                    let ts = _ts(d["timestamp"])
                    var body = p.s("input") ?? ""
                    if !body.contains("*** Begin Patch") {  // function_call form
                        if let a = (p.s("arguments")?.data(using: .utf8)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? J {
                            body = a.s("input").flatMap { $0.isEmpty ? nil : $0 }
                                ?? a.a("command").compactMap { $0 as? String }.joined(separator: " ")
                        } else { body = "" }
                    }
                    if let ts, !body.isEmpty {
                        let (add, rem) = _diff_lines(body)
                        old_edits.append(.E(ts, 0, add, rem))
                    }
                }
            } else if t == "event_msg" && pt == "token_count" {
                guard let ts = _ts(d["timestamp"]) else { return }
                if let rl = p["rate_limits"] as? J, rl.truthy("primary") || rl.truthy("secondary") { rate = (ts, rl) }
                guard let info = p["info"] as? J else { return }
                let tu = info["total_token_usage"] as? J, lu = info["last_token_usage"] as? J
                func usage(_ x: J) -> (Double, Double, Double, Double) {
                    (x.n("input_tokens") ?? 0, x.n("cached_input_tokens") ?? 0, x.n("output_tokens") ?? 0,
                     x.n("cache_write_input_tokens") ?? 0)
                }
                var dl: (Double, Double, Double, Double)
                if let tu {
                    let cur = usage(tu)
                    if cur == prev { return }  // duplicate event
                    if let lu {
                        dl = usage(lu)  // this request alone (a forked session's first total holds the parent's history)
                    } else if cur.0 + cur.1 + cur.2 + cur.3 < prev.0 + prev.1 + prev.2 + prev.3 {
                        dl = cur  // totals went back: a new/reset counter, take it as a delta
                    } else {
                        dl = (max(cur.0 - prev.0, 0), max(cur.1 - prev.1, 0), max(cur.2 - prev.2, 0), max(cur.3 - prev.3, 0))
                    }
                    prev = cur
                } else if let lu {
                    dl = usage(lu)
                } else { return }
                var (inp, cached, out, cw) = dl
                if inp + out <= 0 { return }
                cached = min(max(cached, 0), inp)
                cw = min(max(cw, 0), inp - cached)  // input_tokens includes cached and cache-written tokens
                var r = Rec(ts: ts, sid: sid, model: model)
                r.i = inp - cached - cw; r.o = out; r.cr = cached; r.cw = cw; r.tools = pending
                r.ctx = lu?.n("input_tokens") ?? 0
                recs.append(r)
                pending = []
            }
        }

        override func records() -> [Rec] {
            var out = recs
            if !pending.isEmpty, !out.isEmpty { out[out.count - 1].tools += pending }  // trailing tools after the last token_count
            return out + (new_msgs.isEmpty ? old_msgs : new_msgs) + (new_edits.isEmpty ? old_edits : new_edits)
        }
    }

    static let _HEAD = 256  // first bytes of a file, kept to notice a log that was rewritten rather than appended to

    /// Feed the lines appended since the last read to the file's parser. A new file, a smaller file or a changed
    /// start means it was replaced: start again from byte 0. Only whole lines are read.
    static func _read_new(_ path: String, _ size: Int, _ entry0: Entry?, _ make: (String) -> Parser) -> Entry? {
        var entry = entry0
        guard let f = FileHandle(forReadingAtPath: path) else { return entry }
        defer { try? f.close() }
        let head = (try? f.read(upToCount: _HEAD)) ?? Data()
        if entry == nil || size < entry!.offset || head.prefix(entry!.head.count) != entry!.head {
            entry = Entry(make(path))
        }
        let e = entry!
        if e.head.count < _HEAD { e.head = head }
        do { try f.seek(toOffset: UInt64(e.offset)) } catch { return e }
        let chunk = (try? f.read(upToCount: max(size - e.offset, 0))) ?? Data()
        var end = (chunk.lastIndex(of: 0x0A).map { $0 - chunk.startIndex + 1 }) ?? 0
        let rest = chunk.suffix(from: chunk.startIndex + end)
        if !rest.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }),
           (try? JSONSerialization.jsonObject(with: rest)) != nil {  // last line without newline: only if complete JSON
            end = chunk.count
        }
        let text = String(decoding: chunk.prefix(end), as: UTF8.self)
        for line in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            e.parser.feed(String(line))
        }
        e.offset += end
        return e
    }

    /// Newest rate_limits snapshot in the Codex logs read so far: (timestamp, rate_limits) or nil.
    static func codex_rate_limits() -> (Double, J)? {
        lock.lock(); defer { lock.unlock() }
        var best: (Double, J)?
        for (k, e) in _CACHE where k.hasPrefix("codex|") {
            if let r = (e.parser as? _CodexParser)?.rate, best == nil || r.0 > best!.0 { best = r }
        }
        return best
    }

    static func _files(_ source: String, _ cutoff: Double) -> [(String, Double, Int)] {
        let sub = source == "claude" ? claude_dir().appendingPathComponent("projects")
            : codex_home().appendingPathComponent("sessions")
        var out: [(String, Double, Int)] = []
        guard let en = FileManager.default.enumerator(at: sub, includingPropertiesForKeys:
            [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]) else { return out }
        for case let u as URL in en where u.pathExtension == "jsonl" {
            guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  v.isRegularFile == true else { continue }
            let mt = v.contentModificationDate?.timeIntervalSince1970 ?? 0
            if mt >= cutoff { out.append((u.path, mt, v.fileSize ?? 0)) }
        }
        return out
    }

    static func _empty() -> J {
        ["sessions": 0, "requests": 0, "input": 0.0, "output": 0.0, "cache_read": 0.0, "cache_write": 0.0, "total": 0.0,
         "tool_calls": 0, "cost_usd": 0.0, "top_models": [Any](), "top_tools": [Any](), "unpriced": 0, "messages": 0,
         "lines_added": 0, "lines_removed": 0]
    }

    static func stats(_ source: String) -> J {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        let cal = Calendar.current
        let midnight = cal.startOfDay(for: Date())
        let month = cal.date(from: cal.dateComponents([.year, .month], from: midnight))!
        let year = cal.date(from: cal.dateComponents([.year], from: midnight))!
        let periods: [(String, Double)] = [("today", midnight.timeIntervalSince1970), ("7d", now - 7 * 86400),
                                           ("30d", now - 30 * 86400), ("month", month.timeIntervalSince1970),
                                           ("year", year.timeIntervalSince1970), ("all", 0)]
        let cutoff = 0.0  // all time: parsed files are cached by (mtime, size), so only changed files are re-read
        let make: (String) -> Parser = source == "claude" ? { _ClaudeParser($0) } : { _CodexParser($0) }
        let files = _files(source, cutoff)
        // Mac: nothing appended to any log and the last result is recent and from today: reuse it. Saves sorting
        // and summing every request again each minute (the rolling 7d / 30d edges move by at most _REUSE_FOR).
        var sig = Hasher()
        for (p, mt, sz) in files { sig.combine(p); sig.combine(mt); sig.combine(sz) }
        let signature = sig.finalize()
        if let last = _LAST[source], last.sig == signature, now - last.at < _REUSE_FOR,
           last.midnight == midnight.timeIntervalSince1970 {
            return last.result
        }
        var seen_files = Set<String>()
        var allrecs: [Rec] = []
        for (p, mt, sz) in files {
            let k = source + "|" + p
            seen_files.insert(k)
            var e = _CACHE[k]
            if e == nil || e!.mtime != mt || e!.size != sz {  // new or grown: read only what was appended
                guard let ne = _read_new(p, sz, e, make) else { continue }
                ne.mtime = mt; ne.size = sz
                ne.recs = ne.parser.records()
                _CACHE[k] = ne
                e = ne
            }
            allrecs += e!.recs
        }
        for k in _CACHE.keys where k.hasPrefix(source + "|") && !seen_files.contains(k) { _CACHE[k] = nil }
        let events = allrecs.filter { $0.isEvent }
        let reqs = allrecs.filter { !$0.isEvent }.sorted { $0.ts < $1.ts }
        var out: J = [:]
        for (name, start) in periods {
            var r = _empty()
            var sess = Set<String>(), seen = Set<String>()
            var models: [String: (Double, Double)] = [:], tools: [String: Int] = [:]
            var requests = 0, tool_calls = 0, unpriced = 0
            var inp = 0.0, outp = 0.0, cr = 0.0, cw = 0.0, cost_usd = 0.0
            for x in reqs {
                if x.ts < start || x.ts > now + 3600 { continue }
                if let key = x.key {
                    if seen.contains(key) { continue }
                    seen.insert(key)
                }
                let pr = _price(x.model, x.ctx > Double(_long_threshold(x.model)))
                var cost = 0.0
                if let pr {
                    cost = (x.i * pr.0 + x.cr * pr.1 + (x.cw - x.cw1h) * pr.2 + x.cw1h * pr.0 * 2 + x.o * pr.3) / 1e6
                } else { unpriced += 1 }  // cost counted as 0: the estimate is low
                sess.insert(x.sid)
                requests += 1
                inp += x.i; outp += x.o; cr += x.cr; cw += x.cw
                cost_usd += cost
                tool_calls += x.tools.count
                for n in x.tools { tools[n, default: 0] += 1 }
                let mk = x.model.isEmpty ? "unknown" : x.model
                let mm = models[mk] ?? (0, 0)
                models[mk] = (mm.0 + x.i + x.o + x.cr + x.cw, mm.1 + cost)
            }
            var messages = 0, la = 0, lr = 0
            for ev in events where start <= ev.ts && ev.ts <= now + 3600 {
                messages += ev.n; la += ev.add; lr += ev.rem
            }
            r["sessions"] = sess.count
            r["requests"] = requests
            r["input"] = inp; r["output"] = outp; r["cache_read"] = cr; r["cache_write"] = cw
            r["total"] = inp + outp + cr + cw
            r["tool_calls"] = tool_calls
            r["cost_usd"] = cost_usd
            r["unpriced"] = unpriced
            r["messages"] = messages; r["lines_added"] = la; r["lines_removed"] = lr
            r["top_models"] = models.sorted { ($0.value.1, $0.value.0) > ($1.value.1, $1.value.0) }.prefix(3)
                .map { ["name": $0.key, "tokens": $0.value.0, "cost": $0.value.1] as J }
            r["models"] = Dictionary(uniqueKeysWithValues: models.map {
                ($0.key, ["name": $0.key, "tokens": $0.value.0, "cost": $0.value.1] as J) })
            r["top_tools"] = tools.sorted { $0.value > $1.value }.prefix(5).map { [$0.key, $0.value] as [Any] }
            out[name] = r
        }
        _LAST[source] = (signature, now, midnight.timeIntervalSince1970, out)
        return out
    }

    static let _REUSE_FOR: Double = 300  // seconds
    nonisolated(unsafe) static var _LAST: [String: (sig: Int, at: Double, midnight: Double, result: J)] = [:]
}
