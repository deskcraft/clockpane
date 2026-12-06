import AppKit
import Combine

// MARK: - タイマー（いくつでも同時に）・ポモドーロ

/// 1つのタイマー（一時停止もできる）
struct Countdown: Identifiable, Equatable {
    let id = UUID()
    let minutes: Int
    let total: TimeInterval
    var endDate: Date?
    var pausedRemaining: TimeInterval?

    init(minutes: Int, now: Date = Date()) {
        self.minutes = minutes
        total = TimeInterval(minutes * 60)
        endDate = now.addingTimeInterval(total)
    }

    var isPaused: Bool { pausedRemaining != nil }

    func remaining(at now: Date) -> TimeInterval {
        if let p = pausedRemaining { return p }
        guard let e = endDate else { return 0 }
        return max(0, e.timeIntervalSince(now))
    }

    func progress(at now: Date) -> Double { total > 0 ? remaining(at: now) / total : 0 }

    /// 例：「5分タイマー」
    var name: String {
        minutes % 60 == 0 && minutes >= 60
            ? L("\(minutes / 60)時間タイマー", "\(minutes / 60)-hour timer")
            : L("\(minutes)分タイマー", "\(minutes)-min timer")
    }
}

final class TimerModel: ObservableObject {
    static let shared = TimerModel()
    /// 同時に動かせるタイマーの数（時計の下の欄が長くなりすぎないように）
    static let maxTimers = 5

    enum Phase: String {
        case timer, work, shortBreak, longBreak

        var label: String {
            switch self {
            case .timer: return L("タイマー", "Timer")
            case .work: return L("作業", "Focus")
            case .shortBreak, .longBreak: return L("休憩", "Break")
            }
        }
        var icon: String {
            switch self {
            case .timer: return "⏱"
            case .work: return "🍅"
            case .shortBreak, .longBreak: return "☕"
            }
        }
        var color: RGBA {
            switch self {
            case .timer: return RGBA(0.25, 0.55, 1.0)
            case .work: return RGBA(0.95, 0.35, 0.25)
            case .shortBreak, .longBreak: return RGBA(0.30, 0.78, 0.45)
            }
        }
    }

    // MARK: タイマー

    /// 動いているタイマー（始めた順）
    @Published private(set) var timers: [Countdown] = []

    var canAddTimer: Bool { timers.count < Self.maxTimers }

    /// 早く終わる順（一時停止中のものは後ろ）
    func sortedTimers(at now: Date) -> [Countdown] {
        timers.sorted { a, b in
            if a.isPaused != b.isPaused { return !a.isPaused }
            return a.remaining(at: now) < b.remaining(at: now)
        }
    }

    func startTimer(minutes: Int) {
        guard minutes > 0, canAddTimer else { return }
        FeatureSettings.shared.lastTimerMinutes = minutes
        timers.append(Countdown(minutes: minutes))
    }

    func pauseTimer(_ id: UUID) {
        guard let i = timers.firstIndex(where: { $0.id == id }),
              let e = timers[i].endDate, timers[i].pausedRemaining == nil else { return }
        timers[i].pausedRemaining = max(0, e.timeIntervalSinceNow)
        timers[i].endDate = nil
    }

    func resumeTimer(_ id: UUID) {
        guard let i = timers.firstIndex(where: { $0.id == id }), let p = timers[i].pausedRemaining else { return }
        timers[i].endDate = Date().addingTimeInterval(p)
        timers[i].pausedRemaining = nil
    }

    func stopTimer(_ id: UUID) {
        timers.removeAll { $0.id == id }
    }

    func stopAllTimers() {
        timers.removeAll()
    }

    /// メニューに出す名前。例：「⏱ 5分タイマー（14:32に終了）」
    func menuTitle(_ t: Countdown) -> String {
        if t.isPaused {
            let r = Int(t.remaining(at: Date()).rounded(.up))
            return L("⏱ \(t.name)（一時停止中・残り\(Self.duration(r))）", "⏱ \(t.name) (paused, \(Self.duration(r)) left)")
        }
        guard let e = t.endDate else { return "⏱ \(t.name)" }
        return L("⏱ \(t.name)（\(Self.clockText(e))に終了）", "⏱ \(t.name) (ends at \(Self.clockText(e)))")
    }

