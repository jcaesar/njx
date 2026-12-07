{
  lib,
  fetchCrate,
  rustPlatform,
  writeShellApplication,
  sqlite,
}:
rustPlatform.buildRustPackage (final: {
  pname = "dirge-agent";
  version = "0.27.1";
  src = fetchCrate {
    inherit (final) pname version;
    hash = "sha256-XDc1xPZGPSBL8rnpYSZvcH7ABDEj9xcIwcTv3Plq6l0=";
  };
  cargoHash = "sha256-6EoJp6tvhmem9HzDeItSCLgKrf5Nhe2uIxq5rNHIeCA=";
  prePatch = ''
    rm -rf .cargo # forces mold
    sed -r 's/^lto = |^codegen-units =/# &/'
  '';
  nativeBuildInputs = [rustPlatform.bindgenHook];
  buildInputs = [sqlite];
  doCheck = false;
  meta.mainProgram = "dirge";
  passthru.env-ollama = writeShellApplication {
    name = "dirge-ollama-qwen";
    text = ''
      if test -z ''${DIRGE_PROVIDER+x}; then
        export DIRGE_PROVIDER=ollama
        if test -z ''${DIRGE_MODEL+x}; then
          export DIRGE_MODEL=qwen3.8
        fi
      fi
      exec ${lib.getExe final.finalPackage} "$@"
    '';
  };
})
