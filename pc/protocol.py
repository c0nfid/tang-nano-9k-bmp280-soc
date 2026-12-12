"""Протокол обмена ПК <-> ПЛИС.

Кадр: 0xAA | TYPE | LEN | PAYLOAD[LEN] | CRC8.
CRC-8/SMBUS (полином 0x07, начальное 0, без отражения) считается по TYPE, LEN, PAYLOAD.
Многобайтовые поля передаются старшим байтом вперёд (big-endian).

Модуль не зависит от Qt и последовательного порта: его используют и приложение,
и имитатор платы, и тесты.
"""
from __future__ import annotations

import struct
from dataclasses import dataclass

SYNC = 0xAA
MAX_PAYLOAD = 255

# --- Команды ПК -> ПЛИС ---
PING = 0x01
GET_DATA = 0x02
SET_PARAMS = 0x03
GET_PARAMS = 0x04
SET_MODE = 0x05
SET_LOAD = 0x06
STREAM = 0x07
BOOT_BEGIN = 0xF0
BOOT_DATA = 0xF1
BOOT_END = 0xF2

# --- Сообщения ПЛИС -> ПК ---
HELLO = 0x80
DATA = 0x81
EVENT = 0x82
ACK = 0x83
PARAMS = 0x84

TYPE_NAMES = {
    PING: "PING", GET_DATA: "GET_DATA", SET_PARAMS: "SET_PARAMS",
    GET_PARAMS: "GET_PARAMS", SET_MODE: "SET_MODE", SET_LOAD: "SET_LOAD",
    STREAM: "STREAM", BOOT_BEGIN: "BOOT_BEGIN", BOOT_DATA: "BOOT_DATA",
    BOOT_END: "BOOT_END", HELLO: "HELLO", DATA: "DATA", EVENT: "EVENT",
    ACK: "ACK", PARAMS: "PARAMS",
}

# Длина данных команд, которые обрабатывает прошивка (BOOT_* — аппаратный загрузчик)
COMMAND_LEN = {
    PING: 0, GET_DATA: 0, SET_PARAMS: 10, GET_PARAMS: 0,
    SET_MODE: 1, SET_LOAD: 2, STREAM: 1,
}
BOOT_TYPES = (BOOT_BEGIN, BOOT_DATA, BOOT_END)

# Длина данных сообщений платы — по ней приёмник ПК отличает настоящий кадр от мусора
MESSAGE_LEN = {HELLO: 2, DATA: 7, EVENT: 3, ACK: 2, PARAMS: 11}

# --- Статусы ACK ---
ACK_OK = 0
ACK_BAD_CRC = 1
ACK_UNKNOWN = 2
ACK_BAD_LEN = 3
ACK_NOT_ALLOWED = 4
ACK_TEXT = {
    ACK_OK: "OK",
    ACK_BAD_CRC: "ошибка CRC",
    ACK_UNKNOWN: "неизвестная команда",
    ACK_BAD_LEN: "неверная длина",
    ACK_NOT_ALLOWED: "запрещено в текущем режиме",
}

# --- Биты поля flags в DATA ---
FLAG_LOAD_ON = 1 << 0
FLAG_ALARM_T = 1 << 1
FLAG_ALARM_P = 1 << 2
FLAG_MODE_MANUAL = 1 << 3
FLAG_STREAM_ON = 1 << 4
FLAG_SENSOR_ERR = 1 << 5

# --- Коды EVENT ---
EV_T_HIGH = 1
EV_T_NORMAL = 2
EV_P_HIGH = 3
EV_P_NORMAL = 4
EV_SENSOR_ERR = 5
EVENT_TEXT = {
    EV_T_HIGH: "Температура выше порога",
    EV_T_NORMAL: "Температура вернулась в норму",
    EV_P_HIGH: "Давление выше порога",
    EV_P_NORMAL: "Давление вернулось в норму",
    EV_SENSOR_ERR: "Ошибка датчика",
}
ALARM_EVENTS = (EV_T_HIGH, EV_P_HIGH, EV_SENSOR_ERR)

MODE_AUTO = 0
MODE_MANUAL = 1

HW_ID = 0x16              # младший байт идентификатора системы 0x5216
IMEM_WORDS = 2048         # объём памяти команд ядра
BOOT_CHUNK_WORDS = 64     # слов в одном кадре BOOT_DATA


class ProtocolError(Exception):
    """Кадр принят, но его содержимое не соответствует протоколу."""


# ---------------------------------------------------------------------------
# CRC и кадр
# ---------------------------------------------------------------------------

def crc8(data: bytes, crc: int = 0) -> int:
    """CRC-8/SMBUS: полином 0x07, начальное значение 0, без отражения и финального XOR."""
    for byte in data:
        crc ^= byte
        for _ in range(8):
            if crc & 0x80:
                crc = ((crc << 1) ^ 0x07) & 0xFF
            else:
                crc = (crc << 1) & 0xFF
    return crc


