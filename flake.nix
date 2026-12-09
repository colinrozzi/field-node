{
  description = "field-node: the field node, compiled; one entry actor that starts the node, the peer and the gate (README)";

  # nixpkgs as field's release-0.1 locks it (flake.lock), so binaryen, which the bundler's wasm-merge
  # composes the package with, is the same one field's packages are built with
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      # the bundler: theater-repl's linux release binary (statically linked), the version WISP
      # names, by its published sha256; CI checks the same pin (.github/workflows/ci.yml)
      wisp = pkgs.runCommand "theater-repl-v0.1.88" { } ''
        mkdir -p $out/bin
        cp ${pkgs.fetchurl {
          url = "https://github.com/colinrozzi/wisp/releases/download/v0.1.88/theater-repl-linux-x86_64";
          sha256 = "75ccf2b03651cdf140f00e7f88998fd2ddf19b564e4fd641936c6184644e1612";
        }} $out/bin/theater-repl
        chmod +x $out/bin/theater-repl
      '';
      # field-node.wasm, by bin/build (the store compiled), from src/ and package/ only; with the
      # manifest template it was bundled against, the manifest writer, and its sha256
      field-node = pkgs.runCommand "field-node" { nativeBuildInputs = [ pkgs.binaryen ]; } ''
        export HOME=$TMPDIR
        cp -r ${./bin} bin; cp -r ${./src} src; cp -r ${./package} package; chmod -R u+w .
        mkdir -p $out
        THEATER_REPL=${wisp}/bin/theater-repl bash bin/build $out
        cp package/field-node.toml $out/field-node.toml
        cp bin/field-node-manifest $out/field-node-manifest
        (cd $out && sha256sum field-node.wasm > field-node.wasm.sha256)
      '';
    in
    {
      packages.${system} = {
        inherit field-node wisp;
        default = field-node;
      };
      # the tools the tests run with (tests/lib.sh): the pinned bundler and daemon, binaryen,
      # openssl for the test certificates, python3 for the clients
      devShells.${system}.default = pkgs.mkShell {
        packages = [ wisp pkgs.binaryen pkgs.openssl pkgs.python3 pkgs.curl pkgs.iproute2 ];
      };
    };
}
