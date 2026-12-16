CIV5 MP ENHANCEMENTS — MODULAR SOURCE PATCHES
=============================================

Apply-Patches.ps1 checks and applies these four patches sequentially in dependency
order. Each patch is checked against the source state produced by the previous
patches, then applied before checking the next one.

1. MapRestart.patch
   Multiplayer Restart protocol, seed/fingerprint/consensus, host timeout and
   disconnect handling, engine RestartGame hand-off, preservation of the
   current shuffled team assignment, Lua bindings, net-message routing and
   project inclusion for CvMapRestart.cpp.

   Dedicated C++ source: CvGameCoreDLL_Expansion2/CvMapRestart.cpp
   Helper declarations: CvGameCoreDLL_Expansion2/CvMapRestart.h

2. TurnReset.patch
   Per-player current-turn action history and rollback, all action hooks,
   network confirmation/commit/cancel, war/end-turn/irreversible-action
   blockers, repeated reset support, and the display-only Horse/Iron reveal
   helpers that share CvPlot implementation points.

   Dedicated C++ source: CvGameCoreDLL_Expansion2/CvTurnReset.cpp

3. UIAndResources.patch
   GameMenu/minimap UI, post-game statistics placement, input lock context,
   resource infographic, localization/patch label, resource-button artwork
   and the UI generation script.

4. TeamPlotMarks.patch
   Persistent map-cell coloring in the existing Ping mode (default '`' key).
   Marks are toggled off by painting the same cell again, remain until removed,
   are synchronized through the multiplayer message path, and are exposed to Lua
   only for the active player's team. The old fading ping markers are removed;
   arrows are not added.

ARCHITECTURE NOTE
-----------------
Map Restart no longer calls CvGame::init/init2 directly and does not manually
rebuild the tactical map, plot array, map graphics, cities or units. After every
connected human client confirms the same lobby fingerprint, each client applies
the same new map/sync seeds and defers to the engine-owned gDLL->RestartGame()
path on its next game update. This is the native single-player Restart entry
point; its synchronized multiplayer use is custom and MUST be verified in an
actual network game before distributing the resulting Player ZIP.

The Turn Reset implementation is not responsible for Map Restart. The only
shared dependency is mutual exclusion between the two pending network actions.
Turn Reset also removes a city founded this turn through a dedicated path that
suppresses capital-loss/victory consequences; an actual captured capital still
uses the original capital-loss handling.
