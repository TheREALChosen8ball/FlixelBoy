package hardware.ppu;

import hardware.Mmu;

/**
 * Game Boy picture unit, rendered one scanline at a time so games that change
 * scroll, palette or window registers mid-frame display correctly.
 *
 * Each of the 154 lines is 456 cycles: mode 2 (80), mode 3 (172), mode 0 (204).
 * Lines 144-153 are VBlank (mode 1).
 */
class Ppu
{
    var mmu:Mmu;

    var lcdc:Int = 0;
    var statEnable:Int = 0;
    var scy:Int = 0;
    var scx:Int = 0;
    var lyc:Int = 0;
    var bgp:Int = 0xFC;
    var obp0:Int = 0xFF;
    var obp1:Int = 0xFF;
    var wy:Int = 0;
    var wx:Int = 0;

    var line:Int = 0;
    var dot:Int = 0;
    var mode:Int = 0;
    var statLine:Bool = false;
    var windowLine:Int = 0;
    var windowArmed:Bool = false;

    /** Last completed frame: 160 * 144 ARGB colours. */
    public var frame:Array<Int>;
    var back:Array<Int>;
    var bgIndex:Array<Int>;

    static var SHADES:Array<Int> = [0xFFFFFFFF, 0xFFAAAAAA, 0xFF555555, 0xFF000000];

    public function new(mmu:Mmu)
    {
        this.mmu = mmu;
        frame = [for (i in 0...160 * 144) 0xFFFFFFFF];
        back = frame.copy();
        bgIndex = [for (i in 0...160) 0];
    }

    public inline function currentLy():Int
    {
        // Line 153 reports 0 after its first M-cycle
        return (line == 153 && dot >= 4) ? 0 : line;
    }

    public function read(addr:Int):Int
    {
        return switch (addr)
        {
            case 0xFF40: lcdc;
            case 0xFF41: 0x80 | statEnable | (currentLy() == lyc ? 4 : 0) | mode;
            case 0xFF42: scy;
            case 0xFF43: scx;
            case 0xFF44: currentLy();
            case 0xFF45: lyc;
            case 0xFF47: bgp;
            case 0xFF48: obp0;
            case 0xFF49: obp1;
            case 0xFF4A: wy;
            case 0xFF4B: wx;
            default: 0xFF;
        };
    }

    public function write(addr:Int, v:Int):Void
    {
        switch (addr)
        {
            case 0xFF40:
                var wasOn = (lcdc & 0x80) != 0;
                lcdc = v;
                if (wasOn && (v & 0x80) == 0)
                {
                    line = 0; dot = 0; mode = 0;
                    windowLine = 0; windowArmed = false;
                    for (i in 0...frame.length) frame[i] = 0xFFFFFFFF;
                }
                else if (!wasOn && (v & 0x80) != 0)
                {
                    mode = 2;
                    updateStat();
                }
            case 0xFF41: statEnable = v & 0x78; updateStat();
            case 0xFF42: scy = v;
            case 0xFF43: scx = v;
            case 0xFF45: lyc = v; updateStat();
            case 0xFF47: bgp = v;
            case 0xFF48: obp0 = v;
            case 0xFF49: obp1 = v;
            case 0xFF4A: wy = v;
            case 0xFF4B: wx = v;
        }
    }

    public function tick(cycles:Int):Void
    {
        if ((lcdc & 0x80) == 0) return;
        dot += cycles;
        if (dot >= 456)
        {
            dot -= 456;
            line++;
            if (line > 153)
            {
                line = 0;
                windowLine = 0;
                windowArmed = false;
            }
            if (line == 144)
            {
                mode = 1;
                mmu.requestInterrupt(0x01);
                for (i in 0...back.length) frame[i] = back[i];
            }
            else if (line < 144) mode = 2;
        }
        if (line < 144)
        {
            if (mode == 2 && dot >= 80) mode = 3;
            if (mode == 3 && dot >= 252)
            {
                renderLine();
                mode = 0;
            }
        }
        updateStat();
    }

