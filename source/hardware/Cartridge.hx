package hardware;

import haxe.io.Bytes;

/**
 * Cartridge ROM/RAM and memory bank controllers: none, MBC1, MBC2,
 * MBC3 (with clock) and MBC5. Covers the large majority of DMG games.
 */
class Cartridge
{
    public var rom:Bytes;
    public var ram:Bytes;
    public var type:Int;
    public var mbc:Int = 0; // 0 = none, 1, 2, 3, 5
    public var hasBattery:Bool = false;
    public var supported:Bool = true;
    /** Set whenever the game writes save RAM. */
    public var ramDirty:Bool = false;

    var romBanks:Int;
    var ramEnabled:Bool = false;
    var bank1:Int = 1;
    var bank2:Int = 0;
    var mode:Int = 0;

    // MBC3 real-time clock
    var rtcSeconds:Float = 0;
    var rtcBase:Float;
    var rtcHalt:Bool = false;
    var rtcCarry:Bool = false;
    var rtcLatched:Array<Int> = [0, 0, 0, 0, 0];
    var latchPrev:Int = 0xFF;

    public function new(rom:Bytes)
    {
        this.rom = rom;
        type = rom.length > 0x149 ? rom.get(0x147) : 0;
        switch (type)
        {
            case 0x00, 0x08, 0x09: mbc = 0;
            case 0x01, 0x02, 0x03: mbc = 1;
            case 0x05, 0x06: mbc = 2;
            case 0x0F, 0x10, 0x11, 0x12, 0x13: mbc = 3;
            case 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E: mbc = 5;
            default: mbc = 5; supported = false;
        }
        hasBattery = [0x03, 0x06, 0x09, 0x0F, 0x10, 0x13, 0x1B, 0x1E].indexOf(type) >= 0;

        romBanks = Std.int((rom.length + 0x3FFF) / 0x4000);
        if (romBanks < 2) romBanks = 2;

        var sizeCode = rom.length > 0x149 ? rom.get(0x149) : 0;
        var size = switch (sizeCode)
        {
            case 1: 0x800;
            case 2: 0x2000;
            case 3: 0x8000;
            case 4: 0x20000;
            case 5: 0x10000;
            default: 0;
        };
        if (mbc == 2) size = 0x200;
        ram = Bytes.alloc(size);
        if (size > 0) ram.fill(0, size, 0xFF);
        rtcBase = now();
    }

    static inline function now():Float
    {
        return Date.now().getTime() / 1000;
    }

    public function readRom(addr:Int):Int
    {
        var bank = 0;
        if (addr < 0x4000)
        {
            if (mbc == 1 && mode == 1) bank = bank2 << 5;
        }
        else
        {
            bank = switch (mbc)
            {
                case 0: 1;
                case 1: (bank2 << 5) | bank1;
                default: bank1;
            };
        }
        var offset = (bank % romBanks) * 0x4000 + (addr & 0x3FFF);
        return offset < rom.length ? rom.get(offset) : 0xFF;
    }

    /** A write into 0x0000-0x7FFF: program the bank controller. */
    public function writeRom(addr:Int, v:Int):Void
    {
        switch (mbc)
        {
            case 1:
                if (addr < 0x2000) ramEnabled = (v & 0x0F) == 0x0A;
                else if (addr < 0x4000) { bank1 = v & 0x1F; if (bank1 == 0) bank1 = 1; }
                else if (addr < 0x6000) bank2 = v & 0x03;
                else mode = v & 0x01;
            case 2:
                if (addr < 0x4000)
                {
                    if ((addr & 0x100) == 0) ramEnabled = (v & 0x0F) == 0x0A;
                    else { bank1 = v & 0x0F; if (bank1 == 0) bank1 = 1; }
                }
            case 3:
                if (addr < 0x2000) ramEnabled = (v & 0x0F) == 0x0A;
                else if (addr < 0x4000) { bank1 = v & (romBanks > 128 ? 0xFF : 0x7F); if (bank1 == 0) bank1 = 1; }
                else if (addr < 0x6000) bank2 = v & 0x0F;
                else
                {
                    if (latchPrev == 0 && v == 1) latchClock();
                    latchPrev = v;
                }
            case 5:
                if (addr < 0x2000) ramEnabled = (v & 0x0F) == 0x0A;
                else if (addr < 0x3000) bank1 = (bank1 & 0x100) | v;
                else if (addr < 0x4000) bank1 = (bank1 & 0xFF) | ((v & 1) << 8);
                else if (addr < 0x6000) bank2 = v & (type >= 0x1C ? 0x07 : 0x0F); // bit 3 = rumble motor
            default:
        }
    }

