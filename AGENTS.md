# Agent notes: BeamNG MCP vehicle diagnostics

Use these notes when diagnosing shaking, inspecting resolved JBeam physics, or
running controlled vehicle comparisons through this mod. Discover the available
MCP tool schemas before calling them; do not assume another installation has the
same tools or arguments.

## Start with facts

- Read `vehicle_state`, `vehicle_parts_read`, `vehicle_tuning_read`,
  `vehicle_powertrain_read`, and `vehicle_diagnostics` before changing anything.
  Record the configuration, installed parts, tuning, drive modes, and damage.
- Use `vehicle_physics_read` with `kind="nodes"` or `"beams"` and
  `view="definitions"` to inspect resolved `v.data`, not just raw JBeam.
  Resolved masses, springs, damping, and part ownership can differ from a source
  file because other parts and tuning modify them.
- Resolve beam endpoints to node names. CIDs and engine IDs are runtime-local;
  reacquire them after reloads or vehicle replacement. Compare named endpoints
  and part ownership, not remembered numeric IDs.
- Save exact originals outside the game's mod discovery paths before editing.
  A requested configuration save or reload is not proof it succeeded.
  Verify the saved file or the newly resolved values.

## Vibration sampling

`vehicle_vibration_read` samples two simulation seconds, discards approximately
the first 0.5 seconds from RMS measurement, and applies a 2 Hz high-pass filter.

```json
{
  "vehicle_id": "thePlayer",
  "part": "miramar_steering_4link",
  "sample_rate_hz": 2000,
  "limit": 50
}
```

- Start with the default 100 Hz whole-vehicle survey, then inspect suspect parts
  at 500, 1000, or 2000 Hz. Rates above 100 Hz require a part filter and allow at
  most 300 combined nodes and beams. Filtering limits measurement load.
- The public vibration tool returns up to 50 ranked nodes and 50 ranked beams.
  It does not accept CID or offset filters. General node/beam inspection can
  use CID filters and pagination; vibration sampling cannot.
- `entries.nodes` and `entries.beams` are descending RMS rankings.
  `rms_highpass_m` and `rms_axes_m` are meters; multiply by 1000 for millimeters.
  Node axes are right/forward/up relative to vehicle orientation. Beam motion is
  length change, stored in the first axis. Broken beams are excluded.
- Check `samples`, `measured_samples`, and actual minimum/maximum sample
  intervals. Paused or slowed simulation can time out. Keep time scale equal
  across comparisons, preferably 1.
- `zero_crossing_hz` is an estimate, not an FFT or proof of a physical mode.
  Wheel rotation, road inputs, steering movement, and suspension travel can
  produce large normal readings. Tiny signals can have high noise-driven
  crossing counts.
- Low-rate sampling can hide fast motion through aliasing. In the observed
  2000 Hz capture, large beam-length changes reversing every 0.0005-second
  physics step produced estimates near 1000 Hz. Investigate numerical
  instability when this is synchronized and persistent, rather than treating
  it as an ordinary shock-damping problem.
- Absence from a truncated ranking does not mean zero motion. For a known,
  unbroken beam in the sampled part, the last returned RMS supplies an upper
  bound if that beam ranks below the list. Label this as a bound, not an exact
  measurement, and verify identities and ranking length.

## Sound source diagnostics

- `vehicle_sound_read` captures two simulation seconds of BeamNG's beam-sound
  debug parameters, ranked by peak volume, with part and page filters.
- Use named endpoints and sound files to identify a creak/clunk candidate;
  volumes are pre-mixer parameters, not recorded audio or perceived loudness.
- Configured soundscape node emitters are listed separately, without claiming
  playback. Impact, scrape, engine, tire and controller sounds are not all traced.
- Highlight returned beam CIDs or emitter node IDs with `vehicle_debug_draw`.
  A new page starts a new capture. Do not overlap result-ticket requests.

## Safe automated vehicle comparisons

Retail driving can use the Lua-backed tools even when BeamNGpy is disconnected.
Do not relaunch the game merely to obtain a BeamNGpy connection.

- Once the user authorizes controlled testing, automate these bounded phases
  rather than asking them to operate every pedal or mode. That authorization
  does not permit overriding safety gates or expanding the test's scope.
- `vehicle_control` receives a `command` object with a 0.1-5 second
  `duration_seconds` lease (default 1). Retail requires `is_adas=true`.
  Expiry/disconnect neutralizes owned inputs and applies brakes; later local
  input takes precedence. A successful command only confirms submission,
  not actual acceleration or gearbox engagement.
- Brake above 0.05 suppresses throttle. Set brake to zero explicitly for a
  driving phase. Control uses a dedicated input source; never bypass a rejected
  input-source restriction or an autonomy/assist/ownership safety gate.
- `vehicle_ignition_set` uses level 0 off, 1 accessories, 2 run, and 3 starter.
  The starter is bounded to one second and returns to run.
- `vehicle_drive_mode_set` selects a declared mode on a named controller.
  Discover controller names and mode keys from the vehicle's definitions;
  do not invent them. The Miramar example used `transfercaseControl` with
  `2hi`, `4hi`, and `4lo`; these are not universal names.
- Stop before ignition, drive-mode, or reload operations. Poll GE
  `vehicle_state.speed_mps` instead of relying on a fixed sleep or a vibrating
  individual node's velocity.
- A vibration capture and a driver/result request cannot be outstanding
  concurrently on the same peer. Issue a bounded control command, await its
  result, capture vibration, then issue braking. Do not launch parallel
  driver and sampler calls for the same vehicle.
