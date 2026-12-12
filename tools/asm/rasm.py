#!/usr/bin/env python3
"""Ассемблер для ядра RISC16.

Запуск:  python3 tools/asm/rasm.py fw/main.asm -o build/fw   ->  build/fw.hex, .bin, .lst
API:     from rasm import assemble_file; words = assemble_file("fw/main.asm")
"""
import argparse
import ast
import os
import re
import sys

IMEM_WORDS = 2048

ALU_FN = {"ADD": 0, "SUB": 1, "AND": 2, "OR": 3, "XOR": 4, "SLL": 5, "SRL": 6, "SRA": 7}
COND = {"AL": 0, "EQ": 1, "NE": 2, "LT": 3, "GE": 4, "LTU": 5, "GEU": 6, "NV": 7}
BRANCH = {"B": "AL", "BEQ": "EQ", "BNE": "NE", "BLT": "LT", "BGE": "GE", "BLTU": "LTU", "BGEU": "GEU"}
OP = {"ALU": 0x0, "ADDI": 0x1, "LDI": 0x2, "LHI": 0x3, "LW": 0x4, "SW": 0x5, "CMP": 0x6,
      "CMPI": 0x7, "BR": 0x8, "JMP": 0x9, "JAL": 0xA, "JR": 0xB, "HALT": 0xF}
REGS = {f"R{i}": i for i in range(8)}
REGS.update({"SP": 6, "LR": 7})


class AsmError(Exception):
    pass


# ---------------------------------------------------------------- выражения
_ALLOWED_BIN = {ast.Add: lambda a, b: a + b, ast.Sub: lambda a, b: a - b,
                ast.Mult: lambda a, b: a * b, ast.Div: lambda a, b: int(a / b),
                ast.FloorDiv: lambda a, b: a // b, ast.Mod: lambda a, b: a % b,
                ast.LShift: lambda a, b: a << b, ast.RShift: lambda a, b: a >> b,
                ast.BitAnd: lambda a, b: a & b, ast.BitOr: lambda a, b: a | b,
                ast.BitXor: lambda a, b: a ^ b}
_ALLOWED_UN = {ast.USub: lambda a: -a, ast.UAdd: lambda a: a, ast.Invert: lambda a: ~a}


def eval_expr(text, symbols):
    """Вычисляет целочисленное выражение. Возвращает None, если есть неизвестный символ."""
    text = re.sub(r"'(\\.|[^'])'", lambda m: str(ord(ast.literal_eval(m.group(0)))), text.strip())
    try:
        tree = ast.parse(text, mode="eval")
    except SyntaxError:
        raise AsmError(f"неверное выражение: {text}")

    def ev(node):
        if isinstance(node, ast.Expression):
            return ev(node.body)
        if isinstance(node, ast.Constant) and isinstance(node.value, int):
            return node.value
        if isinstance(node, ast.Name):
            key = node.id.upper()
            if key in symbols:
                return symbols[key]
            raise KeyError(node.id)
        if isinstance(node, ast.BinOp) and type(node.op) in _ALLOWED_BIN:
            return _ALLOWED_BIN[type(node.op)](ev(node.left), ev(node.right))
        if isinstance(node, ast.UnaryOp) and type(node.op) in _ALLOWED_UN:
            return _ALLOWED_UN[type(node.op)](ev(node.operand))
        raise AsmError(f"недопустимая конструкция в выражении: {text}")

    try:
        return ev(tree)
    except KeyError:
        return None


# ---------------------------------------------------------------- разбор исходника
def strip_comment(line):
    out, quote = [], None
    for ch in line:
        if quote:
            out.append(ch)
            if ch == quote:
                quote = None
        elif ch in "'\"":
            quote = ch
            out.append(ch)
        elif ch in ";#":
            break
        else:
            out.append(ch)
    return "".join(out).strip()


def split_operands(text):
    parts, depth, cur, quote = [], 0, [], None
    for ch in text:
        if quote:
            cur.append(ch)
            if ch == quote:
                quote = None
            continue
        if ch in "'\"":
            quote = ch
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        elif ch == "," and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
            continue
        cur.append(ch)
    if "".join(cur).strip():
        parts.append("".join(cur).strip())
    return parts


