import Foundation

/// The update helper's pure parts (Updater/Core): versions, the release and
/// update descriptions, asset choice, the host policy, the status file, the
/// zip entry check and the install decision; and for `fetch-model`, Polish's
/// model catalog, its sources and hosts, the space and resume decisions and
/// the model status file. The helper's network, signing
/// and install steps are covered by `make updater-test`.
enum UpdaterTests {
    static func run() {
        testVersions()
        testNames()
        testURLPolicy()
        testURLs()
        testReleaseParsing()
        testAssetChoice()
        testManifest()
        testStatus()
        testAvailability()
        testDecision()
        testZipListing()
        testStatusMapping()
        testPolishCatalog()
        testPolishSources()
        testPolishFetchPlan()
        testPolishStatus()
    }

    private static func v(_ text: String) -> UpdaterVersion { UpdaterVersion(text)! }

    private static func testVersions() {
        for good in ["1", "0.3.0", "1.2.3.4", "10.0", "999999.0"] {
            TestSupport.expect(UpdaterVersion(good) != nil, "\(good) is a version")
        }
        for bad in ["", "1.", ".1", "1..2", "1.2.3.4.5", "v1.2", "1.2-beta", "01.2", "1.02", "1234567", " 1.2", "1.2 ",
                    "1,2", "１.2", "-1", "+1", "1.2\n"] {
            TestSupport.expect(UpdaterVersion(bad) == nil, "\(bad.debugDescription) is not a version")
        }
        TestSupport.expect(v("1.2") == v("1.2.0"), "missing parts are zero")
        TestSupport.expect(v("1.10") > v("1.9"), "numeric, not text, comparison")
        TestSupport.expect(v("0.3.1") > v("0.3.0"), "patch")
        TestSupport.expect(v("1.0") > v("0.99.99"), "major")
        TestSupport.expect(!(v("0.3.0") > v("0.3.0")), "same is not newer")
        TestSupport.expect(v("2") < v("2.0.1"), "shorter and smaller")
        TestSupport.expectEqual(UpdaterVersion(tag: "v1.2.3")?.text, "1.2.3")
        TestSupport.expect(UpdaterVersion(tag: "1.2.3") == nil, "a tag needs the v")
        TestSupport.expect(UpdaterVersion(tag: "V1.2.3") == nil, "lowercase v only")
        TestSupport.expectEqual(v("1.2.3").tag, "v1.2.3")
    }

    private static func testNames() {
        for good in ["Jott-1.2.3.update.zip", "ggml-large-v3-turbo-q8_0.bin", "Jott.app", "a"] {
            TestSupport.expect(UpdaterNames.isSafeFileName(good), "\(good) is safe")
        }
        for bad in ["", ".hidden", "-flag", "a/b", "..", "a..b", "a b", "a\\b", "a\u{0}b", "é", String(repeating: "a", count: 129),
                    "~", "$(x)", "a;b"] {
            TestSupport.expect(!UpdaterNames.isSafeFileName(bad), "\(bad.debugDescription) is not safe")
        }
        TestSupport.expect(UpdaterNames.isSHA256(String(repeating: "a1", count: 32)), "sha256")
        TestSupport.expect(!UpdaterNames.isSHA256(String(repeating: "A1", count: 32)), "uppercase hex refused")
        TestSupport.expect(!UpdaterNames.isSHA256(String(repeating: "a", count: 63)), "short hash refused")
        for good in ["owner/jot", "a-b/c.d_e", "x/y"] {
            TestSupport.expect(UpdaterNames.isRepositorySlug(good), "\(good) is a repository")
        }
        for bad in ["jot", "a/b/c", "/jot", "owner/", "-owner/jot", "owner/..", "owner/.", "own er/jot", "owner/j?t",
                    "owner/jot#x", String(repeating: "o", count: 40) + "/jot", "owner\\jot"] {
            TestSupport.expect(!UpdaterNames.isRepositorySlug(bad), "\(bad.debugDescription) is not a repository")
        }
        TestSupport.expectEqual(UpdaterNames.updateZipName(app: "Jott", version: v("1.2.3")), "Jott-1.2.3.update.zip")
        TestSupport.expectEqual(UpdaterNames.manifestName(app: "Jott", version: v("1.2.3")), "Jott-1.2.3.update.json")
        TestSupport.expectEqual(UpdaterNames.fullZipName(app: "Jott", version: v("1.2.3")), "Jott-1.2.3.full.zip")
    }

    private static func testURLPolicy() {
        let policy = UpdaterURLPolicy.release
        for good in ["https://api.github.com/repos/o/r/releases/latest",
                     "https://github.com/o/r/releases/download/v1/Jott-1.update.zip",
                     "https://release-assets.githubusercontent.com/github-production-release-asset/1?sig=x",
                     "https://objects.githubusercontent.com/x", "https://GitHub.com/x", "https://github.com:443/x"] {
            TestSupport.expect(policy.permits(URL(string: good)!), "\(good) is allowed")
        }
        for bad in ["http://github.com/x", "https://evil.com/x", "https://github.com.evil.com/x", "https://evilgithub.com/x",
                    "https://raw.githubusercontent.com/x", "https://user:pw@github.com/x", "https://github.com:8443/x",
                    "ftp://github.com/x", "file:///etc/passwd", "https://127.0.0.1/x", "http://127.0.0.1:8000/x",
                    "https://api.github.com.:443/x"] {
            TestSupport.expect(!policy.permits(URL(string: bad)!), "\(bad) is refused")
        }
        // The testing build's policy: plain HTTP to one loopback host only.
        let local = UpdaterURLPolicy(allowedHosts: ["127.0.0.1"], plainHTTPHosts: ["127.0.0.1"])
        TestSupport.expect(local.permits(URL(string: "http://127.0.0.1:8123/x")!), "loopback in the testing policy")
        TestSupport.expect(!local.permits(URL(string: "http://localhost:8123/x")!), "only the exact host")
        TestSupport.expect(!local.permits(URL(string: "https://github.com/x")!), "testing policy reaches nothing real")
        TestSupport.expect(UpdaterURLPolicy.release.plainHTTPHosts.isEmpty, "no plain HTTP in the release policy")
    }

