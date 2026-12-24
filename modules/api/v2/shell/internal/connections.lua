local protocol = import "net/protocol/protocol"
local content_loader = import "init/content_loader"

local module = {}

function module.get_count()
    return table.count_pairs(CLIENT.servers)
end

function module.get_status(ip, id, name, on_status, on_disconnect, friends_list)
    local address, port = string.split_ip(ip)
    friends_list = friends_list or {}

    CLIENT:connect(address, port, name, nil, id, {
        on_status = on_status,
        on_disconnect = on_disconnect,
        on_connect = function (server)
            server.socket:send({0})

            local major, minor = external_app.get_version()
            local engine_version = string.format("%s.%s.0", major, minor)

            local buffer = protocol.create_databuffer()
            buffer:put_packet(protocol.build_packet("client", protocol.ClientMsg.HandShake, {
                protocol_reference = "Neutron",
                protocol_version = protocol.Version,
                engine_version = engine_version,
                api_version = API_VERSION,
                friends_list = server.meta.friends_list,
                next_state = protocol.States.Status
            }))
            buffer:put_packet(protocol.build_packet("client", protocol.ClientMsg.StatusRequest, {}))

            server.socket:send(buffer.bytes)

            server.state = protocol.States.Status
        end,
        friends_list = friends_list
    })
end

function module.join(ip, id, identity, username, on_connect, on_disconnect, is_owned)
    local address, port = string.split_ip(ip)
    CLIENT:connect(address, port, "main", protocol.States.Login, id, {
        on_connect = function(server)
            on_connect(server)
            local buffer = protocol.create_databuffer()

            local major, minor = external_app.get_version()
            local engine_version = string.format("%s.%s.0", major, minor)

            buffer:put_packet(protocol.build_packet("client", protocol.ClientMsg.HandShake, {
                protocol_reference = "Neutron",
                protocol_version = protocol.Version,

                engine_version = engine_version,
                api_version = API_VERSION,
                friends_list = {},
                next_state = protocol.States.Login
            }))

            identity = SHELL.module.players.get_main_identity() or identity
            username = SHELL.module.players.get_main_username() or username

            buffer:put_packet(protocol.build_packet("client", protocol.ClientMsg.JoinGame, {
                username = username,
                identity = identity
            }))
            server.socket:send({(is_owned and 1 or 0)})
            server.socket:send(buffer.bytes)

            if is_owned then
                server.owned = true
            end
        end,

        on_disconnect = on_disconnect
    })
end

function module.disconnect(server, on_disconnect)
    on_disconnect = on_disconnect or function() end

    if server then
        local socket = server.socket
        server:push_packet(protocol.ClientMsg.Disconnect, {})

        if server.active then
            server.active = false
        end

        if socket and socket:is_alive() then
            socket:close()
        end
    else
        CLIENT:disconnect()
    end

    on_disconnect()
end

local function close_local_console(handle, script)
    local output = external_app.get_stdout_stream(handle)
    if output == nil then
        error("background instance returned no stdout stream")
    end
    if type(output) ~= "number" then
        output:close()
        return
    end

    if output < 0 then return end
    local source = file.open(script, "rb")
    local provider = source.io_lib
    source:close()
    assert(provider and provider.close, "missing VC stream provider")
    provider.close(output)
end

local function single_connect(port, id, identity, username, on_connect, handle)
    module.join("127.0.0.1:" .. port, id, identity, username, on_connect, function()
        if handle and external_app.is_instance_alive and not external_app.is_instance_alive(handle) then
            logger.log("Local server stopped. Check export/server.log and export/background.log", "E")
            return
        end
        single_connect(port, id, identity, username, on_connect, handle)
    end, true)
end

function module.run_single(config, id, identity, username, on_connect)
    id = tostring(id)
    local packinfo = pack.get_info("server")
    local path = packinfo.path

    local port = network.find_free_port()
    config.server.port = port

    local script = path .. "/scripts/main.lua"
    local handle = external_app.start_background_instance(script, "export:background.log", {
        config = json.tostring(config),
        standalone = "true"
    })

    if handle and external_app.get_stdout_stream then
        local ok, err = pcall(close_local_console, handle, script)
        if not ok then
            logger.log("Could not close the local server console: " .. tostring(err), "W")
        end
    end
    single_connect(port, id, identity, username, on_connect, handle)
end

function module.request_content(ip, server_name, content_list, event_funcs)
    local address, port = string.split_ip(ip)

    return CLIENT:connect(address, port, server_name, nil, nil, {
        on_connect = function(server)
            local missing_content = {}
            for _, pack_info in ipairs(content_list) do
                table.insert(missing_content, pack_info.id)
            end

            content_loader.start(server.ip, content_list, event_funcs)
            server.socket:send({0})
            server:push_packet(protocol.ClientMsg.ContentRequest, {
                content_list = missing_content,
                next_state = 0
            })
        end
    })
end

return module
