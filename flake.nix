{
  description = "scx-git — bleeding-edge sched-ext schedulers (git main) packaged for NixOS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    std = {
      url = "github:Daaboulex/nix-packaging-standard/release";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.git-hooks.follows = "git-hooks";
    };
  };

  outputs =
    inputs@{ flake-parts, self, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];

      imports = [
        inputs.std.flakeModules.base
        {
          perSystem.std.option-reference = {
            "NixOS module" = ./module.nix;
          };
        }
      ];

      flake.overlays.default = import ./overlay.nix;
      flake.nixosModules.default = import ./module.nix;

      perSystem =
        { system, ... }:
        let
          inherit (inputs.nixpkgs) lib;
          pkgs = import inputs.nixpkgs {
            inherit system;
            overlays = [ self.overlays.default ];
          };
        in
        {
          packages.scx-git = pkgs.scx-git;
          packages.scx-git-full = pkgs.scx-git-full;
          packages.default = pkgs.scx-git-full;

          checks.module-eval-nixos = inputs.std.lib.nixosModuleCheck {
            inherit (inputs) nixpkgs;
            inherit system;
            overlays = [ self.overlays.default ];
            module = ./module.nix;
            config = {
              scx-git.enable = true;
              services.scx-loader.enable = true;
              services.scx-loader.config.default_sched = "scx_rusty";
            };
          };

          std.vm.schedulers = {
            inherit pkgs;
            nodes.machine = {
              imports = [ self.nixosModules.default ];
              boot.kernelPackages = pkgs.linuxPackages_latest;
              virtualisation.cores = 4;
              scx-git.enable = true;
              services.scx-loader = {
                enable = true;
                config.default_sched = "scx_bpfland";
              };
            };
            testScript =
              let
                # why: both load with BPF_F_ARENA_SCALAR, which Linux removed before 7.4; sched-ext/scx#3955 ends that
                noReleasedKernelLoads = [
                  "scx_mavd"
                  "scx_nitosis"
                ];
                arguments = {
                  scx_layered = "--run-example";
                  scx_mitosis = "--cell-parent-cgroup /cells.slice";
                  scx_nitosis = "--cell-parent-cgroup /cells.slice";
                };
                commands = lib.genAttrs pkgs.scx-git.passthru.schedulers (
                  name: "${lib.getExe' pkgs.scx-git name} ${arguments.${name} or ""}"
                );
              in
              ''
                from datetime import timedelta

                STATE = "/sys/kernel/sched_ext/state"
                COMMANDS = ${builtins.toJSON commands}
                NO_RELEASED_KERNEL_LOADS = ${builtins.toJSON noReleasedKernelLoads}


                def wait_for_state(state):
                    machine.wait_until_succeeds(f"grep -qx {state} {STATE}", timeout=timedelta(minutes=1))


                with subtest("the loader starts the scheduler the module names"):
                    machine.wait_for_unit("scx_loader.service")
                    wait_for_state("enabled")
                    said = machine.succeed("scxctl get")
                    assert "Bpfland" in said, said
                    machine.succeed("systemctl stop scx_loader.service")
                    wait_for_state("disabled")

                machine.succeed("systemd-run --quiet --slice=cells.slice sleep infinity")
                refused = {}
                for name, command in COMMANDS.items():
                    with subtest(name):
                        runs = f"systemctl is-active --quiet {name}"
                        enabled = f"grep -qx enabled {STATE}"
                        machine.succeed(f"systemd-run --quiet --unit={name} {command}")
                        machine.execute(f"while {runs} && ! {enabled}; do sleep 0.2; done", timeout=timedelta(minutes=1))
                        machine.sleep(timedelta(seconds=3))
                        stays, _ = machine.execute(f"{runs} && {enabled}")
                        if stays != 0:
                            refused[name] = machine.succeed(f"journalctl --unit={name} --output=cat --lines=8")
                        machine.execute(f"systemctl stop {name}")
                        wait_for_state("disabled")

                unexpected = [name for name in refused if name not in NO_RELEASED_KERNEL_LOADS]
                assert not unexpected, "\n".join(f"{name}: {refused[name]}" for name in unexpected)
              '';
          };
        };
    };
}
