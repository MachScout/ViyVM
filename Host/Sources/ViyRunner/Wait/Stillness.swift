/// Tells from small pictures of the screen when it has come to rest.
///
/// The numbers come from films of 1304 pauses that agents made after their actions: see docs/results/input-waits.md.
struct Stillness {
    /// Points of the screen in one cell of the picture, each way.
    static let cell = 8
    /// The clock of the menu bar changes all the time.
    static let menuBarRows = 4
    /// So many cells may change without counting: a text cursor, a small mark.
    static let ignored = 12
    /// Of 255, in any color: less is only noise.
    static let shade = 3
    /// Seconds without movement after there was some, and when there was none yet.
    static let quiet = 0.5, first = 1.0

    let columns: Int
    /// The picture at the last movement. Compared with it, a slow change adds up too.
    private var reference: [UInt8]?
    private var began = 0.0, moved: Double?, now = 0.0

    init(columns: Int) { self.columns = columns }

    /// Takes the picture, four bytes for a cell, at a time in seconds. Without a picture nothing is known.
    mutating func look(_ picture: [UInt8]?, at time: Double) {
        guard let picture else { return }
        defer { now = time }
        guard let old = reference, old.count == picture.count else {
            if reference == nil { began = time } else { moved = time }
            reference = picture
            return
        }
        var changed = 0
        for i in stride(from: Self.menuBarRows * columns * 4, to: picture.count - 3, by: 4)
        where (0..<3).contains(where: { abs(Int(picture[i + $0]) - Int(old[i + $0])) > Self.shade }) { changed += 1 }
        if changed > Self.ignored { reference = picture; moved = time }
    }

    var isStill: Bool { reference != nil && now - (moved ?? began) >= (moved == nil ? Self.first : Self.quiet) }
}