    private static func testURLs() {
        let api = URL(string: UpdaterHosts.apiBase)!
        let downloads = URL(string: UpdaterHosts.downloadBase)!
        TestSupport.expectEqual(UpdaterURLs.latestRelease(apiBase: api, repository: "owner/jot")?.absoluteString,
                                "https://api.github.com/repos/owner/jot/releases/latest")
        TestSupport.expectEqual(UpdaterURLs.asset(downloadBase: downloads, repository: "owner/jot", version: v("1.2.3"),
                                                  name: "Jott-1.2.3.update.zip")?.absoluteString,
                                "https://github.com/owner/jot/releases/download/v1.2.3/Jott-1.2.3.update.zip")
        TestSupport.expect(UpdaterURLs.latestRelease(apiBase: api, repository: "owner/../x") == nil, "bad slug refused")
        TestSupport.expect(UpdaterURLs.asset(downloadBase: downloads, repository: "owner/jot", version: v("1"),
                                             name: "../x") == nil, "bad asset name refused")
    }

    private static func releaseJSON(tag: Any = "v1.2.3", draft: Any = false, prerelease: Any = false,
                                    assets: [[String: Any]]? = nil, extra: [String: Any] = [:]) -> Data {
        var root: [String: Any] = ["tag_name": tag, "draft": draft, "prerelease": prerelease,
                                   "name": "Jott 1.2.3", "body": "notes", "html_url": "https://github.com/o/r"]
        root["assets"] = assets ?? [
            ["name": "Jott-1.2.3.update.json", "size": 900, "state": "uploaded",
             "browser_download_url": "https://evil.example/ignored"],
            ["name": "Jott-1.2.3.update.zip", "size": 15_000_000, "state": "uploaded"],
            ["name": "Jott-1.2.3.full.zip", "size": 800_000_000, "state": "uploaded"],
            ["name": "Jott-1.2.3.dmg", "size": 800_000_000, "state": "uploaded"],
        ]
        for (k, value) in extra { root[k] = value }
        return try! JSONSerialization.data(withJSONObject: root)
    }

    private static func testReleaseParsing() {
        let release = try! UpdaterRelease.parse(releaseJSON())
        TestSupport.expectEqual(release.version.text, "1.2.3")
        TestSupport.expectEqual(release.assets.map(\.name),
                                ["Jott-1.2.3.update.json", "Jott-1.2.3.update.zip", "Jott-1.2.3.full.zip", "Jott-1.2.3.dmg"])
        TestSupport.expectEqual(release.assets[1].size, 15_000_000)

        func refused(_ data: Data, _ why: String) {
            TestSupport.expect((try? UpdaterRelease.parse(data)) == nil, why)
        }
        refused(Data("not json".utf8), "not JSON")
        refused(Data("[]".utf8), "not an object")
        refused(releaseJSON(tag: "1.2.3"), "tag without v")
        refused(releaseJSON(tag: "v1.2.3-rc1"), "tag with suffix")
        refused(releaseJSON(tag: 123), "numeric tag")
        refused(releaseJSON(draft: true), "draft")
        refused(releaseJSON(draft: "false"), "draft as a string")
        refused(releaseJSON(draft: 0), "draft as a number")
        refused(releaseJSON(prerelease: true), "pre-release")
        refused(releaseJSON(assets: Array(repeating: ["name": "x", "size": 1], count: 101)), "too many assets")
        refused(Data(count: Int(UpdaterLimits.releaseJSONBytes) + 1), "too large")

        // Unsafe or malformed assets are dropped, not trusted.
        let messy = try! UpdaterRelease.parse(releaseJSON(assets: [
            ["name": "../Jott-1.2.3.update.zip", "size": 10],
            ["name": "Jott-1.2.3.update.zip", "size": "10"],
            ["name": "Jott-1.2.3.update.zip", "size": 1.5],
            ["name": "Jott-1.2.3.update.zip", "size": -1],
            ["name": "Jott-1.2.3.update.zip", "size": 10, "state": "starter"],
            ["name": "Jott-1.2.3.dmg", "size": 10, "state": "uploaded"],
        ]))
        TestSupport.expectEqual(messy.assets, [UpdaterAsset(name: "Jott-1.2.3.dmg", size: 10)])
    }

