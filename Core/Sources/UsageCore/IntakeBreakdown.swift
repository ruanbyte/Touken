/// A second view of the same measurements as the project comparison.
/// Refinement counts describe those measurements and never add tokens.
public struct IntakeBreakdown: Sendable, Equatable {
    public struct Line: Identifiable, Sendable, Equatable {
        public let id: IntakeTiming
        public let current, previous: Int
        public var delta: Int { current - previous }
    }

    public let lines: [Line]
    public let currentRefined, previousRefined: Int

    struct Side {
        private(set) var amounts = [IntakeTiming:Int]()
        private(set) var refined = 0

        mutating func add(_ row:Entry, amount:Int) {
            amounts[row.intakeTiming,default:0] += amount
            if row.cacheRefined { refined += 1 }
        }
    }

    init(current:Side, previous:Side) {
        lines = IntakeTiming.allCases.compactMap { timing in
            let a = current.amounts[timing], b = previous.amounts[timing]
            // A measured zero, e.g. after excluding cache reads, is still observed.
            guard a != nil || b != nil else { return nil }
            return Line(id:timing,current:a ?? 0,previous:b ?? 0)
        }
        currentRefined = current.refined
        previousRefined = previous.refined
    }
}
