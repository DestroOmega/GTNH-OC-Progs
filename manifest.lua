--HMAC 2a120ccdb9b6028c8fe471d11560b806fbc33b8c565362fe42964c6673d00dc5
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
          sha = "6913d5f44667723a977072ea94edfe481fe408ec462f04b92cb3028c86fb5b2b",
          size = 2158,
          src = "Asgard/asgard_rc.lua"
        },
        {
          dst = "/usr/lib/asgard/server.lua",
          sha = "9eac1b737edaf877f1bad58fe8de7b74f3579d0e8f209f83467d7a5d660e44db",
          size = 10897,
          src = "Asgard/lib/asgard/server.lua"
        }
      },
      kind = "service",
      needs = {
        "bifrost"
      },
      service = "asgard",
      ver = 4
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
          sha = "5a5a053205e2583ef20a8c0d4ca83163b73653341471c2a26d2abfc517b879b5",
          size = 14873,
          src = "Bifrost/lib/bifrost/core.lua"
        },
        {
          dst = "/usr/lib/bifrost/hook.lua",
          sha = "8b5343d6000eb65bef5eec0027c867796640b48c7b1355891b02eca179dcef00",
          size = 16567,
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
      ver = 4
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
          sha = "2f2a4430795f4685c27755065bcc0c64db3781d54198bee60f241c46d0978ad2",
          size = 32129,
          src = "Colossus/control.lua"
        },
        {
          dst = "/usr/lib/colossus/comms.lua",
          sha = "8bedddc4fabe7756249b0a6567781bb0bf16c697dffe55a8ade55f9ded34fd58",
          size = 17518,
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
          sha = "5c1bc1404f9080e95104799feefd7559f7215b969e152142afef24a4ed4ec055",
          size = 21094,
          src = "Colossus/ui/init.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/nodes.lua",
          sha = "afe2c28c59e4cb3accddee68dc7228a391bb497e0438498136b5b94c63213e17",
          size = 7364,
          src = "Colossus/ui/nodes.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/status.lua",
          sha = "011834b7027cd25b0fc2125a7258c6adc20c5c73dcbf54d726dca83731f7c20a",
          size = 16942,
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
      ver = 8
    },
    icarus = {
      entry = "/usr/bin/icarus.lua",
      files = {
        {
          dst = "/usr/bin/icarus.lua",
          sha = "dc16db283664a3f4d983a3af4cd2f4052f407ef1f888181119981f44b2759163",
          size = 21074,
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
      ver = 4
    },
    mimir = {
      files = {
        {
          dst = "/usr/bin/mimir.lua",
          sha = "9b23437925efab41ba7ede602030c9ffad3da7f9d9806c9b62e312e1f293f495",
          size = 11068,
          src = "Mimir/mimir.lua"
        },
        {
          dst = "/usr/lib/mimir/json.lua",
          sha = "bcbb8cf80432b4d800fcf575684d24e12c2175b829b0a5e85d466cf957b681a3",
          size = 4017,
          src = "Mimir/lib/mimir/json.lua"
        },
        {
          dst = "/usr/lib/mimir/net.lua",
          sha = "9f648880fdec349c4f8d3681b8f06256cfa8499b14e380432a95727b15f6f630",
          size = 3773,
          src = "Mimir/lib/mimir/net.lua"
        },
        {
          dst = "/usr/lib/mimir/sources.lua",
          sha = "372964709eaad2af7dc890b8dafc1f700b9780d71fe37ea035a576e82727b491",
          size = 7759,
          src = "Mimir/lib/mimir/sources.lua"
        },
        {
          dst = "/usr/lib/mimir/view.lua",
          sha = "8e4eed9b2335fa713ce67a30b4c212f2f55c179e613c93a21bf9111200f3934b",
          size = 8364,
          src = "Mimir/lib/mimir/view.lua"
        }
      },
      kind = "lib",
      ver = 1
    },
    prometheus = {
      entry = "/usr/bin/prometheus.lua",
      files = {
        {
          dst = "/usr/bin/prometheus.lua",
          sha = "f82a9a7d9c8a81607486b042bb788920f210a6b24294028429eec84faccb1819",
          size = 22489,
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
      ver = 4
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
          sha = "71f01b2dc3e0e76d0838768bbae1d4e35e48698805e3b1409ef02bcf93e654af",
          size = 48631,
          src = "Skala/controller.lua"
        },
        {
          dst = "/usr/lib/skala/ui.lua",
          sha = "0a349f8feacb8e09bc406897dc36e082163401a2af62f983426d7ec0e7653da3",
          size = 25822,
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
      ver = 4
    },
    vulcan = {
      entry = "/usr/bin/vulcan.lua",
      files = {
        {
          dst = "/usr/bin/vulcan.lua",
          sha = "10c31cea495cf7f8bd905e4c57cdfb3c0e658378802f5ccfb087d5041d2e55e9",
          size = 47853,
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
      ver = 4
    }
  },
  release = 10
}