    private static func testAssetChoice() {
        let release = try! UpdaterRelease.parse(releaseJSON())
        let choice = try! UpdaterAssetChoice.select(from: release, appName: "Jott")
        TestSupport.expectEqual(choice.manifest.name, "Jott-1.2.3.update.json")
        TestSupport.expectEqual(choice.updateZip.name, "Jott-1.2.3.update.zip")
        TestSupport.expectEqual(choice.fullZip.name, "Jott-1.2.3.full.zip")
        TestSupport.expect((try? UpdaterAssetChoice.select(from: release, appName: "Other")) == nil, "names follow the app")

        let noZip = try! UpdaterRelease.parse(releaseJSON(assets: [["name": "Jott-1.2.3.update.json", "size": 9]]))
        TestSupport.expect((try? UpdaterAssetChoice.select(from: noZip, appName: "Jott")) == nil, "zip required")
        let wrongVersion = try! UpdaterRelease.parse(releaseJSON(assets: [
            ["name": "Jott-1.2.2.update.json", "size": 9], ["name": "Jott-1.2.2.update.zip", "size": 9],
        ]))
        TestSupport.expect((try? UpdaterAssetChoice.select(from: wrongVersion, appName: "Jott")) == nil,
                           "assets must carry the tag's version")
        let duplicate = try! UpdaterRelease.parse(releaseJSON(assets: [
            ["name": "Jott-1.2.3.update.json", "size": 9], ["name": "Jott-1.2.3.update.zip", "size": 9],
            ["name": "Jott-1.2.3.update.zip", "size": 10],
        ]))
        TestSupport.expect((try? UpdaterAssetChoice.select(from: duplicate, appName: "Jott")) == nil, "ambiguous assets")
        let hugeZip = try! UpdaterRelease.parse(releaseJSON(assets: [
            ["name": "Jott-1.2.3.update.json", "size": 9],
            ["name": "Jott-1.2.3.update.zip", "size": UpdaterLimits.updateZipBytes + 1],
        ]))
        TestSupport.expect((try? UpdaterAssetChoice.select(from: hugeZip, appName: "Jott")) == nil, "zip over the limit")
        let noFull = try! UpdaterRelease.parse(releaseJSON(assets: [
            ["name": "Jott-1.2.3.update.json", "size": 9], ["name": "Jott-1.2.3.update.zip", "size": 9],
            ["name": "Jott-1.2.3.dmg", "size": 9],
        ]))
        TestSupport.expect((try? UpdaterAssetChoice.select(from: noFull, appName: "Jott")) == nil,
                           "the full zip is required; the disk image never stands in for it")
        let hugeFull = try! UpdaterRelease.parse(releaseJSON(assets: [
            ["name": "Jott-1.2.3.update.json", "size": 9], ["name": "Jott-1.2.3.update.zip", "size": 9],
            ["name": "Jott-1.2.3.full.zip", "size": UpdaterLimits.fullZipBytes + 1],
        ]))
        TestSupport.expect((try? UpdaterAssetChoice.select(from: hugeFull, appName: "Jott")) == nil, "full zip over the limit")
    }

    private static let hashA = String(repeating: "a", count: 64)
    private static let hashB = String(repeating: "b", count: 64)

    private static func manifestJSON(_ changes: [String: Any?] = [:]) -> Data {
        var root: [String: Any] = [
            "format": 1, "version": "1.2.3", "minimumSystemVersion": "26.0",
            "updateZip": ["name": "Jott-1.2.3.update.zip", "sha256": hashA, "size": 15_000_000],
            "fullZip": ["name": "Jott-1.2.3.full.zip", "sha256": hashB, "size": 800_000_000],
            "models": [["name": "ggml-large-v3-turbo-q8_0.bin", "sha256": hashA, "size": 874_188_075],
                       ["name": "ggml-silero-v5.1.2.bin", "sha256": hashB, "size": 885_098]],
        ]
        for (key, value) in changes { root[key] = value }
        return try! JSONSerialization.data(withJSONObject: root)
    }

    private static func testManifest() {
        let manifest = try! UpdaterManifest.parse(manifestJSON())
        TestSupport.expectEqual(manifest.version.text, "1.2.3")
        TestSupport.expectEqual(manifest.minimumSystemVersion.text, "26.0")
        TestSupport.expectEqual(manifest.updateZip, UpdaterManifest.File(name: "Jott-1.2.3.update.zip", sha256: hashA, size: 15_000_000))
        TestSupport.expectEqual(manifest.fullZip.size, 800_000_000)
        TestSupport.expectEqual(manifest.models.map(\.name), ["ggml-large-v3-turbo-q8_0.bin", "ggml-silero-v5.1.2.bin"])
        // Encoding round-trips, and is stable.
        TestSupport.expectEqual(try! UpdaterManifest.parse(manifest.encoded()), manifest)
        TestSupport.expectEqual(manifest.encoded(), try! UpdaterManifest.parse(manifest.encoded()).encoded())
        // The names must be this app's and this version's.
        TestSupport.expect((try? manifest.check(appName: "Jott", releaseVersion: v("1.2.3"))) != nil, "matching release")
        TestSupport.expect((try? manifest.check(appName: "Jott", releaseVersion: v("1.2.4"))) == nil, "other version")
        TestSupport.expect((try? manifest.check(appName: "Jott", releaseVersion: v("1.2.3.0"))) == nil, "spelled differently")
        TestSupport.expect((try? manifest.check(appName: "Other", releaseVersion: v("1.2.3"))) == nil, "other app")
        // The full zip is required, and there is no disk image entry any more.
        TestSupport.expect((try? UpdaterManifest.parse(manifestJSON(["fullZip": nil]))) == nil, "full zip required")
        TestSupport.expect(!String(decoding: manifest.encoded(), as: UTF8.self).contains("diskImage"), "no disk image entry")

        func refused(_ changes: [String: Any?], _ why: String) {
            TestSupport.expect((try? UpdaterManifest.parse(manifestJSON(changes))) == nil, why)
        }
        refused(["format": 2], "unknown format")
        refused(["format": "1"], "format as a string")
        refused(["version": "1.2.3-beta"], "bad version")
        refused(["version": nil], "no version")
        refused(["minimumSystemVersion": "macOS 26"], "bad minimum system")
        refused(["updateZip": ["name": "../Jott.zip", "sha256": hashA, "size": 1]], "zip name with a path")
        refused(["updateZip": ["name": "Jott-1.2.3.update.zip", "sha256": "ABC", "size": 1]], "bad hash")
        refused(["updateZip": ["name": "Jott-1.2.3.update.zip", "sha256": hashA, "size": 0]], "empty zip")
        refused(["updateZip": ["name": "Jott-1.2.3.update.zip", "sha256": hashA, "size": UpdaterLimits.updateZipBytes + 1]],
                "zip over the limit")
        refused(["updateZip": ["name": "Jott-1.2.3.update.zip", "sha256": hashA, "size": "15"]], "size as a string")
        refused(["fullZip": ["name": "Jott.full.zip", "sha256": hashA]], "full zip without a size")
        refused(["models": []], "no models")
        refused(["models": [["name": "a.bin", "sha256": hashA, "size": 1], ["name": "a.bin", "sha256": hashB, "size": 2]]],
                "the same model twice")
        refused(["models": [["name": "../../etc/x", "sha256": hashA, "size": 1]]], "model name with a path")
        TestSupport.expect((try? UpdaterManifest.parse(Data(count: Int(UpdaterLimits.manifestBytes) + 1))) == nil, "too large")
    }

