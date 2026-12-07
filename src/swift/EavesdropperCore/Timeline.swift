public func silenceToInsert(written: Int64, elapsed: Double, sampleRate: Double,
                            tolerance: Double = 0.05, maxGap: Double = 60) -> Int64 {
    guard elapsed > 0, sampleRate > 0 else { return 0 }
    let gap = Int64(elapsed * sampleRate) - written
    guard Double(gap) > tolerance * sampleRate else { return 0 }
    return min(gap, Int64(maxGap * sampleRate))
}
