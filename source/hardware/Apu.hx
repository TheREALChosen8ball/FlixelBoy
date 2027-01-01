package hardware;

/**
 * Game Boy sound unit: two square channels (the first with frequency sweep),
 * a wave channel and a noise channel, mixed to 16-bit stereo.
 *
 * tick() runs with the CPU and appends interleaved L/R samples to `samples`;
 * the front end drains that array. The frame sequencer (length, envelope,
 * sweep) is clocked by the timer.
 */
class Apu
{
    static inline var CLOCK = 4194304.0;

    /** Interleaved stereo samples, -32768..32767. */
    public var samples:Array<Int> = [];
    public var sampleRate(default, null):Int;

    /** Small speed adjustment used by the front end to keep its queue level. */
    public var rateScale:Float = 1.0;

    var ch1:Channel = new Channel(64);
    var ch2:Channel = new Channel(64);
    var ch3:Channel = new Channel(256);
    var ch4:Channel = new Channel(64);

    var regs:Array<Int> = [for (i in 0...0x17) 0]; // FF10-FF26
    var wave:Array<Int> = [for (i in 0...16) 0];   // FF30-FF3F
    var power:Bool = false;
    var step:Int = 0; // next frame sequencer step

    var sweepTimer:Int = 0;
    var sweepShadow:Int = 0;
    var sweepOn:Bool = false;
    var sweepNegated:Bool = false;

    var lfsr:Int = 0x7FFF;

    var sampleClock:Float = 0;
    var accLeft:Float = 0;
    var accRight:Float = 0;
    var accCycles:Int = 0;
    var capLeft:Float = 0;
    var capRight:Float = 0;
    var capFactor:Float;

    static var DUTY:Array<Int> = [0x01, 0x81, 0x87, 0x7E]; // 12.5, 25, 50, 75 %
    static var NOISE_DIV:Array<Int> = [8, 16, 32, 48, 64, 80, 96, 112];
    // Bits that always read back as 1, FF10-FF26
    static var READ_MASK:Array<Int> = [
        0x80, 0x3F, 0x00, 0xFF, 0xBF,
        0xFF, 0x3F, 0x00, 0xFF, 0xBF,
        0x7F, 0xFF, 0x9F, 0xFF, 0xBF,
        0xFF, 0xFF, 0x00, 0x00, 0xBF,
        0x00, 0x00, 0x70
    ];

    public function new(sampleRate:Int = 44100)
    {
        this.sampleRate = sampleRate;
        capFactor = Math.pow(0.999958, CLOCK / sampleRate);
    }

    // ---------- registers ----------

    public function read(addr:Int):Int
    {
        if (addr >= 0xFF30)
        {
            // While channel 3 plays, the CPU sees the byte being played
            return wave[ch3.enabled ? (ch3.pos >> 1) : addr - 0xFF30];
        }
        if (addr > 0xFF26) return 0xFF;
        var i = addr - 0xFF10;
        if (i == 0x16)
        {
            return 0x70 | (power ? 0x80 : 0) | (ch1.enabled ? 1 : 0) | (ch2.enabled ? 2 : 0)
                | (ch3.enabled ? 4 : 0) | (ch4.enabled ? 8 : 0);
        }
        return regs[i] | READ_MASK[i];
    }

    public function write(addr:Int, v:Int):Void
    {
        if (addr >= 0xFF30)
        {
            wave[ch3.enabled ? (ch3.pos >> 1) : addr - 0xFF30] = v;
            return;
        }
        if (addr > 0xFF26) return;
        var i = addr - 0xFF10;
        if (i == 0x16) { setPower((v & 0x80) != 0); return; }
        if (!power)
        {
            // On DMG the length counters stay writable while powered off
            switch (addr)
            {
                case 0xFF11: ch1.length = 64 - (v & 0x3F);
                case 0xFF16: ch2.length = 64 - (v & 0x3F);
                case 0xFF1B: ch3.length = 256 - v;
                case 0xFF20: ch4.length = 64 - (v & 0x3F);
            }
            return;
        }
        var old = regs[i];
        regs[i] = v;
        switch (addr)
        {
            case 0xFF10:
                // Leaving subtract mode after using it silences the channel
                if (sweepNegated && (old & 0x08) != 0 && (v & 0x08) == 0) ch1.enabled = false;
            case 0xFF11: ch1.length = 64 - (v & 0x3F);
            case 0xFF12: setDac(ch1, (v & 0xF8) != 0);
            case 0xFF14: control(ch1, old, v);
            case 0xFF16: ch2.length = 64 - (v & 0x3F);
            case 0xFF17: setDac(ch2, (v & 0xF8) != 0);
            case 0xFF19: control(ch2, old, v);
            case 0xFF1A: setDac(ch3, (v & 0x80) != 0);
            case 0xFF1B: ch3.length = 256 - v;
            case 0xFF1E: control(ch3, old, v);
            case 0xFF20: ch4.length = 64 - (v & 0x3F);
            case 0xFF21: setDac(ch4, (v & 0xF8) != 0);
            case 0xFF23: control(ch4, old, v);
        }
    }

