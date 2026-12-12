"""Чтение образа прошивки ядра RISC16 для загрузки по UART.

Поддерживаются:
  .hex — выход ассемблера проекта: одно 16-битное слово в строке (4 hex-цифры);
         допускаются комментарии // и метки адреса @hhhh в стиле $readmemh;
  .asm — исходник, собирается ассемблером проекта tools/asm/rasm.py
         (функция assemble_file(path) -> list[int]).
"""
from __future__ import annotations

import importlib
import sys
from pathlib import Path

from protocol import IMEM_WORDS

REPO_ROOT = Path(__file__).resolve().parent.parent
ASM_DIR = REPO_ROOT / "tools" / "asm"


class FirmwareError(Exception):
    pass


def read_hex(path: str | Path) -> list[int]:
    """Прочитать .hex-файл в список слов начиная с адреса 0 (пропуски заполняются нулями)."""
    image: dict[int, int] = {}
    addr = 0
    with open(path, encoding="ascii", errors="replace") as f:
        for line_no, line in enumerate(f, 1):
            line = line.split("//")[0].split("#")[0].split(";")[0]
            for token in line.split():
                try:
                    if token.startswith("@"):
                        addr = int(token[1:], 16)
                        continue
                    value = int(token, 16)
                except ValueError:
                    raise FirmwareError(f"строка {line_no}: не hex-число «{token}»") from None
                if not 0 <= value <= 0xFFFF:
                    raise FirmwareError(f"строка {line_no}: слово {token} не 16-битное")
                image[addr] = value
                addr += 1
    if not image:
        raise FirmwareError("файл не содержит ни одного слова")
    size = max(image) + 1
    return [image.get(a, 0) for a in range(size)]


def assembler_available() -> bool:
    return (ASM_DIR / "rasm.py").is_file()


def assemble(path: str | Path) -> list[int]:
    """Собрать .asm ассемблером проекта (импорт по требованию)."""
    if not assembler_available():
        raise FirmwareError(f"ассемблер не найден: {ASM_DIR / 'rasm.py'}")
    if str(ASM_DIR) not in sys.path:
        sys.path.insert(0, str(ASM_DIR))
    try:
        rasm = importlib.import_module("rasm")
        words = rasm.assemble_file(str(path))
    except Exception as exc:  # ошибки сборки показываются пользователю как есть
        raise FirmwareError(f"ошибка ассемблера: {exc}") from exc
    return [int(w) & 0xFFFF for w in words]


def load_image(path: str | Path) -> list[int]:
    """Загрузить образ из .hex или .asm и проверить размер."""
    suffix = Path(path).suffix.lower()
    if suffix == ".asm":
        words = assemble(path)
    else:
        words = read_hex(path)
    if not words:
        raise FirmwareError("пустой образ прошивки")
    if len(words) > IMEM_WORDS:
        raise FirmwareError(f"образ ({len(words)} слов) больше памяти команд ({IMEM_WORDS} слов)")
    return words