def read_lines(path, seen=None):
    """Читает файл с подстановкой .include. Возвращает [(файл, номер строки, текст)]."""
    seen = seen or set()
    path = os.path.abspath(path)
    if path in seen:
        raise AsmError(f"циклический .include: {path}")
    seen = seen | {path}
    result = []
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = strip_comment(raw)
            m = re.match(r'\.include\s+"([^"]+)"\s*$', line, re.I)
            if m:
                inc = os.path.join(os.path.dirname(path), m.group(1))
                result.extend(read_lines(inc, seen))
            else:
                result.append((path, n, line))
    return result


# ---------------------------------------------------------------- кодирование
def reg(name):
    key = name.strip().upper()
    if key not in REGS:
        raise AsmError(f"ожидался регистр, получено '{name}'")
    return REGS[key]


def check_range(val, lo, hi, what):
    if val < lo or val > hi:
        raise AsmError(f"{what} = {val} вне диапазона {lo}..{hi}")
    return val


def enc_r(op, rd, rs1, rs2, fn):
    return (op << 12) | (rd << 9) | (rs1 << 6) | (rs2 << 3) | fn


def enc_i(op, rd, rs1, imm):
    check_range(imm, -32, 31, "imm6")
    return (op << 12) | (rd << 9) | (rs1 << 6) | (imm & 0x3F)


def enc_u(op, rd, imm):
    check_range(imm, 0, 255, "imm8")
    return (op << 12) | (rd << 9) | imm


def enc_br(cond, off):
    check_range(off, -256, 255, "смещение перехода")
    return (OP["BR"] << 12) | (cond << 9) | (off & 0x1FF)


def enc_j(op, addr):
    check_range(addr, 0, IMEM_WORDS - 1, "адрес перехода")
    return (op << 12) | addr


def parse_mem(text):
    """'imm(rs)' -> (imm_text, reg). Допускается '(rs)'."""
    m = re.match(r"^(.*)\(\s*(\w+)\s*\)$", text.strip())
    if not m:
        raise AsmError(f"ожидался операнд вида смещение(регистр), получено '{text}'")
    return (m.group(1).strip() or "0"), reg(m.group(2))


def puts_args(ops, symbols):
    """PUTS Rb, col, "текст"[, attr] -> (текст, атрибут). Атрибут — старший байт ячейки экрана."""
    if len(ops) not in (3, 4):
        raise AsmError('PUTS Rb, col, "текст"[, attr]')
    lit = ops[2].strip()
    if len(lit) < 2 or lit[0] != '"' or lit[-1] != '"':
        raise AsmError(f"PUTS: ожидалась строка в кавычках, получено {lit}")
    text = ast.literal_eval(lit)
    if any(not 0x20 <= ord(c) <= 0x7E for c in text):
        raise AsmError("PUTS: допустимы только символы ASCII 0x20–0x7E")
    attr = 0
    if len(ops) == 4:
        attr = eval_expr(ops[3], symbols)
        if attr is None or attr & 0xFF:
            raise AsmError("PUTS: атрибут должен быть известной константой с нулевым младшим байтом")
    return text, attr


def instr_size(mn, ops, symbols):
    """Размер команды в словах (определяется на первом проходе и не меняется)."""
    if mn == "LI":
        v = eval_expr(ops[1], symbols) if len(ops) == 2 else None
        return 1 if v is not None and 0 <= v <= 255 else 2
    if mn in ("PUSH", "POP"):
        return 2
    if mn == "PUTS":
        text, attr = puts_args(ops, symbols)
        return len(text) * (2 if attr == 0 else 3)
    if mn == ".WORD":
        return len(ops)
    return 1


