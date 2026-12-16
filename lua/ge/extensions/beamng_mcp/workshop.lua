return function(context)
  local M = {}
  local overlays, instability = {}, {}
  local batch = nil
  local finishedBatches = {}
  local function equal(a,b)
    if type(a)~=type(b) then return false end
    if type(a)~="table" then return a==b end
    for key,value in pairs(a) do if not equal(value,b[key]) then return false end end
    for key in pairs(b) do if a[key]==nil then return false end end
    return true
  end
  local function sameParts(a,b)
    if type(a)~="table" or type(b)~="table" then return a==b end
    if (a.chosenPartName or "")~=(b.chosenPartName or "") then return false end
    local left,right=a.children or {},b.children or {}
    for slot,child in pairs(left) do
      if not sameParts(child,right[slot]) then return false end
    end
    for slot in pairs(right) do if left[slot]==nil then return false end end
    return true
  end
  local function sameConfig(a,b)
    return equal(a.vars or {},b.vars or {}) and sameParts(a.partsTree,b.partsTree)
  end
  local function fail(message) return nil, {code="workshop_error", message=message} end
  local function number(value, lo, hi)
    return type(value) == "number" and value == value and value >= lo and value <= hi
  end
  local function vector(value, size)
    if type(value) ~= "table" or #value ~= size then return false end
    for i=1,size do if not number(value[i], -1000000, 1000000) then return false end end
    return true
  end
  local function safe(value, depth, budget)
    budget = budget or {left=4000}
    if budget.left <= 0 then error("response exceeds inspection budget; narrow the query") end
    budget.left = budget.left - 1
    local kind = type(value)
    if kind == "number" then
      if value ~= value then return "nan" end
      if value == math.huge then return "inf" end
      if value == -math.huge then return "-inf" end
      return value
    end
    if kind == "boolean" then return value end
    if kind == "string" then return value:sub(1,512) end
    if kind ~= "table" or depth <= 0 then return nil end
    local result = {}
    for key, item in pairs(value) do
      if type(key) == "string" or type(key) == "number" then
        result[tostring(key)] = safe(item, depth-1, budget)
      end
    end
    return result
  end
  local function vehicle(params)
    local object = context.findVehicle(params.vehicle_id)
    if not object then error("vehicle was not found") end
    return object
  end
  local function data(object)
    local result = core_vehicle_manager.getVehicleData(object:getId())
    if not result then error("vehicle data is not ready") end
    return result
  end
  local function stopped(object)
    if object:getVelocity():length() >= 0.3 then error("stop the vehicle first") end
  end
  local function checkMutation(params)
    local reason = context.mutationError(false)
    if reason then error(reason) end
    if batch then error("a config test owns vehicle mutations; cancel it first") end
    if params.confirm ~= true then error("confirm=true is required") end
  end
  local function configPath(object, path)
    local root = "/vehicles/" .. object:getJBeamFilename() .. "/"
    if type(path) ~= "string" or path:sub(1,#root) ~= root then error("wrong model config path") end
    local file = path:sub(#root+1)
    if #file > 128 or file:find("[/\\:]") or file:find("..",1,true)
      or file:find("%c") or not file:match("^.+%.pc$") then error("invalid .pc path") end
    if not FS:fileExists(path) or type(jsonReadFile(path)) ~= "table" then
      error("configuration was not found or is invalid")
    end
    return path
  end
  local function replace(object, config)
    local result = core_vehicles.replaceVehicle(object:getJBeamFilename(), {
      config=config, autoEnterVehicle=getPlayerVehicle(0) == object
    }, object)
    if not result then error("game rejected config replacement") end
    return result
  end
  local function restore()
    if not batch then return {restored=true} end
    local current = context.findVehicle(batch.vehicle_id)
    if not current then error("cannot restore: original vehicle is missing") end
    local result = replace(current, batch.config)
    result:setPosRot(unpack(batch.pose))
    batch.restoring = true
    batch.deadline = context.now() + 10
    return {requested=true, restored=false}
  end
  local schemas = {
    parts={vehicle_id=true, offset=true, limit=true},
    tuning={vehicle_id=true},
    tuning_apply={vehicle_id=true, values=true, confirm=true},
    config_save={vehicle_id=true, name=true, confirm=true},
    performance={}, camera_get={},
    camera_set={mode=true, position=true, rotation=true, fov=true, yaw=true, pitch=true, distance=true},
    screenshot={},
    simulation={action=true, steps=true, scale=true, confirm=true},
    ground={position=true},
    spawn={spec=true, confirm=true},
    remove={vehicle_id=true, confirm=true},
    teleport={vehicle_id=true, position=true, rotation=true, reset=true, confirm=true},
    recover={vehicle_id=true, confirm=true},
    debug_draw={shapes=true, ttl=true},
    debug_clear={},
    batch_begin={vehicle_id=true, confirm=true},
    batch_load={token=true, configuration=true},
    batch_status={token=true},
    batch_restore={token=true}
  }
  function M.call(params, peerId, request)
    local operation = params.operation
    if not schemas[operation] then return fail("unknown workshop operation") end
    for key in pairs(params) do
      if key ~= "operation" and not schemas[operation][key] then return fail("unknown operation parameter") end
    end
    if operation == "parts" then
      local object = vehicle(params)
      local state, rows = data(object), {}
      local io = require("jbeam/io")
      for name in pairs(state.vdata.activePartsData or {}) do
        local _, path = io.getPart(state.ioCtx, name)
        rows[#rows+1] = {part=name, source=path}
      end
      table.sort(rows, function(a,b) return a.part < b.part end)
      local offset, limit = params.offset, params.limit
      if not number(offset,0,1000000) or offset%1~=0 or not number(limit,1,100) or limit%1~=0 then
        return fail("invalid parts page")
      end
      local page = {}
      for i=offset+1,math.min(#rows,offset+limit) do page[tostring(i)] = rows[i] end
      return {parts=page, total=#rows, next_offset=offset+limit<#rows and offset+limit or nil,
        parts_tree=safe(state.config.partsTree, 8), configuration=state.config.partConfigFilename}
    elseif operation == "tuning" then
      local state = data(vehicle(params))
      return {variables=safe(state.vdata.variables,5), values=safe(state.config.vars,2)}
    elseif operation == "tuning_apply" then
      checkMutation(params)
      local object = vehicle(params); stopped(object)
      local state = data(object)
      if type(params.values)~="table" or next(params.values)==nil then return fail("values are required") end
      local count = 0
      for name,value in pairs(params.values) do
        count=count+1
        local definition = state.vdata.variables and state.vdata.variables[name]
        if count>100 or not definition or type(definition.min)~="number"
          or type(definition.max)~="number"
          or not number(value,math.min(definition.min,definition.max),math.max(definition.min,definition.max)) then
          return fail("unknown tuning variable or value outside declared bounds: "..tostring(name))
        end
      end
      core_vehicle_partmgmt.setConfigOfVehicle(object, {vars=params.values}, true)
      return {requested=true, verified=false}
    elseif operation == "config_save" then
      checkMutation(params)
      local object=vehicle(params); stopped(object)
      if type(params.name)~="string" or #params.name>64
        or not params.name:match("^[%w_%-]+$") then return fail("name must be a safe new basename") end
      local path="/vehicles/"..object:getJBeamFilename().."/"..params.name..".pc"
      if FS:fileExists(path) then return fail("refusing to overwrite an existing configuration") end
      local config=deepcopy(data(object).config)
      config.partConfigFilename=nil
      config.format=2
      config.model=object:getJBeamFilename()
      jsonWriteFile(path,config,true)
      local saved=jsonReadFile(path)
      if not FS:fileExists(path) or type(saved)~="table"
        or not sameConfig(saved,config) then
        return fail("saved parts/tuning could not be verified")
      end
      return {saved=true, configuration=path}
    elseif operation == "performance" then
      if not Engine.Debug or not Engine.Debug.getLastPerformanceMetrics then
        return fail("performance metrics API unavailable")
      end
      local metrics={}
      Engine.Debug.getLastPerformanceMetrics(metrics)
      return {metrics=safe(metrics,5),
        vram=Engine.Render and Engine.Render.getVRAMUsage and safe(Engine.Render.getVRAMUsage(),4),
        fps_limit=Engine.getCurrentFpsLimitReason and safe(Engine.getCurrentFpsLimitReason(),4)}
    elseif operation == "camera_get" then
      local p,q=core_camera.getPosition(),core_camera.getQuat()
      return {mode=core_camera.getActiveCamName(0), position={p.x,p.y,p.z},
        rotation={q.x,q.y,q.z,q.w}, fov=core_camera.getFovDeg()}
    elseif operation == "camera_set" then
      if not ({orbit=true,driver=true,chase=true,external=true,hood=true,top=true,dash=true,free=true})[params.mode] then
        return fail("unsupported camera mode")
      end
      if params.position and (params.mode~="free" or not vector(params.position,3)) then return fail("position requires free camera") end
      if params.rotation and (params.mode~="free" or not vector(params.rotation,4)) then return fail("rotation requires free camera") end
      if params.fov and (params.mode~="free" or not number(params.fov,10,120)) then return fail("fov requires free camera, 10..120") end
      if params.rotation then
        local norm=0
        for _,value in ipairs(params.rotation) do norm=norm+value*value end
        if norm<0.99 or norm>1.01 then return fail("rotation must be a unit quaternion") end
      end
      for key,bounds in pairs({yaw={-360,360},pitch={-85,85},distance={0.1,1000}}) do
        if params[key]~=nil and (params.mode~="orbit" or not number(params[key],unpack(bounds))) then
          return fail("invalid orbit camera parameter")
        end
      end
      local orbitVehicle=params.mode=="orbit" and getPlayerVehicle(0)
      if params.mode=="orbit" and not orbitVehicle then return fail("no player vehicle") end
      core_camera.setByName(0,params.mode)
      if params.mode=="free" then
        if params.position then core_camera.globalCameraFunction("free","setPosition",vec3(unpack(params.position))) end
        if params.rotation then core_camera.globalCameraFunction("free","setRotation",quat(unpack(params.rotation))) end
        if params.fov then core_camera.globalCameraFunction("free","setFOV",params.fov) end
      elseif params.mode=="orbit" then
        if params.distance then core_camera.setDistance(orbitVehicle:getId(),params.distance) end
        if params.yaw or params.pitch then core_camera.setRotation(orbitVehicle:getId(),vec3(params.yaw or 0,params.pitch or 20,0)) end
      end
      return {requested=true}
    elseif operation == "screenshot" then
      local path="screenshots/beamng_mcp/"..request.id
      FS:directoryCreate("screenshots/beamng_mcp/",true)
      local id=require("screenshot").createScreenshotTracked({
        filename=path,writeJPG=true,superSampling=1,rescaleFactor=0.5
      })
      if not id or id==0 then return fail("screenshot capture could not start") end
      return {path=path..".jpg", capture_id=id}
    elseif operation == "simulation" then
      if params.action=="status" then
        return {running=be:getPhysicsRunning(),scale=be:getSimulationTimeScale()}
      end
      checkMutation(params)
      if params.action=="pause" then be:setPhysicsRunning(false)
      elseif params.action=="resume" then be:setPhysicsRunning(true)
      elseif params.action=="step" then
        if not number(params.steps,1,600) or params.steps%1~=0 then return fail("steps must be 1..600") end
        be:setPhysicsRunning(false); be:physicsStep(params.steps)
      elseif params.action=="speed" then
        if not number(params.scale,0.01,2) then return fail("scale must be 0.01..2") end
        be:setSimulationTimeScale(params.scale)
      else return fail("unsupported Lua simulation action") end
      return {requested=true, running=be:getPhysicsRunning(),scale=be:getSimulationTimeScale()}
    elseif operation == "ground" then
      if not vector(params.position,3) then return fail("position is required") end
      local pos=vec3(unpack(params.position))
      return {surface_z=be:getSurfaceHeightBelow(pos),drivability=be:getTerrainDrivability(pos,2)}
    elseif operation == "spawn" then
      checkMutation(params)
      local spec=params.spec
      if type(spec)~="table" or type(spec.model)~="string" or not spec.model:match("^[%w_%-]+$")
        or type(spec.vehicle_id)~="string" or not spec.vehicle_id:match("^[%w_%-]+$")
        or not vector(spec.position,3) or not vector(spec.rotation,4) then return fail("invalid spawn specification") end
      if context.findVehicle(spec.vehicle_id) or scenetree.findObject(spec.vehicle_id) then return fail("vehicle name is already in use") end
      if spec.cling then return fail("Lua spawn requires explicit measured Z; cling is not supported") end
      if spec.configuration then
        local root="/vehicles/"..spec.model.."/"
        local name=spec.configuration
        if name:sub(1,#root)==root then name=name:sub(#root+1) end
        if name:find("[/\\:]") or name:find("..",1,true) or not name:match("^.+%.pc$") then return fail("invalid config path") end
        if not FS:fileExists(root..name) then return fail("configuration not found") end
      end
      local result=core_vehicles.spawnNewVehicle(spec.model,{
        vehicleName=spec.vehicle_id, pos=vec3(unpack(spec.position)), rot=quat(unpack(spec.rotation)),
        config=spec.configuration, licenseText=spec.license_plate, color=spec.color, autoEnterVehicle=false
      })
      if not result then return fail("vehicle spawn failed") end
      result:setName(spec.vehicle_id)
      return {requested=true,vehicle_id=spec.vehicle_id,engine_id=result:getId()}
    elseif operation=="remove" or operation=="recover" or operation=="teleport" then
      checkMutation(params)
      local object=vehicle(params); stopped(object)
      if operation=="remove" then object:delete()
      elseif operation=="recover" then spawn.teleportToLastRoad(object,{resetVehicle=true})
      else
        if not vector(params.position,3) then return fail("position is required") end
        local current=quat(object:getRotation())
        local p,q=params.position,params.rotation or {current.x,current.y,current.z,current.w}
        if not vector(q,4) then return fail("invalid rotation") end
        if params.reset==true then object:requestReset(RESET_PHYSICS); object:resetBrokenFlexMesh() end
        object:setPosRot(p[1],p[2],p[3],q[1],q[2],q[3],q[4])
      end
      return {requested=true,verified=false}
    elseif operation=="debug_clear" then
      overlays[peerId]=nil
      return {cleared=true}
    elseif operation=="debug_draw" then
      if not number(params.ttl,0.1,30) or type(params.shapes)~="table" or #params.shapes>100 then return fail("invalid overlay bounds") end
      local count=0
      for key in pairs(overlays) do if key~=peerId then count=count+#overlays[key].shapes end end
      if count+#params.shapes>400 then return fail("overlay capacity reached") end
      for _,shape in ipairs(params.shapes) do
        if not vector(shape.position,3) or (shape.endpoint and not vector(shape.endpoint,3))
          or type(shape.label)~="string" or #shape.label>128 then return fail("invalid overlay shape") end
      end
      overlays[peerId]={shapes=params.shapes,expires=context.now()+params.ttl}
      return {drawn=#params.shapes,expires_in=params.ttl,snapshot=true}
    elseif operation=="batch_begin" then
      checkMutation(params)
      local object=vehicle(params); stopped(object)
      local p,q=object:getPosition(),quat(object:getRotation())
      batch={token=request.id,peer=peerId,vehicle_id=params.vehicle_id,config=deepcopy(data(object).config),
        pose={p.x,p.y,p.z,q.x,q.y,q.z,q.w},deadline=context.now()+45}
      return {token=batch.token}
    elseif operation:sub(1,6)=="batch_" then
      local done=finishedBatches[params.token]
      if operation=="batch_status" and done and done.peer==peerId then return {restored=true} end
      if not batch or batch.peer~=peerId or params.token~=batch.token then return fail("batch ownership was not found") end
      batch.deadline=context.now()+45
      if operation=="batch_restore" then return restore() end
      if operation=="batch_status" then
        if batch.restoring then
          local object=context.findVehicle(batch.vehicle_id)
          if object and data(object).config and sameConfig(data(object).config,batch.config) then
            finishedBatches[batch.token]={peer=batch.peer,expires=context.now()+30}
            batch=nil
            return {restored=true}
          end
          return {restored=false}
        end
        return {active=true}
      end
      local object=context.findVehicle(batch.vehicle_id)
      if not object then return fail("batch vehicle is missing") end
      local path=configPath(object,params.configuration)
      replace(object,path)
      return {requested=true}
    end
    return fail("operation is not implemented")
  end
  function M.busy() return batch~=nil end
  function M.update()
    for token,record in pairs(finishedBatches) do
      if context.now()>record.expires then finishedBatches[token]=nil end
    end
    if batch and batch.restoring then
      local object=context.findVehicle(batch.vehicle_id)
      local state=object and core_vehicle_manager.getVehicleData(object:getId())
      if state and sameConfig(state.config,batch.config) then
        finishedBatches[batch.token]={peer=batch.peer,expires=context.now()+30}
        batch=nil
      end
    end
    if batch and context.now()>batch.deadline then
      if batch.restoring then
        log("E","beamng_mcp","Config restoration could not be confirmed; mutations remain locked")
        batch.deadline=context.now()+15
      else
        local ok,err=pcall(restore)
        if not ok then log("E","beamng_mcp","Config auto-restoration failed: "..tostring(err)); batch.deadline=context.now()+15 end
      end
    end
  end
  function M.draw()
    for peer,overlay in pairs(overlays) do
      if context.now()>overlay.expires then overlays[peer]=nil
      else
        for _,shape in ipairs(overlay.shapes) do
          local p=vec3(unpack(shape.position))
          if shape.endpoint then debugDrawer:drawLine(p,vec3(unpack(shape.endpoint)),ColorF(1,0.2,0,1))
          else debugDrawer:drawSphere(p,0.04,ColorF(1,0.2,0,1)) end
          debugDrawer:drawTextAdvanced(p,shape.label,ColorF(1,1,1,1),true,false,ColorI(0,0,0,255))
        end
      end
    end
  end
  function M.clearPeer(peerId)
    overlays[peerId]=nil
    if batch and batch.peer==peerId then batch.deadline=0 end
  end
  function M.instability(id)
    instability[#instability+1]={engine_id=id,time=context.now()}
    if #instability>50 then table.remove(instability,1) end
  end
  function M.events(id)
    local result={}
    for _,event in ipairs(instability) do
      if event.engine_id==id then result[#result+1]=event end
    end
    return result
  end
  local dispatch=M.call
  function M.call(...)
    local ok,result,err=pcall(dispatch,...)
    if not ok then
      log("E","beamng_mcp_workshop",tostring(result))
      return fail(tostring(result):sub(1,512))
    end
    return result,err
  end
  return M
end
