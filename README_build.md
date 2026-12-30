# IntoTheRadius2_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

Names are lower case in the portal. Intensity is 1.0 unless noted.

| Event | Plays when |
|---|---|
| `heartbeat` | Mod connected; every second below 25 health (up to 10 times) or 35 stamina (up to 5 times) |
| `recoilarm_l`, `recoilarm_r`, `recoilvest_l`, `recoilvest_r` | Gun fired with one hand; intensity and duration 1.0 pistols, 1.5 shotguns and semi-automatic rifles, 2.0 other rifles |
| `recoilarm`, `recoilvest` | Same, gun held with both hands |
| `impactfront` | Damage with a known direction (angle), 0.4 – 1.0 by damage |
| `impact` | Damage without a direction, 0.4 – 1.0 by damage |
| `shotvisor` | Together with both of them |
| `death` | Player dies |
| `heal` | Injector, sleeping, or health goes up |
| `drinking` | Eating, smoking |
| `grabitemarmsleft`, `grabitemarmsright`, `grabitemvestleft`, `grabitemvestright` | Hand grabs something, or a round is chambered by hand. The arm events also play for the forearm slots |
| `holsterinsertwaist`, `holsterremovewaist` | Anything put into / taken out of a holster, pouch or pocket on the belt, by its position (angle) |
| `holsterinsertchest`, `holsterremovechest` | Same on the chest (angle) |
| `holsterinsertback`, `holsterremoveback` | Same on the upper back, or backpack behind the player |
| `holsterinsertlefthand`, `holsterinsertrighthand`, `holsterremovelefthand`, `holsterremoverighthand` | Item put into / taken out of the backpack, by the side it is on |
| `backpackstore`, `backpackretrieve` | Backpack on / off the shoulder, or closed / opened; vest put on / taken off (front and back) |
| `onjump`, `landafterjump` | Jump; landing faster than 250 cm/s |

`impactfront`, `holsterinsertwaist` and `holsterremovewaist` should be drawn on the **front** of the vest, `holsterinsertchest` and `holsterremovechest` in the middle of the chest; the mod rotates them.

## Building

Open `IntoTheRadius2_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which
- copies `scripts\main.lua` and the DLLs into the game's `ue4ss\Mods\IntoTheRadius2_bhaptics\Scripts\` folder (path set in `GameWin64` in the `.vcxproj`)
- adds the mod to `mods.txt` if needed
- creates `release\IntoTheRadius2_bhaptics.zip`

For a release:
- `MOD_VERSION` at the top of `scripts\main.lua` has to match the release tag
- `DEBUG` has to be `false`

## Debugging

With `DEBUG = true` at the top of `scripts\main.lua`, every hook registration and every effect is written to `Win64\ue4ss\UE4SS.log`.

## Credits

- **Astienth**: [original mod](https://github.com/Astienth/IntoTheRadius2_bHaptics_ForceTube), the hooks and haptic effects
- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