    // MARK: ポモドーロ（1つだけ）

    @Published private(set) var phase: Phase?
    @Published private(set) var endDate: Date?
    @Published private(set) var pausedRemaining: TimeInterval?
    @Published private(set) var total: TimeInterval = 0
    /// 「自動で次へ進む」がオフのとき、次に始める区切り（押すと始まる）
    @Published private(set) var waitingNext: (phase: Phase, minutes: Int)?
    private(set) var completedWork = 0

    /// 例：「次を開始：休憩 5分」
    var waitingNextLabel: String? {
        guard let w = waitingNext else { return nil }
        return L("次を開始：\(w.phase.label) \(w.minutes)分", "Start Next: \(w.phase.label) \(w.minutes) min")
    }

    /// 待っている次の区切り（休憩・作業）を始める
    func startWaitingNext() {
        guard let w = waitingNext else { return }
        begin(w.phase, seconds: TimeInterval(w.minutes * 60))
    }

    var isPomodoro: Bool { phase != nil }
    var isPaused: Bool { pausedRemaining != nil }
    /// タイマーかポモドーロのどれかが動いているか
    var hasRunning: Bool { isPomodoro || !timers.isEmpty }

    func remaining(at now: Date) -> TimeInterval {
        if let p = pausedRemaining { return p }
        guard let e = endDate else { return 0 }
        return max(0, e.timeIntervalSince(now))
    }

    func progress(at now: Date) -> Double {
        total > 0 ? remaining(at: now) / total : 0
    }

    /// メニューに出すポモドーロの様子。例：「🍅 作業（14:32まで）」
    var pomodoroMenuTitle: String? {
        guard let p = phase else { return nil }
        if isPaused {
            let r = Int(remaining(at: Date()).rounded(.up))
            return L("\(p.icon) \(p.label)（一時停止中・残り\(Self.duration(r))）", "\(p.icon) \(p.label) (paused, \(Self.duration(r)) left)")
        }
        guard let e = endDate else { return "\(p.icon) \(p.label)" }
        return L("\(p.icon) \(p.label)（\(Self.clockText(e))まで）", "\(p.icon) \(p.label) (until \(Self.clockText(e)))")
    }

    func startPomodoro() {
        completedWork = 0
        begin(.work, seconds: TimeInterval(FeatureSettings.shared.pomodoroWork * 60))
    }

    private func begin(_ phase: Phase, seconds: TimeInterval) {
        waitingNext = nil
        self.phase = phase
        total = seconds
        endDate = Date().addingTimeInterval(seconds)
        pausedRemaining = nil
    }

    func pausePomodoro() {
        guard let e = endDate, pausedRemaining == nil else { return }
        pausedRemaining = max(0, e.timeIntervalSinceNow)
        endDate = nil
    }

    func resumePomodoro() {
        guard let p = pausedRemaining else { return }
        endDate = Date().addingTimeInterval(p)
        pausedRemaining = nil
    }

    func stopPomodoro() {
        phase = nil
        endDate = nil
        pausedRemaining = nil
        total = 0
        waitingNext = nil
    }

    /// ポモドーロで、今の区切りを飛ばして次へ進む
    func skipPomodoro() {
        guard let p = phase else { return }
        advance(from: p, notify: false)
    }

    // MARK: 時計の縁の輪

    /// 輪に出すもの：一番早く終わるもの（止まっていないものを優先）
    func ringItem(at now: Date) -> (progress: Double, color: RGBA, paused: Bool)? {
        var items: [(remaining: TimeInterval, progress: Double, color: RGBA, paused: Bool)] = []
        if let p = phase {
            items.append((remaining(at: now), progress(at: now), p.color, isPaused))
        }
        for t in timers {
            items.append((t.remaining(at: now), t.progress(at: now), Phase.timer.color, t.isPaused))
        }
        let best = items.min { a, b in
            if a.paused != b.paused { return !a.paused }
            return a.remaining < b.remaining
        }
        return best.map { ($0.progress, $0.color, $0.paused) }
    }

    // MARK: 毎秒の確認

