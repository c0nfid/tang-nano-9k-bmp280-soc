; Константы прошивки: адреса устройств, переменные в ОЗУ, коды протокола.

.equ FW_VERSION, 1                  ; версия прошивки (можно переопределить: rasm.py -D FW_VERSION=2)
.equ HW_ID,      0x16

; ---- устройства на шине
.equ SYS,      0x8000               ; +0 LED, +1 BTN, +2 MS, +3 ID
.equ UART,     0x8100               ; +0 DATA, +1 STATUS
.equ I2C,      0x8200               ; +0 CTRL, +1 STATUS, +2 RXDATA
.equ COMP,     0x8300               ; +0..23 CALIB, +24..29 RAW, +30 CTRL, +31 STATUS
.equ COMP_RES, 0x8320               ; +0 T, +1 P_HI, +2 P_LO, +3 P_DHPA
.equ CRC,      0x8400               ; +0 INIT, +1 DATA, +2 VALUE
.equ LOAD,     0x8500               ; +0 PWM, +1 OUT
.equ LCD,      0x8600               ; ячейка = строка*32 + столбец

.equ ATTR_INV, 0x100                ; атрибуты символа на экране
.equ ATTR_RED, 0x200

; ---- датчик BMP280 / BME280 (адрес ищется при инициализации, см. sensor_init)
.equ BMP_W76,  0xEC                 ; адрес 0x76 + запись (SDO = GND)
.equ BMP_W77,  0xEE                 ; адрес 0x77 + запись (SDO = VCC)
.equ ID_BMP280, 0x58
.equ ID_BME280, 0x60                ; у BME280 те же регистры и формулы T и P

; ---- переменные в ОЗУ (адреса 0..31 доступны одной командой: LW R1, V_X(R0))
.equ V_T,        0x00               ; температура, 0,01 °C (знаковое)
.equ V_P,        0x01               ; давление, 0,1 гПа
.equ V_ALARM_T,  0x02               ; 0/1
.equ V_ALARM_P,  0x03
.equ V_SENS_ERR, 0x04
.equ V_LOAD_ON,  0x05
.equ V_PWM,      0x06
.equ V_SEQ,      0x07
.equ V_T_ON,     0x08               ; V_T_ON..V_PERIOD — в порядке полей SET_PARAMS
.equ V_T_HYST,   0x09
.equ V_P_ON,     0x0A
.equ V_P_HYST,   0x0B
.equ V_PERIOD,   0x0C
.equ V_MODE,     0x0D               ; 0 авто, 1 ручной
.equ V_STREAM,   0x0E
.equ V_LAST_MS,  0x0F
.equ V_MAN_ON,   0x10
.equ V_MAN_PWM,  0x11
.equ V_RX_STATE, 0x12               ; разбор входящего кадра
.equ V_RX_TYPE,  0x13
.equ V_RX_LEN,   0x14
.equ V_RX_CNT,   0x15
.equ V_RX_CRC,   0x16
.equ V_RX_MS,    0x17
.equ V_HEART,    0x18
.equ V_TMP,      0x19
.equ V_BTN_PREV, 0x1A
.equ V_BMP_ADDR, 0x1B               ; найденный адрес датчика + запись (0xEC / 0xEE)
.equ N_VARS,     0x20

.equ RXBUF,      0x20               ; 16 байт данных принятого кадра
.equ RXBUF_SIZE, 16
.equ TXBUF,      0x30               ; 16 байт данных отправляемого кадра
.equ NUMBUF,     0x40               ; 5 десятичных цифр

; ---- протокол
.equ SYNC,         0xAA
.equ CMD_PING,     0x01
.equ CMD_GET_DATA, 0x02
.equ CMD_SET_PAR,  0x03
.equ CMD_GET_PAR,  0x04
.equ CMD_SET_MODE, 0x05
.equ CMD_SET_LOAD, 0x06
.equ CMD_STREAM,   0x07
.equ CMD_BOOT,     0xF0             ; 0xF0..0xF2 обрабатывает аппаратный загрузчик
.equ MSG_HELLO,    0x80
.equ MSG_DATA,     0x81
.equ MSG_EVENT,    0x82
.equ MSG_ACK,      0x83
.equ MSG_PARAMS,   0x84

.equ ST_OK,        0
.equ ST_BAD_CRC,   1
.equ ST_UNKNOWN,   2
.equ ST_BAD_LEN,   3
.equ ST_DENIED,    4

.equ EV_T_HIGH,    1
.equ EV_T_NORM,    2
.equ EV_P_HIGH,    3
.equ EV_P_NORM,    4
.equ EV_SENSOR,    5
