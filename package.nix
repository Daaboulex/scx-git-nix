{
  lib,
  stdenv,
  rust,
  makeRustPlatform,
  symlinkJoin,
  bpf-linker,
  pkg-config,
  elfutils,
  zlib,
  zstd,
  fetchFromGitHub,
  protobuf,
  libseccomp,
  gnutar,
  installShellFiles,
  kmod,
  makeBinaryWrapper,
  perf,
}:
let
  inherit (rust.packages.stable) rustc rustc-unwrapped cargo;
  inherit (rust.packages.stable.rustPlatform) rustLibSrc rustLibVendorSrc;
  inherit (rustc) llvmPackages;
  sysroot = symlinkJoin {
    name = "rustc-sysroot-with-lib-src";
    paths = [ rustc-unwrapped ];
    postBuild = ''
      mkdir -p $out/lib/rustlib/src/rust
      ln -s ${rustLibSrc} $out/lib/rustlib/src/rust/library
    '';
  };
  rustPlatform = makeRustPlatform {
    inherit cargo;
    rustc = rustc.override { inherit sysroot; };
  };
  helpers = [
    "scx_arena_libarena_selftests"
    "scx_arena_selftests"
    "scxcli"
    "scxtui"
    "vmlinux_docify"
    "xtask"
  ];
in
rustPlatform.buildRustPackage (
  finalAttrs:
  let
    workspaceAtRev = builtins.fetchTree {
      type = "github";
      inherit (finalAttrs.src) owner repo rev;
    };
    manifest = member: lib.importTOML "${workspaceAtRev}/${member}/Cargo.toml";
    binariesOf =
      member:
      let
        crate = manifest member;
      in
      if crate ? bin then
        map (bin: bin.name) crate.bin
      else
        lib.optional (builtins.pathExists "${workspaceAtRev}/${member}/src/main.rs") crate.package.name;
    members = (lib.importTOML "${workspaceAtRev}/Cargo.toml").workspace.members;
  in
  {
    pname = "scx-git";
    # Auto-updated by the standard's updater (versionScheme: unstable-date).
    version = "1.1.5-unstable-2026-12-28";

    src = fetchFromGitHub {
      owner = "sched-ext";
      repo = "scx";
      rev = "84b3dbcd585a146bca94408acdb5cecabf07abb1";
      hash = "sha256-jU8agpNmhiFWk3/hZ8noN8ar9ExpN4sbGLrNqavazfk=";
    };

    # Regenerated on every bump by the updater (build-extract). The Cargo.lock
    # of git main moves, so this is not stable across revisions.
    cargoHash = "sha256-9drXD9AXqZiKhSEHg2R0scVKQS6lgGNQ4nn/jckHyfI=";

    nativeBuildInputs = [
      installShellFiles
      makeBinaryWrapper
      pkg-config
      rustPlatform.bindgenHook
      protobuf
      bpf-linker
      llvmPackages.bintools-unwrapped
    ];

    buildInputs = [
      elfutils
      zlib
      zstd
      libseccomp
    ];

    env = {
      BPF_CLANG = lib.getExe llvmPackages.clang-unwrapped;
      # why: the unwrapped clang does not know where nixpkgs keeps the libc headers
      BPF_EXTRA_CFLAGS_PRE_INCL = "-idirafter ${lib.getInclude stdenv.cc.libc}/include";
      NIX_RUSTFLAGS = lib.concatStringsSep " " [
        "--remap-path-prefix=${sysroot}=/rustc"
        "--remap-path-prefix=${rustLibSrc}=/rustc/lib/rustlib/src/rust/library"
      ];
    };

    postPatch = ''
      for crate in ${rustLibVendorSrc}/*; do
        name=$(basename "$crate")
        [ -e "$cargoDepsCopy/source-registry-0/$name" ] ||
          ln -s "$crate" "$cargoDepsCopy/source-registry-0/$name"
      done
    '';

    # Most tests read live CPU-topology info, which the sandbox lacks.
    doCheck = false;

    postInstall = ''
      rm ${lib.concatMapStringsSep " " (helper: "$out/bin/${helper}") helpers}
      installShellCompletion --cmd scxtop \
        --bash <($out/bin/scxtop generate-completions --shell bash) \
        --fish <($out/bin/scxtop generate-completions --shell fish) \
        --zsh <($out/bin/scxtop generate-completions --shell zsh)
      for sched in scx_flow scx_mlfq; do
        installShellCompletion --cmd "$sched" \
          --bash <("$out/bin/$sched" --completions bash) \
          --fish <("$out/bin/$sched" --completions fish) \
          --zsh <("$out/bin/$sched" --completions zsh)
      done
      wrapProgram $out/bin/scxtop --suffix PATH : ${lib.makeBinPath [ kmod ]}
      wrapProgram $out/bin/scx_characterize --suffix PATH : ${
        lib.makeBinPath [
          gnutar
          perf
        ]
      }
    '';

    __structuredAttrs = true;

    shippedBinaries = lib.subtractLists helpers (lib.concatMap binariesOf members);

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      empty=$(find "$NIX_BUILD_TOP/$sourceRoot" -name '*.bpf.o' -empty)
      if [ -n "$empty" ]; then
        echo "a scheduler without its BPF program refuses to start, and upstream's build only warns about it. Empty: $empty"
        exit 1
      fi
      cd $out/bin
      found=(scx_*)
      if (( ''${#found[@]} < 5 )); then
        echo "Expected several scx_* schedulers; found only: ''${found[*]:-none}"
        exit 1
      fi
      echo "Built ''${#found[@]} schedulers: ''${found[*]}"
      missing=$(comm -23 <(printf '%s\n' "''${shippedBinaries[@]}" | sort) <(printf '%s\n' * | sort))
      undeclared=$(comm -13 <(printf '%s\n' "''${shippedBinaries[@]}" | sort) <(printf '%s\n' * | sort))
      if [ -n "$missing$undeclared" ]; then
        echo "$out/bin differs from the binaries upstream's Cargo workspace declares, less the helpers postInstall removes"
        echo "declared but not installed: ''${missing:-none}"
        echo "installed but not declared: ''${undeclared:-none}"
        exit 1
      fi
      export SCX_SYSFS_PREFIX=$TMPDIR/one-cpu-sysfs
      cpus=$SCX_SYSFS_PREFIX/sys/devices/system/cpu
      mkdir -p $cpus/cpu0/topology
      echo 0 > $cpus/online
      for id in core_id physical_package_id cluster_id; do echo 0 > $cpus/cpu0/topology/$id; done
      for b in *; do
        ./$b --version > /dev/null || ./$b --help > /dev/null || {
          echo "$b exits non-zero on both --version and --help, run in a sandbox with no /sys and the one-CPU topology under $SCX_SYSFS_PREFIX"
          exit 1
        }
      done
      runHook postInstallCheck
    '';

    passthru.schedulers = lib.concatMap binariesOf (lib.filter (lib.hasPrefix "scheds/") members);

    meta = {
      description = "Sched-ext Rust userspace schedulers (git main)";
      longDescription = ''
        Bleeding-edge sched_ext userspace schedulers built from the tip of
        sched-ext/scx main.

        ::: {.note}
        Sched-ext schedulers require a Linux kernel 6.12 or newer with sched_ext
        enabled. Use the latest kernel for best compatibility.
        :::
      '';
      homepage = "https://github.com/sched-ext/scx";
      changelog = "https://github.com/sched-ext/scx/commits/main";
      license = lib.licenses.gpl2Only;
      platforms = lib.platforms.linux;
    };
  }
)
