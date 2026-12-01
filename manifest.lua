--HMAC 92bb6693fbc76ccb42815a7b1c8e74908e96f98a6ee212895741d4e3931732fd
{
  packages = {
    asgard = {
      cfgTemplate = {
        file = "/etc/asgard/asgard.cfg",
        text = "# Asgard update server\nurl=https://raw.githubusercontent.com/DestroOmega/GTNH-OC-Progs/main/\npoll_s=1800\nhorn_s=600\n"
      },
      files = {
        {
          dst = "/etc/rc.d/asgard.lua",
          sha = "606136526f43fbb985046f03c2bf44094544824304f5889ded52ea811fbed5d9",
          size = 1965,
          src = "Asgard/asgard_rc.lua"
        },
        {
          dst = "/usr/lib/asgard/server.lua",
          sha = "11952812de8c11f39387b9eed6bb1d8ce821af4f4d1bad4de60648a3637e975e",
          size = 10635,
          src = "Asgard/lib/asgard/server.lua"
        }
      },
      kind = "service",
      needs = {
        "bifrost"
      },
      service = "asgard",
      ver = 1
    },
    bifrost = {
      files = {
        {
          dst = "/usr/bin/bifrost.lua",
          sha = "871902e62ea5f477e0cffd4b38c01b9c2324b679d3cf16f0a5f1131f80c239ba",
          size = 3349,
          src = "Bifrost/bifrost.lua"
        },
        {
          dst = "/usr/lib/bifrost/sha256.lua",
          sha = "4685c9e6b3763a242c78c115c9fc4836cbe41cc54d66f24110ac30062a2b1651",
          size = 6298,
          src = "Bifrost/lib/bifrost/sha256.lua"
        },
        {
          dst = "/usr/lib/bifrost/util.lua",
          sha = "5ac6657c96ebf7933cb2221b172cfffa668a245a3ab1b2d5d30b0f7ac00e92eb",
          size = 4533,
          src = "Bifrost/lib/bifrost/util.lua"
        },
        {
          dst = "/usr/lib/bifrost/proto.lua",
          sha = "a47d526966ab380529adaadbd89f198cdf828fc7639661c7fbbe6aab5181e247",
          size = 5268,
          src = "Bifrost/lib/bifrost/proto.lua"
        },
        {
          dst = "/usr/lib/bifrost/core.lua",
          sha = "6ca6751a8a342d84b7ba67e4dcc2bd63165ba630d15b66f1c77762cc1dd3b5f8",
          size = 13851,
          src = "Bifrost/lib/bifrost/core.lua"
        },
        {
          dst = "/usr/lib/bifrost/hook.lua",
          sha = "ccbb67154048b6486fe08bdd76c519ee2cea5a5a8a971d91187e75b328439e9e",
          size = 15775,
          src = "Bifrost/lib/bifrost/hook.lua"
        },
        {
          dst = "/usr/lib/bifrost/cli.lua",
          sha = "1ecd4c5d16d8ba7fc8fe990cb2f44996bfa46b1442fe0095c8a288570152b3d3",
          size = 7540,
          src = "Bifrost/lib/bifrost/cli.lua"
        }
      },
      kind = "lib",
      ver = 1
    },
    colossus = {
      entry = "/usr/bin/colossus",
      files = {
        {
          dst = "/usr/bin/colossus",
          sha = "8152713b71a7ef32e867e8751f20f9c8901ef61d3ae242128d342c1dbd226853",
          size = 6559,
          src = "Colossus/colossus.lua"
        },
        {
          dst = "/usr/lib/colossus/shared.lua",
          sha = "7fa97a169b8943e6eacef2101d3bc738623da84d0690a85efa3818772a02752f",
          size = 3356,
          src = "Colossus/shared.lua"
        },
        {
          dst = "/usr/lib/colossus/control.lua",
          sha = "74edbf7235fa3553c1bdfbca34d8316dea888941d304764d603e406e5a24a290",
          size = 25927,
          src = "Colossus/control.lua"
        },
        {
          dst = "/usr/lib/colossus/comms.lua",
          sha = "c6cb3c86a9fb3fb6aabfed888f5180b4544e6545e57fa8ddc1abbb7d44df9568",
          size = 17222,
          src = "Colossus/comms.lua"
        },
        {
          dst = "/usr/lib/colossus/stats.lua",
          sha = "d611687af01e6b7f96cd2c2807083485be3c0c9e4c6085aa57ba03c9785574de",
          size = 13577,
          src = "Colossus/stats.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/init.lua",
          sha = "f4389488f6ef503c0529f3e52a81881ca3db20298440ca6f28f917b1c9966585",
          size = 20310,
          src = "Colossus/ui/init.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/nodes.lua",
          sha = "45f068c7b89ae84e4a20d8cd267fe4ff4a64c23ccd99ef15c073bc265c8eca62",
          size = 6651,
          src = "Colossus/ui/nodes.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/status.lua",
          sha = "8c6d9e79d7d4e5902de06c4ac41044d37baae1b0ca672ccfb08ccf69c1e5e23d",
          size = 16846,
          src = "Colossus/ui/status.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/config.lua",
          sha = "f9ee261fbb1d18f0a9a34ca46d3544553ba737ea2afd75b2fe44afda729bb9bf",
          size = 11716,
          src = "Colossus/ui/config.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/stats_tab.lua",
          sha = "4c12e20e8c76226ad38ee099f7ef5418b28d54b1ba7567e05a1b377cae176d32",
          size = 9938,
          src = "Colossus/ui/stats_tab.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/log.lua",
          sha = "06465b6096b06e3193ac4586ac8ba282dbd166ff37bcc6898a45d028afe8d93c",
          size = 8914,
          src = "Colossus/ui/log.lua"
        }
      },
      kind = "program",
      launch = {
        "colossus"
      },
      needs = {
        "bifrost"
      },
      ver = 1
    },
    icarus = {
      entry = "/usr/bin/icarus.lua",
      files = {
        {
          dst = "/usr/bin/icarus.lua",
          sha = "c5b4ec51f63e10c941dccaa8c2a47efea652600f78ec829e822663191e23fa58",
          size = 15960,
          src = "Icarus/lce.lua"
        }
      },
      kind = "program",
      launch = {
        "lce",
        "icarus"
      },
      legacy = {
        "/home/lce.lua",
        "/usr/bin/lce.lua"
      },
      needs = {
        "bifrost"
      },
      nodecfg = {
        file = "/etc/icarus/node.cfg",
        keys = {
          "NODE_ID",
          "HELLO_S",
          "TICK_S"
        }
      },
      ver = 1
    },
    prometheus = {
      entry = "/usr/bin/prometheus.lua",
      files = {
        {
          dst = "/usr/bin/prometheus.lua",
          sha = "4ad4eef09af7960958815a13d2bbfc6b4282f2853c3be47944f0ea3548c73204",
          size = 17375,
          src = "Prometheus/reactor.lua"
        }
      },
      kind = "program",
      launch = {
        "reactor",
        "prometheus"
      },
      legacy = {
        "/home/reactor.lua",
        "/usr/bin/reactor.lua"
      },
      needs = {
        "bifrost"
      },
      nodecfg = {
        file = "/etc/prometheus/node.cfg",
        keys = {
          "NODE_ID",
          "HELLO_S",
          "TICK_S",
          "HEAT_SCRAM_F",
          "HEAT_WARN_F",
          "REACTOR_ADDR"
        }
      },
      ver = 1
    },
    skala = {
      entry = "/usr/bin/skala.lua",
      files = {
        {
          dst = "/usr/bin/skala.lua",
          sha = "c873e40c898e2a5eacb057306a07d98ffa2f8e254ed81f5f761fe81eb099c615",
          size = 6062,
          src = "Skala/skala.lua"
        },
        {
          dst = "/usr/lib/skala/shared.lua",
          sha = "e49288a95dd625384c852f634776617af69e0d250da07eed501ea5b013ba61b9",
          size = 1982,
          src = "Skala/shared.lua"
        },
        {
          dst = "/usr/lib/skala/controller.lua",
          sha = "e156a2b32d9bd80ce91fdc39f4eaf77e616737a959b35cda3a0948a4af071e34",
          size = 43508,
          src = "Skala/controller.lua"
        },
        {
          dst = "/usr/lib/skala/ui.lua",
          sha = "f174dcf99e606695d5fcbe306ccb0d301f12a0d118277e389207007ee264709e",
          size = 25388,
          src = "Skala/ui.lua"
        }
      },
      kind = "program",
      launch = {
        "skala"
      },
      legacy = {
        "/usr/lib/skala/controller.lua"
      },
      needs = {
        "bifrost"
      },
      nodecfg = {
        file = "/etc/skala/node.cfg",
        keys = {
          "NODE_ID",
          "REACTOR",
          "TANK_TYPE",
          "NET_ENABLED",
          "HEAT_WARN_F",
          "HEAT_SCRAM_F",
          "COOL_WARN_L",
          "COOL_SCRAM_L",
          "WATER_WARN_L",
          "WATER_SCRAM_L",
          "BLADE_WARN",
          "BLADE_CRIT"
        }
      },
      ver = 1
    },
    vulcan = {
      entry = "/usr/bin/vulcan.lua",
      files = {
        {
          dst = "/usr/bin/vulcan.lua",
          sha = "7f778c0d6d5ce66c0d6fc3512d96c860f2116c9def4b6ae66de00ef20ba11719",
          size = 42607,
          src = "Vulcan/vulcan.lua"
        }
      },
      kind = "program",
      launch = {
        "vulcan"
      },
      legacy = {
        "/usr/bin/vulcan.lua"
      },
      needs = {
        "bifrost"
      },
      nodecfg = {
        file = "/etc/vulcan/node.cfg",
        keys = {
          "NODE_ID",
          "REACTOR",
          "DEHP_NAME",
          "TANK_TYPE",
          "TANK_WATER",
          "TANK_COOL",
          "NET_ENABLED",
          "HEADLESS",
          "OVERHEAT_SCRAM_L",
          "COOL_WARN_L",
          "COOL_SCRAM_L",
          "WATER_WARN_L",
          "WATER_SCRAM_L"
        }
      },
      ver = 1
    }
  },
  release = 1
}
