package;

import flixel.FlxState;
import flixel.FlxG;
import flixel.FlxSprite;
import flixel.util.FlxColor;
import flixel.text.FlxText;
import flixel.input.FlxInput.FlxInputState;
import flixel.input.gamepad.FlxGamepad;
import flixel.input.gamepad.FlxGamepadInputID;
import hardware.GameBoy;
import hardware.bios.Bios;
import haxe.io.Bytes;
import sys.FileSystem;
import sys.io.File;

class PlayState extends FlxState
{
    /** ROM path passed from Main (dragging a .gb ROM onto FlixelBoy.exe). */
    public static var romPath:String = null;

    static inline var SCREEN_SCALE = 3;

    var gameBoy:GameBoy;
    var audio:AudioOutput;
    var sprite:FlxSprite;
    var debugText:FlxText;
    var blitBytes:openfl.utils.ByteArray;

    var savePath:String = null;
    var saveDelay:Int = 0;

    override public function create()
    {
        super.create();

        FlxG.mouse.visible = false;
        FlxG.fixedTimestep = true;

        Bios.init();
        var rom = loadRomBytes();
        gameBoy = new GameBoy(rom != null ? rom : buildMinimalRom(), Bios.DATA);
        if (rom != null) setUpCartridge(rom);

        sprite = new FlxSprite();
        sprite.makeGraphic(160, 144, FlxColor.WHITE, true);
        sprite.scale.set(SCREEN_SCALE, SCREEN_SCALE);
        sprite.screenCenter();
        add(sprite);

        blitBytes = new openfl.utils.ByteArray(160 * 144 * 4);
        blitBytes.endian = openfl.utils.Endian.BIG_ENDIAN; // writeInt gives A,R,G,B

        debugText = new FlxText(0, 4, FlxG.width, "");
        debugText.setFormat(null, 8, FlxColor.WHITE, "right", FlxTextBorderStyle.OUTLINE, FlxColor.BLACK);
        debugText.borderSize = 1;
        debugText.visible = false;
        add(debugText);

        if (rom == null)
        {
            var hint = new FlxText(0, FlxG.height - 40, FlxG.width, "Drag a .gb ROM file onto FlixelBoy.exe to play it");
            hint.setFormat(null, 8, FlxColor.WHITE, "center", FlxTextBorderStyle.OUTLINE, FlxColor.BLACK);
            hint.borderSize = 1;
            add(hint);
        }

        audio = new AudioOutput(gameBoy.mmu.apu);
        lime.app.Application.current.onExit.add(onExit);
    }

    /** Returns null when no ROM was given or it could not be read. */
    function loadRomBytes():Bytes
    {
        if (romPath == null || romPath.length == 0) return null;
        try
        {
            var rom = File.getBytes(romPath);
            if (rom.length >= 0x8000) return rom;
            trace("Not a Game Boy ROM (file too small): " + romPath);
        }
        catch (e:Dynamic)
        {
            trace("ROM load failed: " + romPath + " (" + e + ")");
        }
        return null;
    }

    function setUpCartridge(rom:Bytes):Void
    {
        var cart = gameBoy.cart;
        trace("ROM loaded: " + romPath + " (" + rom.length + " bytes, cart type " + cart.type + ")");
        if (!cart.supported) trace("Warning: this cartridge type is not supported and may not run.");
        if (rom.get(0x143) == 0xC0) trace("Warning: this is a Game Boy Color only game. This emulator is DMG.");

        if (!cart.hasBattery) return;
        var dot = romPath.lastIndexOf(".");
        var slash = Std.int(Math.max(romPath.lastIndexOf("/"), romPath.lastIndexOf("\\")));
        savePath = (dot > slash ? romPath.substr(0, dot) : romPath) + ".sav";
        try
        {
            if (FileSystem.exists(savePath)) cart.loadSave(File.getBytes(savePath));
        }
        catch (e:Dynamic)
        {
            trace("Could not read save file, saving disabled: " + e);
            savePath = null;
        }
    }

    function writeSave():Void
    {
        if (savePath == null || !gameBoy.cart.ramDirty) return;
        try
        {
            File.saveBytes(savePath, gameBoy.cart.saveData());
            gameBoy.cart.ramDirty = false;
        }
        catch (e:Dynamic)
        {
            trace("Could not write save file: " + e);
        }
    }

    function onExit(code:Int):Void
    {
        writeSave();
    }

