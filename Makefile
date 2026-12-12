# Основные команды проекта (запуск из корня):
#   make fw      — собрать прошивку (build/fw/fw.hex, fw_v2.hex для теста загрузки)
#   make test    — все тестбенчи HDL (нужна прошивка и векторы)
#   make pc-test — тесты программы для ПК
#   make synth   — пробная сборка открытыми инструментами: ресурсы, частота, build/pnr/soc.fs
#   make gowin   — обновить проект Gowin в папке gowin/ (список файлов + прошивка)
#   make app     — запустить программу для ПК в демо-режиме

PY ?= python3
PCPY := $(shell [ -x pc/.venv/bin/python ] && echo pc/.venv/bin/python || echo $(PY))
FW_SRC := $(wildcard fw/*.asm fw/*.inc)

.PHONY: fw vectors test pc-test synth gowin app clean

fw: build/fw/fw.hex build/fw/fw_v2.hex

build/fw/fw.hex: $(FW_SRC) tools/asm/rasm.py
	$(PY) tools/asm/rasm.py fw/main.asm -o build/fw/fw

build/fw/fw_v2.hex: $(FW_SRC) tools/asm/rasm.py
	$(PY) tools/asm/rasm.py fw/main.asm -D FW_VERSION=2 -o build/fw/fw_v2

vectors:
	$(PY) tools/gen_cpu_tests.py
	$(PCPY) tools/gen_pc_frames.py

test: fw vectors
	sim/run.sh
	$(PCPY) tools/check_pc_decode.py

pc-test:
	$(PCPY) -m unittest discover -s pc/tests

synth: fw
	sim/synth_check.sh

gowin:
	$(PY) tools/gen_gowin.py

app:
	$(PCPY) pc/app.py --demo

clean:
	rm -rf build
