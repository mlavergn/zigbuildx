# zigbuildx

> Zig build system extensions.

## Overview

zigbuildx is a library of extensions to the Zig build system: what
`std.Build` lacks, imported by a project's `build.zig` rather than copied
into each one. Nothing acts unless a `build.zig` calls it, and zigbuildx
has no dependencies of its own.

It covers three jobs:

- **Projects spread over several repositories.** A project and its sibling
  checkouts (`../mylib`) build together on a developer's machine, from the
  refs their manifests declare in a distribution build, or from one
  vendored tarball that needs no network.
- **Platforms.** Apple SDKs and `.xcframework`s, Swift dylibs, the Android
  NDK, GUI apps laid out as their platform runs them, and the directories a
  program keeps its files in.
- **Delivery.** What a build hands on: unsigned `.deb`, `.rpm` and `.dmg`
  packages, a signed iOS, tvOS or watchOS app and an `.ipa`, signed Windows
  and macOS programs, a signed macOS `.pkg`, and generated docs that include
  private declarations, served locally.

| Extension | What it does |
|---|---|
| `Deps` | Clones missing sibling checkouts and keeps them up to date, builds them from declared refs (`-Ddist`) or from a vendored tarball (`zig build vendor`), unpacks source archives, gives pinned dependencies their own git worktree, and repins zigbuildx |
| `Git` | Runs `git` commands for the build |
| `Xcode` | Finds an Apple platform's SDK (macOS, iOS, tvOS, visionOS, watchOS), sets a macOS deployment floor, links frameworks, assembles `.xcframework`s |
| `Swift` | Builds a Swift dylib that a Zig package links against |
| `App` | Installs a GUI executable as its platform expects: a macOS `.app` bundle, or a Linux desktop entry and icon |
| `Package` | Builds installable packages from `package.zon` and the build's artifacts: a `.deb` and an `.rpm` for Linux, a `.dmg` for macOS |
| `Platform` | Hands the program `package.zon`'s name and version and the directories it keeps its files in (`~/.local/bin`, `~/.config/<name>`, `~/.cache/<name>`), as constants and as functions that fill in the home where it runs |
| `Install` | Says where each of a project's products installs for one user on the target's OS (an application, a binary, a login program, a daemon), from `package.zon`, and hands the program the code that finishes the path where it runs; `UserInstall` installs one there for the user running the build |
| `Ipa` | Builds an iOS or tvOS app as Xcode would lay it out, signs it with zigcodesign, packs its `.ipa`, and can upload it to TestFlight; and a watchOS app |
| `Simulator` | Installs and launches an iOS, tvOS or watchOS app in Apple's Simulator, as a build step |
| `DeviceInstall` | Installs an app on an iPhone, iPad, Apple TV or Apple Watch paired with your Mac, as a build step, and can launch it |
| `Authenticode` | Signs Windows programs with Azure Artifact Signing, from a Mac, once you approve by Touch ID |
| `DeveloperId` | Signs macOS programs (plain executables) with a Developer ID Application certificate |
| `Pkg` | Builds a signed macOS installer (`.pkg`) that installs command line programs under `/usr/local` and puts them on `PATH` |
| `Android` | Builds Android native libraries against the NDK |
| `Docs` | Includes private declarations in Zig's generated documentation, builds a site in the style of Apple's with `docc`, and serves either locally |

### What it is not

