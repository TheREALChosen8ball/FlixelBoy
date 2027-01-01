package hardware.cpu;

import hardware.Mmu;

/** Game Boy CPU (LR35902): a Z80-like 8-bit processor with classic GB cycle timing. */
class Cpu
{
    public var mmu:Mmu;

    // Registers
    public var a:Int = 0;
    public var b:Int = 0;
    public var c:Int = 0;
    public var d:Int = 0;
    public var e:Int = 0;
    public var h:Int = 0;
    public var l:Int = 0;
    public var f:Int = 0; // flags: Z=0x80, N=0x40, H=0x20, C=0x10
    public var pc:Int = 0x0000; // BIOS starts at 0x0000
    public var sp:Int = 0xFFFE;

    public var halted:Bool = false;
    public var stop:Bool = false;
    public var ime:Bool = false; // interrupt master enable
    public var eiDelay:Bool = false; // EI takes effect after next instruction
    var haltBug:Bool = false;
    var ticked:Int = 0; // cycles already spent in the current step

    public function new(mmu:Mmu)
    {
        this.mmu = mmu;
    }

    // ---------- register pair accessors ----------

    public function bc():Int { return (b << 8) | c; }
    public function setBC(v:Int):Void { b = (v >> 8) & 0xFF; c = v & 0xFF; }
    public function de():Int { return (d << 8) | e; }
    public function setDE(v:Int):Void { d = (v >> 8) & 0xFF; e = v & 0xFF; }
    public function hl():Int { return (h << 8) | l; }
    public function setHL(v:Int):Void { h = (v >> 8) & 0xFF; l = v & 0xFF; }
    public function af():Int { return (a << 8) | (f & 0xF0); }
    public function setAF(v:Int):Void { a = (v >> 8) & 0xFF; f = v & 0xF0; }

    // ---------- flag helpers ----------

    public function getZ():Bool { return (f & 0x80) != 0; }
    public function getN():Bool { return (f & 0x40) != 0; }
    public function getH():Bool { return (f & 0x20) != 0; }
    public function getC():Bool { return (f & 0x10) != 0; }

    public function setZ(v:Bool):Void { f = v ? (f | 0x80) : (f & ~0x80); }
    public function setN(v:Bool):Void { f = v ? (f | 0x40) : (f & ~0x40); }
    public function setH(v:Bool):Void { f = v ? (f | 0x20) : (f & ~0x20); }
    public function setC(v:Bool):Void { f = v ? (f | 0x10) : (f & ~0x10); }

    // ---------- register indirection ----------

    public function getR(r:Int):Int
    {
        switch (r)
        {
            case 0: return b;
            case 1: return c;
            case 2: return d;
            case 3: return e;
            case 4: return h;
            case 5: return l;
            case 6: return rd(hl()); // (HL)
            case 7: return a;
        }
        return 0;
    }

    public function setR(r:Int, value:Int):Void
    {
        var v = value & 0xFF;
        switch (r)
        {
            case 0: b = v;
            case 1: c = v;
            case 2: d = v;
            case 3: e = v;
            case 4: h = v;
            case 5: l = v;
            case 6: wr(hl(), v); // (HL)
            case 7: a = v;
        }
    }

    // ---------- 8-bit ALU ----------

    public function add8(value:Int):Void
    {
        var res = a + value;
        setC(res > 0xFF);
        setH(((a & 0x0F) + (value & 0x0F)) > 0x0F);
        setZ((res & 0xFF) == 0);
        setN(false);
        a = res & 0xFF;
    }

    public function adc8(value:Int):Void
    {
        var carry = getC() ? 1 : 0;
        var res = a + value + carry;
        setC(res > 0xFF);
        var hLo = (a & 0x0F) + (value & 0x0F) + carry;
        setH(hLo > 0x0F);
        setZ((res & 0xFF) == 0);
        setN(false);
        a = res & 0xFF;
    }

    public function sub8(value:Int):Void
    {
        var res = a - value;
        setC(res < 0);
        setH(((a & 0x0F) - (value & 0x0F)) < 0);
        setZ((res & 0xFF) == 0);
        setN(true);
        a = res & 0xFF;
    }

