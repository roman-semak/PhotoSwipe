import Testing

/// Синхронізація альбому «PhotoSwipe Trash» з чергою.
@Suite("AlbumSync")
struct AlbumSyncTests {
    @Test("додати нове, прибрати зайве")
    func diff() {
        let result = AlbumSync.diff(current: ["a", "b", "c"], wanted: ["b", "c", "e", "d"])
        #expect(result.add == ["d", "e"])
        #expect(result.remove == ["a"])
    }

    @Test("порожній альбом — додати всю чергу")
    func emptyAlbum() {
        let result = AlbumSync.diff(current: [], wanted: ["b", "a"])
        #expect(result.add == ["a", "b"])
        #expect(result.remove.isEmpty)
    }

    @Test("порожня черга — спорожнити альбом")
    func emptyQueue() {
        let result = AlbumSync.diff(current: ["a"], wanted: [])
        #expect(result.add.isEmpty)
        #expect(result.remove == ["a"])
    }

    @Test("збігаються — нічого не робити")
    func same() {
        let result = AlbumSync.diff(current: ["a", "b"], wanted: ["a", "b"])
        #expect(result.add.isEmpty && result.remove.isEmpty)
    }
}
