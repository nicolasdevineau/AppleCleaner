//
//  LipoTests: thinning of one universal binary (AppleCleaner/Logic/Lipo.swift).
//

import Foundation

startTests()
let scratch = makeScratchFolder("lipo")
let fm = FileManager.default

// A well-formed universal binary is reduced to the slice of this Mac.
do {
    let path = scratch + "/good"
    try! standardFatBinary().write(to: URL(fileURLWithPath: path))
    check(thinBinaryUsingMachO(executablePath: path), "a universal binary is thinned")
    check(fm.contents(atPath: path) == Data(nativeSliceContent), "the file now holds exactly the native slice")
}

// A file that is not a universal binary is left alone.
do {
    let path = scratch + "/thin"
    let content = Data(nativeSliceContent)
    try! content.write(to: URL(fileURLWithPath: path))
    check(!thinBinaryUsingMachO(executablePath: path), "a thin binary is not touched")
    check(fm.contents(atPath: path) == content, "its content is unchanged")
}

// A symbolic link is not followed: the file it points to must not be rewritten.
do {
    let target = scratch + "/outside-target"
    let link = scratch + "/link"
    let original = standardFatBinary()
    try! original.write(to: URL(fileURLWithPath: target))
    try! fm.createSymbolicLink(atPath: link, withDestinationPath: target)
    check(!thinBinaryUsingMachO(executablePath: link), "a symbolic link is refused")
    check(fm.contents(atPath: target) == original, "the file behind the link is unchanged")
}

// Malformed tables must be refused without crashing and without touching the file.
// (Kept last: before the bounds checks existed, these trapped.)
do {
    let cases: [(String, Data)] = [
        ("slice size beyond the end of the file",
         fakeFatBinary(slices: [(otherCPUType, otherSliceContent), (nativeCPUType, nativeSliceContent)], overrideSize: 10_000)),
        ("slice offset beyond the end of the file",
         fakeFatBinary(slices: [(otherCPUType, otherSliceContent), (nativeCPUType, nativeSliceContent)], overrideOffset: 50_000)),
        ("offset + size overflowing 32 bits",
         fakeFatBinary(slices: [(otherCPUType, otherSliceContent), (nativeCPUType, nativeSliceContent)], overrideOffset: 0xFFFF_FFF0, overrideSize: 0x40)),
        ("slice overlapping the header",
         fakeFatBinary(slices: [(otherCPUType, otherSliceContent), (nativeCPUType, nativeSliceContent)], overrideOffset: 4)),
    ]
    for (index, testCase) in cases.enumerated() {
        let path = scratch + "/malformed-\(index)"
        try! testCase.1.write(to: URL(fileURLWithPath: path))
        check(!thinBinaryUsingMachO(executablePath: path), "refused: \(testCase.0)")
        check(fm.contents(atPath: path) == testCase.1, "file unchanged: \(testCase.0)")
    }
}

try? fm.removeItem(atPath: scratch)
finishTests()