    func tick(_ now: Date) {
        let done = timers.filter { t in t.endDate.map { now >= $0 } ?? false }
        if !done.isEmpty {
            timers.removeAll { t in done.contains { $0.id == t.id } }
            let fs = FeatureSettings.shared
            let style = fs.preset(fs.timerPresetID).style
            for t in done {
                AlertCenter.shared.fire(ActiveAlert(title: L("タイマー終了", "Timer Done"),
                                                    detail: t.name,
                                                    style: style, snoozeMinutes: nil))
            }
        }
        if let p = phase, let e = endDate, now >= e {
            advance(from: p, notify: true)
        }
    }

    private func advance(from p: Phase, notify: Bool) {
        let fs = FeatureSettings.shared
        let style = fs.preset(fs.timerPresetID).style
        let next: Phase
        let minutes: Int
        if p == .work {
            completedWork += 1
            let long = completedWork % max(1, fs.pomodoroLongEvery) == 0
            next = long ? .longBreak : .shortBreak
            minutes = long ? fs.pomodoroLong : fs.pomodoroShort
            if notify {
                AlertCenter.shared.fire(ActiveAlert(title: L("作業時間が終わりました", "Focus Session Done"),
                                                    detail: L("\(minutes)分休憩しましょう", "Take a \(minutes)-min break"),
                                                    style: style, snoozeMinutes: nil))
            }
        } else {
            next = .work
            minutes = fs.pomodoroWork
            if notify {
                AlertCenter.shared.fire(ActiveAlert(title: L("休憩が終わりました", "Break Is Over"),
                                                    detail: L("次の\(minutes)分を始めましょう", "Start the next \(minutes) min"),
                                                    style: style, snoozeMinutes: nil))
            }
        }
        if fs.pomodoroAutoContinue || !notify {
            begin(next, seconds: TimeInterval(minutes * 60))
        } else {
            // 自動で進まないときは止めて、「次を開始」を押すまで待つ（回数は覚えておく）
            stopPomodoro()
            waitingNext = (next, minutes)
        }
    }

    // MARK: 表示の書式

    /// 残り時間。例：「4:05」「1:02:03」
    static func duration(_ seconds: Int) -> String {
        let r = max(0, seconds)
        return r >= 3600
            ? String(format: "%d:%02d:%02d", r / 3600, (r % 3600) / 60, r % 60)
            : String(format: "%d:%02d", r / 60, r % 60)
    }

    private static var clockFormatter: (key: String, formatter: DateFormatter)?

    /// 終わる時刻。12/24時間表示の設定に合わせる
    static func clockText(_ date: Date) -> String {
        let s = ClockSettings.shared
        let format = s.use24Hour ? "H:mm" : "h:mm a"
        let key = "\(s.locale.identifier)|\(format)|\(TimeZone.current.identifier)"
        if clockFormatter?.key != key {
            let f = DateFormatter()
            f.locale = s.locale
            f.dateFormat = format
            clockFormatter = (key, f)
        }
        return clockFormatter!.formatter.string(from: date)
    }
}

// MARK: - 時計の下に出す情報

enum InfoRow: Hashable {
    case pomodoro
    case timer(UUID)
    case event
    /// 予定の場所と会議のリンク（どちらかがあるときだけ）
    case eventDetail
    case deadline
    case world(UUID)
}

final class InfoModel: ObservableObject {
    static let shared = InfoModel()
    @Published private(set) var rows: [InfoRow] = []

    func refresh(_ now: Date) {
        let fs = FeatureSettings.shared
        let tm = TimerModel.shared
        var r: [InfoRow] = []
        if tm.isPomodoro { r.append(.pomodoro) }
        r += tm.sortedTimers(at: now).map { .timer($0.id) }
        if fs.calendarEnabled, let ev = CalendarService.shared.nextEvent,
           ev.start.timeIntervalSince(now) <= TimeInterval(fs.calendarShowWithinHours * 3600) {
            r.append(.event)
            if ev.location != nil || ev.link != nil { r.append(.eventDetail) }
        }
        if fs.showDeadline, fs.nearestDeadline(now) != nil { r.append(.deadline) }
        r += fs.worldCities.prefix(4).map { .world($0.id) }
        if r != rows { rows = r }
    }
}

// MARK: - 毎秒の見張り

