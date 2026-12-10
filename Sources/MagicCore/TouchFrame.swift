public struct Touch: Equatable {
    public var id: Int32
    public var x: Double   // normalized 0...1
    public var y: Double   // y = 0 bottom
    public var size: Double      // MT zTotal
    public var density: Double   // MT density
    public init(id: Int32, x: Double, y: Double, size: Double = 0, density: Double = 0) {
        self.id = id
        self.x = x
        self.y = y
        self.size = size
        self.density = density
    }
}

public struct TouchFrame: Equatable {
    public var timestamp: Double
    public var touches: [Touch]   // only contacts in touching state
    public init(timestamp: Double, touches: [Touch]) {
        self.timestamp = timestamp
        self.touches = touches
    }
}

public struct DeviceGeometry: Codable, Equatable {
    public var widthMM: Double
    public var heightMM: Double
    public init(widthMM: Double, heightMM: Double) {
        self.widthMM = widthMM
        self.heightMM = heightMM
    }
}
