--HMAC f05225b01a28eaaf07d7e056f4fb38affd4a2138c29faceafdf2febe7e6b3ee2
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
          sha = "0165cc9cb54f30c1c7b7564573dd3afdcb27c6598739d303d14d4a623813d79e",
          size = 2169,
          src = "Asgard/asgard_rc.lua"
        },
        {
          dst = "/usr/lib/asgard/server.lua",
          sha = "e7f2f86bac60093c067748c18bde678748e198169b2c5d37a73949c783337956",
          size = 11609,
          src = "Asgard/lib/asgard/server.lua"
        }
      },
      kind = "service",
      label = "4.2",
      needs = {
        "bifrost"
      },
      service = "asgard",
      ver = 6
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
          sha = "211ba9d98ece9e16b7cb48398402f0a8e0f24966be1038e7fb1ecd5f4d27d79b",
          size = 15203,
          src = "Bifrost/lib/bifrost/core.lua"
        },
        {
          dst = "/usr/lib/bifrost/hook.lua",
          sha = "b25f2d1e787d582e7292b16153b62f9afdb711229074f56a33ea0a7e386a34fa",
          size = 16733,
          src = "Bifrost/lib/bifrost/hook.lua"
        },
        {
          dst = "/usr/lib/bifrost/cli.lua",
          sha = "b09e7df056f0fa1cc016237d165a2a666b91d3a2fcc70c1595131f5df4360967",
          size = 7584,
          src = "Bifrost/lib/bifrost/cli.lua"
        }
      },
      kind = "lib",
      label = "4.1",
      ver = 5
    },
    colossus = {
      entry = "/usr/bin/colossus",
      files = {
        {
          dst = "/usr/bin/colossus",
          sha = "f0844cc007682c3e741a7991a324b869cf33a85b8244fd9ef5b333019f2cbbe2",
          size = 7096,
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
          sha = "fa7311089a547a977b935fad39ce9515253182b0385efba6bcc149a1e3d0addd",
          size = 35228,
          src = "Colossus/control.lua"
        },
        {
          dst = "/usr/lib/colossus/comms.lua",
          sha = "e98153c1cdcf690ca177bb58fb3dc3dcfb92b848f8182363a3a710a32d281fcd",
          size = 19352,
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
          sha = "2e31c558b968ddbc23cc8bc6802ea2f40228d497850916b80090c515720e1386",
          size = 22235,
          src = "Colossus/ui/init.lua"
        },
        {
          dst = "/usr/lib/colossus/ui/nodes.lua",
          sha = "6fdd79ce9da977eb4b77086cd1eed5d87ca8bb3faa8a93e966eecf140cb4965a",
          size = 9040,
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
        },
        {
          dst = "/usr/lib/colossus/ui/splash.lua",
          sha = "418993c8160fc1e9b5f68b5f9d3188890a9897b1a8349f891265e9d283a577a6",
          size = 7458,
          src = "Colossus/ui/splash.lua"
        }
      },
      kind = "program",
      label = "9.0",
      launch = {
        "colossus"
      },
      needs = {
        "bifrost"
      },
      ver = 10
    },
    courier = {
      files = {
        {
          dst = "/usr/bin/courier.lua",
          sha = "71befbb7926a8f2b9b80eaef5a10442d451bbb9adc650890e06e8db1c6f06a80",
          size = 6421,
          src = "Courier/courier.lua"
        },
        {
          dst = "/usr/lib/courier/core.lua",
          sha = "8e74f881d38355ec169e8ce94f3a40dbe94721ca8407d33c5fa927996cb498b3",
          size = 12332,
          src = "Courier/lib/courier/core.lua"
        },
        {
          dst = "/usr/share/courier/drone.lua",
          sha = "529f4b285649f6b7e377de3498e1a7993a4c88eecc5adbbda5df3aed4df5d23d",
          size = 2345,
          src = "Courier/drone.lua"
        }
      },
      kind = "lib",
      label = "1.0",
      ver = 1
    },
    holo = {
      files = {
        {
          dst = "/usr/bin/holo.lua",
          sha = "48a5670595950849d7425116e6704f9056dd83f1aaf41a9cf4b2faa9907683f2",
          size = 4753,
          src = "Holo/holo.lua"
        },
        {
          dst = "/usr/lib/holo/core.lua",
          sha = "5934af7fcba8ca313245b52416a3193e8a949396b206d1ab736b629ca866b97a",
          size = 13274,
          src = "Holo/lib/holo/core.lua"
        }
      },
      kind = "lib",
      label = "1.0",
      ver = 1
    },
    icarus = {
      entry = "/usr/bin/icarus.lua",
      files = {
        {
          dst = "/usr/bin/icarus.lua",
          sha = "2ef26e5d79bcf2fb88f53fc5e95cb76724fe1751260dd249133463f1d9eec5be",
          size = 23051,
          src = "Icarus/lce.lua"
        }
      },
      kind = "program",
      label = "5.0",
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
      ver = 6
    },
    mimir = {
      files = {
        {
          dst = "/usr/bin/mimir.lua",
          sha = "dde310b43dfaf25a201fa9a35b4a1529282477e8d4ad5d4363db96ba028ec430",
          size = 14874,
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
          sha = "76f7f47a469b22e3c0a0ef5ed8c20dd78d1553613909034424b3a0e7c930206d",
          size = 8024,
          src = "Mimir/lib/mimir/sources.lua"
        },
        {
          dst = "/usr/lib/mimir/view.lua",
          sha = "fcb16581101320e765f94d11d6ecac60de36526e4a2a205258ee2912615e63aa",
          size = 10438,
          src = "Mimir/lib/mimir/view.lua"
        },
        {
          dst = "/usr/lib/mimir/md.lua",
          sha = "637690d3fa31c6a2dbcb5b5cc8f1a87494e6472fdcfdbac3c9892c4f21510e88",
          size = 32413,
          src = "Mimir/lib/mimir/md.lua"
        }
      },
      kind = "lib",
      label = "2.0",
      ver = 2
    },
    muninn = {
      files = {
        {
          dst = "/usr/bin/muninn.lua",
          sha = "073f01a32bc55ad9d209568e0489dd9ff5074f4fb15f780ca7d5496107106029",
          size = 15315,
          src = "Muninn/muninn.lua"
        },
        {
          dst = "/usr/lib/muninn/core.lua",
          sha = "d999207fb8d7dadb52cb8fb4995a32b3792ed6b01d8e16a1036184c7f7125aa1",
          size = 20151,
          src = "Muninn/lib/muninn/core.lua"
        },
        {
          dst = "/usr/lib/muninn/client.lua",
          sha = "4668257116684a288ba2846204b6cc7f876b2809852a98175fec9f27814d262f",
          size = 3272,
          src = "Muninn/lib/muninn/client.lua"
        }
      },
      kind = "lib",
      label = "1.0",
      ver = 1
    },
    prometheus = {
      entry = "/usr/bin/prometheus.lua",
      files = {
        {
          dst = "/usr/bin/prometheus.lua",
          sha = "21fc8e405f2408f9e2e72f3c8774793bea9f31047c6da092efaca9a5173e5567",
          size = 24269,
          src = "Prometheus/reactor.lua"
        }
      },
      kind = "program",
      label = "5.0",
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
      ver = 6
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
          sha = "939a0daf44ba3df06dbe63d084c8f60fe36b96ccf18cd8999bafa485ea397d65",
          size = 50855,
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
      label = "5.0",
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
      ver = 6
    },
    vulcan = {
      entry = "/usr/bin/vulcan.lua",
      files = {
        {
          dst = "/usr/bin/vulcan.lua",
          sha = "a90a713ee7f3746314850afb71a573fb77426712f078206af6ea5f8207c6fbdc",
          size = 50445,
          src = "Vulcan/vulcan.lua"
        }
      },
      kind = "program",
      label = "5.0",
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
      ver = 6
    }
  },
  release = 12
}
