import Base
import Foundation
import Testing

@testable import Bench

@Test func treeMemoryCaseIsRegisteredUnderB9() {
    #expect(BenchCase.tree.map(\.budget?.id) == ["B9"])
    #expect(BenchCase.tree.allSatisfy { $0.unit == .megabytes })
    #expect(
        BenchCase.tree.allSatisfy { benchCase in
            BenchCase.registered.contains { $0.name == benchCase.name }
        })
}

@Test func treeMemoryRunsOnAFolderExpandingItsFirstFolders() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "TreeBenchTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer {
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            Issue.record(error, "removing \(folder.path)")
        }
    }
    for index in 0..<(UIBenchOptions.treeFolders + 2) {
        let child = folder.appending(path: "folder-\(index)")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        try Data().write(to: child.appending(path: "file"))
    }

    // The case runs the Bench executable, which a test run doesn't have; its body is
    // `footprintOfTree`, run here in-process. It throws unless every folder it expands lists.
    #expect(try await BenchCase.footprintOfTree(folder.path).isFinite)
}

@Test func treeMemoryFailsOnAFolderWithTooFewFolders() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "TreeBenchTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
        at: folder.appending(path: "only"), withIntermediateDirectories: true)
    defer {
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            Issue.record(error, "removing \(folder.path)")
        }
    }
    await #expect {
        try await BenchCase.footprintOfTree(folder.path)
    } throws: { error in
        String(describing: error).contains("expanded 1 of \(UIBenchOptions.treeFolders)")
    }
}