    function ramOffset(addr:Int):Int
    {
        if (ram.length == 0) return -1;
        var bank = switch (mbc)
        {
            case 1: mode == 1 ? bank2 : 0;
            case 3, 5: bank2;
            default: 0;
        };
        return (bank * 0x2000 + (addr - 0xA000)) % ram.length;
    }

    public function readRam(addr:Int):Int
    {
        if (mbc != 0 && !ramEnabled) return 0xFF;
        if (mbc == 3 && bank2 >= 0x08) return bank2 <= 0x0C ? rtcLatched[bank2 - 0x08] : 0xFF;
        var off = ramOffset(addr);
        if (off < 0) return 0xFF;
        return mbc == 2 ? (ram.get(off) | 0xF0) : ram.get(off);
    }

    public function writeRam(addr:Int, v:Int):Void
    {
        if (mbc != 0 && !ramEnabled) return;
        if (mbc == 3 && bank2 >= 0x08)
        {
            if (bank2 <= 0x0C) writeClock(bank2 - 0x08, v);
            return;
        }
        var off = ramOffset(addr);
        if (off < 0) return;
        ram.set(off, v);
        ramDirty = true;
    }

    // ---------- clock ----------

    function updateClock():Void
    {
        var t = now();
        if (!rtcHalt) rtcSeconds += t - rtcBase;
        rtcBase = t;
        while (rtcSeconds >= 512 * 86400) { rtcSeconds -= 512 * 86400; rtcCarry = true; }
    }

    function clockRegs():Array<Int>
    {
        updateClock();
        var s = Std.int(rtcSeconds);
        var days = Std.int(s / 86400);
        return [s % 60, Std.int(s / 60) % 60, Std.int(s / 3600) % 24, days & 0xFF,
                ((days >> 8) & 1) | (rtcHalt ? 0x40 : 0) | (rtcCarry ? 0x80 : 0)];
    }

    function latchClock():Void
    {
        rtcLatched = clockRegs();
    }

    function writeClock(reg:Int, v:Int):Void
    {
        var r = clockRegs();
        r[reg] = v;
        rtcHalt = (r[4] & 0x40) != 0;
        rtcCarry = (r[4] & 0x80) != 0;
        var days = r[3] | ((r[4] & 1) << 8);
        rtcSeconds = days * 86400.0 + r[2] * 3600 + r[1] * 60 + r[0];
        rtcLatched[reg] = v;
        ramDirty = true;
    }

    // ---------- save files ----------

    /** Battery-backed data to write to disk (RAM, then clock state for MBC3). */
    public function saveData():Bytes
    {
        var extra = mbc == 3 ? 24 : 0;
        var out = Bytes.alloc(ram.length + extra);
        out.blit(0, ram, 0, ram.length);
        if (extra > 0)
        {
            updateClock();
            out.setDouble(ram.length, rtcSeconds);
            out.setDouble(ram.length + 8, rtcBase);
            out.setInt32(ram.length + 16, (rtcHalt ? 1 : 0) | (rtcCarry ? 2 : 0));
        }
        return out;
    }

    public function loadSave(data:Bytes):Void
    {
        var n = data.length < ram.length ? data.length : ram.length;
        ram.blit(0, data, 0, n);
        if (mbc == 3 && data.length == ram.length + 24)
        {
            rtcSeconds = data.getDouble(ram.length);
            rtcBase = data.getDouble(ram.length + 8);
            var flags = data.getInt32(ram.length + 16);
            rtcHalt = (flags & 1) != 0;
            rtcCarry = (flags & 2) != 0;
        }
    }
}