/// アラーム・スヌーズ・タイマー・時報・予定を毎秒確かめる
final class Scheduler {
    static let shared = Scheduler()

    private var timer: Timer?
    /// アラームごとの次に鳴る日時
    private var armed: [UUID: Date] = [:]
    private var lastChimeKey = ""
    private var cancellables = Set<AnyCancellable>()

    func start() {
        rearm()
        FeatureSettings.shared.$alarms
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rearm() }
            .store(in: &cancellables)

        // タイマーを始めたり止めたりしたら、時計の下の欄をすぐ作り直す
        TimerModel.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { _ in InfoModel.shared.refresh(Date()) }
            .store(in: &cancellables)

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // スリープから戻ったらすぐ確かめる（過ぎてしまったアラームを知らせる）
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.tick() }
            .store(in: &cancellables)

        // 時間帯（タイムゾーン）や Mac の時計が変わったら、アラームの時刻・日付の書式・予定を計算し直す
        // （例：東京で7:00に合わせたアラームが、ロンドンに移動しても現地の7:00に鳴るように）
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemClockDidChange))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.timeSettingsChanged() }
            .store(in: &cancellables)
    }

    private func timeSettingsChanged() {
        NSTimeZone.resetSystemTimeZone()
        ClockFormatters.reset()
        CalendarService.shared.refreshSoon()
        armed = [:]
        rearm()
        tick()
        tick()
    }

    /// アラームを作り直したとき、次に鳴る日時を計算し直す
    private func rearm() {
        let now = Date()
        var next: [UUID: Date] = [:]
        for alarm in FeatureSettings.shared.alarms where alarm.enabled {
            // すでに予定している日時が変わらないなら、そのまま（同じ秒に作り直しても取りこぼさない）
            if let current = armed[alarm.id], current > now.addingTimeInterval(-1),
               current == alarm.nextFire(after: current.addingTimeInterval(-1)) {
                next[alarm.id] = current
            } else if let date = alarm.nextFire(after: now) {
                next[alarm.id] = date
            }
        }
        armed = next
    }

    private func tick() {
        let now = Date()
        checkAlarms(now)
        AlertCenter.shared.checkSnoozes(now)
        TimerModel.shared.tick(now)
        checkChime(now)
        CalendarService.shared.tick(now)
        InfoModel.shared.refresh(now)
    }

    private func checkAlarms(_ now: Date) {
        let fs = FeatureSettings.shared
        for (id, date) in armed where date <= now {
            guard let alarm = fs.alarms.first(where: { $0.id == id && $0.enabled }) else {
                armed[id] = nil
                continue
            }
            // 2分以上過ぎていたら、スリープ中で鳴らせなかったものとして知らせる
            let missed = now.timeIntervalSince(date) > 120
            AlertCenter.shared.fire(ActiveAlert(title: alarm.displayLabel, detail: alarm.timeText,
                                                style: fs.preset(alarm.presetID).style,
                                                snoozeMinutes: alarm.snoozeMinutes, missed: missed))
            if alarm.repeatKind == .once {
                armed[id] = nil
                fs.setAlarm(id, enabled: false)
            } else {
                armed[id] = alarm.nextFire(after: now)
            }
        }
    }

    private func checkChime(_ now: Date) {
        let fs = FeatureSettings.shared
        guard fs.chimeMode != .off else { return }
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        guard let hour = c.hour, let minute = c.minute, let second = c.second, second < 10 else { return }
        guard minute == 0 || (fs.chimeMode == .halfHourly && minute == 30) else { return }
        let key = "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)-\(hour)-\(minute)"
        guard key != lastChimeKey else { return }
        lastChimeKey = key
        if fs.chimeQuiet && Self.isQuiet(hour: hour, start: fs.chimeQuietStart, end: fs.chimeQuietEnd) { return }
        guard AlertCenter.shared.active == nil else { return }
        AlertCenter.shared.chime(sound: fs.chimeSound, volume: fs.chimeVolume, flash: fs.chimeFlash)
    }

    static func isQuiet(hour h: Int, start: Int, end: Int) -> Bool {
        if start == end { return false }
        return start < end ? (h >= start && h < end) : (h >= start || h < end)
    }
}
