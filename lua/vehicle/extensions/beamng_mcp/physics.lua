local M = {}
M.collectorVersion = 9

local vibration
local soundCapture
local sampleSounds
local send
local controlLease
local controlSource = "beamng_mcp"
local breakHistory = {}
local breakCount = 0
local trackingStart
local brokenBeforeTracking = 0
local maxBreakHistory = 10000

local function startBreakTracking(checkExisting)
  breakHistory, breakCount = {}, 0
  trackingStart = obj:getSimTime()
  brokenBeforeTracking = 0
  if checkExisting then
    for _, beam in pairs(v.data.beams) do
      if obj:beamIsBroken(beam.cid) then brokenBeforeTracking = brokenBeforeTracking + 1 end
    end
  end
end

function M.onExtensionLoaded()
  startBreakTracking(true)
end

function M.onReset()
  if soundCapture then
    send(soundCapture.ticket, {error="sound capture interrupted by vehicle reset"})
    soundCapture=nil
  end
  startBreakTracking(false)
end

function M.onBeamBroke(id, energy)
  breakCount = breakCount + 1
  if breakCount > maxBreakHistory then return end
  local beam = v.data.beams[id]
  local node1 = beam and v.data.nodes[beam.id1]
  local node2 = beam and v.data.nodes[beam.id2]
  local time = obj:getSimTime()
  breakHistory[breakCount] = {
    sequence=breakCount, cid=id, part=beam and beam.partOrigin,
    node1=beam and beam.id1, node2=beam and beam.id2,
    node1_name=node1 and node1.name, node2_name=node2 and node2.name,
    sim_time_seconds=time, elapsed_sim_seconds=time-trackingStart,
    energy=type(energy)=="number" and energy==energy and math.abs(energy)~=math.huge and energy or nil
  }
end

function M.releaseControl()
  if not controlLease then return end
  if controlLease.starter then
    if electrics.values.ignitionLevel==3 then electrics.setIgnitionLevel(2) end
  else
    for _, key in ipairs({"throttle", "steering", "clutch", "brake", "parkingbrake"}) do
      if input.state[key] and input.state[key].source==controlSource then
        input.event(key, (key=="brake" or key=="parkingbrake") and 1 or 0,
          FILTER_DIRECT, nil, nil, nil, controlSource)
      end
    end
  end
  controlLease = nil
end

function M.updateGFX(dt)
  if soundCapture then
    local ticket=soundCapture.ticket
    local ok,err=pcall(sampleSounds,dt)
    if not ok then
      soundCapture=nil
      log("E","beamng_mcp_physics",tostring(err))
      send(ticket,{error=tostring(err):sub(1,512)})
    end
  end
  if not controlLease then return end
  controlLease.elapsed = controlLease.elapsed + dt
  if controlLease.elapsed>=controlLease.duration then M.releaseControl() end
end

local function driver(params)
  local result = {kind="driver", view="live", entries={}, engine_id=obj:getId()}
  if params.operation=="control" then
    for _, key in ipairs({"throttle", "brake", "steering", "clutch", "parkingbrake"}) do
      local allowed = input.allowedInputSources and input.allowedInputSources[key]
      if allowed and not allowed[controlSource] then
        error("vehicle input arbitration rejects MCP control: "..key)
      end
    end
    local main = controller.mainController
    if params.gear~=nil and (not main or not main.shiftToGearIndex) then
      error("gear selector API is unavailable")
    end
    if params.shift_mode~=nil and (not main or not main.setGearboxMode) then
      error("gearbox mode API is unavailable")
    end
    if params.shift_mode then
      main.setGearboxMode(params.shift_mode=="arcade" and "arcade" or "realistic")
    end
    if params.gear~=nil then main.shiftToGearIndex(params.gear) end
    M.releaseControl()
    local values = {
      throttle=params.brake>0.05 and 0 or params.throttle,
      brake=params.brake, steering=params.steering, clutch=params.clutch,
      parkingbrake=params.parking_brake
    }
    for key, value in pairs(values) do
      input.event(key,value,FILTER_DIRECT,nil,nil,nil,controlSource)
    end
    controlLease={elapsed=0,duration=params.duration_seconds}
    result.entries = values
    result.duration_seconds = params.duration_seconds
    result.note = "Inputs expire into braking; later local input takes precedence."
  elseif params.operation=="ignition" then
    if not electrics.setIgnitionLevel then error("ignition API is unavailable") end
    M.releaseControl()
    electrics.setIgnitionLevel(params.level)
    if electrics.values.ignitionLevel~=params.level then error("vehicle rejected ignition level") end
    if params.level==3 then controlLease={elapsed=0,duration=1,starter=true} end
    result.entries.ignitionLevel=electrics.values.ignitionLevel
  elseif params.operation=="drive_mode" then
    local modeController = controller.getController(params.controller_name)
    if not modeController or not modeController.setDriveMode
      or not modeController.getDriveModeData or not modeController.getCurrentDriveModeKey then
      error("declared driveModes controller was not found")
    end
    if not modeController.getDriveModeData(params.mode) then error("drive mode was not declared") end
    modeController.setDriveMode(params.mode)
    if modeController.getCurrentDriveModeKey()~=params.mode then error("drive mode was not selected") end
    result.entries.mode=params.mode
  else error("unsupported driver operation") end
  return result