    /** Just enough of a cartridge (logo + checksum) for the boot ROM to run. */
    function buildMinimalRom():Bytes
    {
        var rom = Bytes.alloc(0x8000);
        rom.fill(0, 0x8000, 0);
        for (i in 0...48) rom.set(0x104 + i, Bios.DATA.get(0xA8 + i));
        rom.set(0x14D, 0xE7);
        rom.set(0x100, 0x18); // JR -2: idle after boot
        rom.set(0x101, 0xFE);
        return rom;
    }

    override public function update(elapsed:Float)
    {
        super.update(elapsed);

        updateJoypad();
        gameBoy.runFrame(); // one video frame per 60 Hz update
        audio.update(FlxG.sound.muted ? 0 : FlxG.sound.volume);

        // Write battery saves about once a second while they are changing
        if (++saveDelay >= 60)
        {
            saveDelay = 0;
            writeSave();
        }

        if (FlxG.keys.justPressed.F1)
        {
            debugText.visible = !debugText.visible;
        }
        if (debugText.visible)
        {
            var cpu = gameBoy.cpu;
            debugText.text = "PC=" + StringTools.hex(cpu.pc, 4) + " SP=" + StringTools.hex(cpu.sp, 4)
                + " AF=" + StringTools.hex(cpu.af(), 4) + " IE=" + StringTools.hex(gameBoy.mmu.ieReg, 2)
                + " IF=" + StringTools.hex(gameBoy.mmu.ifReg, 2);
        }

        blitFrame();
    }

    /** Map keyboard and gamepad input to Game Boy joypad buttons. */
    function updateJoypad():Void
    {
        var k = FlxG.keys.pressed;
        var pad = gameBoy.mmu.joypad;
        var g = gamepadState();
        // A real d-pad cannot press opposite directions; some games glitch if it does
        pad.right  = (k.D && !k.A) || g.right;
        pad.left   = (k.A && !k.D) || g.left;
        pad.up     = (k.W && !k.S) || g.up;
        pad.down   = (k.S && !k.W) || g.down;
        pad.a      = k.K || g.a;
        pad.b      = k.L || g.b;
        pad.select = k.SHIFT || g.select;
        pad.start  = k.ENTER || g.start;
        pad.update();
    }

    /** State of any connected gamepad (Xbox, DualShock, Switch, etc.), mapped to Game Boy buttons. */
    function gamepadState():{ right:Bool, left:Bool, up:Bool, down:Bool, a:Bool, b:Bool, select:Bool, start:Bool }
    {
        var state = { right: false, left: false, up: false, down: false, a: false, b: false, select: false, start: false };
        var pads:Array<FlxGamepad> = [];
        FlxG.gamepads.getActiveGamepads(pads);
        for (pad in pads)
        {
            if (pad.checkStatus(FlxGamepadInputID.DPAD_RIGHT, FlxInputState.PRESSED)) state.right = true;
            if (pad.checkStatus(FlxGamepadInputID.DPAD_LEFT,  FlxInputState.PRESSED)) state.left  = true;
            if (pad.checkStatus(FlxGamepadInputID.DPAD_UP,    FlxInputState.PRESSED)) state.up    = true;
            if (pad.checkStatus(FlxGamepadInputID.DPAD_DOWN,  FlxInputState.PRESSED)) state.down  = true;
            if (pad.checkStatus(FlxGamepadInputID.A,          FlxInputState.PRESSED)) state.a     = true;
            if (pad.checkStatus(FlxGamepadInputID.B,          FlxInputState.PRESSED)) state.b     = true;
            if (pad.checkStatus(FlxGamepadInputID.BACK,       FlxInputState.PRESSED)) state.select = true;
            if (pad.checkStatus(FlxGamepadInputID.START,      FlxInputState.PRESSED)) state.start  = true;
        }
        return state;
    }

    /** Copy the PPU framebuffer to the screen sprite. */
    function blitFrame():Void
    {
        var frame = gameBoy.mmu.ppu.frame;
        blitBytes.position = 0;
        for (i in 0...160 * 144) blitBytes.writeInt(frame[i]);
        blitBytes.position = 0;
        sprite.pixels.setPixels(new openfl.geom.Rectangle(0, 0, 160, 144), blitBytes);
        sprite.dirty = true;
    }

    override public function destroy():Void
    {
        writeSave();
        lime.app.Application.current.onExit.remove(onExit);
        audio.destroy();
        super.destroy();
    }
}
