import Foundation

/// Compares pictures of a smaller copy with the original, the way an eye would: by the parts of a picture that suffered most.
///
/// The measure is called structural similarity. Of the measures tried on copies of real videos, made by two encoders,
/// the average of the weakest parts agreed best with VMAF, which was made from the opinions of many people.
enum Match {
    /// From here on, people don't see a difference next to each other.
    static let same = 0.978
    /// From here on, they only see it when they look for it.
    static let slightlySofter = 0.97
    /// Fine enough to notice when something gets softer. Noise is finer than that, and nobody misses it.
    private static let lines = 540.0

    struct Size: Equatable {
        let width: Int
        let height: Int
    }

    /// What pictures of this size are reduced to before they are compared. Copies use the size of their original.
    static func grid(width: Int, height: Int) -> Size {
        let factor = max(1, (Double(min(width, height)) / lines).rounded())
        return Size(width: max(8, Int(Double(width) / factor)), height: max(8, Int(Double(height) / factor)))
    }

    /// The brightness of one picture, reduced to a grid.
    struct Picture {
        let size: Size
        /// From 0 to 255, row by row.
        let values: [Float]

        init(size: Size, values: [Float]) {
            self.size = size
            self.values = values
        }

        /// Reads the brightness as a decoder writes it: one byte for each point, or two for deep colour.
        init(_ base: UnsafeRawPointer, width: Int, height: Int, rowBytes: Int, isDeep: Bool, grid: Size) {
            let columns = Reach.all(from: width, to: grid.width)
            let rows = Reach.all(from: height, to: grid.height)
            var values = [Float](repeating: 0, count: grid.width * grid.height)
            var line = [Float](repeating: 0, count: grid.width)
            values.withUnsafeMutableBufferPointer { values in
                line.withUnsafeMutableBufferPointer { line in
                    for (y, row) in rows.enumerated() {
                        for source in row.first...row.last {
                            let start = base + source * rowBytes
                            if isDeep {
                                Self.reduce(start.assumingMemoryBound(to: UInt16.self), columns, 1 / 256, into: line)
                            } else {
                                Self.reduce(start.assumingMemoryBound(to: UInt8.self), columns, 1, into: line)
                            }
                            let weight = row.weight(of: source)
                            for x in 0..<grid.width { values[y * grid.width + x] += weight * line[x] }
                        }
                    }
                }
            }
            self.init(size: grid, values: values)
        }

        @inline(__always)
        private static func reduce<Value: BinaryInteger>(
            _ source: UnsafePointer<Value>, _ columns: [Reach], _ scale: Float, into line: UnsafeMutableBufferPointer<Float>
        ) {
            for (x, column) in columns.enumerated() {
                // Whole numbers in the middle, and parts of a point only at both ends.
                var middle = 0
                if column.last > column.first + 1 {
                    for index in (column.first + 1)..<column.last { middle &+= Int(truncatingIfNeeded: source[index]) }
                }
                var sum = Float(middle) * column.inner + Float(Int(truncatingIfNeeded: source[column.first])) * column.start
                if column.last > column.first { sum += Float(Int(truncatingIfNeeded: source[column.last])) * column.end }
                line[x] = sum * scale
            }
        }
    }

    /// Which points of a line end up in one point of the reduced line, and how much each of them counts.
    private struct Reach {
        let first: Int
        let last: Int
        let start: Float
        let inner: Float
        let end: Float

        func weight(of index: Int) -> Float { index == first ? start : index == last ? end : inner }

        static func all(from count: Int, to target: Int) -> [Reach] {
            let step = Double(count) / Double(target)
            return (0..<target).map { index in
                let low = Double(index) * step
                let high = min(Double(count), low + step)
                let first = min(count - 1, Int(low))
                let last = max(first, min(count - 1, Int((high - 1e-6).rounded(.down))))
                guard last > first else { return Reach(first: first, last: first, start: 1, inner: 0, end: 0) }
                return Reach(
                    first: first, last: last, start: Float((Double(first + 1) - low) / step), inner: Float(1 / step),
                    end: Float((high - Double(last)) / step))
            }
        }
    }

    /// 1 if nothing is missing, 0 if they have nothing in common.
    static func score(_ old: Picture, _ new: Picture) -> Double {
        guard old.size == new.size else { return 0 }
        let columns = old.size.width / 4
        let rows = old.size.height / 4
        guard columns > 1, rows > 1 else { return 0 }
        // Sums over squares of four by four points. Four of them make one window, and the windows overlap by half.
        // In this order: old, new, old squared, new squared, old times new.
        var squares = [SIMD8<Double>](repeating: .zero, count: columns * rows)
        old.values.withUnsafeBufferPointer { a in
            new.values.withUnsafeBufferPointer { b in
                for row in 0..<rows {
                    for column in 0..<columns {
                        var sums = SIMD8<Double>.zero
                        for line in 0..<4 {
                            let start = (row * 4 + line) * old.size.width + column * 4
                            for index in start..<start + 4 {
                                let (x, y) = (Double(a[index]), Double(b[index]))
                                sums += SIMD8(x, y, x * x, y * y, x * y, 0, 0, 0)
                            }
                        }
                        squares[row * columns + column] = sums
                    }
                }
            }
        }
        var scores = [Float](repeating: 0, count: (rows - 1) * (columns - 1))
        for row in 0..<rows - 1 {
            for column in 0..<columns - 1 {
                let place = row * columns + column
                let upper = squares[place] + squares[place + 1]
                let lower = squares[place + columns] + squares[place + columns + 1]
                let sums = (upper + lower) / 64
                let x: Double = sums[0]
                let y: Double = sums[1]
                let before: Double = max(0, sums[2] - x * x)
                let after: Double = max(0, sums[3] - y * y)
                let shared: Double = sums[4] - x * y
                // The usual constants, which keep it steady where there is hardly anything to see.
                let light: Double = (2 * x * y + 6.5025) / (x * x + y * y + 6.5025)
                let shape: Double = (2 * shared + 58.5225) / (before + after + 58.5225)
                scores[row * (columns - 1) + column] = Float(light * shape)
            }
        }
        // An eye goes to what is wrong. So the weakest twentieth of the picture counts, and not the average.
        scores.sort()
        return max(0, Double(scores[(scores.count - 1) / 20]))
    }

    /// For many pictures.
    static func score(_ pairs: [(Picture, Picture)]) -> Double {
        pairs.isEmpty ? 0 : pairs.reduce(0) { $0 + score($1.0, $1.1) } / Double(pairs.count)
    }

    /// What a way of making a video smaller has to reach to be offered. 1080p is offered as it is, with a word on how it looks.
    static func wanted(_ goal: Goal) -> Double {
        switch goal {
        case .best: return same
        case .smaller: return slightlySofter
        case .hd: return 0
        }
    }

    /// What the finished copy has to reach. Other moments than the tried ones can come out a little differently.
    static func least(_ goal: Goal, tried: Double) -> Double {
        goal == .hd ? tried - 0.02 : min(tried, wanted(goal)) - 0.004
    }
}

/// How a copy looks next to its original, in a word.
enum Look: Equatable {
    case same, slightlySofter, softer

    init(score: Double) {
        self = score >= Match.same ? .same : score >= Match.slightlySofter ? .slightlySofter : .softer
    }
}
