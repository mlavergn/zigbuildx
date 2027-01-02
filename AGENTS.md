# AGENTS.md

This file provides guidance to coding agents working with code in this repository.

## Project

zigbuildx is a library of Zig build system extensions: logic `std.Build` lacks,
imported from other projects' `build.zig` instead of copied into each one.

- **`README.md` is the overview; this file is the implementation.** The
  README tells a consumer what zigbuildx is and is not, what each
  extension does, and how to set it up, configure it and call it, with
  the refusals and steps a consumer meets. How it works (file layouts,
  algorithms, locks, the Zig 0.17 behaviour each choice rests on, how to
  check a change) goes here. A change updates both: the README in a
  consumer's terms, this file with the mechanism.

- **Zig 0.17, 0.17.1 or later.** A `comptime` guard in `build.zig` refuses any
  other minor release, and 0.17.0. Several extensions work around 0.17.0 defects (see
  *Workarounds*).
- **It runs on every host.** The code executes inside other projects' build
  runners on macOS, Linux and Windows. Host-specific behaviour is a runtime
  branch on `b.graph.host`, so a Windows-only mistake compiles on macOS;
  `make cross` catches it.
- **No dependencies but zigcodesign, for signing, and zigcoredevice, for
  installing on a device.** `build.zig.zon` `.dependencies` stays empty. `Ipa`,
  `Authenticode`, `DeveloperId` and `Pkg` link zigcodesign's module into a
  second host tool from its checkout beside the consumer (`Signing`),
  only in a build that signs; every other build compiles and needs none of it
  (decided 2026-12-25, the owner's call: a linked module, never a program that
  is run). `DeviceInstall` links zigcoredevice's into a third the same way
  (`Checkouts`), never from `build.zig.zon` (2026-12-31, the owner's call).
- **Unsigned output, four signed outputs, no releases.** `App` makes the app,
  laid out as its platform runs it (a `.app`, a desktop entry); `Package`
  wraps what the build makes in an unsigned `.deb`, `.rpm` or `.dmg`.
  Other signing, notarization, publishing, and `.apk` packages are a separate
  packager's, which takes zigbuildx's output. 4.0.0 removed `Pkg` and `Apk`; 7.2.0
  brought the formats back as `Package`, and 8.4.0 `Pkg`, signed. The signed outputs are `Ipa`
  (7.4.0, at an owner's request), since an iOS, tvOS or watchOS app runs nowhere
  unsigned, `Authenticode` (8.1.0, the owner's call, 2026-12-25), which
  signs Windows programs with an Azure account, and `DeveloperId` (8.2.0, the
  owner's call, 2026-12-27), which signs plain macOS programs, and `Pkg` (8.4.0,
  the owner's call, 2026-12-28), which packages them for macOS's installer. `Ipa` signs in process with zigcodesign's module, with an
  identity, profile and entitlements from files, or a zigsecrets store,
  the consumer names: zigbuildx keeps no key and no store. From the
  keychain it takes only the token that reads that store, through
  zigcodesign, once the Mac's owner approves. The one upload is that
  app's `.ipa` to App Store Connect, when asked (`IpaOptions.upload`;
  both 2026-12-25, the owner's call).
- **It is a base module.** Never name a project that depends on zigbuildx,
  in code, docs or examples: zigbuildx knows nothing about its consumers.
  Use generic names (`../mylib`, `../a`) in examples.

## Build / Test

- `make`: format and test. `ZIG` (default `zig`, 0.17 here) is the compiler.
- `zig build test -Dtest-filter=<substring>`: one test.
- `make validate`: **the gate**, which must pass before a change is done:
  clean, format, lint, build, test, then `cross`. Any lint finding or
  warning fails it.
- `make cross`: compiles the suite and the host tool for x86_64 and aarch64
  Windows and Linux, without running them.
- `format`, `lint` and `validate` come from `../styleguide/Makefile.in`, so
  they need that sibling checkout. `make lint` runs `zlint -c
  ../styleguide/zlint.json -S --deny-warnings` over `build.zig` and `ZIG_DIRS`
  (default `src cli web`; only `src/` exists). Add new source roots to
  `ZIG_DIRS`.
- `make signing`: the signing tool's tests (`src/signing/`),
  which need the checkouts at `../`: `zig build test-signing
  -Dsigning-checkouts=<their folder>`. Not part of `test` or `validate`,
  which run without them; run it after changing `Ipa`, `IpaRun`, `IpaSign`,
  `Authenticode`, `AuthenticodeSign`, `DeveloperId`, `DeveloperIdSign`, `Pkg`,
  `PkgSign`, `Pkgbuild`, `Signing` or `Checkouts`, or when zigcodesign's API or a checkout's
  `build.zig` changes.
- `make device`: the device tool's tests (`src/device/`), over zigcoredevice's
  recorded `devicectl` output, so no device is touched; they need
  `../zigcoredevice`, 1.1.0 or later for the recorded watch: `zig build
  test-device -Ddevice-checkouts=<its parent>`. Not part of `validate`. Run it
  after changing `DeviceInstall`, `DeviceInstallRun`, `TimedRunner` or
  `Checkouts`, or when zigcoredevice's API changes.
- `zig build site`: zigbuildx's own DocC site, into `zig-out/site` (`site-serve`
  serves it). It needs `docc`; the unit test that runs `docc` skips without it.
- `make tag`: tags `v<.version>` and pushes it; `zigbuildx-pin` finds
  releases by that tag.
- `make vendor`: the test "vendor end to end" in `src/deps/vendor.zig`, which
  skips unless `-Dvendor-check` is passed (an option, since a cached
  configure keeps a Run step's environment). Through real `zig build`
  runs it builds a scratch consumer (`../a` → `../b`, a lazy `.url`
  dependency, zigbuildx from a copy of its `.paths`), checks the refusals,
  vendors it, removes every origin and builds the unpacked tarball with no
  packages. About a minute; not part of `validate`. Run it after changing
  `Vendor` or `Stage`. Never run it beside `make test`: both empty the packages
  of one scratch global cache, so each can fail the other.

Unit tests cannot cover how the build graph is wired, and `refAllDecls` does
not analyze nested functions, so a typo in an unreferenced method compiles.
Check graph changes in a scratch consumer outside this repo, re-fetching
after every change (the hash pins the contents):

```sh
zig fetch --save=zigbuildx ../zigbuildx   # from the scratch package
```

- **`App`:** a scratch consumer with an `.icns`, a PNG and a resource (any
  bytes do): on macOS `zig build`, then `plutil -lint` the plist, check the
  executable bit, `codesign --force --sign -` and `codesign --verify --deep
  --strict` (a fake dylib in `frameworks` cannot be signed; leave it out), and
  `open -n`; `-Dmacos-min` reaches `LSMinimumSystemVersion`; a bad identifier
  fails with its message; `-Dtarget=x86_64-linux-gnu` (with and without
  `linux_subdir`) and `-Dtarget=x86_64-windows` show the other layouts.
- **`UserInstall`:** a scratch consumer with a `package.zon` naming an
  `.application` and a `.binary`, built with `HOME` (Windows: `USERPROFILE`)
  pointed at a scratch folder: the files land where `Install.resolve` says,
  stamped now rather than with the cache's time, `hicolor` touched on Linux,
  the `.app` replaced whole on macOS (then `codesign --force --sign -` it),
  no `.zigbuildx-new` or `.zigbuildx-old` left beside it, and a second run
  with nothing rebuilt installs again. On Windows, which can only be
  compiled here, a running program's replacement is left to a Windows host.
- **`Platform`:** a scratch consumer whose program imports `package` and
  prints each constant and resolved path: `zig build run` on macOS, then
  `-Dtarget=x86_64-windows` and `-Dtarget=aarch64-linux-musl` compile (the
  generated `package.zig` in `.zig-cache` shows each OS's spelling).
  Creating `package.zon` with a `.product_slug`, then only a
  `.product_bundle_identifier` (its last part, lower-cased, becomes the slug),
  then `.paths` overrides with `{product_slug}` and `{name}` (Windows spells
  them with `\`), setting a bad slug (`a/b`: the compile error carries the
  message), and deleting it each re-run `build()`; a second unchanged `zig
  build` does not.
- **`Package`:** the same scratch consumer with a program, a fake library,
  a file and the `App`, without and then with a `package.zon`:
  `-Dtarget=aarch64-linux-musl` (podman's machine is arm64, so the programs
  run), then in Debian (`docker.io/library/debian:trixie-slim`) `dpkg-deb
  --info`/`--contents`, `dpkg -i`, run it, `dpkg --verify`, `dpkg -r`; in
  Fedora (`registry.fedoraproject.org/fedora:latest`, rpm 6) `rpm -qip`,
  `rpm -Kv` (both SHA-256 digests OK), `rpm -qplv`, `rpm -qpR`,
  `rpm -i --nosignature`, run it, `rpm -V`, `rpm -e`, and `dnf install
  --disablerepo='*'`. The slim Debian image excludes `/usr/share/doc`, so
  `dpkg --verify` lists those files as missing. On macOS, the native target
  gives the `.dmg`: `hdiutil verify`, attach it, `plutil -lint`, run the app.
  Creating, editing and deleting `package.zon` must each re-run `build()`.
- **`Ipa`:** a scratch consumer with a trivial `main` built by the patched
  Zig (`../zig17/stage/zig/zig`, `0.17.1+1`) through `Xcode.configure`, a
  file, `plist_extra` and an entitlements file: for
  `-Dtarget=aarch64-tvos.26.0-simulator` signed ad hoc, `plutil -lint`,
  `codesign --verify --strict -vv`, `codesign -d --entitlements -`, and
  `xcrun simctl install` on a booted Simulator; for `aarch64-tvos.26.0` with
  a throwaway identity (`zigcodesign generate-self-signed-certificate
  --profile apple-distribution --pem-filename …`), and from a throwaway
  store whose token is kept for the bundle ID (`TestPlace` in
  `ipa_sign.zig` shows what the store holds; zigsecrets'
  `SigningToken.save` keeps the token, `remove` it after), approved,
  declined and with none kept (symlinks to the checkouts
  beside the consumer do, and without them the step must name the one
  missing, then work once it is there; search `.zig-cache` for the token
  afterwards), `unzip -l` the `.ipa`
  (`Payload/<name>.app/…` only), `codesign -dvv`, the `DT…` keys, and
  `otool -l` for `LC_ENCRYPTION_INFO_64` (Zig's linker writes it,
  `cryptid 0`). Keep the scratch package under a path with a space, give it
  an asset catalog (a color set will do) and a relative `entitlements` path,
  and run `zig build` from a subdirectory: `Assets.car` appears, and an
  edit to the catalog rebuilds it. A real profile and Apple identity are the
  consumer's to try. For `aarch64-watchos.26.0-simulator`, `.linked` is a
  SwiftUI executable `swiftc` made of `exe`'s library: `plutil -p` shows
  `WKApplication`, `WKWatchOnly` and a `UIDeviceFamily` of 4; for
  `aarch64-watchos.26.0`, signed ad hoc, `vtool -show-build` says `WATCHOS` and
  `codesign --verify --strict` passes, `codesign -dvvv` shows `Hash
  choices=sha256` (as Apple's own signature does), and `aarch64-watchos.11.0` and
  `arm-watchos.26.0` each fail with their message.
- **`Simulator`:** `Ipa`'s scratch consumer for a Simulator target, with a step
  over `Simulator.addRun`: with no device of the platform booted it boots one
  of the newest runtime, with one booted it uses that, and a second run stops
  the app and shows the new copy (on tvOS, not its Home screen). A device
  target, a macOS target and a platform whose runtime Xcode lacks each fail
  with their message. With several booted it takes the newest runtime's first.
- **`DeviceInstall`:** `Ipa`'s scratch consumer for `aarch64-ios.26.0`, with a
  step over it, first with no checkout beside it (the step names it, and plain
  `zig build` passes), then a symlink. A `.device` no device has fails with
  `devicectl`'s message and touches nothing; so does an empty one with several
  devices in reach, which are listed. A Simulator or macOS target and a
  null `.ipa` each fail with their message, a watch's naming
  `IpaOutput.installable`. Installing for real changes
  someone's device: ask its owner first, and never use an app it already has.
- **`Authenticode`:** a scratch consumer beside symlinks to the checkouts, with
  two trivial programs for `-Dtarget=x86_64-windows` (then `aarch64`), a path
  with a space, and a throwaway store. `zig build --verbose` shows the
  command, each `--in=` before its `--out=`. With no token kept the build
  fails saying so, installs no program, and asks no one; a wrong target, no
  store and a missing checkout each fail with their message, only when the
  signed copies are asked for. A real signature needs the owner: their Azure
  account, their approval, and Windows to check it
  (`Get-AuthenticodeSignature`). Afterwards search `.zig-cache` for the client
  secret.
- **`DeveloperId`:** a scratch consumer as `Authenticode`'s, with two trivial
  programs for `-Dtarget=aarch64-macos.26.0`, one with entitlements, and
  throwaway identities (`zigcodesign generate-self-signed-certificate --profile
  developer-id-application`, and `apple-development`, which is refused). Then
  `codesign --verify --strict`, `codesign -dv --verbose=4 --entitlements -`
  (`runtime`, never `adhoc`; a `Timestamp`), and run them; a second build signs
  nothing again, and another certificate copied to the same path signs again;
  `.zig-cache` holds none of the key. A throwaway identity shows
  `TeamIdentifier=not set`: only a certificate Apple issued gives one.
- **`Pkg`:** `DeveloperId`'s scratch consumer, with a second throwaway identity
  (`--profile developer-id-installer --algorithm rsa`: an ECDSA one's signature
  may never settle on a length). Then `pkgutil --check-signature` (`signed by
  untrusted certificate`, for a throwaway one), `pkgutil --payload-files`, and
  `pkgutil --expand-full` to read `PackageInfo`, the scripts and the program's
  signature. Installing it runs its scripts as root, so that is the owner's to
  try: a new shell finds the program, a second install replaces the first, and
  `uninstall.sh` leaves nothing.
- **`Docs.addSite`:** a scratch consumer with a `src/module.zig`, a module in a
  directory and a README: `zig build site` writes an `index.html` that leads to
  `documentation/<name>/`; an edited comment shows after a second build;
  `.public_only` and `.exclude` drop their pages (from a fresh `zig-out/site`);
  an `.exclude` that is not there fails, naming it;
  a `.name` with a hyphen fails with its message; and a `site-serve` step
  answers for a page's directory.
- **Android:** no SDK is installed, and none should be. Point `ANDROID_HOME`
  at a fake tree holding `ndk/<v>/toolchains/llvm/prebuilt/<host>/sysroot`;
  linking libc needs the real NDK, so check `configure` from the failing
  link command (`--libc`, `-z max-page-size=16384`).
- **Linux:** podman with Debian (`xz-utils curl git`) and Zig 0.17.1's
  aarch64-linux tarball in `/opt`. The `xcrun` tests skip there.
- **Windows:** compile only, through `make cross`.
- **Configure caching:** run `zig build` twice; the second skips `build()`
  (a `std.debug.print` in the scratch `build.zig` shows whether it ran).
- **`Stage` tests** run `zig fetch` with the `zig` that `build.zig` passes as
  `ZIGBUILDX_ZIG` (they skip without it, as `make cross` builds them), into a
  scratch global cache kept at `.zig-cache/zigbuildx-test-global-cache`. Zig
  0.17 spends about 30 s setting up a new global cache, so the first test run
  after `make clean` is that much slower.
- **A distribution build end to end:** a scratch consumer calling
  `cloneMissing`, its siblings as bare repos (git clones them; Zig cannot
  fetch a local path), and a lone clone of it built with `-Ddist` and an
  empty `ZIG_GLOBAL_CACHE_DIR`
  (seeded with `zig fetch ../zigbuildx`, which stands in for the public URL).

## Module layout

```
build.zig              the public surface: re-exports Deps, Git, Xcode, Swift,
                       App, AppBundle, AppFile, AppOpens, Android, AndroidAbi,
                       Platform, Package, PackageOptions, PackageFile, PackageLibrary,
                       PackageInfo, PackageProduct, Install, InstallOptions,
                       InstallType, UserInstall, UserInstallOptions, Ipa, IpaOptions, IpaSigning, IpaOutput,
                       Simulator, SimulatorOptions, DeviceInstall, DeviceInstallOptions,
                       Authenticode, AuthenticodeOptions, DeveloperId, DeveloperIdOptions,
                       DeveloperIdProgram, Pkg, PkgOptions, Docs and DocsSiteOptions;
                       installs the host tool (and, with `-Dsigning-checkouts`, the signing tool;
                       with `-Ddevice-checkouts`, the device tool)
src/module.zig         the barrel the tests compile: each folder as a namespace
src/tool.zig           Tool: the host tool's main and command dispatch
src/signing_tool.zig   the signing tool's main: `ipa`, `authenticode`, `developer-id` and `pkg` with zigcodesign linked in (not in the barrel)
src/device_tool.zig    the device tool's main: `install` with zigcoredevice linked in (not in the barrel)
src/deps/              dependencies, distribution builds and vendoring
  deps.zig             Deps: the entry points (clone, sync, update, pin, restore)
  sync.zig             Sync: one run over the manifests, siblings and worktrees
  stage.zig            Stage: a distribution build under cloneMissing, siblings staged into zig-pkg/
  vendor.zig           Vendor: `zig build vendor`, a self-contained source tarball
  source.zig           Source: a `.clone` or an `.archive`
  zip_archive.zig      ZipArchive: `.archive` download and unpack
  zon_edit.zig         ZonEdit: in-place `build.zig.zon` edits
  manifest.zig         Manifest: the parts of a `build.zig.zon` Deps reads
  entry.zig            Entry: one manifest dependency
  pin.zig              Pin: a worktree's SHA, tag or branch
  pin_kind.zig         PinKind: which of the three a pin is
  stamp.zig            Stamp: a worktree's `deps/.zigbuildx/*.rev` record
  mode.zig             Mode: develop or dist
  package_table.zig    PackageTable: comptime reads of the runner's package table, by Deps and LazyImport
  lazy_import.zig      LazyImport: Deps.lazyImport, null for a missing .path dependency
  updated.zig          Updated: what an update moved or skipped
  release_pin.zig      ReleasePin: `git+` URLs and release tags for `zigbuildx-pin`
  tool_artifact.zig    ToolArtifact: finds the host tool for a consumer's build, by `Deps`
src/platform/          target platforms' SDKs and toolchains, the app, and the
                       user's directories
  xcode.zig            Xcode: Apple SDKs, the macOS floor, frameworks, xcframeworks
  swift.zig            Swift: swiftc dylibs
  app.zig              App: a GUI executable's macOS `.app` or Linux desktop entry
  app_bundle.zig       AppBundle: what `App` lays out, and its Linux files' names
                       (AppOpens beside it)
  app_file.zig         AppFile: a file in an `App`'s or `Ipa`'s bundle
  android.zig          Android: the NDK
  android_abi.zig      AndroidAbi: an ABI and its Zig target
  platform.zig         Platform: the generated `package` module, `package.zon`'s
                       fields and the user's directories
src/packaging/         installable packages of what the build makes
  package.zig          Package: `zig build package`, the formats for the target, the /usr layout
  package_info.zig     PackageInfo: `package.zon`, its defaults and checks
  package_product.zig  PackageProduct: one `.products` entry, a name and an InstallType
  package_paths.zig    PackagePaths: `package.zon`'s `.paths` overrides, their tokens and checks
  package_run.zig      PackageRun: the host tool's `package` command
  payload.zig          Payload: the files and their directories, sorted; gzip
  payload_file.zig     PayloadFile: one file or directory a package installs
  deb.zig              Deb: a `.deb`, in process
  rpm.zig              Rpm: an `.rpm`, in process
  dmg.zig              Dmg: a `.dmg` of an `.app`, by `ditto` and `hdiutil`
  ipa.zig              Ipa: `Ipa.add`, an iOS, tvOS or watchOS app and an `.ipa`
                       (IpaOptions, IpaSigning, IpaOutput beside it)
  ipa_platform.zig     IpaPlatform: iphoneos/…/watchsimulator and their names
  simulator.zig        Simulator: `Simulator.addRun`, an app launched by `simctl`
                       (SimulatorOptions beside it)
  device_install.zig   DeviceInstall: `DeviceInstall.add`, an app onto a paired device
                       (DeviceInstallOptions beside it)
  ipa_run.zig          IpaRun: the host tool's `ipa` command, by Apple's tools
                       and the signer it is given
  ipa_signer.zig       IpaSigner: that signer's functions, as `IpaRun` calls them
  ipa_signature.zig    IpaSignature: a bundle and what signs it, handed to the signer
  ipa_upload.zig       IpaUpload: an `.ipa` to App Store Connect, by `altool`
                       (IpaUploadKey beside it)
  entitlements_template.zig EntitlementsTemplate: the `$(…)` variables of an entitlements
                       file (EntitlementsVariable beside it)
  authenticode.zig     Authenticode: `Authenticode.add`, Windows programs signed by an Azure
                       account (AuthenticodeOptions beside it)
  developer_id.zig     DeveloperId: `DeveloperId.add`, macOS programs signed with a Developer ID
                       (DeveloperIdOptions beside it)
  developer_id_program.zig DeveloperIdProgram: one program `DeveloperId` signs or `Pkg` packages
  developer_id_request.zig DeveloperIdRequest: the `developer-id` command line, `pkg`'s too
  developer_id_file.zig DeveloperIdFile: one of its programs, and where the signed copy goes
  pkg.zig              Pkg: `Pkg.add`, a signed macOS `.pkg` of programs (PkgOptions beside it)
  pkg_layout.zig       PkgLayout: where a `.pkg` installs, and its scripts filled in
  pkg_scripts/         those scripts: `preinstall`, `postinstall`, `uninstall.sh`
  pkgbuild.zig         Pkgbuild: an unsigned `.pkg` by Apple's `pkgbuild`, and `pkgutil`'s check
  signing.zig          Signing: runs the signing tool, and makes the module it links from
                       zigcodesign's checkouts
src/signing/           the signing tool's commands, over zigcodesign's module: used
                       by `signing_tool.zig` alone
  ipa_sign.zig         IpaSign: the IpaSigner `IpaRun` signs and uploads with
  authenticode_sign.zig AuthenticodeSign: the `authenticode` command
  developer_id_sign.zig DeveloperIdSign: the `developer-id` command
  pkg_sign.zig         PkgSign: the `pkg` command
  test_mac_place.zig   TestMacPlace: a macOS program and throwaway identities, for the
                       tests of `developer-id` and `pkg`
src/device/            the device tool's command and its `devicectl` runner, over
                       zigcoredevice's module: used by `device_tool.zig` alone
  device_install_run.zig DeviceInstallRun: the `install` command
  timed_runner.zig     TimedRunner: runs `devicectl` for zigcoredevice within a time limit
src/install/           where a product installs for one user
  install.zig          Install: `Install.resolve`, a product's directory for the target
  install_options.zig  InstallOptions: what `Install` and `InstallLookup` look up
  install_lookup.zig   InstallLookup: the product and directory alone, for `Install`
                       and `UserInstall`
  install_type.zig     InstallType: application, binary, login, daemon
  install_layout.zig   InstallLayout: `install_layout.zon` read at comptime, tokens filled
                       (InstallPlaces beside it)
  install_layout.zon   the directories, per type and OS
  install_path.zig     InstallPath: std only, embedded into consumers' programs; fills in
                       `~`, `%LOCALAPPDATA%`, `%USERPROFILE%` where they run
  user_install.zig     UserInstall: `UserInstall.add`, a step installing a product for
                       the user running the build (UserInstallOptions beside it)
  user_install_run.zig UserInstallRun: the host tool's `install-user` command
src/docs/
  docs.zig             Docs: autodoc with private declarations, `addSite` and `addServe`
                       (DocsSiteOptions beside it)
  docs_server.zig      DocsServer: the host tool's `docs-serve`, a loopback static server
  docs_site.zig        DocsSite: the host tool's `docs-site`, which runs Apple's `docc`
  symbol.zig           Symbol: one declaration
  symbol_collector.zig SymbolCollector: parses a source directory; modules, declarations and
                       what names refer to (SymbolFile, SymbolScope beside it)
  symbol_comment.zig   SymbolComment: a doc comment as the Markdown DocC reads
  symbol_fragment.zig  SymbolFragment: one piece of a signature
  symbol_fragment_kind.zig SymbolFragmentKind: what a piece is, by DocC's names
  symbol_fragments.zig SymbolFragments: a signature in pieces DocC colors and links
  symbol_graph.zig     SymbolGraph: the symbol graph JSON and the catalog `docc` reads
  symbol_kind.zig      SymbolKind: what a declaration is, its label and DocC's name for it
  symbol_target.zig    SymbolTarget: what a name leads to
  README.md            the two sites at a glance: entry points, pipeline and tradeoffs
src/core/              generic helpers (see *Generic helpers stay generic*)
  checkouts.zig        Checkouts: packages checked out beside the consumer, whose modules
                       a host tool links
  git.zig              Git: one thin wrapper per git command
  file.zig             File: file-system primitives the others share
  process.zig          Process: runs a program the host tool hands work to
  rpath.zig            RPath: a special rpath added to a module once
  secret_file.zig      SecretFile: a secret another program reads from a file, removed
                       however the process ends
src/testing/
  test_ar_members.zig  TestArMembers: an `ar` archive's members, for `Deb`'s tests
  test_fetched.zig     TestFetched: a package table entry on disk, for `PackageTable`'s
  test_outcome.zig     TestOutcome: what a child process did, for `Vendor`'s end-to-end test
  test_symbol_graph.zig TestSymbolGraph: a symbol graph's JSON, for `SymbolGraph`'s tests
  test_tree.zig        TestTree: git repositories and a consumer, for the tests
  test_unfetched.zig   TestUnfetched: a package table entry not fetched yet, for `PackageTable`'s
  zip_builder.zig      ZipBuilder: in-memory zips for the tests
```

Consumers import this package's `build.zig` by dependency name, so only what
it re-exports is reachable; everything else in `module.zig` is internal.
One struct per file (B.2.a): a type stays beside the primary struct only
when that struct is its sole user (`Release`, `Command`, `Xcframework`,
`PkgOptions`), and anything two structs share gets a file of its own
(`AppBundle`, which `App`, `Package` and `UserInstall` take).

Each folder has a `module.zig` barrel (B.1.a) holding its own types alone, and
every file imports its own folder's as `mod` (B.4.b), so code reads `mod.Sync`
beside `sync.zig`. A file that uses another folder also imports the root
barrel under the package's name (`const zigbuildx = @import("../module.zig");`)
and spells the path down from it (`zigbuildx.core.Git` from `deps/`), never
another folder's barrel, a sibling file, or a folder through `mod`.
`src/module.zig` holds the namespaces (`core`, `deps`, `platform`,
`packaging`, `signing`, `device`, `install`, `docs`, `testing`), so each type is
documented once, in its own folder's barrel, and `refAllDecls` on each but
`signing` and `device`, so its tests run. The
flat public API B.4.b puts in the root is `build.zig`'s re-exports, as a
consumer imports `build.zig`, never `src/module.zig`. `tool.zig`,
`signing_tool.zig` and `device_tool.zig` stay in `src/`: each is a program's root, and Zig refuses
an import above a module root's directory; there `mod` is the root barrel. A
new folder gets a barrel, an entry here, and a namespace and a `refAllDecls`
in `src/module.zig`.

## Architecture conventions

@../styleguide/ZIGSTYLE.md

`../styleguide/ZIGMIGRATE.md` maps deprecated APIs. Departures from and
additions to ZIGSTYLE:

- **No `@src()` entry tracing** (D.3.a): a consumer's build runner is Debug,
  where `log.debug` prints on every build.
- **A scoped logger only in files that log, and `std` only in files that
  use it**: `zlint` flags an unused import.
- **Imports are in `zlint`'s `sort-imports` order**, not B.2.b's: `std`, the
  scoped logger, other modules (`builtin`, `zigcodesign`, `zigcoredevice`), then files by path,
  so `../module.zig` comes before `module.zig`. Barrels sort their re-exports
  the same way; `zlint --fix` does it.
- **An `init` that cannot fail returns `Self`**, not D.2.a's `!Self`: zlint's
  `useless-error-return` refuses the error union.
- **Never disable a zlint rule** to pass `make lint`: fix the code. Which rules
  apply is the owner's call.
- **A returned struct names its type** (`return Self{ … }`, never
  `return .{ … }`), which zlint's `explicit-struct-return` checks, so no
  function returns an anonymous struct: it gets a named one, above the primary
  struct or, for a test helper, below the divider.
- **A test helper reports a mismatch with `log.warn`**, as `no-print` refuses
  `std.debug.print` outside a `test` block.
- **Enums and unions open with `const Self = @This();` too** (C.1.a), used or
  not, and a barrel's `test` block has the `// Unit Tests` divider above it
  (E.4.a).
- **Fixed limits are named constants** (A.1.b): there is no `Config` inside
  another project's `build()`, so read caps (`Manifest.max_bytes`) and
  `curl`'s `ZipArchive.connect_timeout_seconds` are constants on their
  struct, never bare numbers. A value a consumer must choose is a `-D`
  option.
- **Doc comments** (E.1) on every function say what it does, never how: a
  one-line summary (plus at most one line a caller must know, such as "Call
  it first in `build()`"), a blank `///`, then a one-line `` - `name`: ``
  bullet per parameter in signature order and a one-line `- Returns:`,
  both capitalized, with no blank line between them. `- Returns:` is
  omitted only for plain `void` and `noreturn`; an error union states its
  errors there (`- Returns: IO errors.`). Why a line does something
  non-obvious, such as a Zig 0.17 workaround, is a `//` comment on that line.
- **`src/signing/`'s and `src/device/`'s barrels have no `refAllDecls`**
  (E.4.b), nor has `src/module.zig` one for them: `signing_tool.zig`'s and
  `device_tool.zig`'s test blocks do (see *The signing tool*). Its files are otherwise imported as any other's.
- **zigcodesign's types are spelled through its namespaces**
  (`zigcodesign.certificate.SigningCertificates`), against B.4.b's flat
  spelling, since its root re-exports none flat; its zigsecrets likewise, in
  full each time (`zigcodesign.secrets.zigsecrets.store.SecretStore`), never
  through a local `const zigsecrets` (B.4.a), in tests too.
- **Test helpers live on a `Test…` struct** (C.1.a, C.1.d) below the
  `// Unit Tests` divider (`TestVendor.extract`), never as free functions; one
  that two files' tests share has a file of its own (`TestMacPlace`). A type
  that only holds data for a test (`TestArMembers`) goes in `src/testing/`.
  `TestLazyImport` alone nests its structs, against B.2.a: it copies the shape
  of the build runner's generated package table.
- **`// SAFETY:`** above every `undefined` field, saying what populates it.
- **No `deinit` on a struct that owns nothing** (D.2.a): `Sync` and `Stage`
  allocate from their caller's arena (the build's), so a `deinit` would be
  `_ = self;` and a `defer` at every call site.
- **One-line parameter lists**, even past the usual width.
- **Use `Run`'s `…Arg2` forms throughout.** Every path-argument method
  without `2` is deprecated in 0.17 except `addFileArg`, a plain wrapper of
  `addFileArg2`; `addFileArg2` is used too, so there is one form.
- **Never use, deprecated in 0.17:**
  `Compile.out_filename` (`std.zig.binNameAlloc`), `LazyPath.cwd_relative`
  (`b.graph.cwdRelativePath`), `std.fs.path` (`std.Io.Dir.path`),
  `std.Io.Dir.path.resolve` (`resolveAlloc`; an alias, so nothing warns),
  `std.fmt.allocPrint` (`allocator.print`), `std.mem.indexOf*`
  (`std.mem.find*`), `std.builtin` (`std.lang`). Optimize modes are
  `.debug`, `.safe`, `.fast`, `.small`.
- **Declare what `build()` observes.** Zig 0.17 skips `build()` when nothing
  it tracks changed (`-D` options, build scripts, manifests, `b.dependOn*`
  paths). Declare anything else: `b.dependOnFileMetadata` and friends where
  a path captures it, else `b.graph.poisonCache()`. `Xcode.resolveFor`
  tracks `SDKSettings.json`; `Android.resolve`, `Deps.sync` with
  worktrees, and a distribution build poison. Upstream is not tracked: in
  develop mode `Deps` updates only when `build()` runs for some other
  reason.
- **Work at build time goes in the host tool.** A Zig 0.17 step cannot run
  code of its own, and cache and install paths exist only when steps run.
  `src/tool.zig` is one program, `zigbuildx <command>`; each command is a
  `command(process_init, args)` method on the struct it serves (`args[0]` is
  its name), listed in `Tool.commands`. Name the parameter `process_init`.
  `ToolArtifact.add(b)` finds this zigbuildx among the runner's packages by
  type identity (its `build.zig`'s `Deps` is this `Deps`), so a consumer may
  name the dependency anything.
- **Generic helpers stay generic.** `Checkouts`, `Git`, `File`, `Process`, `RPath`
  and `SecretFile` know nothing
  about manifests, stamps, archives or packages; `Deps`, `ZipArchive`,
  `App` and `Package` own the policy.

### How the extensions work

- **`Deps.cloneMissing`:** clones each absent root `.path` dependency with a
  `.clone`, then exits 1 for a re-run: a dependency cloned mid-`build()`
  resolves, but its own `build()` never runs. It also follows siblings of
  siblings (`../a` naming `../b`, from the sibling's manifest, each path
  once), since Zig opens every `.path` package before a sibling's `build()`
  could clone it. It runs for the root only. `missingSibling` scans the
  runner's package table (a `.path` package's key is its path) for one
  outside `deps/` with no `build_zig`, so the clone path compiles away in
  the steady state. A fetched package is told apart by where it lives
  (`PackageTable.isFetched`: `zig-pkg/<key>` or a cache's `p/<key>`), not by its
  `build_root` equalling its key, which holds only when `zig build` runs in
  the root's own directory. `missingSibling` tests `build_zig` first and
  raises the comptime branch quota per package: comparing a dozen hashed
  packages' paths, as a distribution build makes them, exceeds the default
  1000. A lock, `<root>/.zig-cache/zigbuildx.lock`, is held from
  before the first clone, and again by `applyUpdate` while siblings and
  worktrees are updated or moved, so two builds never move one checkout.
- **`.archive` (`ZipArchive`):** a zip unpacked at a `.path` wherever a
  `.clone` would be cloned. It is downloaded (`curl`; `file://` in process)
  into `<path>.zigbuildx-unpack/`, extracted, stripped of a single top-level
  folder, and renamed into place; the old directory waits in staging until
  the new one is in. It needs no re-run, since no Zig code imports it, so
  `missingSibling` and `missingWorktree` skip the root's archive paths. A stub
  `build.zig` marks it present in the runner's table. `.zigbuildx-archive`
  stamps the URL: a new URL replaces the directory, and a directory without
  the stamp is refused. It cannot be pinned, is never updated, and is not
  hash-checked. An entry name with a `:` is refused before anything is
  written: `std.zip` stops `..` and a leading `/`, but not a Windows drive
  (`C:\…`) or an NTFS stream, which Windows writes wherever they point.
- **One entry point per `build()`:** `cloneMissing` and `sync` each declare
  `-Ddist` and `zigbuildx-pin`, which Zig panics on declaring twice;
  `cloneMissing` also declares `dev` and `vendor`. A second
  call of the same one returns at once (`Deps.ranBefore`); mixing them
  fails with a message (`failMixed`), since `cloneMissing` clones `deps/`
  paths as plain checkouts, which `sync` then refuses for lacking a stamp.
- **`Deps.sync`:** must come first in `build()`. `.sha` or `.tag` gives a
  detached worktree under `deps/`; `.branch` gives the branch
  `<consumer>/<branch>`. A worktree is created from its checkout (`.checkout`,
  default `../<name>`), cloned or fetched as needed; a changed pin moves a
  clean worktree, and one with work of its own stops the build. Anything
  cloned, created or moved exits 1. The steady state compares manifests with
  `deps/.zigbuildx/*.rev` stamps and runs no `git`. Each worktree's manifest
  is read in the same pass; a `../x` from `deps/mid` resolves to the root's
  `deps/x`, and the first declaration of a path wins. An unclaimed worktree
  is removed when clean, else kept and listed; its own worktrees
  (`<orphan>/deps/<x>`) go first, and it stays while any of them does,
  since `git worktree remove` would delete them and its git-ignored `deps/`
  hides their work from its own status. Every claimed worktree's `deps/` is
  scanned too, so one it stops declaring is an orphan. "Commits of its own"
  are counted from the branch's tip as last fetched once that holds the
  stamped commit (`workBase`), so commits pushed from a worktree are not. The return type is `noreturn`
  while a `deps/` package is missing, so a transitive top-level `@import` can
  wait; a worktree dependency must have a `build.zig`.
- **The update (develop mode):** whenever `build()` runs, `Deps`
  fast-forwards siblings and, under `sync`, `.branch` worktrees. Everything
  that rules one out is checked first and locally (not a checkout, at a
  `.tag`, detached, on another branch than its `.branch`, no upstream,
  dirty, or ahead of the tip as last fetched), so a skipped checkout never
  reaches the network. The rest are fetched at once (`Sync.fetchAll`: every
  `git fetch` child is started before any is waited for; a build runner is
  single-threaded, so a `std.Io.Group` would run them one by one). Each
  fetch names the remote whose refs are read next: `origin` for a `.branch`,
  a distribution build, worktrees and `Stage`, the branch's own upstream
  remote for `@{u}`.
  `Git.fetch_args` adds `--prune`, so a branch deleted upstream is gone
  rather than stale (tags fetched by `--tags` are never pruned). `.sha`
  and `.tag` worktrees and archives are never fetched. A skip or a failed
  fetch warns and never fails the build; anything moved exits 1.
- **Sibling refs (`Sibling.ref`):** a `../x` may set `.branch` or `.tag`,
  in the root's manifest or a sibling's; `.sha` there is refused (only a
  worktree is frozen at a SHA; `Sync.failSha`), as it is on every root `.path`
  under `cloneMissing`, `deps/x` included, which makes no worktree: ignoring it
  built another commit than the manifest names. A pin under a sibling's own
  `deps/` is that package's worktree, and is skipped. `pinOf` refuses an empty value or one
  starting with `-`, which git could read as an option (`git checkout
  <branch>` takes it bare). Either is cloned at it (`git clone
  --branch`; a tag leaves HEAD detached). In develop mode a `.branch` is
  fast-forwarded to `origin/<branch>` and a `.tag` is never fetched or
  moved: a sibling off its tag (checked against the local tag) is left, with
  a warning. Two manifests naming different refs for one sibling: the first
  found (root first) wins, with a warning, in either mode.
- **A distribution build (`-Ddist`):** a complement to develop mode for
  reproducible builds from the manifests' refs, with no commit tracking.
  `Deps.modeOf`, called by both `cloneMissing` and `sync`, declares `-Ddist`
  (off unless passed; nothing in the environment turns it on), and poisons
  the configure cache so every configure checks the remotes. `Mode` is
  `develop` or `dist`; the entry point decides what `dist` does:
  `cloneMissing` stages (next bullet), `sync` enforces (the one after).
- **A distribution build under `cloneMissing` (`Stage`, `Deps.stageSiblings`):** the build
  reads nothing outside the consumer, and Zig never fetches a sibling, so
  private repositories need only git's credentials. `Stage` runs before
  anything else, under the lock. Every `.path` that leaves the package
  declaring it is a sibling to stage; the root's own inside paths are left to
  what follows (`cloneSiblings` and `enforceSiblings`, as under `sync`).
  Breadth first (`prepare`, so the root's declaration, then the nearer, wins,
  with a warning): a `.clone` is cloned into
  `.zig-cache/zigbuildx-dist/clones/<base>-<wyhash of URL>` (fetched on a
  later run), its ref resolved (`refs/tags/<t>`, `refs/remotes/origin/<b>`,
  or with no ref the branch `Git.remoteHead` asks the remote for, since a fetch
  never moves the kept clone's `origin/HEAD`), the commit exported (`Git.archive`, extracted with
  `std.tar` in process); an `.archive` is unpacked by `ZipArchive`. Depth
  first (`stage`; `State.visiting` refuses a cycle): each export's manifest
  has its own siblings rewritten (`ZonEdit`), `zig fetch <dir>` hashes it,
  and the export is renamed into `<root>/zig-pkg/<hash>/`. Zig resolves a
  hash from `zig-pkg/` before any cache or URL; that is the only store
  zigbuildx can be sure the build reads, since the configurer is not told
  `--global-cache-dir`, `zig fetch` has no such flag, and its `--pkg-dir`
  does not place a plain fetch. The `.url` written is a label
  (`Stage.labelOf`: `git+<url>#<commit>`, an scp `.clone` as `git+ssh://`,
  which Zig requires, a local path as `git+file://`): never fetched while the
  hash is staged, and never fetchable for a package whose manifest was
  rewritten, so staging runs on every fresh checkout. The root's manifest is
  rewritten last, after `build.zig.zon.orig` (written only when something is
  rewritten, so the re-run never overwrites it), and the run exits 1; the
  re-run finds no sibling and `Stage` does nothing. Refused: a sibling with no
  `.clone` or `.archive`, a `.sha`, both `.branch` and `.tag`, an invalid ref
  (`Pin.isValidValue`), a sibling's pinned `.path` under its own `deps/` (a
  `sync` worktree, which no export holds), the root as a dependency, and a
  cycle. `zig build dev` runs `zigbuildx restore <root>` (`Deps.restore`),
  which renames `.orig` back; with none it says so and succeeds. Going back
  takes a second `zig build`: the run that restores was configured from the
  staged packages. Only `cloneMissing` declares `dev`: `sync` never rewrites
  the manifest.
- **Why staging works this way (Zig 0.17, checked in scratch packages):**
  Zig fetches every eager `.url` dependency before `build()` runs, so
  zigbuildx can only get in front of `.path` siblings; a lazy `.url` staged
  during `build()` is found by Zig's lazy fetch after it returns. A `.path`
  that leaves a hashed package is an error (`dependency path outside
  project`), so each staged sibling's own siblings must be rewritten to
  `.url` + `.hash` before it is hashed, leaves first. `zig fetch --save`
  keeps an existing `.path` entry, hence `ZonEdit`. A folder's hash covers
  only what its `.paths` lists, so the export matters only for `.paths =
  ""`; it is kept so a package is exactly its commit. Zig fetches
  `git+http(s)` only: `git://`, `git+file` and `git+ssh` are refused, which
  is harmless for a label whose hash is staged.
- **`zig build vendor` (`Vendor`, `Stage` with `local`):** a third route
  beside develop and dist: one `.tar.gz` of the root and every package it
  reads, at the commits last built, that builds with Zig 0.17 and fetches
  nothing. Declared by `cloneMissing` only, as `zigbuildx vendor <root> <zig>
  <out-dir> <zigbuildx-name>` into an output directory the step installs at
  `<prefix>/vendor/`. It reads no git remote (only Zig fetches, a `.url`
  dependency its global cache lacks) and touches no working tree, under
  `.zig-cache/zigbuildx-vendor/vendor.lock`: the root's HEAD is exported to
  `.zig-cache/zigbuildx-vendor/<top>/` (`.name` and `.version` must be
  letters, digits and `._+-`, not starting with `.` (`isPlainName`), since
  `<top>` is deleted and recreated; no `.version` gives `0.0.0`), and
  `Stage` runs with `local` (export each `../x` checkout's HEAD, or copy an
  `.archive` unpack; no `.clone` needed), `target` (the export: its manifest
  is rewritten and its `zig-pkg/` filled, while paths still resolve from
  `root`), `backup = false`, and `exportInside` (the root's inside `.path`s:
  a checkout's HEAD, else copied whole when the root's commit lacks it).
  Every check runs before staging and all problems are reported together
  (`Stage.problems`, `failAll`; the root's first, `checkRoot`): a root or
  sibling that is not its own checkout (git would answer for an enclosing
  repository), tracked changes (`Git.hasTrackedChanges`;
  untracked files do not count and no export holds them), a `.branch`
  sibling not on that branch (detached included), a `.tag` sibling not at
  it, and a root with `build.zig.zon.orig`. A HEAD on no remote branch as
  last fetched (`Git.isOnRemote`) warns. Then `zig build --fetch=all` in the
  export (it fetches without running `build()`, lazy dependencies included,
  into the export's `zig-pkg/`), the marker `.zigbuildx-vendor` (ZON: Zig
  version, the root's zigbuildx `.hash`, the commit, each sibling's label;
  a label names `origin`, else the `.clone`, or the `.archive`, with its
  credentials removed, `Stage.withoutCredentials`, since a token in a URL would
  ship; for the same reason an archive's stamp is not exported, and
  `Stage.scrubbed` removes them from the `.clone` and `.archive` URLs of each
  staged manifest, and from the export's own once everything is fetched, its
  `.url`s included; a sibling's `.url` keeps them, as Zig has yet to fetch it
  when the sibling is hashed),
  and the proof: `zig build` in the export with a global cache whose `p/`
  is emptied first and must still be empty after (packages live only in
  `p/`; the rest of the cache is kept at `.zig-cache/zigbuildx-vendor/
  global-cache` to skip Zig's 30 s setup). The tarball is
  `<name>-<version>-<commit12>.tar.gz` with one top-level folder of that
  name, entries sorted, mtime the commit time (`Git.commitTime`), owner 0,
  modes 0o755/0o644 (`std.tar.Writer` over `std.compress.flate` gzip, whose
  header has no time), so the same commits give the same bytes on one kind
  of host (Windows has no executable bit). An entry that is not a file,
  directory or link (a FIFO would block the read) is refused. In a tree
  with the marker (`Vendor.isVendored`), `cloneMissing` declares `-Ddist`
  and the steps `dev`, `zigbuildx-pin` and `vendor` as refusals
  (`declareVendored`) and returns.
- **Why vendoring works this way:** it ships what was built: local HEADs,
  not the manifests' refs (a distribution build builds those), and commits,
  not working trees, so uncommitted tracked work is refused rather than
  shipped or silently dropped. An unpushed HEAD only warns, since the
  tarball needs no remote. A `.branch` sibling must be on that branch;
  detached at its tip is refused, as being on the branch is what `.branch`
  declares. `vendor.lock` is a file apart from `zigbuildx.lock` because
  `Stage.run` takes the root lock itself. The marker records the root's
  zigbuildx `.hash` (which carries the version), since `src/` cannot read
  zigbuildx's own `build.zig.zon`. Tar and gzip run in process, so no host
  needs `tar` or `gzip`. A manifest without `.version` names the tarball
  `0.0.0`. Checked in scratch packages: `--fetch=all` runs no `build()`,
  and a `zig build` the host tool starts honours its own
  `ZIG_GLOBAL_CACHE_DIR`, so the proof's cache is not the developer's.
- **A distribution build under `sync` (`Sync.enforceSiblings`):** `applyUpdate` runs
  `enforceSiblings` in place of `updateSiblings`: every sibling (siblings of
  siblings included) goes to its ref, `.branch` at `origin/<branch>` (on the
  branch), `.tag` detached, no ref the remote's default branch
  (`ls-remote --symref`). Work of its own fails the build, checked before
  the network: dirty, or on a branch that has no upstream or is ahead of
  it; a clean detached sibling is always moved. Switching to an existing
  local `<branch>` is refused first when it is not an ancestor of
  `origin/<branch>` (`Git.isAncestor`), so a failed move leaves the
  sibling where it was. A sibling already at the target commit is left on
  its branch or detached (`moveSibling`): the build reads files, not refs,
  and a switch would cost a re-run. Fetches run at once, a
  branch always, a tag only when the checkout lacks it; a failed fetch or a
  ref not on the remote fails the build. Anything moved exits 1, as a clone
  does. `deps/` `.branch` worktrees are updated as in develop mode, but one
  that cannot be (work of its own, a failed fetch, its branch gone) fails
  the build; archives behave as in develop mode. A
  distinct exit code for "re-run" is impossible: 0.17's `zig build` turns
  any configure failure into a fatal exit 1
  (`lib/compiler/Maker.zig:1515`), and its own re-run loop covers only
  hashed lazy packages, so a distribution build runs
  `zig build -Ddist || zig build -Ddist`.
  Clones land at `../x`, beside the project: `.path` is text, so a `deps/`
  layout would need `deps/x` manifests (the `sync` worktree route), which
  gives up live editing of `../x`.
- **Empty checkouts (`Sync.repair`):** a sibling path that exists with
  neither `build.zig.zon` nor `build.zig` is filled in only when it holds
  nothing but `.git` and has no commits (an interrupted clone): `.branch`
  or the remote's HEAD (`ls-remote --symref`) is fetched and checked out,
  tracking, or a `.tag` is fetched and checked out detached. Anything else
  without a manifest is refused, never touched.
- **`zigbuildx-pin` (`Deps.pin`, `make buildxpin` in `Makefile.in`):**
  declared by `cloneMissing` and `sync`. It reads this zigbuildx's `.url`
  (named by `ToolArtifact.dependencyName`) and runs `zig fetch` in the root,
  keeping the URL's form (`?ref=<ref>#<commit>` with `--save`, `#<ref>` with
  `--save-exact`). A branch pin (`#main`) is refreshed on its branch, never
  swapped for a tag; a branch is a ref that is neither a commit nor a tag
  the listing names, so a tag that is no release (`v5.2.0-rc1`, `nightly`)
  moves to the newest release. Otherwise it takes the newest `vX.Y.Z` from
  `git ls-remote --tags` (an annotated tag's commit from its `^{}` line, so
  no `--refs`) and re-pins when the tag or its commit differs, as after a
  history rewrite. A pin newer than every release, a pre-release included
  (`ReleasePin.tagVersion`), is left alone. It refuses while
  `build.zig.zon.orig` exists: a pin written into the manifest a
  distribution build rewrote would be lost to `zig build dev`.
- **`Xcode`:** `initFor(b, target)` resolves the SDK of the target's own
  platform on a Mac (`darwin.getSdk` maps every Apple OS and the simulator
  ABI) and does nothing for a non-Apple target, so callers need no checks;
  one handle serves one platform. `linkFramework` adds the SDK's
  `System/Library/Frameworks` and `usr/lib`, which a non-native target never
  searches; `usr/lib` holds what framework stubs name by install name
  (CoreFoundation's `libobjc.A`). `configure(lib)` adds the libc file and
  trapping sanitizers for Apple's other platforms. `addXcframework` groups
  libraries by platform (`ios` vs `ios-simulator`), joins a platform's
  architectures with `lipo`, and runs `xcodebuild -create-xcframework` with
  `-output` inside the step's own directory (`suffix`), since `xcodebuild`
  refuses an existing output; headers are copied through a `WriteFile` first,
  so an edit changes their path and rebuilds. Static libraries work on stock
  0.17.0 for every slice; a dynamic simulator library does not link there.
  Bundling a dynamic framework (`Info.plist`, dSYMs) is out of scope.
  `standardTargetOptions`
  adds `-Dmacos-min` on a macOS host.
- **`Swift.addDylib`:** an `@rpath` install name; sources and bridging header
  as file arguments, so edits rebuild; rpaths for the build cache and
  `@executable_path/../lib` (a special rpath, since a path would be
  normalized); `-target` from the Zig target. Null off macOS.
- **`App`:** `addBundle` assembles `<name>.app/Contents/{MacOS/<name>,
  Info.plist, Resources/<name>.icns, Resources/*, Frameworks/*}` in a
  `WriteFile` for a macOS target, from any host (null otherwise; frameworks
  add the `@executable_path/../Frameworks` rpath). `addInstall` installs it at
  `<prefix>/<name>.app`, where a packager looks for it; a Linux target gets
  `bin/<linux name>`, `share/applications/<linux name>.desktop` and a 256×256
  `share/icons/hicolor` PNG, under `linux_subdir` when set; anything else gets
  the artifact alone. The Linux name (`AppBundle.linuxName`) is `linux_name`,
  else `name` with ASCII letters in lowercase and a hyphen for each space
  (never `product_slug`, which names a config directory programs may share,
  and is often the command-line program's name); it also gives `Exec=`, `Icon=` and `StartupWMClass=`, while
  the desktop entry's `Name=` stays `name`, what people see. Unsigned:
  signing is the packager's. Both version keys are `version` without a
  `-`/`+` suffix; `LSMinimumSystemVersion` is the target
  query's `os_version_min` (`-Dmacos-min`), else 13.0, never the resolved
  version, which is the host's on a native build. Every `Info.plist` holds
  `App.document_types` (any file or folder, a viewer of `Alternate` rank),
  so `plist_extra` must not repeat `CFBundleDocumentTypes`. `plistText`'s
  template holds only the fixed keys and one `{s}` before `</dict>`: an
  optional or added key is built into that tail (icon, document types, then
  `plist_extra`, each indented and ending in a line break), never given a
  `{s}` of its own. A bad name or `linux_name`
  (empty, `.`, `..`, or holding `/ \ " ` $ %` or a line break: `App.isValidName`,
  public for `PackageInfo`, as is `isValidIdentifier`), identifier, version, a line
  break in a desktop value, `mime_types` without `opens`, or a bundle file
  name or `linux_subdir` that leaves its directory (`WriteFile` and installs join `..` as given) is one
  `b.addFail` step that every step it would write through depends on (on
  Linux the desktop entry's and icon's installs too), so the build fails only
  when the app is built, and installs nothing. Zig 0.17.1's
  `WriteFile` and `InstallDir` copies keep the executable bit. `AppBundle` is
  re-exported because a consumer passes one value to both calls, `AppFile`
  for a `frameworks` list built outside the literal, `AppOpens` for an
  `opens` chosen outside it. The frameworks rpath is
  added once, even when the consumer added it too. The desktop entry's `Exec=`
  is the executable, then the field code of `opens` (` %f`, ` %F`, ` %u`,
  ` %U`; none for the default `.nothing`, which by the Desktop Entry spec
  says the app opens no files), the name quoted when the name holds a space or
  another reserved character (the name check refuses what quotes would
  escape); `Comment`'s `\` is escaped. `mime_types` is written as `MimeType=`
  when set, since a file manager offers an app only for the types it lists;
  set without `opens` it is refused, as the app would be offered files it is
  never handed. Off macOS and Linux the executable
  keeps its artifact name, not `name`.
- **`Package` (`Package.add`):** declares `package`, so call it once.
  The target is the app's executable's, else the first program's (every
  program must share it): Linux gets a `.deb` and an `.rpm`, macOS a
  `.dmg` (needs `.app` and a macOS host), anything else a failure. Each is
  a host tool run (`PackageRun`): `zigbuildx package <deb|rpm> <out>
  <package.zon> <arch> --file=<mode>:<dest>=<path>...`, every file a file
  argument, so its contents are a step input, and every mode on the command
  line, so a Windows host (no executable bit) packs the same bytes; `dmg
  <out> <app> <volume>` takes the bundle as a directory argument, which is
  safe because `App.addBundle`'s `WriteFile` directory is named by its
  contents. The layout is `/usr`, as Debian and Fedora policy require
  (`/usr/local` is the admin's, and launchers read only `share/applications`
  under `/usr` and `/usr/local`): programs in `bin` under their artifact
  names, the app's executable as `bin/<linux name>` with
  `share/applications/<linux name>.desktop` (`App.addDesktopEntry`, whose
  step fails on App's problems) and the hicolor icon, libraries in
  `lib/<package>/` with an `$ORIGIN/../lib/<package>` rpath added once
  (`RPath`, which `App` uses for its frameworks rpath too) to the programs
  and the app, and `.files` under `/usr`. `AppBundle.linux_subdir` is for
  installs and is ignored here; on macOS `programs`, `libraries` and `files`
  are ignored, as a `.dmg` holds the app alone. The `.deb` owns every
  directory (dpkg counts them); the `.rpm` owns only directories named after
  the package (`usr/lib/<name>`, `usr/share/doc/<name>`), as rpmbuild
  packages do. `package.zon` (`PackageInfo`) is parsed by `std.zon` (an
  unknown field fails), completed from `build.zig.zon` (`Manifest`), checked,
  and written back compact to a `WriteFile` for the tool, so both read one
  parse (the tool's limit, `max_serialized_bytes`, allows for escaping).
  ZON strings may hold any byte (`\x00`), so every field refuses control
  characters, the description all but line breaks and tabs: a NUL ends an
  `.rpm` header string early. `File.isContainedPath` refuses them in paths
  too. `mdns_service` and `mdns_service_migrate` are only checked
  (`isServiceType`: RFC 6763's `_name._tcp` or `_udp`, the name as RFC 6335
  has it) and handed over by `Package.readInfo`; nothing here advertises.
  `product_name` and `product_bundle_identifier` (Xcode's
  `PRODUCT_NAME` and `PRODUCT_BUNDLE_IDENTIFIER`, empty unless set, checked
  by `App`'s own checks) let `build()` name its `AppBundle` from
  `package.zon`: `Package.readInfo` runs the same `loadInfo` as `add`
  (declaring the file the same way) and answers null on any problem, so a
  consumer falls back and still calls `add`, whose step names it;
  `PackageInfo` is re-exported for that return and the fallback. When set,
  `add` refuses an app whose `name` or `identifier` differs
  (`appMismatch`).
  `build()` tracks it with `dependOnFileContents` when it exists and the
  root's entries (`dependOnDirectoryContents`) when it does not, since
  tracking a missing file fails configuration; the root's entries change
  once more when `zig-out/` first appears. Versions: every `-` becomes `~`,
  which dpkg and rpm sort before the release. The `.deb`:
  `ar` of `debian-binary`, `control.tar.gz` (`control`,
  `md5sums`) and `data.tar.gz`. The `.rpm`: lead, signature header (SHA-1
  and SHA-256 of the header, MD5 of header and payload, sizes) padded to 8,
  the main header (an immutable region; entries sorted by tag, data aligned
  and ascending, `SOURCERPM` set, since rpm treats a header without it as a
  source package; `rpmlib(TildeInVersions)` when the version has `~`), then
  a gzipped `newc` cpio with `./` names. Dates are 0, so the same input
  packs to the same bytes. The `.dmg`: `ditto` the
  bundle and link `/Applications` in `<out>.stage`, `hdiutil create
  -format UDZO`, remove the stage.
- **`Install` (`Install.resolve`):** configure-time only; it declares no
  step and runs no host tool. It reads `package.zon` through
  `Package.loadInfo` (public for it, so the file is declared the same way),
  finds the product in `.products`, and fills `{name}` and `{product}`
  (`PackageInfo.productFolder`: `product_name`, else the package name) into
  `InstallLayout.default`, `install_layout.zon` imported at comptime with
  `InstallLayout` as its result type, in one pass over the template, so a
  name holding a token is written as it is. Its OS columns are `macos`,
  `windows` and `linux`; any other OS gets a `problem`, never a guessed
  directory. Linux's login programs and daemons go in
  `~/.local/share/<product>` (XDG's data directory; a bare
  `~/.local/<product>` would merge with `bin` or `share` when so named). `~`, `%LOCALAPPDATA%` and
  `%USERPROFILE%` are left in: the directory is the target's, but the user is
  the running machine's. `module` is `install_path.zig`, `@embedFile`d into
  a `WriteFile` so a consumer needs no path into zigbuildx's package; that
  file must import only std and log nothing. Its `resolve` takes the OS as a
  parameter, so its tests run on every host, and answers null when the
  environment names no home. `~` is `InstallPath.home`: `HOME`, and on
  Windows `USERPROFILE` only (Windows never sets `HOME`; Git Bash, MSYS2,
  Cygwin or the user may, MSYS2's at `C:\msys64\home\<user>`, so reading it
  would give a program another home when started from a shell than from
  Explorer), an empty value absent, a trailing separator trimmed before the
  join. `resolveFrom` takes
  a home the caller already holds; an empty one leaves `~/x` as the relative
  `x`, as `path.join` with it did, never `/x` at the root. A problem is
  `problem`, never a failing step, since `directory` is a configure-time
  value the consumer feeds its own options. `PackageInfo.problem` refuses, in a
  products name and `product_name` alike (`productNameProblem`, one message),
  what `App.isValidName` refuses, a `:` (an NTFS stream on Windows) and a
  control character (a NUL cuts a path short); and a name listed twice,
  ignoring case as macOS and Windows file systems do. An unknown `.type`
  fails the parse. Each `resolve` call reads `package.zon` again and makes its
  own `install_path` module; hand a program one call's module.
- **`UserInstall` (`UserInstall.add`):** a step for a developer's `make
  install`: `InstallLookup.find` for the executable's target (`Install.resolve`
  without the `install_path` module it would build for nothing), refused
  unless its OS and CPU architecture are the host's, since `~` is the running
  user's and the program must run here. Every check (both or neither of
  `app` and `exe`, an app for the wrong type, a Linux application directory
  not named `bin`) comes before the run is created, so a refusal adds no
  host tool to the graph. Then one host tool run (`UserInstallRun`),
  `zigbuildx install-user <directory template> [--file=<dest>=<path>]…
  [--tree=<dest>=<dir>]… [--touch=<dest>]…`, `has_side_effects` set, as it
  writes outside the cache. The tool fills the template with `InstallPath`
  for the host's OS and the process environment, then per item: `--file`
  `Dir.copyFile` (an atomic file renamed into place, the source's permissions,
  a new timestamp, so a running executable is replaced, never written into;
  on Windows, where that rename fails with `AccessDenied` or `FileBusy` while
  the program runs, the file there is renamed to `<dest>.zigbuildx-old`, which
  Windows allows, the copy retried, and the old file deleted when it can be,
  else by the next install), `--tree` `File.copyTree` into
  `<dest>.zigbuildx-new`, then the one there renamed to `<dest>.zigbuildx-old`,
  the new one renamed in, and the old one deleted (a failed copy or rename
  leaves the installed tree; leftovers of an interrupted run are deleted
  first), `--touch` `setTimestampsNow` when it exists. A failure logs the
  destination and exits 1 (`error.InstallFailed`). Destinations are
  relative to the directory and contained (`File.isContainedPath`), with one
  leading `../` allowed: a Linux `.application` (its directory must be named
  `bin`) puts `../share/applications/<linux name>.desktop`
  (`App.addDesktopEntry`) and `../share/icons/hicolor/256x256/apps/<linux
  name>.png` beside the executable and touches `../share/icons/hicolor`
  (`AppBundle.linuxDesktopPath` and `linuxIconPath`, which `App`'s install
  and `Package` use too);
  macOS passes `App.addBundle`'s directory as `--tree=<name>.app`; any other
  OS, and every other type, the executable as `<product name><exe ext>`.
  Why: Zig's install steps (`updateFile`) give a copy its source's timestamp,
  the cache's, and GTK rescans an icon theme only when the theme directory's
  own timestamp moves, so a plain install's new icon or entry went unseen by
  a running GNOME Shell. Nothing is signed (`App`'s rule), and no
  `update-desktop-database` runs: the shell watches the applications
  directory itself, and `mimeinfo.cache` serves only `MimeType`.
- **`Platform` (`Platform.module`):** configure-time only, no step of its
  own: a `WriteFile` of `package.zig` and `install_path.zig`
  (`Install.path_source`, the one embedding of `InstallPath`), and a module
  rooted at `package.zig` with no target, so it takes its importer's. It
  reads `package.zon` through `Package.loadInfo` (declared the same way) and
  writes `name`, `version`, `product_name`, `product_bundle_identifier`,
  `product_slug` and four paths as constants, each with a function
  (`binPath`, `configPath`, `configFilePath`, `cachePath`) that hands it to
  `InstallPath.resolve` with `builtin.os.tag`, and a `…From(allocator,
  home_dir)` twin over `InstallPath.resolveFrom`, for code that holds the
  home already; `home` and `resolveFrom` wrap theirs (a parameter named
  `home` would shadow `home`, a compile error). Each path is a `switch
  (builtin.os.tag)` over `.macos`, `.windows` and `else`, so one module
  serves every target and `build()` needs none: `bin_path` takes
  `InstallLayout.binary`'s three columns (so it can't drift from `Install`
  and `UserInstall`), the others `PackagePaths.default_config` and
  `default_cache` (`~/.config/{product_slug}`, `~/.cache/{product_slug}`;
  `config_file_path` is `config` plus `/config.zon`). A `.paths` override
  replaces its template, `.bin` the three columns; `PackagePaths.fill`
  writes `{product_slug}` and `{name}` in one pass and spells `/` as `\` for
  `.windows`. `PackagePaths.problem` refuses an override that is not `~` or
  `~/` then parts none empty, `.` or `..`, with no `\`, `:`, control
  character or brace outside the two tokens. `InstallLookup.directoryFor`
  takes `.paths.bin` for `.binary` and Linux's `.application` (macOS's and
  Windows' applications have places of their own), so `Install`,
  `UserInstall` and the module agree; `UserInstall`'s refusal of a Linux
  application directory not named `bin` still holds. Strings are written
  through `std.zig.fmtString`. A
  `package.zon` problem makes `package.zig` a top-level `comptime {
  @compileError(...) }`, so only a compile that imports it fails, the same
  scoping `App` gets from `b.addFail`. `PackageInfo.product_slug` defaults
  in `withDefaults` to `product_bundle_identifier`'s last part, lower-cased
  (an identifier ending in `.` has none), else `name`, and is checked by
  `productNameProblem` (a path segment, as `product_name`) after the
  identifier, so a slug taken from a bad one is reported as the identifier. Why: home-relative paths were re-declared in
  each project as `-Ddata-dir`/`-Dconfig-dir` options and joined with `HOME`
  by hand; constants that keep `~` bake no one's home into the binary, and
  `package.zon` names the directory so programs can share one.
- **`Ipa` (`Ipa.add`):** one host tool run (`IpaRun`): `zigbuildx ipa
  <out> --name= --identifier= --version= --build= --platform=<sdk> --min=
  --exe=<file arg> [--file=<name>=<file arg>]… [--plist-extra=<file arg>]
  [--assets=<dir arg> [--app-icon=]] [--sign [--certificate=
  --key=] [--profile=] [--entitlements=] [--store= [--development]]] [--ipa
  [--upload]]`, writing
  `<out>/<name>.app` and, with `--ipa` (an iOS or tvOS device target signed
  with an identity, `IpaPlatform.packsIpa`), `<out>/<name>.ipa`. A watch's
  signed `.app` is what its device installs, since an `.ipa` holds a watch app
  only inside an iPhone app's; `IpaOutput.installable` is whichever of the two
  a device takes, null while unsigned. The platform (`IpaPlatform.of`) is the
  executable's target, and `MinimumOSVersion` its stated minimum
  (`App.osVersionMin`), required. `--exe=` is `IpaOptions.linked` when set,
  else what `exe` emits: only `swiftc` links SwiftUI, so a watchOS app's `exe`
  is a library, read for its target alone; without `linked`, a library is
  refused, or it would be bundled as the executable. The tool, in order: copies the
  executable and each `--file` into a flat bundle (`ditto`, which keeps
  the executable bit); reads the versions (`xcrun --sdk <sdk>
  --show-sdk-version`/`--show-sdk-build-version`, `xcrun xcodebuild
  -version`, `sw_vers -buildVersion`) and writes `Info.plist`
  (`IpaRun.plistText`): the `CFBundle…` keys, `DTCompiler`,
  `DTPlatform{Build,Name,Version}`, `DTSDK{Build,Name}`, `DTXcode` (major,
  then one digit each for minor and patch: `16.4` → `1640`),
  `DTXcodeBuild`, `BuildMachineOSBuild`, `UIDeviceFamily` (3, 4, or 1 and 2),
  the platform's own (`IpaPlatform.plistKeys`: `UILaunchScreen` and
  `UIRequiredDeviceCapabilities`, or a watch's `WKApplication` and
  `WKWatchOnly`), then `--plist-extra`
  (a repeated key wins, being last); compiles the catalog (`actool
  --compile <app> --platform <sdk> --minimum-deployment-target --app-icon
  --target-device …`) and merges its partial plist (`PlistBuddy -c "Merge
  <partial>"`, which skips keys already present); embeds the profile and
  signs; packs the `.ipa` (`ditto -c -k --norsrc --keepParent` of a
  `Payload/` copy, which writes no `__MACOSX` entry, extended attributes
  or not). Signing: the profile is decoded by `security cms -D`, its
  `application-identifier` checked against `TeamIdentifier` and the bundle
  identifier (`IpaRun.profileCovers`, `TEAM.*` wildcards) and copied to
  `embedded.mobileprovision`; its `Entitlements` (`PlistBuddy -x -c "Print
  :Entitlements"`) are signed in unless `--entitlements` names a file, a
  wildcard `application-identifier` bound to `TEAM.<identifier>` wherever
  it appears as a string (`keychain-access-groups` too;
  `IpaRun.boundEntitlements`); then an `IpaSignature` goes to the signer
  (`IpaSigner`), which signs in place: with the identity, else ad hoc, a
  Simulator's included, reading neither store nor token. Files are loaded by
  `IpaSign.loadFiles`, for `DeveloperId` too: the key from its file alone, the
  certificate (PEM when it holds `-----BEGIN`, else DER) from its, so one PEM
  may be named for both; zigcodesign refuses two keys. Entitlements that are no
  plist dictionary fail first (`expectEntitlements`), before anyone is asked, as
  does a `$(…)` that `EntitlementsTemplate.problem` cannot expand. Its three
  variables are expanded in `IpaSign.run`, once the team is known: the store's
  from `SecretsConfig.keypath`, else `IpaSignature.team`, the profile's as
  `IpaRun` decoded it. The result goes to `expanded.entitlements` in
  `IpaRun`'s scratch folder (`IpaSignature.work`), as zigcodesign takes a file;
  a text with no `$(` is signed from its own file. The expansion is of the
  text, so a comment's variables count too. `DeveloperId`'s entitlements are
  not expanded: a plain program's name no team. A
  time stamp may take `IpaSign.stall_seconds`, retries included. An identity asked
  for is checked once loaded, whichever way it came
  (`IpaSign.expectIdentity`): zigcodesign skips a PEM block it cannot read,
  signs ad hoc with no key, never compares the key with the certificate and
  only warns of an expired one, so each fails here. A `--profile` is checked
  against the certificate and the clock (`expectProfile`) with no team
  passed, since with one zigcodesign refuses an Ad Hoc profile; the
  certificate in it settles the team. With `--store=`
  (`IpaSigning.store`, a `.zsec` path) `IpaSign` reads the identity and
  profile from that store with the token the Mac's keychain keeps for the
  bundle ID (zigcodesign's `SecretsConfig.forApp`, over zigsecrets'
  `SigningToken`), once the owner approves by Touch ID or login password,
  for the one team the token covers; it embeds the profile, and fails with
  no token kept, one revoked or no approval; `--entitlements` is
  required and the only entitlements signed in. zigcodesign's own
  `~/.config/codesign/config.zon` is never read. `IpaRun.signingProblem`
  checks the tool's own arguments as `Ipa.problem` checks the build API's. Checks (`Ipa.problem`) fail the step:
  `App.bundleProblem` (name, identifier, version) and
  `App.bundleFileProblem`, shared with `App.problem`; a file name with `=`
  or whose first part is the executable or one of `Ipa.reserved_names`
  (`Info.plist`, `embedded.mobileprovision`, `_CodeSignature`,
  `Assets.car`; case ignored, as a Mac's file system ignores it); a
  library with no `linked`; a watch's minimum below watchOS 26
  (`Ipa.min_watchos_major`), as an earlier one runs no arm64 app; a device's
  target that is not arm64 (`Ipa.architectureProblem`, apart from `Ipa.problem`
  as it reads the resolved target); `store` for a watch without `development`,
  whose app would go nowhere; an upload for a watch or a Simulator; a
  Simulator with an identity, a profile without one, half an identity,
  `store` with a certificate, key or profile or without entitlements,
  `development` without `store`, an upload without `store` or with
  `development`, an empty signing path (the tool reads one as
  none, so an unset option would be signed ad hoc and packed), an icon without assets, and a build number that is
  not plain numbers.
- **The signing tool (`ToolArtifact.addSigning`):** `zigbuildx-signing`,
  rooted at `src/signing_tool.zig`: the `ipa` command with an `IpaSign` as
  its signer (`IpaSigner`), `authenticode` (`AuthenticodeSign`),
  `developer-id` (`DeveloperIdSign`) and `pkg` (`PkgSign`). zigbuildx's `build.zig` declares it only when its option
  `signing-checkouts` names the folder of the checkouts, which `Ipa.add`
  passes when `signing` is not null and `Authenticode.add`,
  `DeveloperId.add` and `Pkg.add` always, so it is a second instance of the
  zigbuildx dependency beside the plain tool's. Its commands
  are `src/signing/`, the only files that import zigcodesign. A build runner,
  the plain tool and the unit tests compile the root barrel without one: naming
  `signing` there costs nothing, as Zig analyzes only what is used, but a use
  of one of its types, `refAllDecls` included, fails to compile. The plain tool
  has no signer and refuses `--sign`. `Signing` makes the modules (zigcodesign, and
  zigcrypto, zigsecrets, zigstorage, which it imports) from their roots at
  `<package>/../<name>/src/module.zig`, with the options, libc and frameworks
  each one's `build.zig` gives it: when one of those changes, change it here.
  A missing checkout fails the step, naming it (`Checkouts.problem`, by
  `Signing.addRun`). The folder's entries are tracked either way, so a cached
  configure runs again once a checkout is cloned or removed. Why the
  checkouts and not `build.zig.zon`: Zig refuses a fetched package a `.path`
  outside itself (`dependency path outside project`), and its fetcher has no
  credentials for a private repository. So a build signs with whatever is
  checked out, unpinned, and a distribution build (`-Ddist`) or a vendored
  tree does not stage them. The tool is stripped (`.strip`), so every
  project builds the same bytes: the keychain trusts a program by its code
  signature, an ad hoc one's being its contents, so one Always Allow stands
  for every project until zigbuildx, zigcodesign, zigsecrets or Zig changes
  (checked 2026-12-25: two projects, one dialog). Anything that puts a
  project's path or time into it breaks that; compare two projects'
  `codesign -dvvv` `CDHash`. `IpaSign.logFn` keeps only the linked modules'
  errors, since they narrate at `warn`, and `KeypathCheck`'s warnings (a
  store's certificate or profile near its end); a warning worth failing for
  is checked in `IpaSign` instead.
- **The hardened copy (`ToolArtifact.addSigning`, `harden`, `IpaSign.harden`):**
  on a Mac the build runs the signing tool once to sign a copy of itself, ad
  hoc with the hardened runtime, and runs `ipa` from the copy. The keychain
  trusts a program by its signature, and dyld loads any library
  `DYLD_INSERT_LIBRARIES` names into one without that runtime, whose code
  would then pass for the tool and read the token with no prompt (shown
  2026-12-25). The copy's name is what the prompts show, and its bytes are the
  same in every project. Check after a change: a library with a constructor,
  inserted into the copy, must not run.
- **`Authenticode` (`Authenticode.add`):** one run of the hardened signing tool
  for all the programs, so one approval: `authenticode --store= --account=
  --program= (--in=<file arg> --out=<output file>)…`. Unlike `ipa` it has no
  side effects: the programs, the arguments and the tool are all it depends
  on, so an unchanged program keeps its signed copy (its time stamp keeps that
  valid) and nobody is asked. The store is a plain argument, so its contents
  are never hashed into the cache, and a changed client secret signs nothing
  again. The tool, in order: reads every program, once, and checks it
  is an unsigned PE image, before anyone is asked; reads the account (zigcodesign's
  `AzureMaterial.forAccount`: the items under
  `codesign/microsoft/<account>/authenticode/`, by the token the keychain keeps
  for `microsoft/<account>`, once approved, which it always asks for: zigsecrets
  lets no recent unlock stand for Windows programs); signs each through
  `AuthenticodeSigner.initAzure`, time-stamped by DigiCert (Microsoft's server
  answers in a form `std.http` refuses); verifies, then writes the copy. An
  output is written only once its signature checks out, and Zig drops a failed
  step's outputs. `Authenticode.problem` holds the build API's checks;
  `Signing.addRun`, which `Ipa` and `DeveloperId` use too, names a missing
  checkout. The
  account's name is checked again there and in zigcodesign, as it becomes part
  of a URL and of an entry's name.
- **`DeveloperId` (`DeveloperId.add`):** `Authenticode`'s shape, for macOS: one
  run of the hardened tool, `developer-id (--store= --team= |
  --certificate= --key=) (--in= --identifier= [--entitlements=] --out=)…`, with
  no side effects, so an unchanged program keeps its signed copy. The
  identity's paths are plain arguments, never copied into the cache; the
  certificate's file is an input too, so another one at the same path signs
  again (only its hash is kept, and a key in the same PEM is too random to be
  found from it). The key's file and a store are not: a store's identity
  replaced signs nothing again until `.zig-cache` is deleted, since any entry
  saved in the store would ask for approval. An entitlements file is an input,
  so editing it signs again. The tool, in
  order: checks each file is a macOS Mach-O (`KindResolver.inspect`) and its
  entitlements a plist, before anyone is asked; loads the identity (`StoreIdentity.load`, which
  picks `developerid-app` for a Mac's program, or the files); checks it as
  `Ipa` does (`IpaSign.expectIdentity`) and that it is marked for Developer ID
  Application, since another certificate signs just as well and is refused
  only on other Macs (the mark alone, not that Apple issued it: a throwaway
  identity passes, as the checks above need); signs each through zigcodesign's `Sign` with the `runtime`
  flag and Apple's time stamp. The token is the one zigsecrets keeps for
  `apple/<team ID>`, the team's Mac programs (`SigningToken.macTeam`), which
  `SecretsConfig.forApp` takes as it does a bundle ID; it covers that team
  alone, and always asks, as Windows programs do.
- **`Pkg` (`Pkg.add`):** `DeveloperId`'s step (`DeveloperId.addRun` declares
  it), running `pkg` with `--package= --version= --pkg=` and, for files,
  `--installer-certificate= --installer-key=`; each program's `--out=` is its
  name in `bin/`. `PkgSign.parse` takes its own arguments and leaves the rest
  to `DeveloperIdSign.parse`. The tool, in `<out>.stage/`, removed however it
  ends: checks the programs; opens the store once
  (`DeveloperIdSign.approve`), so one approval covers both identities; signs
  the programs into `root/bin/`; writes the scripts (`PkgLayout`) and runs
  `pkgbuild`, unsigned, since its `--sign` reads the keychain alone; loads the
  Installer identity (`StoreIdentity.load` picks it for a `.pkg`), refused
  unless marked Developer ID Installer; signs through zigcodesign's `Sign`; and
  renames the package to `out` only once `pkgutil --check-signature` reads its
  signature (`Pkgbuild.isSigned`, by its text: its exit code also fails a
  certificate this Mac does not trust). `PkgLayout` takes everything from the
  identifier, whose parts are pasted into root's shell scripts, so it allows
  letters, digits and `-` alone. `preinstall` runs an earlier `uninstall.sh`
  only when root owns it, or whoever can write there would have a script run as
  root. The scripts and layout match the separate packager's, so either's
  package replaces the other's.
- **The upload (`IpaOptions.upload`, `--upload`, `IpaUpload`):** after the
  `.ipa` is packed, `altool --validate-app`, then `--upload-app`. The store's
  App Store Connect key (`StoreIdentity.apiKey`) is read as the app is
  signed, under the same approval, which then always prompts
  (`SigningToken`'s `.upload`), and before the signature, so a missing key
  costs none. `altool` takes a key only as a file, so it is a `SecretFile`:
  `0600` in a new `0700` folder under `TMPDIR`, with a lock beside it held for
  as long as it is needed. `deinit` removes it; so does a handler for INT,
  TERM and HUP, by system calls alone, which then lets the signal end the
  process; and what nothing catches (a kill, a crash) is removed by the next
  upload, which takes a folder whose lock is free for abandoned, so one
  another project is using stays. A step passes only when `altool` exits 0 and
  a line says `VERIFY` or `UPLOAD` … `SUCCEEDED with …`: its other form,
  `UPLOAD '<file>' FAILED with …`, and silence fail (Xcode 27.3's wording,
  read from `altool` itself; no real upload has confirmed it). It ignores
  options it does not know. The tests hand `IpaUpload` a script; nothing is
  uploaded by a test. After changing `SecretFile`, interrupt, kill and re-run
  a program that holds one: no unit test ends its own process.
- **Why `Ipa` works this way:** everything that reads the toolchain runs
  in the tool, none at configure time, so a cached configure never holds
  stale versions. The signing paths are plain arguments, never file
  arguments, so key bytes never reach the cache manifest; the run's working
  directory is the package root (`setCwd(b.path("."))`), so they resolve
  from there wherever `zig build` runs (0.17's Run otherwise inherits the
  runner's directory, and rebases file arguments to the child's,
  `Maker/Step/Run.zig`). The run always has side effects: the catalog is a
  directory argument, hashed by path; Xcode's versions are read as it
  runs; the identity's files are outside the build; and the unsigned work
  takes about 0.1 s. `PlistBuddy` splits its commands on spaces, and the
  partial plist lives in the consumer's cache under any path, so the
  `Merge` path has white space, quotes and backslashes escaped
  (`IpaRun.plistBuddyEscaped`). `--file=<name>=<path>` ends the name at the
  first `=`, hence that refusal. A wildcard profile's entitlements name no
  app, and a device refuses an app signed with them. `App.bundleVersion`,
  `bundleProblem`, `bundleFileProblem`, `osVersionMin`, `xmlEscaped` and
  `lineTerminated` serve both bundles, hence public; the tool runner
  (`Process`) is shared with `Dmg`.
- **`Simulator` (`Simulator.addRun`):** one `/bin/sh -c` run of
  `Simulator.script`, not a host tool command, as it only strings `simctl`
  calls together. Its arguments are the platform as `simctl list` heads its
  devices (`IpaPlatform.osName`), the identifier and the bundle, passed as
  `$1` to `$3`, never pasted into the script. In order: `awk` picks a booted
  device under that heading (of several, the first of the last runtime listed
  that has one), else the first of the last runtime listed, which is the
  newest; `simctl bootstatus -b` boots it and waits; `open` brings up
  the app that shows it, `DeviceHub.app` in the selected Xcode's
  `Contents/Applications` when it is there (Xcode 27.3 has no Simulator.app),
  else `open -a Simulator` on that device; a copy already running is terminated and given 2 seconds to leave
  the screen, since tvOS's return to its Home screen can cover an app launched
  at once; then `simctl install` and `launch`. The first that fails ends it. It has side effects, so it runs
  every time. A target that is not a Simulator's fails the step. The unit tests
  run the `awk` program over a list as `simctl` prints one, and the whole script
  with shell functions in place of `xcrun` and `open`.
- **`DeviceInstall` (`DeviceInstall.add`):** one run of the device tool
  (`ToolArtifact.addDevice`): `zigbuildx-device install --platform=<sdk>
  --device=<device> --package=<file or directory arg> [--launch]`, with side
  effects, so it runs every time. The tool, rooted at `src/device_tool.zig`, is
  declared by zigbuildx's `build.zig` only when `device-checkouts` names the folder
  zigcoredevice is in, a second instance of the zigbuildx dependency as the
  signing tool's is, and for the same reason (see *The signing tool*).
  zigcoredevice's library imports only std, so its module root is all
  `DeviceInstall.addToolModule` needs; were it to import another package, add
  that here. It is a tool of its own because installing must not need
  zigcodesign, nor signing zigcoredevice, whose code would change the signing
  tool's bytes and so have the keychain ask again. It holds no secret, so it is
  neither hardened nor stripped. In order: a named device goes to `devicectl`
  as it is, which reports one it does not know; with none, `Device.list` is
  filtered to physical ones in reach (`supportsFiles`) of the app's platform
  (`DeviceInstallRun.runsApp`, each `device_type` by name: a kind zigcoredevice
  comes to list, as it did watches in 1.1.0, is then never taken for an
  iPhone), and only a sole one is taken, since an install on the wrong device is
  not undone by the next build; then `AppService.install`, and with `--launch`
  `AppService.launch` of the bundle ID the install reported, ending a running
  copy. Both wait out a locked device (zigcoredevice's 30 s). `devicectl` sets
  itself no limit, so `TimedRunner`, zigcoredevice's `Runner` here, stops a call
  at 10 minutes, and hands back a failed run whose error output says so, which
  zigcoredevice reports as the reason. `DeviceInstallRun.run` returns its
  failure as a message, for `command` to log, so the tests play recorded answers
  to it through a `FakeRunner`. `ipa` is optional so that a consumer passes
  `IpaOutput.installable` (or `.ipa`) as it is, and a build that makes none
  fails only this step. Neither a distribution build nor a vendored tree stages
  the checkout.
- **`Android`:** the SDK from `ANDROID_HOME`, `ANDROID_SDK_ROOT` or Android
  Studio's default, the NDK from `ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT` or
  the newest under the SDK. `configure` adds a libc file and 16 KB pages;
  Zig 0.17's libc file needs every field, and takes `crtbegin`/`crtend` from
  `cc_dir`, the NDK's per-API directory like `crt_dir`.
- **`Docs.includePrivate`:** the host tool's `docs-patch` copies the autodoc
  site and flips the two `include_private` call sites in `main.js`; each
  pattern must occur once, so a changed front end fails the build.
- **`Docs.addSite`:** the host tool's `docs-site` parses the source
  (`SymbolCollector`), writes a symbol graph, the JSON a compiler hands DocC,
  and a catalog (`SymbolGraph`), then runs `docc convert` (`xcrun --find docc`
  on a Mac, else `PATH`). The step has side effects, since Zig does not track a
  directory argument's files. It reads syntax alone: `@import`s, aliases and
  paths of names are followed, a type a generic function returns is not.
  - **A re-export has no page** when it keeps the name of what it names; its
    comment stands in when the real declaration has none, a private one's never
    with `.public_only`. An alias under another name has a page.
  - **An `.exclude` that names no directory fails** (`readTree` returns it before
    it parses anything), or a misspelled one would publish what it should hide. A
    symlink is never followed, so naming one is no mistake.
  - **Zig parses a union's bare field (`idle`) as a tuple's type**
    (`tuple_like`), so only a struct's are taken for a tuple's.
  - **DocC drops a symbol whose kind it does not know, silently,** so a module
    is a `namespace`, an error set an `enum`, and a type function a `struct`,
    each with its own label. The end-to-end test in `docs_site.zig` counts pages.
  - **Siblings of one name** (two files' `main`) are told apart in a link by
    kind (`net-namespace`), and not linked when that is shared too.
  - **DocC misreads some of Zig's Markdown:** `<name>` is HTML, a line that
    starts with `@` a directive, and double backticks a symbol link, so
    `SymbolComment` escapes them (but not a README's HTML), and turns relative
    links into text.
  - DocC leaves the site's first page empty; `docs-site` writes one that leads
    to the project's.
  `build.zig` builds zigbuildx's own with `addSiteWith`, as `ToolArtifact.add`
  finds only a dependency.
- **`Docs.addServe`:** a `has_side_effects` Run of the host tool's
  `docs-serve <dir> [port]` (`DocsServer`), since autodoc's front end fetches
  `main.wasm` and `sources.tar`, which a `file://` page cannot. It binds
  `127.0.0.1` (port 0 lets the OS pick), prints the URL, then opens it
  (`open`, `xdg-open`, `cmd /c start`; a failure only warns) and serves until
  interrupted: GET and HEAD, one response per connection, `application/wasm`
  for `.wasm`. Each connection is a task of its own (`std.Io.Group`), since a
  browser opens some it never uses, and one that sends nothing would hold up the
  rest. A request whose `Host` is not `127.0.0.1` or `localhost` gets a 421
  (`isLoopbackHost`), or a web page whose name is made to resolve here (DNS
  rebinding) could read the docs, private source included. A directory is
  answered with its `index.html` (`pagePath`), as DocC's pages are. `sitePath`
  never percent-decodes a target and refuses an absolute path, `..`, a backslash
  or a colon, so no request leaves the site.

## Project-state heads-ups

- **`.paths` must list `build.zig` and `build.zig.zon`,** or a fetched copy
  has no `build.zig` and consumers fail with "no module named 'zigbuildx'".
- **A test that logs at error level fails.** Test a failure path through a
  function that returns the error (or a message, as `Android.describeFailure`
  does) and let its caller log.
- **A tracked path must exist.** `dependOnFileMetadata` on a missing file
  fails configuration with `FileSystemFailure`; track a directory that always
  exists (create it in `build()`).
- **No concrete paths at configure time.** `b.cache_root`,
  `b.getInstallPath`, `b.pathFromRoot` and `LazyPath.getPath*` are gone; the
  package root is `b.root`.
- **Run steps hash a directory argument's path, not its contents.** Give such
  a step `has_side_effects`, or add each file with `addFileInput`.
- **A `.path` dependency is a compile error while missing.** zigbuildx itself
  must be a `.url` + `.hash` dependency, and a top-level `@import` of a
  missing dependency's `build.zig` needs `Deps.isPresent`. `b.lazyImport`
  also fails on one: the runner marks a `.path` package available
  whether or not it is on disk, so std reaches its `@compileError`.
  `Deps.lazyImport` (`LazyImport`) checks the same table at comptime, through
  `isMissingPath`, and answers null for a missing `.path` dependency: one
  with neither a `build_zig` nor a fetched `build_root` (a sibling directory
  without a `build.zig` included, as for `missingSibling`: the table cannot
  tell it from a missing one), so a fetched package without a `build.zig`
  keeps std's compile error. On that
  path it repeats std's check that `asking_build_zig` is `b`'s, and it must
  come after `cloneMissing` or `sync`: before them, an `orelse return` skips
  the clone. `lazyImport` and `missingImport` are `inline`, because a
  `?type` result makes an ordinary call comptime, where logging cannot
  run. Its file is
  exempt from zlint's `case-convention` as a whole, so it holds nothing else.
- **Name siblings `../x`, not `deps/x`.** A `.path` resolves as text, and its
  path is its identity: `../x` from any depth is one package, while `deps/x`
  under each declarer is a separate one, even through links to one checkout
  (`expected type 'root.T', found 'root.T'`).
- **Bump `.version` on any change.** Release: push `main`, then `make tag`;
  a consumer on 4.1.0 or later moves to it with `zig build zigbuildx-pin`.
  Before the push, `zig fetch .` here puts the same hash in the global cache
  for local builds. Consumers pin a tag with its commit (`?ref=v4.1.0#<commit>`),
  so a release that rewrites history breaks their URLs.
- **rpm 6 refuses unsigned packages** (`%_pkgverify_level` is `all`):
  `rpm -i` fails with "no signature" unless given `--nosignature`, while
  `dnf install ./x.rpm` warns and installs. Signing stays a packager's.
- **Compatibility:** 9.2.0 adds `Docs.addSite`, `DocsSiteOptions` and the host
  tool's `docs-site` command, and `docs-serve` answers for a directory with its
  `index.html`. Nothing else changes. 9.1.0 builds and signs a watchOS app for a device, and
  `DeviceInstall` installs it; `IpaOutput.installable` is new. A sole watch is
  found unnamed only with a zigcoredevice of 1.1.0 or later, the first to list
  watches. A watchOS device target, once refused, builds. An iOS or tvOS
  device's target that is not arm64 (`arm-ios`), once built, is refused. The
  signing tool changed, so macOS asks once more whether it may read a kept
  token. A watch's app is signed with SHA-256 alone, as Apple's is, only with a
  zigcodesign checkout from 2027-01-01 or later; an earlier one adds SHA-1.
  Nothing else changes. 9.0.0 adds a watchOS Simulator target to `Ipa`,
  `IpaOptions.linked` (the program `swiftc` made of `exe`'s library), and
  `Simulator` and `SimulatorOptions`, and `DeviceInstall` and
  `DeviceInstallOptions`, which need a zigcoredevice checkout of 1.0.0 or later
  (0.4.0 has no `AppService`). A library as `exe` without
  `linked`, once bundled as it was, is refused. Nothing else changes for an iOS
  or tvOS app.
  8.5.0 adds `package.zon`'s `mdns_service` and
  `mdns_service_migrate`, and the host tool's `ipa`, `package` and
  `install-user` commands log as `zigbuildx_ipa_run`, `zigbuildx_package_run`
  and `zigbuildx_user_install_run`, after their files. `cloneMissing` refuses a
  `.sha`, which it ignored, so a consumer that has one names a `.tag` or
  `.branch` instead; a distribution build with no ref follows a default branch
  the remote changed; and `docs-serve` answers only for `127.0.0.1` and
  `localhost`. Nothing else changes. 8.4.0's `Xcode.init` and `Android.init` return the handle,
  not an error union, so a consumer drops the `try` (`Xcode.initFor` keeps
  its own). It expands `$(AppIdentifierPrefix)`,
  `$(TeamIdentifier)` and `$(CFBundleIdentifier)` in `IpaSigning.entitlements`,
  and refuses any other `$(…)` there, which was signed in as it stood; the
  signing tool changed, so macOS asks once more whether it may read a kept
  token. It also adds `Pkg`, `PkgOptions` and the signing tool's `pkg` command.
  Nothing else changes. 8.3.0 names an app's Linux files `name` in lowercase with
  hyphens for spaces where `linux_name` is empty (`bin/hello-world`, where it
  was `bin/Hello World`), so a consumer that sets none gets new names, and one
  whose name then matches its command-line program's must set `linux_name`.
  `AppBundle.linuxName` takes an allocator and returns an owned name. Nothing
  else changes. 8.2.0 adds `DeveloperId`, `DeveloperIdOptions`,
  `DeveloperIdProgram` and the signing tool's `developer-id` command; the tool
  changed, so macOS asks once more whether it may read a kept token. Signing
  needs zigsecrets and zigcodesign checkouts from 2026-12-27 or later (1.9.0's
  zigsecrets has no `SigningToken.macTeam`, 2.1.0's zigcodesign no
  `SignOptions.timestamp_stall_seconds`). `App.isValidIdentifier` now wants
  reverse DNS, as its messages always said: an `App`, `Ipa` or
  `product_bundle_identifier` of one part (`hello`) or with an empty one
  (`com..hello`) is refused. `Ipa` takes one PEM for the certificate and key,
  and fails when Apple's time-stamp server takes over a minute. Nothing else
  changes. 8.1.0 adds `Authenticode`, `AuthenticodeOptions` and the
  signing tool's `authenticode` command, and runs `ipa` from a copy of the
  tool signed with the hardened runtime, so macOS asks once more whether it may
  read a kept token. Signing needs zigcodesign and zigsecrets checkouts from
  2026-12-25 or later. Nothing else changes. 8.0.0 links zigcodesign into the build instead of
  running it: `IpaSigning.zigcodesign` is gone (`.signing = .{}` signs ad
  hoc), and `IpaSigning.store` is the store's path, read with the token
  ZigSecrets keeps for the bundle ID, once approved, where it was a flag for
  the store `zigcodesign configure` set up. `IpaOptions.upload` is new.
  A signing build needs the zigcodesign, zigcrypto, zigsecrets and
  zigstorage checkouts beside the package. An empty signing path, a key that cannot be read or is not
  the certificate's, an expired certificate, and a profile that expired or
  lacks the certificate now fail the build. Nothing changes for a consumer whose `Ipa.add` does not sign,
  or that does not call it. 7.8.0 adds `Platform`, `package.zon`'s
  `product_slug` and `paths` (`PackagePaths`), `Install.path_file_name`/`path_source`,
  `InstallPath.home`/`resolveFrom`, and `IpaSigning.store` and `development`.
  Nothing else changes for a consumer that does not call
  `Platform.module` or set them, except that `package.zon` refuses a bad
  `product_slug`, `product_bundle_identifier` or `paths`. 7.7.0 adds `UserInstall`, `UserInstallOptions`, the
  host tool's `install-user` command and the public
  `AppBundle.linuxDesktopPath`, `AppBundle.linuxIconPath`,
  `App.linux_applications` and `App.linux_icon_theme`, and drops a blank line
  7.6.0 wrote before `Info.plist`'s `</dict>`; nothing else changes for a
  consumer that does not call `UserInstall.add`. 7.6.0 writes `App.document_types` into every
  `Info.plist`, so a consumer's `plist_extra` must drop its own
  `CFBundleDocumentTypes`; `CFBundleIconFile` moves to the dictionary's end,
  which changes no reader. Nothing else changes. 7.5.0 adds `Install`, `InstallOptions`, `InstallType`,
  `PackageProduct`, `package.zon`'s `products`, the public
  `Package.loadInfo`, and the `src/install/` folder. `product_name` now also
  refuses `:` and control characters; nothing else changes for a consumer
  that sets no `products` and does not call `Install.resolve`.
  7.4.0 adds `Ipa`, `IpaOptions`, `IpaSigning`,
  `IpaOutput`, the host tool's `ipa` command and the public
  `App.bundleVersion`, `bundleProblem`, `bundleFileProblem`,
  `osVersionMin`, `xmlEscaped` and `lineTerminated`; nothing changes for a
  consumer that does not call `Ipa.add`. 7.3.0 adds `package.zon`'s `product_name` and
  `product_bundle_identifier`, `Package.readInfo`, `PackageInfo`,
  `AppBundle.linux_name`, and the public `App.isValidName` and
  `App.isValidIdentifier`; nothing changes for a consumer that sets none of
  them. 7.2.0 adds `Package`, `PackageOptions`,
  `PackageFile`, `PackageLibrary` and `App.addDesktopEntry`; `package`
  is declared only by `Package.add`, so nothing changes for a consumer
  that does not call it. 7.1.0 adds `Deps.lazyImport`; nothing else changes.
  7.0.0 needs no consumer change: it moves `src/` into
  folders. 6.6.0 adds `AppBundle.opens`, `AppBundle.mime_types`
  and `AppOpens`, defaulting to the bare `Exec=` and no `MimeType=` of 6.4.0;
  nothing else changes. 6.5.0 adds
  `Docs.addServe`; nothing else changes. 6.4.0
  adds `App`, `AppBundle` and `AppFile`; nothing else
  changes. 6.2.1 requires Zig 0.17.1. 6.0.0 adds `-Ddist`, which nothing in the
  environment turns on. Under `cloneMissing` a distribution build
  stages the siblings into `zig-pkg/` and rewrites `build.zig.zon` (kept as
  `build.zig.zon.orig`), where 5.x cloned them to `../x`; every sibling then
  needs a `.clone` or an `.archive`. `cloneMissing` declares a `dev` step, so
  a consumer's own `dev` step must be renamed. `sync` is otherwise unchanged.
  6.1.0 adds `zig build vendor`: `cloneMissing` declares a `vendor` step, so
  a consumer's own `vendor` step must be renamed; nothing else changes. 5.1.1
  needs no consumer change: it splits `deps.zig`
  one struct per file, so `Sync`'s messages now log as `zigbuildx_sync`
  rather than `zigbuildx_deps`. 5.1.0 needs no consumer change: it adds
  `.tag` on a sibling (refused before). Under `cloneMissing`, a root
  `deps/x` with a `.tag` is now cloned at the tag and warned about when off
  it, as a sibling's is; it used to be cloned on the default branch and
  followed. 5.0.0 removed `-Dupdate`, `Deps.guard`, `Deps.mark`
  and `deps-mark`; the update runs on every configure. 4.1.0 needs no
  consumer change, though an iOS, tvOS, visionOS or watchOS target must call
  `xcode.configure(lib)`. 4.0.0 removed `Pkg` and `Apk`.

### Workarounds

Seven remain, each deletable on its own when its cause goes away; a release
for a later Zig starts by re-checking every one.

- **A floor loses the SDK's frameworks (`Xcode.linkFramework`).** Any
  `os_version_min` makes the target non-native, and Zig then searches neither
  the SDK's frameworks nor its `usr/lib`; `--sysroot` does not help.
- **Artifacts stamped with the host's macOS (`Xcode.standardTargetOptions`).**
  A native build on macOS 27 is stamped 27.0, so older linkers warn. Never
  removed: it is how a deployment target is stated.
- **No C library for Apple's other platforms (`Xcode.configure`).** Zig 0.17.0
  finds an SDK only for macOS and ignores `--sysroot` there; a libc file names
  the SDK (`../zig17` fix 2).
- **No C sanitizer runtime for Apple's other platforms (`Xcode.configure`).**
  The UBSan runtime is Zig code that 0.17.0 cannot compile for them, so
  `sanitize_c = .trap` is set when the build chose no mode (`../zig17`
  fix 1).
- **No Android C library (`Android.configure`).** Zig ships no bionic; a libc
  file points at the NDK sysroot.
- **No TLS in `build()` (`ZipArchive.download`).** The configurer is compiled
  with `http_disable_tls`, so `std.http` cannot fetch `https://`; `curl` does.
- **Autodoc hides private declarations (`Docs.includePrivate`).** The front
  end passes `include_private = false` at two call sites.

Not worked around: a simulator executable fails in Zig's linker
(`SDKSettings.json`'s "Simulator - X.Y", `../zig17` fix 3), and Zig code that
reaches `std.debug.print` does not compile for Apple's other platforms.

## Not yet implemented

- **Staging under `sync`:** a distribution build under `sync` still moves
  the siblings at `../x`; staging its `deps/` worktrees by their pins is the
  next step if wanted.
- **`vendor` under `sync`:** `sync` does not declare it; vendoring its
  `deps/` worktrees means exporting each at its pin, as `exportInside` does
  for a `cloneMissing` checkout.
- **Private lazy `.url` dependencies:** staging one during `build()` works
  (see *Why staging works this way*); eager ones cannot be reached.
- **ADB over TCP install step** (about 1,000–1,300 lines): the ADB protocol
  (push and shell) on `std.Io.net`, plus RSA signing of the auth token with
  `~/.android/adbkey` (`std.crypto.ff`; std can only verify RSA). Open: a
  test device, a missing key, and whether it belongs in its own package.
- **`.msi` for `Package`:** waits for a `wixl`-compatible builder; msitools'
  `wixl` builds one only from WiX source, and no in-process MSI writer
  exists.
- **Rejected for `Package`:** signing of any kind, notarization and `.apk`
  (a packager's, under *Unsigned output, four signed outputs, no releases*);
  `.pkg` (`Pkg`'s); install scripts; a `/usr/local` or `/opt` layout (policy
  forbids the first, and launchers find no desktop entry in either).
- **Rejected for `App`:** signing (ad hoc included) and notarization (a
  packager's, under *Unsigned output, four signed outputs, no releases*); a
  universal `lipo` bundle; `Exec=` arguments other than the `opens` field
  code; a `linux_subdir` for other targets.
- **`Ipa` beyond an iOS, tvOS or watchOS app:** visionOS (`IpaPlatform` has none), a
  watch app inside an iPhone app's `.ipa` (what the App Store and TestFlight
  take; a watch's own `.app` installs from a Mac alone), a watch before Series 9
  or watchOS 26 (`arm64_32`), app extensions, embedded frameworks and dSYMs are
  not built.
- **`DeviceInstall`, still to check:** a scratch consumer installed, launched and
  upgraded a development-signed app on an iPhone 12 Pro Max over USB
  (2026-12-31). Not yet: an Apple TV, an iPad, an Apple Watch, Wi-Fi, and a
  locked device.
- **`DeviceInstall` beyond installing:** removing an app, its console output
  and several devices at once are not built.
- **`Authenticode`, still to check:** it has signed x86_64 programs with a real
  account (2026-12-25: Azure's chain, DigiCert's stamp, both accepted by
  zigcodesign's `authenticode verify`). Not yet: Windows accepting one
  (`Get-AuthenticodeSignature`), an aarch64 program, and a wrong client secret
  against the real service.
- **`Authenticode` beyond programs on a Mac:** `.dll` and `.msi` files (zigcodesign
  signs both), a build server or a Windows or Linux host (the account's token
  is in a Mac's keychain, and someone must approve), and Azure Key Vault are
  not built.
- **`DeveloperId`, still to check:** it has signed programs with throwaway
  identities from files, time-stamped by Apple and accepted by `codesign
  --verify --strict` (2026-12-27), and from a store in its tests. Not yet: a
  real Developer ID, a real store under Touch ID, and notarizing the result.
- **`DeveloperId` beyond programs:** an `.app`, a `.dylib` and notarization are
  not built.
- **`Pkg`, still to check:** its tests build packages with throwaway identities,
  from files and from a store (2026-12-28). Not yet: a real Developer ID
  Installer, installing one, and notarizing it.
- **`Pkg` beyond programs:** other files, an `.app`, a choice of location and a
  distribution package (`productbuild`) are not built.
- **Rejected for `Ipa`:** an identity from a keychain (only the token that
  reads a store's is kept there), and an upload of anything but the app it signed.
- **Rejected for `vendor`:** shipping a working tree's uncommitted changes
  (a tarball is commits, so it can be rebuilt from them), formats other than
  `.tar.gz`, and bundling the Zig toolchain (the marker names its version).
- **Rejected:** a lock file of sibling commits (a distribution build builds
  the declared refs instead); `.sha` on a `../x`; and a `--fork` per sibling, since
  Zig reads `--fork` only from the command line and matches only hashed
  packages. For a distribution build under `cloneMissing`: a loopback git server for Zig
  to fetch the private siblings from (staging needs none, and it would have
  to outlive the configure that started it), and staging private `.url`
  dependencies (Zig fetches an eager one before `build()` runs).
