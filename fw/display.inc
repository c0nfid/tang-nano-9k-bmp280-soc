; Экран: текстовый буфер 30x8. Ячейка = LCD + строка*32 + столбец.
;
;   0  BMP280 MONITOR          AUTO
;   1  Temp   +25.08 C
;   2  Press  1006.5 hPa
;   3  T max  +30.00 C  hys  0.50
;   4  P max  1020.0 hPa hys   0.5
;   5  Load   OFF  PWM   0
;   6  State  NORMAL
;   7  Sensor OK     Per   500 ms

lcd_init:
        LI   R2, LCD                ; очистить все 256 ячеек
        LDI  R1, ' '
        LI   R3, 256
li_clr: SW   R1, 0(R2)
        INC  R2
        DEC  R3
        CMPI R3, 0
        BNE  li_clr
        LI   R2, LCD + 32*0
        PUTS R2, 0, "BMP280 MONITOR"
        LI   R2, LCD + 32*1
        PUTS R2, 0, "Temp"
        PUTS R2, 14, "C"
        LI   R2, LCD + 32*2
        PUTS R2, 0, "Press"
        PUTS R2, 14, "hPa"
        LI   R2, LCD + 32*3
        PUTS R2, 0, "T max"
        PUTS R2, 14, "C"
        PUTS R2, 17, "hys"
        LI   R2, LCD + 32*4
        PUTS R2, 0, "P max"
        PUTS R2, 14, "hPa"
        PUTS R2, 18, "hys"
        LI   R2, LCD + 32*5
        PUTS R2, 0, "Load"
        PUTS R2, 12, "PWM"
        LI   R2, LCD + 32*6
        PUTS R2, 0, "State"
        LI   R2, LCD + 32*7
        PUTS R2, 0, "Sensor"
        PUTS R2, 14, "Per"
        PUTS R2, 24, "ms"
        RET

lcd_update:
        PUSH LR
        LI   R2, LCD + 32*0
        LW   R1, V_MODE(R0)
        CMPI R1, 0
        BNE  lu_man
        PUTS R2, 24, "AUTO  "
        B    lu_val
lu_man: PUTS R2, 24, "MANUAL"
lu_val: LW   R1, V_T(R0)
        LI   R2, LCD + 32*1 + 7
        CALL print_temp
        LW   R1, V_P(R0)
        LI   R2, LCD + 32*2 + 7
        LDI  R3, 4
        LDI  R4, 1
        CALL print_fixed
        LW   R1, V_T_ON(R0)
        LI   R2, LCD + 32*3 + 7
        CALL print_temp
        LW   R1, V_T_HYST(R0)
        LI   R2, LCD + 32*3 + 21
        LDI  R3, 2
        LDI  R4, 2
        CALL print_fixed
        LW   R1, V_P_ON(R0)
        LI   R2, LCD + 32*4 + 7
        LDI  R3, 4
        LDI  R4, 1
        CALL print_fixed
        LW   R1, V_P_HYST(R0)
        LI   R2, LCD + 32*4 + 22
        LDI  R3, 3
        LDI  R4, 1
        CALL print_fixed
        ; нагрузка
        LI   R2, LCD + 32*5
        LW   R1, V_LOAD_ON(R0)
        CMPI R1, 0
        BEQ  lu_off
        PUTS R2, 7, "ON ", ATTR_INV
        B    lu_pwm
lu_off: PUTS R2, 7, "OFF"
lu_pwm: LW   R1, V_PWM(R0)
        LI   R2, LCD + 32*5 + 16
        LDI  R3, 3
        LDI  R4, 0
        CALL print_fixed
        ; состояние: 0 норма, 1 тревога T, 2 тревога P, 3 обе
        LI   R2, LCD + 32*6
        LW   R1, V_ALARM_T(R0)
        LW   R3, V_ALARM_P(R0)
        ADD  R3, R3, R3
        OR   R1, R1, R3
        CMPI R1, 0
        BNE  lu_a1
        PUTS R2, 7, "NORMAL   "
        B    lu_sen