def encode(mn, ops, pc, size, symbols):
    def val(text):
        v = eval_expr(text, symbols)
        if v is None:
            raise AsmError(f"неизвестный символ в '{text}'")
        return v

    def need(n):
        if len(ops) != n:
            raise AsmError(f"{mn}: ожидалось операндов {n}, получено {len(ops)}")

    if mn in ALU_FN:
        need(3)
        return [enc_r(OP["ALU"], reg(ops[0]), reg(ops[1]), reg(ops[2]), ALU_FN[mn])]
    if mn == "ADDI":
        need(3)
        return [enc_i(OP["ADDI"], reg(ops[0]), reg(ops[1]), val(ops[2]))]
    if mn in ("LDI", "LHI"):
        need(2)
        return [enc_u(OP[mn], reg(ops[0]), val(ops[1]))]
    if mn in ("LW", "SW"):
        need(2)
        imm, base = parse_mem(ops[1])
        return [enc_i(OP[mn], reg(ops[0]), base, val(imm))]
    if mn == "CMP":
        need(2)
        return [enc_r(OP["CMP"], 0, reg(ops[0]), reg(ops[1]), 0)]
    if mn == "CMPI":
        need(2)
        return [enc_i(OP["CMPI"], 0, reg(ops[0]), val(ops[1]))]
    if mn == "BR":
        need(2)
        c = ops[0].upper()
        if c not in COND:
            raise AsmError(f"неизвестное условие '{ops[0]}'")
        return [enc_br(COND[c], val(ops[1]) - (pc + 1))]
    if mn in BRANCH:
        need(1)
        return [enc_br(COND[BRANCH[mn]], val(ops[0]) - (pc + 1))]
    if mn in ("JMP", "JAL", "CALL"):
        need(1)
        return [enc_j(OP["JAL" if mn == "CALL" else mn], val(ops[0]))]
    if mn == "JR":
        need(1)
        return [enc_i(OP["JR"], 0, reg(ops[0]), 0)]
    if mn == "RET":
        need(0)
        return [enc_i(OP["JR"], 0, 7, 0)]
    if mn == "HALT":
        need(0)
        return [OP["HALT"] << 12]
    if mn == "NOP":
        need(0)
        return [0x0000]
    if mn == "MOV":
        need(2)
        return [enc_r(OP["ALU"], reg(ops[0]), reg(ops[1]), 0, ALU_FN["ADD"])]
    if mn in ("INC", "DEC"):
        need(1)
        r = reg(ops[0])
        return [enc_i(OP["ADDI"], r, r, 1 if mn == "INC" else -1)]
    if mn == "LI":
        need(2)
        v = check_range(val(ops[1]), -32768, 65535, "LI") & 0xFFFF
        r = reg(ops[0])
        words = [enc_u(OP["LDI"], r, v & 0xFF)]
        if size == 2:
            words.append(enc_u(OP["LHI"], r, v >> 8))
        return words
    if mn == "PUSH":
        need(1)
        return [enc_i(OP["ADDI"], 6, 6, -1), enc_i(OP["SW"], reg(ops[0]), 6, 0)]
    if mn == "POP":
        need(1)
        return [enc_i(OP["LW"], reg(ops[0]), 6, 0), enc_i(OP["ADDI"], 6, 6, 1)]
    if mn == "PUTS":
        base, col = reg(ops[0]), val(ops[1])
        text, attr = puts_args(ops, symbols)
        words = []
        for i, ch in enumerate(text):
            words.append(enc_u(OP["LDI"], 1, ord(ch)))
            if attr:
                words.append(enc_u(OP["LHI"], 1, attr >> 8))
            words.append(enc_i(OP["SW"], 1, base, col + i))
        return words
    if mn == ".WORD":
        return [val(o) & 0xFFFF for o in ops]
    raise AsmError(f"неизвестная команда '{mn}'")


