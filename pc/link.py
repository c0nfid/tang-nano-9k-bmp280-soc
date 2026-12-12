"""Транспорт: последовательный порт (или имитатор) + поток чтения + сигналы Qt.

Чтение идёт в отдельном потоке, принятые сообщения передаются в окно через
сигналы Qt (доставляются в поток интерфейса автоматически). Запись — короткие
кадры, выполняется сразу из вызывающего потока.
"""
from __future__ import annotations

import threading
import time

from PySide6.QtCore import QObject, Signal

import protocol as pr

BAUD = 115200

# Мост USB-UART платы (BL702) копит данные, пока порт закрыт (до ~5 КБ), и выдаёт их разом
# через несколько миллисекунд ПОСЛЕ открытия порта (проверено на плате 07.11.2026).
# Без сброса программа показала бы старые измерения и старые тревоги как новые.
BACKLOG_WINDOW_S = 0.15   # интервал проверки
BACKLOG_BYTES = 64        # больше за интервал — ещё идёт старый буфер (живой поток ~22 байт/с)
BACKLOG_MAX_S = 3.0       # дольше не ждём


def drain_backlog(port, sleep=time.sleep, clock=time.monotonic) -> int:
    """Сбросить накопленные мостом старые данные. Возвращает число отброшенных байт."""
    dropped = 0
    t_end = clock() + BACKLOG_MAX_S
    while True:
        sleep(BACKLOG_WINDOW_S)
        n = port.in_waiting
        port.reset_input_buffer()
        dropped += n
        if n <= BACKLOG_BYTES or clock() >= t_end:
            return dropped


class Waiter:
    """Ожидание определённого сообщения из другого (не GUI) потока."""

    def __init__(self, predicate):
        self.predicate = predicate
        self.event = threading.Event()
        self.message = None

    def wait(self, timeout: float):
        self.event.wait(timeout)
        return self.message


class Link(QObject):
    message = Signal(object)     # Hello / Data / Event / Ack / ParamsReport
    rx_error = Signal(str)       # кадр с ошибкой CRC или неверным содержимым
    closed = Signal(str)         # порт закрылся из-за ошибки (текст ошибки)

    def __init__(self):
        super().__init__()
        self._port = None
        self.port_name = ""
        self._thread: threading.Thread | None = None
        self._stop = threading.Event()
        self._write_lock = threading.Lock()
        self._waiters: list[Waiter] = []
        self._waiters_lock = threading.Lock()
        self.rx_frames = 0
        self.rx_errors = 0
        self.backlog_dropped = 0

    # ------------------------------------------------------------------
    @staticmethod
    def list_ports() -> list[tuple[str, str]]:
        """Список (имя порта, описание) доступных последовательных портов.

        USB-порты (у них есть VID) идут первыми: на Linux иначе первыми стоят
        десятки пустых /dev/ttyS*, и по умолчанию выбирался бы не порт платы.
        """
        from serial.tools import list_ports
        ports = sorted(list_ports.comports(), key=lambda p: (p.vid is None, p))
        return [(p.device, p.description or "") for p in ports]

    def open_serial(self, name: str, baud: int = BAUD) -> None:
        import serial
        port = serial.Serial(name, baud, bytesize=8, parity="N", stopbits=1,
                             timeout=0.05, write_timeout=1.0)
        port.reset_input_buffer()
        dropped = drain_backlog(port)
        self._start(port, name)
        self.backlog_dropped = dropped

    def open_device(self, device, name: str = "демо") -> None:
        """Подключиться к объекту с интерфейсом serial.Serial (имитатор платы)."""
        self._start(device, name)

    def _start(self, port, name: str) -> None:
        self.close()
        self._port = port
        self.port_name = name
        self.rx_frames = 0
        self.rx_errors = 0
        self.backlog_dropped = 0
        self._stop.clear()
        self._thread = threading.Thread(target=self._reader, args=(port,),
                                        name="uart-reader", daemon=True)
        self._thread.start()

    def close(self) -> None:
        self._stop.set()
        if self._thread is not None and self._thread is not threading.current_thread():
            self._thread.join(1.0)
        self._thread = None
        if self._port is not None:
            try:
                self._port.close()
            except Exception:
                pass
        self._port = None

    @property
    def is_open(self) -> bool:
        return self._port is not None

    # ------------------------------------------------------------------
    def send(self, frame: bytes) -> bool:
        port = self._port
        if port is None:
            return False
        try:
            with self._write_lock:
                port.write(frame)
            return True
        except Exception as exc:
            self.closed.emit(f"Ошибка записи в порт: {exc}")
            return False

    def expect(self, predicate) -> Waiter:
        """Зарегистрировать ожидание сообщения; ждать — waiter.wait(timeout)."""
        waiter = Waiter(predicate)
        with self._waiters_lock:
            self._waiters.append(waiter)
        return waiter

    def cancel(self, waiter: Waiter) -> None:
        with self._waiters_lock:
            if waiter in self._waiters:
                self._waiters.remove(waiter)

    # ------------------------------------------------------------------
    def _reader(self, port) -> None:
        parser = pr.FrameParser(resync_on_error=True, expected_len=pr.MESSAGE_LEN)
        while not self._stop.is_set():
            try:
                waiting = port.in_waiting
                data = port.read(waiting if waiting > 0 else 1)
            except Exception as exc:
                if not self._stop.is_set():
                    self.closed.emit(f"Ошибка чтения порта: {exc}")
                return
            if not data:
                continue
            for frame in parser.feed(data):
                if not frame.crc_ok:
                    self.rx_errors += 1
                    self.rx_error.emit(f"Принят кадр с ошибкой CRC (тип 0x{frame.type:02X})")
                    continue
                try:
                    msg = pr.decode_message(frame)
                except pr.ProtocolError as exc:
                    self.rx_errors += 1
                    self.rx_error.emit(str(exc))
                    continue
                self.rx_frames += 1
                self._notify(msg)
                self.message.emit(msg)

    def _notify(self, msg) -> None:
        with self._waiters_lock:
            for waiter in list(self._waiters):
                if waiter.predicate(msg):
                    waiter.message = msg
                    waiter.event.set()
                    self._waiters.remove(waiter)