lu_a1:  CMPI R1, 1
        BNE  lu_a2
        PUTS R2, 7, "ALARM T  ", ATTR_RED
        B    lu_sen
lu_a2:  CMPI R1, 2
        BNE  lu_a3
        PUTS R2, 7, "ALARM P  ", ATTR_RED
        B    lu_sen
lu_a3:  PUTS R2, 7, "ALARM T+P", ATTR_RED
lu_sen: LI   R2, LCD + 32*7
        LW   R1, V_SENS_ERR(R0)
        CMPI R1, 0
        BNE  lu_ser
        PUTS R2, 7, "OK   "
        B    lu_per
lu_ser: PUTS R2, 7, "ERROR", ATTR_RED
lu_per: LW   R1, V_PERIOD(R0)
        LI   R2, LCD + 32*7 + 18
        LDI  R3, 5
        LDI  R4, 0
        CALL print_fixed
        POP  LR
        RET

; print_temp: R1 = температура (0,01 °C, со знаком), R2 = ячейка знака. Вид: "+25.08".
print_temp:
        PUSH LR
        LDI  R3, '+'
        CMPI R1, 0
        BGE  pt_pos
        SUB  R1, R0, R1             ; модуль
        LDI  R3, '-'
pt_pos: SW   R3, 0(R2)
        INC  R2
        LDI  R3, 2
        LDI  R4, 2
        CALL print_fixed
        POP  LR
        RET

; print_fixed: вывод числа с фиксированной точкой.
; R1 = значение (без знака), R2 = ячейка, R3 = цифр в целой части (1..5), R4 = цифр в дробной (0..2).
; Ведущие нули заменяются пробелами (кроме последней цифры целой части).
print_fixed:
        PUSH LR
        PUSH R2
        PUSH R3
        PUSH R4
        CALL bin2dec                ; NUMBUF[0..4] = цифры
        POP  R4
        POP  R3
        POP  R2
        LDI  R5, 5
        SUB  R5, R5, R4             ; R5 = индекс первой дробной цифры
        SUB  R3, R5, R3             ; R3 = индекс первой выводимой цифры
        LDI  R4, 0                  ; 0 = ещё идут ведущие нули
pf_l:   CMPI R3, 5
        BEQ  pf_end
        CMP  R3, R5
        BNE  pf_dig
        LDI  R1, '.'                ; точка перед дробной частью
        SW   R1, 0(R2)
        INC  R2
        LDI  R4, 1
pf_dig: LDI  R1, NUMBUF
        ADD  R1, R1, R3
        LW   R1, 0(R1)
        CMPI R1, 0
        BNE  pf_nz
        CMPI R4, 0
        BNE  pf_put
        ADDI R1, R3, 1              ; последняя цифра целой части печатается всегда
        CMP  R1, R5
        LDI  R1, 0
        BEQ  pf_put
        LDI  R1, ' '
        B    pf_out
pf_nz:  LDI  R4, 1
pf_put: ADDI R1, R1, 24             ; цифра -> ASCII ('0' = 48 = 24 + 24)
        ADDI R1, R1, 24
pf_out: SW   R1, 0(R2)
        INC  R2
        INC  R3
        B    pf_l
pf_end: POP  LR
        RET

; bin2dec: R1 = значение -> NUMBUF[0..4] (десятки тысяч ... единицы). Портит R1–R4.
bin2dec:
        PUSH LR
        LDI  R3, NUMBUF
        LI   R2, 10000
        CALL b2d_one
        LI   R2, 1000
        CALL b2d_one
        LDI  R2, 100
        CALL b2d_one
        LDI  R2, 10
        CALL b2d_one
        SW   R1, 0(R3)
        POP  LR
        RET

; Одна десятичная цифра вычитанием: R1 = остаток, R2 = вес разряда, R3 = указатель.
b2d_one:
        LDI  R4, 0
b1_l:   CMP  R1, R2
        BLTU b1_end
        SUB  R1, R1, R2
        INC  R4
        B    b1_l
b1_end: SW   R4, 0(R3)
        INC  R3
        RET
