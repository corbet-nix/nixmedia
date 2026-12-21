# SPDX-License-Identifier: MIT OR Apache-2.0
# Evaluates all three exported backend modules (modules/nixos.nix, home/nixmedia.nix,
# modules/arch.nix) via `lib.evalModules` and checks locked-nixpkgs resolution of every non-null
# attribute in lib/media.nix without building real media packages.
{
  pkgs,
  lib ? pkgs.lib,
}:
let
  repoRoot = ../.;
  nixosModule = lib.path.append repoRoot "modules/nixos.nix";
  homeManagerModule = lib.path.append repoRoot "home/nixmedia.nix";
  archModule = lib.path.append repoRoot "modules/arch.nix";

  cat = import ../lib/media.nix { };

  fullSelection = {
    players = lib.attrNames cat.players;
    plugins = lib.attrNames cat.plugins;
    transcode = lib.attrNames cat.transcode;
    library = lib.attrNames cat.library;
  };

  fakePkgs = {
    vlc = {
      name = "vlc";
    };
    shortwave = {
      name = "shortwave";
    };
    libdvdcss = {
      name = "libdvdcss";
    };
    handbrake = {
      name = "handbrake";
    };
    easytag = {
      name = "easytag";
    };
    gst_all_1 = {
      gst-plugins-base = {
        name = "gst-plugins-base";
      };
      gst-plugins-good = {
        name = "gst-plugins-good";
      };
      gst-plugins-bad = {
        name = "gst-plugins-bad";
      };
      gst-plugins-ugly = {
        name = "gst-plugins-ugly";
      };
      gst-libav = {
        name = "gst-libav";
      };
    };
  };

  stalePkgs = fakePkgs // {
    vlc = throw "renamed to vlc-new";
  };

  expectedFakePackages = [
    fakePkgs.vlc
    fakePkgs.shortwave
    fakePkgs.gst_all_1.gst-plugins-base
    fakePkgs.gst_all_1.gst-plugins-good
    fakePkgs.gst_all_1.gst-plugins-bad
    fakePkgs.gst_all_1.gst-plugins-ugly
    fakePkgs.gst_all_1.gst-libav
    fakePkgs.libdvdcss
    fakePkgs.handbrake
    fakePkgs.easytag
  ];

  hasAll = list: items: lib.all (item: lib.elem item list) items;

  evalNixos =
    pkgsArg: selection:
    (lib.evalModules {
      modules = [
        (
          { lib, ... }:
          {
            options.environment.systemPackages = lib.mkOption {
              type = lib.types.listOf lib.types.anything;
              default = [ ];
            };
            options.warnings = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            config._module.args.pkgs = pkgsArg;
          }
        )
        nixosModule
        { nixmedia = selection; }
      ];
    }).config;

  evalHomeManager =
    pkgsArg: selection:
    (lib.evalModules {
      modules = [
        (
          { lib, ... }:
          {
            options.home.packages = lib.mkOption {
              type = lib.types.listOf lib.types.anything;
              default = [ ];
            };
            options.warnings = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            config._module.args.pkgs = pkgsArg;
          }
        )
        homeManagerModule
        { nixmedia = selection; }
      ];
    }).config;

  evalArch =
    selection:
    (lib.evalModules {
      modules = [
        archModule
        { nixmedia = selection; }
      ];
    }).config;

  nixosEmpty = evalNixos fakePkgs { };
  nixosFull = evalNixos fakePkgs fullSelection;
  nixosStale = evalNixos stalePkgs {
    players = [
      "vlc"
      "shortwave"
    ];
  };

  hmEmpty = evalHomeManager fakePkgs { };
  hmFull = evalHomeManager fakePkgs fullSelection;
  hmStale = evalHomeManager stalePkgs {
    players = [
      "vlc"
      "shortwave"
    ];
  };

  archFull = evalArch fullSelection;

  # Rely on modules/nixos.nix's own tryEval (builtins.seq ...) pass; never force outPath.
  nixosReal = evalNixos pkgs fullSelection;

  results = {
    # ── NixOS backend ─────────────────────────────────────────────────────────────────────
    "nixos: empty selection installs nothing and emits no warnings" =
      nixosEmpty.environment.systemPackages == [ ] && nixosEmpty.warnings == [ ];

    "nixos: full selection installs 10 unique packages from fakePkgs" =
      lib.length nixosFull.environment.systemPackages == 10
      && lib.length (lib.unique nixosFull.environment.systemPackages) == 10
      && hasAll nixosFull.environment.systemPackages expectedFakePackages;

    "nixos: full selection emits one unavailable-on-NixOS warning naming both null entries" =
      lib.length nixosFull.warnings == 1
      && lib.hasInfix "gst-plugin-pipewire" (builtins.head nixosFull.warnings)
      && lib.hasInfix "vlc-plugins-all" (builtins.head nixosFull.warnings);

    "nixos: stale nixpkgs mapping is skipped with a warning naming the entry" =
      nixosStale.environment.systemPackages == [ fakePkgs.shortwave ]
      && lib.length nixosStale.warnings == 1
      && lib.hasInfix "vlc" (builtins.head nixosStale.warnings)
      && lib.hasInfix "stale" (builtins.head nixosStale.warnings);

    # ── Home Manager backend ──────────────────────────────────────────────────────────────
    "home-manager: empty selection installs nothing and emits no warnings" =
      hmEmpty.home.packages == [ ] && hmEmpty.warnings == [ ];

    "home-manager: full selection installs 10 unique packages from fakePkgs" =
      lib.length hmFull.home.packages == 10
      && lib.length (lib.unique hmFull.home.packages) == 10
      && hasAll hmFull.home.packages expectedFakePackages;

    "home-manager: full selection emits one unavailable-on-NixOS warning naming both null entries" =
      lib.length hmFull.warnings == 1
      && lib.hasInfix "gst-plugin-pipewire" (builtins.head hmFull.warnings)
      && lib.hasInfix "vlc-plugins-all" (builtins.head hmFull.warnings);

    "home-manager: stale nixpkgs mapping is skipped with a warning naming the entry" =
      hmStale.home.packages == [ fakePkgs.shortwave ]
      && lib.length hmStale.warnings == 1
      && lib.hasInfix "vlc" (builtins.head hmStale.warnings)
      && lib.hasInfix "stale" (builtins.head hmStale.warnings);

    # ── Arch / system-manager backend ─────────────────────────────────────────────────────
    "arch: full selection exposes 12 pacman names, no AUR, and both unavailable-on-NixOS entries" =
      lib.length archFull.nixmedia.archPackages == 12
      && archFull.nixmedia.aurPackages == [ ]
      &&
        archFull.nixmedia.unavailableOnNixos == [
          "gst-plugin-pipewire"
          "vlc-plugins-all"
        ];

    # ── Locked nixpkgs resolution ─────────────────────────────────────────────────────────
    "locked nixpkgs: all 10 non-null catalogue entries resolve with no stale-mapping warnings" =
      lib.length nixosReal.environment.systemPackages == 10 && lib.length nixosReal.warnings == 1;
  };

  failed = lib.attrNames (lib.filterAttrs (_: passed: !passed) results);
in
if failed == [ ] then
  pkgs.emptyFile
else
  throw ''
    nixmedia: backends-eval check failed. Failing assertions:
    ${lib.concatMapStringsSep "\n" (f: "  - ${f}") failed}
  ''
