return function(context)
  local M = {}
  local pendingMap
  local function fail(message) return nil, {code="environment_error", message=message} end
  local function bounded(value, lo, hi)
    return type(value)=="number" and value==value and value>=lo and value<=hi
  end
  local function permission(section)
    if not core_environment or not core_environment.canChange or not core_environment.canChange() then
      return "environment changes are unavailable"
    end
    if not extensions.ui_router_services_navigationContext then
      extensions.load("ui/router/services/navigationContext")
    end
    local nav = extensions.ui_router_services_navigationContext
    if not nav or not nav.getContext then return "environment menu permissions are unavailable" end
    local mode = nav.getContext().mode
    if mode~="freeroam" and mode~="multiplayer" and mode~="freeroamTutorial"
      and settings.getValue("restrictScenarios",true) then return "environment menu is read-only in this mode" end
    local cap = gameplay_discover_firstDrive_capabilities
    if cap and cap.isSessionActive and cap.isSessionActive() then
      if section=="simulation" or not cap.isAllowed or not cap.isAllowed(section) then
        return "environment menu is restricted in this mode"
      end
    end
  end
  local function mutation(params, section, destructive)
    if params.confirm~=true then return "confirm=true is required" end
    local blocked=context.mutationError(destructive)
    if blocked then return blocked end
    if pendingMap then return "a map change is pending" end
    if section then return permission(section) end
  end
  local function validKeys(value, allowed)
    if type(value)~="table" then return false end
    for key in pairs(value) do if not allowed[key] then return false end end
    return true
  end
  local ranges = {
    time={0,1}, dayLength={300,86400}, year={1,9999}, month={1,12}, day={1,31},
    gravity={-280,10}, windSpeed={0,10}, cloudCover={0,3},
    fogDensity={0,50}, fogAtmosphereHeight={1,1000}, numOfDrops={0,1000000}
  }
  local schemas={
    maps={},map_load={level=true,confirm=true},get={},
    set={state=true,confirm=true},action={action=true,value=true,confirm=true},
    celestial={name=true,value=true,confirm=true},traffic={action=true,confirm=true}
  }
  local function environmentState()
    local state=core_environment.getState()
    if type(state)~="table" then error("environment state is unavailable") end
    return state
  end
  function M.call(params)
    local op=params.operation
    if not schemas[op] then return fail("unknown environment operation") end
    for key in pairs(params) do
      if key~="operation" and not schemas[op][key] then return fail("unknown environment parameter") end
    end
    if op=="maps" then
      local result={}
      for _,level in ipairs(core_levels.getList() or {}) do
        if type(level.levelName)=="string" then
          result[#result+1]={id=level.levelName,title=level.title}
        end
      end
      table.sort(result,function(a,b) return a.id<b.id end)
      return {maps=result,current=getCurrentLevelIdentifier()}
    elseif op=="map_load" then
      local err=mutation(params,nil,true)
      if err then return fail(err) end
      if type(params.level)~="string" or #params.level>128
        or not params.level:match("^[%w_][%w_%.%-]*$") then return fail("invalid map identifier") end
      if not core_levels.getLevelByName(params.level) then return fail("map not found") end
      if not freeroam_freeroam or not freeroam_freeroam.startFreeroamByName then return fail("freeroam is unavailable") end
      pendingMap=params.level
      return {scheduled=true,level=params.level,verified=false,
        note="Map loading disconnects the bridge; reconnect and verify the current map."}
    elseif op=="get" then
      if not core_celestial then extensions.load("core/celestial") end
      if not extensions.ui_pause_providers_trafficControls then
        extensions.load("ui/pause/providers/trafficControls")
      end
      local celestial=core_celestial and core_celestial.getState and core_celestial.getState()
      local traffic=extensions.ui_pause_providers_trafficControls
      return {environment=environmentState(), celestial=celestial,
        traffic=traffic and traffic.getData and traffic.getData({editable=false}),
        simulation_scale=be:getSimulationTimeScale(),
        gravity_presets=core_environment.getGravityPresets(),
        simulation_speed_presets=core_environment.getSimSpeedPresets(),
        day_cycle_presets=core_environment.getDayCyclePresets(),
        time_of_day_options=core_environment.getTimeOfDayOptions()}
    elseif op=="set" then
      local err=mutation(params,"weather",false)
      if err then return fail(err) end
      local state=params.state
      local allowed={play=true,groundWind=true,cloudWindDirection=true}
      for key in pairs(ranges) do allowed[key]=true end
      if not validKeys(state,allowed) or next(state)==nil then return fail("invalid or empty environment state") end
      for key,value in pairs(state) do
        local range=ranges[key]
        if range and (not bounded(value,range[1],range[2])
          or ((key=="year" or key=="month" or key=="day") and value%1~=0)) then
          return fail("invalid environment value: "..key)
        end
        if key=="play" and type(value)~="boolean" then return fail("play must be boolean") end
        if key=="groundWind" or key=="cloudWindDirection" then
          if not validKeys(value,{x=true,y=true,z=true}) or not bounded(value.x,-210,210)
            or not bounded(value.y,-210,210) or not bounded(value.z,-210,210) then
            return fail("invalid wind vector")
          end
          local magnitude=math.sqrt(value.x^2+value.y^2+value.z^2)
          if magnitude>(key=="groundWind" and 210 or 1.001) then return fail("wind vector exceeds allowed magnitude") end
        end
      end
      if state.gravity~=nil then
        err=permission("simulation"); if err then return fail(err) end
      end
      local current=environmentState()
      for key in pairs(state) do
        if current[key]==nil then return fail("environment control unavailable: "..key) end
      end
      local y,m,d=state.year or current.year,state.month or current.month,state.day or current.day
      if state.year or state.month or state.day then
        if not (y and m and d) then return fail("current date unavailable") end
        local days={31,(y%4==0 and (y%100~=0 or y%400==0)) and 29 or 28,31,30,31,30,31,31,30,31,30,31}
        if d>days[m] then return fail("invalid calendar date") end
      end
      core_environment.setState(state)
      return {requested=true,environment=environmentState()}
    elseif op=="action" then
      local section=(params.action=="save_tire_marks" or params.action=="load_tire_marks"
        or params.action=="reset_tire_marks" or params.action=="simulation_speed") and "simulation" or "weather"
      local err=mutation(params,section,false)
      if err then return fail(err) end
      local action=params.action
      local actions={regenerate_clouds="regenerateWeatherMap",reset_temperature="resetTemperatureProfile",
        sync_local_time="syncTimeToRealClock",sync_utc_time="syncTimeToRealClockUtc",
        save_tire_marks="saveTireMarks",load_tire_marks="loadTireMarks",reset_tire_marks="resetTireMarks"}
      if action=="temperature" then
        local profile=params.value
        if not validKeys(profile,{averageC=true,minC=true,maxC=true}) or next(profile)==nil then return fail("invalid temperature profile") end
        for _,value in pairs(profile) do if not bounded(value,-50,60) then return fail("temperature must be -50..60 C") end end
        core_environment.setTemperatureProfile(profile)
      elseif action=="simulation_speed" then
        if not bounded(params.value,0.001,1) then return fail("simulation speed must be 0.001..1") end
        be:setSimulationTimeScale(params.value)
      elseif actions[action] and type(core_environment[actions[action]])=="function" then
        if action=="regenerate_clouds" and (not CloudLayer or type(CloudLayer.regenerateWeatherMap)~="function") then return fail("cloud regeneration unavailable") end
        core_environment[actions[action]]()
      else return fail("unsupported environment action") end
      return {requested=true,environment=environmentState(),simulation_scale=be:getSimulationTimeScale()}
    elseif op=="celestial" then
      local err=mutation(params,"weather",false)
      if err then return fail(err) end
      if not core_celestial then extensions.load("core/celestial") end
      local celestial=core_celestial
      if not celestial or not celestial.getState then return fail("celestial controls unavailable") end
      local snapshot=celestial.getState()
      if not snapshot.display or not snapshot.display.hasSky then return fail("sky is unavailable") end
      if params.name=="northOffsetDeg" then
        if not bounded(params.value,-180,180) then return fail("north offset must be -180..180") end
        celestial.setNorthOffset(params.value)
      elseif params.name=="meteorRatePreset" then
        if not ({default=true,low=true,moderate=true,high=true})[params.value] then return fail("invalid meteor preset") end
        celestial.setMeteorRatePreset(params.value)
      elseif ({constellationLines=true,constellationLabels=true,horizonGrid=true,
        equatorialGrid=true,meridianGrid=true,moonGrid=true})[params.name] then
        if type(params.value)~="boolean" then return fail("display option must be boolean") end
        celestial.setDisplayOption(params.name,params.value)
      else return fail("unknown celestial option") end
      return {requested=true,celestial=celestial.getState()}
    elseif op=="traffic" then
      local err=mutation(params,"traffic",false)
      if err then return fail(err) end
      if not extensions.ui_pause_providers_trafficControls then
        extensions.load("ui/pause/providers/trafficControls")
      end
      local provider=extensions.ui_pause_providers_trafficControls
      if not provider then return fail("traffic menu controls unavailable") end
      local data=provider.getData({editable=true})
      for _,group in ipairs({data.actions.controls,data.actions.spawn}) do
        for _,action in ipairs(group) do
          if action.action==params.action then
            if action.disabled then return fail("traffic action is disabled") end
            if not provider.executeTrafficControlAction(action.buttonId,{action=action.action}) then
              return fail("traffic action was rejected")
            end
            return {requested=true,traffic=provider.getData({editable=true})}
          end
        end
      end
      return fail("unknown traffic action")
    end
    return fail("unknown environment operation")
  end
  function M.update()
    if not pendingMap then return end
    local level=pendingMap
    pendingMap=nil
    local blocked=context.mutationError(true)
    if blocked then log("E","beamng_mcp","Cancelled map change: "..blocked); return end
    if not freeroam_freeroam.startFreeroamByName(level) then
      log("E","beamng_mcp","Map change failed: "..level)
    end
  end
  return M
end