end

send = function(ticket, result)
  local payload = jsonEncode(result)
  if #payload > 524288 then payload = jsonEncode({error = "physics result exceeds 512 KiB"}) end
  obj:queueGameEngineLua(
    "if extensions.beamng__mcp_bridge then extensions.beamng__mcp_bridge.vehiclePhysicsResult("
      .. serialize(ticket) .. "," .. tostring(obj:getId()) .. "," .. serialize(payload) .. ") end"
  )
end

local function beginSounds(ticket, params)
  if soundCapture then error("a sound capture is already running on this vehicle") end
  if not sounds or type(sounds.getBeamSounds)~="function" then
    error("BeamNG beam-sound debug API is unavailable")
  end
  local sources=sounds.getBeamSounds()
  if type(sources)~="table" then error("BeamNG returned invalid beam-sound data") end
  local beams,emitters={},{}
  for _,source in ipairs(sources) do
    local beam=v.data.beams[source.beam]
    if beam and (not params.part or beam.partOrigin==params.part) then
      local n1,n2=v.data.nodes[beam.id1],v.data.nodes[beam.id2]
      beams[#beams+1]={source=source,entry={
        cid=beam.cid,part=beam.partOrigin,sound_file=beam.soundFile,
        node1=beam.id1,node2=beam.id2,node1_name=n1 and n1.name,node2_name=n2 and n2.name,
        emitter_node=beam.id1,volume_samples=0
      }}
    end
  end
  for name,definition in pairs(v.data.soundscape or {}) do
    local id=type(definition.node)=="number" and definition.node or sounds.refNode
    local node=id and v.data.nodes[id]
    if not params.part or (node and node.partOrigin==params.part) then
      emitters[#emitters+1]={
        name=tostring(name),sound_file=definition.src,node=id,
        node_name=node and node.name,part=node and node.partOrigin,
        activity="configured emitter; playback is not exposed"
      }
    end
  end
  table.sort(emitters,function(a,b) return a.name<b.name end)
  soundCapture={ticket=ticket,params=params,beams=beams,emitters=emitters,
    elapsed=0,frames=0,start=obj:getSimTime()}
end

