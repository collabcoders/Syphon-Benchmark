#!/bin/sh
# Builds the benchmark against the fork and against stock Syphon.
#   FORK=<dir containing the fork's Syphon.framework> STOCK=<dir containing stock Syphon.framework> sh build.sh
set -e
: "${FORK:?set FORK to the directory holding the fork's Syphon.framework}"
: "${STOCK:?set STOCK to the directory holding stock Syphon.framework}"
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