    function setPower(on:Bool):Void
    {
        if (power && !on)
        {
            for (i in 0...0x16) regs[i] = 0;
            for (ch in [ch1, ch2, ch3, ch4]) { ch.enabled = false; ch.dac = false; }
        }
        else if (!power && on)
        {
            step = 0;
            ch1.pos = ch2.pos = ch3.pos = 0;
        }
        power = on;
    }

    function setDac(ch:Channel, on:Bool):Void
    {
        ch.dac = on;
        if (!on) ch.enabled = false;
    }

    inline function frequency(lowReg:Int):Int
    {
        return regs[lowReg] | ((regs[lowReg + 1] & 7) << 8);
    }

    /** NRx4 write: length enable (bit 6) and trigger (bit 7). */
    function control(ch:Channel, old:Int, v:Int):Void
    {
        // Enabling length in the first half of a length period clocks it once
        var firstHalf = (step & 1) != 0;
        var lengthOn = (v & 0x40) != 0;
        if (firstHalf && lengthOn && (old & 0x40) == 0 && ch.length > 0)
        {
            ch.length--;
            if (ch.length == 0) ch.enabled = false;
        }
        if ((v & 0x80) == 0) return;

        ch.enabled = ch.dac;
        if (ch.length == 0)
        {
            ch.length = ch.maxLength;
            if (firstHalf && lengthOn) ch.length--;
        }

        if (ch == ch3)
        {
            ch3.pos = 0;
            ch3.timer = (2048 - frequency(0x0D)) * 2 + 6;
            return;
        }

        var env = regs[ch == ch1 ? 2 : (ch == ch2 ? 7 : 0x11)];
        ch.volume = env >> 4;
        ch.envTimer = (env & 7) == 0 ? 8 : (env & 7);

        if (ch == ch4)
        {
            lfsr = 0x7FFF;
            ch4.timer = noisePeriod();
            return;
        }

        ch.timer = (2048 - frequency(ch == ch1 ? 3 : 8)) * 4;

        if (ch == ch1)
        {
            var period = (regs[0] >> 4) & 7;
            var shift = regs[0] & 7;
            sweepShadow = frequency(3);
            sweepTimer = period == 0 ? 8 : period;
            sweepOn = period != 0 || shift != 0;
            sweepNegated = false;
            if (shift != 0) sweepTarget();
        }
    }

    function sweepTarget():Int
    {
        var delta = sweepShadow >> (regs[0] & 7);
        var target = sweepShadow + delta;
        if ((regs[0] & 0x08) != 0)
        {
            target = sweepShadow - delta;
            sweepNegated = true;
        }
        if (target > 2047) ch1.enabled = false;
        return target;
    }

    // ---------- frame sequencer (512 Hz) ----------

    public function clockSequencer():Void
    {
        if (!power) return;
        if ((step & 1) == 0)
        {
            clockLength(ch1, 0x04);
            clockLength(ch2, 0x09);
            clockLength(ch3, 0x0E);
            clockLength(ch4, 0x13);
        }
        if (step == 2 || step == 6) clockSweep();
        if (step == 7)
        {
            clockEnvelope(ch1, 0x02);
            clockEnvelope(ch2, 0x07);
            clockEnvelope(ch4, 0x11);
        }
        step = (step + 1) & 7;
    }

    function clockLength(ch:Channel, ctrlReg:Int):Void
    {
        if ((regs[ctrlReg] & 0x40) == 0 || ch.length == 0) return;
        ch.length--;
        if (ch.length == 0) ch.enabled = false;
    }

    function clockEnvelope(ch:Channel, reg:Int):Void
    {
        var period = regs[reg] & 7;
        if (period == 0) return;
        if (--ch.envTimer > 0) return;
        ch.envTimer = period;
        if ((regs[reg] & 0x08) != 0) { if (ch.volume < 15) ch.volume++; }
        else if (ch.volume > 0) ch.volume--;
    }

    function clockSweep():Void
    {
        if (--sweepTimer > 0) return;
        var period = (regs[0] >> 4) & 7;
        sweepTimer = period == 0 ? 8 : period;
        if (!sweepOn || period == 0) return;
        var target = sweepTarget();
        if (target <= 2047 && (regs[0] & 7) != 0)
        {
            sweepShadow = target;
            regs[3] = target & 0xFF;
            regs[4] = (regs[4] & ~7) | (target >> 8);
            sweepTarget(); // second overflow check
        }
    }