    public function sbc8(value:Int):Void
    {
        var carry = getC() ? 1 : 0;
        var res = a - value - carry;
        setC(res < 0);
        var hLo = (a & 0x0F) - (value & 0x0F) - carry;
        setH(hLo < 0);
        setZ((res & 0xFF) == 0);
        setN(true);
        a = res & 0xFF;
    }

    public function and8(value:Int):Void
    {
        a = a & value;
        setZ(a == 0);
        setN(false);
        setH(true);
        setC(false);
    }

    public function xor8(value:Int):Void
    {
        a = a ^ value;
        setZ(a == 0);
        setN(false);
        setH(false);
        setC(false);
    }

    public function or8(value:Int):Void
    {
        a = a | value;
        setZ(a == 0);
        setN(false);
        setH(false);
        setC(false);
    }

    public function cp8(value:Int):Void
    {
        var res = a - value;
        setC(res < 0);
        setH(((a & 0x0F) - (value & 0x0F)) < 0);
        setZ((res & 0xFF) == 0);
        setN(true);
    }

    public function inc8(value:Int):Int
    {
        var res = (value + 1) & 0xFF;
        setZ(res == 0);
        setN(false);
        setH(((value & 0x0F) + 1) > 0x0F);
        return res;
    }

    public function dec8(value:Int):Int
    {
        var res = (value - 1) & 0xFF;
        setZ(res == 0);
        setN(true);
        setH(((value & 0x0F) - 1) < 0);
        return res;
    }

    // ---------- 16-bit ALU ----------

    public function add16(hl:Int, ss:Int):Int
    {
        var res = hl + ss;
        setC(res > 0xFFFF);
        setH(((hl & 0xFFF) + (ss & 0xFFF)) > 0xFFF);
        setN(false);
        return res & 0xFFFF;
    }

    public function addSp8(e8:Int):Void
    {
        var signed = e8 < 128 ? e8 : e8 - 256;
        var res = sp + signed;
        setC(((sp & 0xFF) + (e8 & 0xFF)) > 0xFF);
        setH(((sp & 0x0F) + (e8 & 0x0F)) > 0x0F);
        setZ(false);
        setN(false);
        sp = res & 0xFFFF;
    }

    public function ldhlSpE8():Int
    {
        var signed = readSigned8();
        var res = (sp + signed) & 0xFFFF;
        setC(((sp & 0xFF) + (signed & 0xFF)) > 0xFF);
        setH(((sp & 0x0F) + (signed & 0x0F)) > 0x0F);
        setZ(false);
        setN(false);
        setHL(res);
        return 12;
    }

    // ---------- rotates ----------

    public function rlca():Void
    {
        var bit7 = (a & 0x80) != 0;
        a = ((a << 1) | (bit7 ? 1 : 0)) & 0xFF;
        setZ(false); setN(false); setH(false); setC(bit7);
    }

    public function rrca():Void
    {
        var bit0 = (a & 0x01) != 0;
        a = ((a >> 1) | (bit0 ? 0x80 : 0)) & 0xFF;
        setZ(false); setN(false); setH(false); setC(bit0);
    }

    public function rla():Void
    {
        var oldC = getC();
        var bit7 = (a & 0x80) != 0;
        a = ((a << 1) | (oldC ? 1 : 0)) & 0xFF;
        setZ(false); setN(false); setH(false); setC(bit7);
    }

    public function rra():Void
    {
        var oldC = getC();
        var bit0 = (a & 0x01) != 0;
        a = ((a >> 1) | (oldC ? 0x80 : 0)) & 0xFF;
        setZ(false); setN(false); setH(false); setC(bit0);
    }

    public function rlc(value:Int):Int
    {
        var bit7 = (value & 0x80) != 0;
        var res = ((value << 1) | (bit7 ? 1 : 0)) & 0xFF;
        setZ(res == 0); setN(false); setH(false); setC(bit7);
        return res;
    }

    public function rrc(value:Int):Int
    {
        var bit0 = (value & 0x01) != 0;
        var res = ((value >> 1) | (bit0 ? 0x80 : 0)) & 0xFF;
        setZ(res == 0); setN(false); setH(false); setC(bit0);
        return res;
    }

