import XCTest

/// The stand-in must behave like preferences for every call the app makes,
/// and must never write through to the real ones.
final class ScratchDefaultsTests: XCTestCase {
    func testValuesStayInMemoryAndReadBackByType() throws {
        let defaults = ScratchDefaults()
        let key = "InkRelay-scratch-" + UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: key) }

        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(defaults.integer(forKey: key), 0)
        XCTAssertFalse(defaults.bool(forKey: key))
        defaults.register(defaults: [key: 7])
        XCTAssertEqual(defaults.integer(forKey: key), 7)

        defaults.set(30, forKey: key)
        XCTAssertEqual(defaults.integer(forKey: key), 30)
        XCTAssertEqual(defaults.double(forKey: key), 30)
        XCTAssertEqual(defaults.object(forKey: key) as? Int, 30)
        defaults.set(true, forKey: key)
        XCTAssertTrue(defaults.bool(forKey: key))
        XCTAssertEqual(defaults.object(forKey: key) as? Bool, true)
        defaults.set(1.5, forKey: key)
        XCTAssertEqual(defaults.double(forKey: key), 1.5)
        defaults.set(Float(2.5), forKey: key)
        XCTAssertEqual(defaults.float(forKey: key), 2.5)
        defaults.set("text", forKey: key)
        XCTAssertEqual(defaults.string(forKey: key), "text")
        XCTAssertEqual(defaults.integer(forKey: key), 0)
        defaults.set(Data([1, 2]), forKey: key)
        XCTAssertEqual(defaults.data(forKey: key), Data([1, 2]))
        defaults.set(["a", "b"], forKey: key)
        XCTAssertEqual(defaults.stringArray(forKey: key), ["a", "b"])
        XCTAssertEqual(defaults.array(forKey: key)?.count, 2)
        defaults.set(["a": 1], forKey: key)
        XCTAssertEqual(defaults.dictionary(forKey: key)?["a"] as? Int, 1)
        let url = URL(fileURLWithPath: "/tmp/scratch")
        defaults.set(url, forKey: key)
        XCTAssertEqual(defaults.url(forKey: key), url)
        XCTAssertNotNil(defaults.dictionaryRepresentation()[key])
        XCTAssertTrue(defaults.synchronize())

        // Nothing reached the real preferences, and another instance starts empty.
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        XCTAssertNil(ScratchDefaults().object(forKey: key))

        defaults.set(nil, forKey: key)
        XCTAssertEqual(defaults.integer(forKey: key), 7, "the registered value shows again")
        defaults.set(5, forKey: key)
        defaults.removeObject(forKey: key)
        XCTAssertEqual(defaults.integer(forKey: key), 7)
    }
}
