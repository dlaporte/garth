import Foundation

enum FitLevel: String, Codable, Comparable {
    case runsWell, tight, wontFit
    private var rank: Int { self == .runsWell ? 0 : self == .tight ? 1 : 2 }
    static func < (a: FitLevel, b: FitLevel) -> Bool { a.rank < b.rank }
}

/// `weightsBytes` is the model file alone (it sets the speed); `totalBytes` adds the projector, the cache and the overhead.
struct FitEstimate: Equatable { var level: FitLevel; var totalBytes: Int64; var weightsBytes: Int64; var cacheBytes: Int64; var tokensPerSecond: Double; var context: Int }

struct DeviceBudget: Codable, Equatable {
    var gpuBytes: Int64              // Metal recommendedMaxWorkingSetSize, supplied by the app layer
    var speedConstant: Double = 66   // tok/s × GB of weights; measured: 11 tok/s with 6.0 GB of weights
}

/// Predicts whether a model fits in GPU memory before it is downloaded.
/// Calibrated on the 8 GB phone: 6.0 GB of weights + 0.63 GB projector at 16k context (4-bit cache) runs but is close,
/// and the same model at 64k with a full-precision cache dies with GPU out-of-memory.
enum FitEstimator {
    static let overheadBytes: Int64 = 400_000_000   // compute buffers, roughly constant across models
    static let runsWellShare = 0.72, tightShare = 0.96
    static let contextSizes = [4096, 8192, 16384, 32768, 65536, 131072, 262144]     // the windows a model can be given
    static let compactFrom = 16384                  // the app switches to the 4-bit cache at this context
    static let compactRatio = 3.5                   // f16 → Q4_0

    /// Attention cache size: K and V, f16, for every layer that has one.
    /// Without usable header values it falls back to 1.5 × √parameters bytes per token at full precision: within about
    /// 2× for plain transformers from 1B to 30B (cache grows with depth × width, parameters with depth × width²), and
    /// nearly 4× too high for hybrids such as the 27B model, so the header is worth fetching before saying "won't fit".
    /// With neither header nor parameter count it returns 0; `estimate` guesses the count from the file size first.
    static func kvBytes(context: Int, info: GGUFInfo?, parameterCount: Int64?, compact: Bool) -> Int64 {
        var perToken = 0.0
        if let i = info, let blocks = i.blockCount, let headsKV = i.headCountKV ?? i.headCount {
            let fallback = i.embeddingLength.flatMap { e in i.headCount.flatMap { $0 > 0 ? e / $0 : nil } }
            if let k = i.keyLength ?? fallback {
                // hybrid models: the recurrent-state layers hold no per-token cache
                let layers = max(1, blocks / max(1, i.fullAttentionInterval ?? 1))
                perToken = Double(layers * headsKV * (k + (i.valueLength ?? k)) * 2)
            }
        }
        if perToken == 0, let p = parameterCount ?? info?.parameterCount, p > 0 { perToken = 1.5 * Double(p).squareRoot() }
        return Int64(perToken * Double(context) / (compact ? compactRatio : 1))
    }

    /// `compact` nil follows the app's rule (4-bit cache from 16k context up).
    static func estimate(modelBytes: Int64, mmprojBytes: Int64, context: Int, info: GGUFInfo?, parameterCount: Int64?,
                         budget: DeviceBudget, compact: Bool? = nil) -> FitEstimate {
        // no count anywhere: assume a typical 4-bit file, about 4.85 bits per weight
        let params = parameterCount ?? info?.parameterCount ?? Int64(Double(modelBytes) * 8 / 4.85)
        let cache = kvBytes(context: context, info: info, parameterCount: params, compact: compact ?? (context >= compactFrom))
        let total = modelBytes + mmprojBytes + cache + overheadBytes
        let share = Double(total) / Double(max(budget.gpuBytes, 1))
        return FitEstimate(level: share <= runsWellShare ? .runsWell : share <= tightShare ? .tight : .wontFit,
                           totalBytes: total, weightsBytes: modelBytes, cacheBytes: cache,
                           tokensPerSecond: budget.speedConstant / max(Double(modelBytes) / 1e9, 0.05), context: context)
    }

    /// Largest of 16384/8192/4096 that is not wontFit and within the trained context; 4096 when nothing qualifies.
    static func bestContext(modelBytes: Int64, mmprojBytes: Int64, trainedContext: Int?, info: GGUFInfo?,
                            parameterCount: Int64?, budget: DeviceBudget, compact: Bool? = nil) -> Int {
        let trained = trainedContext ?? info?.contextLength ?? .max
        for c in [16384, 8192] where c <= trained {
            if estimate(modelBytes: modelBytes, mmprojBytes: mmprojBytes, context: c, info: info,
                        parameterCount: parameterCount, budget: budget, compact: compact).level < .wontFit { return c }
        }
        return 4096
    }
}