    public function rl(value:Int):Int
    {
        var oldC = getC();
        var bit7 = (value & 0x80) != 0;
        var res = ((value << 1) | (oldC ? 1 : 0)) & 0xFF;
        setZ(res == 0); setN(false); setH(false); setC(bit7);
        return res;
    }

    public function rr(value:Int):Int
    {
        var oldC = getC();
        var bit0 = (value & 0x01) != 0;
        var res = ((value >> 1) | (oldC ? 0x80 : 0)) & 0xFF;
        setZ(res == 0); setN(false); setH(false); setC(bit0);
        return res;
    }

    public function sla(value:Int):Int
    {
        var bit7 = (value & 0x80) != 0;
        var res = ((value << 1) & 0xFF);
        setZ(res == 0); setN(false); setH(false); setC(bit7);
        return res;
    }

    public function sra(value:Int):Int
    {
        var bit0 = (value & 0x01) != 0;
        var res = ((value >> 1) | (value & 0x80)) & 0xFF;
        setZ(res == 0); setN(false); setH(false); setC(bit0);
        return res;
    }

    public function swap(value:Int):Int
    {
        var res = ((value >> 4) | (value << 4)) & 0xFF;
        setZ(res == 0); setN(false); setH(false); setC(false);
        return res;
    }

    public function srl(value:Int):Int
    {
        var bit0 = (value & 0x01) != 0;
        var res = (value >> 1) & 0xFF;
        setZ(res == 0); setN(false); setH(false); setC(bit0);
        return res;
    }

    // ---------- bit ops ----------

    public function bit(bit:Int, value:Int):Void
    {
        setZ(((value >> bit) & 1) == 0);
        setN(false);
        setH(true);
    }

    public function resOp(value:Int, bit:Int):Int { return value & ~(1 << bit); }
    public function setBitOp(value:Int, bit:Int):Int { return value | (1 << bit); }

    // ---------- DAA ----------

    public function daa():Void
    {
        var val = a;
        var c = getC();
        if (!getN())
        {
            var adjust = 0;
            if (getH() || (val & 0x0F) > 0x09) adjust = 0x06;
            if (c || val > 0x99) { adjust |= 0x60; c = true; }
            val = (val + adjust) & 0xFF;
        }
        else
        {
            if (getH()) val = (val - 0x06) & 0xFF;
            if (c) val = (val - 0x60) & 0xFF;
        }
        setC(c);
        setH(false);
        setZ(val == 0);
        a = val;
    }

    // ---------- timed memory access ----------

    /** Let the rest of the machine run for `n` clock cycles. */
    inline function idle(n:Int):Void
    {
        ticked += n;
        mmu.tick(n);
    }

    function rd(addr:Int):Int { idle(4); return mmu.read(addr); }
    function wr(addr:Int, v:Int):Void { idle(4); mmu.write(addr, v); }
    function wr16(addr:Int, v:Int):Void { wr(addr, v & 0xFF); wr((addr + 1) & 0xFFFF, (v >> 8) & 0xFF); }

    // ---------- interrupt handling ----------

    inline function pendingInterrupts():Int
    {
        return mmu.ifReg & mmu.ieReg & 0x1F;
    }

    /** Jump to the handler of the highest priority pending interrupt. */
    function serviceInterrupt(pending:Int):Void
    {
        var bit = 0;
        while ((pending & (1 << bit)) == 0) bit++;
        mmu.ifReg &= ~(1 << bit);
        ime = false;
        idle(4);
        push16(pc);
        pc = 0x40 + bit * 8; // VBlank, STAT, Timer, Serial, Joypad
    }

    // ---------- immediate helpers ----------

    public function read8Imm():Int { var v = rd(pc); pc = (pc + 1) & 0xFFFF; return v; }
    public function read16Imm():Int { var lo = rd(pc); var hi = rd(pc + 1); pc = (pc + 2) & 0xFFFF; return lo | (hi << 8); }
    public function readSigned8():Int { var v = read8Imm(); return v < 128 ? v : v - 256; }

    public function push16(value:Int):Void
    {
        idle(4);
        sp = (sp - 1) & 0xFFFF;
        wr(sp, (value >> 8) & 0xFF);
        sp = (sp - 1) & 0xFFFF;
        wr(sp, value & 0xFF);
    }

