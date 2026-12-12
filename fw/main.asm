; Прошивка ядра RISC16: контроль давления и температуры BMP280.
; Опрос датчика по I2C, расчёт в аппаратном вычислителе, пороги с гистерезисом,
; управление нагрузкой (авто/ручной режим), экран, обмен с ПК по UART.
;
; Соглашения: R0 = 0, R6 = SP, R7 = адрес возврата. Подпрограммы могут портить R1–R5.

.include "defs.inc"

start:
        LI   SP, 0x0400
        ; обнулить переменные (после кнопки сброса ОЗУ сохраняет старые значения)
        LDI  R2, N_VARS
st_clr: DEC  R2
        SW   R0, 0(R2)
        CMPI R2, 0
        BNE  st_clr
        ; значения по умолчанию
        LI   R1, 3000               ; порог T = 30,00 °C
        SW   R1, V_T_ON(R0)
        LDI  R1, 50                 ; гистерезис 0,50 °C
        SW   R1, V_T_HYST(R0)
        LI   R1, 10200              ; порог P = 1020,0 гПа
        SW   R1, V_P_ON(R0)
        LDI  R1, 5                  ; гистерезис 0,5 гПа
        SW   R1, V_P_HYST(R0)
        LI   R1, 500                ; период опроса, мс
        SW   R1, V_PERIOD(R0)
        LDI  R1, 1
        SW   R1, V_STREAM(R0)       ; поток данных включён

        CALL lcd_init
        CALL send_hello
        CALL sensor_init
        CALL measure
        LI   R2, SYS
        LW   R1, 2(R2)
        SW   R1, V_LAST_MS(R0)

; ---------------------------------------------------------------- главный цикл
main_loop:
        CALL uart_poll              ; команды от ПК
        CALL button_poll            ; кнопка: авто/ручной
        LW   R1, V_RX_STATE(R0)     ; идёт приём кадра — опрос датчика подождёт
        CMPI R1, 0
        BNE  main_loop
        LI   R2, SYS
        LW   R1, 2(R2)              ; текущее время, мс
        LW   R3, V_LAST_MS(R0)
        SUB  R4, R1, R3             ; прошло с прошлого опроса (по модулю 2^16)
        LW   R5, V_PERIOD(R0)
        CMP  R4, R5
        BLTU main_loop
        SW   R1, V_LAST_MS(R0)
        CALL measure
        B    main_loop

; ---------------------------------------------------------------- цикл измерения
measure:
        PUSH LR
        LW   R1, V_SENS_ERR(R0)
        CMPI R1, 0
        BEQ  m_read
        CALL sensor_init            ; датчик был недоступен: пробуем заново
        LW   R1, V_SENS_ERR(R0)
        CMPI R1, 0
        BNE  m_out
m_read: LDI  R1, 0xF7               ; press_msb..temp_xlsb -> RAW вычислителя
        LDI  R2, 6
        LI   R3, COMP + 24
        CALL i2c_read
        CMPI R1, 0
        BEQ  m_calc
        CALL sensor_fail
        B    m_out
m_calc: LI   R4, COMP
        LDI  R1, 1
        SW   R1, 30(R4)             ; запуск вычислителя
m_wait: LW   R1, 31(R4)             ; ждём DONE
        LDI  R2, 2
        AND  R1, R1, R2
        CMPI R1, 0
        BEQ  m_wait
        LI   R4, COMP_RES
        LW   R1, 0(R4)
        SW   R1, V_T(R0)
        LW   R1, 3(R4)
        SW   R1, V_P(R0)
        CALL check_alarms
m_out:  CALL apply_load
        CALL lcd_update
        CALL update_leds
        LW   R1, V_STREAM(R0)
        CMPI R1, 0
        BEQ  m_ret
        CALL send_data
m_ret:  POP  LR
        RET

; Пороги с гистерезисом. При каждом переключении тревоги — сообщение EVENT на ПК.
check_alarms:
        PUSH LR
        ; температура: сравнение со знаком
        LW   R1, V_T(R0)
        LW   R2, V_T_ON(R0)
        LW   R3, V_ALARM_T(R0)
        CMPI R3, 0
        BNE  ca_t_on
        CMP  R2, R1                 ; порог >= T -> тревоги нет
        BGE  ca_p
        LDI  R3, 1
        SW   R3, V_ALARM_T(R0)
        MOV  R2, R1
        LDI  R1, EV_T_HIGH
        CALL send_event
        B    ca_p
