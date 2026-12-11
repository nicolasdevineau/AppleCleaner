//
//  TestSupport.swift
//  Small helpers shared by the unit test programs (compiled with swiftc, see run.sh).
//

import Foundation

var testFailures = 0

/// Called first by each test program: results are printed as they come, so that a crash
/// does not swallow the lines already produced.
func startTests() {
    setvbuf(stdout, nil, _IONBF, 0)
}

func check(_ condition: @autoclosure () -> Bool, _ what: String, line: UInt = #line) {
    if condition() {
        print("PASS: \(what)")
    } else {
        print("FAIL: \(what) (line \(line))")
        testFailures += 1
    }
}

func finishTests() -> Never {
    print(testFailures == 0 ? "\nAll unit checks passed." : "\n\(testFailures) unit check(s) failed.")
    exit(testFailures == 0 ? 0 : 1)
}

/// A new empty folder under the system temporary directory, with its real path
/// (on macOS the temporary directory is reached through the /var symbolic link).
func makeScratchFolder(_ label: String) -> String {
    let base = NSTemporaryDirectory() + "pwarecleaner-tests-\(label)-\(UUID().uuidString)"
    try! FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    guard let resolved = realpath(base, nil) else { fatalError("realpath failed for \(base)") }
    defer { free(resolved) }
    return String(cString: resolved)
}

let cpuTypeX86_64: UInt32 = 0x0100_0007
let cpuTypeARM64: UInt32 = 0x0100_000C

#if arch(arm64)
let nativeCPUType = cpuTypeARM64
let otherCPUType = cpuTypeX86_64
#else
let nativeCPUType = cpuTypeX86_64
let otherCPUType = cpuTypeARM64
#endif

private func bigEndianBytes(_ value: UInt32) -> [UInt8] {
    [UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
}

/// Content of a fake 64-bit Mach-O slice: the magic, then `length - 4` copies of `filler`.
func fakeSlice(filler: UInt8, length: Int) -> [UInt8] {
    [0xcf, 0xfa, 0xed, 0xfe] + [UInt8](repeating: filler, count: length - 4)
}

/// A fake universal binary with one slice per entry of `slices`, laid out one after the other.
/// `overrideOffset` / `overrideSize` replace what the table says about the native slice, to
/// build malformed files.
func fakeFatBinary(slices: [(cpuType: UInt32, content: [UInt8])],
                   overrideOffset: UInt32? = nil, overrideSize: UInt32? = nil) -> Data {
    var bytes: [UInt8] = bigEndianBytes(0xcafe_babe) + bigEndianBytes(UInt32(slices.count))
    var offset = UInt32(8 + 20 * slices.count)
    var body: [UInt8] = []
    for slice in slices {
        let isNative = slice.cpuType == nativeCPUType
        bytes += bigEndianBytes(slice.cpuType)
        bytes += bigEndianBytes(0)
        bytes += bigEndianBytes(isNative ? (overrideOffset ?? offset) : offset)
        bytes += bigEndianBytes(isNative ? (overrideSize ?? UInt32(slice.content.count)) : UInt32(slice.content.count))
        bytes += bigEndianBytes(0)
        body += slice.content
        offset += UInt32(slice.content.count)
    }
    return Data(bytes + body)
}

let nativeSliceContent = fakeSlice(filler: 0xAA, length: 64)
let otherSliceContent = fakeSlice(filler: 0xBB, length: 96)

func standardFatBinary() -> Data {
    fakeFatBinary(slices: [(otherCPUType, otherSliceContent), (nativeCPUType, nativeSliceContent)])
}