    public function pop16():Int
    {
        var lo = rd(sp);
        sp = (sp + 1) & 0xFFFF;
        var hi = rd(sp);
        sp = (sp + 1) & 0xFFFF;
        return lo | (hi << 8);
    }

    // ---------- step ----------

    /** Execute one instruction (or interrupt dispatch) and return cycles used. */
    public function step():Int
    {
        ticked = 0;
        var pending = pendingInterrupts();

        if (halted)
        {
            // HALT ends on any enabled interrupt request, even with IME off
            if (pending == 0) { idle(4); return 4; }
            halted = false;
        }

        if (ime && pending != 0)
        {
            serviceInterrupt(pending);
            if (ticked < 20) idle(20 - ticked);
            return ticked;
        }

        if (eiDelay)
        {
            eiDelay = false;
            ime = true;
        }

        var op = rd(pc);
        if (haltBug) haltBug = false; // PC fails to advance once
        else pc = (pc + 1) & 0xFFFF;

        var total = exec(op);
        if (total > ticked) idle(total - ticked);
        return ticked;
    }

    public function exec(op:Int):Int
    {
        // ----- CB-prefixed bit instructions -----
        if (op == 0xCB)
        {
            var cbop = rd(pc);
            pc = (pc + 1) & 0xFFFF;
            return execCB(cbop);
        }

        switch (op)
        {
            // NOP
            case 0x00: return 4;

            // STOP (two bytes; treated as a short pause)
            case 0x10: pc = (pc + 1) & 0xFFFF; return 4;

            // LD BC, d16
            case 0x01: setBC(read16Imm()); return 12;
            // LD (BC), A
            case 0x02: wr(bc(), a); return 8;
            // INC BC
            case 0x03: setBC((bc() + 1) & 0xFFFF); return 8;
            // INC B
            case 0x04: b = inc8(b); return 4;
            // DEC B
            case 0x05: b = dec8(b); return 4;
            // LD B, d8
            case 0x06: b = read8Imm(); return 8;
            // RLCA
            case 0x07: rlca(); return 4;
            // LD (a16), SP
            case 0x08: { var a16 = read16Imm(); wr16(a16, sp); return 20; }
            // ADD HL, BC
            case 0x09: setHL(add16(hl(), bc())); return 8;
            // LD A, (BC)
            case 0x0A: a = rd(bc()); return 8;
            // DEC BC
            case 0x0B: setBC((bc() - 1) & 0xFFFF); return 8;
            // INC C
            case 0x0C: c = inc8(c); return 4;
            // DEC C
            case 0x0D: c = dec8(c); return 4;
            // LD C, d8
            case 0x0E: c = read8Imm(); return 8;
            // RRCA
            case 0x0F: rrca(); return 4;

            // LD DE, d16
            case 0x11: setDE(read16Imm()); return 12;
            // LD (DE), A
            case 0x12: wr(de(), a); return 8;
            // INC DE
            case 0x13: setDE((de() + 1) & 0xFFFF); return 8;
            // INC D
            case 0x14: d = inc8(d); return 4;
            // DEC D
            case 0x15: d = dec8(d); return 4;
            // LD D, d8
            case 0x16: d = read8Imm(); return 8;
            // RLA
            case 0x17: rla(); return 4;
            // JR r8
            case 0x18: { var off = readSigned8(); pc = (pc + off) & 0xFFFF; return 12; }
            // ADD HL, DE
            case 0x19: setHL(add16(hl(), de())); return 8;
            // LD A, (DE)
            case 0x1A: a = rd(de()); return 8;
            // DEC DE
            case 0x1B: setDE((de() - 1) & 0xFFFF); return 8;
            // INC E
            case 0x1C: e = inc8(e); return 4;
            // DEC E
            case 0x1D: e = dec8(e); return 4;
            // LD E, d8
            case 0x1E: e = read8Imm(); return 8;
            // RRA
            case 0x1F: rra(); return 4;

            // JR NZ, r8
            case 0x20: { var off = readSigned8(); if (!getZ()) { pc = (pc + off) & 0xFFFF; return 12; } return 8; }
            // LD HL, d16
            case 0x21: setHL(read16Imm()); return 12;
            // LD (HL+), A
            case 0x22: wr(hl(), a); setHL((hl() + 1) & 0xFFFF); return 8;
            // INC HL
            case 0x23: setHL((hl() + 1) & 0xFFFF); return 8;
            // INC H
            case 0x24: h = inc8(h); return 4;
            // DEC H
            case 0x25: h = dec8(h); return 4;
            // LD H, d8
            case 0x26: h = read8Imm(); return 8;
            // DAA
            case 0x27: daa(); return 4;
            // JR Z, r8
            case 0x28: { var off = readSigned8(); if (getZ()) { pc = (pc + off) & 0xFFFF; return 12; } return 8; }
            // ADD HL, HL
            case 0x29: setHL(add16(hl(), hl())); return 8;
            // LD A, (HL+)
            case 0x2A: a = rd(hl()); setHL((hl() + 1) & 0xFFFF); return 8;
            // DEC HL
            case 0x2B: setHL((hl() - 1) & 0xFFFF); return 8;
            // INC L
            case 0x2C: l = inc8(l); return 4;
            // DEC L
            case 0x2D: l = dec8(l); return 4;
            // LD L, d8
            case 0x2E: l = read8Imm(); return 8;
            // CPL
            case 0x2F: a = (~a) & 0xFF; setN(true); setH(true); return 4;

            // JR NC, r8
            case 0x30: { var off = readSigned8(); if (!getC()) { pc = (pc + off) & 0xFFFF; return 12; } return 8; }
            // LD SP, d16
            case 0x31: sp = read16Imm(); return 12;
            // LD (HL-), A
            case 0x32: wr(hl(), a); setHL((hl() - 1) & 0xFFFF); return 8;
            // INC SP
            case 0x33: sp = (sp + 1) & 0xFFFF; return 8;
            // INC (HL)
            case 0x34: var v34 = rd(hl()); wr(hl(), inc8(v34)); return 12;
            // DEC (HL)
            case 0x35: var v35 = rd(hl()); wr(hl(), dec8(v35)); return 12;
            // LD (HL), d8
            case 0x36: wr(hl(), read8Imm()); return 12;
            // SCF
            case 0x37: setN(false); setH(false); setC(true); return 4;
            // JR C, r8
            case 0x38: { var off = readSigned8(); if (getC()) { pc = (pc + off) & 0xFFFF; return 12; } return 8; }
            // ADD HL, SP
            case 0x39: setHL(add16(hl(), sp)); return 8;
            // LD A, (HL-)
            case 0x3A: a = rd(hl()); setHL((hl() - 1) & 0xFFFF); return 8;
            // DEC SP
            case 0x3B: sp = (sp - 1) & 0xFFFF; return 8;
            // INC A
            case 0x3C: a = inc8(a); return 4;
            // DEC A
            case 0x3D: a = dec8(a); return 4;
            // LD A, d8
            case 0x3E: a = read8Imm(); return 8;
            // CCF
            case 0x3F: setN(false); setH(false); setC(!getC()); return 4;

            // LD r, r'  (0x40-0x7F)
            case 0x40: return 4; // LD B, B
            case 0x41: b = c; return 4;
            case 0x42: b = d; return 4;
            case 0x43: b = e; return 4;
            case 0x44: b = h; return 4;
            case 0x45: b = l; return 4;
            case 0x46: b = rd(hl()); return 8;
            case 0x47: b = a; return 4;
            case 0x48: c = b; return 4;
            case 0x49: return 4; // LD C, C
            case 0x4A: c = d; return 4;
            case 0x4B: c = e; return 4;
            case 0x4C: c = h; return 4;
            case 0x4D: c = l; return 4;
            case 0x4E: c = rd(hl()); return 8;
            case 0x4F: c = a; return 4;
            case 0x50: d = b; return 4;
            case 0x51: d = c; return 4;
            case 0x52: return 4; // LD D, D
            case 0x53: d = e; return 4;
            case 0x54: d = h; return 4;
            case 0x55: d = l; return 4;
            case 0x56: d = rd(hl()); return 8;
            case 0x57: d = a; return 4;
            case 0x58: e = b; return 4;
            case 0x59: e = c; return 4;
            case 0x5A: e = d; return 4;
            case 0x5B: return 4; // LD E, E
            case 0x5C: e = h; return 4;
            case 0x5D: e = l; return 4;
            case 0x5E: e = rd(hl()); return 8;
            case 0x5F: e = a; return 4;
            case 0x60: h = b; return 4;
            case 0x61: h = c; return 4;
            case 0x62: h = d; return 4;
            case 0x63: h = e; return 4;
            case 0x64: return 4; // LD H, H
            case 0x65: h = l; return 4;
            case 0x66: h = rd(hl()); return 8;
            case 0x67: h = a; return 4;
            case 0x68: l = b; return 4;
            case 0x69: l = c; return 4;
            case 0x6A: l = d; return 4;
            case 0x6B: l = e; return 4;
            case 0x6C: l = h; return 4;
            case 0x6D: return 4; // LD L, L
            case 0x6E: l = rd(hl()); return 8;
            case 0x6F: l = a; return 4;
            case 0x70: wr(hl(), b); return 8;
            case 0x71: wr(hl(), c); return 8;
            case 0x72: wr(hl(), d); return 8;
            case 0x73: wr(hl(), e); return 8;
            case 0x74: wr(hl(), h); return 8;
            case 0x75: wr(hl(), l); return 8;
            case 0x76: // HALT
                if (!ime && pendingInterrupts() != 0) haltBug = true;
                else halted = true;
                return 4;
            case 0x77: wr(hl(), a); return 8;
            case 0x78: a = b; return 4;
            case 0x79: a = c; return 4;
            case 0x7A: a = d; return 4;
            case 0x7B: a = e; return 4;
            case 0x7C: a = h; return 4;
            case 0x7D: a = l; return 4;
            case 0x7E: a = rd(hl()); return 8;
            case 0x7F: return 4; // LD A, A

            // 8-bit ALU with A (0x80-0xBF)
            case 0x80: add8(b); return 4;
            case 0x81: add8(c); return 4;
            case 0x82: add8(d); return 4;
            case 0x83: add8(e); return 4;
            case 0x84: add8(h); return 4;
            case 0x85: add8(l); return 4;
            case 0x86: add8(rd(hl())); return 8;
            case 0x87: add8(a); return 4;
            case 0x88: adc8(b); return 4;
            case 0x89: adc8(c); return 4;
            case 0x8A: adc8(d); return 4;
            case 0x8B: adc8(e); return 4;
            case 0x8C: adc8(h); return 4;
            case 0x8D: adc8(l); return 4;
            case 0x8E: adc8(rd(hl())); return 8;
            case 0x8F: adc8(a); return 4;
            case 0x90: sub8(b); return 4;
            case 0x91: sub8(c); return 4;
            case 0x92: sub8(d); return 4;
            case 0x93: sub8(e); return 4;
            case 0x94: sub8(h); return 4;
            case 0x95: sub8(l); return 4;
            case 0x96: sub8(rd(hl())); return 8;
            case 0x97: sub8(a); return 4;
            case 0x98: sbc8(b); return 4;
            case 0x99: sbc8(c); return 4;
            case 0x9A: sbc8(d); return 4;
            case 0x9B: sbc8(e); return 4;
            case 0x9C: sbc8(h); return 4;
            case 0x9D: sbc8(l); return 4;
            case 0x9E: sbc8(rd(hl())); return 8;
            case 0x9F: sbc8(a); return 4;
            case 0xA0: and8(b); return 4;
            case 0xA1: and8(c); return 4;
            case 0xA2: and8(d); return 4;
            case 0xA3: and8(e); return 4;
            case 0xA4: and8(h); return 4;
            case 0xA5: and8(l); return 4;
            case 0xA6: and8(rd(hl())); return 8;
            case 0xA7: and8(a); return 4;
            case 0xA8: xor8(b); return 4;
            case 0xA9: xor8(c); return 4;
            case 0xAA: xor8(d); return 4;
            case 0xAB: xor8(e); return 4;
            case 0xAC: xor8(h); return 4;
            case 0xAD: xor8(l); return 4;
            case 0xAE: xor8(rd(hl())); return 8;
            case 0xAF: xor8(a); return 4;
            case 0xB0: or8(b); return 4;
            case 0xB1: or8(c); return 4;
            case 0xB2: or8(d); return 4;
            case 0xB3: or8(e); return 4;
            case 0xB4: or8(h); return 4;
            case 0xB5: or8(l); return 4;
            case 0xB6: or8(rd(hl())); return 8;
            case 0xB7: or8(a); return 4;
            case 0xB8: cp8(b); return 4;
            case 0xB9: cp8(c); return 4;
            case 0xBA: cp8(d); return 4;
            case 0xBB: cp8(e); return 4;
            case 0xBC: cp8(h); return 4;
            case 0xBD: cp8(l); return 4;
            case 0xBE: cp8(rd(hl())); return 8;
            case 0xBF: cp8(a); return 4;

            // RET / JP / CALL / RST (0xC0-0xFF)
            case 0xC0: return retCond(!getZ()); // RET NZ
            case 0xC1: var p1 = pop16(); b = (p1 >> 8) & 0xFF; c = p1 & 0xFF; return 12; // POP BC
            case 0xC2: return jpCond(!getZ()); // JP NZ, a16
            case 0xC3: jpImm(); return 16; // JP a16
            case 0xC4: return callCond(!getZ()); // CALL NZ, a16
            case 0xC5: push16(bc()); return 16; // PUSH BC
            case 0xC6: add8(read8Imm()); return 8; // ADD A, d8
            case 0xC7: rst(0x00); return 16; // RST 00
            case 0xC8: return retCond(getZ()); // RET Z
            case 0xC9: return ret(); // RET
            case 0xCA: return jpCond(getZ()); // JP Z, a16
            case 0xCB: return 0; // handled above (CB prefix) - unreachable
            case 0xCC: return callCond(getZ()); // CALL Z, a16
            case 0xCD: callImm(); return 24; // CALL a16
            case 0xCE: adc8(read8Imm()); return 8; // ADC A, d8
            case 0xCF: rst(0x08); return 16; // RST 08

            case 0xD0: return retCond(!getC()); // RET NC
            case 0xD1: var p2 = pop16(); d = (p2 >> 8) & 0xFF; e = p2 & 0xFF; return 12; // POP DE
            case 0xD2: return jpCond(!getC()); // JP NC, a16
            case 0xD3: return 4; // OUT (n), A - invalid on GB
            case 0xD4: return callCond(!getC()); // CALL NC, a16
            case 0xD5: push16(de()); return 16; // PUSH DE
            case 0xD6: sub8(read8Imm()); return 8; // SUB d8
            case 0xD7: rst(0x10); return 16; // RST 10
            case 0xD8: return retCond(getC()); // RET C
            case 0xD9: return retI(); // RETI
            case 0xDA: return jpCond(getC()); // JP C, a16
            case 0xDB: return 4; // IN A, (n) - invalid
            case 0xDC: return callCond(getC()); // CALL C, a16
            case 0xDD: return 4; // invalid
            case 0xDE: sbc8(read8Imm()); return 8; // SBC A, d8
            case 0xDF: rst(0x18); return 16; // RST 18

            case 0xE0: ldhImmA(); return 12; // LDH (a), A
            case 0xE1: var p3 = pop16(); h = (p3 >> 8) & 0xFF; l = p3 & 0xFF; return 12; // POP HL
            case 0xE2: wr(0xFF00 | c, a); return 8; // LDH (C), A
            case 0xE3: return 16; // invalid
            case 0xE4: return 24; // invalid
            case 0xE5: push16(hl()); return 16; // PUSH HL
            case 0xE6: and8(read8Imm()); return 8; // AND d8
            case 0xE7: rst(0x20); return 16; // RST 20
            case 0xE8: addSp8(readSigned8()); return 16; // ADD SP, e8
            case 0xE9: pc = hl(); return 4; // JP (HL)
            case 0xEA: var ea16 = read16Imm(); wr(ea16, a); return 16; // LD (a16), A
            case 0xEB: return 4; // invalid
            case 0xEC: return 24; // invalid
            case 0xED: return execED(); // ED prefix (invalid on GB)
            case 0xEE: xor8(read8Imm()); return 8; // XOR d8
            case 0xEF: rst(0x28); return 16; // RST 28

            case 0xF0: a = ldhImmAread(); return 12; // LDH A, (a)
            case 0xF1: var p4 = pop16(); setAF(p4); return 12; // POP AF
            case 0xF2: a = rd(0xFF00 | c); return 8; // LDH A, (C)
            case 0xF3: ime = false; eiDelay = false; return 4; // DI
            case 0xF4: return 24; // invalid
            case 0xF5: push16(af()); return 16; // PUSH AF
            case 0xF6: or8(read8Imm()); return 8; // OR d8
            case 0xF7: rst(0x30); return 16; // RST 30
            case 0xF8: return ldhlSpE8(); // LD HL, SP+e8
            case 0xF9: sp = hl(); return 8; // LD SP, HL
            case 0xFA: var fa16 = read16Imm(); a = rd(fa16); return 16; // LD A, (a16)
            case 0xFB: eiDelay = true; return 4; // EI
            case 0xFC: return 24; // invalid
            case 0xFD: return 4; // invalid
            case 0xFE: cp8(read8Imm()); return 8; // CP d8
            case 0xFF: rst(0x38); return 16; // RST 38

            default: return 4;
        }
    }