sampleSounds = function(dt)
  local run=soundCapture
  run.elapsed=run.elapsed+dt
  run.frames=run.frames+1
  for _,item in ipairs(run.beams) do
    local volume=item.source.volume
    if type(volume)=="number" and volume==volume and math.abs(volume)~=math.huge then
      local entry=item.entry
      entry.volume_samples=entry.volume_samples+1
      if not entry.peak_volume or volume>entry.peak_volume then
        entry.peak_volume=volume
        entry.peak_sim_time_seconds=obj:getSimTime()
        local pitch=item.source.pitch
        entry.pitch_at_peak=nil
        if type(pitch)=="number" and pitch==pitch and math.abs(pitch)~=math.huge then
          entry.pitch_at_peak=pitch
        end
      end
    end
  end
  if run.elapsed<2 then return end
  table.sort(run.beams,function(a,b)
    local av,bv=a.entry.peak_volume or -math.huge,b.entry.peak_volume or -math.huge
    if av==bv then return a.entry.cid<b.entry.cid end
    return av>bv
  end)
  local beams,emitters={},{}
  local offset,limit=run.params.offset,run.params.limit
  for i=offset+1,math.min(#run.beams,offset+limit) do
    local entry=run.beams[i].entry
    entry.broken=obj:beamIsBroken(entry.cid)
    beams[#beams+1]=entry
  end
  for i=offset+1,math.min(#run.emitters,offset+limit) do emitters[#emitters+1]=run.emitters[i] end
  soundCapture=nil
  send(run.ticket,{
    kind="sounds",view="live",engine_id=obj:getId(),entries={beams=beams,node_emitters=emitters},
    beam_count=#run.beams,node_emitter_count=#run.emitters,
    next_beam_offset=offset+limit<#run.beams and offset+limit or nil,
    next_emitter_offset=offset+limit<#run.emitters and offset+limit or nil,
    duration_sim_seconds=run.elapsed,start_sim_time_seconds=run.start,frames=run.frames,
    note="Beam volumes are pre-mixer sound parameters, not measured loudness. Node emitters are configured soundscape definitions, not proof of playback. This does not trace every impact, scrape, tire, engine or controller sound. Use vehicle_debug_draw with beam CIDs or emitter node IDs to locate sources."
  })
end

local function beginVibration(ticket, params)
  if vibration then error("a vibration measurement is already running on this vehicle") end
  local nodes, beams = {}, {}
  for _, node in pairs(v.data.nodes) do
    if not params.part or node.partOrigin == params.part then
      nodes[#nodes + 1] = {cid=node.cid, name=node.name, part=node.partOrigin}
    end
  end
  for _, beam in pairs(v.data.beams) do
    if not params.part or beam.partOrigin == params.part then
      beams[#beams + 1] = {
        cid=beam.cid, part=beam.partOrigin, node1=beam.id1, node2=beam.id2
      }
    end
  end
  if #nodes == 0 and #beams == 0 then error("no nodes or beams match the requested part") end
  if (params.sample_rate_hz or 100)>100 and #nodes+#beams>300 then
    error("high-rate vibration is limited to parts with at most 300 nodes and beams")
  end
  enablePhysicsStepHook()
  vibration = {
    ticket=ticket, params=params, nodes=nodes, beams=beams,
    elapsed=0, sinceSample=0, samples=0, measured=0, measuredTime=0,
    minInterval=math.huge, maxInterval=0
  }
end

local function updateSignal(item, x, y, z, alpha, measure)
  if not item.previousX then
    item.previousX, item.previousY, item.previousZ = x, y, z
    item.filteredX, item.filteredY, item.filteredZ, item.sumSquares = 0, 0, 0, 0
    item.squaresX, item.squaresY, item.squaresZ = 0, 0, 0
    item.crossingsX, item.crossingsY, item.crossingsZ = 0, 0, 0
    return
  end
  local fx = alpha * (item.filteredX + x - item.previousX)
  local fy = alpha * (item.filteredY + y - item.previousY)
  local fz = alpha * (item.filteredZ + z - item.previousZ)
  if measure then
    if fx*item.filteredX<0 then item.crossingsX=item.crossingsX+1 end
    if fy*item.filteredY<0 then item.crossingsY=item.crossingsY+1 end
    if fz*item.filteredZ<0 then item.crossingsZ=item.crossingsZ+1 end
    item.squaresX=item.squaresX+fx*fx
    item.squaresY=item.squaresY+fy*fy
    item.squaresZ=item.squaresZ+fz*fz
  end
  item.previousX, item.previousY, item.previousZ = x, y, z
  item.filteredX, item.filteredY, item.filteredZ = fx, fy, fz
  if measure then item.sumSquares = item.sumSquares + fx * fx + fy * fy + fz * fz end
end

local function finishVibration(run)
  local function rank(items)
    local result = {}
    for _, item in ipairs(items) do
      if item.sumSquares and not item.broken then
        result[#result + 1] = {
          cid=item.cid, name=item.name, part=item.part, node1=item.node1, node2=item.node2,
          rms_highpass_m=math.sqrt(item.sumSquares / run.measured),
          rms_axes_m={
            math.sqrt(item.squaresX/run.measured), math.sqrt(item.squaresY/run.measured),
            math.sqrt(item.squaresZ/run.measured)
          },
          zero_crossing_hz={
            item.crossingsX/(2*run.measuredTime), item.crossingsY/(2*run.measuredTime),
            item.crossingsZ/(2*run.measuredTime)
          }
        }
      end
    end
    table.sort(result, function(a, b)
      if a.rms_highpass_m == b.rms_highpass_m then return a.cid < b.cid end
      return a.rms_highpass_m > b.rms_highpass_m
    end)
    while #result > run.params.limit do result[#result] = nil end
    return result
  end
  if run.measured == 0 then error("insufficient physics samples") end
  send(run.ticket, {
    kind="vibration", view="live", engine_id=obj:getId(),
    entries={nodes=rank(run.nodes), beams=rank(run.beams)},
    node_count=#run.nodes, beam_count=#run.beams,
    duration_sim_seconds=run.elapsed, samples=run.samples, measured_samples=run.measured,
    min_sample_interval_seconds=run.minInterval, max_sample_interval_seconds=run.maxInterval,
    highpass_cutoff_hz=2, requested_sample_rate_hz=run.params.sample_rate_hz or 100,
    axes="Nodes: right, forward, up. Beams: length change in first axis.",
    note="Ranks 2 Hz high-pass RMS motion, not proof of instability. Node motion is relative to vehicle orientation; wheel rotation, steering and road inputs can dominate. Beam values are length changes. Frequencies above the sampling Nyquist limit can alias."
  })
end

local function sampleVibration(dt)
  local run = vibration
  if not run then return end
  run.elapsed = run.elapsed + dt
  run.sinceSample = run.sinceSample + dt
  if run.sinceSample < 1/(run.params.sample_rate_hz or 100) then return end
  local interval = run.sinceSample
  run.sinceSample = 0
  run.samples = run.samples + 1
  run.minInterval = math.min(run.minInterval, interval)
  run.maxInterval = math.max(run.maxInterval, interval)
  local measure = run.elapsed >= 0.5 and run.samples > 1
  if measure then
    run.measured = run.measured + 1
    run.measuredTime=run.measuredTime+interval
  end
  local alpha = math.exp(-2 * math.pi * 2 * interval)
  local forward, up = obj:getDirectionVector(), obj:getDirectionVectorUp()
  local right = forward:cross(up)
  for _, node in ipairs(run.nodes) do
    local position = obj:getNodePosition(node.cid)
    updateSignal(node, position:dot(right), position:dot(forward), position:dot(up), alpha, measure)
  end
  for _, beam in ipairs(run.beams) do
    if obj:beamIsBroken(beam.cid) then beam.broken = true
    elseif not beam.broken then
      updateSignal(beam, obj:getBeamLength(beam.cid), 0, 0, alpha, measure)
    end
  end
  if run.elapsed >= 2 then
    vibration = nil
    finishVibration(run)
  end
end

function M.onPhysicsStep(dt)
  if not vibration then return end
  local ticket = vibration.ticket
  local ok, err = pcall(sampleVibration, dt)
  if not ok then
    vibration = nil
    log("E", "beamng_mcp_physics", tostring(err))
    send(ticket, {error=tostring(err):sub(1, 512)})
  end
end

local function vector(value)
  return {value.x, value.y, value.z}
end

local function scalar(value)
  if type(value) == "number" then
    if value ~= value then return "nan" end
    if value == math.huge then return "inf" end
    if value == -math.huge then return "-inf" end
    return value
  end
  if type(value) == "string" then return value:sub(1, 256) end
  if type(value) == "boolean" then return value end
end

local function collect(params)
  if params.kind == "telemetry" then
    local entries, keys = {}, {}
    local missing = {}
    if params.keys then
      for _,key in ipairs(params.keys) do
        if scalar(electrics.values[key])~=nil then keys[#keys+1]=key
        else missing[#missing+1]=key end
      end
    else
      for key, value in pairs(electrics.values) do
        if scalar(value) ~= nil then keys[#keys + 1] = key end
      end
    end
    table.sort(keys)
    for index = params.offset + 1, math.min(#keys, params.offset + params.limit) do
      entries[keys[index]] = scalar(electrics.values[keys[index]])
    end
    return {kind=params.kind, view=params.view, entries=entries, total=#keys,missing_keys=missing,
      next_offset=params.offset + params.limit < #keys and params.offset + params.limit or nil}
  end
  if params.kind == "powertrain" then
    local devices, keys, entries = powertrain.getDevices(), {}, {}
    for key in pairs(devices) do keys[#keys + 1] = key end
    table.sort(keys)
    for index = params.offset + 1, math.min(#keys, params.offset + params.limit) do
      local device, item = devices[keys[index]], {}
      for _, key in ipairs({
        "name", "type", "inputName", "inputIndex", "gearRatio", "gearIndex", "mode",
        "outputAV1", "outputAV2", "outputTorque1", "outputTorque2", "isBroken",
        "isDisabled", "ignitionCoef", "friction", "dynamicFriction"
      }) do item[key] = scalar(device[key]) end
      entries[keys[index]] = item
    end
    return {kind=params.kind, view=params.view, entries=entries, total=#keys,
      next_offset=params.offset + params.limit < #keys and params.offset + params.limit or nil}
  end
  if params.kind == "diagnostics" then
    local groups, total, broken = {}, 0, 0
    for _, beam in pairs(v.data.beams) do
      total = total + 1
      local part = beam.partOrigin or "unknown"
      local group = groups[part] or {beams=0, broken=0, max_abs_debug_deformation=0}
      groups[part] = group
      group.beams = group.beams + 1
      if obj:beamIsBroken(beam.cid) then group.broken = group.broken + 1; broken = broken + 1 end
      group.max_abs_debug_deformation = math.max(
        group.max_abs_debug_deformation, math.abs(obj:getBeamDebugDeformation(beam.cid) - 1))
    end
    local keys, entries = {}, {}
    for key in pairs(groups) do keys[#keys + 1] = key end
    table.sort(keys)
    for index = params.offset + 1, math.min(#keys, params.offset + params.limit) do
      entries[keys[index]] = groups[keys[index]]
    end
    local events = {}
    for index = params.offset + 1, math.min(#breakHistory, params.offset + params.limit) do
      events[#events + 1] = breakHistory[index]
    end
    return {kind=params.kind, view=params.view, entries=entries, beam_count=total,
      broken_beams=broken, total=#keys,
      next_offset=params.offset + params.limit < #keys and params.offset + params.limit or nil,
      beam_break_history={
        events=events, total=breakCount, retained=#breakHistory,
        dropped=breakCount-#breakHistory, broken_before_tracking=brokenBeforeTracking,
        tracking_start_sim_seconds=trackingStart,
        next_offset=params.offset + params.limit < #breakHistory and params.offset + params.limit or nil
      },
      note="Debug deformation is not a damage classification; actuated beams can deform normally."}
  end
  local source = v and v.data and v.data[params.kind]
  if type(source) ~= "table" then error("resolved JBeam data is unavailable") end
  local ids, selected = {}, nil
  if params.ids then
    selected = {}
    for _, id in ipairs(params.ids) do selected[id] = true end
  end
  local total = 0
  for _, item in pairs(source) do
    total = total + 1
    if (not selected or selected[item.cid])
      and (not params.part or item.partOrigin == params.part)
      and (not params.broken_only or obj:beamIsBroken(item.cid)) then
      ids[#ids + 1] = item.cid
    end
  end
  table.sort(ids)
  local entries = {}
  local origin = obj:getPosition()
  for index = params.offset + 1, math.min(#ids, params.offset + params.limit) do
    local id = ids[index]
    local item = source[id]
    local entry = {cid = id, part = item.partOrigin}
    if params.kind == "nodes" then
      entry.name = item.name
      entry.definition_position = vector(item.pos)
      entry.node_weight = scalar(item.nodeWeight)
      if params.view == "live" then
        local relative = obj:getNodePosition(id)
        entry.position_world = vector(origin + relative)
        entry.position_relative_world_axes = vector(relative)
        entry.mass = obj:getNodeMass(id)
      end
    else
      entry.node1, entry.node2 = item.id1, item.id2
      for _, key in ipairs({
        "beamType", "beamSpring", "beamDamp", "beamStrength", "beamDeform",
        "beamPrecompression", "deformGroup", "breakGroup"
      }) do entry[key] = scalar(item[key]) end
      if params.view == "live" then
        entry.broken = obj:beamIsBroken(id)
        entry.length = obj:getBeamLength(id)
        entry.rest_length = obj:getBeamRestLength(id)
        entry.deformation = obj:getBeamDeformation(id)
        entry.debug_deformation_ratio = obj:getBeamDebugDeformation(id) - 1
        entry.stress = scalar(obj:getBeamStress(id))
      end
    end
    entries[tostring(id)] = entry
  end
  return {
    kind = params.kind, view = params.view, engine_id = obj:getId(),
    total = total, matched = #ids, offset = params.offset,
    next_offset = params.offset + params.limit < #ids and params.offset + params.limit or nil,
    entries = entries, definition_source = "resolved v.data (not raw source JBeam)",
    definition_coordinates = "vehicle-local JBeam axes, meters",
    live_coordinates = "world axes, meters"
  }
end

function M.collect(ticket, params)
  local ok, result = pcall(function()
    if params.kind=="driver" then return driver(params) end
    if params.kind=="sounds" then
      beginSounds(ticket,params)
      return nil
    end
    if params.kind == "vibration" then
      beginVibration(ticket, params)
      return nil
    end
    return collect(params)
  end)
  if not ok then
    log("E", "beamng_mcp_physics", tostring(result))
    result = {error = tostring(result):sub(1, 512)}
  end
  if result then send(ticket, result) end
end

return M