    private static func testStatus() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let status = UpdaterStatus(state: .ready, version: "1.2.3", installedVersion: "1.2.2", checkedAt: date,
                                   lastError: nil, failedVersion: nil)
        TestSupport.expectEqual(UpdaterStatus.decode(status.encoded()), status)
        let text = String(decoding: status.encoded(), as: UTF8.self)
        TestSupport.expect(text.contains("\"state\" : \"ready\""), "state is spelled as the app reads it")
        TestSupport.expect(text.contains("\"checkedAt\" : \"2027-01-15T08:00:00Z\""), "ISO 8601 UTC dates")
        for state in UpdaterStatus.State.allCases {
            var s = status
            s.state = state
            TestSupport.expectEqual(UpdaterStatus.decode(s.encoded())?.state, state)
        }
        TestSupport.expectEqual(UpdaterStatus.State.allCases.map(\.rawValue),
                                ["off", "development", "up-to-date", "ready", "installing", "needs-manual-update", "error"])
        let failed = UpdaterStatus(state: .failed, version: "2.0", installedVersion: "1.0", checkedAt: date,
                                   lastError: String(repeating: "x", count: 500), failedVersion: "2.0")
        let decoded = UpdaterStatus.decode(failed.encoded())!
        TestSupport.expectEqual(decoded.lastError?.count, 300)
        TestSupport.expectEqual(decoded.failedVersion, "2.0")
        // Bad files give nil or drop bad fields.
        TestSupport.expect(UpdaterStatus.decode(Data("{}".utf8)) == nil, "empty")
        TestSupport.expect(UpdaterStatus.decode(Data(#"{"state":"weird","checkedAt":"2027-01-15T08:00:00Z"}"#.utf8)) == nil,
                           "unknown state")
        TestSupport.expectEqual(UpdaterStatus.decode(Data(#"{"state":"ready","checkedAt":"2027-01-15T08:00:00Z","version":"<b>"}"#.utf8))?.version,
                                nil)
        TestSupport.expect(UpdaterStatus.decode(Data(count: 20_000)) == nil, "too large")
    }

    private static func testAvailability() {
        TestSupport.expectEqual(UpdaterAvailability.of(latest: v("1.0"), installed: v("1.0"), failedVersion: nil), .upToDate)
        TestSupport.expectEqual(UpdaterAvailability.of(latest: v("0.9"), installed: v("1.0"), failedVersion: nil), .upToDate)
        TestSupport.expectEqual(UpdaterAvailability.of(latest: v("1.0.0"), installed: v("1.0"), failedVersion: nil), .upToDate)
        TestSupport.expectEqual(UpdaterAvailability.of(latest: v("1.1"), installed: v("1.0"), failedVersion: nil), .available)
        TestSupport.expectEqual(UpdaterAvailability.of(latest: v("1.1"), installed: v("1.0"), failedVersion: "1.1.0"), .skippedFailed)
        TestSupport.expectEqual(UpdaterAvailability.of(latest: v("1.2"), installed: v("1.0"), failedVersion: "1.1"), .available)
    }

    private static func facts() -> UpdaterFacts {
        UpdaterFacts(installedIsTrusted: true, installedBundleID: "com.example.jot", installedVersion: v("1.0.0"),
                     releaseVersion: v("1.1.0"), candidateBundleID: "com.example.jot", candidateVersion: v("1.1.0"),
                     candidateMinimumSystem: v("26.0"), currentSystem: v("26.3.0"), signatureProblem: nil,
                     satisfiesInstalledRequirement: true, gatekeeperAccepts: true)
    }

    private static func testDecision() {
        TestSupport.expectEqual(UpdaterDecision.decide(facts()), .install)
        func refusal(_ change: (inout UpdaterFacts) -> Void) -> UpdaterVerdict {
            var f = facts()
            change(&f)
            return UpdaterDecision.decide(f)
        }
        TestSupport.expectEqual(refusal { $0.installedIsTrusted = false }, .refuse(.developmentBuild))
        TestSupport.expectEqual(refusal { $0.candidateBundleID = "com.evil.jot" },
                                .refuse(.bundleIdentifier(expected: "com.example.jot", found: "com.evil.jot")))
        TestSupport.expectEqual(refusal { $0.candidateBundleID = nil },
                                .refuse(.bundleIdentifier(expected: "com.example.jot", found: nil)))
        TestSupport.expectEqual(refusal { $0.signatureProblem = "it is not signed." }, .refuse(.signature("it is not signed.")))
        TestSupport.expectEqual(refusal { $0.satisfiesInstalledRequirement = false }, .refuse(.differentDeveloper))
        TestSupport.expectEqual(refusal { $0.gatekeeperAccepts = false }, .refuse(.notNotarized))
        TestSupport.expectEqual(refusal { $0.candidateVersion = v("1.0.0") },
                                .refuse(.versionMismatch(release: "1.1.0", candidate: "1.0.0")))
        TestSupport.expectEqual(refusal { $0.candidateVersion = v("1.1") },
                                .refuse(.versionMismatch(release: "1.1.0", candidate: "1.1")))
        TestSupport.expectEqual(refusal { $0.candidateVersion = nil }, .refuse(.versionMismatch(release: "1.1.0", candidate: nil)))
        TestSupport.expectEqual(refusal { $0.releaseVersion = v("1.0.0"); $0.candidateVersion = v("1.0.0") },
                                .refuse(.notNewer(candidate: "1.0.0", installed: "1.0.0")))
        TestSupport.expectEqual(refusal { $0.releaseVersion = v("0.9"); $0.candidateVersion = v("0.9") },
                                .refuse(.notNewer(candidate: "0.9", installed: "1.0.0")))
        TestSupport.expectEqual(refusal { $0.candidateMinimumSystem = v("27.0") }, .refuse(.needsNewerSystem("27.0")))
        // The first failing check is the one reported, in the order of the design.
        TestSupport.expectEqual(refusal { $0.installedIsTrusted = false; $0.signatureProblem = "x" }, .refuse(.developmentBuild))
        TestSupport.expectEqual(refusal { $0.signatureProblem = "x"; $0.satisfiesInstalledRequirement = false },
                                .refuse(.signature("x")))
        TestSupport.expectEqual(refusal { $0.satisfiesInstalledRequirement = false; $0.gatekeeperAccepts = false },
                                .refuse(.differentDeveloper))
        TestSupport.expect(UpdaterRefusal.developmentBuild.description == "Updates are off for development builds.",
                           "the app shows this sentence")
    }

    private static func testZipListing() {
        let good = ["Jott.app/", "Jott.app/Contents/", "Jott.app/Contents/Info.plist", "Jott.app/Contents/MacOS/Jott"]
        TestSupport.expectEqual(UpdaterZipListing.problem(names: good, appFolder: "Jott.app"), nil)
        TestSupport.expectEqual(UpdaterZipListing.problem(names: ["Jott.app/Contents/Info.plist"], appFolder: "Jott.app"),
                                "The update zip does not contain Jott.app.")
        for bad in [["Jott.app/", "/etc/passwd"], ["Jott.app/", "Jott.app/../../x"], ["Jott.app/", "../x"],
                    ["Jott.app/", "Other.app/x"], ["Jott.app/", "__MACOSX/._Jot.app"], ["Jott.app/", "Jott.app//x"],
                    ["Jott.app/", "Jott.app/./x"], ["Jott.app/", "Jott.app\\..\\x"], ["Jott.app/", "x"], []] {
            TestSupport.expect(UpdaterZipListing.problem(names: bad, appFolder: "Jott.app") != nil, "\(bad) is refused")
        }
        TestSupport.expect(UpdaterZipListing.problem(names: ["Jott.app/"] + Array(repeating: "Jott.app/x", count: 20_000),
                                                     appFolder: "Jott.app") != nil, "too many entries")
        let listing = """
            Archive:  Jott.zip
            Zip file size: 100 bytes, number of entries: 2
            drwxr-xr-x  2.1 unx        0 bx stor 26-Dec-07 10:00 Jott.app/
            -rwxr-xr-x  2.1 unx      100 bX defN 26-Dec-07 10:00 Jott.app/Contents/MacOS/Jott
            2 files, 100 bytes uncompressed, 80 bytes compressed:  20.0%
            """
        TestSupport.expect(!UpdaterZipListing.containsSymbolicLink(longListing: listing), "no links")
        TestSupport.expect(UpdaterZipListing.containsSymbolicLink(longListing: listing + "\nlrwxr-xr-x  2.1 unx 9 bx stor 26-Dec-07 10:00 Jott.app/x"),
                           "a link is found")
    }

    /// The Settings sentence for every state of the helper's status file.
    private static func testStatusMapping() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func file(_ state: UpdaterStatus.State, version: String? = nil, installed: String? = "1.0.0",
                  failed: String? = nil) -> UpdaterStatus {
            UpdaterStatus(state: state, version: version, installedVersion: installed, checkedAt: date,
                          lastError: nil, failedVersion: failed)
        }
        func map(_ f: UpdaterStatus?) -> JotUpdateStatus? { UpdateStatusMapping.status(from: f, appVersion: "1.0.0") }

        TestSupport.expectEqual(map(nil), nil)
        TestSupport.expectEqual(map(file(.off)), nil)
        TestSupport.expectEqual(map(file(.development)), .development)
        TestSupport.expectEqual(map(file(.upToDate)), .upToDate)
        TestSupport.expectEqual(map(file(.ready, version: "1.1.0")), .ready(version: "1.1.0"))
        TestSupport.expectEqual(map(file(.installing, version: "1.1.0")), .ready(version: "1.1.0"))
        TestSupport.expectEqual(map(file(.ready, version: "1.0.0")), .upToDate)
        TestSupport.expectEqual(map(file(.ready, version: "0.9")), .upToDate)
        TestSupport.expectEqual(map(file(.ready)), .couldNotCheck)
        TestSupport.expectEqual(map(file(.needsManualUpdate, version: "1.1.0")), .manualUpdate)
        TestSupport.expectEqual(map(file(.failed)), .couldNotCheck)
        // A rolled-back version is reported until a newer release replaces it.
        TestSupport.expectEqual(map(file(.failed, version: "1.1.0", failed: "1.1.0")),
                                .rolledBack(failed: "1.1.0", current: "1.0.0"))
        TestSupport.expectEqual(map(file(.failed, version: "1.1.0", installed: nil, failed: "1.1.0")),
                                .rolledBack(failed: "1.1.0", current: "1.0.0"))
        TestSupport.expectEqual(map(file(.failed, failed: "1.1.0")), .couldNotCheck)
        TestSupport.expectEqual(map(file(.ready, version: "1.2.0", failed: "1.1.0")), .ready(version: "1.2.0"))

        // The sentences, word for word, and which ones have a button.
        TestSupport.expectEqual(JotUpdateStatus.upToDate.message, "Jott is up to date.")
        TestSupport.expectEqual(JotUpdateStatus.ready(version: "1.1.0").message, "Version 1.1.0 is ready. Restart to update.")
        TestSupport.expectEqual(JotUpdateStatus.development.message, "Updates are off for development builds.")
        TestSupport.expectEqual(JotUpdateStatus.couldNotCheck.message, "Couldn\u{2019}t check for updates.")
        TestSupport.expectEqual(JotUpdateStatus.manualUpdate.message,
                                "Jott can\u{2019}t update itself here. Download the new version from the releases page.")
        TestSupport.expectEqual(JotUpdateStatus.rolledBack(failed: "1.1.0", current: "1.0.0").message,
                                "Version 1.1.0 didn\u{2019}t start, so Jott stayed on 1.0.0.")
        TestSupport.expectEqual(JotUpdateStatus.ready(version: "1.1.0").action, .restart)
        TestSupport.expectEqual(JotUpdateStatus.manualUpdate.action, .openReleasePage)
        TestSupport.expectEqual(JotUpdateStatus.upToDate.action, nil)

        TestSupport.expectEqual(UpdateStatusMapping.releasePage(repository: "owner/jot")?.absoluteString,
                                "https://github.com/owner/jot/releases/latest")
        for bad in [nil, "", "jot", "a/b/c", "owner/..", "-x/jot", "owner/j t", "owner/jot?x=1", "owner/jot#x"] as [String?] {
            TestSupport.expect(UpdateStatusMapping.releasePage(repository: bad) == nil, "\(bad ?? "nil") gives no page")
        }
    }

    private static func testPolishCatalog() {
        let standard = PolishModelCatalog.model(named: "gemma-4-e4b")
        TestSupport.expectEqual(standard, PolishModelCatalog.standard)
        TestSupport.expectEqual(PolishModelCatalog.model(named: "gemma-4-12b"), PolishModelCatalog.large)
        TestSupport.expect(PolishModelCatalog.model(named: "gemma-4-E4B") == nil, "names are exact")
        TestSupport.expect(PolishModelCatalog.model(named: "") == nil, "no empty name")
        TestSupport.expectEqual(PolishModelCatalog.models.map(\.name), ["gemma-4-e4b", "gemma-4-12b"])

        let e4b = PolishModelCatalog.standard
        TestSupport.expectEqual(e4b.files, [
            PolishModelFile(name: "gemma-4-E4B-it-Q4_0.gguf", size: 4_590_807_392,
                            sha256: "a555b900214b477d8880e7832e0b8925e139b0159640036b09fe472b6f2097f2"),
            PolishModelFile(name: "mtp-gemma-4-E4B-it-Q4_0.gguf", size: 59_678_240,
                            sha256: "d19a11e4fd5019967d9296f77f4d3e139c8903909f70c3a9cf009c9af4b9b88d"),
        ])
        TestSupport.expectEqual(e4b.requiredMemoryGB, nil)
        TestSupport.expectEqual(e4b.totalBytes, 4_650_485_632)
        let b12 = PolishModelCatalog.large
        TestSupport.expectEqual(b12.files, [
            PolishModelFile(name: "gemma-4-12B-it-Q4_0.gguf", size: 7_219_673_216,
                            sha256: "3712b9bd32cae83a22f67ee7a4466d8d7a4f21646ac8a07d19bf9418e8767a70"),
            PolishModelFile(name: "mtp-gemma-4-12B-it-Q4_0.gguf", size: 253_708_960,
                            sha256: "b894e614824dfc2746b26d3c3ba78c50000a464382682502392b4325257b7602"),
        ])
        TestSupport.expectEqual(b12.requiredMemoryGB, 32)
        TestSupport.expectEqual(b12.totalBytes, 7_473_382_176)
        for model in PolishModelCatalog.models {
            TestSupport.expectEqual(model.publisher, "ggml-org")
            TestSupport.expectEqual(model.licence, "Apache-2.0")
            TestSupport.expectEqual(model.directoryName, model.name)
            TestSupport.expect(UpdaterNames.isSafeFileName(model.name), "\(model.name) is a safe folder name")
            for file in model.files {
                TestSupport.expect(UpdaterNames.isSafeFileName(file.name) && UpdaterNames.isSHA256(file.sha256) && file.size > 0,
                                   "\(file.name) is a valid entry")
            }
        }
        let models = URL(fileURLWithPath: "/tmp/Models", isDirectory: true)
        TestSupport.expectEqual(e4b.directory(in: models).path, "/tmp/Models/gemma-4-e4b")

        // isInstalled: every file present with exactly its size; nothing else counts.
        let small = PolishModel(name: "test-model", publisher: "test", licence: "test", requiredMemoryGB: nil,
                                files: [PolishModelFile(name: "a.gguf", size: 3, sha256: String(repeating: "0", count: 64)),
                                        PolishModelFile(name: "b.gguf", size: 5, sha256: String(repeating: "1", count: 64))])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jot-model-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = small.directory(in: root)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func put(_ name: String, _ bytes: Int) {
            try? Data(count: bytes).write(to: folder.appendingPathComponent(name))
        }
        TestSupport.expect(!small.isInstalled(in: root), "nothing there")
        put("a.gguf", 3)
        TestSupport.expect(!small.isInstalled(in: root), "one file missing")
        put("b.gguf", 4)
        TestSupport.expect(!small.isInstalled(in: root), "one file short")
        put("b.gguf", 6)
        TestSupport.expect(!small.isInstalled(in: root), "one file too long")
        put("b.gguf", 5)
        TestSupport.expect(small.isInstalled(in: root), "both files at their sizes")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("b.gguf"))
        put("b.gguf.part", 5)
        TestSupport.expect(!small.isInstalled(in: root), "a partial file does not count")
        put("real-b", 5)
        try? FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("b.gguf"),
                                                    withDestinationURL: folder.appendingPathComponent("real-b"))
        TestSupport.expect(!small.isInstalled(in: root), "a symbolic link does not count")
    }

