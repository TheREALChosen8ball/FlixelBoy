package hardware;

import haxe.io.Bytes;
import hardware.cpu.Cpu;

/** The whole Game Boy, independent of any display or audio library. */
class GameBoy
{
    /** Clock cycles per video frame (~59.73 Hz). */
    public static inline var CYCLES_PER_FRAME = 70224;

    public var cart:Cartridge;
    public var mmu:Mmu;
    public var cpu:Cpu;

    var overshoot:Int = 0;

    public function new(rom:Bytes, bios:Bytes)
    {
        cart = new Cartridge(rom);
        mmu = new Mmu(cart, bios);
        cpu = new Cpu(mmu);
    }

    public function runFrame():Void
    {
        var done = overshoot;
        while (done < CYCLES_PER_FRAME) done += cpu.step();
        overshoot = done - CYCLES_PER_FRAME;
    }
}
