# BeamNG MCP Bridge

BeamNG MCP Bridge connects BeamNG.drive to a separate Model Context Protocol
(MCP) client over an authenticated, local WebSocket. It lets an MCP client
inspect and control parts of a running game through a fixed set of operations.
The MCP client/host configuration is separate and is not included in this mod.

## Features

### Game and vehicle inspection

- Read game telemetry, list vehicles, and check bridge capabilities.
- Read BeamNG performance metrics and recent lines from `beamng.log`.
- Browse vehicle models and configurations; inspect installed parts, tuning,
  powertrain, and live vehicle telemetry.
- Inspect resolved vehicle nodes and beams, including definitions, live
  measurements, broken-beam diagnostics, and break history.
- Capture bounded vibration and beam-sound diagnostics.
- Read Delivery Assist status.

### Vehicle and simulation controls

- Load or save vehicle configurations, apply bounded tuning changes, and run
  configuration tests that can restore the original setup.
- Spawn, remove, recover, teleport, reset, or reload vehicles.
- Read and change camera settings; capture screenshots; draw temporary debug
  overlays; and probe terrain height and drivability.
- Read simulation status and pause, resume, step, or change simulation speed.
- Send short-lived driver inputs, set ignition, and select declared drive modes.
  Driver input expires automatically; later local input takes precedence.
- Reload supported game extensions when safety checks allow it.
- Arm, renew, or disarm a safety lease, and request an emergency stop for one
  vehicle or all vehicles.
- Read and control supported Delivery Assist actions, including its bounded
  tests with goals of 2 or 10.

### Environment and world editing

- List maps and read or change supported weather, time, wind, temperature,
  celestial, traffic, and simulation settings.
- Regenerate weather, synchronize the game clock, and save, load, or reset tire
  marks.
- Load a map in Freeroam.
- List and inspect supported world objects; create supported statics, lights,
  waypoints, and triggers; update or delete bridge-managed objects; and inspect
  trigger events.
- Request a save of the loaded level when persistent map edits are enabled.

## Install and configure

1. Install the mod using your normal BeamNG mod-install method. For an unpacked
   install, keep the folder layout intact under
   `mods/unpacked/beamng_mcp/`.
2. Create a unique, random token for this installation. A 32-byte random value
   is recommended; the bridge rejects the placeholder and requires at least
   16 characters.
3. Replace `token` in `settings/beamng_mcp.json` with that token. Configure the
   separate MCP client to use the same token and port.
4. Restart BeamNG.drive so the bridge reads the updated settings.

On Windows, PowerShell can generate a suitable token:

```powershell
$bytes = New-Object byte[] 32
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($bytes)
[Convert]::ToBase64String($bytes)
$rng.Dispose()
```

The default port is `8765`. The bridge listens on `127.0.0.1` only; it is not
intended to accept connections from other computers. Do not change the bind
address to expose it to a network.

## Safety and privacy

- **Use a private token for each installation.** Anyone who can read the
  settings file can use the credential while the bridge is running. Never
  publish a populated settings file, put a real token in a README, or reuse
  your personal token in a shared copy.
- The packaged settings contain a placeholder, so the bridge stays disabled
  until the recipient configures their own token.
- The bridge uses a typed, allowlisted command surface; it does not accept
  arbitrary client-provided Lua. Authenticated operations can still control
  vehicles, change game state, and read game telemetry and diagnostic log
  lines. Only connect a client you trust.
- Persistent level saving and edits to pre-existing map objects are disabled
  by default. Some operations require explicit confirmation, a stopped
  vehicle, or a short safety lease. These checks reduce risk but do not make
  every action reversible.
- The mod does not include the separate MCP client or configure its permissions.

## Troubleshooting

- **Bridge disabled / token error:** replace `__BEAMNG_MCP_TOKEN__` with a
  random token of at least 16 characters, then restart BeamNG.
- **Client cannot connect:** confirm the MCP client uses the same token and
  port (`8765` by default), and that the bridge has loaded.
- **A feature is unavailable:** some operations depend on the current game
  mode, loaded level, vehicle, BeamNG version, or optional game extensions.
  Check the game log and the bridge's reported capabilities.

## Sharing checklist

- Share this mod with the placeholder token intact.
- Do not include your own populated settings file or MCP client credentials.
- Keep all mod folders and files in their original relative locations.
- Check that any assets or third-party content you bundle may be redistributed.

## License

This repository does not currently include a license. No permission to reuse,
modify, or redistribute the code is granted by making the repository available.
Confirm that you have permission to share any third-party content included
with the mod.
