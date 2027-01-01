package hardware;

/** Joypad register (FF00): bit 4 selects the direction keys, bit 5 selects the buttons; a pressed key reads as 0. */
class Joypad
{
    var mmu:Mmu;
    var select_:Int = 0x30;
    var lastLines:Int = 0x0F;

    public var right:Bool = false;
    public var left:Bool = false;
    public var up:Bool = false;
    public var down:Bool = false;
    public var a:Bool = false;
    public var b:Bool = false;
    public var select:Bool = false;
    public var start:Bool = false;

    public function new(mmu:Mmu)
    {
        this.mmu = mmu;
    }

    function lines():Int
    {
        var r = 0x0F;
        if ((select_ & 0x10) == 0) r &= ~((right ? 1 : 0) | (left ? 2 : 0) | (up ? 4 : 0) | (down ? 8 : 0));
        if ((select_ & 0x20) == 0) r &= ~((a ? 1 : 0) | (b ? 2 : 0) | (select ? 4 : 0) | (start ? 8 : 0));
        return r & 0x0F;
    }

    public function read():Int { return 0xC0 | select_ | lines(); }

    public function write(value:Int):Void
    {
        select_ = value & 0x30;
        update();
    }

    /** Call after changing button states: a line going low raises the joypad interrupt. */
    public function update():Void
    {
        var now = lines();
        if ((lastLines & ~now) != 0) mmu.requestInterrupt(0x10);
        lastLines = now;
    }
}
