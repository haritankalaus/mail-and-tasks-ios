/// Splits a long list into pages. Page numbers start at 0, and a page past the end becomes the last one.
public struct Paging: Equatable, Sendable {
    public let count: Int, size: Int, page: Int

    public init(count: Int, page: Int, size: Int = 100) {
        self.count = count; self.size = size
        self.page = min(max(page, 0), max((count - 1) / size, 0))
    }

    public var pages: Int { max((count - 1) / size + 1, 1) }
    public var range: Range<Int> { page * size ..< min((page + 1) * size, count) }
    public var hasPrevious: Bool { page > 0 }
    public var hasNext: Bool { page + 1 < pages }
}