- **Not a signer.** zigbuildx makes what a build produces, unsigned: an
  `.app` or a desktop entry, and `.deb`, `.rpm` or `.dmg` packages. The four
  exceptions are `Ipa`, since an iOS, tvOS or watchOS app runs nowhere
  unsigned, and `Authenticode`, `DeveloperId` and `Pkg`, since Windows and
  macOS warn about a program or an installer whose maker they cannot tell.
  They sign with [zigcodesign](https://github.com/mlavergn/zigcodesign),
  linked in: `Ipa` with an identity and a profile from files or a secrets
  store the build names, `Authenticode` with an Azure account from such a
  store, `DeveloperId` and `Pkg` with identities from files or such a store.
  zigbuildx holds no keys or store of its own.
- **Not a publisher.** `Ipa` can send the app it signed to TestFlight.
  Notarization, other uploads, release publishing, and `.apk` packages belong
  to a separate packager, which takes zigbuildx's output.
- **Not tied to a project.** It knows nothing about the projects that use
  it: each one calls what it needs from its own `build.zig`.

## Requirements

- **Zig 0.17.1 or a later 0.17.** `build.zig` refuses 0.17.0 and any other
  minor release.
- **Hosts:** macOS (Apple Silicon), Linux (arm64, x86_64) and Windows (x86_64,
  arm64). Apple-only extensions do nothing elsewhere.
- **Per extension:**
  - `Deps`: `git`; `curl` for an `https://` `.archive`.
  - `Xcode`, `Swift`: Xcode or the Command Line Tools; Xcode with the
    platform for iOS, tvOS, visionOS or watchOS.
  - `Android`: the Android SDK's NDK.
  - `App`: nothing; a macOS bundle builds on any host.
  - `Package`: nothing for `.deb` and `.rpm`, which build on any host; a
    macOS host for a `.dmg`.
  - `Ipa`: a Mac with Xcode and the iOS, tvOS or watchOS SDK. To sign,
    the zigcodesign, zigcrypto, zigsecrets and zigstorage checkouts beside
    your package (`../zigcodesign`), zigcodesign and zigsecrets from
    2026-12-27 or later; a build that does not sign needs none.
    Building the executable itself needs a Zig 0.17.1 patched for those
    platforms (`0.17.1+1`), as stock 0.17.1 does not compile them.
  - `Simulator`: a Mac with Xcode and the platform's Simulator runtime (Xcode >
    Settings > Components).
  - `DeviceInstall`: a Mac with Xcode, a paired device with Developer Mode on,
    and the zigcoredevice checkout beside your package (`../zigcoredevice`),
    1.0.0 or later (1.1.0 to find a watch you do not name); a build that
    installs on no device needs none.
  - `Authenticode`: a Mac, the four checkouts `Ipa` signs with, an [Azure Artifact
    Signing](https://learn.microsoft.com/azure/artifact-signing/) account, and
    network access while it signs.
  - `DeveloperId`: a Mac, the same four checkouts, a Developer ID Application
    certificate, and network access while it signs, for Apple's time stamp.
  - `Pkg`: what `DeveloperId` needs, and a Developer ID Installer certificate.
  - `Docs`: nothing; Apple's `docc` for `Docs.addSite`, from Xcode or a Swift
    toolchain on `PATH`.

## Setup

Add zigbuildx to a project, as a `.url` dependency (never a `.path`):

```sh
zig fetch --save git+https://github.com/mlavergn/zigbuildx
```

```zig
const zon = @import("build.zig.zon");
const zigbuildx = @import("zigbuildx");
```

To work on zigbuildx itself:

```sh
git clone git@github.com:mlavergn/zigbuildx.git
cd zigbuildx
make validate   # the gate: format, lint, build, test, cross-compile
make signing    # the signing tool's tests, with zigcodesign's checkouts beside this one
make device     # the device tool's tests, with ../zigcoredevice; they touch no device
make vendor     # the end-to-end check of zig build vendor (about a minute), before a release
```

`AGENTS.md` describes how each extension works.

## Configuration

- **`build.zig.zon` fields**, which Zig ignores and zigbuildx reads:
  - `.clone`: where `Deps` clones a missing `.path` dependency from.
  - `.archive`: instead of `.clone`, a zip `Deps` unpacks at the `.path`.
    It is not hash-checked, so point it at a source you trust over
    `https://`.
  - `.sha`, `.tag`, `.branch`: pin a dependency to its own worktree under
    `deps/` (`sync` only); `.checkout` names the shared checkout (default
    `../<name>`).
  - On a sibling (`../x`), `.branch` or `.tag` says what it is cloned at,
    and what a distribution build uses: a `.branch` is followed, a `.tag`
    is left where it is. `.sha` is refused there, and on any dependency
    under `cloneMissing`, which makes no worktrees.

```zig
.{
    // .name, .version, .fingerprint and .paths, as `zig init` writes them
    .dependencies = .{
        // zigbuildx itself, written by `zig fetch --save` or `zig build zigbuildx-pin`
        .zigbuildx = .{
            .url = "git+https://github.com/mlavergn/zigbuildx?ref=v9.0.0#<commit>",
            .hash = "zigbuildx-9.0.0-<hash>",
        },
        // A sibling checkout, cloned when ../mylib is missing
        .mylib = .{ .path = "../mylib", .clone = "git@github.com:org/mylib.git" },
        // A sibling that follows a branch other than the remote's default
        .mytool = .{ .path = "../mytool", .clone = "git@github.com:org/mytool.git", .branch = "dev" },
        // A sibling held at a release tag
        .myfmt = .{ .path = "../myfmt", .clone = "git@github.com:org/myfmt.git", .tag = "v2.1.0" },
        // A source release that is not a git repository, unpacked from a zip
        .sqlite = .{ .path = "sqlite", .archive = "https://www.sqlite.org/2026/sqlite-amalgamation-3540100.zip" },
        // Worktrees of a shared checkout, pinned to a tag, a branch or a commit
        .json = .{ .path = "deps/json", .clone = "git@github.com:org/json.git", .tag = "v1.2.0" },
        .log = .{ .path = "deps/log", .clone = "git@github.com:org/log.git", .branch = "main" },
        .csv = .{ .path = "deps/csv", .checkout = "../csv-checkout", .sha = "<commit>" },
    },
}
```

- **`package.zon`**, beside `build.zig.zon`: what a package says about
  itself (see *Packages*), and the folder its programs keep files in (see *User directories*).
- **Environment:** `ANDROID_HOME` or `ANDROID_SDK_ROOT`, and
  `ANDROID_NDK_HOME` or `ANDROID_NDK_ROOT`, each falling back to Android
  Studio's defaults.
- **Build options:** `-Ddist` (from `Deps`; see *Distribution builds*),
  `-Dmacos-min` (from `Xcode.standardTargetOptions`).
- **Git-ignore** `deps/` in a project that pins dependencies (and keep it
  out of `zig fmt` and linting), an `.archive`'s path, and `zig-pkg/` and
  `build.zig.zon.orig`, which a distribution build writes.

## Usage

### Dependencies

Call `Deps` first in `build()`, either `cloneMissing` or `sync`, not both
(`sync` does everything `cloneMissing` does, plus worktrees):

```zig
pub fn build(b: *std.Build) !void {
    zigbuildx.Deps.sync(b, zon);
    // ... every artifact and step ...
}
```

Whenever `build()` runs, `Deps` fetches and fast-forwards every sibling and
`.branch` worktree that has no work of its own; one with uncommitted
changes or unpushed commits, or on another branch than its `.branch`, is
skipped with a warning. A `.tag` sibling is never moved, and is warned
about when it is off its tag. When `Deps` clones or moves anything, the
build stops with `dependencies changed; re-run zig build`: run it again.

```sh
zig build deps            # list the worktrees: pin, commit, clean or dirty (sync)
zig build zigbuildx-pin   # pin zigbuildx to its newest release (`make buildxpin`); a branch pin stays on its branch
zig build dev             # after a distribution build (cloneMissing): put back build.zig.zon, to build against ../ again
zig build vendor          # write a source tarball that builds with no network (cloneMissing)
```

Import a lazy `.path` sibling's `build.zig` with `Deps.lazyImport`, not
`b.lazyImport`, and after `cloneMissing` or `sync`. Zig makes a missing
`.path` dependency a compile error, so `build()` would never run to clone
it; `Deps.lazyImport` answers null instead, and the re-run imports it:

```zig
zigbuildx.Deps.cloneMissing(b, @import("build.zig.zon"));
const mylib_build = zigbuildx.Deps.lazyImport(b, @This(), "mylib") orelse return;
```

### Apple platforms

```zig
const target = try zigbuildx.Xcode.standardTargetOptions(b, "26.0"); // macOS floor
var xcode = try zigbuildx.Xcode.initFor(b, target); // does nothing for non-Apple targets
try xcode.configure(lib); // needed for iOS, tvOS, visionOS and watchOS
xcode.linkFramework(lib.root_module, "CoreFoundation");
```

Assemble an `.xcframework` from one library per platform and architecture,
each built and configured for its own target as above:

```zig
const xcf = try zigbuildx.Xcode.addXcframework(b, .{ .name = "Hello", .libraries = &.{ ios, sim_arm64, sim_x86_64, macos }, .headers = b.path("include") });
if (xcf) |dir| b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = dir, .install_dir = .prefix, .install_subdir = "Hello.xcframework" }).step);
```

### Apps

`App` installs a GUI executable: on macOS `Hello.app` at the top of the
prefix (`LSMinimumSystemVersion` is the `-Dmacos-min` floor, else 13.0;
`CFBundleDocumentTypes` offers it in Open With for any file or folder, never
as the default), on
Linux `bin/hello` with `share/applications/hello.desktop` and the icon,
elsewhere the executable alone.

- The Linux files are named as Linux names them: `.name` in lowercase with
  hyphens for spaces (`Hello World` gives `bin/hello-world` and
  `hello-world.desktop`), while the desktop entry's `Name` stays `.name`.
  `.linux_name` names them otherwise; an app whose name comes out as its
  command-line program's must set it, or both are one file in `bin`.
- `.opens` says what a Linux launcher may hand the app (`.file` writes
  `Exec=hello %f`), and `.mime_types` the types a file manager offers it
  for (`"text/plain;inode/directory;"`), which needs `.opens`.
- `.plist_extra` adds raw `<key>…</key>` lines at the end of `Info.plist`'s
  dictionary; it must not repeat `CFBundleDocumentTypes`, which every
  bundle already has.
- A bad name, version or identifier (it must be reverse DNS, two parts or
  more: `com.example.hello`) fails the build when the app is built, and
  installs nothing.

```zig
const app: zigbuildx.AppBundle = .{ .name = "Hello", .identifier = "com.example.hello", .version = zon.version, .exe = exe, .icns = b.path("assets/Hello.icns"), .png = b.path("assets/Hello.png") };
const install = zigbuildx.App.addInstall(b, app, null); // or pass zigbuildx.App.addBundle(b, app), the .app as a LazyPath
b.step("app", "Install the app").dependOn(install);
b.getInstallStep().dependOn(install);
```

### Packages

`zig build package` writes installable packages into `zig-out/package/`: a
`.deb` and an `.rpm` for a Linux target, a `.dmg` of the app for macOS.
Linux packages install under `/usr`: programs in `bin`, libraries in
`lib/<name>` (which the programs find on their own), an app's desktop entry
and icon under `share`, and `.files` wherever `.dest` says. The same build
packs to the same bytes. A `.dmg` holds the app alone. Call `Package.add`
once, after the artifacts:

```zig
_ = zigbuildx.Package.add(b, .{
    .programs = &.{exe}, // usr/bin/<artifact name>
    .libraries = &.{.{ .path = lib.getEmittedBin(), .name = "libgreet.so.1" }},
    .files = &.{.{ .path = b.path("README.md"), .dest = "share/doc/hello/README.md" }},
    .app = app, // optional: desktop entry and icon on Linux, the .app in a .dmg on macOS
});
```

What the package says about itself comes from `package.zon`, when there is
one. Every field is optional:

```zig
.{
    .name = "hello", // default: build.zig.zon's .name, lower-case, '_' as '-'
    .version = "1.2.0", // default: build.zig.zon's .version
    .release = "1", // the .rpm release
    .summary = "Says hello", // default: the name
    .description = "Says hello.\n\nTwice.", // default: the summary
    .maintainer = "Example <dev@example.com>", // default: "Unknown"
    .license = "MIT", // default: "Unknown"
    .homepage = "https://example.com",
    .product_name = "Hello", // Xcode's PRODUCT_NAME: the .app, the desktop entry's Name
    .product_bundle_identifier = "com.example.hello", // Xcode's PRODUCT_BUNDLE_IDENTIFIER
    .products = .{.{ .name = "hello-agent", .type = .daemon }}, // what installs where: see Install locations
    .mdns_service = "_hello._tcp", // the DNS-SD service type its programs advertise
    .mdns_service_migrate = .{"_oldhello._tcp"}, // the types it used before
    .deb_depends = .{"libc6 (>= 2.31)"},
    .rpm_requires = .{"glibc >= 2.31"},
}
```

`product_name` and `product_bundle_identifier` keep the app's name and
identifier in `package.zon` with the rest: `Package.readInfo(b)` hands them
to `build()`, and `Package.add` refuses an app named otherwise.
`readInfo` is null while either manifest has a problem; fall back rather
than return, so `zig build package` still reports it:

```zig
const info = zigbuildx.Package.readInfo(b) orelse zigbuildx.PackageInfo{ .version = zon.version, .product_name = "Hello", .product_bundle_identifier = "com.example.hello" };
const app: zigbuildx.AppBundle = .{ .name = info.product_name, .identifier = info.product_bundle_identifier, .version = info.version, .exe = exe };
```

`mdns_service` and `mdns_service_migrate` keep the names the product is found
by over mDNS there too. zigbuildx checks that each is a service type
(`_name._tcp` or `_name._udp`), named once, and advertises nothing: `build()` hands them to
its programs from `Package.readInfo(b)`. Both are empty unless set.

A pre-release version sorts before its release (`1.2.0-rc.1` is written
`1.2.0~rc.1`). A bad field, two files at one path, or a target with no
package format fails only `zig build package`. rpm 6 refuses an unsigned
package by default: install it with `dnf install ./hello-1.2.0-1.x86_64.rpm`
(which warns) or `rpm -i --nosignature`, or sign it first.

### Install locations

A project that installs itself, or a program it starts at login or boot,
lists its products in `package.zon`, each with an install type:

```zig
.{
    .product_name = "Acme", // the folder login programs and daemons share
    .products = .{
        .{ .name = "Acme", .type = .application }, // something people open
        .{ .name = "acmectl", .type = .binary }, // a command on PATH
        .{ .name = "acme-updater", .type = .login }, // started when the user logs in
        .{ .name = "acmed", .type = .daemon }, // started at boot, as the user
    },
}
```

Each type installs for one user, where its OS expects it (zigbuildx's
`src/install/install_layout.zon`); `{product}` is `product_name`, else the
package name:

| Type | macOS | Windows | Linux |
|---|---|---|---|
| `.application` | `~/Applications` | `%LOCALAPPDATA%\Programs\<name>` | `~/.local/bin` |
| `.binary` | `~/.local/bin` | `%USERPROFILE%\.local\bin` | `~/.local/bin` |
| `.login` | `~/Library/Application Support/<product>` | `%LOCALAPPDATA%\<product>` | `~/.local/share/<product>` |
| `.daemon` | `~/Library/Application Support/<product>` | `%LOCALAPPDATA%\<product>` | `~/.local/share/<product>` |

`package.zon`'s `.paths.bin` moves `.binary` and Linux's `.application`
(see *User directories*). Any other OS has no directory. A product's name, like `product_name`, must
not be `.` or `..` or hold `/ \ " ` $ % :` or a control character, and no two
may differ only in case, since macOS and Windows ignore it.

`Install.resolve` gives `build()` a product's directory for the target's OS,
and a module for the program, which fills in `~`, `%LOCALAPPDATA%` and
`%USERPROFILE%` on the machine it runs on. Fail the program's build, not
every build, when there is no directory:

```zig
const found = zigbuildx.Install.resolve(b, .{ .name = "acmed", .target = target });
const options = b.addOptions();
options.addOption([]const u8, "install_dir", found.directory orelse "");
exe.root_module.addOptions("install", options);
if (found.problem) |message| exe.step.dependOn(&b.addFail(message).step);
exe.root_module.addImport(zigbuildx.Install.module_name, found.module); // "install_path"
```

```zig
const InstallPath = @import("install_path").InstallPath;
const dir = try InstallPath.resolve(allocator, builtin.os.tag, environ_map, @import("install").install_dir) orelse return error.NoHome;
```

`directory` is null, with `problem` saying why, when `package.zon` has a
problem, lists no product by that name, or the target is not macOS, Windows
or Linux. `Install.resolve` copies and registers nothing:
the program installs itself, and registers a login program or daemon with
launchd, Task Scheduler or systemd, as its own commands decide. A daemon's
files are the user's, so the program it runs as that user can replace them.

To install a product for the developer running the build (a `make install`),
declare a step with `UserInstall.add`. When it runs, it fills in that user's
`~` and copies the product into the directory above:

```zig
b.step("app-install", "Install Acme for this user").dependOn(zigbuildx.UserInstall.add(b, .{ .name = "Acme", .app = app })); // an .application: the AppBundle
b.step("cli-install", "Install acmectl for this user").dependOn(zigbuildx.UserInstall.add(b, .{ .name = "acmectl", .exe = ctl })); // any other type: the executable
```

- An `.application` installs as its platform runs it: `Acme.app` on macOS
  (copied beside the one there, then swapped in whole, so a failed copy
  leaves the old one), on Linux `bin/<linux name>` with its
  desktop entry under `~/.local/share/applications` and its icon under
  `~/.local/share/icons`, elsewhere the executable.
- Any other type installs its executable, named for the product
  (`acmectl`, whatever the artifact is called).
- Every file is written new, so it carries the time it was installed (a
  plain install keeps the cache's), and a running program's file is
  replaced, never written over. Windows will not replace a running
  program's file, so there it is renamed to `<name>.zigbuildx-old` first and
  deleted once the program exits, at the next install. On Linux `share/icons/hicolor` is touched
  too: a running GNOME or GTK desktop then shows the new entry and icon
  without a restart.
- It runs every time it is asked for, and only for this machine's OS and
  CPU architecture (`-Dtarget` for another fails it). Nothing is signed: sign an installed
  `.app` afterwards when the Mac needs it (`codesign --force --sign -`).
- A step that cannot install fails with the reason: no such product, both
  `app` and `exe` given or neither, an `.application` given no `app` or
  another type given one, or a problem `Install.resolve` reports. A copy that
  fails names the file it could not write.

### User directories

`Platform.module` gives a program `package.zon`'s fields and the directories
it keeps its files in, so every project spells them the same way:

```zig
exe.root_module.addImport(zigbuildx.Platform.module_name, zigbuildx.Platform.module(b)); // "package"
```

```zig
const package = @import("package");
const settings = try package.configFilePath(allocator, environ_map) orelse return error.NoHome;
```

| Constant (function) | macOS, Linux | Windows |
|---|---|---|
| `bin_path` (`binPath`) | `~/.local/bin` | `%USERPROFILE%\.local\bin` |
| `config_path` (`configPath`): settings and data | `~/.config/<product_slug>` | `~\.config\<product_slug>` |
| `config_file_path` (`configFilePath`) | `~/.config/<product_slug>/config.zon` | `~\.config\<product_slug>\config.zon` |
| `cache_path` (`cachePath`) | `~/.cache/<product_slug>` | `~\.cache\<product_slug>` |

- The constants keep `~` (Windows: `%USERPROFILE%`): the binary holds no
  one's home. Each function fills it in from the environment where the
  program runs (`HOME`; on Windows `USERPROFILE`, which Windows always sets,
  never a `HOME` a shell may add), and answers null
  when the environment names no home.
- Code that already holds the home calls the `From` forms instead
  (`package.configPathFrom(allocator, home)`), or `package.resolveFrom` for
  a path under a directory; `package.home(environ_map)` reads the home by
  the same rule:

  ```zig
  const logs = try package.resolveFrom(allocator, home, package.config_path ++ "/logs");
  ```
- One module serves every target: it picks the separator for the OS it is
  compiled for. `bin_path` is where `.binary` products install (see
  *Install locations*).
- The module also holds `name`, `version`, `product_name`,
  `product_bundle_identifier` and `product_slug`, completed as
  `Package` completes them.
- `product_slug` is the product's short, path-safe name: one directory name
  under `~/.config` and `~/.cache`. It defaults to the last part of
  `product_bundle_identifier`, lower-cased (`com.example.Acme` gives `acme`),
  else the package name, so renaming the identifier moves the directories.
  Programs that share one directory set the same slug:

  ```zig
  .{ .product_slug = "acme" } // ~/.config/acme for every Acme program
  ```

  It follows the rules of a product's name. A `package.zon` problem is the
  module's compile error, so only a build that imports it fails. Editing,
  creating or deleting `package.zon` runs `build()` again.
- `package.zon`'s `.paths` overrides the layout. That is supported but not
  recommended: the defaults are the layout every product shares. Each field
  is optional, starts with `~`, is written with `/` (zigbuildx spells it with
  `\` on Windows), and may hold `{product_slug}` and `{name}`, the package name:

  ```zig
  .paths = .{
      .bin = "~/.local/bin", // also where .binary products and Linux's .application install
      .config = "~/.config/{product_slug}", // config.zon stays inside it
      .cache = "~/.cache/{product_slug}",
  },
  ```

  `.bin` moves `Install` and `UserInstall` too, so the program and its
  installer agree; for a Linux `.application` it must end in `/bin`, whose
  `../share` holds the desktop entry.
- Nothing is created: the program makes its directories when it first writes.

### iOS, tvOS and watchOS apps (`.ipa`)

`Ipa.add` turns an executable built for iOS, tvOS or watchOS, device or
Simulator, into `<name>.app` as Xcode would lay it out: an `Info.plist` with
the keys Xcode writes, the compiled asset catalog and its app icon, and the
files given. Signed with an identity for an iOS or tvOS device, it also packs
`<name>.ipa`, which it can upload to TestFlight. A Mac with Xcode builds it.

```zig
const out = zigbuildx.Ipa.add(b, .{
    .name = "Hello",
    .identifier = "com.example.hello",
    .version = zon.version, // CFBundleShortVersionString
    .build_number = b.option([]const u8, "build-number", "CFBundleVersion") orelse "", // default: the version
    .exe = exe, // -Dtarget=aarch64-tvos.26.0 (or …-simulator): its minimum is MinimumOSVersion
    .files = &.{.{ .path = b.path("resources/data.json"), .name = "data.json" }},
    .assets = b.path("assets/Assets.xcassets"),
    .app_icon = "App Icon & Top Shelf Image", // tvOS brand assets; AppIcon on iOS
    .plist_extra = "    <key>UIApplicationSupportsIndirectInputEvents</key><true/>",
    .signing = .{
        .certificate = "../secrets/distribution.cer", // DER (as Apple issues it) or PEM
        .key = "../secrets/distribution.key.pem", // PKCS#8 PEM
        .profile = "../secrets/Hello.mobileprovision", // embedded; its entitlements are signed in
    },
});
// out.app is the signed .app; out.ipa is the .ipa, null unless signed for an iOS or tvOS device.
// out.installable is the one of them a device installs, null unless signed for a device.
```

- **In the Simulator:** `zigbuildx.Simulator.addRun(b, .{ .app = out.app,
  .identifier = "com.example.hello", .target = target })` is a step that
  installs and launches the app: in the platform's booted device (of
  several, the first of the newest runtime), else in the
  first of its newest runtime, which it boots, shown in Xcode's Device Hub (or
  the Simulator app, in an Xcode without it). A copy already running is
  stopped first. Any target but a Simulator's fails the step.
- **On a device:** `DeviceInstall.add` is a step that installs the
  app on a paired iPhone, iPad, Apple TV or Apple Watch, over USB or Wi-Fi.
  It has been tried on an iPhone over USB; the others and Wi-Fi are untested:

  ```zig
  const device = b.option([]const u8, "device", "The device to install on") orelse "";
  b.step("device", "Install and launch on a device").dependOn(zigbuildx.DeviceInstall.add(b, .{
      .ipa = out.installable, // the .ipa, or a watch's .app
      .target = target,
      .device = device, // a name, UDID, ECID, serial number or CoreDevice identifier
      .launch = true, // default: install only
  }));
  ```

  - **Which device:** with `.device` empty, the only iOS (or tvOS, or
    watchOS) device in reach. With several, the step fails and lists them,
    never choosing one. A zigcoredevice before 1.1.0 lists no watches: update
    the checkout, or name the watch.
  - **Signing:** the device takes an app signed for it: a development or ad hoc
    profile that lists it, or an enterprise one. From a store, that is
    `.development = true`; the App Store identity's `.ipa` is refused by the
    device.
  - **An app already there** is upgraded and keeps its data. `.launch` ends a
    copy that is running and starts the new one.
  - **A locked device** is waited for, up to 30 seconds. An install or a launch
    that takes over 10 minutes is stopped, and fails the step.
  - **zigcoredevice is linked in,** from `../zigcoredevice`, as zigcodesign is
    for signing: whatever that checkout holds, compiled only by a build that
    runs the step, with nothing to add to your `build.zig.zon`. While it is
    missing, that step alone fails, naming it.
  - **Refused:** a Simulator or other target, and a build that signs
    nothing for a device (`out.installable` is null). A watch's `out.ipa` is
    always null: pass `out.installable`.
- **watchOS:** `-Dtarget=aarch64-watchos.26.0` (or `…-simulator`)
  makes an app of the watch's own (`WKWatchOnly`), with no iPhone app beside
  it. A device's is the signed `.app` alone, for `DeviceInstall`: there is no
  `.ipa` (`out.ipa` is null) and no upload, as Apple takes a watch app only
  inside an iPhone app's. It is an arm64 app, which an Apple Watch Series 9,
  Ultra 2 or later runs from watchOS 26. Its profile is an iOS one that lists
  the watch; from a store, set `.development = true`, as a watch installs no
  app signed for the App Store. Only `swiftc` links SwiftUI, so there `.exe` is
  your Zig as a library and `.linked` the executable `swiftc` made of it.
- **Signing:** with `.certificate` and `.key` (or one PEM holding both, named
  for each) the app is signed for a device. Without them (`.signing = .{}`) it is signed ad hoc, as a
  Simulator runs it, with `.entitlements` naming any entitlements (an app
  group). Without `.signing` it is left unsigned. An identity that cannot
  sign fails the build, never signing ad hoc instead: a key that cannot be
  read, such as an encrypted one (`openssl pkcs8 -topk8 -nocrypt` converts
  it), a key that is not the certificate's, or a certificate out of date.
- **zigcodesign is linked in,** compiled from `../zigcodesign` the first time
  a build signs (under half a minute): there is no program to install or
  configure. It is whatever that checkout holds, not a pinned version.
- **From a secrets store:** `.store = "/path/to/team.zsec"` (with no
  `.certificate`, `.key` or `.profile`) signs with the App Store identity in
  that zigsecrets store, and embeds the profile of the store's app whose
  bundle ID is `.identifier`; `.development = true` takes the development
  identity and profile instead. In ZigSecrets, turn on a token's **Use with
  Touch ID** for the bundle ID once; every signed build then asks for Touch ID
  or your login password, and is given no token or key. macOS also asks once
  whether the signing tool may read the token (**Always Allow**): once for all
  your projects, and again when the tool changes. Unlocking the Mac with Touch
  ID in the last 5 minutes counts as approval. With no token kept, or no
  approval, the build fails rather than signing ad hoc. `.entitlements` is
  required: the profile's are never signed in from the store. Someone must be
  at the Mac, so a build server signs from files.
- **Entitlements without your team or app in them:** `.entitlements` may use
  the variables Xcode's files do, filled in as the app is signed:
  `$(AppIdentifierPrefix)` (the team ID and a dot), `$(TeamIdentifier)` (the
  team ID) and `$(CFBundleIdentifier)` (`.identifier`). The team is the one
  the store's token covers, or the profile's; an ad hoc signature has none, so
  only `$(CFBundleIdentifier)` works there. Your file is not changed.

  ```xml
  <key>application-identifier</key>
  <string>$(AppIdentifierPrefix)$(CFBundleIdentifier)</string>
  <key>com.apple.developer.team-identifier</key>
  <string>$(TeamIdentifier)</string>
  ```
- **To TestFlight:** `.upload = true`, with `.store`, validates the `.ipa` and
  uploads it with the store's App Store Connect key, under the same approval,
  which is then always asked for. Every build with it set uploads, so give it
  an option of its own (`-Dupload`). Only an upload Apple's tool says
  succeeded passes. That tool reads the key from a file, which is yours alone
  and is deleted when it is done or you press Ctrl-C; one left by a crash is
  deleted by your next upload.
- **Profiles:** a profile that is made for another app, has expired or does
  not hold the signing certificate fails the build. A wildcard
  profile (`TEAM.*`) is accepted, and the app is signed with its own
  identifier in place of the wildcard, as Xcode does.
- **Paths:** the signing paths are absolute or from the package root,
  whichever directory `zig build` runs in. The identity's files are never
  copied into the build cache; keep them out of the source tree.
- **Every build** rebuilds and re-signs the app, so an edited asset catalog
  or a new Xcode is always picked up.
- **Refused** when the app is built: a bad name, identifier, version or
  build number; a target that is not iOS, tvOS or watchOS, or
  states no minimum, or a watch's below watchOS 26 (its Simulator takes any);
  a device's target that is not arm64 (`arm-ios`, `x86_64-tvos`);
  a library as `.exe` without `.linked`; a
  Simulator build given an identity, a profile without one, or half an
  identity; `.store` with a certificate, key or profile, or without
  `.entitlements`, or for a watch without `.development`; `.development`
  without `.store`; `.upload` without `.store`, with `.development`, or for a
  watch or a Simulator; entitlements with any other `$(…)`, or naming the team
  when nothing says which signs; an empty signing path (use `null` for none);
  an `.app_icon` without `.assets`; a
  file named with `=`, or named like something the bundle already holds
  (the executable, `Info.plist`, `embedded.mobileprovision`,
  `_CodeSignature`, `Assets.car`, in any case).

### Signed Windows programs (Authenticode)

`Authenticode.add` signs programs built for Windows with an Azure Artifact
Signing account (once Trusted Signing), from a Mac. Only a hash of each goes
to Azure, never the program, and the signing key never leaves Azure.

```zig
const signed = zigbuildx.Authenticode.add(b, .{
    .exes = &.{ cli, gui }, // -Dtarget=x86_64-windows or aarch64-windows
    .store = "/path/to/team.zsec",
    .account = "my-signing", // the Azure signing account's name
    .program = "Example", // the name Windows shows
});
// One signed copy per program, in the same order: install these, not the programs.
b.getInstallStep().dependOn(&b.addInstallBinFile(signed[0], "tool.exe").step);
```

- **Set up once.** In Azure: an active Public Trust certificate profile, and
  an app registration with a client secret and the role *Artifact Signing
  Certificate Profile Signer* on the signing account. In ZigSecrets: **New
  Signing Keypath…**, *Windows Authenticode*, which asks for the account's
  endpoint, profile, tenant ID, client ID and client secret; then a token over
  `codesign/microsoft/<account>`, with **Use with Touch ID** turned on.
- **The client secret expires** on the date chosen in Azure, and signing then
  fails saying so: make a new one in the app registration, and put its *Value*
  (not its Secret ID) in the store's `client-secret` entry.
- **Each signing** asks for Touch ID or your login password, once for all the
  programs in one `add`. It always asks: unlike an app's, a recent Touch ID
  unlock never counts, since every PC trusts what the account signs. macOS also asks once whether the signing tool may read the token
  (**Always Allow**), and again when the tool changes. Someone must be at the
  Mac.
- **Unchanged programs are not signed again,** and ask for nothing: the signed
  copies are cached, as what a build makes is.
- **A brief failure is retried:** when Azure or the time-stamp server is busy
  or cannot be reached, the request is sent again a few times before the build
  fails.
- **Every signature is time-stamped** (by DigiCert's server), since Azure's
  certificates last only days: a signed program stays valid after them.
- **Nothing goes out unsigned.** With no token kept, no approval, a missing or
  wrong item, or an answer from Azure that does not check out, the build fails
  and says what to do.
- **Refused:** a program not built for Windows, or already signed; two
  programs of one name in one `add`; no store; an account name Azure would not
  have; any host but a Mac.
- SmartScreen may still warn about a new program at first: Microsoft says its
  reputation builds up with downloads.

### Signed macOS programs (Developer ID)

`DeveloperId.add` signs plain macOS executables, such as a command line tool,
with a Developer ID Application certificate, so another Mac can tell who made
them.

```zig
const signed = zigbuildx.DeveloperId.add(b, .{
    .programs = &.{.{ .exe = cli, .identifier = "com.example.tool" }}, // -Dtarget=aarch64-macos
    .store = "/path/to/team.zsec",
    .team = "ABCDE12345", // its token turned on in ZigSecrets
});
// One signed copy per program, in the same order: install these, not the programs.
b.getInstallStep().dependOn(&b.addInstallBinFile(signed[0], "tool").step);
```

- **From a secrets store:** the store holds the team's *Apple Developer ID
  Application* keypath (ZigSecrets, **New Signing Keypath…**), and a token over
  `codesign/apple/<team ID>` has **Use with Touch ID** turned on for *Mac
  programs of team …*. You approve once for all the programs in one `add`. It
  always asks: unlike an app's, a recent Touch ID unlock never counts, since
  every Mac trusts what the team signs. macOS also asks once whether the signing
  tool may read the token (**Always Allow**), and again when the tool changes.
- **From files:** `.certificate` (DER or PEM) and `.key` (unencrypted PKCS#8
  PEM), or one PEM holding both, named for each. This asks no one, so it suits
  a build server.
- **Paths:** the store's and the identity's are absolute or from the package
  root, whichever directory `zig build` runs in. The identity's files are never
  copied into the build cache; keep them out of the source tree.
- **Every signature** has the hardened runtime and Apple's time stamp, which is
  what notarization asks of a program. A program that loads other people's
  libraries or makes code as it runs needs `.entitlements` for that.
- **The `.identifier`** is how macOS knows the program from one version to the
  next: keep it.
- **Unchanged programs are not signed again,** and ask for nothing. Another
  certificate file, or an edited entitlements file, signs them all again. An
  identity replaced *in a store* is not noticed, since looking would need your
  approval: delete your package's `.zig-cache` after replacing one, above all
  one that was revoked.
- **Apple's time-stamp server** is asked again a few times when it cannot be
  reached, and the build fails when it takes over a minute for one signature.
- **Not notarized.** A Mac still refuses to open a program *downloaded* by a
  browser until it is, which a separate packager does. One copied by a tool
  that sets no quarantine flag runs.
- **Refused:** a program not built for macOS; an identifier that is not reverse
  DNS (two parts or more, `com.example.tool`); two programs of one name in one
  `add`; entitlements that are not a plist, before you are asked to approve; a
  store and files together, or half of either; a certificate of another kind, out
  of date or not the key's;
  any host but a Mac. Nothing is ever signed ad hoc instead.
- For an `.app`, sign the finished bundle with a packager: this signs
  executables alone.

### macOS installer packages (`.pkg`)

`Pkg.add` signs command line programs as `DeveloperId.add` does, and builds a
signed installer of them:

```zig
const pkg = zigbuildx.Pkg.add(b, .{
    .programs = &.{.{ .exe = cli, .identifier = "com.example.tool" }}, // -Dtarget=aarch64-macos
    .identifier = "com.example.tool", // installs to /usr/local/example/tool
    .version = zon.version,
    .store = "/path/to/team.zsec",
    .team = "ABCDE12345",
});
b.step("pkg", "Build the installer").dependOn(&b.addInstallFile(pkg, "tool.pkg").step);
```

- **What it installs:** each program, under its own name, in
  `/usr/local/<organization>/<name>/bin`, from the identifier's last two parts;
  that folder on `PATH` for new shells, through `/etc/paths.d/<name>`; and
  `uninstall.sh` beside `bin/`, which removes all of it. Installing a new
  version removes the old one first.
- **Two identities:** the team's Developer ID Application one signs the
  programs, and its Developer ID Installer one the package. From a store, one
  approval covers both, and the store needs an *Apple Developer ID Installer*
  keypath too. From files, name `.installer_certificate` and `.installer_key`
  beside `.certificate` and `.key`.
- **The rest is `DeveloperId`'s:** the paths, the hardened runtime and time
  stamps, `.entitlements`, and nothing signed again while nothing changed.
- **Not notarized:** a Mac still refuses to open a package *downloaded* by a
  browser until it is, which a separate packager does. `sudo installer -pkg
  <file> -target /` installs it either way.
- **Refused:** what `DeveloperId` refuses; an identifier that is not three parts
  of letters, digits and `-`, since they go into scripts that run as root; a
  version that does not start with a digit. No package is ever left unsigned.

### Swift, Android and docs

```zig
const shim = zigbuildx.Swift.addDylib(b, .{ .name = "shim", .sources = &.{b.path("swift/Shim.swift")}, .target = target, .optimize = optimize });
zigbuildx.Swift.link(exe.root_module, "shim", shim);

var android = zigbuildx.Android.init(b);
try android.resolve();
try android.configure(lib); // lib's target from zigbuildx.Android.resolveTarget(b, .arm64V8a, 30)

const docs = zigbuildx.Docs.includePrivate(b, lib.getEmittedDocs());
// Serve it on 127.0.0.1 (a free port, or a fixed one), open the browser, block until Ctrl-C.
// It answers only as 127.0.0.1 or localhost, not under another name for this machine.
b.step("docs-serve", "Serve the docs").dependOn(zigbuildx.Docs.addServe(b, docs, 0));
```

`Docs.addSite` builds a second kind of site, in the style of Apple's
documentation: a page for each declaration, a sidebar to browse and filter
them, and links between types.

```zig
if (b.isRoot()) {
    const site = zigbuildx.Docs.addSite(b, .{
        .name = "mylib",
        .source = b.path("src"),
        .readme = b.path("README.md"),
        .exclude = &.{"testing"}, // directories under src to leave out
    });
    const install_site = b.addInstallDirectory(.{ .source_dir = site, .install_dir = .prefix, .install_subdir = "site" });
    b.step("site", "Build the docs site").dependOn(&install_site.step);
    b.step("site-serve", "Serve the docs site").dependOn(zigbuildx.Docs.addServe(b, site, 0));
}
```

- **It needs Apple's `docc`,** from Xcode or a Swift toolchain on `PATH`,
  when the site is built; no other step does.
- **`.name`** is a Zig identifier: the title, and the first part of every URL.
- **Everything is listed,** private and undocumented declarations included;
  only a `pub` in the signature tells them apart. `.public_only = true` leaves
  out what is not `pub`, and anything inside a type that is not.
- **`.exclude`** names directories under `.source`; one that is not there fails
  the build, so a misspelled name never publishes what it was meant to hide.
- **Each directory with a `module.zig` is a module** with a page of its own,
  introduced by its `//!` comment. A declaration is listed once, in the module
  that defines it, however many barrels re-export it.
- **The README's tagline and `## Overview`** introduce the project.
- **Left out:** whatever follows a file's `// Unit Tests` comment, imports,
  `Self`, and scoped loggers.
- **To publish it,** copy the directory to the root of any static host. Delete
  `zig-out/site` and build again first: installing never removes a page an
  earlier build left, which may be of a private declaration.

## Build routes

A project with siblings builds three ways:

| Route | Builds from | Network |
|---|---|---|
| develop (`zig build`) | your checkouts at `../x` | fetches and fast-forwards siblings |
| distribution (`zig build -Ddist`) | the manifests' refs on the remotes | on every configure |
| vendored (`zig build vendor`) | your checkouts' `HEAD`s, frozen in one `.tar.gz` | none, to build the tarball or from it |

### Distribution builds

A distribution build gives the same tree every time: every sibling,
siblings of siblings included, is built at the ref its manifest declares.

| Declared | A distribution build uses |
|---|---|
| `.tag = "v2.1.0"` | that tag |
| `.branch = "dev"` | the tip of `origin/dev` |
| neither | the tip of the remote's default branch |

If two manifests name different refs for one sibling, the first found (the
root's first) wins, with a warning. The first run exits 1 after setting
the siblings up, so run it twice:

```sh
zig build -Ddist || zig build -Ddist
zig build -Ddist test
```

- **Under `cloneMissing`,** the build reads nothing outside the project:
  each sibling is cloned into `.zig-cache/`, staged into `zig-pkg/`, and
  `build.zig.zon` is rewritten to name it by hash (the original is kept as
  `build.zig.zon.orig`). Never commit the rewritten manifest; `zig build
  dev` puts the original back. Every sibling needs a `.clone` or an
  `.archive`.
- **Under `sync`,** each sibling is cloned or moved to its ref beside the
  project (`../x`), so build from a folder with room for them. A sibling
  with work of its own fails the build rather than being moved.
- **Private repositories** need only git's credentials (a deploy key,
  `GIT_SSH_COMMAND`, or a token through `git config url.<…>.insteadOf`), as
  long as they are siblings: Zig fetches a `.url` dependency itself.
- **Refused:** a `.sha` sibling, a cycle, a ref the remote does not have, or
  a failed clone; the manifest is left as it was.

### Vendored source tarballs

`zig build vendor` (under `cloneMissing`) writes
`zig-out/vendor/<name>-<version>-<commit>.tar.gz`: the project and every
package it reads, at the commits you last built. It builds with Zig 0.17
and fetches nothing, so it needs no git, credentials or network, and none
of the siblings' repositories have to exist any more. Before writing it,
zigbuildx builds the tarball's tree with no packages available, so a
tarball that would need the network is never written.

```sh
tar xzf app-1.2.0-0123456789ab.tar.gz
cd app-1.2.0-0123456789ab
zig build                 # nothing is fetched, cloned or updated
```

- **Refused, all at once:** uncommitted changes to tracked files in the
  project or a sibling; a `.branch` sibling not on that branch, or a `.tag`
  sibling not at it; a project or sibling that is not its own git
  checkout; a manifest a distribution build rewrote (run `zig build dev`).
- **Warned:** a `HEAD` no remote branch holds; the tarball builds, but
  nobody else can fetch that commit.
- **Not included:** untracked files, Zig itself, and anything outside the
  packages, such as an SDK or an NDK.
- **Credentials** in a `.clone`, `.archive` or git remote URL are left out of
  the tarball, and so are those in the project's own `.url`s. Ones in a
  sibling's `.url`, or in any other file, ship as they are.
- **Inside a vendored tree** zigbuildx does nothing: `-Ddist`, `dev`,
  `zigbuildx-pin` and `vendor` fail with a message.
- `sync` does not declare `vendor` yet.

## Migrating

7.x needs no change from 6.6. Earlier:

### From 6.0

- **`vendor` is a step of `cloneMissing`:** rename a `vendor` step of your
  own, as Zig refuses two steps of one name.

### From 5.x

- **A distribution build takes `-Ddist`,** and no environment variable turns
  it on.
- **Under `cloneMissing`, `-Ddist` stages the siblings** rather than cloning
  them to `../x`. Every sibling needs a `.clone` or an `.archive`; git-ignore
  `zig-pkg/` and `build.zig.zon.orig`.
- **`dev` is a step of `cloneMissing`:** rename a `dev` step of your own.
- **Fetches prune:** a branch deleted on the remote is reported gone rather
  than built stale. Local branches and tags are never removed.
- **`zigbuildx-pin` moves a pre-release pin** (`v5.2.0-rc1`) to the newest
  release once one is newer, and refuses to run while a distribution build
  has `build.zig.zon` rewritten.

### From 4.x

- **`-Dupdate` is gone:** every build that runs `build()` updates, skipping
  any checkout with work of its own. Drop `-Dupdate` from scripts.
- **`Deps.guard` and `deps-mark` are gone:** delete the
  `zigbuildx.Deps.guard(b);` line.
- **`zig build deps` only lists:** its `--update` is gone.
- **Tag checkouts are not fetched,** so `zig build deps` reports a tag moved
  upstream only after something else fetched its checkout.
