#!/bin/sh
# Builds the benchmark against the fork and against stock Syphon.
#   FORK=<framework directory or repository URL> STOCK=<framework directory or repository URL> sh build.sh
set -e
: "${FORK:?set FORK to a framework directory or repository URL}"
: "${STOCK:?set STOCK to a framework directory or repository URL}"

resolve_framework() {
  resolved_dir=$2
  case "$2" in
    https://*|http://*|ssh://*|git@*:*)
      url=$2
      url_hash=$(printf '%s' "$url" | shasum -a 256 | cut -d ' ' -f 1)
      cache_dir="$PWD/.build/url-$1-$url_hash"
      source_dir="$cache_dir/source"
      products_dir="$cache_dir/derived/Build/Products/Release"
      mkdir -p "$cache_dir"
      if ! mkdir "$cache_dir/lock" 2>/dev/null; then
        printf '%s\n' "Error: framework cache is locked: $cache_dir/lock" >&2
        exit 1
      fi
      trap 'rmdir "$cache_dir/lock"' EXIT
      trap 'exit 1' HUP INT TERM
      if [ ! -d "$source_dir/.git" ]; then
        git clone --depth 1 -- "$url" "$source_dir"
      fi
      if [ "$(git -C "$source_dir" remote get-url origin)" != "$url" ]; then
        printf '%s\n' "Error: unexpected repository in $source_dir" >&2
        exit 1
      fi
      if [ "${SYPHON_REFRESH_FRAMEWORKS:-0}" = 1 ]; then
        if [ -n "$(git -C "$source_dir" status --porcelain)" ]; then
          printf '%s\n' "Error: cached source has uncommitted changes: $source_dir" >&2
          exit 1
        fi
        git -C "$source_dir" fetch --depth 1 origin HEAD
        git -C "$source_dir" checkout --detach FETCH_HEAD
      fi
      if [ ! -d "$source_dir/Syphon.xcodeproj" ]; then
        printf '%s\n' "Error: $url does not contain Syphon.xcodeproj at its root." >&2
        exit 1
      fi
      commit=$(git -C "$source_dir" rev-parse HEAD)
      if [ ! -f "$cache_dir/built-commit" ] || [ "$(cat "$cache_dir/built-commit")" != "$commit" ] || [ ! -d "$products_dir/Syphon.framework" ]; then
        xcodebuild -project "$source_dir/Syphon.xcodeproj" -scheme Syphon -configuration Release -derivedDataPath "$cache_dir/derived" build
        printf '%s\n' "$commit" > "$cache_dir/built-commit"
      fi
      resolved_dir=$products_dir
      rmdir "$cache_dir/lock"
      trap - EXIT HUP INT TERM
      ;;
  esac
  if [ ! -d "$resolved_dir/Syphon.framework" ]; then
    printf '%s\n' "Error: $1 must be a repository URL or a local directory containing Syphon.framework; got: $2" >&2
    exit 1
  fi
}
for var in FORK STOCK; do
  if [ "$var" = FORK ]; then dir=$FORK; else dir=$STOCK; fi
  resolve_framework "$var" "$dir"
  if [ "$var" = FORK ]; then FORK=$resolved_dir; else STOCK=$resolved_dir; fi
done
FLAGS="-fobjc-arc -O2 -framework Syphon -framework Cocoa -framework IOSurface"
if [ "${DEBUG:-0}" = "1" ]; then
  FLAGS="-fobjc-arc -O0 -g -framework Syphon -framework Cocoa -framework IOSurface"
fi
mk() { # name entitlements keep|strip
  rm -rf "$1.app"; mkdir -p "$1.app/Contents/MacOS" "$1.app/Contents/Frameworks"
  cp -R "$FORK/Syphon.framework" "$1.app/Contents/Frameworks/"
  [ "$3" = strip ] && rm -rf "$1.app/Contents/Frameworks/Syphon.framework/Versions/A/XPCServices"
  clang $FLAGS -F"$FORK" -Wl,-rpath,@executable_path/../Frameworks bench.m -o "$1.app/Contents/MacOS/$1"
  sed "s/test.syphon.boxed/test.syphon.$1/; s/>Boxed</>$1</g" Info.plist > "$1.app/Contents/Info.plist"
  codesign -s - -f "$1.app/Contents/Frameworks/Syphon.framework"
  codesign -s - -f --entitlements "$2" "$1.app"
}
mk BenchA groupA.entitlements strip     # App Store style, app group A
mk BenchB groupB.entitlements strip     # App Store style, app group B
mk BenchX embedded.entitlements keep    # sandboxed with the embedded bridge
clang $FLAGS -F"$FORK" -Wl,-rpath,"$FORK" bench.m -o forkbench
clang $FLAGS -F"$STOCK" -Wl,-rpath,"$STOCK" bench.m -o stockbench
clang -fobjc-arc -framework Foundation -framework IOSurface portprobe.m -o portprobe
for a in BenchA BenchB BenchX; do SYPHON_INSTALL_BRIDGE_AGENT=0 "./$a.app/Contents/MacOS/$a" receive warmup 0.3 >/dev/null; done
echo built
