--HMAC 4c4249b908b1f82c618fed3b6e57048017e29ba7196979e777babe1b91e3401c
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
          sha = "86f5b68826683f07b13a7ddc0ba294f9fd65202eaf61c0fbed98eb339bd29ff2",
          size = 14478,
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
      ver = 2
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
          sha = "0019766295e7f0cec75635bfc8172b981416a4816f02d44f705b1f84d6c9cbe7",
          size = 20757,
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
      ver = 2
    },
    icarus = {
      entry = "/usr/bin/icarus.lua",
      files = {
        {
          dst = "/usr/bin/icarus.lua",
          sha = "13a33dbe95e2f87933f8458e1a9ee92eed15a2de57ff6cc6227b94973ec860f7",
          size = 16003,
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
      ver = 2
    },
    prometheus = {
      entry = "/usr/bin/prometheus.lua",
      files = {
        {
          dst = "/usr/bin/prometheus.lua",
          sha = "858233a7678348023ed636b3bf6cda37c55a5412ad7569ce583642922fc0e046",
          size = 17418,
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
      ver = 2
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
          sha = "18e81b4bc6a57f13cdd0fe528a0cf286c498cf8252b60650f25c077ea1822817",
          size = 25771,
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
      ver = 2
    },
    vulcan = {
      entry = "/usr/bin/vulcan.lua",
      files = {
        {
          dst = "/usr/bin/vulcan.lua",
          sha = "82a9f76850b62ae4c4ad15ebb189c5875821907fbb5f17dfc01db570807e2cef",
          size = 42693,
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
      ver = 2
    }
  },
  release = 2
}
