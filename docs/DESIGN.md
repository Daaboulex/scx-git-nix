# Design

Why the packaging is built the way it is. The page to read first is the
[README](../README.md).

## Rust schedulers from git, C examples from nixpkgs

This flake packages the Rust userspace schedulers from `sched-ext/scx` at the
latest commit, rebuilt automatically as upstream advances. Those are the
schedulers that actually move.

The C example schedulers live in a separate, rarely changing repository,
`scx-c-examples`, and are not recommended for end users. They gain nothing from
following git, so they are pulled in from nixpkgs as `scx.cscheds`.

`scx-git-full` joins the two with `buildEnv` in [overlay.nix](../overlay.nix).
It is the git analogue of `pkgs.scx.full`: the full scheduler set is available
with a single git pin and no gaps. Its `passthru.schedulers` is the list of
`scx-git` followed by the list of `scx.cscheds`.

The upstream project is [sched-ext/scx](https://github.com/sched-ext/scx),
licensed GPL-2.0. What is tracked is git commits on its `main` branch.

## The module does one thing

[module.nix](../module.nix) sets `services.scx-loader.schedsPackages` when
`scx-git.enable` is on. The value is `pkgs.scx-git-full`, or `pkgs.scx-git`
when `scx-git.full` is `false`. It is set with `lib.mkForce`.

The module does not enable the loader and does not choose a scheduler. Those
stay with `services.scx-loader.enable` and
`services.scx-loader.config.default_sched`.

The module reads both packages from `pkgs`. That is why the overlay of this
flake has to be applied next to it.

## The scheduler names come from upstream's workspace

nixpkgs' `services.scx-loader` reads `passthru.schedulers` while it evaluates
and refuses a `default_sched` that is not in it. Git main adds and removes
schedulers continuously, so [package.nix](../package.nix) reads the names from
upstream's Cargo workspace at the pinned commit instead of keeping a list: each
workspace member under `scheds/`, named by its `[[bin]]` or its package.

The workspace is fetched with `builtins.fetchTree` by `rev` alone. It lands at
the same store path as the build's `src`, so the source is fetched once. It is
not checked against `hash`: the updater replaces `hash` with a dummy while it
recomputes it, and a tree checked against the dummy fails the evaluation the
updater needs.

## The install check

The install check fails when the build produced fewer than five `scx_*`
binaries. It then compares `$out/bin` with every binary the workspace declares,
less the helpers, and names each one missing or undeclared. An upstream
scheduler added or dropped needs no edit here.

Upstream's build goes on without the tools for the Rust programs: it prints a
warning, leaves those programs empty, and the scheduler refuses to start. The
install check fails when it finds an empty BPF program.

It then starts every installed binary with `--version`, or with `--help` for a
tool that has no `--version`, and fails when one exits non-zero on both. That
shows each binary loads its libraries and parses its command line. It does not
load a BPF program or start a scheduler.

The build sandbox has no `/sys`. Some schedulers read the CPU topology while
they parse their arguments and panic without it, so the check points upstream's
`SCX_SYSFS_PREFIX` at a one-CPU topology it writes itself.

## Helper binaries are removed

The build deletes the binaries named in `helpers` in
[package.nix](../package.nix): helper, selftest and development binaries, and
`scxcli` and `scxtui`. Those two steer upstream's `scx.service` through its
catalog under `/usr/share/scx` and start `/usr/bin/systemd-path`. Here
`services.scx-loader` runs the schedulers, and `scxctl` steers it.

They are removed with `rm`, so a helper that upstream renames or drops fails
the build instead of shipping unnoticed.

## Tests are off

`doCheck` is `false` in [package.nix](../package.nix). Most of upstream's tests
read live CPU topology information, which the build sandbox lacks.

## Rust's own LLVM builds the BPF side

Some schedulers have a BPF side written in C, the others one written in Rust.
nixpkgs' `rustc` is built against a newer LLVM than nixpkgs' default clang, and
[package.nix](../package.nix) takes everything for the BPF side from that LLVM:

- `BPF_CLANG` compiles the C programs. Upstream refuses a clang older than 22
  for the schedulers with arena memory. It is the unwrapped clang, because
  nixpkgs' wrapper adds a hardening flag the BPF target does not take.
- `bpf-linker`, `llvm-objcopy` and `llvm-nm` build the Rust programs. The linker
  reads the compiler's bitcode, so it needs the same LLVM.
- `core` has no prebuilt version for the BPF target, so Cargo builds it from
  source. Upstream looks for that source where rustup puts it, below the sysroot
  `rustc` names. nixpkgs' `rustc` has none there, so the package joins nixpkgs'
  `rustLibSrc` into a sysroot of its own and gives Cargo the crates in
  `rustLibVendorSrc`.
