import Foundation

/// Reproducible scan timings, independent of the user's logs and Gist.
@main enum ScanBenchmark {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: UsageCollectorEngine.codexHome).appendingPathComponent("sessions")
        guard NSHomeDirectory().contains("TokenUsageBench."), root.path.hasPrefix(NSHomeDirectory() + "/") else {
            fatalError("Run bash scripts/benchmark.sh")
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let row = Data((#"{"type":"token_usage_record","timestamp":"2026-01-01T12:34:56.789Z","payload":{"model":"gpt-5","usage":{"input_tokens":800,"cached_input_tokens":500,"output_tokens":200}}}"# + "\n").utf8)
        var archive = Data()
        for _ in 0..<100 { archive.append(row) }
        for i in 0..<200 {
            try archive.write(to: root.appendingPathComponent("archive-\(i).jsonl"))
        }
        let active = root.appendingPathComponent("live.jsonl")
        let filler = Data(("{\"type\":\"response_item\",\"payload\":{\"text\":\"" + String(repeating: "x", count: 8192) + "\"}}\n").utf8)
        var log = Data((#"{"type":"event_msg","payload":{"type":"user_message","message":"Demo"}}"# + "\n").utf8)
        for _ in 0..<4096 { log.append(filler); log.append(row) }
        try log.write(to: active)
        let engine = UsageCollectorEngine()
        func timed(_ engine: UsageCollectorEngine, extra: Int) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            let scan = engine.scan()
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            let count = scan.sessions.reduce(0) { $0 + $1.parsed.events.count }
            precondition(count == 24096 + extra && scan.sessions.count == 201)
            return ms
        }
        let cold = timed(engine, extra: 0)
        let warm = timed(engine, extra: 0)
        var samples: [Double] = []
        for i in 1...7 {
            let writer = try FileHandle(forWritingTo: active)
            try writer.seekToEnd()
            try writer.write(contentsOf: row)
            try writer.close()
            samples.append(timed(engine, extra: i))
        }
        let restart = timed(UsageCollectorEngine(), extra: 7)
        print("201 files, \(log.count) active bytes, 24,103 final calls")
        print(String(format: "cold %.1f ms, unchanged %.1f ms, append median %.1f ms, restart %.1f ms",
                     cold, warm, samples.sorted()[3], restart))
    }
}