    private static func testPolishSources() {
        let base = URL(string: PolishModelHosts.base)!
        func url(_ model: PolishModel, _ index: Int) -> String? {
            PolishModelSources.url(base: base, source: PolishModelSources.sources[model.name]!,
                                   file: model.files[index].name)?.absoluteString
        }
        TestSupport.expectEqual(url(PolishModelCatalog.standard, 0),
            "https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/resolve/8903cb408c7df39cde2ed15fac397e6d7be92951/gemma-4-E4B-it-Q4_0.gguf")
        TestSupport.expectEqual(url(PolishModelCatalog.standard, 1),
            "https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/resolve/8903cb408c7df39cde2ed15fac397e6d7be92951/mtp-gemma-4-E4B-it-Q4_0.gguf")
        TestSupport.expectEqual(url(PolishModelCatalog.large, 0),
            "https://huggingface.co/ggml-org/gemma-4-12B-it-GGUF/resolve/501d13dba70e3c02b1b12c78fd9e6b08ad413960/gemma-4-12B-it-Q4_0.gguf")
        TestSupport.expectEqual(url(PolishModelCatalog.large, 1),
            "https://huggingface.co/ggml-org/gemma-4-12B-it-GGUF/resolve/501d13dba70e3c02b1b12c78fd9e6b08ad413960/mtp-gemma-4-12B-it-Q4_0.gguf")
        TestSupport.expectEqual(Set(PolishModelSources.sources.keys), Set(PolishModelCatalog.models.map(\.name)))
        let good = PolishModelSource(repository: "ggml-org/x", revision: String(repeating: "a", count: 40))
        TestSupport.expect(PolishModelSources.url(base: base, source: good, file: "../x") == nil, "bad file name refused")
        TestSupport.expect(PolishModelSources.url(base: base, source: good, file: "a/b") == nil, "no path in a file name")
        for revision in ["main", String(repeating: "a", count: 39), String(repeating: "A", count: 40),
                         String(repeating: "g", count: 40), String(repeating: "a", count: 41)] {
            TestSupport.expect(PolishModelSources.url(base: base, source: PolishModelSource(repository: "ggml-org/x", revision: revision),
                                                      file: "f.gguf") == nil, "\(revision) is not a pinned revision")
        }
        TestSupport.expect(PolishModelSources.url(base: base, source: PolishModelSource(repository: "ggml-org/../x",
                                                                                        revision: good.revision),
                                                  file: "f.gguf") == nil, "bad repository refused")

        let policy = UpdaterURLPolicy.models
        TestSupport.expectEqual(policy.allowedHosts, ["huggingface.co", "us.aws.cdn.hf.co", "cas-bridge.xethub.hf.co",
                                                      "cdn-lfs.hf.co", "cdn-lfs-us-1.hf.co", "cdn-lfs-eu-1.hf.co"])
        TestSupport.expect(policy.plainHTTPHosts.isEmpty, "no plain HTTP for models")
        for good in ["https://huggingface.co/ggml-org/x/resolve/abc/f.gguf", "https://us.aws.cdn.hf.co/xet-bridge-us/1/2?Policy=x",
                     "https://cas-bridge.xethub.hf.co/xet-bridge-us/1", "https://cdn-lfs.hf.co/x", "https://cdn-lfs-us-1.hf.co/x",
                     "https://cdn-lfs-eu-1.hf.co/x", "https://HuggingFace.co/x", "https://huggingface.co:443/x"] {
            TestSupport.expect(policy.permits(URL(string: good)!), "\(good) is allowed for models")
        }
        for bad in ["https://huggingface.co.evil.com/x", "http://huggingface.co/x", "https://github.com/x", "https://hf.co/x",
                    "https://evil-huggingface.co/x", "https://huggingface.co:8443/x", "https://user@huggingface.co/x",
                    "https://xethub.hf.co/x", "https://cdn.hf.co/x", "https://api.github.com/x",
                    "https://release-assets.githubusercontent.com/x", "ftp://huggingface.co/x"] {
            TestSupport.expect(!policy.permits(URL(string: bad)!), "\(bad) is refused for models")
        }
        // Release downloads stay GitHub-only, model downloads Hugging Face-only.
        TestSupport.expect(UpdaterHosts.releaseHosts.isDisjoint(with: PolishModelHosts.modelHosts), "host lists do not overlap")
        for host in PolishModelHosts.modelHosts {
            TestSupport.expect(!UpdaterURLPolicy.release.permits(URL(string: "https://\(host)/x")!), "\(host) is not a release host")
        }
        for host in UpdaterHosts.releaseHosts {
            TestSupport.expect(!policy.permits(URL(string: "https://\(host)/x")!), "\(host) is not a model host")
        }
    }