def encode_frame(ftype: int, payload: bytes = b"") -> bytes:
    """Собрать кадр 0xAA TYPE LEN PAYLOAD CRC8."""
    payload = bytes(payload)
    if len(payload) > MAX_PAYLOAD:
        raise ValueError(f"слишком длинные данные кадра: {len(payload)} байт")
    body = bytes([ftype & 0xFF, len(payload)]) + payload
    return bytes([SYNC]) + body + bytes([crc8(body)])


@dataclass(frozen=True)
class Frame:
    type: int
    payload: bytes
    crc_ok: bool = True


class FrameParser:
    """Потоковый разборщик кадров.

    Принимает байты кусками произвольной длины (кадр может прийти по частям),
    пропускает мусор до синхробайта 0xAA, отдаёт кадры с признаком crc_ok.

    resync_on_error=True  — после ошибки CRC поиск следующего 0xAA начинается со
                            следующего байта (подходит для ПК: не теряются кадры,
                            «склеившиеся» с испорченным);
    resync_on_error=False — испорченный кадр отбрасывается целиком (так работает
                            простой автомат в прошивке).
    expected_len          — словарь {TYPE: LEN}; если задан, заголовок с неизвестным
                            типом или неверной длиной считается мусором.
    timeout               — пауза между байтами (с), после которой начатый кадр
                            сбрасывается (в загрузчике ПЛИС — 20 мс). Работает, если
                            в feed() передаётся текущее время.
    """

    def __init__(self, resync_on_error: bool = True,
                 expected_len: dict[int, int] | None = None,
                 timeout: float | None = None):
        self.resync_on_error = resync_on_error
        self.expected_len = expected_len
        self.timeout = timeout
        self._buf = bytearray()
        self._last_time: float | None = None
        self.garbage_bytes = 0
        self.bad_crc = 0
        self.good = 0

    def reset(self) -> None:
        self._buf.clear()

    def feed(self, data: bytes, now: float | None = None) -> list[Frame]:
        if (now is not None and self.timeout is not None and self._buf
                and self._last_time is not None and now - self._last_time > self.timeout):
            # Пауза внутри кадра: начатый кадр недействителен
            if self.resync_on_error:
                del self._buf[:1]
            else:
                self._buf.clear()
        if now is not None:
            self._last_time = now

        self._buf += data
        frames: list[Frame] = []
        while True:
            start = self._buf.find(SYNC)
            if start < 0:
                self.garbage_bytes += len(self._buf)
                self._buf.clear()
                break
            if start > 0:
                self.garbage_bytes += start
                del self._buf[:start]
            if len(self._buf) < 3:
                break
            ftype, length = self._buf[1], self._buf[2]
            if self.expected_len is not None and self.expected_len.get(ftype) != length:
                # ложный синхробайт внутри мусора
                self.garbage_bytes += 1
                del self._buf[:1]
                continue
            total = length + 4
            if len(self._buf) < total:
                break
            body = bytes(self._buf[1:3 + length])
            ok = crc8(body) == self._buf[3 + length]
            frames.append(Frame(ftype, body[2:], ok))
            if ok:
                self.good += 1
                del self._buf[:total]
            else:
                self.bad_crc += 1
                del self._buf[:1 if self.resync_on_error else total]
        return frames


# ---------------------------------------------------------------------------
# Данные сообщений
# ---------------------------------------------------------------------------

def _s16(value: int) -> int:
    value &= 0xFFFF
    return value - 0x10000 if value & 0x8000 else value


@dataclass
class Params:
    """Параметры прошивки (как в SET_PARAMS)."""
    t_on: int = 3000        # порог температуры, 0,01 °C (s16)
    t_hyst: int = 50        # гистерезис температуры, 0,01 °C
    p_on: int = 10200       # порог давления, 0,1 гПа
    p_hyst: int = 5         # гистерезис давления, 0,1 гПа
    period_ms: int = 500    # период опроса датчика, мс

    FORMAT = ">hHHHH"

    def pack(self) -> bytes:
        return struct.pack(self.FORMAT, self.t_on, self.t_hyst, self.p_on,
                           self.p_hyst, self.period_ms)

    @classmethod
    def unpack(cls, payload: bytes) -> Params:
        return cls(*struct.unpack(cls.FORMAT, payload))


@dataclass(frozen=True)
class Hello:
    fw_version: int
    hw_id: int


@dataclass(frozen=True)
class Data:
    seq: int
    t: int          # 0,01 °C
    p: int          # 0,1 гПа
    flags: int
    pwm: int

    @property
    def t_c(self) -> float:
        return self.t / 100.0

    @property
    def p_hpa(self) -> float:
        return self.p / 10.0

    def has(self, flag: int) -> bool:
        return bool(self.flags & flag)


@dataclass(frozen=True)
class Event:
    code: int
    value: int      # 16 бит как пришли; для температуры — знаковое

    @property
    def is_alarm(self) -> bool:
        return self.code in ALARM_EVENTS

    def describe(self) -> str:
        text = EVENT_TEXT.get(self.code, f"Неизвестное событие {self.code}")
        if self.code in (EV_T_HIGH, EV_T_NORMAL):
            return f"{text}: {_s16(self.value) / 100:.2f} °C".replace(".", ",")
        if self.code in (EV_P_HIGH, EV_P_NORMAL):
            return f"{text}: {self.value / 10:.1f} гПа".replace(".", ",")
        return f"{text} (код 0x{self.value:04X})"


