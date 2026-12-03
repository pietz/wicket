import Foundation

do {
  let data = FileHandle.standardInput.readDataToEndOfFile()
  let request = try JSONDecoder().decode(SystemRequest.self, from: data)
  if let view = try answer(request, using: .live) {
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: view))
  }
} catch {
  FileHandle.standardError.write(Data("Could not read the System request or encode its response.\n".utf8))
  exit(1)
}