- The sampler runs in simulation time, while a GE control deadline also runs in
  real time. Choose a lease with margin for a two-second capture and request
  overhead without exceeding five seconds. Do not extend or bypass limits to
  accommodate a paused or heavily slowed simulation.
- Verify RPM and ignition before every acceleration run. Stopping in gear can
  stall the engine and invalidate the next comparison.
- `gear` is a vehicle-dependent selector index, not universally a physical
  gear. The realistic shift-mode variants map to the engine's realistic
  behavior; `realistic_manual_auto_clutch` does not independently enable an
  auto-clutch setting. Inspect the actual gearbox and verify `gearIndex`.
- In the manual Miramar test, selecting arcade plus first gear left the car in
  neutral. A valid sequence held brake and clutch, selected first gear in
  realistic mode, polled for `gearIndex=1`, then released clutch and brake and
  applied throttle. Verify this sequence on each vehicle rather than assuming
  it works for every gearbox.

An example bounded drive command, **after** verifying manual first gear:

```json
{
  "command": {
    "vehicle_id": "thePlayer",
    "throttle": 1,
    "brake": 0,
    "clutch": 0,
    "steering": 0,
    "is_adas": true,
    "duration_seconds": 3.5
  }
}
```

## Prove a repair, not just a reset

1. Capture the active fault before resetting. Record motion, damage, RPM,
   speed, and resolved structural settings.
2. Trace the largest changing beams into the connected structure. Consider
   combined stiffness, damping, node masses, geometry, torsion constraints,
   and collisions. A stock donor setting is not proof of stability after a
   port changes its surrounding structure.
3. Make one small, reversible change. Do not tune unrelated tires, shocks, or
   differential settings merely because they are plausible causes.
4. Reload while stopped and verify the changed values in resolved physics.
5. Reproduce the original excitation. Reloading alone may clear the fault
   temporarily: a quiet stationary capture is not sufficient proof.
6. Compare the same named beams under verified acceleration, then after
   stopping without resetting. Include engine-off residual measurements.
   Confirm ignition is off and RPM is near zero with a stated tolerance;
   floating-point RPM need not equal exactly zero.
7. Restore the original setting and repeat the excitation when needed to
   distinguish the repair from a reload effect. Retain only verified changes.
8. Check damage and logs, restore intended setup where possible, and leave the
   vehicle safely stopped/braked. Report what was measured and any limitations.

### Verified Miramar example, not a universal tuning prescription

Heavy acceleration excited persistent alternating-step motion in the front
crossmember and steering-box attachment beams. Engine-off captures retained it.
Increasing ordinary rebound and changing front link length had not fixed it.
Restoring the original crossmember stiffness and driving again reproduced it,
even though the freshly reloaded stationary car initially looked quiet.

Only the front crossmember group's `beamSpring` was changed from 11280940 to
8000940; its damping, geometry, and strength settings were left unchanged.
The rear suspension and steering settings did not need modification.
Verified full-throttle 2H/4H runs reached roughly 12-14 m/s:

- Steering-mount beam RMS fell from about 1.53 mm during the original 4H run to
  about 0.022-0.027 mm during repaired runs.
- After stopping without a reset, repaired steering-mount beam RMS was below
  0.00024 mm instead of persistent roughly 2.07 mm motion.
- Crossmember beam RMS had an upper bound of 0.022 mm during the repaired front
  capture, and no broken beams were reported.

General lesson: validate the coupled structure and reproduce the excitation.
Do not apply 8000940 indiscriminately to other vehicles.

## Maintaining the integration

- `vehicle_diagnostics` reports `beam_break_history` in callback order, with
  simulation-time timestamps and endpoint names. Tracking starts on attachment
  and resets with the vehicle; pre-existing breaks cannot be reconstructed.
  The first 10,000 events are retained. Page them with the diagnostics offset
  and limit, using the history's own `next_offset`. Empty event pages are `{}`
  due to BeamNG's JSON serializer; non-empty pages are arrays.
- Python registration/models, GE `vehicleTools.lua`, vehicle `physics.lua`,
  and bridge handlers must agree. GE queues fixed vehicle collector operations
  and polls owned result tickets; do not add arbitrary client-supplied Lua.
- Physics and driver operations share the result-ticket path. Pending requests
  and control leases are peer-owned; keep expiry, disconnect cleanup, and
  active-control reload/autonomy guards when extending tools.
- Updating Python files or reloading Lua does not refresh an already connected
  MCP session's tool schemas. Reconnect/restart the MCP connection if new tools
  or parameters are missing. Recheck the loaded collector after Lua changes.
- For local integration development, the existing authenticated `Runtime`
  client can validate newly registered operations before session schemas
  refresh. Use `vehicle_physics_read(VehiclePhysicsQuery(...))` for sampling
  and wrap `vehicle_driver_call(...)` in `while_autonomy_inactive(...)` for
  mutations, with validated `VehicleControl` parameters for inputs. Load
  existing settings without exposing tokens and close `runtime.lua` in a
  `finally` block. Do not shut down another session's shared autonomy state.
- Source assets, the installed Python package, and the live unpacked mod can
  differ. A live bridge may contain custom handlers absent from source.
  Inspect and patch surgically; never copy a stock bridge over a customized
  live bridge or run a force reinstall merely to deploy these notes.
- This file's source-asset copy and deployed mod-root copy should stay aligned.
  The installer copies the asset tree; rebuild/redeploy through the normal
  approved workflow when distributing it. Documentation-only edits do not
  require restarting the game.
- For related code changes, run the focused regression suite from the source
  root against the edited source package:
  `python -m unittest discover -s tests -p test_drive_vehicle_tools.py -v`.
  Run existing Ruff and strict mypy checks for changed Python files, and validate
  affected Lua files with the existing Lua test/compile harness.
