-- Run over SSH with `lua -`; never write raw UCI exports to disk.
local json = require("luci.jsonc")

local function read_config(config)
    assert(config:match("^[%w_-]+$"), "Invalid UCI package name")
    local handle = assert(io.popen("ubus call uci get '{\"config\":\"" .. config .. "\"}'"))
    local decoded = json.parse(handle:read("*a"))
    handle:close()
    assert(decoded and decoded.values, "Cannot read UCI package: " .. config)
    local sections = {}
    for _, section in pairs(decoded.values) do sections[#sections + 1] = section end
    table.sort(sections, function(a, b) return a[".index"] < b[".index"] end)
    return sections
end
local fs = require("nixio.fs")

local harmless = {
    public_key = true, key_type = true, keylength = true,
    auth_server = true, auth_port = true, acct_server = true,
    auth_cache = true, rsn_preauth = true, ft_psk_generate_local = true,
    sae_pwe = true, keepalive = true, PasswordAuth = true,
    RootPasswordAuth = true, authoritative = true, MaxAuthTries = true
}

local function secret(name)
    if harmless[name] or name:match("_file$") or name:match("_path$") then
        return false
    end
    local lower = name:lower()
    for _, pattern in ipairs({"key", "pass", "psk", "secret", "token", "auth", "credential"}) do
        if lower:find(pattern, 1, true) then return true end
    end
    return false
end

local result = {
    schema_version = 1,
    captured_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    configs = {},
    packages = {},
    enabled_services = {},
    backup_paths = {}
}

local function lines(command)
    local handle = assert(io.popen(command))
    local values = {}
    for line in handle:lines() do values[#values + 1] = line end
    handle:close()
    return values
end

for _, line in ipairs(lines("opkg list-installed")) do
    local name, version = line:match("^(%S+) %- (.+)$")
    if name then result.packages[name] = version end
end
for name in fs.dir("/etc/rc.d") do
    if name:match("^S%d+") then
        result.enabled_services[#result.enabled_services + 1] = {
            link = name, target = fs.readlink("/etc/rc.d/" .. name)
        }
    end
end
table.sort(result.enabled_services, function(a, b) return a.link < b.link end)
result.backup_paths = lines("sysupgrade -l 2>/dev/null")
local names = {}
for name in fs.dir("/etc/config") do
    if fs.stat("/etc/config/" .. name, "type") == "reg" then
        names[#names + 1] = name
    end
end
table.sort(names)
for _, config in ipairs(names) do
    local sections, counts = {}, {}
    for _, section in ipairs(read_config(config)) do
        local typ = section[".type"]
        local index = counts[typ] or 0
        counts[typ] = index + 1
        local item = {
            type = typ,
            name = section[".name"],
            anonymous = section[".anonymous"] or false,
            selector = section[".anonymous"] and ("@" .. typ .. "[" .. index .. "]") or section[".name"],
            options = {}, lists = {}, redacted_options = {}
        }
        for key, value in pairs(section) do
            if key:sub(1, 1) ~= "." then
                local public_path = type(value) == "string" and value:sub(1, 1) == "/"
                    and ((config == "uhttpd" and key == "key")
                    or (config == "luci" and typ == "extern" and key == "passwd"))
                local password_reference = config == "rpcd" and key == "password"
                    and value == "$p$root"
                if secret(key) and not public_path and not password_reference then
                    item.redacted_options[#item.redacted_options + 1] = key
                elseif type(value) == "table" then
                    item.lists[key] = value
                else
                    item.options[key] = tostring(value)
                end
            end
        end
        table.sort(item.redacted_options)
        sections[#sections + 1] = item
    end
    result.configs[config] = sections
end
io.write(json.stringify(result), "\n")
