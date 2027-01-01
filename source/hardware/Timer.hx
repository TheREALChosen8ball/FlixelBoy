package hardware;

/**
 * DIV / TIMA / TMA / TAC. Everything is derived from one 16-bit counter, as on
 * the real chip: TIMA steps on a falling edge of a selected counter bit.
 */
class Timer
{
    var mmu:Mmu;
    var counter:Int = 0;
    var tima:Int = 0;
    var tma:Int = 0;
    var tac:Int = 0;
    var signal:Bool = false;
    var overflow:Bool = false; // TIMA overflowed; reload happens one M-cycle later

    static var BITS:Array<Int> = [9, 3, 5, 7];

    public function new(mmu:Mmu)
    {
        this.mmu = mmu;
    }

    public function read(addr:Int):Int
    {
        return switch (addr)
        {
            case 0xFF04: counter >> 8;
            case 0xFF05: tima;
            case 0xFF06: tma;
            case 0xFF07: tac | 0xF8;
            default: 0xFF;
        };
    }

    public function write(addr:Int, v:Int):Void
    {
        switch (addr)
        {
            case 0xFF04: setCounter(0);
            case 0xFF05: tima = v; overflow = false;
            case 0xFF06: tma = v;
            case 0xFF07: tac = v & 7; updateSignal();
        }
    }

    public function tick(cycles:Int):Void
    {
        var left = cycles;
        while (left > 0)
        {
            left -= 4;
            if (overflow)
            {
                overflow = false;
                tima = tma;
                mmu.requestInterrupt(0x04);
            }
            setCounter((counter + 4) & 0xFFFF);
        }
    }

    function setCounter(value:Int):Void
    {
        // The sound frame sequencer is clocked at 512 Hz by bit 12
        var apuEdge = (counter & 0x1000) != 0 && (value & 0x1000) == 0;
        counter = value;
        if (apuEdge) mmu.apu.clockSequencer();
        updateSignal();
    }

    function updateSignal():Void
    {
        var s = (tac & 4) != 0 && (counter & (1 << BITS[tac & 3])) != 0;
        if (signal && !s)
        {
            tima = (tima + 1) & 0xFF;
            if (tima == 0) overflow = true;
        }
        signal = s;
    }
}
