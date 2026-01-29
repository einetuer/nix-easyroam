{
  config,
  lib,
  pkgs,
  ...
}:
let
  types = lib.types;
  ini = pkgs.formats.ini { };
in
{
  options.services.easyroam = {
    enable = lib.mkEnableOption "setup easyroam wifi configuration";
    pkcsFile = lib.mkOption {
      type = types.either types.path types.nonEmptyStr;
      description = ''
        Path to the PKCS12 File (downloaded from the easyroam site).

        This will be extracted into the client certificate, root certificate and private key.
      '';
    };
    privateKeyPassPhrase = lib.mkOption {
      type = types.nonEmptyStr;
      default = "memezlmao";
      description = ''
        Passphrase for the private key file. This doesnt actually need to be secure,
        since its useless without the specific private key file.
      '';
    };
    paths = {
      commonName = lib.mkOption {
        type = types.nonEmptyStr;
        description = "path to the common name file";
        default = "/run/easyroam/common-name";
        readOnly = true;
      };
      rootCert = lib.mkOption {
        type = types.nonEmptyStr;
        description = "path to the root certificate pem file";
        default = "/run/easyroam/root-certificate.pem";
        readOnly = true;
      };
      clientCert = lib.mkOption {
        type = types.nonEmptyStr;
        description = "path to the client certificate pem file";
        default = "/run/easyroam/client-certificate.pem";
        readOnly = true;
      };
      privateKey = lib.mkOption {
        type = types.nonEmptyStr;
        description = "path to the private key pem file";
        default = "/run/easyroam/private-key.pem";
        readOnly = true;
      };
    };
    mode = lib.mkOption {
      type = types.nullOr types.nonEmptyStr;
      default = "0400";
      description = "mode (in octal notation) of the certificate files";
    };
    owner = lib.mkOption {
      type = types.nullOr types.nonEmptyStr;
      default = null;
      description = "Owner of the certificate files";
    };
    group = lib.mkOption {
      type = types.nullOr types.nonEmptyStr;
      default = null;
      description = "Group of the certificate files";
    };
    wpa-supplicant = {
      enable = lib.mkEnableOption null // {
        description = ''
          Automatically configure wpa_supplicant.

          If enabled, this option also sets the owner of the certificate files to "wpa_supplicant" 
        '';
      };
      extraConfig = lib.mkOption {
        type = types.lines;
        default = "";
        description = "Extra config to write into the network Block";
        example = ''
          priority=5
        '';
      };
    };
    networkmanager = {
      enable = lib.mkEnableOption null // {
        description = ''
          Automatically configure NetworkManager.
        '';
      };
      extraConfig = lib.mkOption {
        type = ini.type;
        default = { };
        description = ''
          Extra config to write into the network manager config.
          This attrset will be merged with the default, so you can override it here
        '';
      };
    };
  };

  imports = [
    (lib.mkRemovedOptionModule [
      "services"
      "easyroam"
      "network"
      "configure"
    ] "Use services.easyroam.wpa-supplicant.enable or services.easyroam.networkmanager.enable instead")

    (lib.mkRenamedOptionModule
      [
        "services"
        "easyroam"
        "network"
        "extraConfig"
      ]
      [
        "services"
        "easyroam"
        "wpa-supplicant"
        "extraConfig"
      ]
    )
  ];

  config =
    let
      cfg = config.services.easyroam;
      wpaCfg = config.networking.wireless;

      nmCfg = lib.recursiveUpdate cfg.networkmanager.extraConfig {
        connection = {
          id = "eduroam";
          type = "wifi";
        };
        wifi = {
          mode = "infrastructure";
          ssid = "eduroam";
        };
        wifi-security = {
          auth-alg = "open";
          key-mgmt = "wpa-eap";
        };
        "802-1x" = {
          altsubject-matches = "DNS:easyroam.eduroam.de;";
          ca-cert = "${cfg.paths.rootCert}";
          client-cert = "${cfg.paths.clientCert}";
          eap = "tls;";
          identity = "EASYROAM_IDENTITY_PLACEHOLDER";
          private-key = cfg.paths.privateKey;
          private-key-password = cfg.privateKeyPassPhrase;
        };
        ipv4.method = "auto";
        ipv6 = {
          addr-gen-mode = "stable-privacy";
          method = "auto";
        };
      };

      nmNetworkBlock = ini.generate "easyroam-nm-network-block" nmCfg;

      wpaSupplicantServiceNames =
        if wpaCfg.interfaces == [ ] then
          [ "wpa_supplicant" ]
        else
          map (x: "wpa_supplicant-${x}") wpaCfg.interfaces;

      wpaSupplicantServices = (map (x: "${x}.service") wpaSupplicantServiceNames);

      wpaConfigFile =
        if lib.versionAtLeast config.system.nixos.release "26.05" then
          "/run/easyroam/wpa_supplicant.conf"
        else
          "/etc/wpa_supplicant.conf";

      wpaSocketPath =
        if lib.versionAtLeast config.system.nixos.release "26.05" then
          "/run/wpa_supplicant/control/"
        else
          "/run/wpa_supplicant/";

      wpaNetworkBlock = pkgs.writeTextFile {
        name = "easyroam-wpa-network-block";
        text = ''
          #begin easyroam config
          network={
             ssid="eduroam"
             scan_ssid=1
             key_mgmt=WPA-EAP
             proto=WPA2
             eap=TLS
             pairwise=CCMP
             group=CCMP
             altsubject_match="DNS:easyroam.eduroam.de"
             identity="EASYROAM_IDENTITY_PLACEHOLDER"
             ca_cert="${cfg.paths.rootCert}"
             client_cert="${cfg.paths.clientCert}"
             private_key="${cfg.paths.privateKey}"
             private_key_passwd="${cfg.privateKeyPassPhrase}"
             ${cfg.wpa-supplicant.extraConfig}
          }
          #end easyroam config
        '';
      };
    in
    lib.mkIf cfg.enable {
      services.easyroam =
        lib.mkIf (cfg.wpa-supplicant.enable && (lib.versionAtLeast config.system.nixos.release "26.05"))
          {
            owner = "wpa_supplicant";
          };

      networking.wireless = lib.mkMerge [
        (lib.mkIf (cfg.wpa-supplicant.enable && (lib.versionAtLeast config.system.nixos.release "26.05")) {
          userControlled = true;
          extraConfigFiles = [
            "/run/easyroam/wpa_supplicant.conf"
          ];
        })

        (lib.mkIf (cfg.wpa-supplicant.enable && (lib.versionOlder config.system.nixos.release "26.05")) {
          allowAuxiliaryImperativeNetworks = true;
          userControlled.enable = true;
        })
      ];

      systemd.services = lib.mkMerge [
        {
          easyroam-cert-setup = {
            serviceConfig.Type = "oneshot";

            script = ''
              openssl="${lib.getExe' pkgs.libressl "openssl"}"
              sed="${lib.getExe pkgs.gnused}"

              mkdir -p /run/easyroam

              # common name
              echo extracting common name
              $openssl pkcs12 -in "${cfg.pkcsFile}" -passin pass: -nokeys | $openssl x509 -noout -subject | $sed -e 's/.*=//' -e 's/\s*//' > ${cfg.paths.commonName}
                
              # root cert
              echo extracting root cert
              $openssl pkcs12 -in "${cfg.pkcsFile}" -passin pass: -nokeys -cacerts > ${cfg.paths.rootCert}

              # client cert 
              echo extracting client cert
              $openssl pkcs12 -in "${cfg.pkcsFile}" -passin pass: -nokeys | $openssl x509 > ${cfg.paths.clientCert}

              # private key
              echo extracting private key
              $openssl pkcs12 -in "${cfg.pkcsFile}" -passin pass: -nocerts -nodes | $openssl rsa -aes256 -passout pass:${cfg.privateKeyPassPhrase} > ${cfg.paths.privateKey}

              # set permissions
              echo set permissions on certificate files
              ${lib.concatMapStringsSep "\n"
                (str: ''
                  chmod "${cfg.mode}" "${str}"
                  ${lib.optionalString (cfg.owner != null) ''chown "${cfg.owner}" "${str}"''}
                  ${lib.optionalString (cfg.group != null) ''chgrp "${cfg.group}" "${str}"''}
                '')
                (
                  with cfg.paths;
                  [
                    commonName
                    rootCert
                    clientCert
                    privateKey
                  ]
                )
              }

              echo done!
            '';
          };

          easyroam-network-manager-setup = lib.mkIf cfg.networkmanager.enable {
            wantedBy = [ "NetworkManager.service" ];
            requires = [ "easyroam-cert-setup.service" ];

            after = [
              "NetworkManager.service"
              "easyroam-cert-setup.service"
            ];

            serviceConfig.Type = "oneshot";

            script = ''
              sed="${lib.getExe pkgs.gnused}"

              NMPATH=/run/NetworkManager/system-connections
              mkdir -p "$NMPATH"

              echo creating connection file
              $sed -e "s/EASYROAM_IDENTITY_PLACEHOLDER/''$(cat ${cfg.paths.commonName})/g" "${nmNetworkBlock}" > "''${NMPATH}/eduroam.nmconnection"
              chmod 0600 "''${NMPATH}/eduroam.nmconnection"

              echo reloading network manager connections
              ${lib.getExe' pkgs.networkmanager "nmcli"} connection reload

              echo done!
            '';
          };

          easyroam-wpa-supplicant-setup = lib.mkIf cfg.wpa-supplicant.enable {
            wantedBy = wpaSupplicantServices;
            requires = [ "easyroam-cert-setup.service" ];

            after = [
              "easyroam-cert-setup.service"
            ]
            ++ wpaSupplicantServices;

            serviceConfig.Type = "oneshot";

            script = ''
              sed="${lib.getExe pkgs.gnused}"

              echo creating config file
              if [ -e ${wpaConfigFile} ] && grep -q "#begin easyroam config" ${wpaConfigFile}; then
                # TODO: remove this once 25.11 is no longer supported. We dont have to share /etc/wpa_supplicant.conf then
                #
                # dont know why this is necessary, but if we just make it one big pipe, one of the sed's
                # gets a SIGPIPE and just dies.
                NETWORK_BLOCK=$($sed -e "s/EASYROAM_IDENTITY_PLACEHOLDER/''$(cat ${cfg.paths.commonName})/g" "${wpaNetworkBlock}" | \
                  $sed -re '/#begin easyroam config/,/#end easyroam config/{r /dev/stdin' -e 'd;}' ${wpaConfigFile})
                echo "$NETWORK_BLOCK" > ${wpaConfigFile}
              else
                cat ${wpaNetworkBlock} | $sed "s/EASYROAM_IDENTITY_PLACEHOLDER/''$(cat ${cfg.paths.commonName})/g" >> ${wpaConfigFile}
              fi

              ${lib.optionalString (lib.versionAtLeast config.system.nixos.release "26.05") "chown wpa_supplicant ${wpaConfigFile}"}

              echo reloading wpa_supplicant config file

              ${
                if wpaCfg.interfaces == [ ] then
                  ''
                    for NAME in $(find -H /sys/class/net/* -name wireless | cut -d/ -f 5); do
                      IFACES+="$NAME"
                    done
                  ''
                else
                  ''
                    IFACES=(${lib.concatMapStringsSep " " (s: "\"${s}\"") wpaCfg.interfaces})
                  ''
              }

              for IFACE in $IFACES; do 
                echo reloading interface $IFACE

                # wait for the socket to appear
                timeout 5 ${lib.getExe pkgs.bash} -c "until [ -S ${wpaSocketPath}$IFACE ]; do sleep 0.5; done"

                echo socket appeared
                
                ${lib.getExe' pkgs.wpa_supplicant "wpa_cli"} "-i$IFACE" reconfigure
              done

              echo done!
            '';
          };
        }

        (lib.mkIf (lib.versionAtLeast config.system.nixos.release "26.05") (
          lib.genAttrs wpaSupplicantServiceNames (_: {
            serviceConfig.BindReadOnlyPaths = [ "/run/easyroam" ];
          })
        ))
      ];
    };
}
