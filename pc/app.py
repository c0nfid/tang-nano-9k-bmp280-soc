"""Простое ПК-приложение для снятия показаний с платы на ПЛИС (Tang Nano 9K).

Показывает температуру и давление с датчика BMP280, индикаторы состояния,
графики в реальном времени и основные сообщения от платы.

Запуск:
    python pc/app.py
    python pc/app.py --demo
    python pc/app.py --port COM5
"""

import argparse
import sys
import time

import pyqtgraph as pg
from PySide6.QtCore import QLocale, Qt
from PySide6.QtGui import QFont
from PySide6.QtWidgets import (
    QApplication,
    QCheckBox,
    QComboBox,
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QMainWindow,
    QMessageBox,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

import protocol as pr
from fake_device import FakeDevice
from link import Link

MAX_POINTS = 600  # сколько последних точек держим на графике


def fmt_num(val, digits=2):
    return f"{val:.{digits}f}".replace(".", ",")


class StatusLamp(QLabel):
    """Простой индикатор: цветной кружок и подпись."""

    def __init__(self, label, active_color):
        super().__init__()
        self.label = label
        self.active_color = active_color
        self.set_state(False)

    def set_state(self, on):
        color = self.active_color if on else "#bdbdbd"
        self.setText(f'<span style="color:{color}; font-size:15pt;">●</span> {self.label}')


class MainWindow(QMainWindow):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("Монитор датчика ПЛИС (BMP280)")
        self.resize(1100, 720)

        self.link = Link()
        self.link.message.connect(self.on_message)
        self.link.closed.connect(self.on_link_closed)

        self.fake = None
        self.params = pr.Params()
        self.start_time = None

        # Списки с точками для графиков
        self.times = []
        self.temps = []
        self.pressures = []

        self.setup_ui()
        self.update_threshold_text()
        self.refresh_ports()
        self.update_ui_state()

    def setup_ui(self):
        central = QWidget()
        main_layout = QVBoxLayout(central)

        # --- Верхняя панель подключения ---
        conn_bar = QHBoxLayout()
        conn_bar.addWidget(QLabel("Порт:"))

        self.cmb_port = QComboBox()
        self.cmb_port.setMinimumWidth(220)
        conn_bar.addWidget(self.cmb_port)

        self.btn_refresh = QPushButton("Обновить")
        self.btn_refresh.clicked.connect(self.refresh_ports)
        conn_bar.addWidget(self.btn_refresh)

        self.chk_demo = QCheckBox("Демо-режим (без платы)")
        self.chk_demo.toggled.connect(self.update_ui_state)
        conn_bar.addWidget(self.chk_demo)

        self.btn_connect = QPushButton("Подключить")
        self.btn_connect.setMinimumWidth(110)
        self.btn_connect.clicked.connect(self.toggle_connection)
        conn_bar.addWidget(self.btn_connect)

        conn_bar.addSpacing(12)
        self.lbl_status = QLabel("Не подключено")
        conn_bar.addWidget(self.lbl_status, 1)
        main_layout.addLayout(conn_bar)

        # --- Предупреждение о тревоге (скрыто, пока всё нормально) ---
        self.lbl_alarm = QLabel()
        self.lbl_alarm.setStyleSheet(
            "background: #c62828; color: white; font-weight: bold; "
            "font-size: 13pt; padding: 8px; border-radius: 4px;"
        )
        self.lbl_alarm.hide()
        main_layout.addWidget(self.lbl_alarm)

        # --- Основная часть: слева показания и индикаторы, справа графики ---
        content = QHBoxLayout()
        content.addWidget(self.make_left_panel())
        content.addLayout(self.make_plots(), 1)
        main_layout.addLayout(content, 1)

        self.setCentralWidget(central)

    def make_left_panel(self):
        panel = QWidget()
        panel.setFixedWidth(260)
        layout = QVBoxLayout(panel)
        layout.setContentsMargins(0, 0, 0, 0)

        # Показания датчика
        val_box = QGroupBox("Показания")
        val_layout = QVBoxLayout(val_box)

        big_font = QFont()
        big_font.setPointSize(24)
        big_font.setBold(True)

        val_layout.addWidget(QLabel("Температура:"))
        self.lbl_temp = QLabel("— °C")
        self.lbl_temp.setFont(big_font)
        val_layout.addWidget(self.lbl_temp)

        val_layout.addSpacing(6)
        val_layout.addWidget(QLabel("Давление:"))
        self.lbl_press = QLabel("— гПа")
        self.lbl_press.setFont(big_font)
        val_layout.addWidget(self.lbl_press)

        val_layout.addSpacing(6)
        self.lbl_info = QLabel("ШИМ: —   |   Пакет: —")
        self.lbl_info.setStyleSheet("color: #555;")
        val_layout.addWidget(self.lbl_info)

        self.lbl_thresholds = QLabel()
        self.lbl_thresholds.setStyleSheet("color: #555; font-size: 9pt;")
        self.lbl_thresholds.setWordWrap(True)
        val_layout.addWidget(self.lbl_thresholds)

        layout.addWidget(val_box)

        # Индикаторы состояния
        ind_box = QGroupBox("Индикаторы")
        ind_layout = QVBoxLayout(ind_box)

        self.lamp_load = StatusLamp("Нагрузка", "#2e7d32")
        self.lamp_alarm_t = StatusLamp("Тревога T", "#c62828")
        self.lamp_alarm_p = StatusLamp("Тревога P", "#c62828")
        self.lamp_sensor = StatusLamp("Ошибка датчика", "#c62828")
        self.lamp_stream = StatusLamp("Поток данных", "#1565c0")

        for lamp in (
            self.lamp_load,
            self.lamp_alarm_t,
            self.lamp_alarm_p,
            self.lamp_sensor,
            self.lamp_stream,
        ):
            ind_layout.addWidget(lamp)

        self.lbl_mode = QLabel("Режим: —")
        ind_layout.addWidget(self.lbl_mode)
        layout.addWidget(ind_box)

        # Кнопки для проверки в демо-режиме
        self.demo_box = QGroupBox("Имитация (для демо)")
        demo_layout = QVBoxLayout(self.demo_box)

        self.btn_heat = QPushButton("Нагреть датчик")
        self.btn_press = QPushButton("Повысить давление")
        self.btn_fault = QPushButton("Ошибка датчика")

        for btn, method_name in (
            (self.btn_heat, "set_heating"),
            (self.btn_press, "set_pressurizing"),
            (self.btn_fault, "set_sensor_fault"),
        ):
            btn.setCheckable(True)
            btn.setStyleSheet("QPushButton:checked { background: #ffb74d; font-weight: bold; }")
            btn.toggled.connect(lambda checked, m=method_name: self.on_demo_btn(m, checked))
            demo_layout.addWidget(btn)

        layout.addWidget(self.demo_box)
        layout.addStretch(1)
        return panel

    def make_plots(self):
        pg.setConfigOptions(antialias=True, background="w", foreground="k")
        layout = QVBoxLayout()

        self.plot_t = pg.PlotWidget(title="Температура, °C")
        self.plot_t.showGrid(x=True, y=True, alpha=0.3)
        self.plot_t.setLabel("bottom", "Время, с")
        self.curve_t = self.plot_t.plot(pen=pg.mkPen("#1565c0", width=2))
        self.line_t_on = pg.InfiniteLine(
            angle=0, pen=pg.mkPen("#d32f2f", width=1.5, style=Qt.PenStyle.DashLine)
        )
        self.plot_t.addItem(self.line_t_on)

        self.plot_p = pg.PlotWidget(title="Давление, гПа")
        self.plot_p.showGrid(x=True, y=True, alpha=0.3)
        self.plot_p.setLabel("bottom", "Время, с")
        self.curve_p = self.plot_p.plot(pen=pg.mkPen("#6a1b9a", width=2))
        self.line_p_on = pg.InfiniteLine(
            angle=0, pen=pg.mkPen("#d32f2f", width=1.5, style=Qt.PenStyle.DashLine)
        )
        self.plot_p.addItem(self.line_p_on)

        layout.addWidget(self.plot_t)
        layout.addWidget(self.plot_p)
        return layout

    # ------------------------------------------------------------------
    # Подключение и работа с портом
    # ------------------------------------------------------------------
    def refresh_ports(self):
        current = self.cmb_port.currentData()
        self.cmb_port.clear()
        try:
            ports = Link.list_ports()
        except Exception:
            ports = []

        for dev, desc in ports:
            text = f"{dev} ({desc})" if desc and desc != "n/a" else dev
            self.cmb_port.addItem(text, dev)

        if not ports:
            self.cmb_port.addItem("(порты не найдены)", None)

        idx = self.cmb_port.findData(current)
        if idx >= 0:
            self.cmb_port.setCurrentIndex(idx)

    def toggle_connection(self):
        if self.link.is_open:
            self.disconnect_device()
        else:
            self.connect_device()

    def connect_device(self, port_name=None):
        if self.chk_demo.isChecked() and port_name is None:
            self.fake = FakeDevice()
            self.link.open_device(self.fake, "демо-режим")
        else:
            port = port_name or self.cmb_port.currentData()
            if not port:
                QMessageBox.warning(self, "Подключение", "Выберите COM-порт или включите демо-режим.")
                return False
            try:
                self.link.open_serial(port)
            except Exception as exc:
                QMessageBox.critical(self, "Ошибка", f"Не удалось открыть порт {port}:\n{exc}")
                return False

            idx = self.cmb_port.findData(port)
            if idx < 0:
                self.cmb_port.addItem(port, port)
                idx = self.cmb_port.count() - 1
            self.cmb_port.setCurrentIndex(idx)

        # Сбрасываем старые данные графиков
        self.start_time = None
        self.times.clear()
        self.temps.clear()
        self.pressures.clear()
        self.curve_t.setData([], [])
        self.curve_p.setData([], [])
        self.lbl_alarm.hide()

        self.update_ui_state()
        self.link.send(pr.cmd_ping())
        self.link.send(pr.cmd_get_params())
        return True

    def disconnect_device(self):
        self.link.close()
        self.fake = None
        for btn in (self.btn_heat, self.btn_press, self.btn_fault):
            btn.setChecked(False)
        self.lbl_alarm.hide()
        self.update_ui_state()

    def on_link_closed(self, reason):
        if self.link.is_open:
            self.disconnect_device()
            QMessageBox.warning(self, "Связь потеряна", reason)

    def update_ui_state(self):
        connected = self.link.is_open
        is_demo = self.fake is not None

        self.btn_connect.setText("Отключить" if connected else "Подключить")
        self.chk_demo.setEnabled(not connected)
        self.cmb_port.setEnabled(not connected and not self.chk_demo.isChecked())
        self.btn_refresh.setEnabled(not connected)
        self.demo_box.setEnabled(connected and is_demo)

        if not connected:
            self.lbl_status.setText("Не подключено")
            for lamp in (
                self.lamp_load,
                self.lamp_alarm_t,
                self.lamp_alarm_p,
                self.lamp_sensor,
                self.lamp_stream,
            ):
                lamp.set_state(False)
            self.lbl_mode.setText("Режим: —")
        else:
            self.lbl_status.setText(f"Подключено: {self.link.port_name}")

    def on_demo_btn(self, method_name, checked):
        if self.fake is not None:
            getattr(self.fake, method_name)(checked)

    # ------------------------------------------------------------------
    # Обработка сообщений от платы
    # ------------------------------------------------------------------
    def on_message(self, msg):
        if isinstance(msg, pr.Data):
            self.handle_data(msg)
        elif isinstance(msg, pr.Event):
            self.handle_event(msg)
        elif isinstance(msg, pr.ParamsReport):
            self.params = msg.params
            self.update_threshold_text()

    def handle_data(self, d):
        now = time.monotonic()
        if self.start_time is None:
            self.start_time = now

        # Добавляем точку и обрезаем список, если он стал слишком длинным
        self.times.append(now - self.start_time)
        self.temps.append(d.t_c)
        self.pressures.append(d.p_hpa)
        if len(self.times) > MAX_POINTS:
            self.times = self.times[-MAX_POINTS:]
            self.temps = self.temps[-MAX_POINTS:]
            self.pressures = self.pressures[-MAX_POINTS:]

        # Обновляем графики
        self.curve_t.setData(self.times, self.temps)
        self.curve_p.setData(self.times, self.pressures)
        self.fit_plots()

        # Обновляем цифры и индикаторы
        alarm_t = d.has(pr.FLAG_ALARM_T)
        alarm_p = d.has(pr.FLAG_ALARM_P)
        sensor_err = d.has(pr.FLAG_SENSOR_ERR)

        self.lbl_temp.setText(f"{fmt_num(d.t_c, 2)} °C")
        self.lbl_press.setText(f"{fmt_num(d.p_hpa, 1)} гПа")
        self.lbl_temp.setStyleSheet("color: #c62828;" if alarm_t else "")
        self.lbl_press.setStyleSheet("color: #c62828;" if alarm_p else "")

        pwm_pct = round(d.pwm * 100 / 255)
        self.lbl_info.setText(f"ШИМ: {d.pwm} ({pwm_pct}%)   |   Пакет: #{d.seq}")

        self.lamp_load.set_state(d.has(pr.FLAG_LOAD_ON))
        self.lamp_alarm_t.set_state(alarm_t)
        self.lamp_alarm_p.set_state(alarm_p)
        self.lamp_sensor.set_state(sensor_err)
        self.lamp_stream.set_state(d.has(pr.FLAG_STREAM_ON))

        mode_str = "ручной" if d.has(pr.FLAG_MODE_MANUAL) else "авто"
        self.lbl_mode.setText(f"Режим: <b>{mode_str}</b>")

        # Показываем или скрываем красную плашку тревоги
        alarms = []
        if alarm_t:
            alarms.append("превышена температура")
        if alarm_p:
            alarms.append("превышено давление")
        if sensor_err:
            alarms.append("ошибка датчика")

        if alarms:
            self.lbl_alarm.setText("ТРЕВОГА: " + ", ".join(alarms))
            self.lbl_alarm.show()
        else:
            self.lbl_alarm.hide()

    def handle_event(self, ev):
        if ev.is_alarm:
            QApplication.beep()

    def update_threshold_text(self):
        t_on = self.params.t_on / 100
        p_on = self.params.p_on / 10
        self.line_t_on.setValue(t_on)
        self.line_p_on.setValue(p_on)
        self.lbl_thresholds.setText(
            f"Пороги: T = {fmt_num(t_on, 1)} °C, P = {fmt_num(p_on, 1)} гПа"
        )

    def fit_plots(self):
        # Подгоняем масштаб по Y, чтобы и данные, и линия порога влезали на график
        if self.temps:
            vals_t = self.temps + [self.line_t_on.value()]
            lo, hi = min(vals_t), max(vals_t)
            pad = max(1.0, hi - lo) * 0.15
            self.plot_t.setYRange(lo - pad, hi + pad, padding=0)

        if self.pressures:
            vals_p = self.pressures + [self.line_p_on.value()]
            lo, hi = min(vals_p), max(vals_p)
            pad = max(2.0, hi - lo) * 0.15
            self.plot_p.setYRange(lo - pad, hi + pad, padding=0)

    def closeEvent(self, event):
        self.link.close()
        super().closeEvent(event)


def main():
    parser = argparse.ArgumentParser(description="Монитор датчика ПЛИС (BMP280)")
    parser.add_argument("--demo", action="store_true", help="запуск с имитатором платы")
    parser.add_argument("--port", help="COM-порт для подключения (например, COM5)")
    args = parser.parse_args()

    QLocale.setDefault(QLocale(QLocale.Language.Russian, QLocale.Country.Russia))
    app = QApplication(sys.argv)
    win = MainWindow()
    win.show()

    if args.demo:
        win.chk_demo.setChecked(True)
        win.connect_device()
    elif args.port:
        win.connect_device(args.port)

    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
