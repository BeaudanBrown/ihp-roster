{ inputs, ... }:
{
    perSystem = { config, inputs', lib, pkgs, ... }:
        let
            productionProjectSource = import ./project-source.nix { inherit pkgs; };
            ihpSource = inputs.ihp.outPath;
            productionNixSupport = import ./production-nix-support.nix { inherit lib; ihp = ihpSource; };
            productionServer = optimized: import productionNixSupport {
                ihp = ihpSource;
                haskellDeps = config.ihp.haskellPackages;
                otherDeps = _: config.ihp.packages;
                projectPath = config.ihp.projectPath;
                inherit optimized pkgs;
                ghc = pkgs.ghc;
                rtsFlags = config.ihp.rtsFlags;
                optimizationLevel = if optimized then config.ihp.optimizationLevel else "0";
                relationSupport = config.ihp.relationSupport;
                appName = config.ihp.appName;
                filter = inputs.ihp.inputs.nix-filter.lib;
                ihp-env-var-backwards-compat = inputs'.ihp.packages.ihp-env-var-backwards-compat;
                ihp-static = inputs'.ihp.packages.ihp-static;
                static = config.packages.static;
            };
            # Reviewed compatibility package: deployed timers and recovery commands
            # retain their existing paths while upstream builds scripts independently.
            productionApp = optimized:
                let
                    server = productionServer optimized;
                    scripts = lib.mapAttrs (name: binary: pkgs.runCommand "bepis-script-${name}" {
                        nativeBuildInputs = [ pkgs.makeWrapper ];
                    } ''
                        makeWrapper ${binary}/bin/${name} $out/bin/${name} \
                            --set-default APP_STATIC ${config.packages.static} \
                            --set-default IHP_STATIC ${inputs'.ihp.packages.ihp-static} \
                            --prefix PATH : ${lib.makeBinPath config.ihp.packages}
                    '') server.scriptBinaries;
                in pkgs.symlinkJoin {
                    name = "bepis-production-compat";
                    paths = [ server ] ++ builtins.attrValues scripts;
                    passthru = server.passthru // { scriptBinaries = scripts; };
                };
            optimizedApp = productionApp true;
            unoptimizedApp = productionApp false;
            scriptOutputs = if config.ihp.scripts.optimized then optimizedApp.scriptBinaries else unoptimizedApp.scriptBinaries;
        in
        {
            imports = [ {
                # Upstream closes over its own NixSupport import rather than the
                # overridden server output. Force scripts through the managed seam.
                packages = lib.mapAttrs' (name: binary:
                    lib.nameValuePair "script-${name}" (lib.mkForce binary)
                ) scriptOutputs;
                apps = lib.mapAttrs' (name: binary:
                    lib.nameValuePair "script-${name}" (lib.mkForce {
                        type = "app";
                        program = "${binary}/bin/${name}";
                    })
                ) scriptOutputs;
            } ];
            ihp = {
                appName = "app";
                enable = true;
                withHoogle = true;
                # Use a filtered project source so local dev artifacts do not leak into
                # production packaging or generated app-lib.cabal module discovery.
                projectPath = productionProjectSource;
                # Bepis loads split static assets directly from Web.View.Layout via
                # assetPath. Disable IHP's optional prod.js/prod.css concatenation so
                # production packaging does not generate unused bundle artifacts.
                static.makeBundling = false;
                packages = with pkgs; [
                    poppler-utils
                ];
                haskellPackages = p:
                    let
                        webauthn = pkgs.haskell.lib.doJailbreak (p.callHackageDirect {
                            pkg = "webauthn";
                            ver = "0.11.0.0";
                            sha256 = "sha256-iJygaLPu0NyOHxUKwpd7vMkUnIXNRtAnnCumqKqces8=";
                        } {});
                    in with p; [
                        aeson
                        p.ihp
                        p.ihp-mail
                        base64-bytestring
                        base
                        crypton
                        hourglass
                        hasql
                        hs-opentelemetry-api
                        hs-opentelemetry-exporter-otlp
                        hs-opentelemetry-instrumentation-wai
                        hs-opentelemetry-propagator-w3c
                        hs-opentelemetry-sdk
                        http-client-tls
                        http-conduit
                        ip
                        postgresql-simple
                        process
                        tz
                        validation
                        wai
                        webauthn
                        text
                        xlsx
                        xml-conduit
                        zip-archive
                    ];
                devHaskellPackages = p: with p; [
                    hspec
                    ihp-hspec
                    QuickCheck
                    hlint
                    stylish-haskell
                ];
            };

            packages.bepis-tempo = (import inputs.nixpkgs-tempo {
                system = pkgs.stdenv.hostPlatform.system;
            }).tempo;
            packages.optimized-prod-server = lib.mkForce optimizedApp;
            packages.unoptimized-prod-server = lib.mkForce unoptimizedApp;
            # IHP's default schema derivation takes the complete projectPath as
            # src even though it installs only Schema.sql. Keep schema cache
            # ownership on the authoritative file itself.
            packages.schema = lib.mkForce (pkgs.runCommand "schema" { } ''
                mkdir "$out"
                cp ${../../../Application/Schema.sql} "$out/Schema.sql"
            '');
        };
}