    // ---------- CB prefix instructions -----

    public function execCB(op:Int):Int
    {
        var bitNum = (op >> 3) & 0x7;
        var reg = op & 0x7;

        if (op >= 0x40 && op <= 0x7F)
        {
            // BIT b, r
            var val = getR(reg);
            bit(bitNum, val);
            return reg == 6 ? 12 : 8;
        }
        if (op >= 0x80 && op <= 0xBF)
        {
            // RES b, r
            var val = getR(reg);
            val = resOp(val, bitNum);
            setR(reg, val);
            return reg == 6 ? 16 : 8;
        }
        if (op >= 0xC0 && op <= 0xFF)
        {
            // SET b, r
            var val = getR(reg);
            val = setBitOp(val, bitNum);
            setR(reg, val);
            return reg == 6 ? 16 : 8;
        }
        if (op >= 0x00 && op <= 0x3F)
        {
            // Rotates on r (including (HL))
            var val = getR(reg);
            var res;
            switch (op & 0x38)
            {
                case 0x00: res = rlc(val);
                case 0x08: res = rrc(val);
                case 0x10: res = rl(val);
                case 0x18: res = rr(val);
                case 0x20: res = sla(val);
                case 0x28: res = sra(val);
                case 0x30: res = swap(val);
                case 0x38: res = srl(val);
                default: res = val;
            }
            setR(reg, res);
            return reg == 6 ? 16 : 8;
        }
        return 8;
    }

