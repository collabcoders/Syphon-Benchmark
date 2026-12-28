# Syphon fork benchmark

`bench.m` is one program used as both sender and receiver. It compiles against the fork and against
stock Syphon, so each path can be measured with the same code.

    bench serve <name> <seconds>      publish 1920x1080 frames
    bench receive <name> <seconds>    receive them and print statistics

Environment:

- `FPS` - target rate for the sender (default 60). `FPS=0` is uncapped: publish again as soon as the last call returns.
- `THREAD=main|bg` - publish from the main queue or a background queue (default main).
- `BUSY=<ms>` - block the process's main thread this long on every pass of its run loop.

Sender output: achieved rate while it had clients, and the cost of each `publish` call in microseconds.
Receiver output: distinct frames per second (after the first 30), frames missed, latency from the
sender's timestamp to the frame handler, the longest gap between frames, and how many callbacks ran
on the main thread.

## Building

You need Xcode and Git. Give `FORK` and `STOCK` either repository URLs or local directories
containing built `Syphon.framework` bundles. For example:

    FORK=https://github.com/collabcoders/Syphon-Framework.git STOCK=https://github.com/Syphon/Syphon-Framework.git sh build.sh

For URLs, the script clones the repositories and builds their default branches under `.build/`.
It reuses the cached builds on later runs; set `SYPHON_REFRESH_FRAMEWORKS=1` to fetch the latest
default-branch commits and rebuild if they changed. URL builds execute the repositories' Xcode
build steps, so use trusted sources. Local framework directories are not updated by this option.

The fork framework must include a signed `SyphonBridge.xpc` for `BenchX`; the fork's default Xcode
signing settings provide this.

This makes `forkbench` and `stockbench` (unsandboxed), and three ad-hoc signed sandboxed apps:
`BenchA` and `BenchB` (no embedded bridge, different app groups) and `BenchX` (embedded bridge).

## Running

    . ./go.sh
    export SYPHON_INSTALL_BRIDGE_AGENT=0        # stop forkbench installing the agent
    go "label" <sender> <receiver> <fps> <main|bg> [receiver BUSY ms] [sender BUSY ms]

    go "stock->stock"  ./stockbench ./stockbench 120 main
    go "direct"        $A $B 120 main           # agent must not be installed
    go "direct, busy"  $A $B 120 main 50
    go "agent"         $A ./stockbench 120 main # agent must be installed
    go "embedded"      $X ./stockbench 120 main
    go "uncapped"      $A $B 0 bg

Which path a sandboxed app takes depends on whether the bridge agent is running, so install or
remove it (Installer/uninstall-agent.sh in the repo) before the runs that need it.

The receiver deliberately doesn't call `-stop`: upstream Syphon can deadlock when `-stop` on the
main thread races a frame handler that is inside `-newSurface`.

## Debugging

Set `FORK` and `STOCK`, then build with debug symbols:

    FORK=/path/to/fork/Build/Products/Release STOCK=/path/to/stock/Build/Products/Release DEBUG=1 sh build.sh

The VS Code prompts accept the same repository URLs or local framework directories, with the
URLs above as defaults. To update cached URL builds, run the **Build Syphon benchmark (Debug,
refresh repositories)** task; the normal debug launch reuses the cached versions.

In VS Code, install the **LLDB DAP** extension by LLVM and use **Benchmark: serve** or
**Benchmark: receive** from the Run and Debug view. The extension requires the `lldb-dap`
executable from Xcode or another LLVM toolchain. The launch configurations compile with `DEBUG=1`,
use `forkbench`, and pass the required arguments.
For an end-to-end trace, start **Benchmark: serve**, then start **Benchmark: receive** in a second
debug session. Both defaults use the server name `debug-bench`.

## portprobe.m

The experiment showing a sandboxed app can exchange non-global IOSurfaces with an unsandboxed
process over a Mach name registered at run time under the app's group prefix. Modes: `agent`,
`send`, `recv`, `lookupid`, `notify`; see the comments in the file. To run it sandboxed, put the
binary in an app bundle signed with `groupA.entitlements` or `groupB.entitlements`.

## results/

Raw output from the runs on a MacBook Pro (Mac16,8, M4 Pro), macOS 15.8, ad-hoc signed builds.
Files 1 and 2 are before the direct path moved to Darwin notifications, 4 and 5 after.
In file 1 the sender column of some direct rows is missing or doubled (a harness fault fixed for the later files).
