import Foundation

/// Compact, privacy-first local speaker voiceprint profile stored exclusively on disk.
public struct SpeakerVoiceprint: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var displayName: String
    public var embedding: [Float]
    public var sampleCount: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        displayName: String,
        embedding: [Float],
        sampleCount: Int = 1,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.embedding = embedding
        self.sampleCount = sampleCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Result of matching an extracted acoustic embedding against enrolled local voiceprints.
public struct VoiceprintMatch: Equatable, Sendable {
    public let voiceprintID: String
    public let displayName: String
    public let similarity: Float

    public init(voiceprintID: String, displayName: String, similarity: Float) {
        self.voiceprintID = voiceprintID
        self.displayName = displayName
        self.similarity = similarity
    }
}

/// Deterministic, pure-Foundation acoustic voiceprint extractor producing a 24-dimensional
/// L2-normalized embedding capturing vocal-tract spectral profile, pitch (F0), and spectral shape.
public enum SpeakerVoiceprintExtractor {
    public static let embeddingDimension = 24
    public static let filterbankBandCount = 16
    public static let minimumVoicedDurationSeconds: Double = 0.6
    public static let silenceRMSThreshold: Double = 0.012

    /// Extracts an L2-normalized 24-dimensional acoustic voiceprint from mono PCM audio.
    ///
    /// Returns `nil` if the audio contains fewer than 0.6 seconds of voiced frames (RMS >= 0.012)
    /// or if the extracted feature vector is degenerate.
    public static func extractEmbedding(
        from16kHzPCM samples: [Float],
        sampleRate: Double = 16_000
    ) -> [Float]? {
        guard sampleRate > 0, !samples.isEmpty else { return nil }

        let frameSize = max(64, Int(round(sampleRate * 0.025)))
        let hopSize = max(32, Int(round(sampleRate * 0.010)))
        guard samples.count >= frameSize else { return nil }

        let minFrequency = 80.0
        let maxFrequency = min(7_200.0, sampleRate * 0.45)
        guard maxFrequency > minFrequency else { return nil }

        let fftSize = nextPowerOfTwo(atLeast: frameSize)
        let binCount = (fftSize / 2) + 1
        let hannWindow = makeHannWindow(length: frameSize)
        let filterbank = makeLogFilterbank(
            bandCount: filterbankBandCount,
            minFrequency: minFrequency,
            maxFrequency: maxFrequency,
            fftSize: fftSize,
            sampleRate: sampleRate
        )

        let minF0Lag = max(1, Int(floor(sampleRate / 420.0)))
        let maxF0Lag = min(frameSize - 16, Int(ceil(sampleRate / 65.0)))

        var totalFrameCount = 0
        var voicedFrameCount = 0

        var frameBandVectors: [[Double]] = []
        var f0Estimates: [Double] = []
        var zcrSum: Double = 0
        var centroidSum: Double = 0
        var rolloffSum: Double = 0

        var centeredFrame = [Double](repeating: 0, count: frameSize)
        var windowedFrame = [Double](repeating: 0, count: frameSize)

        var offset = 0
        while offset + frameSize <= samples.count {
            totalFrameCount += 1

            var mean: Double = 0
            var hasNonFinite = false
            for i in 0..<frameSize {
                let value = Double(samples[offset + i])
                if !value.isFinite {
                    hasNonFinite = true
                    break
                }
                mean += value
            }
            if hasNonFinite {
                offset += hopSize
                continue
            }
            mean /= Double(frameSize)

            var energy: Double = 0
            for i in 0..<frameSize {
                let c = Double(samples[offset + i]) - mean
                centeredFrame[i] = c
                energy += c * c
            }

            let rms = sqrt(energy / Double(frameSize))
            if rms < silenceRMSThreshold {
                offset += hopSize
                continue
            }

            voicedFrameCount += 1

            // Gain-normalize the voiced frame so embeddings are volume-invariant.
            let invRMS = 1.0 / rms
            var crossings = 0
            var previousSample: Double = 0
            for i in 0..<frameSize {
                let normalized = centeredFrame[i] * invRMS
                centeredFrame[i] = normalized
                windowedFrame[i] = normalized * hannWindow[i]
                if i > 0 {
                    if (previousSample >= 0 && normalized < 0) || (previousSample < 0 && normalized >= 0) {
                        crossings += 1
                    }
                }
                previousSample = normalized
            }
            zcrSum += Double(crossings) / Double(frameSize - 1)

            // DFT power spectrum via radix-2 FFT.
            let power = fftPowerSpectrum(realInput: windowedFrame, fftSize: fftSize)

            // 16 log-spaced filterbank log-energies, mean-centered per frame to capture spectral shape.
            var logBandEnergies = [Double](repeating: 0, count: filterbankBandCount)
            var logMean: Double = 0
            for band in 0..<filterbankBandCount {
                var bandPower: Double = 0
                for (bin, weight) in filterbank[band] {
                    bandPower += weight * power[bin]
                }
                let logEnergy = log(max(bandPower, 0.0) + 1e-7)
                logBandEnergies[band] = logEnergy
                logMean += logEnergy
            }
            logMean /= Double(filterbankBandCount)
            for band in 0..<filterbankBandCount {
                logBandEnergies[band] -= logMean
            }
            frameBandVectors.append(logBandEnergies)

            // Spectral centroid and 85% rolloff frequency.
            let binHz = sampleRate / Double(fftSize)
            var totalSpectralPower: Double = 0
            var weightedFreqSum: Double = 0
            for k in 1..<binCount {
                let p = power[k]
                totalSpectralPower += p
                weightedFreqSum += (Double(k) * binHz) * p
            }
            if totalSpectralPower > 1e-15 {
                let centroid = weightedFreqSum / totalSpectralPower
                centroidSum += centroid

                let rolloffTarget = 0.85 * totalSpectralPower
                var cumulative: Double = 0
                var rolloffFreq = Double(binCount - 1) * binHz
                for k in 1..<binCount {
                    cumulative += power[k]
                    if cumulative >= rolloffTarget {
                        rolloffFreq = Double(k) * binHz
                        break
                    }
                }
                rolloffSum += rolloffFreq
            } else {
                centroidSum += 1_000.0
                rolloffSum += 2_500.0
            }

            // Fundamental pitch (F0) estimate via normalized autocorrelation with first-peak selection.
            if minF0Lag < maxF0Lag,
               let f0 = estimatePitchHz(
                   normalizedFrame: centeredFrame,
                   sampleRate: sampleRate,
                   minLag: minF0Lag,
                   maxLag: maxF0Lag
               )
            {
                f0Estimates.append(f0)
            }

            offset += hopSize
        }

        guard voicedFrameCount > 0, totalFrameCount > 0 else { return nil }
        let voicedDuration = Double(voicedFrameCount) * (Double(hopSize) / sampleRate)
        guard voicedDuration >= minimumVoicedDurationSeconds else { return nil }

        // Aggregate filterbank mean and variance across voiced frames.
        let countDouble = Double(voicedFrameCount)
        var bandMean = [Double](repeating: 0, count: filterbankBandCount)
        for vec in frameBandVectors {
            for b in 0..<filterbankBandCount {
                bandMean[b] += vec[b]
            }
        }
        for b in 0..<filterbankBandCount {
            bandMean[b] /= countDouble
        }

        var bandStd = [Double](repeating: 0, count: filterbankBandCount)
        for vec in frameBandVectors {
            for b in 0..<filterbankBandCount {
                let diff = vec[b] - bandMean[b]
                bandStd[b] += diff * diff
            }
        }
        for b in 0..<filterbankBandCount {
            bandStd[b] = sqrt(bandStd[b] / countDouble)
        }

        let lowBandStd = bandStd[0..<8].reduce(0, +) / 8.0
        let highBandStd = bandStd[8..<16].reduce(0, +) / 8.0

        // Fundamental pitch statistics: median F0, IQR F0, and voiced frame ratio.
        let sortedF0 = f0Estimates.sorted()
        let medianF0 = percentile(sortedF0, p: 0.50)
        let q25F0 = percentile(sortedF0, p: 0.25)
        let q75F0 = percentile(sortedF0, p: 0.75)
        let iqrF0 = max(0.0, q75F0 - q25F0)
        let voicedRatio = Double(voicedFrameCount) / Double(totalFrameCount)

        // Zero-crossing rate, spectral centroid, and spectral rolloff means.
        let zcrMean = zcrSum / countDouble
        let centroidMean = centroidSum / countDouble
        let rolloffMean = rolloffSum / countDouble

        // Assemble the 24-dimensional voiceprint vector.
        var features = [Float](repeating: 0, count: embeddingDimension)
        for b in 0..<filterbankBandCount {
            features[b] = Float(bandMean[b] / 4.0)
        }
        features[16] = Float(min(lowBandStd / 2.0, 2.0))
        features[17] = Float(min(highBandStd / 2.0, 2.0))
        features[18] = medianF0 > 0 ? Float(log2(medianF0 / 165.0) * 1.5) : 0
        features[19] = medianF0 > 0 ? Float(min((iqrF0 / medianF0) * 2.0, 2.0)) : 0
        features[20] = Float((voicedRatio - 0.5) * 0.5)
        features[21] = Float(max(-2.0, min(2.0, (zcrMean - 0.10) * 3.0)))
        features[22] = Float(log2(max(centroidMean, 80.0) / 1_000.0) * 0.8)
        features[23] = Float(log2(max(rolloffMean, 120.0) / 2_500.0) * 0.8)

        guard let normalized = l2NormalizeIfValid(features) else { return nil }
        return normalized
    }

