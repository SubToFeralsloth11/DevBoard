import Darwin

enum Memory {
    /// Hands freed heap pages back to macOS. malloc otherwise keeps them after a burst of work.
    static func trim() { malloc_zone_pressure_relief(nil, 0) }
}
