package;

import openfl.display.FPS;
import flixel.FlxGame;
import openfl.display.Sprite;
import Sys;

class Main extends Sprite
{
    /** FPS overlay, always visible. */
    public static var fps:FPS;

    public function new()
    {
        super();

        // Parse command-line arguments for a ROM path (dragging a .gb onto FlixelBoy.exe passes it here).
        var args = Sys.args();
        var romPath = null;
        var i = 0;
        while (i < args.length)
        {
            var a = args[i];
            if (a != null && a.length > 0 && a.charCodeAt(0) != 45 && romPath == null) romPath = a;
            i++;
        }

        PlayState.romPath = romPath;

        addChild(new FlxGame(0, 0, PlayState));
        fps = new FPS(4, 4, 0x000000);
        addChild(fps);
    }
}
