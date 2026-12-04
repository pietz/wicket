#!/bin/zsh
# Share the updater's SemVer comparison with the catalog build.
set -euo pipefail
version_source=$(<"${0:A:h}/../Sources/WicketApp/ExtensionVersion.swift")
swift -e "$version_source
"'
let old = CommandLine.arguments[1]
let new = CommandLine.arguments[2]
guard let previous = ExtensionVersion(old), let proposed = ExtensionVersion(new),
  previous.precedes(proposed)
else {
  FileHandle.standardError.write(Data("Extension version must increase: \(old) → \(new)\n".utf8))
  exit(1)
}
' "$1" "$2"