    // ---------- sound generation ----------

    inline function noisePeriod():Int
    {
        return NOISE_DIV[regs[0x12] & 7] << (regs[0x12] >> 4);
    }

    function run(cycles:Int):Void
    {
        if (ch1.enabled)
        {
            ch1.timer -= cycles;
            while (ch1.timer <= 0) { ch1.timer += (2048 - frequency(3)) * 4; ch1.pos = (ch1.pos + 1) & 7; }
        }
        if (ch2.enabled)
        {
            ch2.timer -= cycles;
            while (ch2.timer <= 0) { ch2.timer += (2048 - frequency(8)) * 4; ch2.pos = (ch2.pos + 1) & 7; }
        }
        if (ch3.enabled)
        {
            ch3.timer -= cycles;
            while (ch3.timer <= 0) { ch3.timer += (2048 - frequency(0x0D)) * 2; ch3.pos = (ch3.pos + 1) & 31; }
        }
        if (ch4.enabled && (regs[0x12] >> 4) < 14)
        {
            ch4.timer -= cycles;
            while (ch4.timer <= 0)
            {
                ch4.timer += noisePeriod();
                var bit = (lfsr ^ (lfsr >> 1)) & 1;
                lfsr = (lfsr >> 1) | (bit << 14);
                if ((regs[0x12] & 0x08) != 0) lfsr = (lfsr & ~0x40) | (bit << 6);
            }
        }
    }

    /** Convert a 0-15 channel level to the DAC's -1..1 output. */
    inline function dacOut(ch:Channel, level:Int):Float
    {
        return ch.dac ? (ch.enabled ? level : 0) / 7.5 - 1.0 : 0.0;
    }

    public function tick(cycles:Int):Void
    {
        if (power) run(cycles);

        var o1 = dacOut(ch1, ((DUTY[regs[1] >> 6] >> ch1.pos) & 1) * ch1.volume);
        var o2 = dacOut(ch2, ((DUTY[regs[6] >> 6] >> ch2.pos) & 1) * ch2.volume);
        var level3 = 0;
        var shift = (regs[0x0C] >> 5) & 3;
        if (shift != 0)
        {
            var byte = wave[ch3.pos >> 1];
            level3 = ((ch3.pos & 1) == 0 ? byte >> 4 : byte & 0x0F) >> (shift - 1);
        }
        var o3 = dacOut(ch3, level3);
        var o4 = dacOut(ch4, (~lfsr & 1) * ch4.volume);

        var pan = regs[0x15];
        var left = 0.0;
        var right = 0.0;
        if ((pan & 0x10) != 0) left += o1;
        if ((pan & 0x20) != 0) left += o2;
        if ((pan & 0x40) != 0) left += o3;
        if ((pan & 0x80) != 0) left += o4;
        if ((pan & 0x01) != 0) right += o1;
        if ((pan & 0x02) != 0) right += o2;
        if ((pan & 0x04) != 0) right += o3;
        if ((pan & 0x08) != 0) right += o4;
        accLeft += left * (((regs[0x14] >> 4) & 7) + 1) * cycles;
        accRight += right * ((regs[0x14] & 7) + 1) * cycles;
        accCycles += cycles;

        sampleClock += cycles * sampleRate * rateScale;
        if (sampleClock >= CLOCK)
        {
            sampleClock -= CLOCK;
            // Average over the sample period (reduces aliasing), then remove DC
            var l = accLeft / (accCycles * 32.0);
            var r = accRight / (accCycles * 32.0);
            var outL = l - capLeft;
            var outR = r - capRight;
            capLeft = l - outL * capFactor;
            capRight = r - outR * capFactor;
            samples.push(clamp(outL));
            samples.push(clamp(outR));
            if (samples.length > sampleRate) samples.resize(0); // nobody is listening
            accLeft = accRight = 0;
            accCycles = 0;
        }
    }

    inline function clamp(v:Float):Int
    {
        var s = Std.int(v * 20000);
        return s > 32767 ? 32767 : (s < -32768 ? -32768 : s);
    }
}

private class Channel
{
    public var enabled:Bool = false;
    public var dac:Bool = false;
    public var length:Int = 0;
    public var maxLength:Int;
    public var timer:Int = 0;
    public var pos:Int = 0;
    public var volume:Int = 0;
    public var envTimer:Int = 0;

    public function new(maxLength:Int)
    {
        this.maxLength = maxLength;
    }
}