    private static func testPolishFetchPlan() {
        typealias Plan = PolishModelFetchPlan
        TestSupport.expectEqual(Plan.spaceReserve, 2_000_000_000)
        TestSupport.expectEqual(Plan.space(available: 7_000_000_000, remaining: 5_000_000_000), .enough)
        TestSupport.expectEqual(Plan.space(available: 6_999_999_999, remaining: 5_000_000_000), .needed(7_000_000_000))
        TestSupport.expectEqual(Plan.space(available: 0, remaining: 0), .needed(2_000_000_000))
        TestSupport.expectEqual(Plan.space(available: 2_000_000_000, remaining: 0), .enough)
        TestSupport.expectEqual(Plan.space(available: 10, remaining: 5, reserve: 5), .enough)
        TestSupport.expectEqual(Plan.space(available: 9, remaining: 5, reserve: 5), .needed(10))

        TestSupport.expectEqual(Plan.resume(partSize: nil, expected: 100), .fresh)
        TestSupport.expectEqual(Plan.resume(partSize: 0, expected: 100), .fresh)
        TestSupport.expectEqual(Plan.resume(partSize: 1, expected: 100), .resume(from: 1))
        TestSupport.expectEqual(Plan.resume(partSize: 99, expected: 100), .resume(from: 99))
        TestSupport.expectEqual(Plan.resume(partSize: 100, expected: 100), .verifyOnly)
        TestSupport.expectEqual(Plan.resume(partSize: 101, expected: 100), .restart)

        TestSupport.expectEqual(Plan.remaining(expected: 100, inPlace: true, partSize: nil), 0)
        TestSupport.expectEqual(Plan.remaining(expected: 100, inPlace: false, partSize: nil), 100)
        TestSupport.expectEqual(Plan.remaining(expected: 100, inPlace: false, partSize: 40), 60)
        TestSupport.expectEqual(Plan.remaining(expected: 100, inPlace: false, partSize: 100), 0)
        TestSupport.expectEqual(Plan.remaining(expected: 100, inPlace: false, partSize: 150), 100)

        TestSupport.expect(Plan.contentRange("bytes 100-4590807391/4590807392", matchesStart: 100, total: 4_590_807_392),
                           "the range asked for")
        TestSupport.expect(Plan.contentRange("bytes 100-115/59678240", matchesStart: 100, total: 59_678_240) == false,
                           "a range that stops early")
        TestSupport.expect(Plan.contentRange("bytes 0-99/100", matchesStart: 50, total: 100) == false, "another start")
        TestSupport.expect(Plan.contentRange("bytes 50-99/101", matchesStart: 50, total: 100) == false, "another total")
        TestSupport.expect(Plan.contentRange("bytes 50-99/*", matchesStart: 50, total: 100) == false, "unknown total")
        TestSupport.expect(Plan.contentRange(nil, matchesStart: 50, total: 100) == false, "no header")
        for bad in ["", "bytes", "bytes */100", "items 50-99/100", "bytes 50-99", "bytes -1-99/100", "bytes 99-50/100",
                    "bytes 50-100/100", "bytes 5 0-99/100", "bytes +50-99/100", "bytes 50-99/100/1",
                    "bytes 99999999999999999999-1/2"] {
            TestSupport.expect(Plan.parseContentRange(bad) == nil, "\(bad.debugDescription) is not a content range")
        }
        TestSupport.expect(Plan.parseContentRange("bytes 50-99/100").map { [$0.start, $0.end, $0.total] } == [50, 99, 100],
                           "parsed")
    }

