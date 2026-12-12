#!/usr/bin/env python3
"""Эталонная модель (симулятор системы команд) ядра RISC16.

Используется для проверки Verilog-ядра: одна и та же программа выполняется здесь
и в симуляторе HDL, итоговые регистры и ОЗУ сравниваются.
Периферия не моделируется: чтение по адресам 0x8000+ даёт 0, запись игнорируется.
"""
import os
import sys

MASK = 0xFFFF


def sext(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def s16(v):
    return sext(v, 16)


class Risc16:
    def __init__(self, program, ram_words=1024, imem_words=2048):
        self.imem = list(program) + [0] * (imem_words - len(program))
        self.ram = [0] * ram_words
        self.regs = [0] * 8
        self.pc = 0
        self.z = self.lt = self.ltu = False
        self.halted = False
        self.steps = 0

    def load(self, addr):
        return 0 if addr & 0x8000 else self.ram[addr % len(self.ram)]

    def store(self, addr, val):
        if not addr & 0x8000:
            self.ram[addr % len(self.ram)] = val & MASK

    def set_reg(self, r, v):
        if r:
            self.regs[r] = v & MASK

    def compare(self, a, b):
        self.z = a == b
        self.lt = s16(a) < s16(b)
        self.ltu = a < b

    def step(self):
        ir = self.imem[self.pc]
        op, rd, rs1, rs2, fn = ir >> 12, (ir >> 9) & 7, (ir >> 6) & 7, (ir >> 3) & 7, ir & 7
        a, b, d = self.regs[rs1], self.regs[rs2], self.regs[rd]
        imm6, imm8 = sext(ir, 6), ir & 0xFF
        npc = (self.pc + 1) % len(self.imem)
        if op == 0x0:
            sh = b & 15
            res = [a + b, a - b, a & b, a | b, a ^ b, a << sh, a >> sh, s16(a) >> sh][fn]
            self.set_reg(rd, res)
        elif op == 0x1:
            self.set_reg(rd, a + imm6)
        elif op == 0x2:
            self.set_reg(rd, imm8)
        elif op == 0x3:
            self.set_reg(rd, (imm8 << 8) | (d & 0xFF))
        elif op == 0x4:
            self.set_reg(rd, self.load((a + imm6) & MASK))
        elif op == 0x5:
            self.store((a + imm6) & MASK, d)
        elif op == 0x6:
            self.compare(a, b)
        elif op == 0x7:
            self.compare(a, imm6 & MASK)
        elif op == 0x8:
            cond = (ir >> 9) & 7
            taken = [True, self.z, not self.z, self.lt, not self.lt, self.ltu, not self.ltu, False][cond]
            if taken:
                npc = (self.pc + 1 + sext(ir, 9)) % len(self.imem)
        elif op == 0x9:
            npc = ir & (len(self.imem) - 1)
        elif op == 0xA:
            self.set_reg(7, self.pc + 1)
            npc = ir & (len(self.imem) - 1)
        elif op == 0xB:
            npc = a & (len(self.imem) - 1)
        elif op == 0xF:
            self.halted = True
            return
        self.pc = npc
        self.steps += 1

    def run(self, max_steps=1_000_000):
        while not self.halted and self.steps < max_steps:
            self.step()
        return self.halted


if __name__ == "__main__":
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from rasm import assemble_file
    cpu = Risc16(assemble_file(sys.argv[1]))
    ok = cpu.run()
    print("HALT" if ok else "превышен лимит шагов", "шагов:", cpu.steps)
    print(" ".join(f"R{i}={v:04X}" for i, v in enumerate(cpu.regs)))
