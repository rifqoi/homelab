{
  description = "Rifqoi's NixOS configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-unstable";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    microvm.url = "github:microvm-nix/microvm.nix";
    microvm.inputs.nixpkgs.follows = "nixpkgs";
    deploy-rs.url = "github:serokell/deploy-rs";

    talos-pilot.url = "github:Handfish/talos-pilot";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    openwrt-provider = {
      url = "github:reznakt/terraform-provider-openwrt/45b78ddfde6284b4b059ea7d8ac785b2cacf1553";
      flake = false;
    };
  };

  outputs = {
    self,
    nixpkgs,
    disko,
    sops-nix,
    deploy-rs,
    microvm,
    talos-pilot,
    openwrt-provider,
    ...
  }: let
    lib = nixpkgs.lib;
    allSystems = [
      "x86_64-linux" # 64-bit Intel/AMD Linux
      "aarch64-linux" # 64-bit ARM Linux
      "x86_64-darwin" # 64-bit Intel macOS
      "aarch64-darwin" # 64-bit ARM macOS
    ];

    # Helper to provide system-specific attributes
    forAllSystems = f: nixpkgs.lib.genAttrs allSystems f;
  in {
    formatter = forAllSystems (system: let
      pkgs = import nixpkgs {inherit system;};
    in
      pkgs.alejandra);

    packages = forAllSystems (system: let
      pkgs = import nixpkgs {inherit system;};
      openwrtProvider = (pkgs.callPackage (openwrt-provider + "/nix/package.nix") {}).overrideAttrs (old: {
        patches = (old.patches or []) ++ [./hosts/openwrt/terraform/provider-config-names.patch];
        vendorHash = "sha256-Od6jBlV7psRpePEKvbVxIsVq9txXvclE3GCPLU82NJI=";
      });
      openwrtCliConfig = pkgs.writeText "openwrt-tofu.rc" ''
        provider_installation {
          filesystem_mirror {
            path = "${openwrtProvider}/share/terraform/plugins"
            include = ["registry.opentofu.org/reznakt/openwrt"]
          }
          direct {
            exclude = ["registry.opentofu.org/reznakt/openwrt"]
          }
        }
      '';
    in {
      openwrt-provider = openwrtProvider;
      # OpenTofu, not Terraform: it encrypts state client-side before it reaches Garage.
      openwrt = pkgs.writeShellApplication {
        name = "openwrt-tofu";
        runtimeInputs = [pkgs.opentofu];
        text = ''
          export TF_CLI_CONFIG_FILE=${openwrtCliConfig}
          exec tofu -chdir="''${OPENWRT_TF_DIR:-hosts/openwrt/terraform}" "$@"
        '';
      };

      fix-iscsi-target = pkgs.writeShellScriptBin "fix-iscsi-target" ''
        exec bash "./k8s/clusters/production/infrastructure/democratic-csi/fix-iscsi-target.sh" "$@"
      '';
      find-orphaned-pvcs = pkgs.writeShellScriptBin "find-orphaned-pvcs" ''
        exec bash "./k8s/clusters/production/infrastructure/democratic-csi/find-orphaned-pvcs.sh" "$@"
      '';
      restore-orphaned-pvcs = pkgs.writeShellScriptBin "restore-orphaned-pvcs" ''
        exec bash "./k8s/clusters/production/infrastructure/democratic-csi/restore-orphaned-pvcs.sh" "$@"
      '';
    });

    devShells = forAllSystems (system: let
      pkgs = import nixpkgs {
        inherit system;
        overlays = [talos-pilot.overlays.default];
        config.allowUnfree = true;
      };
    in {
      default = pkgs.mkShell {
        packages = [
          pkgs.nixd
          pkgs.alejandra
          pkgs.deploy-rs
          pkgs.omnictl
          pkgs.qemu-utils
          pkgs.talosctl
          pkgs.talos-pilot
          pkgs.kubectl
          pkgs.cilium-cli
          pkgs.hubble
          pkgs.helmfile
          pkgs.kubernetes-helm
          pkgs.fluxcd
          pkgs.sops
          pkgs.age
          pkgs.flux9s
        ];
      };
    });

    apps = forAllSystems (system: let
      pkgs = import nixpkgs {inherit system;};
      buildApps =
        lib.mapAttrs' (hostName: _: {
          name = "build-${hostName}";
          value = {
            type = "app";
            program = toString (pkgs.writeShellScript "build-${hostName}" ''
              ${pkgs.deploy-rs}/bin/deploy .#${hostName} --debug-logs
                    # exec nix run nixpkgs#nixos-rebuild -- switch \
                    #   --flake .#${hostName} \
                    #   --target-host rifqoi@${hostName} \
                    #   --build-host rifqoi@${hostName} \
                    #   --sudo
            '');
          };
        })
        self.nixosConfigurations;
    in
      buildApps
      // {
        fix-iscsi-target = {
          type = "app";
          program = "${self.packages.${system}.fix-iscsi-target}/bin/fix-iscsi-target";
        };
        find-orphaned-pvcs = {
          type = "app";
          program = "${self.packages.${system}.find-orphaned-pvcs}/bin/find-orphaned-pvcs";
        };
        restore-orphaned-pvcs = {
          type = "app";
          program = "${self.packages.${system}.restore-orphaned-pvcs}/bin/restore-orphaned-pvcs";
        };
      });

    nixosConfigurations = {
      vm = lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          disko.nixosModules.disko
          ./hosts/vm/disko.nix
          ./hosts/vm/configuration.nix
        ];
      };

      atlas = lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {inherit sops-nix;};
        modules = [
          disko.nixosModules.disko
          sops-nix.nixosModules.sops
          # microvm.nixosModules.host
          ./hosts/atlas/configuration.nix
          ./hosts/atlas/disko.nix
        ];
      };
    };
    deploy = {
      # If the previous profile should be re-activated if activation fails.
      # This defaults to `true`
      autoRollback = true;

      # See the earlier section about Magic Rollback for more information.
      # This defaults to `true`
      magicRollback = true;

      remoteBuild = true;

      nodes = {
        atlas = {
          hostname = "atlas";
          sshUser = "rifqoi";
          user = "rifqoi";

          profiles.system = {
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.atlas;
          };
        };
      };
    };
  };
}