    private static func testPolishStatus() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let status = PolishModelStatus(model: "gemma-4-e4b", state: .downloading, bytesDone: 1_048_576,
                                       bytesTotal: 4_650_485_632, updatedAt: date)
        TestSupport.expectEqual(PolishModelStatus.decode(status.encoded()), status)
        let text = String(decoding: status.encoded(), as: UTF8.self)
        TestSupport.expect(text.contains("\"state\" : \"downloading\""), "state as the app reads it")
        TestSupport.expect(text.contains("\"updatedAt\" : \"2027-01-15T08:00:00Z\""), "ISO 8601 UTC dates")
        TestSupport.expect(text.contains("\"bytesTotal\" : 4650485632"), "sizes as integers")
        TestSupport.expect(!text.contains("reason") && !text.contains("bytesNeeded"), "absent fields are left out")
        TestSupport.expectEqual(PolishModelStatus.State.allCases.map(\.rawValue),
                                ["downloading", "verifying", "ready", "failed", "cancelled"])
        TestSupport.expectEqual(PolishModelStatus.Reason.allCases.map(\.rawValue),
                                ["network", "not-enough-space", "checksum", "server", "busy", "unknown-model"])
        for state in PolishModelStatus.State.allCases {
            for reason in [nil] + PolishModelStatus.Reason.allCases.map(Optional.some) {
                var s = status
                s.state = state
                s.reason = reason
                s.bytesNeeded = reason == .notEnoughSpace ? 6_650_485_632 : nil
                TestSupport.expectEqual(PolishModelStatus.decode(s.encoded()), s)
            }
        }

