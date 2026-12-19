Relevant documentation and help pages:
- https://learn.microsoft.com/en-us/windows/win32/direct3dhlsl/dx-graphics-hlsl
- https://developer.valvesoftware.com/wiki/Shader_Authoring
- https://wiki.facepunch.com/gmod/custom_shaders
- https://wiki.facepunch.com/gmod/Shaders/screenspace_general
- https://wiki.facepunch.com/gmod/Shaders/screenspace_general_8tex
- https://github.com/meetric1/gmod_shader_guide

## General facts

- Every effect draws through `screenspace_general` (or `_8tex`) with a custom `$pixshader` and sometimes `$vertexshader`.
- Gmod keeps the first shader it loaded under a certain name, so if you recompiled a shader with the same name, you need a restart. (This is also valid for the server e.g you need to reboot, not restart!).
- `shader_to_gma` packs `shaders/fxc` into a GMA, sends it to clients when they spawn and mounts it. (`ShaderMounted` is called at that point if you need that).
- The native builds of Linux and MacOS use `ToGL` (https://github.com/valvesoftware/togl), which crashes the game on `tex3Dlod` and on a `cmp` that writes `DEPTH0` (it emits invalid GLSL). `shader_to_gma` adds a `<name>_togl_<ps30/vs30>` copy of each shader that has them and those clients use it instead: `texldl` on volume samplers becomes `texld` (the volumes have no mips, so it samples the same), and the depth `cmp` writes a spare temp that is then moved into `oDepth`. Shaders with other instructions ToGL rejects are left off on those builds. Only the `x86-64` branch's ToGL is supported: the main and `dev` branch builds reject `ddx`/`ddy`, compare branches and loops, so native clients on those branches get no shaders.
- Shaders start with `shaderpack.WhenMounted`, this waits for every `.vcs` needed.

## Compiling

`./compile.sh [-s] GMOD_DIR name [name ...] -- COMPILER_COMMAND...` compiles `shaders/<name>.hlsl` into `GMOD_DIR/garrysmod/shaders/fxc/<name>.vcs`.
- `GMOD_DIR` is the GarrysMod install folder.
- After `--`, put the command you use to run ShaderCompile, e.g. `-- ShaderCompile.exe` or `-- wine /path/to/ShaderCompile.exe`.
- `-s` writes `<name>_<unix>.vcs` instead, so we can mount a new version of the same shader with a timestamp.

On Windows, use `compile.ps1`:
```powershell
.\compile.ps1 -GmodDir "C:\path\to\GarrysMod" -Names borealis_ssao_ps30,borealis_sky_ps30 -Compiler "C:\path\to\ShaderCompile.exe"
```
Add `-Stamp` for the timestamped name.

> I recommend using [autoshader](https://github.com/Earu/gm_autoshader) for iterating quickly between shader versions, it can get quite tedious otherwise.

CI compiles every shader with [gm_shadercompat](https://github.com/Earu/gm_shadercompat) on a GitHub Windows runner. Sources and `shaders/fxc` are checked as ToGL copies (`--patch-togl` does the same patch as `shader_to_gma`), and their GLSL is compiled with glslang. VTFs in a format ToGL loads wrong get a warning. Each source is also built without debug info and compared with its `shaders/fxc` copy (`--verify`), so a `.hlsl` committed without its rebuilt `.vcs` fails. A compile error fails the run, a shader ToGL can't translate only adds a warning.

## Core

### sh_shaderpack

- `borealis_enabled 1` is the main convar and will override every `borealis_*` cvar.
- `shaderpack.Toggle(id, convar, shaders, start, stop)` makes a cvar to start/stop and returns the apply function.
- `shaderpack.PostProcess(name, entry)` adds a Post Process tab entry whose tick box shows off and locks while `borealis_enabled` is 0.
- `shaderpack.MigrateConVars()` copies saved values from the old `cl_*` names once per client, tracked by the `borealis_convars_renamed` cookie.
- `shaderpack.AfterWorld(id, fn)` runs `fn` after `InitPostEntity`. The shader GMA stays mounted over different sessions, so shaders would otherwise start before the map loads in.
- `shaderpack.UsableRT` whether a render target is real:tm:.
> During map load the engine creates a 32x32 error texture that makes `IsError()` false, and a material bound to it keeps that forever, not good.
- `shaderpack.ViewAllowed()` gates every draw hook. The main view has no render target. Views that addons render into a texture (scopes, mirrors) are secondary: allowed while `borealis_secondary_views` is 1, one per frame, and only when the view lies inside its target (ARC9 draws a centred square into a full-screen target). Water reflection, refraction and `_rt_Camera` views are always skipped.
- `shaderpack.ViewKey()`, `ViewSize()` and `SizedRT(name, w, h, ...)` key caches and size targets per view. In a secondary view use `render.GetViewSetup(true)`: without the argument it returns the player's main view.
- `ViewRect()` is the view's x, y, w, h inside its target, `TargetSize()` the target's size. Targets sampled at the quad's clip position are `ViewSize()`. Targets sampled at `VPOS` (sky wall, snow flashlight) are `TargetSize()` and drawn with `render.PushRenderTarget(rt, shaderpack.ViewRect())`, because `VPOS` includes the view's offset.
- Inside a view, `render.DrawScreenQuad` spans the whole target, not the viewport. Sky passes drawn with it take their rays from `shaderpack.ScreenQuadRays()`, which widens and shifts them so the part inside the viewport is right. A view that is off-centre vertically still gets a slightly tilted sky.
- Post-process passes (grade, sharpening, sun shafts, sky tint) stay main-view only: the main frame already covers the scope lens or mirror.

### sh_depthslices

Shared depth for full-screen composites.

- The engine depth pass (`render.GetResolvedFullFrameDepth`) is R32F, view z / 4000 (4000 is a source engine constant here). Sky is 1.0. It only has what the engine draws e.g PAC3, grass, clientside Lua geometry, etc... are missing.
- The slice capture draws 32 log-spaced quads from 16 to 8000 units (`SLICE_RATIO` in `include/slices.hlsl`) that write slice codes into frame alpha, so Lua-drawn geometry gets a coarse depth. Shaders take the nearest of the two. The capture runs once per view, whoever asks first pays for it. Water writes exact depth into alpha as codes 64 and above.
> This is expensive, so make sure you need it before using it.
- `AddEffect(name, order, draw, refog, needsDepth)`: order is a distance, lower draws first and is farther.
- Effects must leave frame alpha alone, or the next effect reads their output as slice codes. Use `KeepAlpha` / `Composite`.
- `Depth()` and `Frame()` return the textures a composite samples. In a secondary view the engine writes depth into the full-frame depth texture at the view's own position in its target, and `render.UpdateScreenEffectTexture` does not copy the view, so both return view-sized copies cropped to `ViewRect()` (`borealis_viewcopy_ps30`). `CopyView(target)` does the same crop for any copy of the current target.
- Some addons render into targets without alpha (ARC9's `arc9_optic_main` is RGB888), which reads back as 255, the code fog and clouds skip. Each target name is tested once. Without alpha the slice capture and refog are skipped and the frame copy's alpha is set to 254, which means "engine depth only".
- Mirrors push a custom clip plane through the mirror before `render.RenderView` (`sent_mirror`). Full-view quads sit just in front of the camera, on the clipped side, so the slice capture, alpha fill, composites and vclouds sky mask draw with `render.EnableClipping(false)`. The plane also clips screen quads, depending on the mirror's orientation to the view (it is tested against their identity-matrix positions), which left the depth copy stale in one direction. Every screen quad goes through `shaderpack.DrawScreenQuad`, which turns clipping off around `render.DrawScreenQuad`.
- `NeedsDepthPass` takes the first non-nil return, so one addon returning `false` (FAS2 does) cancels the depth pass and leaves a stale depth texture. Every 5 seconds other addons' `NeedsDepthPass` hooks get wrapped so `false` becomes `nil`.
- Refog: glow render modes draw after `PostDrawTranslucentRenderables`. In `PreDrawViewModels` the frame is recaptured, changed pixels are marked in the stencil with a depth marker (`borealis_depthmark_ps30`), and refog effects draw again over them. Most of its cost is the second slice capture.

### sh_cover

A map of where there is open sky. It works with props and whatnot within a short radius ~750units, but further is only map geometry.

- Span map: the server bakes the BSP's world faces into 1024x1024 columns of 32 units, up to 4 sky-open height spans per column (RGBA16 VTF, `include/cover_spans.hlsl`). It sends the compressed span map through `fatdl` or the `net` library, clients cache the VTF under `data/shaderpack/cover`. Nodraw brushes and static props are not included in it.
- ToGL loads RGBA16 VTFs as black, so non-Windows clients write the same bytes as a double-width RGBA8888 VTF (`<key>_rgba8.vtf`) and `borealis_spanpack_ps30` packs it into an RGBA16 render target once.
- `cover.SkyLevel()` gives the floor of the outdoor level the eye is in. Typically volumetric clouds and auroras use it to set their height in the map.
- Cover window: a 64x64 grid of 24-unit columns around the eye, traced with `MASK_SOLID` (props included, players filtered). Each column stores where rain stops: a roof, the water surface over a lake bed, the ground, or the top of the world when the sky is blocked. Columns are retraced when the eye moves 80 units in z and continuously at a low rate, so props built later count. Used by rain, ripples, wetness and fog. `cover.Listen` notifies consumers per column.

### bspdata

BSP parser shared by borealis and tod, `require("bspdata")` then the `bspdata` global (`lua/includes/modules/bspdata.lua`).

### cl_depth_hacks

Detection of things that are drawing into the translucent pass even though they are opaque or mostly opaque.

- See-through materials (wireframe, additive, translucent) get render mode 4 so they stop writing a fake depth over the sky.
- Depth plans for entities that break the depth pass: `GetRenderMesh` entities, PAC3's `RenderOverride` (wrapped), prop2mesh, `render.MaterialOverride` leaks. Submaterials with `$no_draw` stay out of the plan: mg_base sights carry an invisible `stencil_outline` mesh that otherwise wrote solid depth over the sight window. See-through submaterials drawn while stencil is on also draw stencil only (no colour, no depth, the material's own culling, fill mode and alpha test) before the depth plan: mg_base scopes cut their lens hole with a translucent lens mesh, which otherwise wrote no stencil in the depth pass, so the scope body wrote near depth over the lens.
- The engine draws the viewmodel into the depth pass even for `render.RenderView` calls with `drawviewmodel = false`, so a scope view had its own scope tube in depth. The viewmodel is skipped in the depth pass of any view other than the player's. The main view keeps it because Bokeh DOF reads it afterwards.
- Alpha-tested brush entities get a proxy followed by a state-reset quad, since they corrupt later draws without a base texture. (fixed in https://github.com/Facepunch/garrysmod-issues/issues/7095, should probably remove next gmod update).
- WireGPU and lua screens get depth.
- World and model materials flagged `$translucent` that are really cutouts are switched to alpha test by measuring texture alpha, cached in `data/shaderpack/opacity`.

### sh_wind

`shaderpack.wind`, shared so the server pushes with the same wind: fixed heading of 20 degrees, wind blows toward it. `Strength()` is a wall-clock breeze (0.15 to 0.45), pulled to 0.5 by light rain or snow and 1.5 by a thunderstorm or blizzard, cut by fog. The heading cannot change at runtime: clouds and fog animate as `position - wind * time`, and the grass vertex shader has it hardcoded (`WIND_DIR` in `include/grass_vs.hlsl`). Used by grass, seagrass, kelp, rain, snow, leaves, clouds and fog.

### halo

`lua/includes/modules/halo.lua` replaces GMod's halo library, same API (`halo.Add`, `halo.Render`, `halo.RenderedEntity`, `PreDrawHalos`).

- Entities are drawn through their own path: `RenderOverride`, `ENT:Draw` / `DrawTranslucent`, `SWEP:DrawWorldModel`, PAC3 parts, clientside and bonemerged children (prop2mesh meshes, held weapons). Stock halo only called `DrawModel`, so those were missing. Entities checking `halo.RenderedEntity() == self` can still draw a plain model.
- Each group gets a stencil id, the ids become codes 230 to 255 in frame alpha (an 8x MSAA edge blend tops out at 223, so it never reads as a group), then `borealis_halo_rows_ps30` and `borealis_halo_ps30` draw a crisp outline from an exact distance, `max(blurx, blury)` pixels wide (max 15). Up to 6 groups per pass. Frame RGB is never copied or restored.
- Passes are scissored to the screen rect of the drawn entities' render bounds, full screen when a corner is behind the camera or PAC3 is involved. Content drawn outside an entity's render bounds gets no outline.
- Without the shaders (ToGL rejected them, `borealis_enabled 0`) it falls back to the stock blur glow, still with the new entity drawing.
- `core/sv_halo` registers the shaders. The loader keeps `sv_` files on the server and `cl_` files on the client.

### cl_chunks

Shared lifecycle for world-grid effects: request within a radius, build queue (nearest first, chunks behind the eye last), frustum culling, eviction, pause and teardown. All grids share one adaptive build budget (4 to 8 ms per frame), so adding a grid cannot stack another budget on the frame. One grid loads at a time.

`chunks.Grid({ name, size, radius, pad, cacheLimit, load, build, destroy, failed })` returns a grid with `Start`, `Stop`, `SetPaused` and `Visible(chunks.View())`. `load` and `build(ch)` run in coroutines and call `chunks.YieldIfOverBudget()` in their loops. `build` sets `ch.cz` and `ch.radius` and returns a cost, 0 for an empty chunk. Finish `mesh.Begin` before calling `YieldIfOverBudget`. The effect keeps its materials, draw calls and finer occlusion.

### sh_trails

`shaderpack.trails`: the ground contact map shared by snow and grass.

- A 1024² RGBA16F window of 2048 units around the eye, addressed toroidally (`frac(x, -y) / 2048`), so recentring only clears the strips that enter.
- Entities whose bottom is near the brush ground under them (any `.mdl` entity, players, and their children) are drawn from above with an ortho camera into a stamp RT (Arkham Origins' capture), once per slice height with a clip plane at that height, with a MAX blend.
- Ground: five brush-only traces from the top of the entity's AABB (centre and four corners inset to 35%) are fitted to a plane, and the slice clip planes are tilted to it, so a prop lying on a slope is measured from the slope under it. A fit steeper than 50° falls back to a flat plane at the centre hit. `borealis_trailstamp_ps30` blurs the stamps into the trail map, also with a MAX blend.
- `trails.Use(id, user)` registers a consumer, `nil` removes it. The map runs while there is at least one. `user` is `{ channel, slices, live, recover, accept }`: the channel it owns (1 = R, 2 = G), its slice heights ascending, whether the channel is live, a function giving the refill per second for a trail channel, and `accept(groundTrace, x, y, groundZ, cache)` to skip entities. With slices `s1..sn`, geometry between `s(k-1)` and `sk` writes `1 - s(k-1) / sn`, so a texel holds the clearance under the lowest thing above it.
- Trail channels keep prints and refill: once a second they are decremented with a reverse-subtract blend, never resampled, so prints cannot drift. Surface colours are sRGB-decoded before blending, so the decrement is picked through `ToLinear`. Stationary entities are restamped once a second.
- Live channels hold where things are now. Each tracked entity keeps its stamp until it moves or goes away, then its old rect is cleared in the live channels (reverse subtract then MAX with 0, which leaves the others alone) and every live entity overlapping it is restamped in the same frame. `OnEntityCreated` forces a new entity search, so new props count on their first frame instead of within 0.25 s.
- Prints only exist inside the window and only for entities in your PVS. `ents.FindInBox` does not return clientside models, so they are never stamped.
- The local player is stamped in first person by returning true from `ShouldDrawLocalPlayer` during the capture. The engine caches that answer until the next draw of the player, so `LocalPlayer():ShouldDrawLocalPlayer()` would read true for the rest of `PreRender` (ARC9 then skips its scope). After the capture the player is drawn once more, inside `cam.Start3D`, which draws nothing in first person and resets the cache. `sh_wakes` does the same.

### cl_skywall

Sky faces write no depth, so anything drawn after the world shows through them. Once per frame the world's sky faces are drawn into a screen-size RGBA16F target with its own depth buffer, as view depth / 4000 (`borealis_waterdepth_ps30`). Snow, grass, seagrass, kelp and water sample it at `VPOS` (`include/skywall.hlsl`) and discard pixels behind a sky face. `skywall.Texture()` renders it on the first call of a frame and returns `vgui/black` (no clipping) inside another render target. `skywall.InvSize()` gives the texel size the shaders need.

### cl_bench

`borealis_shaderpack_bench` Needs `fps_max 0` and vsync off. Literally the benchmark of the shaderpack. For each weather, time of day and view it measures the whole frame, then wraps every Borealis and tod hook, depth slice effect and skybox hook and times each one alone, with the GPU drained before and after (4x4 `render.CapturePixels`). Nested calls are subtracted from their caller and the slice capture gets its own row. The engine depth pass fires no Lua hook and is not counted. State is published on `shaderpack.bench` with the `BorealisBench` hook; `menu/cl_bench_hud.lua` shows progress, refusals and results on a monitor at the top of the screen, and its Copy key puts the text table on the clipboard. The screen shader stays off while measuring.

### Menu

`borealis_menu`, or the Borealis icon in the context menu. Tabs: status (time, weather forecast, season), effects (every `borealis_*` convar and the benchmark), world (`sv_tod_enabled`, `sv_tod_day_length`, `sv_borealis_wind_push`, `sv_borealis_ice`, `sv_borealis_ice_slippery`, `sv_borealis_ice_breakable`, `sv_borealis_ice_break_rate`, set by admins through `sv_menu`, read-only for others) and credits (`lua/borealis/menu/cl_credits.lua`, SteamID64 or `STEAM_` ids). Admins get time, weather and season overrides, sent to `sv_menu` and applied through `tod.SetTime`, `tod.ForceWeather` and `tod.ForceSeason`.
- The window is a CRT monitor: Lua draws the casing, the tab keys and the LEDs, and the screen text types out on each tab change.
- `borealis_menu_ps30` post-processes the screen only, after Derma paints it: tube curvature inside a square frame, phosphor glow (12 taps), aberration, scanlines, a glass sheen and the power on/off collapse. Curvature moves edge content by up to 6 px, so hit areas there are slightly off.
- The vertical BOREALIS title stands outside the window, white with a black drop shadow, sized at font build to the window's height. Nine Circles is already at its heaviest: fake bold closes its counters.
- Fonts in `resource/fonts`: Nine Circles (title), Audiowide (casing) and VT323 (screen), all SIL OFL, licence in `fonts-OFL.txt`. GMod loads new fonts only at startup.

## tod

Time of day, weather and season, the `tod` global.
`lua/autorun/tod.lua` is not tied to the borealis shaderpack and just works without borealis enabled or present.
- `sv_tod`: 0 manual, 1 realtime on the server's clock (its UTC offset is sent to clients), 2 demo (a day every 20 seconds). `settod <hour|demo|realtime>`, or `!tod` and `!weather` with aowl.
- Day cycle: hour-stamped keys in `lua/tod/default_cycle.lua` (`tod.SetConfigCycle`), sampled on a monotone cubic by `tod.SampleCycle`. `tod.AlignSunToLight` places the sun from the light level. Keys drive the skypaint, engine fog, shadows, the world light style (`tod.MultToLightEnv`, 98 to 127) and the `grade_*` values of `sh_grade`.
- Weather: one weather per hour slot, picked from a hash of the slot so every machine agrees, ramped over 10 minutes. `tod.AddOverrideConfig(name, config, probability, curve, options)` for rain and snow, `tod.AddFogConfig` for fog. `tod.GetWeather(name)` gives 0 to 1, `tod.force_weather` overrides it, `tod.ForceWeather(name, reason, intensity)` sets it on the server and every client (nil goes back to the schedule). `tod.SetVolumetricFog` hands a weather's fog to `borealis_fog`.
  - Intensity: each slot also rolls 0 to 1 from a second hash (`tod.GetSlotIntensity`, `tod.GetWeatherIntensity`, eased across the ramp when two slots of the same weather meet). Rain goes from light rain under broken cloud to a thunderstorm, snow from plain snowfall to a blizzard. `options.heavy` is the config at full strength (`config` is intensity 0, same keys), `options.full` the intensity where full strength starts (0.65 for both: thunder and the thunderstorm, the blizzard), `options.skew` raises the roll to a power (unused, so a rain hour's thunderstorm is a winter blizzard), `options.grades` names the steps for `tod.GetWeatherLabel`, which the menu forecast and `!weather` show. `tod.force_intensity` pins it, nil follows the slot. Clients read `tod.rain.intensity` and `tod.snow.intensity`, and `strength` (`tod.GetWeatherStrength`, intensity / full capped at 1) for the visuals.
- Seasons: `tod.GetSeason()` is winter from December to February, autumn in October and November, summer otherwise. `tod.ForceSeason(season)` (winter, autumn, summer, or empty for the calendar) forces one on the next map load, saved to `data/tod/season.txt` on the server. The menu's season override asks whether to reload the map now with `changelevel` or wait for the next map load. Clients follow `sv_tod_loaded_season`, the season the server loaded the map with.
  - Winter loads `snow.lua`: ground textures become snow, tinted by `tod.snow.SetTint`, and snow footsteps.
  - Other seasons load `rain.lua`: rumble outside, drips under cover, thunder with a flash at full strength (intensity 0.65 and up). `cl_rain_volume`, `cl_rain_mute_losefocus`. Wind above 0.9 (rain or snow) plays a wind loop (`wind_gusty1`, at its own pitch in full wind) and random gusts, muffled under cover, each gust doubling the ground drift for 2 seconds: `borealis_wind_volume`.
  - Autumn also loads `autumn.lua`, which recolours grass textures on the client.

## Effects

### Sky

- **procsky** `borealis_procsky`: single-scattering atmosphere (Rayleigh, Mie, ozone) rendered into a 256x128 LUT 5 times a second; `borealis_sky_ps30` reads it and adds the sun disc. The same model runs in Lua for the fog colour (horizon averaged over 8 azimuths), the cloud lighting and sky colours other effects read (`procsky.GetLights`, `GetCloudLighting`, `GetSkyColors`, `GetLut`). It overrides `SetupWorldFog` with tod's range and the horizon colour.
- **Theme** `procsky.SetTheme`: seasonal look, every key optional: `moonVisible`, `clouds`, `auroraHue`, `stars`, `airglow`, `fogScale`, `tintMul`, `tint`, `overcast`, `overcastBrightness`. Rain and snow set `overcast` from 0.35 at the lightest intensity to 1 at full strength.
- **Night sky and auroras** `borealis_auroras`: procedural stars, a milky way from `materials/shaderpack/aurora/milkyway.vtf` (baked offline, changing `SKY_POLE` needs a rebake) and horizon airglow. Stars fade in once the sun is 3 degrees below the horizon. Aurora curtains render into a 1024 map in `PreRender` and show only in deep night (21:30 to 02:30 at full).
- **Sun shafts** `borealis_sunshafts`: after the translucent pass, a near quad sets frame alpha 0 and a far quad depth-tested against the world sets alpha 1 where sky shows. The frame is blurred toward the sun twice at half resolution and added in the sun's colour. Needs HDR (a frame with alpha). Off under overcast.
- **Cheap clouds** `borealis_clouds`: the vclouds volume baked into lat-long RGBA16F LUTs, one band of 16 per frame, crossfaded between bakes. The bake origin is fixed per level. Deck height is `max(ceiling, floor + 4800)`, 14000 under overcast. Falls back to a mesh deck without shaders.
- **Volumetric clouds** `borealis_vclouds`: a world-space slab ray marched at composite order 10, 5000 units above `cover.SkyLevel()` (3000 outside levels). Geometry occludes it and the camera can fly into it. The engine depth has no 3D skybox, so the end of that pass copies a mask of its geometry, which hides the clouds while the eye is below the slab. It replaces the skybox deck while on. Coverage drifts on two slow sines off the shared wall clock (0.38 ± 0.1), 0.8 under rain and snow. It fogs itself with the engine's fog ramp. Light colours are packed as an 8-bit hue plus a log scale.
- **Cloud shadows** (follows `borealis_vclouds`): the slab's shade on the ground, same field and wind as vclouds via `vclouds.GetLayer`. Fades in with sun elevation from 2 to 12 degrees.

### Weather

- **Fog** `borealis_fog`: a ray-marched height layer at order 20. tod's fog (ground layer) and rain (taller haze) profiles are blended by share. The base eases to the ground under the player plus 40 units, the colour is the engine fog colour.
- **Rain and snow** `borealis_precipitations`: one quad per drop placed by the vertex shader from a template mesh, over a 3x3 grid of 512-unit tiles around the eye. The streak shader discards below the cover window's height, so rain stops at roofs and doorways. Ripples are one quad per block of level ground, shaded as a height field mirroring the horizon colour. Constants are set once per frame and tile positions ride in the model matrix: with the threaded material system, per-draw constants land on the wrong draws. Snow strength adds flakes (3x), fall speed and slant; the tile range reaches upwind only. The snow shader walks each flake's path back upwind one cover column at a time (12 steps) and hides it when a step is under cover, so walls and props shelter their downwind side; things thinner than a column can still leak. Wind above 1 (thunderstorm, blizzard) blows powder or spray along sky-exposed ground near the eye as engine particles. Engine particles only collide with brushes, so drifts check the cover map instead: no spawns within 6 columns downwind of anything taller, and a drift dies when it goes under cover.
- **Wetness** `borealis_wetness`: darkens and glosses up-facing surfaces the rain reaches (cover window, far gloss map beyond it), with puddles on level ground using screen-space reflections and the procsky LUT as fallback. Wets toward tod's rain amount and dries slowly. Off in winter while `sv_borealis_ice` freezes the ground.
- **Wind push** `sv_borealis_wind_push`: wind above 0.9 pushes unfrozen single-body props and vehicles along the heading, full at 1.5 (thunderstorm, blizzard) with a slow gust swing. Drag is `0.6 * area * v^2 / mass` with a full storm at 25 m/s and 1 unit = 1.905 cm, so light, broad objects blow away and heavy ones stay. Only things outside are pushed: open sky straight up and a clear 512-unit upwind line (world brushes). Players and ragdolls are left alone. Physics entities are tracked from `OnEntityCreated`; a sweep reclassifies 16 per tick (frozen, parented, outside, drag per unit force) and 16 active ones are pushed per tick. Objects at rest (under 20 u/s) are only pushed when the push beats sliding friction (480 u/s²).
- **Deep snow** `borealis_snow`: winter only. A 10-unit snow layer built from the world's BSP triangles up to about 72 degrees of slope, whatever their material (water and `tools/` textures excepted), so feet, wheels and props sink into it. Brush entities get none, since their faces move.
  - Mesh: triangles are clipped to a 32-unit grid in 512-unit chunks, lifted along z, given welded vertex normals and skirts on open edges. Depth thins to 30% over 48 units toward real drop-offs. Across a step of up to 24 units the lower snow ramps up over 48 units to meet the upper snow. Against taller walls snow drifts up: 20% of the wall's height, capped at 24 units, curving down over three times that width. Vertices under a roof or in water get no snow. Light is baked per vertex like foliage. It draws in `PostDrawOpaqueRenderables` and writes the engine depth pass with `borealis_waterdepth_ps30`.
  - Trails: the R channel of `core/sh_trails`, one 10-unit slice, so it is a mask of everything below the snow top, blurred and gained by 1.6. Entities on ground that cannot see the sky are skipped, since the map is 2D and the snow above them may be on a roof. Full refill takes 20 minutes, 2 minutes under heavy snowfall.
  - `borealis_snowcover_ps30` raymarches the trail map down from the snow top (POM), outputs depth at the hit so sunk feet show inside their prints, and adds self-shadowing toward the baked sun, sky-tinted walls and glints. `screenspace_general` gets no engine fog, so the shader applies it.
  - Projected shadows and decals on the ground under the snow are hidden by it.
  - Engine lights: projected textures (flashlights, lamps) come from `render.RenderFlashlights` drawing the chunks again with a `VertexLitGeneric` material. Dynamic lights have no listing API, so `core/cl_dynamic_lights` samples `render.ComputeDynamicLighting` on a 24x24 grid of 64-unit cells around the eye into a texture the shader reads. Grass reads the same dynamic light texture. Its blades are cut out in the pixel shader, so projected textures are rendered from above onto a ground-following proxy mesh into a second texture, which the grass shader samples at each blade's position.

### Liquids

- **Water** `borealis_water`: replaces engine water on surface water brushes. The engine materials are forced cheap, nearly transparent and fogless; borealis draws its own surface meshes at order 1 (waves, reflections, per-body murk and sky openness) and a full-screen underwater pass with a sky fill and the sun seen from below. Other liquids are left to the engine. `surfacewater.CausticSource` exposes the surface for caustics.
- **Lava** `borealis_lava`: light, heat shimmer, edge glow and embers around m3's magma cave pools. A 256x256 mask is baked once on the client into `data/shaderpack/lava`. Draws only within 1500 units of a pool.
- **Ice** `sv_borealis_ice`: in winter, surface water open to the sky freezes into frozen `borealis_ice` VPhysics entities, one per body (`PhysicsInitMultiConvex` over the water polys, 14 units thick).
- **Breaking ice** `sv_borealis_ice_breakable` (0 ignores damage), `sv_borealis_ice_break_rate` (changes per second, 0 no limit), `sv_borealis_ice_refreeze` (seconds, 0 never): damage on `borealis_ice` becomes a record (bullet, melee or blast, integer position, energy, seed). Ice is broken where the summed strength field reaches 1; each record adds a flat-topped falloff stretched along its crack rays. Rays come from an xorshift on the seed with literal rotation constants and `sqrt` only, so server and client build identical hulls: polys touching broken 8-unit cells are rebuilt from greedy rectangles of intact cells. `RadiusDamage` aims at the entity's centre, which a 4096-unit body never reaches, so `ENT:TestCollision` answers traces ending exactly at `WorldSpaceCenter` with a hit straight below the blast. Bullets within 4 units merge into one record. New and merged records draw from a token bucket refilled at the break rate, and after each physics rebuild the server ignores damage for 9 times the rebuild's duration, so rebuilds stay under 10% of real time; dropped hits leave no trace. A record expires after the refreeze delay unless a living player or NPC is in the water under it or a prop overlaps the slab. The server sends records (net `borealis_ice_breaks`) and paces the full set to joining players.
  - The slab is 3 units above the water and 30 below. Frozen surfaces are drawn at the physics top. Hole rims get translucent ice walls down to the slab bottom (alpha 0.95 at the frosted top to 0.65 at the bottom), drawn inside the water effect before it copies the frame, so they cover everything opaque including foliage and the part below the waterline is refracted. They write no depth or frame alpha; their depth goes into the depth texture with `DEPTH_MAT` (MIN blend) before the water reads it, so the water attenuates them over the distance to the wall instead of to the lakebed behind. With the water module off they draw after translucents instead.
  - From below, frozen bodies and damaged ice tiles are drawn with copies lowered to the slab bottom (built on first underwater view), so hole walls join the underside; hole water stays at the waterline. The underside sets stencil bit 2 there and walls skip those pixels, so walls inside the slab are hidden and only show through the hole. A hardware depth write would do the same but stops `depthslices.Capture` at the underside, which the depth texture lacks, and the underwater fog then steps by slice. Walls draw after the surface and before the underwater pass copies the frame, without a depth-texture write.
  - Cost under automatic fire: field values at cell centres are cached per level and cleared only inside a changed record's reach. Physics skips `PhysicsInitMultiConvex` when the hull hash is unchanged. Hole, ice and wall meshes rebuild only when the marched hole shape changes. Each record's cracks are a static mesh per atlas channel (capped at 400k vertices in total, past that drawn immediately; segments use half-disc end caps). A changed tile only gets its new or regrown records and, when the hole changed, its rims drawn on top; MIN blending makes that exact for added cracks. A full redraw (at most one per frame) follows a removed record, and once a tile has been quiet for a second after a regrown record or rim change. A tile's newest 192 records are drawn. Slots are handed to the water only after their first draw. Walls carry albedo times light relative to their mesh's mean in vertex colours; `$color` adds the light scale and ambient fill each frame, matching the ice shader's lighting.
  - Hole outlines are geometry: marching squares over the field at the 8-unit grid gives convex hole pieces and their convex complements per cell, plus greedy rectangles of intact cells. Damaged tiles get the body's baked triangles clipped to those ice pieces (ice) and to the hole pieces (liquid at the waterline, drawn as ordinary water with wakes), so ice, water and walls share exact edges.
  - Shader path: a 2056² atlas holds a crack distance field per 256-unit tile at 2 texels per unit (0.5 at a crack edge, 4 units per unit of value), MIN-blended. Each of 16 cells packs 3 tiles, one per colour channel; the channel is the integer part of the mesh's u, so it stays one texture read. The body is drawn with damaged tiles stencilled out (marked with `DEPTH_MAT`: meshes built for `SURF_MAT` rasterize nothing with other materials), then tile ice with `FROZEN_MODE` 2 for the 48 nearest tiles and 1 for the rest. Undamaged ice costs nothing extra.
  - Cheap path: hole meshes are stencilled out of the cheap ice and crack lines are drawn as lit quads where ice was drawn.
- **Lava splashes**: crowns, spatters and drops on lava. Bullet splashes come from the client's water splash sounds; props and players need the server half (`lava.Splash`, net `borealis_lava_splash`).

### Foliage

`cl_foliage` builds tufts per 512-unit chunk on a `cl_chunks` grid, skipping the 3D skybox, batches them into meshes sorted by vis cluster and culls by frustum and PVS. Lightmap light is baked into vertices and scaled by tod's current light style.

- **Grass** `borealis_grass`, `borealis_grass_distance`: tufts of three crossed quads on grass surfaces up to a slope limit. The vertex shader tilts blades downwind. Sparser and fully dry in winter, half dry in autumn.
  - Pushing: the vertex shader leans tufts away from up to 5 pushers, added to the wind lean and capped at the same maximum. They ride in ambient cube rows 1 to 5 (`shaderpack.SetVertexConstants`) as `(x, floor(y) + radius / 128, floor(z) + strength * 0.99)`, since vertex shaders cannot read textures here. Active slots are packed first, so the shader skips all of them with one branch when row 1 is empty. Pushers are players and NPCs, plus any other model entity moving faster than 20 units/s, with a radius of their AABB half width plus 32. Every 32 units of travel they drop a trail point that recovers over 2.5 seconds on a smoothstep. Nothing switches in one frame: a pusher eases in and out over 0.35 s, slots keep their item across frames, a new item fades in over 0.3 s and an evicted one fades out over 0.4 s before its slot is reused. The 5 strongest and nearest to the eye win (pushers count double), so trails only show near the camera and shorten when several things move at once.
  - Trampling: the live G channel of `core/sh_trails`, slices at 10, 24, 40 and 64 units. The pixel shader reads the clearance at each pixel and shortens blades to it, leaning them out as they shorten, so grass stays under props and around feet, and stands back up as soon as they leave. The quads are not moved: the trail texture is only readable in the pixel shader. Every entity is stamped whatever the ground under it, so something on a balcony also flattens the grass below.
- **Seagrass** `borealis_seagrass`: meadows on sunlit sandy water beds.
- **Kelp** `borealis_kelp`: forests on sunlit rocky sea beds.
- **Leaves** `borealis_leaves`: falling and fallen leaves, October only.

### Lighting

- **SSAO** `borealis_ssao`: two-pass SAO. Pass one samples a spiral around each pixel at half resolution (`borealis_ssao_halfres`), pass two blurs a 4x4 window that cancels the sample pattern and composites at order -1. Lightmaps already contain occlusion, so it removes at most `borealis_ssao_ambient` of brightness. Tuning: `borealis_ssao_radius`, `borealis_ssao_intensity`, `borealis_ssao_strength`, `borealis_ssao_debug`. Also in the spawnmenu post process tab.

## Writing an effect

- Register with `shaderpack.Toggle` and add the file to `FILES` in the right place.
- Create a new material on every start. A material kept from an older version silently drops the constants it was not created with.
- Set `$linearread_textureN 1` for data textures; only `$basetexture` reads linear by default.
- `screenspace_general` from `CreateShaderMaterial` writes no alpha and discards pixels with output alpha 0.
- Anything memoized per frame must key on the view: the m3 apartments render a second main view each frame.
- Hook callbacks that error are removed, and skyboxer's dispatcher dies with them. Wrap experimental code in `pcall`.
- Keep module tables as `x = x or {}` under `shaderpack.*`; reassigning one on reload wipes live registrations.
- Full-screen passes are expensive: measure before adding taps or march steps.
- Inside a pushed render target, `render.DrawScreenQuadEx` takes screen coordinates and `render.DrawScreenQuad` fills the whole target regardless of the viewport. To fill a rect of an RT, use `cam.Start2D` and `surface.DrawTexturedRect`, which take RT pixels. `render.Clear` does respect `render.SetViewPort`.

## Data

Clients write caches under `data/shaderpack/`: `cover` (span maps), `lava` (pool masks), `opacity` (cutout measurements). tod writes autumn grass under `data/tod_autumn/`. Delete them to force a rebuild.

## Packaging

`python3 ci/package.py <out.gma>` writes the Workshop GMA without gmad. It packs the tracked files gmad accepts and adds `fonts-OFL.txt` under `data_static/borealis/`, which the font licence requires. The `package` CI job runs it after the shader check and keeps `borealis.gma` as an artifact for a week.