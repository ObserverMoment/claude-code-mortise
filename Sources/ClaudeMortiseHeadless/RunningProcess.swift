import Foundation

nonisolated enum RunningProcess {
  #if canImport(Darwin)
    static func startTime(of processID: pid_t) -> String? {
      var facts = proc_bsdinfo()
      let size = Int32(MemoryLayout<proc_bsdinfo>.size)
      guard proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &facts, size) == size else { return nil }

      return "\(facts.pbi_start_tvsec).\(facts.pbi_start_tvusec)"
    }
  #else
    private static let fieldsBetweenTheNameAndTheStartTime = 19

    // The process's name may hold spaces and brackets, so the fields are counted from the bracket that closes it.
    static func startTime(of processID: pid_t) -> String? {
      guard let facts = try? String(contentsOfFile: "/proc/\(processID)/stat", encoding: .utf8),
        let endOfTheName = facts.range(of: ") ", options: .backwards)
      else { return nil }

      let fields = facts[endOfTheName.upperBound...].split(separator: " ")
      guard fields.count > fieldsBetweenTheNameAndTheStartTime else { return nil }

      return String(fields[fieldsBetweenTheNameAndTheStartTime])
    }
  #endif
}
