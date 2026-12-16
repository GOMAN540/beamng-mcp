-- Typed retail-Drive operations; no client-supplied Lua is executed.
return function(context)
  local M = {}
  local pending = {}
  local controls = {}
  local gameReloadPending = false

  local function failure(message)
    return nil, {code = "vehicle_tool_error", message = message}
  end

  local function integer(value, minimum, maximum)
    return type(value) == "number" and value == math.floor(value)
      and value >= minimum and value <= maximum
  end

  local function fields(params, allowed)
    for key in pairs(params) do
      if not allowed[key] then return false end
    end
    return true
  end

  local function identifier(value)
    return type(value) == "string" and #value > 0 and #value <= 128
      and value:match("^[%w_%-]+$") ~= nil
  end

  local function findVehicle(id)
    if type(id) ~= "string" or #id == 0 or #id > 128 then return nil end
    for _, vehicle in ipairs(getAllVehicles()) do
      local name = vehicle:getName()
      local key = type(name) == "string" and name ~= "" and name
        or "beamng_id:" .. tostring(vehicle:getId())
      if key == id then return vehicle end
    end
  end

  local function mutationCheck(params, fullReload)
    if params.confirm ~= true then return "confirm=true is required" end
    if gameReloadPending then return "GE Lua restart is already pending" end
    return context.mutationError(fullReload)
  end

  local function prune()
    for ticket, record in pairs(pending) do
      if context.now() >= record.expires then pending[ticket] = nil end
    end
  end

  function M.catalog(params)
    if not fields(params, {model = true, offset = true, limit = true}) then
      return failure("unknown catalog parameter")
    end
    local offset, limit = params.offset or 0, params.limit or 100
    if not integer(offset, 0, 1000000) or not integer(limit, 1, 200) then
      return failure("offset must be 0..1000000 and limit must be 1..200")
    end
    local entries = {}
    if params.model ~= nil then
      if not identifier(params.model) then return failure("invalid model identifier") end
      local root = "/vehicles/" .. params.model .. "/"
      if not FS:directoryExists(root) then return failure("model directory was not found") end
      for _, path in ipairs(FS:findFiles(root, "*.pc", 0, false, false)) do
        entries[#entries + 1] = {configuration = path, model = params.model}
      end
      table.sort(entries, function(a, b) return a.configuration < b.configuration end)
    else
      local models = core_vehicles.getModelList(false)
      if not models or type(models.models) ~= "table" then
        return failure("model catalog is unavailable")
      end
      for key, model in pairs(models.models) do
        entries[#entries + 1] = {model = key, name = model.Name, brand = model.Brand}
      end
      table.sort(entries, function(a, b) return a.model < b.model end)
    end
    local page = {}
    for index = offset + 1, math.min(#entries, offset + limit) do
      page[tostring(index)] = entries[index]
    end
    return {
      entries = page, total = #entries, offset = offset,
      next_offset = offset + limit < #entries and offset + limit or nil
    }
  end

  function M.loadConfig(params)
    if not fields(params, {vehicle_id = true, configuration = true, confirm = true}) then
      return failure("unknown config-load parameter")
    end
    local blocked = mutationCheck(params, false)
    if blocked then return failure(blocked) end
    local vehicle = findVehicle(params.vehicle_id)
    if not vehicle then return failure("vehicle was not found") end
    if vehicle:getVelocity():length() >= 0.3 then return failure("stop the vehicle first") end
    local model = vehicle:getJBeamFilename()
    if not identifier(model) then return failure("vehicle model identifier is unsupported") end
    local root = "/vehicles/" .. model .. "/"
    local path = params.configuration
    if type(path) ~= "string" or #path > 512 or path:sub(1, #root) ~= root then
      return failure("configuration must be a catalog .pc path for the target vehicle model")
    end
    local file = path:sub(#root + 1)
    if file:find("[/\\:]") or file:find("..", 1, true) or not file:match("^.+%.pc$")
      or file:find("%c") or not FS:fileExists(path) then
      return failure("configuration is not an existing model-root .pc file")
    end
    if type(jsonReadFile(path)) ~= "table" then return failure("configuration is not valid JSON") end
    local id = vehicle:getId()
    local isPlayerVehicle = getPlayerVehicle(0) == vehicle
    local result = core_vehicles.replaceVehicle(model, {
      config = path, autoEnterVehicle = isPlayerVehicle
    }, vehicle)
    if not result then return failure("game rejected configuration replacement") end
    return {requested = true, verified = false, configuration = path, engine_id = id}
  end

  function M.reloadVehicle(params)
    if not fields(params, {vehicle_id = true, action = true, confirm = true}) then
      return failure("unknown vehicle-reload parameter")
    end
    if params.action ~= "reload" and params.action ~= "reset" then
      return failure("action must be reload or reset")
    end
    local blocked = mutationCheck(params, false)
    if blocked then return failure(blocked) end
    local vehicle = findVehicle(params.vehicle_id)
    if not vehicle then return failure("vehicle was not found") end
    if vehicle:getVelocity():length() >= 0.3 then return failure("stop the vehicle first") end
    local id = vehicle:getId()
    if params.action == "reload" then
      vehicle:reload()
    else
      vehicle:requestReset(RESET_PHYSICS)
      vehicle:resetBrokenFlexMesh()
    end
    return {requested = true, verified = false, action = params.action, engine_id = id}
  end

  function M.reloadGameLua(params)
    if not fields(params, {confirm = true}) then return failure("only confirm is accepted") end
    local blocked = mutationCheck(params, true)
    if blocked then return failure(blocked) end
    if not Lua or type(Lua.requestReload) ~= "function" then
      return failure("GE Lua reload API is unavailable")
    end
    for _, vehicle in ipairs(getAllVehicles()) do
      if vehicle:getVelocity():length() >= 0.3 then return failure("stop all vehicles first") end
    end
    gameReloadPending = true
    return {requested = true, verified = false, reconnect_required = true}
  end

  local function queueRequest(params, peerId, request, vehicle)
    prune()
    local count = 0
    for _, record in pairs(pending) do
      count = count + 1
      if record.peer == peerId then return failure("a physics request is already pending for this peer") end
    end
    if count >= 8 then return failure("physics request capacity reached; retry later") end
    local ticket = request.id
    pending[ticket] = {peer=peerId, engineId=vehicle:getId(), expires=context.now()+10}
    local command = "extensions.load('beamng_mcp/physics'); "
      .. "if extensions.beamng__mcp_physics.collectorVersion ~= 9 then "
      .. "extensions.reload('beamng__mcp_physics') end; extensions.beamng__mcp_physics.collect("
      .. serialize(ticket) .. "," .. serialize(params) .. ")"
    vehicle:queueLuaCommand(command)
    return {ticket=ticket}
  end

  local function releaseControl(record)
    local vehicle = findVehicle(record.vehicleId)
    if vehicle and vehicle:getId() == record.engineId then
      vehicle:queueLuaCommand(
        "if extensions.beamng__mcp_physics then extensions.beamng__mcp_physics.releaseControl() end"
      )
    end
  end

  function M.driver(params, peerId, request)
    if not fields(params, {
      vehicle_id=true, operation=true, throttle=true, brake=true, steering=true,
      parking_brake=true, clutch=true, gear=true, shift_mode=true, is_adas=true,
      duration_seconds=true, level=true, controller_name=true, mode=true
    }) then return failure("unknown driver parameter") end
    local blocked = context.controlError()
    if blocked then return failure(blocked) end
    local vehicle = findVehicle(params.vehicle_id)
    if not vehicle then return failure("vehicle was not found") end
    local duration = 1
    if params.operation == "control" then
      if params.is_adas ~= true then return failure("retail control requires is_adas=true") end
      for _,key in ipairs({"throttle", "brake", "parking_brake", "clutch", "steering"}) do
        local value = params[key]
        if type(value)~="number" or value~=value or value<(key=="steering" and -1 or 0)
          or value>1 then return failure("invalid control value: "..key) end
      end
      duration = params.duration_seconds
      if type(duration)~="number" or duration~=duration or duration<0.1 or duration>5 then
        return failure("duration_seconds must be 0.1..5")
      end
      if params.gear~=nil and not integer(params.gear,-1,32) then return failure("invalid gear") end
      if params.shift_mode~=nil and not ({
        realistic_manual=true, realistic_manual_auto_clutch=true,
        realistic_automatic=true, arcade=true
      })[params.shift_mode] then return failure("invalid shift mode") end
    elseif params.operation == "ignition" then
      if not integer(params.level,0,3) then return failure("ignition level must be 0..3") end
      if vehicle:getVelocity():length()>=0.3 then return failure("stop the vehicle first") end
    elseif params.operation == "drive_mode" then
      if not identifier(params.controller_name) or not identifier(params.mode) then
        return failure("invalid drive mode or controller name")
      end
      if vehicle:getVelocity():length()>=0.3 then return failure("stop the vehicle first") end
    else return failure("unsupported driver operation") end
    local record = controls[vehicle:getId()]
    if record and record.peer~=peerId then return failure("another peer owns vehicle control") end
    params.kind, params.view = "driver", "live"
    local response, err = queueRequest(params,peerId,request,vehicle)
    if not response then return nil,err end
    if params.operation=="control" or (params.operation=="ignition" and params.level==3) then
      controls[vehicle:getId()] = {
        peer=peerId, engineId=vehicle:getId(), vehicleId=params.vehicle_id,
        expires=context.now()+duration, ticket=request.id
      }
    end
    return response
  end

  function M.controlActive() return next(controls)~=nil end

  function M.physics(params, peerId, request)
    if not fields(params, {
      vehicle_id = true, kind = true, view = true, offset = true, limit = true,
      ids = true, part = true, broken_only = true, keys = true, sample_rate_hz = true
    }) then return failure("unknown physics parameter") end
    if not ({nodes=true, beams=true, telemetry=true, diagnostics=true, powertrain=true, vibration=true, sounds=true})[params.kind] then
      return failure("unsupported inspection kind")
    end
    if params.view ~= "live" and params.view ~= "definitions" then
      return failure("view must be live or definitions")
    end
    if params.sample_rate_hz~=nil then
      if params.kind~="vibration" or not ({
        [100]=true,[500]=true,[1000]=true,[2000]=true
      })[params.sample_rate_hz] then return failure("invalid vibration sample rate") end
      if params.sample_rate_hz>100 and not params.part then
        return failure("high-rate vibration requires a part filter")
      end
    end
    if params.kind=="vibration" and (params.view~="live" or params.ids~=nil
      or params.offset~=0 or params.limit>50) then
      return failure("vibration requires live view, offset 0, no ids, and limit at most 50")
    end
    if params.kind=="sounds" and (params.view~="live" or params.ids~=nil or params.limit>50) then
      return failure("sounds requires live view, no ids, and limit at most 50")
    end
    if params.kind~="nodes" and params.kind~="beams" and params.kind~="vibration" and params.kind~="sounds"
      and (params.view~="live" or params.ids~=nil or params.part~=nil) then
      return failure("inspection does not support definitions or CID/part filters")
    end
    if params.keys~=nil then
      if params.kind~="telemetry" or type(params.keys)~="table" or #params.keys>100 then
        return failure("keys requires telemetry and at most 100 names")
      end
      for key,value in pairs(params.keys) do
        if not integer(key,1,#params.keys) or type(value)~="string" or #value==0 or #value>128 then
          return failure("invalid telemetry keys")
        end
      end
    end
    if not integer(params.offset, 0, 1000000) or not integer(params.limit, 1, 200) then
      return failure("invalid physics page bounds")
    end
    if params.part ~= nil and (
      type(params.part) ~= "string" or #params.part == 0 or #params.part > 128
    ) then return failure("invalid part filter") end
    if type(params.broken_only) ~= "boolean"
      or (params.broken_only and (params.kind ~= "beams" or params.view ~= "live")) then
      return failure("broken_only requires live beams")
    end
    if params.ids ~= nil then
      if type(params.ids) ~= "table" or #params.ids > 200 then return failure("invalid ids filter") end
      local count = 0
      for key, id in pairs(params.ids) do
        count = count + 1
        if not integer(key, 1, #params.ids) or not integer(id, 0, 1000000) then
          return failure("ids must be a compact array of nonnegative integers")
        end
      end
      if count ~= #params.ids then return failure("invalid ids filter") end
    end
    local vehicle = findVehicle(params.vehicle_id)
    if not vehicle then return failure("vehicle was not found") end
    return queueRequest(params,peerId,request,vehicle)
  end

  function M.physicsResult(params, peerId)
    if not fields(params, {ticket = true}) or type(params.ticket) ~= "string" then
      return failure("ticket is required")
    end
    prune()
    local record = pending[params.ticket]
    if not record or record.peer ~= peerId then return failure("physics ticket expired or was not found") end
    if record.result then
      pending[params.ticket] = nil
      return {ready = true, result = record.result}
    end
    return {ready = false}
  end

  function M.receive(ticket, vehicleId, payload)
    prune()
    local record = pending[ticket]
    if not record or record.engineId ~= vehicleId or type(payload) ~= "string"
      or #payload > 524288 then return end
    local ok, result = pcall(jsonDecode, payload)
    if not ok or type(result) ~= "table" then
      record.result = {error = "vehicle collector returned invalid JSON"}
      return
    end
    record.result = result
  end

  function M.update()
    for id, record in pairs(controls) do
      if context.now()>=record.expires then
        releaseControl(record)
        controls[id]=nil
      end
    end
    if not gameReloadPending then return end
    gameReloadPending = false
    local blocked = context.mutationError(true)
    for _, vehicle in ipairs(getAllVehicles()) do
      if vehicle:getVelocity():length() >= 0.3 then blocked = "a vehicle started moving" end
    end
    if blocked then
      log("E", "beamng_mcp", "Cancelled GE Lua reload: " .. blocked)
      return
    end
    Lua:requestReload()
  end

  function M.clearPeer(peerId)
    for id, record in pairs(controls) do
      if record.peer==peerId then releaseControl(record); controls[id]=nil end
    end
    for ticket, record in pairs(pending) do
      if record.peer == peerId then pending[ticket] = nil end
    end
  end

  M.findVehicle = findVehicle
  return M
end
