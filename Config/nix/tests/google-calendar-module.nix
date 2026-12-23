let
  verificationSource = import ./verification-source.nix { root = ../../..; };
  flake = builtins.getFlake (builtins.unsafeDiscardStringContext (toString verificationSource));
  lib = flake.inputs.nixpkgs.lib;
  calendarFile = "/run/secrets/google-calendar-test-env";
  evaluate =
    googleCalendar:
    (lib.nixosSystem {
      system = builtins.currentSystem;
      modules = [
        flake.nixosModules.default
        {
          boot.isContainer = true;
          networking.hostName = "bepis-google-calendar-check";
          services.ihpRoster = {
            enable = true;
            domain = "calendar.example.test";
            baseUrl = "https://calendar.example.test";
            databaseUrl = "postgresql:///google_calendar_check";
            environmentFile = "/run/secrets/app-test-env";
            enableMigrations = false;
            xero.environmentFile = "/run/secrets/xero-test-env";
            inherit googleCalendar;
          };
        }
      ];
    }).config.systemd.services;
  receives = service: builtins.elem calendarFile (lib.toList (service.serviceConfig.EnvironmentFile or [ ]));
  recipients = services: builtins.attrNames (lib.filterAttrs (_: receives) services);
in
assert recipients (evaluate { }) == [ ];
# Only the services that talk to Google may read its credentials.
assert recipients (evaluate { environmentFile = calendarFile; }) == [ "app" "worker" ];
{ recipients = [ "app" "worker" ]; }
