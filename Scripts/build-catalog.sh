#!/bin/zsh
# Without arguments, prepare an extension-only release and stage its signed index.
# build-app.sh passes --release or --dev and the already-built products and signing identity.
set -euo pipefail
cd "${0:A:h}/.."

mode=${1:-extensions}
site=site/extensions/extensions.json
repo=https://github.com/pietz/wicket
case "$mode" in
  --dev)
    output=build/catalog-dev
    bin=$2 identity=$3
    base="file://${PWD// /%20}/$output"
    ;;
  --release)
    output=build/catalog
    bin=$2 identity=$3
    tag="v$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    ;;
  extensions)
    if [[ -n $(git status --porcelain --untracked-files=all) ]]; then
      echo "Commit the extension changes before preparing their release." >&2
      exit 1
    fi
    output=build/catalog-extensions
    identity="${WICKET_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
      | awk '/Developer ID Application: .*\(34MWWCL4H2\)/ {print $2; exit}')}"
    [[ -n $identity ]] || { echo "no Developer ID Application identity for team 34MWWCL4H2" >&2; exit 1; }
    ;;
  *) echo "usage: Scripts/build-catalog.sh" >&2; exit 2 ;;
esac

verify_index() {
  swift -e '
import CryptoKit
import Foundation
let path = URL(filePath: CommandLine.arguments[1])
let publicKey = Data(base64Encoded: CommandLine.arguments[2])!
let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
let encoded = try String(contentsOf: path.appendingPathExtension("sig"), encoding: .utf8)
guard let signature = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
  key.isValidSignature(signature, for: try Data(contentsOf: path))
else {
  FileHandle.standardError.write(Data("Catalog signature does not match SUPublicEDKey\n".utf8))
  exit(1)
}
' "$1" "$(plutil -extract SUPublicEDKey raw Resources/Info.plist)"
}

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
typeset -A previous minimum_app catalog_order=(calculator 0 units 1 links-search 2 caffeinate 3)
serial=0
if [[ $mode != --dev ]]; then
  verify_index "$site"
  serial=$(plutil -extract serial raw "$site")
  count=$(plutil -extract entries raw -expect array "$site")
  for (( row=0; row<count; row++ )); do
    name=$(plutil -extract "entries.$row.id" raw "$site")
    plutil -extract "entries.$row" json -o "$staging/$name.json" "$site"
    previous[$name]="$staging/$name.json"
  done
  if [[ $mode == extensions ]]; then
    tag="extensions-$(( serial + 1 ))"
    if git rev-parse --verify --quiet "refs/tags/$tag" >/dev/null; then
      echo "Tag $tag already exists. Update main to the latest published index." >&2
      exit 1
    fi
  fi
  base="$repo/releases/download/$tag"
fi

