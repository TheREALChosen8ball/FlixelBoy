package hardware;

import haxe.io.Bytes;
import hardware.ppu.Ppu;

/**
 * Game Boy memory map:
 *   0000-7FFF cartridge ROM (boot ROM overlays 0000-00FF until FF50 is written)
 *   8000-9FFF video RAM   A000-BFFF cartridge RAM
 *   C000-DFFF work RAM    E000-FDFF echo of C000-DDFF
 *   FE00-FE9F sprite table FF00-FF7F I/O
 *   FF80-FFFE high RAM     FFFF interrupt enable
 *
 * Owns the timer, joypad, PPU and APU, plus interrupt flags, OAM DMA and the serial port.
 */
class Mmu
{
    public var biosEnabled:Bool = true;
    public var bios:Bytes;
    /** Backing store for VRAM, WRAM, OAM, plain I/O registers and HRAM. */
    public var mem:Bytes;
    public var cart:Cartridge;

    public var ppu:Ppu;
    public var joypad:Joypad;
    public var timer:Timer;
    public var apu:Apu;

    public var ifReg:Int = 0;
    public var ieReg:Int = 0;

    /** Bytes sent over the link port (test ROMs print their results here). */
    public var serialOut:StringBuf = new StringBuf();
    var serialCycles:Int = 0;

    public function new(cart:Cartridge, bios:Bytes)
    {
        this.cart = cart;
        this.bios = bios;
        mem = Bytes.alloc(0x10000);
        mem.fill(0, 0x10000, 0);
        apu = new Apu();
        ppu = new Ppu(this);
        timer = new Timer(this);
        joypad = new Joypad(this);
    }

    public inline function requestInterrupt(bit:Int):Void
    {
        ifReg |= bit;
    }

    /** Advance all hardware by `cycles` clock cycles. */
    public function tick(cycles:Int):Void
    {
        timer.tick(cycles);
        ppu.tick(cycles);
        apu.tick(cycles);
        if (serialCycles > 0)
        {
            serialCycles -= cycles;
            if (serialCycles <= 0)
            {
                // Nothing is plugged in, so the received byte is all ones
                mem.set(0xFF01, 0xFF);
                mem.set(0xFF02, mem.get(0xFF02) & 0x7F);
                requestInterrupt(0x08);
            }
        }
    }

    public function read(addr:Int):Int
    {
        if (addr < 0x8000)
        {
            if (biosEnabled && addr < 0x100) return bios.get(addr);
            return cart.readRom(addr);
        }
        if (addr < 0xA000) return mem.get(addr);
        if (addr < 0xC000) return cart.readRam(addr);
        if (addr < 0xE000) return mem.get(addr);
        if (addr < 0xFE00) return mem.get(addr - 0x2000);
        if (addr < 0xFEA0) return mem.get(addr);
        if (addr < 0xFF00) return 0x00;
        if (addr >= 0xFF80) return addr == 0xFFFF ? ieReg : mem.get(addr);
        return readIO(addr);
    }

    function readIO(addr:Int):Int
    {
        if (addr == 0xFF00) return joypad.read();
        if (addr == 0xFF01) return mem.get(addr);
        if (addr == 0xFF02) return mem.get(addr) | 0x7E;
        if (addr >= 0xFF04 && addr <= 0xFF07) return timer.read(addr);
        if (addr == 0xFF0F) return ifReg | 0xE0;
        if (addr >= 0xFF10 && addr <= 0xFF3F) return apu.read(addr);
        if (addr >= 0xFF40 && addr <= 0xFF4B) return addr == 0xFF46 ? mem.get(addr) : ppu.read(addr);
        return 0xFF; // unmapped (includes all Game Boy Color registers)
    }

    public function write(addr:Int, value:Int):Void
    {
        var v = value & 0xFF;
        if (addr < 0x8000) cart.writeRom(addr, v);
        else if (addr < 0xA000) mem.set(addr, v);
        else if (addr < 0xC000) cart.writeRam(addr, v);
        else if (addr < 0xE000) mem.set(addr, v);
        else if (addr < 0xFE00) mem.set(addr - 0x2000, v);
        else if (addr < 0xFEA0) mem.set(addr, v);
        else if (addr < 0xFF00) {}
        else if (addr == 0xFFFF) ieReg = v;
        else if (addr >= 0xFF80) mem.set(addr, v);
        else writeIO(addr, v);
    }

    function writeIO(addr:Int, v:Int):Void
    {
        if (addr == 0xFF00) joypad.write(v);
        else if (addr == 0xFF01) mem.set(addr, v);
        else if (addr == 0xFF02)
        {
            mem.set(addr, v);
            if ((v & 0x81) == 0x81)
            {
                serialOut.addChar(mem.get(0xFF01));
                serialCycles = 4096;
            }
        }
        else if (addr >= 0xFF04 && addr <= 0xFF07) timer.write(addr, v);
        else if (addr == 0xFF0F) ifReg = v & 0x1F;
        else if (addr >= 0xFF10 && addr <= 0xFF3F) apu.write(addr, v);
        else if (addr == 0xFF46) dma(v);
        else if (addr >= 0xFF40 && addr <= 0xFF4B) ppu.write(addr, v);
        else if (addr == 0xFF50) { if (v != 0) biosEnabled = false; }
    }

    /** OAM DMA: copy 160 bytes into the sprite table. Most games need this. */
    function dma(v:Int):Void
    {
        mem.set(0xFF46, v);
        var src = v << 8;
        if (src >= 0xE000) src -= 0x2000;
        for (i in 0...0xA0) mem.set(0xFE00 + i, read(src + i));
    }
}
