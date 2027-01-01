# FlixelBoy

### A Nintendo Game Boy Emulator Built with HaxeFlixel

FlixelBoy is a Nintendo Game Boy emulator built using the [HaxeFlixel](https://haxeflixel.com/) game engine.

## Requirements

Before building FlixelBoy, make sure you have the following installed:

- [Haxe](https://haxe.org/)
- [HaxeFlixel](https://haxeflixel.com/documentation/getting-started/)
- Lime

## Building

Once all dependencies are installed, open a terminal in the project directory and run:

```bash
lime test <your-os>
```

Replace `<your-os>` with your target platform (for example, `windows`).

## Platform Compatibility

**Currently tested on Windows only.**

I haven't tested FlixelBoy on macOS or Linux, so compatibility with those platforms is not yet confirmed.

Mobile and HTML5 builds may run but are currently not recommended. Support will be added in the future.

## Controls

### Keyboard

| Game Boy Input | Keyboard |
|---|---|
| D-Pad Up | W |
| D-Pad Down | S |
| D-Pad Left | A |
| D-Pad Right | D |
| A Button | K |
| B Button | L |
| START | ENTER |
| SELECT | SHIFT |
| F1 | Some CPU debug text |

### Controller Support

Game controller support is also implemented.

## ROM loading

Just drag the .gb ROM onto the FlixelBoy.exe file and watch the magic happen.

## AI Usage & Acknowledgements

Some portions of the project were developed with assistance from AI.

I had trouble getting the audio and input systems working correctly, so I used **Claude** to help implement those features and clean up the source code a bit.

## About the future of this project

I might try adding support for Game Boy Color and Game Boy Advance, and maybe, just MAYBE, Nintendo DS emulation in the future.

