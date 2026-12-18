import Combine
import Foundation

struct PowerStatistics: Equatable {
    let minimum: Double
    let mean: Double
    let maximum: Double
}

struct PowerSeries: Equatable {
    let domain: ClosedRange<TimeInterval>
    let runs: [[PowerSample]]
    let statistics: PowerStatistics?
}

/// Aggregates equally spaced readings without depending on the open panel's faster polling rate.
private struct PowerBucket: Codable {
    let start: TimeInterval
    private(set) var end: TimeInterval
    private(set) var sum: Double
    private(set) var count: Int
    private(set) var minimum: Double
    private(set) var maximum: Double

    init(_ sample: PowerSample) {
        start = sample.t
        end = sample.t
        sum = sample.watts
        count = 1
        minimum = sample.watts
        maximum = sample.watts
    }

    mutating func merge(_ next: PowerBucket) {
        end = next.end
        sum += next.sum
        count += next.count
        minimum = min(minimum, next.minimum)
        maximum = max(maximum, next.maximum)
    }

    var statistics: PowerStatistics {
        PowerStatistics(minimum: minimum, mean: sum / Double(count), maximum: maximum)
    }

    var midpoint: PowerSample {
        PowerSample(t: (start + end) / 2, watts: statistics.mean)
    }
}

/// Local history of the same system watts that feed the live chart.
@MainActor
final class PowerHistory: ObservableObject {
    @Published private(set) var day: PowerSeries?
    @Published private(set) var tenDays: PowerSeries?

    private static let oneDay: TimeInterval = 24 * 3600
    private static let sampleInterval: TimeInterval = 10
    private static let bucketInterval: TimeInterval = 5 * 60
    private static let maximumGap: TimeInterval = 60
    private static let retention: TimeInterval = 10 * oneDay + bucketInterval

    private let url: URL
    private var buckets: [PowerBucket] = []
    private var visible = false
    private var dirty = false
    private var nextRefresh: TimeInterval = 0
    private var nextSave: TimeInterval = 0

    init(url: URL? = nil) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WattBar", isDirectory: true)
        self.url = url ?? folder.appendingPathComponent("power-history.json")
        try? FileManager.default.createDirectory(at: self.url.deletingLastPathComponent(), withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: self.url),
           let saved = try? JSONDecoder().decode([PowerBucket].self, from: data) {
            let now = Date().timeIntervalSince1970
            buckets = saved.filter { $0.count > 0 && $0.start <= $0.end && $0.end <= now && $0.end >= now - Self.retention }
        }
    }

    func setVisible(_ visible: Bool) {
        self.visible = visible
        if visible { refresh(at: Date().timeIntervalSince1970) }
    }

    func record(_ sample: PowerSample) {
        guard sample.t.isFinite, sample.watts.isFinite, sample.watts > 0 else { return }
        let now = sample.t

        if let last = buckets.last, last.end > now {
            // A backward clock adjustment must leave the series in chronological order.
            buckets.removeAll { $0.end > now }
            nextRefresh = 0
            nextSave = 0
        }

        let readingStart = Self.intervalStart(now, length: Self.sampleInterval)
        if let last = buckets.last, last.end >= readingStart { return }

        let point = PowerBucket(sample)
        let bucketStart = Self.intervalStart(now, length: Self.bucketInterval)
        if let last = buckets.last, last.start >= bucketStart, now - last.end <= Self.maximumGap {
            buckets[buckets.count - 1].merge(point)
        } else {
            buckets.append(point)
        }

        dirty = true
        if now >= nextSave { save(at: now) }
        if visible && now >= nextRefresh { refresh(at: now) }
    }

    func save(at now: TimeInterval = Date().timeIntervalSince1970) {
        guard dirty else { return }
        nextSave = now + Self.bucketInterval
        buckets.removeAll { $0.end < now - Self.retention }
        do {
            let data = try JSONEncoder().encode(buckets)
            try data.write(to: url, options: .atomic)
            dirty = false
        } catch {
            NSLog("WattBar: could not save power history: %@", error.localizedDescription)
        }
    }

    private func refresh(at now: TimeInterval) {
        day = series(now: now, span: Self.oneDay, resolution: Self.bucketInterval)
        tenDays = series(now: now, span: 10 * Self.oneDay, resolution: 3600)
        nextRefresh = now + 30
    }

    private func series(now: TimeInterval, span: TimeInterval, resolution: TimeInterval) -> PowerSeries {
        let start = now - span
        var summary: PowerBucket?
        var group: PowerBucket?
        var runs: [[PowerSample]] = []
        var run: [PowerSample] = []

        for bucket in buckets where bucket.start >= start && bucket.end <= now {
            if summary == nil { summary = bucket } else { summary?.merge(bucket) }

            guard let previous = group else {
                group = bucket
                continue
            }
            let interrupted = bucket.start - previous.end > Self.maximumGap
            if !interrupted && Self.intervalStart(bucket.start, length: resolution) == Self.intervalStart(previous.start, length: resolution) {
                group?.merge(bucket)
                continue
            }

            run.append(previous.midpoint)
            if interrupted {
                runs.append(run)
                run = []
            }
            group = bucket
        }
        if let group {
            run.append(group.midpoint)
            runs.append(run)
        }
        return PowerSeries(domain: start...now, runs: runs, statistics: summary?.statistics)
    }

    private static func intervalStart(_ time: TimeInterval, length: TimeInterval) -> TimeInterval {
        floor(time / length) * length
    }
}