entries=() manifests=()
changed=0
for manifest in Sources/Extensions/*/wicket.json(N); do
  source=${manifest:h}
  name=${source:t}
  declaration="$source/.minimum-app-version"
  minimum=""
  if [[ -f $declaration ]]; then
    minimum=$(<"$declaration")
    if ! swift -e "$(<Sources/WicketApp/ExtensionVersion.swift)
"'exit(ExtensionVersion(CommandLine.arguments[1]) == nil ? 1 : 0)' "$minimum"; then
      echo "$declaration must contain a semantic version." >&2
      exit 1
    fi
    # Local dev builds pair these sources with the matching host before its release version is set.
    if [[ $mode != --dev ]]; then minimum_app[$name]=$minimum; fi
  fi
  old=${previous[$name]:-}
  if [[ -n $old ]]; then
    unset "previous[$name]"
    url=$(plutil -extract url raw "$old")
    # The asset's tag identifies exactly the source that was packaged, including shared sources.
    shipped=${url%/*}
    shipped=${shipped##*/}
    files=("$source" "docs/extensions/$name.md" LICENSE)
    for file in "$source"/*.swift; do
      [[ -L $file ]] && files+=("${${file:A}#$PWD/}")
    done
    git rev-parse --verify "refs/tags/$shipped^{commit}" >/dev/null
    if git diff --quiet "refs/tags/$shipped" -- "${files[@]}" ":(exclude)$declaration"; then
      old_minimum=$(plutil -extract minimumApp raw -expect string "$old" 2>/dev/null || true)
      if [[ $minimum != $old_minimum ]]; then
        if [[ -n $minimum ]]; then
          plutil -replace minimumApp -string "$minimum" "$old"
        else
          plutil -remove minimumApp "$old"
        fi
        changed=1
      fi
      entries+=("$(<"$old")")
      continue
    fi
    old_version=$(plutil -extract manifest.version raw "$old")
    new_version=$(plutil -extract version raw "$manifest")
    if ! Scripts/check-extension-version.sh "$old_version" "$new_version"; then
      echo "$name changed since $shipped. Bump version in $manifest." >&2
      exit 1
    fi
  fi
  manifests+=("$manifest")
done
(( ${#manifests} || ${#previous} )) && changed=1

rm -rf "$output"
mkdir -p "$output"
index="$output/extensions.json"
if [[ $mode != --dev && $changed == 0 ]]; then
  cp "$site" "$site.sig" "$output/"
  [[ $mode != extensions ]] || echo "The catalog is up to date."
  exit 0
fi

if [[ $mode == extensions && ${#manifests} != 0 ]]; then
  # SwiftPM takes one --product per invocation.
  for manifest in "${manifests[@]}"; do
    source=${manifest:h}
    swift build -c release -Xswiftc -warnings-as-errors --product "${source:t}"
  done
  bin=$(swift build -c release --show-bin-path)
fi

timestamp=(--timestamp)
runtime=(--options runtime)
[[ $mode == --dev ]] && timestamp=()
[[ $identity == - ]] && runtime=()
for manifest in "${manifests[@]}"; do
  source=${manifest:h}
  name=${source:t}
  folder="$staging/$name"
  mkdir "$folder"
  cp LICENSE "$manifest" "$source/"*.swift "$folder/"
  cp "docs/extensions/$name.md" "$folder/README.md"
  cp "$bin/$name" "$folder/main"
  codesign --force --sign "$identity" $runtime $timestamp "$folder/main" >/dev/null
  ditto -c -k --norsrc --noextattr --noacl "$folder" "$output/$name.zip"
  sha=$(shasum -a 256 "$output/$name.zip" | cut -d' ' -f1)
  order=${catalog_order[$name]:-null}
  minimum=""
  [[ -z ${minimum_app[$name]:-} ]] || minimum=",\"minimumApp\":\"${minimum_app[$name]}\""
  entries+=("{\"id\":\"$name\",\"url\":\"$base/$name.zip\",\"sha256\":\"$sha\",\"order\":$order$minimum,\"manifest\":$(<"$manifest")}")
done

if [[ $mode != --dev ]]; then
  serial=$(( serial + 1 ))
fi
print -r -- "{\"serial\":$serial,\"entries\":[${(j:,:)entries}]}" > "$index"
plutil -convert json -r "$index"
if [[ $mode != --dev ]]; then
  signing=(--account wicket)
  if [[ -n ${SPARKLE_KEY_FILE:-} ]]; then
    signing=(--ed-key-file "$SPARKLE_KEY_FILE")
  fi
  .build/artifacts/sparkle/Sparkle/bin/sign_update "${signing[@]}" -p "$index" > "$index.sig"
  verify_index "$index"
fi
if [[ $mode == extensions ]]; then
  cp "$index" "$index.sig" site/extensions/
  git add site/extensions/extensions.json site/extensions/extensions.json.sig
  zips=("$output"/*.zip(N))
  if (( ${#zips} )); then
    echo "Commit the staged index, then publish the new assets before pushing main:"
    echo "  git tag $tag"
    echo "  git push origin $tag"
    echo "  gh release create $tag ${(j: :)zips} --verify-tag --prerelease --title 'Wicket extensions ($serial)'"
  else
    echo "Commit the staged index and push main to publish the catalog changes."
  fi
fi