    // ---------- ED prefix (invalid on GB) ----------

    public function execED():Int
    {
        var edop = rd(pc);
        pc = (pc + 1) & 0xFFFF;
        return 8;
    }

    // ---------- stack / jump / call helpers ----------

    public function ret():Int
    {
        pc = pop16();
        return 16;
    }

    public function retCond(cond:Bool):Int
    {
        idle(4);
        if (cond)
        {
            pc = pop16();
            return 20;
        }
        return 8;
    }

    public function retI():Int
    {
        pc = pop16();
        ime = true;
        return 16;
    }

    public function jpImm():Void
    {
        pc = read16Imm();
    }

    public function jpCond(cond:Bool):Int
    {
        var a16 = read16Imm();
        if (cond)
        {
            pc = a16;
            return 16;
        }
        return 12;
    }

    public function callImm():Void
    {
        var addr = read16Imm();
        push16(pc);
        pc = addr;
    }

    public function callCond(cond:Bool):Int
    {
        var a16 = read16Imm();
        if (cond)
        {
            push16(pc);
            pc = a16;
            return 24;
        }
        return 12;
    }

    public function rst(addr:Int):Void
    {
        push16(pc);
        pc = addr;
    }

    public function ldhImmA():Void
    {
        var addr = 0xFF00 | read8Imm();
        wr(addr, a);
    }

    public function ldhImmAread():Int
    {
        var addr = 0xFF00 | read8Imm();
        return rd(addr);
    }
}
