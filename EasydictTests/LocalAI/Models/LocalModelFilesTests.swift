@testable import Easydict
import Foundation
import Testing

@Suite("Local model files")
struct LocalModelFilesTests {
    // MARK: Internal

    @Test("Published model metadata is pinned to an HTTPS revision and distinct locations")
    func catalog() {
        let all = LocalModelFiles.File.allCases
        let translators = LocalModelFiles.Translation.allCases.map(\.file)
        #expect(Set(translators).count == translators.count)
        #expect(Set(all) == Set(translators + [.ocr, .projector, .layout]))
        #expect(Set(all.map(\.url)).count == all.count)
        for model in all {
            #expect(model.url.deletingLastPathComponent() == LocalModelFiles.directory)
            #expect(model.remote.scheme == "https")
            #expect(model.remote.host == "huggingface.co")
            #expect(model.remote.deletingLastPathComponent().lastPathComponent.count == 40)
            #expect(model.remote.lastPathComponent == model.rawValue)
            #expect(model.bytes > 0)
            #expect(model.digest.count == 64)
        }
    }

    @Test("A fresh install needs Q4 only and an offline Q8 upgrade remains ready")
    @MainActor
    func requiredModels() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = LocalModelManager(installer: ModelInstaller(directory: folder), defaults: defaults)
        #expect(manager.translation == .q4)
        #expect(manager.required == [.translationQ4, .ocr, .projector, .layout])
        #expect(!manager.ready)
        let files: [LocalModelFiles.File] = [.translationQ8, .ocr, .projector, .layout]
        for file in files {
            try emptyModel(file, at: folder.appendingPathComponent(file.rawValue))
        }
        manager.refresh()
        #expect(manager.required == files)
        #expect(manager.ready)
        let q4 = LocalModelFiles.File.translationQ4
        try emptyModel(q4, at: folder.appendingPathComponent(q4.rawValue))
        manager.refresh()
        #expect(manager.translation == .q4)
        #expect(manager.ready)
        #expect(!manager.required.contains(.translationQ8))
        try FileManager.default.removeItem(at: folder.appendingPathComponent(q4.rawValue))
        manager.refresh()
        #expect(manager.translation == .q8)
        #expect(manager.ready)
    }

    @Test("Invalid imports leave existing weights and neighboring files untouched")
    func rejectImport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let installer = ModelInstaller(directory: folder)
        let destination = folder.appendingPathComponent(LocalModelFiles.File.translationQ4.rawValue)
        let source = folder.appendingPathComponent("short")
        try Data("prior".utf8).write(to: destination)
        try Data("abc".utf8).write(to: source)
        let digest = try await ModelInstaller.digest(source) { _ in }
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        await #expect(throws: ModelInstaller.Failure.self) {
            try await installer.install(.translationQ4, from: source) { _ in }
        }
        #expect(try Data(contentsOf: destination) == Data("prior".utf8))
        #expect(try Data(contentsOf: source) == Data("abc".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    @Test("A same-size corrupt model is rejected until replaced, and links are never accepted")
    @MainActor
    func corruptFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let installer = ModelInstaller(directory: folder)
        let model = LocalModelFiles.File.layout
        let file = folder.appendingPathComponent(model.rawValue)
        try emptyModel(model, at: file)
        let manager = LocalModelManager(installer: installer)
        #expect(manager.installed.contains(model))
        #expect(installer.state(of: model) == .unchecked)
        await #expect(throws: ModelInstaller.Failure.self) {
            try await manager.prepareForUse([model])
        }
        #expect(installer.state(of: model) == .invalid)
        #expect(!manager.installed.contains(model))
        #expect(manager.failure != nil)

        let moved = folder.appendingPathComponent("old")
        try FileManager.default.moveItem(at: file, to: moved)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: moved)
        #expect(installer.state(of: model) == .missing)
        try FileManager.default.removeItem(at: file)
        try emptyModel(model, at: file)
        manager.refresh()
        #expect(installer.state(of: model) == .unchecked)
        #expect(manager.installed.contains(model))
        #expect(!manager.verified)
    }

    @Test("Cancelling a staged import leaves only the original files in the model directory")
    func cancelImport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = LocalModelFiles.File.layout
        let destination = folder.appendingPathComponent(model.rawValue)
        let source = folder.appendingPathComponent("input")
        try Data("prior".utf8).write(to: destination)
        try emptyModel(model, at: source)
        let installer = ModelInstaller(directory: folder)
        let task = Task {
            try await installer.install(model, from: source) { _ in
                let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                #expect(files?.count == 2)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: destination) == Data("prior".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    @Test("All local model files match their published digests", .tags(.requiresLocalEnvironment))
    func verifiedFiles() async throws {
        let installer = ModelInstaller()
        for model in LocalModelFiles.File.allCases {
            try await installer.verify(model) { _ in }
            #expect(installer.state(of: model) == .verified)
        }
        try await installer.verifyForUse(LocalModelFiles.File.allCases)
    }

    @Test("A verified import loses its verification on an in-place edit or removal", .tags(.requiresLocalEnvironment))
    func changedFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = LocalModelFiles.File.layout
        let installer = ModelInstaller(directory: folder)
        try await installer.install(model, from: model.url) { _ in }
        #expect(installer.state(of: model) == .verified)
        let original = try await installer.verifyForUse([model])
        #expect(original.isCurrent)
        try await installer.install(model, from: model.url) { _ in }
        #expect(!original.isCurrent)
        let replacement = try await installer.verifyForUse([model])
        #expect(replacement.isCurrent)
        let copy = folder.appendingPathComponent(model.rawValue)
        let handle = try FileHandle(forWritingTo: copy)
        try handle.write(contentsOf: Data([0, 0, 0, 0]))
        try handle.close()
        #expect(!replacement.isCurrent)
        #expect(installer.state(of: model) == .unchecked)
        await #expect(throws: ModelInstaller.Failure.self) {
            try await installer.verifyForUse([model])
        }
        #expect(installer.state(of: model) == .invalid)
        try FileManager.default.removeItem(at: copy)
        #expect(installer.state(of: model) == .missing)
    }

    @Test("A response cannot repeat the first part or splice a different model into a download")
    func byteRanges() throws {
        func response(_ code: Int, _ range: String = "") throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(
                url: LocalModelFiles.File.layout.remote, statusCode: code, httpVersion: nil,
                headerFields: ["Content-Range": range]
            ))
        }
        #expect(try ModelInstaller.receivedBytes(response(200), range: 0 ..< 10, total: 22) == 22)
        let partial = try response(206, "bytes 20-21/22")
        #expect(try ModelInstaller.receivedBytes(partial, range: 20 ..< 22, total: 22) == 2)
        for invalid in try [
            response(200),
            response(404),
            response(206, "bytes 0-1/22"),
            response(206, "bytes 20-21/25"),
        ] {
            #expect(throws: ModelInstaller.Failure.self) {
                _ = try ModelInstaller.receivedBytes(invalid, range: 20 ..< 22, total: 22)
            }
        }
    }

    @Test("Interrupted model downloads resume at the last complete range and never write through links")
    func resume() throws {
        typealias Partial = ModelInstaller.DownloadFile
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: folder) }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = try Partial(for: .layout, in: folder)
        #expect(first.offset == 0)
        try first.handle.write(contentsOf: Data("prefix".utf8))
        try first.handle.truncate(atOffset: UInt64(Partial.chunkSize + 1234))
        #expect(throws: (any Error).self) { _ = try Partial(for: .layout, in: folder) }
        try first.handle.close()
        let resumed = try Partial(for: .layout, in: folder)
        #expect(resumed.offset == Partial.chunkSize)
        #expect(try resumed.handle.offset() == UInt64(Partial.chunkSize))
        #expect(try resumed.handle.seekToEnd() == UInt64(Partial.chunkSize))
        try resumed.handle.seek(toOffset: 0)
        #expect(try resumed.handle.read(upToCount: 6) == Data("prefix".utf8))
        try resumed.handle.close()
        #expect(ModelInstaller(directory: folder).state(of: .layout) == .missing)
        let neighbor = folder.appendingPathComponent("neighbor")
        try manager.moveItem(at: first.url, to: neighbor)
        try manager.createSymbolicLink(at: first.url, withDestinationURL: neighbor)
        #expect(throws: (any Error).self) { _ = try Partial(for: .layout, in: folder) }
        try manager.removeItem(at: first.url)
        try manager.linkItem(at: neighbor, to: first.url)
        #expect(throws: ModelInstaller.Failure.self) { _ = try Partial(for: .layout, in: folder) }
    }

    @Test("A complete partial file with a wrong digest cannot replace an installed model")
    func invalidPartial() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: folder) }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = LocalModelFiles.File.layout
        let destination = folder.appendingPathComponent(model.rawValue)
        let partial = ModelInstaller.DownloadFile.url(for: model, in: folder)
        try Data("previous".utf8).write(to: destination)
        try emptyModel(model, at: partial)
        let installer = ModelInstaller(directory: folder)
        await #expect(throws: ModelInstaller.Failure.self) {
            try await installer.install(model, from: nil) { _ in }
        }
        #expect(!manager.fileExists(atPath: partial.path))
        #expect(try Data(contentsOf: destination) == Data("previous".utf8))
    }

    // MARK: Private

    private func emptyModel(_ model: LocalModelFiles.File, at file: URL) throws {
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(model.bytes))
    }
}