ca_t_on:
        LW   R3, V_T_HYST(R0)
        SUB  R2, R2, R3             ; порог выключения = порог - гистерезис
        CMP  R1, R2
        BGE  ca_p
        SW   R0, V_ALARM_T(R0)
        MOV  R2, R1
        LDI  R1, EV_T_NORM
        CALL send_event
ca_p:   ; давление: беззнаковое сравнение
        LW   R1, V_P(R0)
        LW   R2, V_P_ON(R0)
        LW   R3, V_ALARM_P(R0)
        CMPI R3, 0
        BNE  ca_p_on
        CMP  R2, R1
        BGEU ca_ret
        LDI  R3, 1
        SW   R3, V_ALARM_P(R0)
        MOV  R2, R1
        LDI  R1, EV_P_HIGH
        CALL send_event
        B    ca_ret
ca_p_on:
        LW   R3, V_P_HYST(R0)
        SUB  R2, R2, R3
        CMP  R1, R2
        BGEU ca_ret
        SW   R0, V_ALARM_P(R0)
        MOV  R2, R1
        LDI  R1, EV_P_NORM
        CALL send_event
ca_ret: POP  LR
        RET

; Управление нагрузкой.
; Авто: включена при любой тревоге; ШИМ = min(255, max(0, T - (порог - гистерезис))).
; Ручной: состояние задаёт ПК. При ошибке датчика в авторежиме нагрузка выключается.
apply_load:
        LW   R1, V_MODE(R0)
        CMPI R1, 0
        BEQ  al_auto
        LW   R1, V_MAN_ON(R0)
        LW   R2, V_MAN_PWM(R0)
        B    al_set
al_auto:
        LDI  R1, 0
        LDI  R2, 0
        LW   R3, V_SENS_ERR(R0)
        CMPI R3, 0
        BNE  al_set
        LW   R1, V_ALARM_T(R0)
        LW   R2, V_ALARM_P(R0)
        OR   R1, R1, R2
        LW   R3, V_T_ON(R0)
        LW   R4, V_T_HYST(R0)
        SUB  R3, R3, R4             ; нижняя граница
        LW   R4, V_T(R0)
        LDI  R2, 0
        CMP  R3, R4
        BGE  al_set                 ; T не выше границы -> ШИМ 0
        SUB  R2, R4, R3
        LDI  R5, 255
        CMP  R2, R5
        BLTU al_set
        MOV  R2, R5
al_set: SW   R1, V_LOAD_ON(R0)
        SW   R2, V_PWM(R0)
        LI   R3, LOAD
        SW   R2, 0(R3)
        SW   R1, 1(R3)
        RET

; Светодиоды: 0 — мигает при каждом опросе, 1 — тревога T, 2 — тревога P, 3 — ошибка датчика.
update_leds:
        LW   R1, V_HEART(R0)
        LDI  R2, 1
        XOR  R1, R1, R2
        SW   R1, V_HEART(R0)
        LW   R2, V_ALARM_T(R0)
        ADD  R2, R2, R2
        OR   R1, R1, R2
        LW   R2, V_ALARM_P(R0)
        LDI  R3, 2
        SLL  R2, R2, R3
        OR   R1, R1, R2
        LW   R2, V_SENS_ERR(R0)
        LDI  R3, 3
        SLL  R2, R2, R3
        OR   R1, R1, R2
        LI   R4, SYS
        SW   R1, 0(R4)
        RET

; Кнопка на плате переключает режим авто/ручной (по нажатию).
button_poll:
        PUSH LR
        LI   R2, SYS
        LW   R1, 1(R2)
        LW   R3, V_BTN_PREV(R0)
        SW   R1, V_BTN_PREV(R0)
        CMPI R1, 0
        BEQ  bp_ret
        CMPI R3, 0
        BNE  bp_ret
        LW   R1, V_MODE(R0)
        LDI  R2, 1
        XOR  R1, R1, R2
        SW   R1, V_MODE(R0)
        CALL apply_load
        CALL lcd_update
bp_ret: POP  LR
        RET

.include "sensor.inc"
.include "proto.inc"
.include "display.inc"
