"""Имитатор платы для демо-режима и тестов.

Снаружи объект выглядит как serial.Serial (write, read, in_waiting, close),
поэтому остальная программа не отличает его от настоящего порта.
Внутри — модель прошивки по умолчанию и аппаратного
загрузчика, а также простая модель датчика BMP280:
медленный дрейф + шум, «нагрев» и «повышение давления» для демонстрации тревоги.
"""
from __future__ import annotations

import math
import random
import threading
import time

import protocol as pr

AMBIENT_T = 24.0        # °C
AMBIENT_P = 1013.2      # гПа
HEAT_DELTA = 15.0       # на сколько °C нагревается датчик кнопкой «Нагреть»
PRESS_DELTA = 12.0      # на сколько гПа растёт давление кнопкой «Повысить давление»
TAU = 4.0               # постоянная времени нагрева/остывания, с
STARTUP_DELAY = 0.03    # время старта прошивки после BOOT_END, с
MIN_PERIOD = 0.01       # защита от period_ms = 0
INTER_BYTE_TIMEOUT = 0.02   # пауза > 20 мс сбрасывает разбор кадра


class FakeDevice:
    """Имитация платы Tang Nano 9K с прошивкой по умолчанию."""

    port = "демо"

    def __init__(self, clock=time.monotonic, seed: int | None = None,
                 timeout: float | None = 0.05, fw_version: int = 1,
                 hello_on_start: bool = False):
        self._clock = clock
        self._rng = random.Random(seed)
        self.timeout = timeout
        self.fw_version = fw_version
        self.is_open = True
        self._lock = threading.RLock()
        self._out = bytearray()
        self._parser = pr.FrameParser(resync_on_error=False, timeout=INTER_BYTE_TIMEOUT)

        # аппаратный загрузчик
        self.imem = [0] * pr.IMEM_WORDS
        self.cpu_hold = False
        self.boot_error = False
        self.boot_count = 0
        self._start_at: float | None = None

        # окружающая среда (управляется из демо-панели)
        self.heating = False
        self.pressurizing = False
        self.sensor_fault = False
        self._heat = 0.0
        self._press = 0.0
        now = clock()
        self._t_start = now
        self._phys_time = now

        self._firmware_start(now, send_hello=hello_on_start)

    # ------------------------------------------------------------------
    # Интерфейс, совместимый с serial.Serial
    # ------------------------------------------------------------------
    def write(self, data: bytes) -> int:
        with self._lock:
            self._check_open()
            now = self._clock()
            self._tick(now)
            for frame in self._parser.feed(bytes(data), now):
                self._handle(frame, now)
        return len(data)

    def read(self, size: int = 1) -> bytes:
        deadline = time.monotonic() + (self.timeout or 0)
        while True:
            with self._lock:
                self._check_open()
                self._tick(self._clock())
                if self._out:
                    chunk = bytes(self._out[:size])
                    del self._out[:size]
                    return chunk
            if time.monotonic() >= deadline:
                return b""
            time.sleep(0.005)

    @property
    def in_waiting(self) -> int:
        with self._lock:
            self._tick(self._clock())
            return len(self._out)

    def reset_input_buffer(self) -> None:
        with self._lock:
            self._out.clear()

    def flush(self) -> None:
        pass

    def close(self) -> None:
        self.is_open = False

    def _check_open(self) -> None:
        if not self.is_open:
            raise OSError("порт имитатора закрыт")

    # ------------------------------------------------------------------
    # Управление имитацией
    # ------------------------------------------------------------------
    def set_heating(self, on: bool) -> None:
        with self._lock:
            self.heating = on

    def set_pressurizing(self, on: bool) -> None:
        with self._lock:
            self.pressurizing = on

    def set_sensor_fault(self, on: bool) -> None:
        with self._lock:
            self.sensor_fault = on

    def tick(self) -> None:
        """Продвинуть имитацию до текущего времени (для тестов с ручными часами)."""
        with self._lock:
            self._tick(self._clock())

    def take_output(self) -> bytes:
        """Забрать всё, что «плата» отправила (для тестов)."""
        with self._lock:
            self._tick(self._clock())
            data = bytes(self._out)
            self._out.clear()
            return data

    # ------------------------------------------------------------------
    # Модель прошивки
    # ------------------------------------------------------------------
    def _firmware_start(self, now: float, send_hello: bool) -> None:
        """Сброс состояния прошивки: параметры по умолчанию, авторежим, поток включён."""
        self.params = pr.Params()
        self.mode = pr.MODE_AUTO
        self.stream = True
        self.load_on = False
        self.pwm = 0
        self.alarm_t = False
        self.alarm_p = False
        self.sensor_err = False
        self.seq = 0
        self.t, self.p = self._environment(now)
        self._last_sample = now
        if send_hello:
            self._send(pr.encode_hello(self.fw_version))

    def _period(self) -> float:
        return max(MIN_PERIOD, self.params.period_ms / 1000.0)

    def _running(self) -> bool:
        return not self.cpu_hold and self._start_at is None

    def _send(self, frame: bytes) -> None:
        self._out += frame

    def _tick(self, now: float) -> None:
        if self._start_at is not None and now >= self._start_at:
            self._start_at = None
            self._firmware_start(now, send_hello=True)
        if not self._running():
            return
        period = self._period()
        if now - self._last_sample > 2.0 + period:
            self._last_sample = now - period     # большой разрыв во времени: не догоняем
        # как в прошивке: опрос, когда с прошлого прошло не меньше period_ms
        while now - self._last_sample >= period:
            self._last_sample += period
            self._sample(self._last_sample)

    def _environment(self, now: float) -> tuple[int, int]:
        """Показания «датчика»: t в 0,01 °C, p в 0,1 гПа."""
        dt = max(0.0, now - self._phys_time)
        self._phys_time = now
        k = 1.0 - math.exp(-dt / TAU)
        self._heat += ((HEAT_DELTA if self.heating else 0.0) - self._heat) * k
        self._press += ((PRESS_DELTA if self.pressurizing else 0.0) - self._press) * k
        age = now - self._t_start
        t_c = (AMBIENT_T + 0.3 * math.sin(2 * math.pi * age / 300.0) + self._heat
               + self._rng.gauss(0.0, 0.02))
        p_hpa = (AMBIENT_P + 0.3 * math.sin(2 * math.pi * age / 420.0 + 1.0) + self._press
                 + self._rng.gauss(0.0, 0.05))
        return round(t_c * 100), round(p_hpa * 10)

    def _sample(self, now: float) -> None:
        """Один цикл опроса: измерение, пороги, нагрузка, DATA."""
        self.seq = (self.seq + 1) & 0xFF
        t, p = self._environment(now)
        if self.sensor_fault:
            if not self.sensor_err:
                self.sensor_err = True
                self._send(pr.encode_event(pr.EV_SENSOR_ERR, 0))
        else:
            self.sensor_err = False
            self.t, self.p = t, p
            self._check_thresholds()
        if self.mode == pr.MODE_AUTO:
            self.load_on = self.alarm_t or self.alarm_p
            self.pwm = min(255, max(0, self.t - (self.params.t_on - self.params.t_hyst)))
        if self.stream:
            self._send(self._data_frame())

    def _check_thresholds(self) -> None:
        """Пороги с гистерезисом: вкл. при x > on, выкл. при x < on − hyst."""
        prm = self.params
        if not self.alarm_t and self.t > prm.t_on:
            self.alarm_t = True
            self._send(pr.encode_event(pr.EV_T_HIGH, self.t))
        elif self.alarm_t and self.t < prm.t_on - prm.t_hyst:
            self.alarm_t = False
            self._send(pr.encode_event(pr.EV_T_NORMAL, self.t))
        if not self.alarm_p and self.p > prm.p_on:
            self.alarm_p = True
            self._send(pr.encode_event(pr.EV_P_HIGH, self.p))
        elif self.alarm_p and self.p < prm.p_on - prm.p_hyst:
            self.alarm_p = False
            self._send(pr.encode_event(pr.EV_P_NORMAL, self.p))

    def flags(self) -> int:
        f = 0
        if self.load_on:
            f |= pr.FLAG_LOAD_ON
        if self.alarm_t:
            f |= pr.FLAG_ALARM_T
        if self.alarm_p:
            f |= pr.FLAG_ALARM_P
        if self.mode == pr.MODE_MANUAL:
            f |= pr.FLAG_MODE_MANUAL
        if self.stream:
            f |= pr.FLAG_STREAM_ON
        if self.sensor_err:
            f |= pr.FLAG_SENSOR_ERR
        return f

    def _data_frame(self) -> bytes:
        return pr.encode_data(pr.Data(self.seq, self.t, self.p, self.flags(), self.pwm))

    # ------------------------------------------------------------------
    # Обработка кадров
    # ------------------------------------------------------------------
    def _handle(self, frame: pr.Frame, now: float) -> None:
        # Загрузчик видит все кадры, но реагирует только на BOOT_*
        if frame.type in pr.BOOT_TYPES:
            self._loader(frame, now)
        if not self._running():
            return                              # ядро в сбросе — прошивка молчит
        if not frame.crc_ok:
            self._send(pr.encode_ack(frame.type, pr.ACK_BAD_CRC))
            return
        if frame.type in pr.BOOT_TYPES:
            return                              # не для прошивки
        self._command(frame.type, frame.payload)

    def _loader(self, frame: pr.Frame, now: float) -> None:
        if frame.type == pr.BOOT_BEGIN:
            if frame.crc_ok:
                self.cpu_hold = True
                self.boot_error = False
                self._start_at = None
            return
        if not self.cpu_hold:
            return
        if frame.type == pr.BOOT_DATA:
            if not frame.crc_ok:
                self.boot_error = True
                return
            try:
                addr, words = pr.parse_boot_data(frame.payload)
            except pr.ProtocolError:
                self.boot_error = True
                return
            for i, word in enumerate(words):
                self.imem[(addr + i) % pr.IMEM_WORDS] = word
        elif frame.type == pr.BOOT_END and frame.crc_ok and not self.boot_error:
            self.cpu_hold = False
            self.boot_count += 1
            self._start_at = now + STARTUP_DELAY
            self._parser.reset()

    def _command(self, ftype: int, payload: bytes) -> None:
        expected = pr.COMMAND_LEN.get(ftype)
        if expected is None:
            self._send(pr.encode_ack(ftype, pr.ACK_UNKNOWN))
            return
        if len(payload) != expected:
            self._send(pr.encode_ack(ftype, pr.ACK_BAD_LEN))
            return

        if ftype == pr.PING:
            self._send(pr.encode_hello(self.fw_version))
        elif ftype == pr.GET_DATA:
            self._send(self._data_frame())
        elif ftype == pr.GET_PARAMS:
            self._send(pr.encode_params(self.params, self.mode))
        elif ftype == pr.SET_PARAMS:
            self.params = pr.Params.unpack(payload)
            self._send(pr.encode_ack(ftype, pr.ACK_OK))
        elif ftype == pr.SET_MODE:
            self.mode = pr.MODE_MANUAL if payload[0] else pr.MODE_AUTO
            self._send(pr.encode_ack(ftype, pr.ACK_OK))
        elif ftype == pr.SET_LOAD:
            if self.mode == pr.MODE_AUTO:
                self._send(pr.encode_ack(ftype, pr.ACK_NOT_ALLOWED))
            else:
                self.load_on = payload[0] != 0
                self.pwm = payload[1]
                self._send(pr.encode_ack(ftype, pr.ACK_OK))
        elif ftype == pr.STREAM:
            self.stream = payload[0] != 0
            self._send(pr.encode_ack(ftype, pr.ACK_OK))
