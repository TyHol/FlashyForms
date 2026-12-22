# Flashy Forms

A QField plugin that lets you know a value really changed, without
having to look at the screen.

When you change a **Range (number)** field in a feature form, with its + / -
buttons or by typing:

| Value goes… | Flash | Beep | Vibration |
|---|---|---|---|
| **up** | green (or blue) | high | one pulse |
| **down** | red (or orange), optionally twice | low | two shorter pulses |
| **stuck at a limit** (+ at the maximum, - at the minimum) | grey | two-pulse buzz | one long pulse |

It works in every layer's feature form, including child forms opened from
relation editors. It also responds to:

- **Checkbox fields:** ticked counts as up, unticked as down.
- **Slider fields:** one cue when you let go of the slider (higher = up,
  lower = down).

A colour-blind friendly blue/orange scheme is available.

## Installation

### From URL
1. In QField, open **Settings → Plugin Manager**.
2. Tap **Install from URL**.
3. Enter the link to the latest release:
   `https://github.com/TyHol/FlashyForms/releases/latest/download/FlashyForms.zip`
   or tap the QR icon in the box and scan this code:

   <img src="docs/install-qr.png" alt="QR code for the install link" width="200">
4. Enable the plugin.

If you installed v0.1 from the earlier source-code link, QField keeps that copy as a separate plugin (folder `FlashyForms-0.1`): uninstall it once.

To try the latest unreleased code instead, use
`https://github.com/TyHol/FlashyForms/archive/refs/heads/main.zip`.

### Manual
1. Download or clone this repository.
2. Copy the folder into QField's plugins directory on your device.
3. Enable it in the plugin manager.

## Settings

Tap the **cog** next to the plugin in the plugin manager.

- Switch the flash, beep and vibration on or off.
- Tick **Show advanced settings** for:
  - flash colours (green/red or blue/orange)
  - flash area (just the field, or the whole form)
  - double flash when the value goes down
  - flash length, from a brief flash to a slow fade
  - beep volume and sound player
  - vibration length, and the length and gap of the "down" pulses
  - checkbox, slider and limit feedback on or off
- **Test** buttons let you try the up and down feedback.

Settings are remembered between sessions.

## Files

- `main.qml`: the plugin
- `metadata.txt`: name, description, author and version shown in QField
- `icon.svg`: plugin icon
- `beep_up.wav`, `beep_down.wav`, `beep_limit.wav`: the sounds
- `docs/install-qr.png`: QR code for the install link

## License

GNU General Public License v3.0. See [LICENSE](LICENSE).