@dataclass(frozen=True)
class Ack:
    cmd: int
    status: int

    @property
    def ok(self) -> bool:
        return self.status == ACK_OK

    def describe(self) -> str:
        name = TYPE_NAMES.get(self.cmd, f"0x{self.cmd:02X}")
        return f"{name}: {ACK_TEXT.get(self.status, f'статус {self.status}')}"


@dataclass(frozen=True)
class ParamsReport:
    params: Params
    mode: int


# ---------------------------------------------------------------------------
# Команды ПК -> ПЛИС
# ---------------------------------------------------------------------------

def cmd_ping() -> bytes:
    return encode_frame(PING)


def cmd_get_data() -> bytes:
    return encode_frame(GET_DATA)


def cmd_set_params(params: Params) -> bytes:
    return encode_frame(SET_PARAMS, params.pack())


def cmd_get_params() -> bytes:
    return encode_frame(GET_PARAMS)


def cmd_set_mode(mode: int) -> bytes:
    return encode_frame(SET_MODE, bytes([mode]))


def cmd_set_load(on: bool, pwm: int) -> bytes:
    return encode_frame(SET_LOAD, bytes([1 if on else 0, max(0, min(255, pwm))]))


def cmd_stream(on: bool) -> bytes:
    return encode_frame(STREAM, bytes([1 if on else 0]))


def cmd_boot_begin() -> bytes:
    return encode_frame(BOOT_BEGIN)


def cmd_boot_data(addr: int, words: list[int]) -> bytes:
    if not 1 <= len(words) <= BOOT_CHUNK_WORDS:
        raise ValueError("в кадре BOOT_DATA должно быть от 1 до 64 слов")
    return encode_frame(BOOT_DATA, struct.pack(f">H{len(words)}H", addr, *words))


def cmd_boot_end() -> bytes:
    return encode_frame(BOOT_END)


def boot_chunks(words: list[int], chunk: int = BOOT_CHUNK_WORDS) -> list[tuple[int, list[int]]]:
    """Разбить образ памяти команд (с адреса 0) на куски (адрес, слова)."""
    return [(addr, list(words[addr:addr + chunk])) for addr in range(0, len(words), chunk)]


def boot_frames(words: list[int]) -> list[bytes]:
    """Полная последовательность загрузки: BOOT_BEGIN, BOOT_DATA..., BOOT_END."""
    if not words:
        raise ValueError("пустой образ прошивки")
    if len(words) > IMEM_WORDS:
        raise ValueError(f"образ больше памяти команд: {len(words)} > {IMEM_WORDS} слов")
    frames = [cmd_boot_begin()]
    frames += [cmd_boot_data(addr, chunk) for addr, chunk in boot_chunks(words)]
    frames.append(cmd_boot_end())
    return frames


def parse_boot_data(payload: bytes) -> tuple[int, list[int]]:
    """Разобрать данные BOOT_DATA: адрес и слова."""
    if len(payload) < 2 or len(payload) % 2:
        raise ProtocolError("BOOT_DATA: нечётная длина")
    values = struct.unpack(f">{len(payload) // 2}H", payload)
    return values[0], list(values[1:])


# ---------------------------------------------------------------------------
# Сообщения ПЛИС -> ПК
# ---------------------------------------------------------------------------

def encode_hello(fw_version: int, hw_id: int = HW_ID) -> bytes:
    return encode_frame(HELLO, bytes([fw_version, hw_id]))


def encode_data(data: Data) -> bytes:
    return encode_frame(DATA, struct.pack(">BhHBB", data.seq & 0xFF, data.t,
                                          data.p, data.flags, data.pwm))


def encode_event(code: int, value: int) -> bytes:
    return encode_frame(EVENT, struct.pack(">BH", code, value & 0xFFFF))


def encode_ack(cmd: int, status: int) -> bytes:
    return encode_frame(ACK, bytes([cmd, status]))


def encode_params(params: Params, mode: int) -> bytes:
    return encode_frame(PARAMS, params.pack() + bytes([mode]))


def decode_message(frame: Frame):
    """Превратить кадр от платы в объект Hello / Data / Event / Ack / ParamsReport."""
    p = frame.payload
    expected = MESSAGE_LEN.get(frame.type)
    if expected is None:
        raise ProtocolError(f"неизвестный тип сообщения 0x{frame.type:02X}")
    if len(p) != expected:
        raise ProtocolError(f"{TYPE_NAMES[frame.type]}: неверная длина {len(p)}")
    if frame.type == HELLO:
        return Hello(p[0], p[1])
    if frame.type == DATA:
        return Data(*struct.unpack(">BhHBB", p))
    if frame.type == EVENT:
        return Event(*struct.unpack(">BH", p))
    if frame.type == ACK:
        return Ack(p[0], p[1])
    return ParamsReport(Params.unpack(p[:10]), p[10])