    /// Computes cosine similarity in `[-1, 1]` between two equal-length embeddings.
    /// For L2-normalized vectors, this is equivalent to their dot product.
    public static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        guard !lhs.isEmpty, lhs.count == rhs.count else { return 0 }
        var dot: Double = 0
        var normL: Double = 0
        var normR: Double = 0
        for i in 0..<lhs.count {
            let a = Double(lhs[i])
            let b = Double(rhs[i])
            guard a.isFinite, b.isFinite else { return 0 }
            dot += a * b
            normL += a * a
            normR += b * b
        }
        let denom = sqrt(normL) * sqrt(normR)
        guard denom > 1e-12 else { return 0 }
        return Float(max(-1.0, min(1.0, dot / denom)))
    }

    static func l2NormalizeIfValid(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        var sumSquares: Double = 0
        for value in vector {
            let d = Double(value)
            guard d.isFinite else { return nil }
            sumSquares += d * d
        }
        let norm = sqrt(sumSquares)
        guard norm > 1e-12 else { return nil }
        return vector.map { Float(Double($0) / norm) }
    }

    // MARK: - DSP Helpers

    private static func nextPowerOfTwo(atLeast n: Int) -> Int {
        var value = 1
        while value < n {
            value <<= 1
        }
        return value
    }

    private static func makeHannWindow(length: Int) -> [Double] {
        guard length > 1 else { return [1.0] }
        let denom = Double(length - 1)
        return (0..<length).map { i in
            0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / denom))
        }
    }

    /// Builds triangular log-spaced DFT filterbank weights covering `[minFrequency, maxFrequency]`.
    private static func makeLogFilterbank(
        bandCount: Int,
        minFrequency: Double,
        maxFrequency: Double,
        fftSize: Int,
        sampleRate: Double
    ) -> [[(bin: Int, weight: Double)]] {
        let binCount = (fftSize / 2) + 1
        let binHz = sampleRate / Double(fftSize)
        let ratio = pow(maxFrequency / minFrequency, 1.0 / Double(max(1, bandCount - 1)))

        let centers: [Double] = (0..<bandCount).map { band in
            minFrequency * pow(ratio, Double(band))
        }

        var filters: [[(bin: Int, weight: Double)]] = []
        filters.reserveCapacity(bandCount)

        for band in 0..<bandCount {
            let fCenter = centers[band]
            let fLow = band == 0 ? max(binHz * 0.5, minFrequency / ratio) : centers[band - 1]
            let fHigh = band == bandCount - 1 ? min(sampleRate * 0.5, maxFrequency * ratio) : centers[band + 1]

            var entries: [(bin: Int, weight: Double)] = []
            let startBin = max(1, Int(floor(fLow / binHz)))
            let endBin = min(binCount - 1, Int(ceil(fHigh / binHz)))

            if startBin <= endBin {
                for bin in startBin...endBin {
                    let freq = Double(bin) * binHz
                    if freq <= fLow || freq >= fHigh {
                        continue
                    }
                    let weight: Double
                    if freq <= fCenter {
                        weight = (freq - fLow) / max(1e-9, fCenter - fLow)
                    } else {
                        weight = (fHigh - freq) / max(1e-9, fHigh - fCenter)
                    }
                    if weight > 0 {
                        entries.append((bin: bin, weight: weight))
                    }
                }
            }

            if entries.isEmpty {
                let nearestBin = min(binCount - 1, max(1, Int(round(fCenter / binHz))))
                entries.append((bin: nearestBin, weight: 1.0))
            }

            filters.append(entries)
        }

        return filters
    }

    private static func fftPowerSpectrum(realInput: [Double], fftSize: Int) -> [Double] {
        var real = realInput
        if real.count < fftSize {
            real.append(contentsOf: repeatElement(0.0, count: fftSize - real.count))
        }
        var imag = [Double](repeating: 0.0, count: fftSize)

        var j = 0
        for i in 1..<fftSize {
            var bit = fftSize >> 1
            while (j & bit) != 0 {
                j ^= bit
                bit >>= 1
            }
            j ^= bit
            if i < j {
                real.swapAt(i, j)
            }
        }

        var length = 2
        while length <= fftSize {
            let halfLength = length >> 1
            let angleStep = -2.0 * Double.pi / Double(length)
            let wStepReal = cos(angleStep)
            let wStepImag = sin(angleStep)

            var start = 0
            while start < fftSize {
                var wReal = 1.0
                var wImag = 0.0
                for k in 0..<halfLength {
                    let evenIdx = start + k
                    let oddIdx = evenIdx + halfLength

                    let oddReal = real[oddIdx]
                    let oddImag = imag[oddIdx]
                    let tReal = wReal * oddReal - wImag * oddImag
                    let tImag = wReal * oddImag + wImag * oddReal

                    real[oddIdx] = real[evenIdx] - tReal
                    imag[oddIdx] = imag[evenIdx] - tImag
                    real[evenIdx] += tReal
                    imag[evenIdx] += tImag

                    let nextWReal = wReal * wStepReal - wImag * wStepImag
                    wImag = wReal * wStepImag + wImag * wStepReal
                    wReal = nextWReal
                }
                start += length
            }
            length <<= 1
        }

        let binCount = (fftSize / 2) + 1
        var power = [Double](repeating: 0.0, count: binCount)
        let scale = 1.0 / Double(fftSize)
        for k in 0..<binCount {
            let r = real[k] * scale
            let im = imag[k] * scale
            power[k] = r * r + im * im
        }
        return power
    }

    /// Estimates fundamental frequency (F0) via normalized autocorrelation, selecting the
    /// earliest strong peak to prevent octave-halving errors.
    private static func estimatePitchHz(
        normalizedFrame: [Double],
        sampleRate: Double,
        minLag: Int,
        maxLag: Int
    ) -> Double? {
        let n = normalizedFrame.count
        guard minLag >= 1, maxLag > minLag, maxLag < n else { return nil }

        let lagCount = maxLag - minLag + 1
        var correlations = [Double](repeating: 0.0, count: lagCount)
        var maxCorrelation: Double = -1.0

        for lag in minLag...maxLag {
            let overlap = n - lag
            var dot: Double = 0
            var energyA: Double = 0
            var energyB: Double = 0
            for i in 0..<overlap {
                let a = normalizedFrame[i]
                let b = normalizedFrame[i + lag]
                dot += a * b
                energyA += a * a
                energyB += b * b
            }
            let denom = sqrt(energyA * energyB)
            let corr = denom > 1e-12 ? dot / denom : 0.0
            correlations[lag - minLag] = corr
            if corr > maxCorrelation {
                maxCorrelation = corr
            }
        }

        guard maxCorrelation >= 0.35 else { return nil }
        let peakThreshold = maxCorrelation * 0.85

        // Select the first local maximum at or above `peakThreshold` to avoid picking 2*T0.
        var chosenIndex: Int?
        if lagCount >= 3 {
            for idx in 1..<(lagCount - 1) {
                let c = correlations[idx]
                if c >= peakThreshold && c >= correlations[idx - 1] && c >= correlations[idx + 1] {
                    chosenIndex = idx
                    break
                }
            }
        }

        let bestIndex: Int
        if let chosenIndex {
            bestIndex = chosenIndex
        } else {
            var globalIdx = 0
            for idx in 1..<lagCount where correlations[idx] > correlations[globalIdx] {
                globalIdx = idx
            }
            bestIndex = globalIdx
        }

        var refinedLag = Double(minLag + bestIndex)
        if bestIndex > 0 && bestIndex < lagCount - 1 {
            let y0 = correlations[bestIndex - 1]
            let y1 = correlations[bestIndex]
            let y2 = correlations[bestIndex + 1]
            let denom = y0 - 2.0 * y1 + y2
            if abs(denom) > 1e-12 {
                let delta = 0.5 * (y0 - y2) / denom
                if abs(delta) <= 1.0 {
                    refinedLag += delta
                }
            }
        }

        guard refinedLag > 0 else { return nil }
        return sampleRate / refinedLag
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let clampedP = max(0.0, min(1.0, p))
        let position = clampedP * Double(sorted.count - 1)
        let lower = Int(floor(position))
        let upper = min(sorted.count - 1, lower + 1)
        let fraction = position - Double(lower)
        return sorted[lower] + fraction * (sorted[upper] - sorted[lower])
    }
}

