# IntoTheRadius2_bhaptics
bhaptics support for Into the Radius 2, based on [Astienth's original mod](https://github.com/Astienth/IntoTheRadius2_bHaptics_ForceTube) for game version 1.0.2

## Installation
If you have Astienth's version installed, first delete `dwmapi.dll` and the folder `ue4ss` from `IntoTheRadius2\Binaries\Win64`.

1. Download [UE4SS v4.0.0](https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/UE4SS_v4.0.0.zip) and unzip the contents into the folder `IntoTheRadius2\Binaries\Win64` in your game folder (in Steam, right-click the game and go to "Manage" → "Browse local files"). You should then have `dwmapi.dll` and a folder `ue4ss` next to `IntoTheRadius2-Win64-Shipping.exe`.
2. Download the [latest release](https://github.com/floh-bhaptics/IntoTheRadius2_bhaptics/releases/latest/download/IntoTheRadius2_bhaptics.zip) of the mod, unzip it anywhere and run `Install.bat`. It finds the game (or asks you for the folder) and copies the mod into it.
3. Start the bHaptics Player, then the game. There should be a heartbeat on startup to show you that the mod is working.

## Supported effects
- **Guns:** recoil by weapon type, one- and two-handed, chambering a round
- **Damage:** directional hits from bullets and claws, death
- **The Zone:** explosions, electric anomalies, parasites, the Tide
- **Health:** heartbeat at low health, being out of breath, healing, eating and smoking
- **Gear:** holsters, pouches, vest and backpack
- **Hands:** grabbing things, locking on to distant items
- **Movement:** jumping and landing

## Credits
Astienth found the hooks and made the effects. You can [buy him a coffee](https://www.buymeacoffee.com/astienth4).