class FirmwareUploader(QObject):
    """Загрузка образа в память команд: BOOT_BEGIN, BOOT_DATA..., BOOT_END, ожидание HELLO."""

    progress = Signal(int, int)          # отправлено кадров, всего кадров
    finished = Signal(bool, str)         # успех, сообщение

    HELLO_TIMEOUT = 2.0

    def __init__(self, link: Link, baud: int = BAUD):
        super().__init__()
        self.link = link
        self.baud = baud
        self.busy = False

    def start(self, words: list[int]) -> None:
        if self.busy:
            return
        self.busy = True
        threading.Thread(target=self._run, args=(list(words),),
                         name="fw-upload", daemon=True).start()

    def _finish(self, ok: bool, message: str) -> None:
        self.busy = False
        self.finished.emit(ok, message)

    def _run(self, words: list[int]) -> None:
        try:
            frames = pr.boot_frames(words)
        except ValueError as exc:
            self._finish(False, str(exc))
            return
        hello = None
        for i, frame in enumerate(frames, 1):
            if i == len(frames):
                # ждать HELLO от новой прошивки начинаем до отправки BOOT_END
                hello = self.link.expect(lambda m: isinstance(m, pr.Hello))
            if not self.link.send(frame):
                if hello is not None:
                    self.link.cancel(hello)
                self._finish(False, "Не удалось записать в порт")
                return
            # темп линии UART: кадр уходит целиком, без пауз внутри (загрузчик
            # сбрасывает разбор при паузе > 20 мс), а прогресс соответствует реальной передаче
            time.sleep(len(frame) * 10 / self.baud)
            self.progress.emit(i, len(frames))
        msg = hello.wait(self.HELLO_TIMEOUT)
        if msg is None:
            self.link.cancel(hello)
            self._finish(False, f"Нет ответа HELLO за {self.HELLO_TIMEOUT:.0f} с после "
                                      "BOOT_END: прошивка не запустилась (ошибка загрузки?)")
        else:
            self._finish(True, f"Загружено {len(words)} слов, прошивка запущена "
                                     f"(версия {msg.fw_version}, ID 0x{msg.hw_id:02X})")