/// Thread-safe, strictly local-only persistence store for opt-in speaker voiceprints.
///
/// Voiceprints are saved atomically with POSIX `0600` permissions, never uploaded,
/// and support individual deletion as well as 1-click complete deletion from disk.
public final class SpeakerVoiceprintStore: @unchecked Sendable {
    public static let ambiguityMargin: Float = 0.03

    public let fileURL: URL

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "omnicadence.voiceprint.io", qos: .utility)
    private var voiceprints: [SpeakerVoiceprint] = []

    public static func defaultFileURL(
        applicationSupportURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL {
        let base = applicationSupportURL
            ?? URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
                .appending(path: "Library", directoryHint: .isDirectory)
                .appending(path: "Application Support", directoryHint: .isDirectory)
        return base
            .appending(path: "OmniCadence", directoryHint: .isDirectory)
            .appending(path: "speaker-voiceprints.json", directoryHint: .notDirectory)
    }

    public init(fileURL: URL = SpeakerVoiceprintStore.defaultFileURL()) {
        self.fileURL = fileURL
        self.voiceprints = Self.loadFromDisk(fileURL: fileURL)
    }

    public func allVoiceprints() -> [SpeakerVoiceprint] {
        lock.lock()
        defer { lock.unlock() }
        return voiceprints
    }

    /// Enrolls a speaker voiceprint or updates an existing speaker (case-insensitive by
    /// `displayName`) by computing a sample-count-weighted running average and L2 re-normalizing.
    @discardableResult
    public func enroll(displayName: String, embedding: [Float]) -> SpeakerVoiceprint {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalName = trimmed.isEmpty ? "Speaker" : trimmed
        let normalizedInput = SpeakerVoiceprintExtractor.l2NormalizeIfValid(embedding) ?? embedding
        let now = Date()

        let snapshot: [SpeakerVoiceprint]
        lock.lock()
        let result: SpeakerVoiceprint
        if let existingIndex = voiceprints.firstIndex(where: {
            $0.displayName.lowercased() == canonicalName.lowercased()
        }) {
            var existing = voiceprints[existingIndex]
            let newSampleCount = max(1, existing.sampleCount) + 1
            if existing.embedding.count == normalizedInput.count, !normalizedInput.isEmpty {
                let existingWeight = Float(max(1, existing.sampleCount))
                let denom = Float(newSampleCount)
                var averaged = [Float](repeating: 0, count: normalizedInput.count)
                for i in 0..<normalizedInput.count {
                    averaged[i] = (existing.embedding[i] * existingWeight + normalizedInput[i]) / denom
                }
                existing.embedding = SpeakerVoiceprintExtractor.l2NormalizeIfValid(averaged) ?? normalizedInput
            } else {
                existing.embedding = normalizedInput
            }
            existing.displayName = canonicalName
            existing.sampleCount = newSampleCount
            existing.updatedAt = now
            voiceprints[existingIndex] = existing
            result = existing
        } else {
            let created = SpeakerVoiceprint(
                id: UUID().uuidString,
                displayName: canonicalName,
                embedding: normalizedInput,
                sampleCount: 1,
                createdAt: now,
                updatedAt: now
            )
            voiceprints.append(created)
            result = created
        }
        snapshot = voiceprints
        lock.unlock()

        let url = fileURL
        ioQueue.sync {
            Self.persistAtomically(snapshot, to: url)
        }
        return result
    }

    /// Matches an embedding against enrolled local voiceprints.
    ///
    /// Returns the highest-similarity match meeting `minimumSimilarity`, or `nil` if no speaker
    /// exceeds the threshold or if the top-2 speakers are closer than `0.03` (ambiguity guard).
    public func match(embedding: [Float], minimumSimilarity: Float = 0.86) -> VoiceprintMatch? {
        guard !embedding.isEmpty else { return nil }

        lock.lock()
        let snapshot = voiceprints
        lock.unlock()

        guard !snapshot.isEmpty else { return nil }

        // Single-pass top-2 tracking (zero intermediate array allocation or O(K log K) sort).
        var best: (voiceprint: SpeakerVoiceprint, similarity: Float)?
        var secondBest: (voiceprint: SpeakerVoiceprint, similarity: Float)?

        for candidate in snapshot {
            guard candidate.embedding.count == embedding.count else { continue }
            let similarity = SpeakerVoiceprintExtractor.cosineSimilarity(embedding, candidate.embedding)
            if let currentBest = best {
                if similarity > currentBest.similarity || (similarity == currentBest.similarity && candidate.id < currentBest.voiceprint.id) {
                    secondBest = currentBest
                    best = (candidate, similarity)
                } else if secondBest == nil
                    || similarity > secondBest!.similarity
                    || (similarity == secondBest!.similarity && candidate.id < secondBest!.voiceprint.id)
                {
                    secondBest = (candidate, similarity)
                }
            } else {
                best = (candidate, similarity)
            }
        }

        guard let winner = best, winner.similarity >= minimumSimilarity else { return nil }

        if let runnerUp = secondBest {
            let margin = winner.similarity - runnerUp.similarity
            if margin < Self.ambiguityMargin {
                return nil
            }
        }

        return VoiceprintMatch(
            voiceprintID: winner.voiceprint.id,
            displayName: winner.voiceprint.displayName,
            similarity: winner.similarity
        )
    }

    /// Deletes a single enrolled speaker voiceprint by ID and updates the local file.
    public func delete(id: String) {
        lock.lock()
        let originalCount = voiceprints.count
        voiceprints.removeAll { $0.id == id }
        let changed = voiceprints.count != originalCount
        let snapshot = voiceprints
        lock.unlock()

        guard changed else { return }
        let url = fileURL
        ioQueue.sync {
            Self.persistAtomically(snapshot, to: url)
        }
    }

    /// 1-click privacy wipe: clears all in-memory voiceprints and removes the file from disk.
    public func deleteAll() {
        lock.lock()
        voiceprints.removeAll()
        lock.unlock()

        let url = fileURL
        ioQueue.sync {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Local Persistence

    private static func loadFromDisk(fileURL: URL) -> [SpeakerVoiceprint] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL)
        else {
            return []
        }
        let decoder = JSONDecoder()
        return (try? decoder.decode([SpeakerVoiceprint].self, from: data)) ?? []
    }

    private static func persistAtomically(_ voiceprints: [SpeakerVoiceprint], to fileURL: URL) {
        let fileManager = FileManager.default
        let parentDir = fileURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(voiceprints)

            let tempURL = parentDir.appending(
                path: ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp",
                directoryHint: .notDirectory
            )
            defer {
                if fileManager.fileExists(atPath: tempURL.path) {
                    try? fileManager.removeItem(at: tempURL)
                }
            }

            let created = fileManager.createFile(
                atPath: tempURL.path,
                contents: data,
                attributes: [.posixPermissions: NSNumber(value: Int16(0o600))]
            )
            guard created else { return }

            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: tempURL.path
            )

            if fileManager.fileExists(atPath: fileURL.path) {
                _ = try fileManager.replaceItemAt(fileURL, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: fileURL)
            }

            try fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: fileURL.path
            )
        } catch {
            // Local persistence errors are ignored so voiceprint matching never crashes capture.
        }
    }
}