# ---------------------------------------------------------------- два прохода
def assemble_lines(lines, defines=None):
    """Возвращает (words, listing, symbols). words — слова от адреса 0 до последнего занятого.
    defines — заранее заданные константы (как .equ), например {"FW_VERSION": 2}."""
    symbols = {k.upper(): v for k, v in (defines or {}).items()}
    predefined = set(symbols)       # константы из -D перекрывают .equ в исходнике
    items = []          # (pc, size, mn, ops, src)
    pc = 0

    def where(src):
        try:
            return f"{os.path.relpath(src[0])}:{src[1]}"
        except ValueError:
            return f"{src[0]}:{src[1]}"

    # Проход 1: адреса меток и константы.
    for path, n, line in lines:
        src = (path, n, line)
        try:
            while True:
                m = re.match(r"^([A-Za-z_]\w*)\s*:(.*)$", line)
                if not m:
                    break
                name = m.group(1).upper()
                if name in symbols:
                    raise AsmError(f"повторное определение '{m.group(1)}'")
                symbols[name] = pc
                line = m.group(2).strip()
            if not line:
                continue
            parts = line.split(None, 1)
            mn = parts[0].upper()
            ops = split_operands(parts[1]) if len(parts) > 1 else []
            if mn == ".EQU":
                if len(ops) != 2:
                    raise AsmError(".equ NAME, value")
                v = eval_expr(ops[1], symbols)
                if v is None:
                    raise AsmError(f".equ: значение должно быть известно заранее: {ops[1]}")
                name = ops[0].upper()
                if name in predefined:
                    continue
                if name in symbols:
                    raise AsmError(f"повторное определение '{ops[0]}'")
                symbols[name] = v
                continue
            if mn == ".ORG":
                v = eval_expr(ops[0], symbols) if len(ops) == 1 else None
                if v is None or v < pc:
                    raise AsmError(".org: адрес должен быть известен и не меньше текущего")
                pc = v
                continue
            size = instr_size(mn, ops, symbols)
            items.append((pc, size, mn, ops, src))
            pc += size
        except AsmError as e:
            raise AsmError(f"{where(src)}: {e}") from None

    if pc > IMEM_WORDS:
        raise AsmError(f"программа ({pc} слов) не помещается в память команд ({IMEM_WORDS})")

    # Проход 2: кодирование.
    words = [0] * pc
    listing = []
    for ipc, size, mn, ops, src in items:
        try:
            enc = encode(mn, ops, ipc, size, symbols)
        except AsmError as e:
            raise AsmError(f"{where(src)}: {e}") from None
        assert len(enc) == size, (mn, ops)
        words[ipc:ipc + size] = enc
        for k, w in enumerate(enc):
            listing.append(f"{ipc + k:04X}  {w:04X}  {src[2] if k == 0 else ''}")
    return words, listing, symbols


def assemble_file(path, defines=None):
    words, _, _ = assemble_lines(read_lines(path), defines)
    return words


def write_outputs(words, listing, base, pad):
    os.makedirs(os.path.dirname(os.path.abspath(base)), exist_ok=True)
    full = words + [0] * max(0, pad - len(words))
    with open(base + ".hex", "w") as f:
        f.write("\n".join(f"{w:04X}" for w in full) + "\n")
    with open(base + ".bin", "wb") as f:
        f.write(b"".join(w.to_bytes(2, "big") for w in words))
    with open(base + ".lst", "w", encoding="utf-8") as f:
        f.write("\n".join(listing) + "\n")


def main():
    ap = argparse.ArgumentParser(description="Ассемблер RISC16")
    ap.add_argument("source")
    ap.add_argument("-o", "--out", help="база имени выходных файлов (по умолчанию — как у исходника)")
    ap.add_argument("-D", dest="defines", action="append", default=[], metavar="NAME=VALUE",
                    help="задать константу (как .equ)")
    ap.add_argument("--pad", type=int, default=IMEM_WORDS,
                    help="дополнить .hex нулями до N слов (по умолчанию весь объём памяти команд)")
    args = ap.parse_args()
    base = args.out or os.path.splitext(args.source)[0]
    try:
        defines = {}
        for d in args.defines:
            name, _, value = d.partition("=")
            defines[name] = int(value, 0) if value else 1
        words, listing, _ = assemble_lines(read_lines(args.source), defines)
    except (AsmError, OSError, ValueError) as e:
        print(f"ошибка: {e}", file=sys.stderr)
        sys.exit(1)
    write_outputs(words, listing, base, args.pad)
    print(f"{args.source}: {len(words)} слов ({100 * len(words) / IMEM_WORDS:.0f}% памяти команд) -> {base}.hex/.bin/.lst")


if __name__ == "__main__":
    main()
