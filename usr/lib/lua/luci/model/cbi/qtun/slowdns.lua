return function(s, mode_selector)

    local cbi = require("luci.cbi")
    local Value = cbi.Value
    local ListValue = cbi.ListValue
    local Flag = cbi.Flag

    local fs = require "nixio.fs"
    local json = require "luci.jsonc"

    local base_dir = "/etc/qtun/config/slowdns"

    -- Daftar 3 Sub-Mode SlowDNS
    local submodes = {
        "qssh",
        "vmess",
        "vless"
    }

    -- 1. LOAD SEMUA FILE JSON GABUNGAN PER SUB-MODE
    local configs = {}
    for _, sm in ipairs(submodes) do
        local p = base_dir .. "/slowdns-" .. sm .. ".json"
        if fs.access(p) then
            configs[sm] = json.parse(fs.readfile(p)) or {}
        else
            configs[sm] = {}
        end
    end

    -- Tentukan sub-mode default tampilan form dari file JSON yang sudah ada
    local current_sd_mode = "qssh"
    for _, sm in ipairs(submodes) do
        if fs.access(base_dir .. "/slowdns-" .. sm .. ".json") then
            current_sd_mode = sm
            break
        end
    end

    ----------------------------------------------------------
    -- 2. DROPDOWN SUB-MODE SLOWDNS (Q-SSH / VMESS / VLESS)
    ----------------------------------------------------------
    local sd_mode = s:option(ListValue, "sd_sub_mode", "SlowDNS Protocol")
    sd_mode:value("qssh", "Q-SSH (SSH over SlowDNS)")
    sd_mode:value("vmess", "VMess (Xray over SlowDNS)")
    sd_mode:value("vless", "VLESS (Xray over SlowDNS)")
    sd_mode.default = current_sd_mode
    sd_mode:depends("mode_selector", "slowdns")
    sd_mode.write = function() end

    ----------------------------------------------------------
    -- 3. FIELD FORM PER SUB-MODE
    ----------------------------------------------------------
    for _, sm in ipairs(submodes) do
        local raw_cfg = configs[sm] or {}
        local sd = raw_cfg.slowdns or {}
        local acc = raw_cfg.account or {}
        local dep = { mode_selector = "slowdns", sd_sub_mode = sm }

        -- === BAGIAN 1: KONFIGURASI SLOWDNS (q-slows) ===
        local listen = s:option(Value, "sd_listen_" .. sm, "Local Listen (q-slows)")
        listen.default = sd.listen or "127.0.0.1:7000"
        listen:depends(dep)
        listen.write = function() end

        local ns = s:option(Value, "sd_ns_" .. sm, "Nameserver (NS Domain)")
        ns.placeholder = "ns.example.com"
        ns.default = sd.ns or ""
        ns:depends(dep)
        ns.write = function() end

        local pubkey = s:option(Value, "sd_pubkey_" .. sm, "Server Public Key")
        pubkey.placeholder = "64-char hex public key"
        pubkey.default = sd.pubkey or ""
        pubkey:depends(dep)
        pubkey.write = function() end

        local resolver = s:option(Value, "sd_resolver_" .. sm, "DNS Resolver")
        resolver.description = "Isi 'auto' untuk deteksi otomatis DNS WAN, atau IP DNS operator (contoh: 112.215.198.248)"
        resolver.default = sd.resolver or "auto"
        resolver:depends(dep)
        resolver.write = function() end

        local dnstype = s:option(ListValue, "sd_dns_type_" .. sm, "DNS Query Type")
        dnstype:value("auto", "Auto")
        dnstype:value("aaaa", "AAAA (IPv6 - Recommended Seluler)")
        dnstype:value("txt", "TXT")
        dnstype:value("a", "A")
        dnstype:value("null", "NULL")
        dnstype:value("cname", "CNAME")
        dnstype:value("https", "HTTPS")
        dnstype:value("svcb", "SVCB")
        dnstype:value("dnskey", "DNSKEY")
        dnstype.default = sd.dns_type or "aaaa"
        dnstype:depends(dep)
        dnstype.write = function() end

        local edns = s:option(Value, "sd_edns_" .. sm, "EDNS Size (MTU)")
        edns.datatype = "uinteger"
        edns.default = tostring(sd.edns or 900)
        edns:depends(dep)
        edns.write = function() end

        local window = s:option(Value, "sd_window_" .. sm, "KCP Window")
        window.datatype = "uinteger"
        window.default = tostring(sd.window or 256)
        window:depends(dep)
        window.write = function() end

        local debug = s:option(Flag, "sd_debug_" .. sm, "Debug Log")
        debug.default = (sd.debug == true) and "1" or "0"
        debug.rmempty = false
        debug:depends(dep)
        debug.write = function() end

        -- === BAGIAN 2: KONFIGURASI AKUN PROTOKOL (account) ===
        if sm == "qssh" then
            acc.ssh = acc.ssh or {}

            local user = s:option(Value, "sd_ssh_user", "SSH Username")
            user.default = acc.ssh.username or ""
            user:depends(dep)
            user.write = function() end

            local pass = s:option(Value, "sd_ssh_pass", "SSH Password")
            pass.password = true
            pass.default = acc.ssh.password or ""
            pass:depends(dep)
            pass.write = function() end

        elseif sm == "vmess" or sm == "vless" then
            local def_uuid = ""
            local def_net = "ws"
            local def_path = "/" .. sm
            local def_host = ""

            if acc.outbounds and acc.outbounds[1] then
                local ob = acc.outbounds[1]
                if ob.settings and ob.settings.vnext and ob.settings.vnext[1] and ob.settings.vnext[1].users and ob.settings.vnext[1].users[1] then
                    def_uuid = ob.settings.vnext[1].users[1].id or ""
                end
                if ob.streamSettings then
                    def_net = ob.streamSettings.network or "ws"
                    if def_net == "ws" and ob.streamSettings.wsSettings then
                        def_path = ob.streamSettings.wsSettings.path or ("/" .. sm)
                        def_host = ob.streamSettings.wsSettings.host or ""
                    elseif def_net == "httpupgrade" and ob.streamSettings.httpupgradeSettings then
                        def_path = ob.streamSettings.httpupgradeSettings.path or ("/up" .. sm)
                        def_host = ob.streamSettings.httpupgradeSettings.host or ""
                    end
                end
            end

            local uuid = s:option(Value, "sd_uuid_" .. sm, "UUID")
            uuid.placeholder = "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
            uuid.default = def_uuid
            uuid:depends(dep)
            uuid.write = function() end

            local net = s:option(ListValue, "sd_net_" .. sm, "Network Transport")
            net:value("ws", "WebSocket (ws)")
            net:value("httpupgrade", "HTTPUpgrade")
            net:value("tcp", "TCP (Raw)")
            net.default = def_net
            net:depends(dep)
            net.write = function() end

            local ws_path = s:option(Value, "sd_path_" .. sm, "Path (WS / HTTPUpgrade)")
            ws_path.default = def_path
            ws_path:depends(dep)
            ws_path.write = function() end

            local ws_host = s:option(Value, "sd_host_" .. sm, "Host Header (Opsional)")
            ws_host.placeholder = "example.com"
            ws_host.default = def_host
            ws_host:depends(dep)
            ws_host.write = function() end
        end
    end

    ----------------------------------------------------------
    -- 4. SAVE HOOK (MURNI SIMPAN KE FILE JSON SUB-MODE)
    ----------------------------------------------------------
    local old_parse = s.parse

    function s.parse(self, ...)
        local current_mode = mode_selector:formvalue("main")

        if current_mode == "slowdns" then
            local sm = sd_mode:formvalue("main") or "qssh"

            -- Ambil nilai form q-slows
            local val_listen = s.fields["sd_listen_" .. sm]:formvalue("main") or "127.0.0.1:7000"
            local val_ns = s.fields["sd_ns_" .. sm]:formvalue("main") or ""
            local val_pubkey = s.fields["sd_pubkey_" .. sm]:formvalue("main") or ""
            local val_resolver = s.fields["sd_resolver_" .. sm]:formvalue("main") or "auto"
            local val_dnstype = s.fields["sd_dns_type_" .. sm]:formvalue("main") or "aaaa"
            local val_edns = tonumber(s.fields["sd_edns_" .. sm]:formvalue("main")) or 900
            local val_window = tonumber(s.fields["sd_window_" .. sm]:formvalue("main")) or 256
            local val_debug = (s.fields["sd_debug_" .. sm]:formvalue("main") == "1") and "true" or "false"

            -- Ekstrak IP dan Port dari val_listen agar sinkron otomatis ke objek account
            local target_host = val_listen:match("^(.-):") or "127.0.0.1"
            local target_port = tonumber(val_listen:match(":(%d+)$")) or 7000

            -- Susun blok "account" sesuai protokol
            local account_block = ""

            if sm == "qssh" then
                local val_user = s.fields["sd_ssh_user"]:formvalue("main") or ""
                local val_pass = s.fields["sd_ssh_pass"]:formvalue("main") or ""

                account_block = string.format([[
  "account": {
    "listen": {
      "host": "127.0.0.1",
      "port": 1080
    },
    "ssh": {
      "host": %q,
      "port": %d,
      "username": %q,
      "password": %q
    },
    "network": {
      "type": "tcp"
    }
  }]], target_host, target_port, val_user, val_pass)

            elseif sm == "vmess" or sm == "vless" then
                local val_uuid = s.fields["sd_uuid_" .. sm]:formvalue("main") or ""
                local val_net = s.fields["sd_net_" .. sm]:formvalue("main") or "ws"
                local val_path = s.fields["sd_path_" .. sm]:formvalue("main") or ("/" .. sm)
                local val_host = s.fields["sd_host_" .. sm]:formvalue("main") or ""

                local stream_json = ""
                if val_net == "ws" then
                    stream_json = string.format([[
        "streamSettings": {
          "network": "ws",
          "security": "none",
          "wsSettings": {
            "path": %q,
            "host": %q
          }
        }]], val_path, val_host)
                elseif val_net == "httpupgrade" then
                    stream_json = string.format([[
        "streamSettings": {
          "network": "httpupgrade",
          "security": "none",
          "httpupgradeSettings": {
            "path": %q,
            "host": %q
          }
        }]], val_path, val_host)
                else
                    stream_json = [[
        "streamSettings": {
          "network": "tcp",
          "security": "none"
        }]]
                end

                local user_json = ""
                if sm == "vmess" then
                    user_json = string.format([[
                {
                  "id": %q,
                  "alterId": 0,
                  "security": "auto"
                }]], val_uuid)
                else
                    user_json = string.format([[
                {
                  "id": %q,
                  "encryption": "none"
                }]], val_uuid)
                end

                account_block = string.format([[
  "account": {
    "log": {
      "loglevel": "warning"
    },
    "inbounds": [
      {
        "listen": "127.0.0.1",
        "port": 1080,
        "protocol": "socks",
        "settings": {
          "auth": "noauth",
          "udp": true
        }
      }
    ],
    "outbounds": [
      {
        "tag": "%s-slowdns",
        "protocol": "%s",
        "settings": {
          "vnext": [
            {
              "address": %q,
              "port": %d,
              "users": [
%s
              ]
            }
          ]
        },
%s
      }
    ]
  }]], sm, sm, target_host, target_port, user_json, stream_json)
            end

            -- Gabungkan blok "slowdns" dan "account" ke dalam satu file JSON
            local full_json = string.format([[
{
  "slowdns": {
    "listen": %q,
    "ns": %q,
    "pubkey": %q,
    "resolver": %q,
    "dns_type": %q,
    "edns": %d,
    "window": %d,
    "debug": %s
  },
%s
}
]], val_listen, val_ns, val_pubkey, val_resolver, val_dnstype, val_edns, val_window, val_debug, account_block)

            full_json = full_json:gsub("\\/", "/")

            fs.mkdirr(base_dir)
            local target_file = base_dir .. "/slowdns-" .. sm .. ".json"
            fs.writefile(target_file, full_json)
        end

        if old_parse then
            old_parse(self, ...)
        end
    end

end