    /** The STAT interrupt fires only when the combined condition goes high. */
    function updateStat():Void
    {
        if ((lcdc & 0x80) == 0) return;
        var s = ((statEnable & 0x08) != 0 && mode == 0)
            || ((statEnable & 0x10) != 0 && mode == 1)
            || ((statEnable & 0x20) != 0 && mode == 2)
            || ((statEnable & 0x40) != 0 && currentLy() == lyc);
        if (s && !statLine) mmu.requestInterrupt(0x02);
        statLine = s;
    }

    function renderLine():Void
    {
        var y = line;
        var base = y * 160;
        var vram = mmu.mem;
        if (y == wy) windowArmed = true;
        var bgOn = (lcdc & 0x01) != 0;
        var winOn = bgOn && (lcdc & 0x20) != 0 && windowArmed && wx <= 166;

        var x = 0;
        while (x < 160)
        {
            var idx = 0;
            if (bgOn)
            {
                var map:Int;
                var mx:Int;
                var my:Int;
                if (winOn && x >= wx - 7)
                {
                    map = (lcdc & 0x40) != 0 ? 0x9C00 : 0x9800;
                    mx = x - (wx - 7);
                    my = windowLine;
                }
                else
                {
                    map = (lcdc & 0x08) != 0 ? 0x9C00 : 0x9800;
                    mx = (x + scx) & 0xFF;
                    my = (y + scy) & 0xFF;
                }
                var tile = vram.get(map + (my >> 3) * 32 + (mx >> 3));
                // 0x8000 unsigned addressing, or signed around 0x9000
                var addr = (lcdc & 0x10) != 0 ? 0x8000 + tile * 16 : 0x9000 + (tile < 128 ? tile : tile - 256) * 16;
                idx = pixel(addr + (my & 7) * 2, 7 - (mx & 7));
            }
            bgIndex[x] = idx;
            back[base + x] = bgOn ? SHADES[(bgp >> (idx * 2)) & 3] : 0xFFFFFFFF;
            x++;
        }
        if (winOn && wx - 7 < 160) windowLine++;
        if ((lcdc & 0x02) != 0) renderSprites(y);
    }

    inline function pixel(addr:Int, bit:Int):Int
    {
        return ((mmu.mem.get(addr) >> bit) & 1) | (((mmu.mem.get(addr + 1) >> bit) & 1) << 1);
    }

    function renderSprites(y:Int):Void
    {
        var oam = mmu.mem;
        var height = (lcdc & 0x04) != 0 ? 16 : 8;

        // The hardware picks the first 10 sprites on a line, in table order
        var found:Array<Int> = [];
        var i = 0;
        while (i < 40 && found.length < 10)
        {
            var top = oam.get(0xFE00 + i * 4) - 16;
            if (y >= top && y < top + height) found.push(i);
            i++;
        }
        if (found.length == 0) return;
        // Priority: smaller X first, then table order
        found.sort(function(p, q)
        {
            var d = oam.get(0xFE01 + p * 4) - oam.get(0xFE01 + q * 4);
            return d != 0 ? d : p - q;
        });

        // Draw lowest priority first so higher priority sprites overwrite
        var owner:Array<Int> = [for (n in 0...160) -1];
        var colour:Array<Int> = [for (n in 0...160) 0];
        var s = found.length - 1;
        while (s >= 0)
        {
            var off = 0xFE00 + found[s] * 4;
            var sx = oam.get(off + 1) - 8;
            var tile = oam.get(off + 2);
            var attr = oam.get(off + 3);
            var row = y - (oam.get(off) - 16);
            if ((attr & 0x40) != 0) row = height - 1 - row;
            if (height == 16) tile &= 0xFE;
            var addr = 0x8000 + tile * 16 + row * 2;
            var pal = (attr & 0x10) != 0 ? obp1 : obp0;
            for (k in 0...8)
            {
                var px = sx + k;
                if (px < 0 || px >= 160) continue;
                var c = pixel(addr, (attr & 0x20) != 0 ? k : 7 - k);
                if (c == 0) continue;
                owner[px] = attr;
                colour[px] = SHADES[(pal >> (c * 2)) & 3];
            }
            s--;
        }
        var base = y * 160;
        for (px in 0...160)
        {
            if (owner[px] < 0) continue;
            if ((owner[px] & 0x80) != 0 && bgIndex[px] != 0) continue; // behind background
            back[base + px] = colour[px];
        }
    }
}