        // The fraction of the whole model.
        TestSupport.expectApproximatelyEqual(status.fraction, 1_048_576.0 / 4_650_485_632.0)
        var s = status
        s.bytesDone = 0
        TestSupport.expectEqual(s.fraction, 0)
        s.bytesDone = s.bytesTotal
        TestSupport.expectEqual(s.fraction, 1)
        s.bytesDone = s.bytesTotal + 10
        TestSupport.expectEqual(s.fraction, 1)
        s.bytesTotal = 0
        TestSupport.expectEqual(s.fraction, 0)
        s.state = .ready
        TestSupport.expectEqual(s.fraction, 1)

        // Stale: only a running state, only after staleAfter.
        let fresh = date.addingTimeInterval(PolishModelStatus.staleAfter)
        let old = date.addingTimeInterval(PolishModelStatus.staleAfter + 1)
        for state in PolishModelStatus.State.allCases {
            var t = status
            t.state = state
            TestSupport.expect(!t.isStale(now: fresh), "\(state) is not stale yet")
            TestSupport.expectEqual(t.isStale(now: old), state == .downloading || state == .verifying)
            TestSupport.expectEqual(t.isRunning, state == .downloading || state == .verifying)
        }

        // Bad files give nil; an unknown reason is dropped.
        TestSupport.expect(PolishModelStatus.decode(Data("{}".utf8)) == nil, "empty")
        TestSupport.expect(PolishModelStatus.decode(Data(count: 20_000)) == nil, "too large")
        let base = #""model":"gemma-4-e4b","bytesDone":1,"bytesTotal":2,"updatedAt":"2027-01-15T08:00:00Z""#
        TestSupport.expect(PolishModelStatus.decode(Data("{\(base),\"state\":\"weird\"}".utf8)) == nil, "unknown state")
        TestSupport.expect(PolishModelStatus.decode(Data("{\(base)}".utf8)) == nil, "no state")
        TestSupport.expectEqual(PolishModelStatus.decode(Data("{\(base),\"state\":\"failed\",\"reason\":\"gremlins\"}".utf8))?.reason,
                                nil)
        TestSupport.expectEqual(PolishModelStatus.decode(Data("{\(base),\"state\":\"failed\",\"reason\":\"checksum\"}".utf8))?.reason,
                                .checksum)
        TestSupport.expect(PolishModelStatus.decode(Data(#"{"model":"m","state":"ready","bytesDone":-1,"bytesTotal":2,"updatedAt":"2027-01-15T08:00:00Z"}"#.utf8)) == nil,
                           "negative bytes")
        TestSupport.expect(PolishModelStatus.decode(Data(#"{"model":"m","state":"ready","bytesDone":1,"bytesTotal":2,"updatedAt":"yesterday"}"#.utf8)) == nil,
                           "bad date")
    }
}
