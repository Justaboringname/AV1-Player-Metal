import Foundation
import Metal

// The app compiles its shaders at run time and quietly falls back to the CPU when that fails.
// Compile them here too, so that a mistake stops the build. usage: check_shaders DIRECTORY
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
guard let device = MTLCreateSystemDefaultDevice() else { exit(0) }  // No GPU, for example in a VM.
for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
where file.pathExtension == "metal" {
  let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").map { line in
    guard line.hasPrefix("#include \"") else { return line }
    return try String(contentsOf: directory.appending(path: line.split(separator: "\"")[1]), encoding: .utf8)
  }
  do {
    let library = try device.makeLibrary(source: lines.joined(separator: "\n"), options: nil)
    for name in library.functionNames { _ = try device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
  } catch {
    FileHandle.standardError.write(Data("\(file.lastPathComponent): \(error.localizedDescription)\n".utf8))
    exit(1)
  }
}
